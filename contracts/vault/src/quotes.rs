//! Views that quote the flows: conversions, previews, and limits.

use common::math::RatioRounding::{Ceil, Floor};
use soroban_sdk::{contractimpl, Address, Env};
use stellar_tokens::fungible::Base;

use crate::fees::{due_fees, exit_fee, gross_up, Price};
use crate::limits::exit_limit;
use crate::markets::{liquidity, totals};
use crate::types::State;
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contractimpl]
impl XoxnoVault {
    pub fn convert_to_shares(e: &Env, assets: i128) -> i128 {
        quote(e).1.to_shares(e, Floor, assets)
    }

    pub fn convert_to_assets(e: &Env, shares: i128) -> i128 {
        quote(e).1.to_assets(e, Floor, shares)
    }

    pub fn preview_deposit(e: &Env, assets: i128) -> i128 {
        quote(e).1.to_shares(e, Floor, assets)
    }

    pub fn preview_mint(e: &Env, shares: i128) -> i128 {
        quote(e).1.to_assets(e, Ceil, shares)
    }

    pub fn preview_withdraw(e: &Env, assets: i128) -> i128 {
        let (s, price, ..) = quote(e);
        price.to_shares(e, Ceil, gross_up(e, &s.fees, assets))
    }

    pub fn preview_redeem(e: &Env, shares: i128) -> i128 {
        let (s, price, ..) = quote(e);
        let gross = price.to_assets(e, Floor, shares);
        gross - exit_fee(e, &s.fees, gross)
    }

    pub fn max_deposit(e: &Env, receiver: Address) -> i128 {
        let s = State::load(e);
        let (total, backed) = totals(e, &s);
        if s.deposits_paused || !backed || !s.may_hold(e, &receiver) {
            return 0;
        }
        let room = match s.settings.tvl_cap {
            0 => i128::MAX,
            cap => (cap - total).max(0),
        };
        room.min(s.deposit_bucket.level(e, &s.settings.deposit_limit))
    }

    pub fn max_mint(e: &Env, receiver: Address) -> i128 {
        match Self::max_deposit(e, receiver) {
            i128::MAX => i128::MAX,
            assets => quote(e).1.to_shares(e, Floor, assets),
        }
    }

    pub fn max_withdraw(e: &Env, owner: Address) -> i128 {
        max_exit(e, &owner).0
    }

    pub fn max_redeem(e: &Env, owner: Address) -> i128 {
        max_exit(e, &owner).1
    }
}

/// State, the price of the next flow with pending fees included, and the total assets.
fn quote(e: &Env) -> (State, Price, i128) {
    let state = State::load(e);
    let (assets, _) = totals(e, &state);
    let (_, price) = due_fees(e, &state, assets);
    (state, price, assets)
}

/// Largest `(withdraw, redeem)` amounts of `owner`.
fn max_exit(e: &Env, owner: &Address) -> (i128, i128) {
    let (s, price, total) = quote(e);
    if s.withdrawals_paused(e) {
        return (0, 0);
    }
    let shares = Base::balance(e, owner);
    let gross = price.to_assets(e, Floor, shares);
    let net = gross - exit_fee(e, &s.fees, gross);
    let exits = exit_limit(e, &s.withdraw_limit, total);
    let level = s.withdraw_bucket.level(e, &exits);
    let limit = level.min(liquidity(e, &s));
    if net <= limit {
        return (net, shares);
    }
    (limit, price.to_shares(e, Floor, limit).min(shares))
}
