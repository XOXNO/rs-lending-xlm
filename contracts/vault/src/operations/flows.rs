//! Deposits and withdrawals.

use common::math::RatioRounding::{Ceil, Floor};
use common::ttl::renew_instance;
use soroban_sdk::{assert_with_error, contractimpl, token::TokenClient, Address, Env};
use stellar_tokens::fungible::{
    burnable::emit_burn,
    total_supply::{decrease_total_supply, TotalSupply},
    Base,
};
use stellar_tokens::vault::{emit_deposit, emit_withdraw};

use crate::accounting::fees::{mint_fee, preview_accrual};
use crate::accounting::limits::exit_limit;
use crate::errors::VaultError;
use crate::events::{ExitFee, FeesAccrued};
use crate::guards::{require_positive, require_received, require_tvl_room};
use crate::operations::liquidity::{ensure_idle, holdings};
use crate::types::{Accrual, Amounts, ExitAmounts, Snapshot, State};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

/// Which side of the exchange the caller fixes.
#[derive(Clone, Copy)]
enum Exact {
    Assets(i128),
    Shares(i128),
}

impl Exact {
    fn validate(self, e: &Env) {
        let (Self::Assets(amount) | Self::Shares(amount)) = self;
        require_positive(e, amount);
    }
    fn check(self, e: &Env, assets: i128, shares: i128, bound: i128, entry: bool) {
        let ok = match (self, entry) {
            (Self::Assets(_), true) => shares >= bound,
            (Self::Shares(_), true) => assets <= bound,
            (Self::Assets(_), false) => shares <= bound,
            (Self::Shares(_), false) => assets >= bound,
        };
        assert_with_error!(e, bound >= 0 && ok, VaultError::Slippage);
    }
}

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
        Self::deposit_min(e, assets, 0, receiver, from, operator)
    }

    /// Mints exactly `shares` to `receiver` and returns the assets taken.
    pub fn mint(
        e: &Env,
        shares: i128,
        receiver: Address,
        from: Address,
        operator: Address,
    ) -> i128 {
        Self::mint_max(e, shares, i128::MAX, receiver, from, operator)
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
        Self::withdraw_max(e, assets, i128::MAX, receiver, owner, operator, false)
    }

    /// Burns exactly `shares` and returns the assets paid after the exit fee.
    pub fn redeem(
        e: &Env,
        shares: i128,
        receiver: Address,
        owner: Address,
        operator: Address,
    ) -> i128 {
        Self::redeem_min(e, shares, 0, receiver, owner, operator, false)
    }

    /// Reject a deposit that mints fewer than min_shares.
    pub fn deposit_min(
        e: &Env,
        assets: i128,
        min_shares: i128,
        receiver: Address,
        from: Address,
        operator: Address,
    ) -> i128 {
        let exact = Exact::Assets(assets);
        enter(e, &receiver, &from, &operator, exact, min_shares).shares
    }

    pub fn mint_max(
        e: &Env,
        shares: i128,
        max_assets: i128,
        receiver: Address,
        from: Address,
        operator: Address,
    ) -> i128 {
        let exact = Exact::Shares(shares);
        enter(e, &receiver, &from, &operator, exact, max_assets).assets
    }

    /// Set idle_only to refuse any withdrawal that needs to unwind a position.
    pub fn withdraw_max(
        e: &Env,
        assets: i128,
        max_shares: i128,
        receiver: Address,
        owner: Address,
        operator: Address,
        idle_only: bool,
    ) -> i128 {
        let exact = Exact::Assets(assets);
        exit(
            e, &receiver, &owner, &operator, exact, max_shares, idle_only,
        )
        .shares
    }

    /// The minimum applies to the net payment after the exit fee.
    pub fn redeem_min(
        e: &Env,
        shares: i128,
        min_assets: i128,
        receiver: Address,
        owner: Address,
        operator: Address,
        idle_only: bool,
    ) -> i128 {
        let exact = Exact::Shares(shares);
        exit(
            e, &receiver, &owner, &operator, exact, min_assets, idle_only,
        )
        .net
    }
}

/// Price the same pending fees for previews and for executed flows, without writing.
pub(crate) fn snapshot(e: &Env) -> (Snapshot, FeesAccrued) {
    let state = State::load(e);
    let holdings = holdings(e, &state);
    let Accrual { fees, price } = preview_accrual(e, &state, holdings.assets);
    let view = Snapshot {
        state,
        price,
        holdings,
    };
    (view, fees)
}

/// Accrues fees before a mutation. The caller saves the state.
pub(crate) fn accrue_and_snapshot(e: &Env) -> Snapshot {
    renew_instance(e);
    let (mut view, fees) = snapshot(e);
    fees.apply(e, &mut view.state);
    view
}

// Entry order matters. Authorize and check the gate before valuation, then
// settle pending fees and enforce bounds at that price. Mint only after the
// vault measures the full asset transfer. Allocation is a separate call.
fn enter(
    e: &Env,
    receiver: &Address,
    from: &Address,
    operator: &Address,
    exact: Exact,
    bound: i128,
) -> Amounts {
    operator.require_auth();
    exact.validate(e);
    // The gate is outside code, so it runs before the vault reads its assets.
    let s = State::load(e);
    assert_with_error!(e, !s.deposits_paused, VaultError::DepositsPaused);
    s.require_whitelisted(e, receiver);
    if from != receiver {
        s.require_whitelisted(e, from);
    }
    let Snapshot {
        state: mut s,
        price,
        holdings,
    } = accrue_and_snapshot(e);
    assert_with_error!(e, holdings.backed, VaultError::MarketNotBacked);

    let (assets, shares) = match exact {
        Exact::Assets(assets) => (assets, price.to_shares(e, Floor, assets)),
        Exact::Shares(shares) => (price.to_assets(e, Ceil, shares), shares),
    };
    require_positive(e, assets);
    require_positive(e, shares);
    exact.check(e, assets, shares, bound, true);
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

// Exit uses one post-accrual price for the burn and fee shares. Net assets
// consume withdrawal capacity. Spend any allowance and burn before unwinding
// providers. A failed payment rolls back the burn, fee shares and provider calls.
fn exit(
    e: &Env,
    receiver: &Address,
    owner: &Address,
    operator: &Address,
    exact: Exact,
    bound: i128,
    idle_only: bool,
) -> ExitAmounts {
    operator.require_auth();
    exact.validate(e);
    let Snapshot {
        state: mut s,
        price,
        holdings,
    } = accrue_and_snapshot(e);
    assert_with_error!(e, !s.withdrawals_paused(e), VaultError::WithdrawalsPaused);

    let ExitAmounts { gross, net, shares } = match exact {
        Exact::Assets(assets) => price.withdraw_amounts(e, &s.fees, assets),
        Exact::Shares(shares) => price.redeem_amounts(e, &s.fees, shares),
    };
    exact.check(e, net, shares, bound, false);
    if idle_only {
        let available = crate::providers::idle(e, &s);
        assert_with_error!(e, available >= net, VaultError::InsufficientLiquidity);
    }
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

    ensure_idle(e, &mut s, net, holdings);
    TokenClient::new(e, &s.asset).transfer(&e.current_contract_address(), receiver, &net);
    s.save(e);
    emit_withdraw(e, operator, receiver, owner, net, shares);
    ExitAmounts { gross, net, shares }
}
