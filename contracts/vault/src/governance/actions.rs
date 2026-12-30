//! Timelocked actions: submission, execution, and veto.

use core::mem::discriminant;

use soroban_sdk::{contractimpl, panic_with_error, symbol_short, Address, Env};

use crate::accounting::limits::exit_limit;
use crate::constants::MAX_PENDING_ACTIONS;
use crate::errors::VaultError;
use crate::events::{ActionClosed, ActionQueued, FeesUpdated, GateUpdated, WithdrawLimitUpdated};
use crate::governance::admin::{emit_cap, emit_role, set_delay};
use crate::governance::validation::validate_action;
use crate::guards::{require_free_slot, require_unlocked, require_veto_right};
use crate::operations::flows::accrue_and_snapshot;
use crate::storage::{load_and_renew, next_action_id, pending_actions, save_pending_actions};
use crate::types::{Action, Market, PendingAction, Snapshot};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contractimpl]
impl XoxnoVault {
    /// Queues `action` and returns its id. An action that lowers risk has its
    /// own immediate entrypoint.
    pub fn submit_action(e: &Env, caller: Address, action: Action) -> u64 {
        let s = load_and_renew(e);
        if matches!(action, Action::SetProtocolFloor(_)) {
            caller.require_auth();
            soroban_sdk::assert_with_error!(
                e,
                caller == s.protocol_admin,
                VaultError::Unauthorized
            );
        } else if owner_only(&action) {
            s.require_owner(e, &caller);
        } else {
            s.require_curator(e, &caller);
        }
        // A curator cannot select an arbitrary contract to receive the asset.
        if let Action::Configure(m) = &action {
            if m.provider != crate::Provider::Xoxno && s.listing(&m.id).is_none() {
                s.protocol_admin.require_auth();
            }
        }

        validate_action(e, &s, &action);
        let mut actions = pending_actions(e);
        require_free_slot(e, actions.len(), MAX_PENDING_ACTIONS);
        let id = next_action_id(e);
        let unlock_ts = e.ledger().timestamp() + s.timelock_delay;
        let pending = PendingAction {
            unlock_ts,
            action: action.clone(),
        };
        actions.set(id, pending);
        save_pending_actions(e, &actions);
        ActionQueued {
            id,
            unlock_ts,
            action,
        }
        .publish(e);
        id
    }

    /// Runs an unlocked action and cancels the older ones it replaces.
    /// Permissionless. Except for a guardian change, it also needs withdrawals
    /// to have been open for one full timelock delay.
    pub fn execute_action(e: &Env, action_id: u64) {
        // Closing, accruing under the old terms and revalidating are atomic.
        // Failure restores the queued action. Only older conflicts are cancelled.
        let action = close_action(e, action_id, true);
        let Snapshot {
            state: mut s,
            holdings,
            ..
        } = accrue_and_snapshot(e);
        require_unlocked(e, &s, &action);
        validate_action(e, &s, &action.action);
        // The caller picks the order, so an older action must not undo this one.
        cancel_actions(e, Cancel::Replaced(action_id, &action.action));
        match action.action {
            Action::RaiseCap(id, cap) => {
                let mut market = s.listing(&id).map(|l| l.market).unwrap_or(Market {
                    id,
                    cap,
                    cap_bps: 10_000,
                    provider: crate::Provider::Xoxno,
                });
                market.cap = cap;
                set_market(e, &mut s, market);
            }
            Action::Configure(market) => set_market(e, &mut s, market),
            Action::SetProtocolFloor(bps) => {
                s.protocol_fee.perf_floor_bps = bps;
                crate::events::ProtocolFeeUpdated {
                    fee: s.protocol_fee.clone(),
                }
                .publish(e);
            }
            Action::SetFees(fees) => {
                s.fees = fees.clone();
                FeesUpdated { fees }.publish(e);
            }
            Action::SetWithdrawLimit(limit) => {
                let old = exit_limit(e, &s.withdraw_limit, holdings.assets);
                let new = exit_limit(e, &limit, holdings.assets);
                s.withdraw_bucket = s.withdraw_bucket.carried(e, &old, &new);
                s.withdraw_limit = limit.clone();
                WithdrawLimitUpdated { limit }.publish(e);
            }
            Action::SetGate(gate) => {
                s.gate = gate.clone();
                GateUpdated { gate }.publish(e);
            }
            Action::LowerTimelock(delay) => set_delay(e, &mut s, delay),
            Action::SetGuardian(guardian) => {
                s.guardian = guardian.clone();
                emit_role(e, symbol_short!("guardian"), guardian, true);
            }
        }
        s.save(e);
    }

    /// Cancels a queued action. Only the owner can cancel a guardian change.
    pub fn veto_action(e: &Env, caller: Address, action_id: u64) {
        let s = load_and_renew(e);
        s.require_guardian(e, &caller);
        let action = close_action(e, action_id, false).action;
        require_veto_right(e, &s, &caller, &action);
    }
}

fn set_market(e: &Env, s: &mut crate::State, market: Market) {
    crate::events::RelativeCap {
        market: market.id.clone(),
        bps: market.cap_bps,
    }
    .publish(e);
    emit_cap(e, market.id.clone(), Some(market.cap));
    match s.listing(&market.id) {
        Some(listing) => s.markets.set(listing.index, market),
        None => s.markets.push_back(market),
    }
}

pub(crate) fn target(action: &Action) -> Option<&vault_interface::MarketId> {
    match action {
        Action::RaiseCap(id, _) => Some(id),
        Action::Configure(m) => Some(&m.id),
        _ => None,
    }
}

pub(crate) fn owner_only(action: &Action) -> bool {
    match action {
        Action::LowerTimelock(_) | Action::SetGuardian(_) => true,
        Action::RaiseCap(..)
        | Action::Configure(_)
        | Action::SetProtocolFloor(_)
        | Action::SetFees(_)
        | Action::SetWithdrawLimit(_)
        | Action::SetGate(_) => false,
    }
}

fn same_target(a: &Action, b: &Action) -> bool {
    match (target(a), target(b)) {
        (Some(a), Some(b)) => a == b,
        _ => discriminant(a) == discriminant(b),
    }
}

pub(crate) enum Cancel<'a> {
    Replaced(u64, &'a Action),
    Market(&'a vault_interface::MarketId),
    Owner,
    Curator,
    Protocol,
}

/// Scan a snapshot, then persist all cancellations in one write.
pub(crate) fn cancel_actions(e: &Env, reason: Cancel) {
    let mut actions = pending_actions(e);
    let initial = actions.len();
    for (id, pending) in actions.clone().iter() {
        let a = &pending.action;
        let cancel = match reason {
            Cancel::Replaced(newer, action) => id < newer && same_target(a, action),
            Cancel::Market(m) => target(a) == Some(m),
            Cancel::Owner => owner_only(a),
            Cancel::Curator => !owner_only(a) && !matches!(a, Action::SetProtocolFloor(_)),
            Cancel::Protocol => matches!(a, Action::SetProtocolFloor(_)),
        };
        if cancel {
            actions.remove(id);
            ActionClosed {
                id,
                executed: false,
            }
            .publish(e);
        }
    }
    if actions.len() != initial {
        save_pending_actions(e, &actions);
    }
}

fn close_action(e: &Env, id: u64, executed: bool) -> PendingAction {
    let mut actions = pending_actions(e);
    let action = actions
        .get(id)
        .unwrap_or_else(|| panic_with_error!(e, VaultError::ActionNotFound));
    actions.remove(id);
    save_pending_actions(e, &actions);
    ActionClosed { id, executed }.publish(e);
    action
}
