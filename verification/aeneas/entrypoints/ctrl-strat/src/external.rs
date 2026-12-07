//! Opaque stand-ins for `contracts/controller/src/external/{pool,blend}.rs`.
pub(crate) mod pool {
    use common::types::{
        HubAssetKey, PoolNetSettleEntry, PoolNetSettleResult, PoolPositionMutation,
        PoolWithdrawEntry,
    };
    use soroban_sdk::{Address, Bytes, Env, Vec};

    pub(crate) fn pool_withdraw_call(
        _env: &Env,
        _pool_addr: &Address,
        _receiver: &Address,
        _is_liquidation: bool,
        _entries: &Vec<PoolWithdrawEntry>,
    ) -> Vec<PoolPositionMutation> {
        unimplemented!("pool withdraw")
    }

    pub(crate) fn pool_net_settle_call(
        _env: &Env,
        _pool_addr: &Address,
        _entry: &PoolNetSettleEntry,
    ) -> PoolNetSettleResult {
        unimplemented!("pool net settle")
    }

    pub(crate) fn pool_flash_loan_call(
        _env: &Env,
        _pool_addr: &Address,
        _hub_asset: &HubAssetKey,
        _initiator: &Address,
        _receiver: &Address,
        _amount: i128,
        _data: &Bytes,
    ) -> i128 {
        unimplemented!("pool flash loan")
    }
}

pub(crate) mod blend {
    use soroban_sdk::{Address, Env, Vec};

    pub(crate) fn blend_sweep_all(
        _env: &Env,
        _blend_pool: &Address,
        _from: &Address,
        _collateral_assets: &Vec<Address>,
        _supply_assets: &Vec<Address>,
    ) {
        unimplemented!("blend sweep")
    }

    pub(crate) fn blend_repay_all(
        _env: &Env,
        _blend_pool: &Address,
        _from: &Address,
        _debt_caps: &Vec<(Address, i128)>,
    ) {
        unimplemented!("blend repay")
    }
}
