//! Model of the controller `Context` (`contracts/controller/src/context.rs`)
//! restricted to what the extracted liquidation and risk code reads: the
//! invocation's price cache and market-index cache.
//!
//! * `cached_price` is copied verbatim: it reads the price cache and aborts
//!   (`OracleNotConfigured`) when the asset has no cached price.
//! * `cached_market_index` is the production body with the pool fetch folded
//!   into one call: on a cache miss it asks the pool for the simulated
//!   current index (`external::fetch_market_index`, opaque) and caches it.
//! * `load_markets` is opaque (Charon `--opaque`); its Lean model in
//!   `lean/ControllerAeneas/FunsExternal.lean` fills the missing cache
//!   entries from the price oracle and the pool.
//! * `cached_pool_address`, `require_spoke_asset`, `apply_spoke_exit` and
//!   `record_supply_position_update` (used by `liquidation/apply.rs`) and
//!   `spoke_config` (used by `liquidation/plan.rs`) are opaque: spoke
//!   configuration, spoke usage and event buffers are an uninterpreted part
//!   of the state in the Lean model.
//!
//! Spoke usage, configuration caches, event buffers and the pool-address
//! cache of the production `Context` are not read by the extracted functions
//! and are left out. See `../docs/extraction.md`, "Context model".

use crate::errors::{OracleError, SpokeError};
use crate::events::PositionAction;
use crate::external::fetch_market_index;
use crate::math::fp::Ray;
use crate::spoke_usage::UsageSide;
use crate::storage;
use crate::types::{
    SpokeAssetConfig,
    Account, AccountPosition, AssetConfig, DebtPosition, HubAssetKey, MarketIndex, MarketIndexRaw, PriceFeed,
    PoolSyncData, PriceFeedRaw, SpokeConfig,
};
use soroban_sdk::{assert_with_error, panic_with_error, Address, Env, Map, Vec};

pub struct Context {
    pub(crate) env: Env,
    pub(crate) token_prices: Map<Address, PriceFeedRaw>,
    pub(crate) market_indexes: Map<HubAssetKey, MarketIndexRaw>,
}

impl Context {
    pub(crate) fn env(&self) -> &Env {
        &self.env
    }

    pub(crate) fn reset_spoke_context(&mut self) {
        unimplemented!("opaque: clear only the projected-out spoke caches")
    }

    /// Renews Controller instance TTL before constructing the empty cache.
    pub(crate) fn new(env: &Env) -> Self {
        storage::renew_controller_instance(env);
        Self::new_view(env)
    }

    fn new_view(env: &Env) -> Self {
        Self {
            env: env.clone(),
            token_prices: Map::new(env),
            market_indexes: Map::new(env),
        }
    }

    pub(crate) fn persist_spoke_usage(&mut self) {
        unimplemented!("opaque: buffered spoke usage writes")
    }

    pub(crate) fn emit_position_batch(&mut self, _account_id: u64, _account: &Account) {
        unimplemented!("opaque: buffered position events")
    }

    pub(crate) fn fetch_prices(&mut self, _assets: &Vec<Address>) {
        unimplemented!("opaque: price aggregator lookup")
    }

    /// Loads missing prices by token address and missing indexes by hub-asset key.
    /// Already cached values are retained. Opaque; modelled in `FunsExternal.lean`.
    pub(crate) fn load_markets(&mut self, _hub_assets: &Vec<HubAssetKey>) {
        unimplemented!("opaque: modelled in FunsExternal.lean")
    }

    /// Returns a cached index or fetches its simulated current value from the pool.
    pub(crate) fn cached_market_index(&mut self, hub_asset: &HubAssetKey) -> MarketIndex {
        if let Some(index) = self.market_indexes.get(hub_asset.clone()) {
            return (&index).into();
        }
        let index = fetch_market_index(&self.env, hub_asset);
        self.market_indexes.set(hub_asset.clone(), index.clone());
        (&index).into()
    }

    /// Returns the pool address. Opaque.
    pub(crate) fn cached_pool_address(&mut self) -> Address {
        unimplemented!("opaque: modelled in FunsExternal.lean")
    }

