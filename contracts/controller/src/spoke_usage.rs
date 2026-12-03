#[cfg(test)]
#[path = "../tests/spoke.rs"]
mod tests;

use common::errors::{GenericError, SpokeError};
use common::math::fp::Ray;
use common::rates::calculate_scaled_cap;
use common::types::{HubAssetKey, MarketIndexRaw, SpokeAssetConfig, SpokeUsageRaw};
use soroban_sdk::{assert_with_error, Env, Map};

use crate::storage;

#[derive(Clone, Copy)]
pub(crate) enum UsageSide {
    Supply,
    Borrow,
}

impl UsageSide {
    /// Returns this side's scaled amount (RAY) from `usage`.
    fn scaled(self, usage: &SpokeUsageRaw) -> i128 {
        match self {
            Self::Supply => usage.supplied_scaled_ray,
            Self::Borrow => usage.borrowed_scaled_ray,
        }
    }

    /// Sets this side's scaled amount (RAY) on `usage` to `value`.
    fn set_scaled(self, usage: &mut SpokeUsageRaw, value: i128) {
        match self {
            Self::Supply => usage.supplied_scaled_ray = value,
            Self::Borrow => usage.borrowed_scaled_ray = value,
        }
    }

    /// Returns this side's configured cap, in asset units, from `cfg`.
    pub(crate) fn cap(self, cfg: &SpokeAssetConfig) -> i128 {
        match self {
            Self::Supply => cfg.supply_cap,
            Self::Borrow => cfg.borrow_cap,
        }
    }

    /// Returns this side's index (supply or borrow) from `market_index`.
    pub(crate) fn index(self, market_index: &MarketIndexRaw) -> Ray {
        match self {
            Self::Supply => Ray::from(market_index.supply_index),
            Self::Borrow => Ray::from(market_index.borrow_index),
        }
    }

    /// Returns the error to raise when this side's cap is exceeded.
    fn cap_error(self) -> SpokeError {
        match self {
            Self::Supply => SpokeError::SpokeSupplyCapReached,
            Self::Borrow => SpokeError::SpokeBorrowCapReached,
        }
    }
}

/// Buffered supply and debt usage for one spoke. Persistence is explicit.
pub(crate) struct SpokeUsageContext {
    env: Env,
    spoke_id: u32,
    usage: Map<HubAssetKey, SpokeUsageRaw>,
}

impl SpokeUsageContext {
    /// Creates an empty usage cache for one spoke.
    pub(crate) fn new(env: &Env, spoke_id: u32) -> Self {
        Self {
            env: env.clone(),
            spoke_id,
            usage: Map::new(env),
        }
    }

    /// Writes every cached usage row. Retains the cache.
    pub(crate) fn persist(&self) {
        for (hub_asset, usage) in self.usage.iter() {
            storage::set_spoke_usage(&self.env, self.spoke_id, &hub_asset, &usage);
        }
    }

    /// Returns the tracked spoke ID.
    pub(crate) fn spoke_id(&self) -> u32 {
        self.spoke_id
    }

    /// Returns cached usage or loads it from storage. Absent rows remain uncached.
    fn load_usage_row(&mut self, hub_asset: &HubAssetKey) -> Option<SpokeUsageRaw> {
        if let Some(usage) = self.usage.get(hub_asset.clone()) {
            return Some(usage);
        }
        let loaded = storage::get_spoke_usage(&self.env, self.spoke_id, hub_asset)?;
        self.usage.set(hub_asset.clone(), loaded.clone());
        Some(loaded)
    }

    /// Buffers a scaled increase from stored usage, or zero for a missing row.
    /// Rejects totals above the cap converted at the supplied index.
    pub(crate) fn apply_entry(
        &mut self,
        side: UsageSide,
        hub_asset: &HubAssetKey,
        delta_scaled: Ray,
        cap: i128,
        index: Ray,
        decimals: u32,
    ) {
        let usage = self.load_usage_row(hub_asset).unwrap_or_default();
        let updated = entry_usage_row(&self.env, side, usage, delta_scaled, cap, index, decimals);
        self.usage.set(hub_asset.clone(), updated);
    }

    /// Buffers a scaled decrease. Zero deltas and missing rows are no-ops. Overflow or negative
    /// resulting usage fails.
    pub(crate) fn apply_exit(
        &mut self,
        side: UsageSide,
        hub_asset: &HubAssetKey,
        delta_scaled: Ray,
    ) {
        if delta_scaled == Ray::ZERO {
            return;
        }
        let Some(usage) = self.load_usage_row(hub_asset) else {
            return;
        };
        let updated = exit_usage_row(&self.env, side, usage, delta_scaled);
        self.usage.set(hub_asset.clone(), updated);
    }
}

/// Computes the usage row for an exit against an existing row.
fn exit_usage_row(
    env: &Env,
    side: UsageSide,
    mut usage: SpokeUsageRaw,
    delta_scaled: Ray,
) -> SpokeUsageRaw {
    let current = Ray::from(side.scaled(&usage));
    assert_with_error!(env, current >= delta_scaled, GenericError::InternalError);
    let next = current.checked_sub(env, delta_scaled);
    side.set_scaled(&mut usage, next.raw());
    usage
}

/// Computes the usage row that an accepted entry buffers for persistence.
fn entry_usage_row(
    env: &Env,
    side: UsageSide,
    mut usage: SpokeUsageRaw,
    delta_scaled: Ray,
    cap: i128,
    index: Ray,
    decimals: u32,
) -> SpokeUsageRaw {
    let next = enforce_spoke_cap(env, side, &usage, delta_scaled, cap, index, decimals);
    side.set_scaled(&mut usage, next.raw());
    usage
}

/// Adds scaled usage and enforces the asset-unit cap converted to RAY
/// with `index` and `decimals`.
fn enforce_spoke_cap(
    env: &Env,
    side: UsageSide,
    usage: &SpokeUsageRaw,
    delta_scaled: Ray,
    cap: i128,
    index: Ray,
    decimals: u32,
) -> Ray {
    let cap_scaled = calculate_scaled_cap(env, cap, decimals, index);
    let next_scaled = Ray::from(side.scaled(usage)).checked_add(env, delta_scaled);
    assert_with_error!(env, next_scaled <= cap_scaled, side.cap_error());
    next_scaled
}
