#![no_std]
//! SEP-56 tokenized vault over XOXNO Lending. Depositors hold SEP-41 shares.
//! Allocators move the asset between controller markets the curator listed.
//! See `contracts/vault/README.md` for the trust model.

mod admin;
mod errors;
mod events;
mod fees;
mod flows;
mod limits;
mod markets;
mod state;

pub use errors::VaultError;
pub use events::*;
pub use markets::Allocation;
pub use state::{
    Action, Bucket, Market, PendingAction, State, MAX_ALLOCATORS, MAX_DECIMALS_OFFSET, MAX_MARKETS,
    MAX_PENDING_ACTIONS, MAX_TIMELOCK_SECS, MIN_DECIMALS_OFFSET, MIN_PAUSE_BUDGET_SECS,
    MIN_TIMELOCK_SECS, PAUSE_BUDGET,
};

use common::ttl::renew_instance;
use soroban_sdk::{
    contract, contractimpl, contractmeta, Address, Env, Map, MuxedAddress, String, Vec,
};
use stellar_tokens::fungible::{
    burnable::FungibleBurnable,
    emit_transfer,
    total_supply::{FungibleTotalSupply, TotalSupply},
    Base, FungibleToken,
};
use vault_interface::{FeeConfig, MarketId, ProtocolConfig, ProtocolFee, Settings, VaultParams};

contractmeta!(key = "name", val = "XOXNO Vault");
contractmeta!(key = "binver", val = env!("CARGO_PKG_VERSION"));

#[contract]
pub struct XoxnoVault;

#[contractimpl]
impl XoxnoVault {
    pub fn __constructor(e: Env, params: VaultParams, protocol: ProtocolConfig) {
        admin::init(&e, params, protocol);
    }

    // ---- SEP-56 flows ----

    /// Deposits `assets` of `from` and mints shares to `receiver`. An
    /// `operator` other than `from` spends its asset allowance.
    pub fn deposit(
        e: Env,
        assets: i128,
        receiver: Address,
        from: Address,
        operator: Address,
    ) -> i128 {
        flows::deposit(&e, assets, &receiver, &from, &operator)
    }

    /// Mints exactly `shares` to `receiver` and returns the assets taken.
    pub fn mint(e: Env, shares: i128, receiver: Address, from: Address, operator: Address) -> i128 {
        flows::mint(&e, shares, &receiver, &from, &operator)
    }

    /// Pays exactly `assets` to `receiver` and returns the shares burned. An
    /// `operator` other than `owner` spends its share allowance.
    pub fn withdraw(
        e: Env,
        assets: i128,
        receiver: Address,
        owner: Address,
        operator: Address,
    ) -> i128 {
        flows::withdraw(&e, assets, &receiver, &owner, &operator)
    }

    /// Burns exactly `shares` and returns the assets paid after the exit fee.
    pub fn redeem(
        e: Env,
        shares: i128,
        receiver: Address,
        owner: Address,
        operator: Address,
    ) -> i128 {
        flows::redeem(&e, shares, &receiver, &owner, &operator)
    }

    /// Mints the fee shares accrued so far. Permissionless.
    pub fn harvest_fees(e: Env) {
        let (state, _) = flows::open(&e);
        state.save(&e);
    }

    // ---- SEP-56 views ----

    pub fn query_asset(e: Env) -> Address {
        State::load(&e).asset
    }

    pub fn total_assets(e: Env) -> i128 {
        markets::totals(&e, &State::load(&e)).0
    }

    pub fn convert_to_shares(e: Env, assets: i128) -> i128 {
        flows::quote(&e).to_shares_floor(&e, assets)
    }

    pub fn convert_to_assets(e: Env, shares: i128) -> i128 {
        flows::quote(&e).to_assets_floor(&e, shares)
    }

    pub fn preview_deposit(e: Env, assets: i128) -> i128 {
        flows::quote(&e).to_shares_floor(&e, assets)
    }

    pub fn preview_mint(e: Env, shares: i128) -> i128 {
        flows::quote(&e).to_assets_ceil(&e, shares)
    }

    pub fn preview_withdraw(e: Env, assets: i128) -> i128 {
        let gross = fees::gross_up(&e, &State::load(&e).fees, assets);
        flows::quote(&e).to_shares_ceil(&e, gross)
    }

    pub fn preview_redeem(e: Env, shares: i128) -> i128 {
        let gross = flows::quote(&e).to_assets_floor(&e, shares);
        gross - fees::exit_fee(&e, &State::load(&e).fees, gross)
    }

    pub fn max_deposit(e: Env, receiver: Address) -> i128 {
        flows::max_deposit(&e, &receiver)
    }

    pub fn max_mint(e: Env, receiver: Address) -> i128 {
        match flows::max_deposit(&e, &receiver) {
            i128::MAX => i128::MAX,
            assets => flows::quote(&e).to_shares_floor(&e, assets),
        }
    }

    pub fn max_withdraw(e: Env, owner: Address) -> i128 {
        flows::max_exit(&e, &owner).0
    }

    pub fn max_redeem(e: Env, owner: Address) -> i128 {
        flows::max_exit(&e, &owner).1
    }

    // ---- Allocators ----