    /// Reads the full typed listing through the spoke-assets cache.
    pub(crate) fn cached_spoke_asset(
        &mut self,
        _spoke_id: u32,
        _hub_asset: &HubAssetKey,
    ) -> Option<SpokeAssetConfig> {
        unimplemented!("opaque: modeled typed cached listing read")
    }

    /// Returns the spoke config, loading it once per spoke context; fails if
    /// the spoke does not exist. Opaque.
    pub(crate) fn spoke_config(&mut self, _spoke_id: u32) -> SpokeConfig {
        unimplemented!("opaque: modelled in FunsExternal.lean")
    }

    pub(crate) fn cached_pool_sync_data(&mut self, _hub_asset: &HubAssetKey) -> PoolSyncData {
        unimplemented!("opaque: stored Pool sync response")
    }

    /// Checks the registered hub, projecting out the hub cache.
    pub(crate) fn require_hub_active(&mut self, _hub_id: u32) {
        unimplemented!("opaque: hub registry")
    }

    /// Returns listed risk parameters. Rejects a deprecated spoke.
    pub(crate) fn require_listed_active_config(
        &mut self,
        spoke_id: u32,
        hub_asset: &HubAssetKey,
    ) -> AssetConfig {
        self.active_spoke(spoke_id);
        self.require_spoke_asset(spoke_id, hub_asset)
    }

    /// Returns the spoke config. Rejects deprecated spokes.
    pub(crate) fn active_spoke(&mut self, spoke_id: u32) -> SpokeConfig {
        let spoke = self.spoke_config(spoke_id);
        assert_with_error!(&self.env, !spoke.is_deprecated, SpokeError::SpokeDeprecated);
        spoke
    }

    /// Returns the listed asset config; fails if it is unlisted. Opaque.
    pub(crate) fn require_spoke_asset(&mut self, _spoke_id: u32, _hub_asset: &HubAssetKey) -> AssetConfig {
        unimplemented!("opaque: modelled in FunsExternal.lean")
    }

    /// Records a spoke usage exit. Opaque.
    pub(crate) fn apply_spoke_exit(
        &mut self,
        _spoke_id: u32,
        _side: UsageSide,
        _hub_asset: &HubAssetKey,
        _delta_scaled: Ray,
    ) {
        unimplemented!("opaque: modelled in FunsExternal.lean")
    }

    pub(crate) fn apply_spoke_entry(
        &mut self,
        _spoke_id: u32,
        _side: UsageSide,
        _hub_asset: &HubAssetKey,
        _delta_scaled: Ray,
        _index: &MarketIndexRaw,
        _asset_decimals: u32,
    ) {
        unimplemented!("opaque: modelled in FunsExternal.lean")
    }

    pub(crate) fn put_market_index(&mut self, hub_asset: &HubAssetKey, index: &MarketIndexRaw) {
        self.market_indexes.set(hub_asset.clone(), index.clone());
    }

    pub(crate) fn record_debt_position_update(
        &mut self,
        _action: PositionAction,
        _hub_asset: &HubAssetKey,
        _index_ray: i128,
        _amount: i128,
        _position: &DebtPosition,
    ) {
        unimplemented!("opaque: modelled in FunsExternal.lean")
    }

    /// Buffers a supply position event delta. Opaque.
    pub(crate) fn record_supply_position_update(
        &mut self,
        _action: PositionAction,
        _hub_asset: &HubAssetKey,
        _index_ray: i128,
        _amount: i128,
        _position: &AccountPosition,
    ) {
        unimplemented!("opaque: modelled in FunsExternal.lean")
    }

    /// Returns a previously loaded price; fails if the cache has no entry.
    pub(crate) fn cached_price(&mut self, asset: &Address) -> PriceFeed {
        let raw = self
            .token_prices
            .get(asset.clone())
            .unwrap_or_else(|| panic_with_error!(&self.env, OracleError::OracleNotConfigured));
        (&raw).into()
    }
}
