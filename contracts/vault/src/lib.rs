#![no_std]
#![allow(clippy::too_many_arguments)]
//! # XOXNO Vault contract
//!
//! SEP-56 / SEP-41 tokenized lending vault backed by the XOXNO Controller & Pool.
//!
//! ## Architecture
//!
//! | Layer | Role |
//! |-------|------|
//! | [`XoxnoVault`] | Public SEP-56, SEP-41, allocator, governance, and view entrypoints |
//! | `cache` | Lazy, dirty-tracked working set (`assets`, `shares`, `limits`, `fees`) |
//! | `ops::deposit` / `ops::withdraw` | Deposit, mint, withdraw, redeem, auto-supply, and withdraw-queue waterfall |
//! | `ops::allocate` | Two-phase market reallocation and withdraw-queue ordering |
//! | `ops::timelock` / `ops::admin` | Timelock queue/execute/veto, instant risk controls, roles, whitelist, sweep |
//! | `token` | SEP-41 user balance and allowance primitives |
//! | `guards` | Role authorization and domain invariant checks |
//! | `storage` | Generic instance/persistent storage primitives and market-slot helpers |
//! | `views` | Read-only SEP-56 accounting and config/state queries |
//! | `events` | Structured `#[contractevent]` emissions |

pub mod cache;
pub mod errors;
pub mod events;
pub mod guards;
pub mod ops;
pub mod storage;
pub mod token;
pub mod views;

#[cfg(test)]
mod test;

pub use ops::allocate::AllocationOp;

use common::constants::RAY;
use soroban_sdk::{contract, contractimpl, contractmeta, Address, Env, String, Vec};

use storage::{
    bump_instance, get_allowance, get_balance, write_instance, FeeConfig, FeeState, InstanceKey,
    MarketId, MarketSlot, RateLimits, Roles, TokenMeta, VaultConfig,
};

contractmeta!(key = "name", val = "XOXNO Vault");
contractmeta!(key = "binver", val = env!("CARGO_PKG_VERSION"));
contractmeta!(
    key = "repo",
    val = "https://github.com/xoxno/rs-lending-xlm"
);

#[contract]
pub struct XoxnoVault;

#[contractimpl]
impl XoxnoVault {
    pub fn __constructor(
        env: Env,
        name: String,
        symbol: String,
        asset: Address,
        controller: Address,
        decimals: u32,
        decimals_offset: u32,
        roles: Roles,
        fee_config: FeeConfig,
        rate_limits: RateLimits,
        tvl_cap: i128,
        min_idle_reserve: i128,
        timelock_delay: u64,
        whitelist_enabled: bool,
    ) {
        guards::require_not_initialized(&env);
        guards::validate_fee_config(&env, &fee_config);
        guards::validate_rate_limits(&env, &rate_limits);
        write_instance(
            &env,
            &InstanceKey::Config,
            &VaultConfig {
                asset,
                controller,
                decimals_offset,
                tvl_cap,
                min_idle_reserve,
                timelock_delay,
                paused_deposits: false,
                paused_withdrawals: false,
                whitelist_enabled,
                auto_supply_enabled: false,
                auto_supply_hub_id: 0,
                auto_supply_spoke_id: 0,
                max_idle_before_deploy: 0,
            },
        );
        write_instance(&env, &InstanceKey::Roles, &roles);
        write_instance(&env, &InstanceKey::FeeConfig, &fee_config);
        write_instance(
            &env,
            &InstanceKey::FeeState,
            &FeeState {
                last_accrual_ts: env.ledger().timestamp(),
                hwm_pps_ray: RAY / 10_i128.pow(decimals_offset),
            },
        );
        write_instance(&env, &InstanceKey::RateLimits, &rate_limits);
        write_instance(
            &env,
            &InstanceKey::TokenMeta,
            &TokenMeta {
                name,
                symbol,
                decimals,
                total_supply: 0,
            },
        );
        bump_instance(&env);
    }

    // ==================== SEP-56 Vault Views ====================

    pub fn asset(env: Env) -> Address {
        views::get_config(&env).asset
    }

    pub fn idle_assets(env: Env) -> i128 {
        views::idle_assets(&env)
    }

    pub fn deployed_assets(env: Env) -> i128 {
        views::deployed_assets(&env)
    }

    pub fn total_assets(env: Env) -> i128 {
        views::total_assets(&env)
    }

    pub fn convert_to_shares(env: Env, assets: i128) -> i128 {
        views::convert_to_shares(&env, assets)
    }

    pub fn convert_to_assets(env: Env, shares: i128) -> i128 {
        views::convert_to_assets(&env, shares)
    }

