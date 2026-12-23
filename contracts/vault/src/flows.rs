//! Deposits, withdrawals, and the views that quote them.

use common::ttl::renew_instance;
use soroban_sdk::{assert_with_error, token::TokenClient, Address, Env};
use stellar_tokens::fungible::{
    burnable::emit_burn,
    total_supply::{decrease_total_supply, TotalSupply},
    Base,
};
use stellar_tokens::vault::{emit_deposit, emit_withdraw};

use crate::errors::VaultError;
use crate::events::ExitFee;
use crate::fees::{exit_fee, gross_up, mint_fee, Accrual, Price};
use crate::limits::exit_limit;
use crate::markets::{auto_supply, ensure_idle, liquidity, totals};
use crate::state::State;

/// Loads the state with fees accrued. The caller saves it.
pub(crate) fn open(e: &Env) -> (State, Price) {
    let (state, price, ..) = open_with_totals(e);
    (state, price)
}

/// Adds the assets and the backing flag from `totals`.
fn open_with_totals(e: &Env) -> (State, Price, i128, bool) {
    renew_instance(e);
    let mut state = State::load(e);
    let (assets, backed) = totals(e, &state);
    let (due, price) = Accrual::compute(e, &state, assets);
    due.apply(e, &mut state);
    (state, price, assets, backed)
}

/// Price the next flow will use, with pending fees included.
pub(crate) fn quote(e: &Env) -> Price {
    let state = State::load(e);
    Accrual::compute(e, &state, totals(e, &state).0).1
}

fn require_positive(e: &Env, amount: i128) {
    assert_with_error!(e, amount > 0, VaultError::InvalidAmount);
}

pub(crate) fn deposit(
    e: &Env,
    assets: i128,
    receiver: &Address,
    from: &Address,
    operator: &Address,
) -> i128 {
    enter(e, receiver, from, operator, |price| {
        (assets, price.to_shares_floor(e, assets))
    })
    .1
}

pub(crate) fn mint(
    e: &Env,
    shares: i128,
    receiver: &Address,
    from: &Address,
    operator: &Address,
) -> i128 {
    enter(e, receiver, from, operator, |price| {
        (price.to_assets_ceil(e, shares), shares)
    })
    .0
}

fn enter(
    e: &Env,
    receiver: &Address,
    from: &Address,
    operator: &Address,
    amounts: impl FnOnce(&Price) -> (i128, i128),
) -> (i128, i128) {
    operator.require_auth();
    let (mut s, price, total, backed) = open_with_totals(e);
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

pub(crate) fn withdraw(
    e: &Env,
    assets: i128,
    receiver: &Address,
    owner: &Address,
    operator: &Address,
) -> i128 {
    exit(e, receiver, owner, operator, |s, price| {
        let gross = gross_up(e, &s.fees, assets);
        (gross, assets, price.to_shares_ceil(e, gross))
    })
    .1
}

pub(crate) fn redeem(
    e: &Env,
    shares: i128,
    receiver: &Address,
    owner: &Address,
    operator: &Address,
) -> i128 {
    exit(e, receiver, owner, operator, |s, price| {
        let gross = price.to_assets_floor(e, shares);
        (gross, gross - exit_fee(e, &s.fees, gross), shares)
    })
    .0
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
    let (mut s, price, total, _) = open_with_totals(e);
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
            let fee_shares = price.to_shares_floor(e, fee);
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

pub(crate) fn max_deposit(e: &Env, receiver: &Address) -> i128 {
    let s = State::load(e);
    let (total, backed) = totals(e, &s);
    if s.deposits_paused || !backed || !s.may_hold(e, receiver) {
        return 0;
    }
    let room = match s.settings.tvl_cap {
        0 => i128::MAX,
        cap => (cap - total).max(0),
    };
    room.min(s.deposit_bucket.level(e, &s.settings.deposit_limit))
}

/// Largest `(withdraw, redeem)` amounts of `owner`.
pub(crate) fn max_exit(e: &Env, owner: &Address) -> (i128, i128) {
    let s = State::load(e);
    if s.withdrawals_paused(e) {
        return (0, 0);
    }
    let (total, _) = totals(e, &s);
    let price = Accrual::compute(e, &s, total).1;
    let shares = Base::balance(e, owner);
    let gross = price.to_assets_floor(e, shares);
    let net = gross - exit_fee(e, &s.fees, gross);
    let exits = exit_limit(e, &s.withdraw_limit, total);
    let level = s.withdraw_bucket.level(e, &exits);
    let limit = level.min(liquidity(e, &s));
    if net <= limit {
        return (net, shares);
    }
    (limit, price.to_shares_floor(e, limit).min(shares))
}
