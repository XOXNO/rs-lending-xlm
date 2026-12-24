//! Opaque stand-in for `contracts/controller/src/context.rs`.
use common::types::{Account, HubAssetKey, PoolSyncData, SpokeAssetConfig};
use soroban_sdk::{Address, Env, Vec};

pub(crate) struct Context<'a> {
    env: &'a Env,
}

impl<'a> Context<'a> {
    pub(crate) fn new(env: &'a Env) -> Self {
        Self { env }
    }
    pub(crate) fn env(&self) -> &'a Env {
        self.env
    }
    pub(crate) fn fetch_prices(&mut self, _assets: &Vec<Address>) {
        unimplemented!("oracle fetch")
    }
    pub(crate) fn cached_pool_address(&mut self) -> Address {
        unimplemented!("pool address")
    }
    pub(crate) fn cached_pool_sync_data(&mut self, _hub_asset: &HubAssetKey) -> PoolSyncData {
        unimplemented!("pool sync data")
    }
    pub(crate) fn require_listed_active_config(
        &mut self,
        _spoke_id: u32,
        _hub_asset: &HubAssetKey,
    ) -> SpokeAssetConfig {
        unimplemented!("spoke asset config")
    }
    pub(crate) fn persist_spoke_usage(&mut self) {
        unimplemented!("spoke usage storage")
    }
    pub(crate) fn emit_position_batch(&mut self, _account_id: u64, _account: &Account) {
        unimplemented!("position batch event")
    }
}