    pub fn preview_deposit(env: Env, assets: i128) -> i128 {
        views::convert_to_shares(&env, assets)
    }

    pub fn preview_mint(env: Env, shares: i128) -> i128 {
        views::preview_mint(&env, shares)
    }

    pub fn preview_withdraw(env: Env, assets: i128) -> i128 {
        views::preview_withdraw(&env, assets)
    }

    pub fn preview_redeem(env: Env, shares: i128) -> i128 {
        views::convert_to_assets(&env, shares)
    }

    pub fn max_deposit(env: Env, receiver: Address) -> i128 {
        views::max_deposit(&env, &receiver)
    }

    pub fn max_mint(env: Env, receiver: Address) -> i128 {
        views::max_mint(&env, &receiver)
    }

    pub fn max_withdraw(env: Env, owner: Address) -> i128 {
        views::max_withdraw(&env, &owner)
    }

    pub fn max_redeem(env: Env, owner: Address) -> i128 {
        views::max_redeem(&env, &owner)
    }

    // ==================== SEP-56 Vault Mutatives ====================

    pub fn deposit(env: Env, assets: i128, receiver: Address, from: Address) -> i128 {
        ops::deposit::deposit(&env, assets, receiver, from)
    }

    pub fn mint(env: Env, shares: i128, receiver: Address, from: Address) -> i128 {
        ops::deposit::mint(&env, shares, receiver, from)
    }

    pub fn withdraw(
        env: Env,
        assets: i128,
        receiver: Address,
        owner: Address,
        caller: Address,
    ) -> i128 {
        ops::withdraw::withdraw(&env, assets, receiver, owner, caller)
    }

    pub fn redeem(
        env: Env,
        shares: i128,
        receiver: Address,
        owner: Address,
        caller: Address,
    ) -> i128 {
        ops::withdraw::redeem(&env, shares, receiver, owner, caller)
    }

    pub fn harvest_fees(env: Env) {
        let mut cache = cache::VaultCache::new(&env);
        let ta = cache.total_assets();
        cache.accrue_fees(ta);
        cache.commit();
    }

    // ==================== SEP-41 Share Token ====================

    pub fn balance(env: Env, id: Address) -> i128 {
        get_balance(&env, &id)
    }

    pub fn allowance(env: Env, from: Address, spender: Address) -> i128 {
        get_allowance(&env, &from, &spender).amount
    }

    pub fn approve(
        env: Env,
        from: Address,
        spender: Address,
        amount: i128,
        expiration_ledger: u32,
    ) {
        token::approve_shares(&env, &from, &spender, amount, expiration_ledger);
    }

    pub fn transfer(env: Env, from: Address, to: Address, amount: i128) {
        from.require_auth();
        token::transfer_shares(&env, &from, &to, amount);
    }

    pub fn transfer_from(env: Env, spender: Address, from: Address, to: Address, amount: i128) {
        spender.require_auth();
        token::spend_allowance(&env, &from, &spender, amount);
        token::transfer_shares(&env, &from, &to, amount);
    }

    pub fn decimals(env: Env) -> u32 {
        views::get_token_meta(&env).decimals
    }

    pub fn name(env: Env) -> String {
        views::get_token_meta(&env).name
    }

    pub fn symbol(env: Env) -> String {
        views::get_token_meta(&env).symbol
    }

    pub fn total_supply(env: Env) -> i128 {
        views::get_token_meta(&env).total_supply
    }

    // ==================== Allocator ====================

    pub fn reallocate(env: Env, caller: Address, ops: Vec<AllocationOp>) {
        ops::allocate::reallocate(&env, caller, ops);
    }

    pub fn set_withdraw_queue(env: Env, caller: Address, order: Vec<MarketId>) {
        ops::allocate::set_withdraw_queue(&env, caller, order);
    }

    // ==================== Timelock Governance ====================

    pub fn submit_add_market(
        env: Env,
        caller: Address,
        hub_id: u32,
        spoke_id: u32,
        supply_cap: i128,
    ) -> u64 {
        ops::timelock::submit_add_market(&env, caller, hub_id, spoke_id, supply_cap)
    }

    pub fn submit_increase_cap(
        env: Env,
        caller: Address,
        hub_id: u32,
        spoke_id: u32,
        new_cap: i128,
    ) -> u64 {
        ops::timelock::submit_increase_cap(&env, caller, hub_id, spoke_id, new_cap)
    }

    pub fn submit_fee_config(env: Env, caller: Address, new_fees: FeeConfig) -> u64 {
        ops::timelock::submit_fee_config(&env, caller, new_fees)
    }

