//! Deployment, roles, settings, and pauses.

use common::ttl::renew_instance;
use controller_interface::ControllerClient;
use soroban_sdk::{
    contractimpl, panic_with_error, symbol_short, token::TokenClient, Address, Env, Map, Symbol,
    Vec,
};
use stellar_tokens::fungible::Base;
use vault_interface::{MarketId, ProtocolConfig, ProtocolFee, Settings, VaultParams};

use crate::actions::{cancel_actions, owner_only};
use crate::constants::{MAX_ALLOCATORS, PAUSE_BUDGET};
use crate::errors::VaultError;
use crate::events::{
    MarketCap, Paused, ProtocolFeeUpdated, RewardSwept, RoleUpdated, SettingsUpdated,
    TimelockUpdated, WhitelistUpdated,
};
use crate::flows::open;
use crate::guards::{
    require_empty_market, require_foreign_token, require_free_slot, require_pause_budget,
};
use crate::markets::position;
use crate::storage::set_whitelisted;
use crate::types::{Action, Bucket, Listing, State};
use crate::validation::{
    validate_cap_decrease, validate_params, validate_protocol_fee, validate_settings,
    validate_timelock_increase,
};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

pub(crate) fn init(e: &Env, params: VaultParams, protocol: ProtocolConfig) {
    validate_params(e, &params, &protocol);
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
        protocol_mark: 0,
    }
    .save(e);
    renew_instance(e);
}

pub(crate) fn load(e: &Env) -> State {
    renew_instance(e);
    State::load(e)
}

#[contractimpl]
impl XoxnoVault {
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
        let Listing {
            index,
            market: mut listed,
        } = s.require_market(e, &market);
        validate_cap_decrease(e, listed.cap, cap);
        listed.cap = cap;
        s.markets.set(index, listed);
        s.save(e);
        emit_cap(e, market, Some(cap));
    }

    /// Delists a market that has a zero cap and holds no assets.
    pub fn remove_market(e: &Env, caller: Address, market: MarketId) {
        let mut s = load(e);
        s.require_curator(e, &caller);
        let listing = s.require_market(e, &market);
        require_empty_market(e, listing.market.cap, position(e, &s, &market).assets);
        s.markets.remove(listing.index);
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
                require_pause_budget(e, budget);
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
                require_free_slot(e, s.allocators.len(), MAX_ALLOCATORS);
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
        let mut s = open(e).state;
        s.protocol_admin.require_auth();
        validate_protocol_fee(e, &fee);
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
        validate_timelock_increase(e, s.timelock_delay, delay);
        set_delay(e, &mut s, delay);
        s.save(e);
    }

    /// Replaces the curator. The allocators and the queued curator actions of
    /// the old curator end with it, so a hostile curator keeps no power.
    pub fn set_curator(e: &Env, curator: Address) {
        let mut s = load(e);
        s.owner.require_auth();
        cancel_actions(e, |_, action| !owner_only(action));
        s.allocators = Vec::new(e);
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

    /// Completes a handover. The queued owner actions of the old owner end with
    /// it, so the old owner cannot choose the next guardian.
    pub fn accept_owner(e: &Env) {
        let mut s = load(e);
        let owner = s
            .pending_owner
            .take()
            .unwrap_or_else(|| panic_with_error!(e, VaultError::Unauthorized));
        owner.require_auth();
        cancel_actions(e, |_, action| owner_only(action));
        s.owner = owner.clone();
        s.save(e);
        emit_role(e, symbol_short!("owner"), owner, true);
    }

    /// Sends the vault's whole balance of `token` to `to`. Rejects the vault
    /// asset and the vault share.
    pub fn sweep_reward(e: &Env, caller: Address, token: Address, to: Address) {
        let s = load(e);
        s.require_curator(e, &caller);
        require_foreign_token(e, &s, &token);
        let vault = e.current_contract_address();
        let client = TokenClient::new(e, &token);
        let amount = client.balance(&vault);
        client.transfer(&vault, &to, &amount);
        RewardSwept { token, to, amount }.publish(e);
    }
}

pub(crate) fn set_delay(e: &Env, s: &mut State, delay: u64) {
    s.timelock_delay = delay;
    TimelockUpdated { delay }.publish(e);
}

pub(crate) fn emit_cap(e: &Env, market: MarketId, cap: Option<i128>) {
    MarketCap { market, cap }.publish(e);
}

pub(crate) fn emit_role(e: &Env, role: Symbol, account: Address, active: bool) {
    RoleUpdated {
        role,
        account,
        active,
    }
    .publish(e);
}
