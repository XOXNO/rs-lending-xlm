//! Verbatim `contracts/pool/src/` extraction crate targeting outer pool
//! operations (`ops::flash::{prepare, terms, book_fee, finalize, apply}`,
//! `ops::market::{create, replace_rate_model, accrue}`).
#![no_std]
#![allow(dead_code, unused_imports)]

extern crate self as stellar_access;

pub mod ownable;

#[path = "../../../../../contracts/pool/src/cache/mod.rs"]
pub mod market_cache;
pub use market_cache as cache;

#[path = "../../../../../contracts/pool/src/guards.rs"]
pub mod guards;

#[path = "../../../../../contracts/pool/src/interest.rs"]
pub mod interest;

#[path = "../../../../../contracts/pool/src/ops/mod.rs"]
pub mod ops;

pub mod events;
#[path = "../../../../../contracts/pool/src/storage.rs"]
pub mod storage;
pub mod time;

/// Thin `pub` forwarding wrappers exposing `pub(crate)` production pool ops
/// to the root `entrypoints-aeneas` crate so Charon + Aeneas emit their full
/// Lean bodies unconditionally.
pub mod roots {
    use common::types::{HubAssetKey, InterestRateModel, MarketParamsRaw};
    use soroban_sdk::{Address, Bytes, Env, Vec};

    use crate::ops;

    pub fn flash_apply(
        env: &Env,
        hub_asset: HubAssetKey,
        initiator: Address,
        receiver: Address,
        amount: i128,
        data: Bytes,
    ) -> i128 {
        ops::flash::apply(env, hub_asset, initiator, receiver, amount, data)
    }
    pub fn market_create(env: &Env, hub_id: u32, params: MarketParamsRaw) {
        ops::market::create(env, hub_id, params)
    }
    pub fn market_replace_rate_model(
        env: &Env,
        hub_asset: HubAssetKey,
        model: InterestRateModel,
    ) {
        ops::market::replace_rate_model(env, hub_asset, model)
    }
    pub fn market_accrue(env: &Env, hub_assets: Vec<HubAssetKey>) {
        ops::market::accrue(env, hub_assets)
    }
}
