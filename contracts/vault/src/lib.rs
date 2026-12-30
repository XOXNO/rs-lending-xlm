#![no_std]
//! SEP-56 tokenized vault over lending markets. Depositors hold SEP-41 shares.
//! Allocators move the asset between markets the curator listed.
//! See `contracts/vault/README.md` for the trust model.

mod accounting;
mod constants;
mod errors;
mod events;
mod governance;
mod guards;
mod operations;
mod providers;
mod storage;
mod types;

pub use constants::{
    MAX_ALLOCATORS, MAX_DECIMALS_OFFSET, MAX_MARKETS, MAX_PENDING_ACTIONS, MAX_TIMELOCK_SECS,
    MIN_DECIMALS_OFFSET, MIN_PAUSE_BUDGET_SECS, MIN_TIMELOCK_SECS, PAUSE_BUDGET,
};
pub use errors::VaultError;
pub use events::*;
pub use types::{
    Action, Allocation, Apr, BlendPool, Bucket, KlendReserve, KvaultRoute, Market, PendingAction,
    Provider, State,
};

use accounting::fees;
use governance::admin;
use operations::{flows, liquidity};

use common::ttl::renew_instance;
use soroban_sdk::{contract, contractimpl, contractmeta, Address, Env, Map, MuxedAddress, String};
use stellar_tokens::fungible::{
    burnable::FungibleBurnable,
    emit_transfer,
    total_supply::{FungibleTotalSupply, TotalSupply},
    Base, FungibleToken,
};
use vault_interface::{FeeConfig, ProtocolConfig, VaultParams};

contractmeta!(key = "name", val = "XOXNO Vault");
contractmeta!(key = "binver", val = env!("CARGO_PKG_VERSION"));
// Marks the end-to-end build so artifact checks can refuse it for deployment.
#[cfg(feature = "short-timelock")]
contractmeta!(key = "timelock", val = "e2e-short-sensitive-delay");

#[contract]
pub struct XoxnoVault;

#[contractimpl]
impl XoxnoVault {
    pub fn __constructor(e: Env, params: VaultParams, protocol: ProtocolConfig) {
        admin::init(&e, params, protocol);
    }

    /// Mints the fee shares accrued so far. Permissionless.
    pub fn harvest_fees(e: Env) {
        flows::accrue_and_snapshot(&e).state.save(&e);
    }

    pub fn query_asset(e: Env) -> Address {
        State::load(&e).asset
    }

    pub fn total_assets(e: Env) -> i128 {
        liquidity::holdings(&e, &State::load(&e)).assets
    }

    /// Annual rates before and after the vault fees. They change with each loan
    /// and deposit in a held market, and leave out the one-time exit fee.
    pub fn get_apr(e: Env) -> Apr {
        // APR advances the marks on this local copy only. Never save it.
        let mut state = State::load(&e);
        let earnings = liquidity::earnings(&e, &state);
        fees::apr(&e, &mut state, earnings)
    }

    pub fn get_state(e: Env) -> State {
        State::load(&e)
    }

    pub fn get_fees(e: Env) -> FeeConfig {
        State::load(&e).fees
    }

    pub fn get_pending_actions(e: Env) -> Map<u64, PendingAction> {
        storage::pending_actions(&e)
    }

    pub fn is_whitelisted(e: Env, user: Address) -> bool {
        storage::is_whitelisted(&e, &user)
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
impl FungibleBurnable for XoxnoVault {
    fn burn(e: &Env, from: Address, amount: i128) {
        before_burn(e, amount);
        TotalSupply::burn(e, &from, amount);
    }
    fn burn_from(e: &Env, spender: Address, from: Address, amount: i128) {
        before_burn(e, amount);
        TotalSupply::burn_from(e, &spender, &from, amount);
    }
}

// Burn pays no underlying. Settle fees at the old supply and preserve the
// token library's authorization, allowance, event and supply semantics.
fn before_burn(e: &Env, amount: i128) {
    if amount > 0 {
        flows::accrue_and_snapshot(e).state.save(e);
    } else {
        renew_instance(e);
    }
}

#[cfg(test)]
#[path = "../tests/unit.rs"]
mod unit;
