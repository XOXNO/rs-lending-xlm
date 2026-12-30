//! Views that quote the flows: conversions, previews, and limits.

use crate::accounting::pricing::NO_EXIT;
use common::math::RatioRounding::{Ceil, Floor};
use soroban_sdk::{contractimpl, Address, Env};
use stellar_tokens::fungible::Base;

use crate::accounting::fees::preview_accrual;
use crate::accounting::limits::exit_limit;
use crate::operations::flows::snapshot;
use crate::operations::liquidity::{holdings, liquidity};
use crate::types::{Amounts, Snapshot, State};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contractimpl]
impl XoxnoVault {
    pub fn convert_to_shares(e: &Env, assets: i128) -> i128 {
        check_input(e, assets);
        quote(e).price.to_shares(e, Floor, assets)
    }

    pub fn convert_to_assets(e: &Env, shares: i128) -> i128 {
        check_input(e, shares);
        quote(e).price.to_assets(e, Floor, shares)
    }

    pub fn preview_deposit(e: &Env, assets: i128) -> i128 {
        Self::convert_to_shares(e, assets)
    }

    pub fn preview_mint(e: &Env, shares: i128) -> i128 {
        check_input(e, shares);
        quote(e).price.to_assets(e, Ceil, shares)
    }

    pub fn preview_withdraw(e: &Env, assets: i128) -> i128 {
        check_input(e, assets);
        let q = quote(e);
        q.price.withdraw_amounts(e, &q.state.fees, assets).shares
    }

    pub fn preview_redeem(e: &Env, shares: i128) -> i128 {
        check_input(e, shares);
        let q = quote(e);
        q.price.redeem_amounts(e, &q.state.fees, shares).net
    }

    pub fn max_deposit(e: &Env, receiver: Address) -> i128 {
        let s = State::load(e);
        let holdings = holdings(e, &s);
        if s.deposits_paused || !holdings.backed || !s.may_hold(e, &receiver) {
            return 0;
        }
        let room = match s.settings.tvl_cap {
            0 => i128::MAX,
            cap => (cap - holdings.assets).max(0),
        };
        room.min(s.deposit_bucket.level(e, &s.settings.deposit_limit))
    }

    pub fn max_mint(e: &Env, receiver: Address) -> i128 {
        match Self::max_deposit(e, receiver) {
            i128::MAX => i128::MAX,
            0 => 0,
            assets => {
                let p = quote(e).price;
                crate::accounting::math::checked_scale(e, Floor, assets, p.shares, p.assets)
                    .unwrap_or(i128::MAX)
                    .min(i128::MAX - p.shares)
            }
        }
    }

    pub fn max_withdraw(e: &Env, owner: Address) -> i128 {
        max_exit(e, &owner).assets
    }

    pub fn max_redeem(e: &Env, owner: Address) -> i128 {
        max_exit(e, &owner).shares
    }
}

/// Reads the vault as the next flow would find it, without writing.
fn quote(e: &Env) -> Snapshot {
    snapshot(e).0
}

/// Assets available for withdrawal and shares redeemable for the best payout.
fn max_exit(e: &Env, owner: &Address) -> Amounts {
    let s = State::load(e);
    if s.withdrawals_paused(e) {
        return NO_EXIT;
    }
    let (total, available) = liquidity(e, &s);
    let price = preview_accrual(e, &s, total).price;
    let shares = Base::balance(e, owner);
    let exits = exit_limit(e, &s.withdraw_limit, total);
    let level = s.withdraw_bucket.level(e, &exits);
    price.max_exit(e, &s.fees, shares, level.min(available))
}

fn check_input(e: &Env, amount: i128) {
    soroban_sdk::assert_with_error!(e, amount >= 0, crate::VaultError::InvalidAmount);
}
