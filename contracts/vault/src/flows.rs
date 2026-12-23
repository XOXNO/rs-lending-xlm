//! Deposits, withdrawals, and the views that quote them.

use common::math::RatioRounding::{Ceil, Floor};
use common::ttl::renew_instance;
use soroban_sdk::{assert_with_error, contractimpl, token::TokenClient, Address, Env};
use stellar_tokens::fungible::{
    burnable::emit_burn,
    total_supply::{decrease_total_supply, TotalSupply},
    Base,
};
use stellar_tokens::vault::{emit_deposit, emit_withdraw};

use crate::errors::VaultError;
use crate::events::ExitFee;
use crate::fees::{due_fees, exit_fee, gross_up, mint_fee, Price};
use crate::limits::exit_limit;
use crate::markets::{auto_supply, ensure_idle, liquidity, totals};
use crate::state::State;
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contractimpl]
impl XoxnoVault {
    /// Deposits `assets` of `from` and mints shares to `receiver`. An
    /// `operator` other than `from` spends its asset allowance.
    pub fn deposit(
        e: &Env,
        assets: i128,
        receiver: Address,
        from: Address,
        operator: Address,
    ) -> i128 {
        let amounts = |price: &Price| (assets, price.to_shares(e, Floor, assets));
        enter(e, &receiver, &from, &operator, amounts).1
    }

    /// Mints exactly `shares` to `receiver` and returns the assets taken.
    pub fn mint(
        e: &Env,
        shares: i128,
        receiver: Address,
        from: Address,
        operator: Address,
    ) -> i128 {
        let amounts = |price: &Price| (price.to_assets(e, Ceil, shares), shares);
        enter(e, &receiver, &from, &operator, amounts).0
    }

    /// Pays exactly `assets` to `receiver` and returns the shares burned. An
    /// `operator` other than `owner` spends its share allowance.
    pub fn withdraw(
        e: &Env,
        assets: i128,
        receiver: Address,
        owner: Address,
        operator: Address,
    ) -> i128 {
        exit(e, &receiver, &owner, &operator, |s, price| {
            let gross = gross_up(e, &s.fees, assets);
            (gross, assets, price.to_shares(e, Ceil, gross))
        })
        .1
    }

    /// Burns exactly `shares` and returns the assets paid after the exit fee.
    pub fn redeem(
        e: &Env,
        shares: i128,
        receiver: Address,
        owner: Address,
        operator: Address,
    ) -> i128 {
        exit(e, &receiver, &owner, &operator, |s, price| {
            let gross = price.to_assets(e, Floor, shares);
            (gross, gross - exit_fee(e, &s.fees, gross), shares)
        })
        .0
    }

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

/// Loads the state with fees accrued. The caller saves it. Also returns the
/// price, the total assets, and whether every market is backed.
pub(crate) fn open(e: &Env) -> (State, Price, i128, bool) {
    renew_instance(e);
    let mut state = State::load(e);
    let (assets, backed) = totals(e, &state);
    let (due, price) = due_fees(e, &state, assets);
    due.apply(e, &mut state);
    (state, price, assets, backed)
}

/// State, the price of the next flow with pending fees included, and the total assets.
fn quote(e: &Env) -> (State, Price, i128) {
    let state = State::load(e);
    let (assets, _) = totals(e, &state);
    let (_, price) = due_fees(e, &state, assets);
    (state, price, assets)
}

fn require_positive(e: &Env, amount: i128) {
    assert_with_error!(e, amount > 0, VaultError::InvalidAmount);
}

fn enter(
    e: &Env,
    receiver: &Address,
    from: &Address,
    operator: &Address,
    amounts: impl FnOnce(&Price) -> (i128, i128),
) -> (i128, i128) {
    operator.require_auth();
    let (mut s, price, total, backed) = open(e);
    assert_with_error!(e, !s.deposits_paused, VaultError::DepositsPaused);
    s.require_whitelisted(e, receiver);
    if from != receiver {
        s.require_whitelisted(e, from);
    }
    assert_with_error!(e, backed, VaultError::MarketNotBacked);

    let (assets, shares) = amounts(&price);
    require_positive(e, assets);
    require_positive(e, shares);
    let cap = s.settings.tvl_cap;
    let fits = cap == 0 || assets <= cap - total;
    assert_with_error!(e, fits, VaultError::TvlCapExceeded);
    s.deposit_bucket.take(e, &s.settings.deposit_limit, assets);
    let limit = exit_limit(e, &s.withdraw_limit, total);
    s.withdraw_bucket.give(e, &limit, assets);

    let token = TokenClient::new(e, &s.asset);
    let vault = e.current_contract_address();
    if operator == from {
        token.transfer(from, &vault, &assets);
    } else {
        token.transfer_from(operator, from, &vault, &assets);
    }
    TotalSupply::mint(e, receiver, shares);
    auto_supply(e, &mut s);
    s.save(e);
    emit_deposit(e, operator, from, receiver, assets, shares);
    (assets, shares)
}

/// `amounts` returns the gross assets, the net assets, and the shares.
fn exit(
    e: &Env,
    receiver: &Address,
    owner: &Address,
    operator: &Address,
    amounts: impl FnOnce(&State, &Price) -> (i128, i128, i128),
) -> (i128, i128) {
    operator.require_auth();
    let (mut s, price, total, _) = open(e);
    assert_with_error!(e, !s.withdrawals_paused(e), VaultError::WithdrawalsPaused);

    let (gross, assets, shares) = amounts(&s, &price);
    require_positive(e, assets);
    require_positive(e, shares);
    let limit = exit_limit(e, &s.withdraw_limit, total);
    s.withdraw_bucket.take(e, &limit, assets);
    s.deposit_bucket.give(e, &s.settings.deposit_limit, assets);

    if operator != owner {
        Base::spend_allowance(e, owner, operator, shares);
    }
    Base::update(e, Some(owner), None, shares);
    decrease_total_supply(e, shares);
    emit_burn(e, owner, shares);
    let fee = gross - assets;
    if fee > 0 {
        if !s.fees.exit_fee_to_vault {
            // The fee is paid in shares. A payout in the asset would fail for
            // a recipient that cannot hold it, and block every withdrawal.
            let fee_shares = price.to_shares(e, Floor, fee);
            mint_fee(e, &s.fees.partner_recipient, fee_shares);
        }
        ExitFee {
            owner: owner.clone(),
            assets: fee,
        }
        .publish(e);
    }

    ensure_idle(e, &mut s, assets);
    TokenClient::new(e, &s.asset).transfer(&e.current_contract_address(), receiver, &assets);
    s.save(e);
    emit_withdraw(e, operator, receiver, owner, assets, shares);
    (assets, shares)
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
