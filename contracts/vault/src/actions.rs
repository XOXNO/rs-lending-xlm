//! Timelocked actions: submission, execution, and veto.

use core::mem::discriminant;

use soroban_sdk::{contractimpl, panic_with_error, symbol_short, Address, Env};

use crate::admin::{emit_cap, emit_role, load, set_delay};
use crate::constants::MAX_PENDING_ACTIONS;
use crate::errors::VaultError;
use crate::events::{ActionClosed, ActionQueued, FeesUpdated, GateUpdated, WithdrawLimitUpdated};
use crate::flows::open;
use crate::guards::{require_free_slot, require_unlocked, require_veto_right};
use crate::limits::exit_limit;
use crate::storage::{next_action_id, pending_actions, save_pending_actions};
use crate::types::{Action, Market, PendingAction, Snapshot};
use crate::validation::validate_action;
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contractimpl]
impl XoxnoVault {
    /// Queues `action` and returns its id. An action that lowers risk has its
    /// own immediate entrypoint.
    pub fn submit_action(e: &Env, caller: Address, action: Action) -> u64 {
        let s = load(e);
        if owner_only(&action) {
            s.require_owner(e, &caller);
        } else {
            s.require_curator(e, &caller);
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
        let action = close_action(e, action_id, true);
        let Snapshot {
            state: mut s,
            holdings,
            ..
        } = open(e);
        require_unlocked(e, &s, &action);
        validate_action(e, &s, &action.action);
        // The caller picks the order, so an older action must not undo this one.
        cancel_actions(e, |other, pending| {
            other < action_id && same_target(pending, &action.action)
        });
        match action.action {
            Action::RaiseCap(id, cap) => {
                let market = Market {
                    id: id.clone(),
                    cap,
                };
                match s.market_index(&id) {
                    Some(index) => s.markets.set(index, market),
                    None => s.markets.push_back(market),
                }
                emit_cap(e, id, Some(cap));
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
        let s = load(e);
        s.require_guardian(e, &caller);
        let action = close_action(e, action_id, false).action;
        require_veto_right(e, &s, &caller, &action);
    }
}

pub(crate) fn owner_only(action: &Action) -> bool {
    match action {
        Action::LowerTimelock(_) | Action::SetGuardian(_) => true,
        Action::RaiseCap(..)
        | Action::SetFees(_)
        | Action::SetWithdrawLimit(_)
        | Action::SetGate(_) => false,
    }
}

fn same_target(a: &Action, b: &Action) -> bool {
    match (a, b) {
        (Action::RaiseCap(a, _), Action::RaiseCap(b, _)) => a == b,
        _ => discriminant(a) == discriminant(b),
    }
}

pub(crate) fn cancel_actions(e: &Env, matching: impl Fn(u64, &Action) -> bool) {
    for (id, pending) in pending_actions(e).iter() {
        if matching(id, &pending.action) {
            close_action(e, id, false);
        }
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
