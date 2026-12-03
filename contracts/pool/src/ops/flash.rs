//! Flash-loan flow: pays out principal, invokes the receiver callback, pulls
//! back principal plus fee, then books the fee.
//!
//! Asserts the pool token balance after principal payout, again after the
//! receiver callback (must still equal post-payout), and after principal+fee
//! collection (INV-FLASH-01).
//!
//! [`prepare`], [`terms`], [`book_fee`], and [`finalize`] are the accounting
//! helpers used by [`apply`]. Certora specs call `prepare_with_balance`,
//! [`terms`] and [`book_fee`] directly, without a token or callback model.

use common::errors::{FlashLoanError, GenericError};
use common::math::fp::{Bps, Ray};
use common::types::HubAssetKey;
use common::validation::{require_positive_amount, require_wasm_receiver};

use soroban_sdk::{
    assert_with_error, panic_with_error, token, Address, Bytes, Env, IntoVal, Symbol,
};

use crate::cache::Cache;
use crate::{events, guards, interest, ops};

/// Precomputed fee and expected pool balances for a flash loan.
pub(crate) struct FlashTerms {
    /// Protocol fee in asset units.
    pub(crate) fee: i128,
    /// Principal + fee that must be repaid.
    pub(crate) total_repayment: i128,
    /// Expected token balance after paying out the principal.
    pub(crate) balance_after_payout: i128,
    /// Expected token balance after collecting principal + fee.
    pub(crate) balance_after_repayment: i128,
}

/// Executes a full flash loan of `amount` to `receiver` and returns the fee
/// charged. Requires the market to have `is_flashloanable` set and the
/// receiver to be a WASM contract implementing `execute_flash_loan`. Books
/// the fee as protocol revenue and cash.
pub(crate) fn apply(
    env: &Env,
    hub_asset: HubAssetKey,
    initiator: Address,
    receiver: Address,
    amount: i128,
    data: Bytes,
) -> i128 {
    let mut cache = prepare(env, hub_asset, amount);
    require_wasm_receiver(env, &receiver);

    let pool = env.current_contract_address();
    let asset_id = &cache.params().asset_id;
    let asset = token::Client::new(env, asset_id);
    let mut io = SdkFlashIo {
        env,
        asset,
        asset_id,
    };
    let fee = settle(
        env,
        &mut io,
        FlashLoan {
            pool,
            initiator,
            receiver,
            amount,
            fee_bps: cache.params().flashloan_fee,
            data,
        },
    );
    finalize(env, &mut cache, fee);
    fee
}

struct FlashLoan {
    pool: Address,
    initiator: Address,
    receiver: Address,
    amount: i128,
    fee_bps: u32,
    data: Bytes,
}

/// The token and receiver calls used by settlement. Each call observes the
/// effects of preceding successful calls.
trait FlashIo {
    fn balance(&mut self, pool: &Address) -> i128;
    fn payout(&mut self, pool: &Address, receiver: &Address, amount: i128);
    fn callback(
        &mut self,
        receiver: &Address,
        initiator: Address,
        amount: i128,
        fee: i128,
        pool: &Address,
        data: Bytes,
    );
    fn allowance(&mut self, receiver: &Address, pool: &Address) -> i128;
    fn pull(&mut self, receiver: &Address, pool: &Address, amount: i128);
}

fn settle<Io: FlashIo>(env: &Env, io: &mut Io, loan: FlashLoan) -> i128 {
    let terms = terms(env, loan.amount, loan.fee_bps, io.balance(&loan.pool));
    io.payout(&loan.pool, &loan.receiver, loan.amount);
    require_flash_balance(env, io.balance(&loan.pool), terms.balance_after_payout);

    io.callback(
        &loan.receiver,
        loan.initiator,
        loan.amount,
        terms.fee,
        &loan.pool,
        loan.data,
    );

    require_flash_balance(env, io.balance(&loan.pool), terms.balance_after_payout);
    require_flash_allowance(
        env,
        io.allowance(&loan.receiver, &loan.pool),
        terms.total_repayment,
    );
    io.pull(&loan.receiver, &loan.pool, terms.total_repayment);
    require_flash_balance(env, io.balance(&loan.pool), terms.balance_after_repayment);
    terms.fee
}

