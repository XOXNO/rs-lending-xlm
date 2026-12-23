//! Roles, settings, and timelocked actions.

use core::mem::discriminant;

use common::ttl::renew_instance;
use controller_interface::ControllerClient;
use soroban_sdk::{
    assert_with_error, contractimpl, panic_with_error, symbol_short, token::TokenClient, Address,
    Env, Map, Symbol, Vec,
};
use stellar_tokens::fungible::Base;
use vault_interface::{
    MarketId, ProtocolConfig, ProtocolFee, Settings, VaultParams, WithdrawLimit,
};

use crate::errors::VaultError;
use crate::events::{
    ActionClosed, ActionQueued, FeesUpdated, GateUpdated, MarketCap, Paused, ProtocolFeeUpdated,
    RewardSwept, RoleUpdated, SettingsUpdated, TimelockUpdated, WhitelistUpdated,
    WithdrawLimitUpdated,
};
use crate::fees::{validate, validate_protocol};
use crate::flows::open;
use crate::markets::position;
use crate::state::{
    next_action_id, pending_actions, save_pending_actions, set_whitelisted, Action, Bucket, Market,
    PendingAction, State, MAX_ALLOCATORS, MAX_DECIMALS_OFFSET, MAX_MARKETS, MAX_PENDING_ACTIONS,
    MAX_TIMELOCK_SECS, MAX_WITHDRAW_LIMIT_BPS, MIN_DECIMALS_OFFSET, MIN_PAUSE_BUDGET_SECS,
    MIN_TIMELOCK_SECS, MIN_WITHDRAW_LIMIT_BPS, PAUSE_BUDGET,
};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

pub(crate) fn init(e: &Env, params: VaultParams, protocol: ProtocolConfig) {
    validate(e, &params.fees);
    validate_protocol(e, &protocol.fee);
    validate_settings(e, &params.settings);
    validate_withdraw_limit(e, &params.withdraw_limit);
    let valid = (MIN_DECIMALS_OFFSET..=MAX_DECIMALS_OFFSET).contains(&params.decimals_offset)
        && (MIN_TIMELOCK_SECS..=MAX_TIMELOCK_SECS).contains(&params.timelock_delay);
    assert_with_error!(e, valid, VaultError::InvalidConfig);
    let few = params.allocators.len() <= MAX_ALLOCATORS;
    assert_with_error!(e, few, VaultError::LimitReached);

    let decimals = TokenClient::new(e, &params.asset).decimals() + params.decimals_offset;
    Base::set_metadata(e, decimals, params.name, params.symbol);
    State {
        pool: ControllerClient::new(e, &protocol.controller).get_pool_address(),
        controller: protocol.controller,
        asset: params.asset,
        virtual_shares: 10i128.pow(params.decimals_offset),
        owner: params.owner,
        pending_owner: None,
        curator: params.curator,
        guardian: params.guardian,
        protocol_admin: protocol.admin,
        allocators: params.allocators,
        deposit_bucket: Bucket::full(e, &params.settings.deposit_limit),
        withdraw_bucket: Bucket::FULL,
        settings: params.settings,
        withdraw_limit: params.withdraw_limit,
        gate: params.gate,
        fees: params.fees,
        protocol_fee: protocol.fee,
        timelock_delay: params.timelock_delay,
        deposits_paused: false,
        exits_open_since: 0,
        pause_budget: Bucket::full(e, &PAUSE_BUDGET),
        markets: Vec::new(e),
        accounts: Map::new(e),
        last_accrual_ts: e.ledger().timestamp(),
        high_water_mark: 0,
    }
    .save(e);
    renew_instance(e);
}

