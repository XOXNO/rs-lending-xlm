//! The ordinary Repay entry and its funding loop, copied verbatim from the
//! production debt module. check_standins.py verifies both bodies.

use common::errors::GenericError;
use common::types::{Account, HubPayment, PoolAction};
use soroban_sdk::{Address, Env, Vec};

use crate::context::Context;
use crate::events;
use crate::payments;
use crate::positions::{
    apply_repay_batch, enforce_spoke_asset_flags, finalize_position_flow,
    get_debt_position_or_panic, make_pool_action, AggregatedPayments, FreezePolicy, PositionSides,
};
use crate::risk::validation;
use crate::storage;

/// Repays with the caller's measured transfers. Loads and persists debt only.
pub(crate) fn process_repay(
    env: &Env,
    caller: &Address,
    account_id: u64,
    payments_in: &Vec<HubPayment>,
) {
    validation::require_authorized_caller(env, caller);

    let aggregated = payments::aggregate_positive_payments(env, payments_in);
    let mut account = storage::get_account_borrow_only(env, account_id);
    let mut cache = Context::new(env);

    settle_repay(env, &mut account, caller, &aggregated, &mut cache);

    finalize_position_flow(
        env,
        account_id,
        &account,
        &mut cache,
        PositionSides::Debt,
        false,
    );
}

/// Funds the pool with measured transfers and repays the corresponding debts.
fn settle_repay(
    env: &Env,
    account: &mut Account,
    payer: &Address,
    aggregated: &AggregatedPayments,
    cache: &mut Context,
) {
    let pool_addr = cache.cached_pool_address();
    let mut actions: Vec<PoolAction> = Vec::new(env);
    for (hub_asset, amount) in aggregated.iter() {
        enforce_spoke_asset_flags(
            env,
            cache,
            account.spoke_id,
            &hub_asset,
            FreezePolicy::AllowOnExit,
        );
        let position = get_debt_position_or_panic(env, account, &hub_asset);
        let amount_in = payments::transfer_amount_measured(
            env,
            &hub_asset.asset,
            payer,
            &pool_addr,
            amount,
            GenericError::AmountMustBePositive,
        );
        actions.push_back(make_pool_action(&position, amount_in, hub_asset.clone()));
    }
    apply_repay_batch(
        env,
        account,
        payer,
        events::PositionAction::Repay,
        &actions,
        cache,
    );
}
