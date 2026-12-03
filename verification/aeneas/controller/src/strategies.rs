use common::errors::GenericError;
use common::types::{Account, DebtPosition, HubAssetKey};
use soroban_sdk::{token, Address, Env, Vec};

use crate::context::Context;
use crate::events::{self, PositionAction};
use crate::payments::{self, refund_controller_balance_delta};
use crate::positions::{enforce_post_pool_solvency, finalize_position_flow, repay_prefunded_position, PositionSides, RepaymentRequest};
use crate::risk::totals::account_price_assets;

/// Source-adjacent boundary for Pool strategy mint and the Controller debt merge.
pub(crate) fn borrow_into_controller(
    env: &Env,
    account: &mut Account,
    hub_debt: &HubAssetKey,
    amount: i128,
    charge_fee: bool,
    action: PositionAction,
    cache: &mut Context,
) -> i128 {
    unimplemented!("typed Pool strategy debt mint and Controller merge")
}

/// Caches account and extra-asset prices before strategy funding or callbacks.
pub(crate) fn prefetch_strategy_prices(
    cache: &mut Context,
    account: &Account,
    extra_assets: &Vec<Address>,
) {
    let assets = account_price_assets(cache.env(), account, extra_assets);
    cache.fetch_prices(&assets);
}

/// Refreshes listed collateral LTV, checks solvency, health, and collateral floor, then persists
/// positions and spoke usage, removes an empty account, and emits the position batch.
pub(crate) fn strategy_finalize(
    env: &Env,
    account_id: u64,
    account: &mut Account,
    cache: &mut Context,
) {
    let _ = enforce_post_pool_solvency(env, cache, account);
    finalize_position_flow(env, account_id, account, cache, PositionSides::Both, true);
}

pub(crate) use crate::routed_strategy::{swap_tokens, swap_tokens_or_passthrough};

pub(crate) struct StrategyRepay<'a> {
    pub debt: &'a HubAssetKey,
    /// Controller funds available to transfer. The pool's receipt may differ.
    pub debt_available: i128,
    pub debt_pos: &'a DebtPosition,
    pub action: events::PositionAction,
}

pub(crate) fn repay_debt_from_controller(
    env: &Env,
    account: &mut Account,
    cache: &mut Context,
    caller: &Address,
    req: StrategyRepay<'_>,
) {
    let debt_pool_addr = cache.cached_pool_address();
    let debt_tok = token::Client::new(env, &req.debt.asset);

    let received = payments::transfer_amount_measured(
        env,
        &req.debt.asset,
        &env.current_contract_address(),
        &debt_pool_addr,
        req.debt_available,
        GenericError::InternalError,
    );

    // Snapshot after funding so only repayment refunds go to the caller.
    let controller_balance_before_repay = debt_tok.balance(&env.current_contract_address());

    repay_prefunded_position(
        env,
        account,
        &env.current_contract_address(),
        req.action,
        RepaymentRequest {
            hub_asset: req.debt,
            position: req.debt_pos,
            amount: received,
        },
        cache,
    );

    refund_controller_balance_delta(
        env,
        &req.debt.asset,
        controller_balance_before_repay,
        caller,
    );
}