    pub fn submit_timelock_decrease(env: Env, new_delay: u64) -> u64 {
        ops::timelock::submit_timelock_decrease(&env, new_delay)
    }

    pub fn submit_force_remove_market(
        env: Env,
        caller: Address,
        hub_id: u32,
        spoke_id: u32,
    ) -> u64 {
        ops::timelock::submit_force_remove_market(&env, caller, hub_id, spoke_id)
    }

    pub fn execute_action(env: Env, action_id: u64) {
        ops::timelock::execute_action(&env, action_id);
    }

    pub fn veto_action(env: Env, caller: Address, action_id: u64) {
        ops::timelock::veto_action(&env, caller, action_id);
    }

    // ==================== Admin & Risk Controls ====================

    pub fn decrease_cap(
        env: Env,
        caller: Address,
        hub_id: u32,
        spoke_id: u32,
        new_cap: i128,
    ) {
        ops::admin::decrease_cap(&env, caller, hub_id, spoke_id, new_cap);
    }

    pub fn remove_market(env: Env, caller: Address, hub_id: u32, spoke_id: u32) {
        ops::admin::remove_market(&env, caller, hub_id, spoke_id);
    }

    pub fn set_paused_deposits(env: Env, caller: Address, paused: bool) {
        ops::admin::set_paused_deposits(&env, caller, paused);
    }

    pub fn set_paused_withdrawals(env: Env, caller: Address, paused: bool) {
        ops::admin::set_paused_withdrawals(&env, caller, paused);
    }

    pub fn set_rate_limits(env: Env, caller: Address, limits: RateLimits) {
        ops::admin::set_rate_limits(&env, caller, limits);
    }

    pub fn set_min_idle_reserve(env: Env, caller: Address, min_idle: i128) {
        ops::admin::set_min_idle_reserve(&env, caller, min_idle);
    }

    pub fn set_tvl_cap(env: Env, caller: Address, tvl_cap: i128) {
        ops::admin::set_tvl_cap(&env, caller, tvl_cap);
    }

    pub fn set_auto_supply(
        env: Env,
        caller: Address,
        enabled: bool,
        hub_id: u32,
        spoke_id: u32,
        max_idle_before_deploy: i128,
    ) {
        ops::admin::set_auto_supply(
            &env,
            caller,
            enabled,
            hub_id,
            spoke_id,
            max_idle_before_deploy,
        );
    }

    pub fn set_allocator(env: Env, caller: Address, allocator: Address, active: bool) {
        ops::admin::set_allocator(&env, caller, allocator, active);
    }

    pub fn set_whitelist(env: Env, caller: Address, users: Vec<Address>, allowed: bool) {
        ops::admin::set_whitelist(&env, caller, users, allowed);
    }

    pub fn set_protocol_fee(
        env: Env,
        protocol_share_bps: u32,
        protocol_perf_fee_bps: u32,
        protocol_recipient: Address,
    ) {
        ops::admin::set_protocol_fee(
            &env,
            protocol_share_bps,
            protocol_perf_fee_bps,
            protocol_recipient,
        );
    }

    pub fn propose_owner(env: Env, new_owner: Address) {
        ops::admin::propose_owner(&env, new_owner);
    }

    pub fn accept_owner(env: Env) {
        ops::admin::accept_owner(&env);
    }

    pub fn set_curator(env: Env, curator: Address) {
        ops::admin::set_curator(&env, curator);
    }

    pub fn set_guardian(env: Env, guardian: Address) {
        ops::admin::set_guardian(&env, guardian);
    }

    pub fn sweep_reward(env: Env, caller: Address, token: Address, to: Address) {
        ops::admin::sweep_reward(&env, caller, token, to);
    }

    // ==================== Config / State Getters ====================

    pub fn get_config(env: Env) -> VaultConfig {
        views::get_config(&env)
    }

    pub fn get_roles(env: Env) -> Roles {
        views::get_roles(&env)
    }

    pub fn get_markets(env: Env) -> Vec<MarketSlot> {
        views::get_markets(&env)
    }

    pub fn get_spoke_account(env: Env, spoke_id: u32) -> Option<u64> {
        views::get_spoke_account(&env, spoke_id)
    }

    pub fn get_fee_config(env: Env) -> FeeConfig {
        views::get_fee_config(&env)
    }

    pub fn get_fee_state(env: Env) -> FeeState {
        views::get_fee_state(&env)
    }

    pub fn get_rate_limits(env: Env) -> RateLimits {
        views::get_rate_limits(&env)
    }
}
