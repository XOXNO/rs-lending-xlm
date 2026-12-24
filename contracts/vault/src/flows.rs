//! Deposits and withdrawals.

use common::math::RatioRounding::{Ceil, Floor};
use common::ttl::renew_instance;
use soroban_sdk::{contractimpl, token::TokenClient, Address, Env};
use stellar_tokens::fungible::{
    burnable::emit_burn,
    total_supply::{decrease_total_supply, TotalSupply},
    Base,
};
use stellar_tokens::vault::{emit_deposit, emit_withdraw};

use crate::events::ExitFee;
use crate::fees::{due_fees, exit_fee, gross_up, mint_fee, Price};
use crate::guards::{
    require_backed, require_deposits_open, require_positive, require_tvl_room,
    require_withdrawals_open,
};
use crate::limits::exit_limit;
use crate::markets::{auto_supply, ensure_idle, totals};
use crate::types::State;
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

fn enter(
    e: &Env,
    receiver: &Address,
    from: &Address,
    operator: &Address,
    amounts: impl FnOnce(&Price) -> (i128, i128),
) -> (i128, i128) {
    operator.require_auth();
    let (mut s, price, total, backed) = open(e);
    require_deposits_open(e, &s);
    s.require_whitelisted(e, receiver);
    if from != receiver {
        s.require_whitelisted(e, from);
    }
    require_backed(e, backed);

    let (assets, shares) = amounts(&price);
    require_positive(e, assets);
    require_positive(e, shares);
    require_tvl_room(e, &s, total, assets);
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
    require_withdrawals_open(e, &s);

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