fn validate_settings(e: &Env, s: &Settings) {
    let limit = &s.deposit_limit;
    let valid = s.tvl_cap >= 0
        && s.min_idle_reserve >= 0
        && s.auto_supply_threshold >= 0
        && limit.cap >= 0
        && (limit.cap == 0 || limit.window_secs > 0);
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

fn validate_withdraw_limit(e: &Env, limit: &WithdrawLimit) {
    let range = MIN_WITHDRAW_LIMIT_BPS..=MAX_WITHDRAW_LIMIT_BPS;
    let valid = limit.bps == 0 || (range.contains(&limit.bps) && limit.floor > 0);
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

fn load(e: &Env) -> State {
    renew_instance(e);
    State::load(e)
}

#[contractimpl]
impl XoxnoVault {
    /// Queues `action` and returns its id. An action that lowers risk has its
    /// own immediate entrypoint.
    pub fn submit_action(e: &Env, caller: Address, action: Action) -> u64 {
        let s = load(e);
        match &action {
            Action::LowerTimelock(_) | Action::SetGuardian(_) => {
                caller.require_auth();
                assert_with_error!(e, caller == s.owner, VaultError::Unauthorized);
            }
            Action::RaiseCap(..)
            | Action::SetFees(_)
            | Action::SetWithdrawLimit(_)
            | Action::SetGate(_) => s.require_curator(e, &caller),
        }
        validate_action(e, &s, &action);

        let mut actions = pending_actions(e);
        let free = actions.len() < MAX_PENDING_ACTIONS;
        assert_with_error!(e, free, VaultError::LimitReached);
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
        let (mut s, ..) = open(e);
        // Holders who disagree need open withdrawals for one full delay. During a
        // pause that delay starts when withdrawals reopen. A guardian
        // change is exempt, or a hostile guardian could block it with pauses.
        let exits_ready = match action.action {
            Action::SetGuardian(_) => 0,
            _ => s.exits_open_since.saturating_add(s.timelock_delay),
        };
        let ready = e.ledger().timestamp() >= action.unlock_ts.max(exits_ready);
        assert_with_error!(e, ready, VaultError::TimelockNotElapsed);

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
                s.withdraw_bucket = Bucket::FULL;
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
        // A hostile guardian must not be able to keep its role.
        let allowed = !matches!(action, Action::SetGuardian(_)) || caller == s.owner;
        assert_with_error!(e, allowed, VaultError::Unauthorized);
    }

    /// Lowers a market cap and cancels every queued cap action for the market.
    /// A cap of zero stops new supply.
    pub fn decrease_cap(e: &Env, caller: Address, market: MarketId, cap: i128) {
        let mut s = load(e);
        s.require_guardian(e, &caller);
        // A queued raise would undo this cut for anyone who executes it.
        cancel_actions(
            e,
            |_, action| matches!(action, Action::RaiseCap(id, _) if *id == market),
        );
        let (index, mut listed) = s.require_market(e, &market);
        let lower = (0..=listed.cap).contains(&cap);
        assert_with_error!(e, lower, VaultError::InvalidConfig);
        listed.cap = cap;
        s.markets.set(index, listed);
        s.save(e);
        emit_cap(e, market, Some(cap));
    }

    /// Delists a market that has a zero cap and holds no assets.
    pub fn remove_market(e: &Env, caller: Address, market: MarketId) {
        let mut s = load(e);
        s.require_curator(e, &caller);
        let (index, listed) = s.require_market(e, &market);
        // Delisting a funded market would hide its assets from the share price.
        let empty = listed.cap == 0 && position(e, &s, &market).assets == 0;
        assert_with_error!(e, empty, VaultError::MarketNotEmpty);
        s.markets.remove(index);
        s.save(e);
        emit_cap(e, market, None);
    }

    /// Pauses or reopens each direction. A withdrawal pause ends on its own when
    /// the pause budget runs out, with no transaction.
    pub fn set_paused(e: &Env, caller: Address, deposits: bool, withdrawals: bool) {
        let mut s = load(e);
        s.require_guardian(e, &caller);
        s.deposits_paused = deposits;
        let now = e.ledger().timestamp();
        match (s.withdrawals_paused(e), withdrawals) {
            (false, true) => {
                let budget = s.pause_budget.level(e, &PAUSE_BUDGET);
                let enough = budget >= MIN_PAUSE_BUDGET_SECS;
                assert_with_error!(e, enough, VaultError::PauseBudgetLow);
                // The pause may use the whole budget. It refills from the end.
                s.exits_open_since = now + budget as u64;
                s.pause_budget = Bucket {
                    available: 0,
                    updated_ts: s.exits_open_since,
                };
            }
            (true, false) => {
                // The unused part goes back to the budget.
                s.pause_budget = Bucket {
                    available: i128::from(s.exits_open_since - now),
                    updated_ts: now,
                };
                s.exits_open_since = now;
            }
            // A repeated pause does not extend the current one.
            _ => {}
        }
        s.save(e);
        Paused {
            deposits,
            exits_open_since: s.exits_open_since,
        }
        .publish(e);
    }

    pub fn set_settings(e: &Env, caller: Address, settings: Settings) {
        let mut s = load(e);
        s.require_curator(e, &caller);
        validate_settings(e, &settings);
        if settings.deposit_limit != s.settings.deposit_limit {
            s.deposit_bucket = Bucket::full(e, &settings.deposit_limit);
        }
        s.settings = settings.clone();
        s.save(e);
        SettingsUpdated { settings }.publish(e);
    }

    pub fn set_allocator(e: &Env, caller: Address, allocator: Address, active: bool) {
        let mut s = load(e);
        s.require_curator(e, &caller);
        let index = s.allocators.first_index_of(&allocator);
        match index {
            Some(index) if !active => {
                s.allocators.remove(index);
            }
            None if active => {
                let free = s.allocators.len() < MAX_ALLOCATORS;
                assert_with_error!(e, free, VaultError::LimitReached);
                s.allocators.push_back(allocator.clone());
            }
            _ => {}
        }
        s.save(e);
        emit_role(e, symbol_short!("allocator"), allocator, active);
    }

    pub fn set_whitelist(e: &Env, caller: Address, users: Vec<Address>, allowed: bool) {
        load(e).require_curator(e, &caller);
        for user in users.iter() {
            set_whitelisted(e, &user, allowed);
        }
        WhitelistUpdated { users, allowed }.publish(e);
    }

    /// Protocol admin only.
    pub fn set_protocol_fee(e: &Env, fee: ProtocolFee) {
        // Fees up to now accrue at the old rates.
        let (mut s, ..) = open(e);
        s.protocol_admin.require_auth();
        validate_protocol(e, &fee);
        s.protocol_fee = fee.clone();
        s.save(e);
        ProtocolFeeUpdated { fee }.publish(e);
    }

    /// Protocol admin only.
    pub fn set_protocol_admin(e: &Env, admin: Address) {
        let mut s = load(e);
        s.protocol_admin.require_auth();
        s.protocol_admin = admin.clone();
        s.save(e);
        emit_role(e, symbol_short!("protocol"), admin, true);
    }

    /// Raises the timelock delay. Owner only. Lower it with `submit_action`.
    pub fn increase_timelock(e: &Env, delay: u64) {
        let mut s = load(e);
        s.owner.require_auth();
        let valid = delay > s.timelock_delay && delay <= MAX_TIMELOCK_SECS;
        assert_with_error!(e, valid, VaultError::InvalidConfig);
        set_delay(e, &mut s, delay);
        s.save(e);
    }

    pub fn set_curator(e: &Env, curator: Address) {
        let mut s = load(e);
        s.owner.require_auth();
        s.curator = curator.clone();
        s.save(e);
        emit_role(e, symbol_short!("curator"), curator, true);
    }

    pub fn propose_owner(e: &Env, new_owner: Address) {
        let mut s = load(e);
        s.owner.require_auth();
        s.pending_owner = Some(new_owner.clone());
        s.save(e);
        emit_role(e, symbol_short!("owner"), new_owner, false);
    }

    pub fn accept_owner(e: &Env) {
        let mut s = load(e);
        let owner = s
            .pending_owner
            .take()
            .unwrap_or_else(|| panic_with_error!(e, VaultError::Unauthorized));
        owner.require_auth();
        s.owner = owner.clone();
        s.save(e);
        emit_role(e, symbol_short!("owner"), owner, true);
    }

    /// Sends the vault's whole balance of `token` to `to`. Rejects the vault
    /// asset and the vault share.
    pub fn sweep_reward(e: &Env, caller: Address, token: Address, to: Address) {
        let s = load(e);
        s.require_curator(e, &caller);
        let vault = e.current_contract_address();
        let foreign = token != s.asset && token != vault;
        assert_with_error!(e, foreign, VaultError::InvalidConfig);
        let client = TokenClient::new(e, &token);
        let amount = client.balance(&vault);
        client.transfer(&vault, &to, &amount);
        RewardSwept { token, to, amount }.publish(e);
    }
}

/// Runs at submission and again at execution, because the state can change
/// in between.
fn validate_action(e: &Env, s: &State, action: &Action) {
    match action {
        Action::RaiseCap(id, cap) => {
            let current = match s.market_index(id).and_then(|i| s.markets.get(i)) {
                Some(market) => market.cap,
                None => {
                    let free = s.markets.len() < MAX_MARKETS;
                    assert_with_error!(e, free, VaultError::LimitReached);
                    0
                }
            };
            assert_with_error!(e, *cap > current, VaultError::InvalidConfig);
        }
        Action::SetFees(fees) => validate(e, fees),
        Action::SetWithdrawLimit(limit) => validate_withdraw_limit(e, limit),
        Action::LowerTimelock(delay) => {
            let valid = (MIN_TIMELOCK_SECS..s.timelock_delay).contains(delay);
            assert_with_error!(e, valid, VaultError::InvalidConfig);
        }
        Action::SetGuardian(_) | Action::SetGate(_) => {}
    }
}

fn same_target(a: &Action, b: &Action) -> bool {
    match (a, b) {
        (Action::RaiseCap(a, _), Action::RaiseCap(b, _)) => a == b,
        _ => discriminant(a) == discriminant(b),
    }
}

fn cancel_actions(e: &Env, matching: impl Fn(u64, &Action) -> bool) {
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

fn set_delay(e: &Env, s: &mut State, delay: u64) {
    s.timelock_delay = delay;
    TimelockUpdated { delay }.publish(e);
}

fn emit_cap(e: &Env, market: MarketId, cap: Option<i128>) {
    MarketCap { market, cap }.publish(e);
}

fn emit_role(e: &Env, role: Symbol, account: Address, active: bool) {
    RoleUpdated {
        role,
        account,
        active,
    }
    .publish(e);
}
