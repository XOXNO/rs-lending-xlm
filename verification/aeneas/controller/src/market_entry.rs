//! Typed Controller market entry wrappers; parity includes the pause macro.
//! SDK argument decoding takes place before these entry bodies.

use common::types::HubAssetKey;
use soroban_sdk::{Address, Env, Vec};
use stellar_macros::when_not_paused;

use crate::markets;

#[when_not_paused]
fn update_indexes(env: Env, caller: Address, assets: Vec<HubAssetKey>) {
    markets::update_indexes(&env, caller, assets);
}

#[when_not_paused]
fn claim_revenue(env: Env, caller: Address, assets: Vec<HubAssetKey>) -> Vec<i128> {
    markets::claim_revenue(&env, caller, assets)
}
