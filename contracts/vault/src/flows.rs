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
use crate::fees::{due_fees, exit_fee, gross_up, mint_fee};
use crate::guards::{
    require_backed, require_deposits_open, require_positive, require_received, require_tvl_room,
    require_withdrawals_open,
};
use crate::limits::exit_limit;
use crate::markets::{ensure_idle, holdings};
use crate::types::{Accrual, Amounts, ExitAmounts, Price, Snapshot, State};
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
        enter(e, &receiver, &from, &operator, |price| Amounts {
            assets,
            shares: price.to_shares(e, Floor, assets),
        })
        .shares
    }

    /// Mints exactly `shares` to `receiver` and returns the assets taken.
    pub fn mint(
        e: &Env,
        shares: i128,
        receiver: Address,
        from: Address,
        operator: Address,
    ) -> i128 {
        enter(e, &receiver, &from, &operator, |price| Amounts {
            assets: price.to_assets(e, Ceil, shares),
            shares,
        })
        .assets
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
            ExitAmounts {
                gross,
                net: assets,
                shares: price.to_shares(e, Ceil, gross),
            }
        })
        .shares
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
            ExitAmounts {
                gross,
                net: gross - exit_fee(e, &s.fees, gross),
                shares,
            }
        })
        .net
    }
}

/// Loads the vault and accrues the fees. The caller saves the state.
pub(crate) fn open(e: &Env) -> Snapshot {
    renew_instance(e);
    let mut state = State::load(e);
    let holdings = holdings(e, &state);
    let Accrual { fees, price } = due_fees(e, &state, holdings.assets);
    fees.apply(e, &mut state);
    Snapshot {
        state,
        price,
        holdings,
    }
}

fn enter(
    e: &Env,
    receiver: &Address,
    from: &Address,
    operator: &Address,
    amounts: impl FnOnce(&Price) -> Amounts,
) -> Amounts {
    operator.require_auth();
    // The gate is outside code, so it runs before the vault reads its assets.
    let s = State::load(e);
    require_deposits_open(e, &s);
    s.require_whitelisted(e, receiver);
    if from != receiver {
        s.require_whitelisted(e, from);
    }
    let Snapshot {
        state: mut s,
        price,
        holdings,
    } = open(e);
    require_backed(e, holdings.backed);

    let Amounts { assets, shares } = amounts(&price);
    require_positive(e, assets);
    require_positive(e, shares);
    require_tvl_room(e, &s, holdings.assets, assets);
    s.deposit_bucket.take(e, &s.settings.deposit_limit, assets);
    let limit = exit_limit(e, &s.withdraw_limit, holdings.assets);
    s.withdraw_bucket.give(e, &limit, assets);

    let token = TokenClient::new(e, &s.asset);
    let vault = e.current_contract_address();
    let before = token.balance(&vault);
    if operator == from {
        token.transfer(from, &vault, &assets);
    } else {
        token.transfer_from(operator, from, &vault, &assets);
    }
    require_received(e, token.balance(&vault) - before, assets);
    TotalSupply::mint(e, receiver, shares);
    s.save(e);
    emit_deposit(e, operator, from, receiver, assets, shares);
    Amounts { assets, shares }
}

fn exit(
    e: &Env,
    receiver: &Address,
    owner: &Address,
    operator: &Address,
    amounts: impl FnOnce(&State, &Price) -> ExitAmounts,
) -> ExitAmounts {
    operator.require_auth();
    let Snapshot {
        state: mut s,
        price,
        holdings,
    } = open(e);
    require_withdrawals_open(e, &s);

    let ExitAmounts { gross, net, shares } = amounts(&s, &price);
    require_positive(e, net);
    require_positive(e, shares);
    let limit = exit_limit(e, &s.withdraw_limit, holdings.assets);
    s.withdraw_bucket.take(e, &limit, net);
    s.deposit_bucket.give(e, &s.settings.deposit_limit, net);

    if operator != owner {
        Base::spend_allowance(e, owner, operator, shares);
    }
    Base::update(e, Some(owner), None, shares);
    decrease_total_supply(e, shares);
    emit_burn(e, owner, shares);
    let fee = gross - net;
    if fee > 0 {
        // The fee is paid in shares. A payout in the asset would fail for a
        // recipient that cannot hold it, and block every withdrawal. A fee left
        // in the price would go back in part to an owner who exits in steps.
        let fee_shares = price.to_shares(e, Floor, fee);
        mint_fee(e, &s.fees.partner_recipient, fee_shares);
        ExitFee {
            owner: owner.clone(),
            assets: fee,
        }
        .publish(e);
    }

    ensure_idle(e, &mut s, net);
    TokenClient::new(e, &s.asset).transfer(&e.current_contract_address(), receiver, &net);
    s.save(e);
    emit_withdraw(e, operator, receiver, owner, net, shares);
    ExitAmounts { gross, net, shares }
}