    /// Runs the withdrawals (`delta < 0`), then the supplies (`delta > 0`).
    pub fn reallocate(e: Env, caller: Address, allocations: Vec<Allocation>) {
        markets::reallocate(&e, &caller, allocations);
    }

    /// Reorders the markets. Withdrawals draw on them in this order.
    pub fn set_withdraw_queue(e: Env, caller: Address, order: Vec<MarketId>) {
        markets::set_withdraw_queue(&e, &caller, order);
    }

    // ---- Timelocked actions ----

    /// Queues `action` and returns its id. An action that lowers risk has its
    /// own immediate entrypoint.
    pub fn submit_action(e: Env, caller: Address, action: Action) -> u64 {
        admin::submit_action(&e, &caller, action)
    }

    /// Runs an unlocked action and cancels the older ones it replaces.
    /// Permissionless. Except for a guardian change, it also needs withdrawals
    /// to have been open for one full timelock delay.
    pub fn execute_action(e: Env, action_id: u64) {
        admin::execute_action(&e, action_id);
    }

    /// Cancels a queued action. Only the owner can cancel a guardian change.
    pub fn veto_action(e: Env, caller: Address, action_id: u64) {
        admin::veto_action(&e, &caller, action_id);
    }

    // ---- Immediate administration ----

    /// Lowers a market cap and cancels every queued cap action for the market.
    /// A cap of zero stops new supply.
    pub fn decrease_cap(e: Env, caller: Address, market: MarketId, cap: i128) {
        admin::decrease_cap(&e, &caller, &market, cap);
    }

    /// Delists a market that has a zero cap and holds no assets.
    pub fn remove_market(e: Env, caller: Address, market: MarketId) {
        admin::remove_market(&e, &caller, &market);
    }

    /// Pauses or reopens each direction. A withdrawal pause ends on its own when
    /// the pause budget runs out, with no transaction.
    pub fn set_paused(e: Env, caller: Address, deposits: bool, withdrawals: bool) {
        admin::set_paused(&e, &caller, deposits, withdrawals);
    }

    pub fn set_settings(e: Env, caller: Address, settings: Settings) {
        admin::set_settings(&e, &caller, settings);
    }

    pub fn set_allocator(e: Env, caller: Address, allocator: Address, active: bool) {
        admin::set_allocator(&e, &caller, allocator, active);
    }

    pub fn set_whitelist(e: Env, caller: Address, users: Vec<Address>, allowed: bool) {
        admin::set_whitelist(&e, &caller, users, allowed);
    }

    /// Protocol admin only.
    pub fn set_protocol_fee(e: Env, fee: ProtocolFee) {
        admin::set_protocol_fee(&e, fee);
    }

    /// Protocol admin only.
    pub fn set_protocol_admin(e: Env, admin: Address) {
        admin::set_protocol_admin(&e, admin);
    }

    /// Raises the timelock delay. Owner only. Lower it with `submit_action`.
    pub fn increase_timelock(e: Env, delay: u64) {
        admin::increase_timelock(&e, delay);
    }

    pub fn set_curator(e: Env, curator: Address) {
        admin::set_curator(&e, curator);
    }

    pub fn propose_owner(e: Env, new_owner: Address) {
        admin::propose_owner(&e, new_owner);
    }

    pub fn accept_owner(e: Env) {
        admin::accept_owner(&e);
    }

    /// Sends the vault's whole balance of `token` to `to`. Rejects the vault
    /// asset and the vault share.
    pub fn sweep_reward(e: Env, caller: Address, token: Address, to: Address) {
        admin::sweep_reward(&e, &caller, &token, &to);
    }

    // ---- State views ----

    pub fn get_state(e: Env) -> State {
        State::load(&e)
    }

    pub fn get_fees(e: Env) -> FeeConfig {
        State::load(&e).fees
    }

    pub fn get_pending_actions(e: Env) -> Map<u64, PendingAction> {
        state::pending_actions(&e)
    }

    pub fn is_whitelisted(e: Env, user: Address) -> bool {
        state::is_whitelisted(&e, &user)
    }
}

#[contractimpl(contracttrait)]
impl FungibleToken for XoxnoVault {
    type ContractType = TotalSupply;

    fn transfer(e: &Env, from: Address, to: MuxedAddress, amount: i128) {
        from.require_auth();
        let receiver = to.address();
        move_shares(e, &from, &receiver, amount);
        emit_transfer(e, &from, &receiver, to.id(), amount);
    }

    fn transfer_from(e: &Env, spender: Address, from: Address, to: Address, amount: i128) {
        spender.require_auth();
        Base::spend_allowance(e, &from, &spender, amount);
        move_shares(e, &from, &to, amount);
        emit_transfer(e, &from, &to, None, amount);
    }
}

fn move_shares(e: &Env, from: &Address, to: &Address, amount: i128) {
    renew_instance(e);
    State::load(e).require_whitelisted(e, to);
    Base::update(e, Some(from), Some(to), amount);
}

#[contractimpl(contracttrait)]
impl FungibleTotalSupply for XoxnoVault {}

#[contractimpl(contracttrait)]
impl FungibleBurnable for XoxnoVault {}

#[cfg(test)]
#[path = "../tests/unit.rs"]
mod unit;
