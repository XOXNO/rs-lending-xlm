//! Production market administration wrappers, expanded using the pinned Stellar macro.
use common::types::{HubAssetKey, InterestRateModel, MarketParamsRaw};
use soroban_sdk::{Address, Env};
use stellar_macros::only_owner;

use crate::{markets, positions, storage};

macro_rules! renew_then {
    ($env:ident, $body:expr) => {{
        storage::renew_controller_instance(&$env);
        $body
    }};
}

#[only_owner]
fn create_liquidity_pool(
    env: Env,
    hub_id: u32,
    asset: Address,
    params: MarketParamsRaw,
) -> Address {
    renew_then!(
        env,
        markets::create_liquidity_pool(&env, hub_id, asset, params)
    )
}

#[only_owner]
fn upgrade_liquidity_pool_params(env: Env, hub_asset: HubAssetKey, params: InterestRateModel) {
    renew_then!(
        env,
        markets::upgrade_liquidity_pool_params(&env, &hub_asset, &params)
    )
}

#[only_owner]
fn force_socialize_bad_debt(env: Env, account_id: u64) {
    renew_then!(
        env,
        positions::liquidation::process_force_socialize_bad_debt(&env, account_id)
    )
}
