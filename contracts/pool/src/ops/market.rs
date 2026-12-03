//! Market lifecycle: creates markets, updates the rate model, and forces interest accrual.

use common::constants::RAY;
use common::errors::GenericError;
use common::ttl::renew_instance;
use common::types::{HubAssetKey, InterestRateModel, MarketParamsRaw, PoolStateRaw};

use crate::cache::Cache;
use crate::ops;
use crate::{events, interest, storage, time};
use soroban_sdk::{assert_with_error, Env, Vec};

/// Creates a new market for `(hub_id, params.asset_id)`.
///
/// Validates params, rejects duplicates, writes zeroed state with indexes at
/// RAY, and emits a market params event.
pub(crate) fn create(env: &Env, hub_id: u32, params: MarketParamsRaw) {
    renew_instance(env);
    params.verify(env);

    let hub_asset = HubAssetKey {
        hub_id,
        asset: params.asset_id.clone(),
    };
    assert_with_error!(
        env,
        !storage::market_exists(env, &hub_asset),
        GenericError::AssetAlreadySupported
    );

    storage::write_params(env, &hub_asset, &params);
    storage::write_state(env, &hub_asset, &initial_state(time::now_ms(env)));
    storage::renew_market(env, &hub_asset);

    events::emit_market_params(env, hub_id, hub_asset.asset, params);
}

fn initial_state(now: u64) -> PoolStateRaw {
    PoolStateRaw {
        supplied: 0,
        borrowed: 0,
        revenue: 0,
        borrow_index: RAY,
        supply_index: RAY,
        last_timestamp: now,
        cash: 0,
    }
}

/// Accrues interest under the old model, commits it, then replaces the interest
/// and flash-loan parameters and validates them against the stored decimals.
pub(crate) fn replace_rate_model(env: &Env, hub_asset: HubAssetKey, model: InterestRateModel) {
    ops::renewed_market(env, &hub_asset).commit();

    let params = apply_rate_model(storage::read_params(env, &hub_asset), &model);
    storage::write_params(env, &hub_asset, &params);
    params.verify(env);
    events::emit_market_params(env, hub_asset.hub_id, hub_asset.asset, params);
}

/// Replaces the curve and flash-loan settings, retaining the asset identity and decimals.
fn apply_rate_model(mut params: MarketParamsRaw, model: &InterestRateModel) -> MarketParamsRaw {
    params.max_borrow_rate = model.max_borrow_rate;
    params.base_borrow_rate = model.base_borrow_rate;
    params.slope1 = model.slope1;
    params.slope2 = model.slope2;
    params.slope3 = model.slope3;
    params.mid_utilization = model.mid_utilization;
    params.optimal_utilization = model.optimal_utilization;
    params.max_utilization = model.max_utilization;
    params.reserve_factor = model.reserve_factor;
    params.is_flashloanable = model.is_flashloanable;
    params.flashloan_fee = model.flashloan_fee;
    params
}

/// Accrues interest for each market in `hub_assets` and emits one state event
/// per market.
///
/// Always commits state so same-ledger simulation records the write footprint
/// needed if time advances before transaction inclusion.
pub(crate) fn accrue(env: &Env, hub_assets: Vec<HubAssetKey>) {
    renew_instance(env);

    for hub_asset in hub_assets.iter() {
        let mut cache = Cache::load(env, &hub_asset);
        interest::global_sync(env, &mut cache);
        events::emit_market_state(env, cache.commit());
    }
}