/// Accrues interest, requires flash loans enabled, and requires cash reserves for `amount`.
///
/// Runs as the front half of [`apply`], before any token call or callback.
pub(crate) fn prepare(env: &Env, hub_asset: HubAssetKey, amount: i128) -> Cache {
    require_positive_amount(env, amount);

    let cache = ops::renewed_market(env, &hub_asset);
    assert_with_error!(
        env,
        cache.params().is_flashloanable,
        FlashLoanError::FlashloanNotEnabled
    );
    cache.require_reserves(amount);
    cache
}

/// Runs [`prepare`] and [`terms`] as [`apply`] does, with a caller-supplied
/// `pre_balance` in place of the live token balance.
///
/// Compiled only for unit tests and Certora specs; the deployed contract does
/// not include it.
#[cfg(any(test, feature = "certora"))]
pub(crate) fn prepare_with_balance(
    env: &Env,
    hub_asset: HubAssetKey,
    amount: i128,
    pre_balance: i128,
) -> (Cache, FlashTerms) {
    let cache = prepare(env, hub_asset, amount);
    let t = terms(env, amount, cache.params().flashloan_fee, pre_balance);
    (cache, t)
}

/// Computes fee and expected pool balances from the pre-loan token balance.
pub(crate) fn terms(env: &Env, amount: i128, fee_bps: u32, pre_balance: i128) -> FlashTerms {
    let fee = Bps::from(i128::from(fee_bps)).flash_loan_fee_on(env, amount);
    FlashTerms {
        fee,
        total_repayment: amount
            .checked_add(fee)
            .unwrap_or_else(|| panic_with_error!(env, GenericError::MathOverflow)),
        balance_after_payout: pre_balance
            .checked_sub(amount)
            .unwrap_or_else(|| panic_with_error!(env, GenericError::MathOverflow)),
        balance_after_repayment: pre_balance
            .checked_add(fee)
            .unwrap_or_else(|| panic_with_error!(env, GenericError::MathOverflow)),
    }
}

/// Credits cash and mints protocol revenue for the flash-loan fee.
pub(crate) fn book_fee(cache: &mut Cache, fee: i128) {
    let protocol_fee = Ray::from_asset(cache.env(), fee, cache.params().asset_decimals);
    interest::add_protocol_revenue(cache, protocol_fee);
    cache.credit_cash(fee);
}

/// Successful-path tail of [`apply`]: books the fee, commits the market, and emits market state.
///
/// Runs only after token balance checks confirm that principal plus fee returned.
/// Panics with `MarketCeilingReached` if the fee shares leave a market total
/// above the entry ceiling (INV-ACCT-11).
pub(crate) fn finalize(env: &Env, cache: &mut Cache, fee: i128) {
    book_fee(cache, fee);
    guards::require_within_entry_ceiling(env, cache);
    events::emit_market_state(env, cache.commit());
}

struct SdkFlashIo<'a> {
    env: &'a Env,
    asset: token::Client<'a>,
    asset_id: &'a Address,
}

impl FlashIo for SdkFlashIo<'_> {
    fn balance(&mut self, pool: &Address) -> i128 {
        self.asset.balance(pool)
    }

    fn payout(&mut self, pool: &Address, receiver: &Address, amount: i128) {
        self.asset.transfer(pool, receiver, &amount);
    }

    fn callback(
        &mut self,
        receiver: &Address,
        initiator: Address,
        amount: i128,
        fee: i128,
        pool: &Address,
        data: Bytes,
    ) {
        self.env.invoke_contract::<()>(
            receiver,
            &Symbol::new(self.env, "execute_flash_loan"),
            (
                initiator,
                self.asset_id.clone(),
                amount,
                fee,
                pool.clone(),
                data,
            )
                .into_val(self.env),
        );
    }

    fn allowance(&mut self, receiver: &Address, pool: &Address) -> i128 {
        self.asset.allowance(receiver, pool)
    }

    fn pull(&mut self, receiver: &Address, pool: &Address, amount: i128) {
        self.asset.transfer_from(pool, receiver, pool, &amount);
    }
}

fn require_flash_allowance(env: &Env, observed: i128, required: i128) {
    assert_with_error!(
        env,
        observed >= required,
        FlashLoanError::InvalidFlashloanRepay
    );
}

fn require_flash_balance(env: &Env, observed: i128, expected: i128) {
    assert_with_error!(
        env,
        observed == expected,
        FlashLoanError::InvalidFlashloanRepay
    );
}
