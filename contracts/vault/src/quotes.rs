//! Views that quote the flows: conversions, previews, and limits.

use common::math::RatioRounding::{Ceil, Floor};
use soroban_sdk::{contractimpl, Address, Env};
use stellar_tokens::fungible::Base;

use crate::fees::{due_fees, exit_fee, gross_up};
use crate::limits::exit_limit;
use crate::markets::{holdings, liquidity};
use crate::types::{Amounts, Snapshot, State};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contractimpl]
impl XoxnoVault {
    pub fn convert_to_shares(e: &Env, assets: i128) -> i128 {
        quote(e).price.to_shares(e, Floor, assets)
    }

    pub fn convert_to_assets(e: &Env, shares: i128) -> i128 {
        quote(e).price.to_assets(e, Floor, shares)
    }

    pub fn preview_deposit(e: &Env, assets: i128) -> i128 {
        quote(e).price.to_shares(e, Floor, assets)
    }

    pub fn preview_mint(e: &Env, shares: i128) -> i128 {
        quote(e).price.to_assets(e, Ceil, shares)
    }

    pub fn preview_withdraw(e: &Env, assets: i128) -> i128 {
        let Snapshot {
            state: s, price, ..
        } = quote(e);
        price.to_shares(e, Ceil, gross_up(e, &s.fees, assets))
    }

    pub fn preview_redeem(e: &Env, shares: i128) -> i128 {
        let Snapshot {
            state: s, price, ..
        } = quote(e);
        let gross = price.to_assets(e, Floor, shares);
        gross - exit_fee(e, &s.fees, gross)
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
            assets => quote(e).price.to_shares(e, Floor, assets),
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
    let state = State::load(e);
    let holdings = holdings(e, &state);
    let price = due_fees(e, &state, holdings.assets).price;
    Snapshot {
        state,
        price,
        holdings,
    }
}

/// Largest amounts that `owner` can withdraw or redeem now.
fn max_exit(e: &Env, owner: &Address) -> Amounts {
    let Snapshot {
        state: s,
        price,
        holdings,
    } = quote(e);
    if s.withdrawals_paused(e) {
        return Amounts {
            assets: 0,
            shares: 0,
        };
    }
    let shares = Base::balance(e, owner);
    let gross = price.to_assets(e, Floor, shares);
    let net = gross - exit_fee(e, &s.fees, gross);
    let exits = exit_limit(e, &s.withdraw_limit, holdings.assets);
    let level = s.withdraw_bucket.level(e, &exits);
    let limit = level.min(liquidity(e, &s));
    if net <= limit {
        return Amounts {
            assets: net,
            shares,
        };
    }
    Amounts {
        assets: limit,
        shares: price.to_shares(e, Floor, limit).min(shares),
    }
}
