//! Extracted Controller revenue flow. These bodies are checked against
//! production; token, Pool, storage and event calls keep typed boundaries.

use common::errors::{GenericError, OracleError};
use common::types::{HubAssetKey, InterestRateModel, MarketParamsRaw};
use common::validation::require_positive_amount;
use soroban_sdk::{assert_with_error, panic_with_error, token, Address, Env, Vec};

use crate::context::Context;
use crate::external::pool::{
    pool_claim_revenue_call, pool_create_market_call, pool_recapitalize_call, pool_update_indexes_call, pool_update_params_call,
};
use crate::payments::balance_delta_since;
use crate::risk::validation;
use crate::{events, payments, storage};
use crate::events::{CreateMarketEvent, UpdateMarketParamsEvent};
use crate::spoke_config as config;

// Production constructs a one-item SDK Vec for index accrual.
macro_rules! vec {
    ($env:expr, $item:expr) => {{
        Vec::from_array($env, [$item])
    }};
}

/// Accrues indexes for each hub asset. Requires caller authorization and no flash loan.
pub(crate) fn update_indexes(env: &Env, caller: Address, assets: Vec<HubAssetKey>) {
    validation::require_authorized_caller(env, &caller);

    let mut cache = Context::new(env);
    let pool_addr = cache.cached_pool_address();
    pool_update_indexes_call(env, &pool_addr, &assets);
}

/// Claims and forwards revenue to the accumulator in input order. Returns measured controller
/// receipts. Requires caller authorization and no flash loan.
pub(crate) fn claim_revenue(env: &Env, caller: Address, assets: Vec<HubAssetKey>) -> Vec<i128> {
    validation::require_authorized_caller(env, &caller);
    let mut results = Vec::new(env);
    let mut cache = Context::new(env);
    for hub_asset in assets {
        let amount = claim_revenue_for_asset(env, &caller, &hub_asset, &mut cache);
        results.push_back(amount);
    }
    results
}

/// Transfers funds to the pool, credits the measured receipt up to the backing shortfall, and
/// refunds unused funds. Returns credited cash. Rejects flash loans.
pub(crate) fn recapitalize(
    env: &Env,
    payer: Address,
    hub_asset: HubAssetKey,
    amount: i128,
) -> i128 {
    validation::require_authorized_caller(env, &payer);
    require_positive_amount(env, amount);

    let mut cache = Context::new(env);
    let pool_addr = cache.cached_pool_address();
    // Prefund the pool and credit only its measured receipt.
    let received = payments::transfer_amount_measured(
        env,
        &hub_asset.asset,
        &payer,
        &pool_addr,
        amount,
        GenericError::AmountMustBePositive,
    );

    pool_recapitalize_call(env, &pool_addr, &hub_asset, &payer, received).actual_amount
}

/// Claims one market's revenue and forwards the measured controller receipt. Requires an
/// accumulator. Emits a revenue event only for positive receipts.
fn claim_revenue_for_asset(
    env: &Env,
    caller: &Address,
    hub_asset: &HubAssetKey,
    cache: &mut Context,
) -> i128 {
    let accumulator = storage::try_get_accumulator(env)
        .unwrap_or_else(|| panic_with_error!(env, OracleError::NoAccumulator));

    let pool_addr = cache.cached_pool_address();

    // Measure custody receipts before forwarding inexact-delivery tokens (INV-ACCT-03).
    let controller = env.current_contract_address();
    let asset = &hub_asset.asset;
    let before = token::Client::new(env, asset).balance(&controller);

    let _ = pool_claim_revenue_call(env, &pool_addr, hub_asset);

    let received = balance_delta_since(env, asset, &controller, before);

    if received > 0 {
        payments::transfer_amount_measured(
            env,
            asset,
            &controller,
            &accumulator,
            received,
            GenericError::AmountMustBePositive,
        );

        events::ClaimRevenueEvent {
            hub_id: hub_asset.hub_id,
            asset: asset.clone(),
            caller: caller.clone(),
            accumulator,
            amount: received,
        }
        .publish(env);
    }

    received
}

/// Creates a pool market in an active hub and emits its configuration. Requires `params.asset_id`
/// to match `asset`. Returns the pool address.
pub(crate) fn create_liquidity_pool(
    env: &Env,
    hub_id: u32,
    asset: Address,
    params: MarketParamsRaw,
) -> Address {
    config::require_hub_active(env, hub_id);

    assert_with_error!(env, params.asset_id == asset, GenericError::WrongToken);

    let pool_address = storage::get_pool(env);
    pool_create_market_call(env, &pool_address, hub_id, &params);

    CreateMarketEvent::from_params(hub_id, asset, pool_address.clone(), &params).publish(env);

    pool_address
}

pub(crate) use market_params_update::upgrade_liquidity_pool_params;

mod market_params_update {
    use super::*;
    use FreshPoolContext as Context;

    // The production upgrade constructs this context and performs exactly one
    // Pool lookup. Its pool_address cache starts empty and is never read again.
    struct FreshPoolContext(super::Context);

    impl FreshPoolContext {
        fn new(env: &Env) -> Self {
            Self(super::Context::new(env))
        }

        fn cached_pool_address(&mut self) -> Address {
            storage::get_pool(&self.0.env)
        }
    }

    /// Accrues indexes under the current model before replacing rate and flash-loan
    /// parameters, then emits the new configuration.
    pub(crate) fn upgrade_liquidity_pool_params(
        env: &Env,
        hub_asset: &HubAssetKey,
        params: &InterestRateModel,
    ) {
        let mut cache = Context::new(env);

        let pool_addr = cache.cached_pool_address();

        pool_update_indexes_call(env, &pool_addr, &vec![env, hub_asset.clone()]);

        pool_update_params_call(env, &pool_addr, hub_asset, params);

        UpdateMarketParamsEvent::from_rate_model(hub_asset.hub_id, hub_asset.asset.clone(), params)
            .publish(env);
    }

}
