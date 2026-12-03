//! Stand-in for `pool_seize_positions_call`
//! (`contracts/controller/src/external/pool.rs`): the cross-contract call
//! that reclassifies seized fee shares as pool revenue. Opaque (Charon
//! `--opaque`); modelled as an uninterpreted effect in `FunsExternal.lean`.

use crate::types::{HubAssetKey, PoolAmountMutation, PoolAction, PoolPositionMutation, PoolSeizeEntry, PoolSupplyEntry};
use soroban_sdk::{Address, Bytes, Env, Vec};

pub(crate) fn pool_seize_positions_call(_env: &Env, _pool_addr: &Address, _entries: &Vec<PoolSeizeEntry>) {
    unimplemented!("opaque: modelled in FunsExternal.lean")
}

pub(crate) fn pool_repay_call(
    _env: &Env,
    _pool_addr: &Address,
    _payer: &Address,
    _actions: &Vec<PoolAction>,
) -> Vec<PoolPositionMutation> {
    unimplemented!("opaque: modelled in FunsExternal.lean")
}

pub(crate) fn pool_supply_call(
    _env: &Env,
    _pool_addr: &Address,
    _entries: &Vec<PoolSupplyEntry>,
) -> Vec<PoolPositionMutation> {
    unimplemented!("opaque: Pool Supply child call")
}

pub(crate) fn pool_claim_revenue_call(
    _env: &Env,
    _pool_addr: &Address,
    _hub_asset: &HubAssetKey,
) -> PoolAmountMutation {
    unimplemented!("opaque: Pool claim-revenue child call")
}

pub(crate) fn pool_update_indexes_call(
    _env: &Env,
    _pool_addr: &Address,
    _hub_assets: &Vec<HubAssetKey>,
) {
    unimplemented!("opaque: modelled in FunsExternal.lean")
}

pub(crate) fn pool_recapitalize_call(
    _env: &Env,
    _pool_addr: &Address,
    _hub_asset: &HubAssetKey,
    _payer: &Address,
    _amount: i128,
) -> PoolAmountMutation {
    unimplemented!("opaque: modelled in FunsExternal.lean")
}

use common::types::{InterestRateModel, MarketParamsRaw};

pub(crate) fn pool_create_market_call(
    env: &Env,
    pool_addr: &Address,
    hub_id: u32,
    params: &MarketParamsRaw,
) {
    unimplemented!("opaque: Pool cross-contract call")
}

pub(crate) fn pool_update_params_call(
    env: &Env,
    pool_addr: &Address,
    hub_asset: &HubAssetKey,
    params: &InterestRateModel,
) {
    unimplemented!("opaque: Pool cross-contract call")
}

pub(crate) fn pool_flash_loan_call(
    env: &Env,
    pool_addr: &Address,
    hub_asset: &HubAssetKey,
    initiator: &Address,
    receiver: &Address,
    amount: i128,
    data: &Bytes,
) -> i128 {
    unimplemented!("opaque: typed Pool flash loan")
}

pub(crate) fn pool_borrow_call(
    _env: &Env,
    _pool_addr: &Address,
    _recipient: &Address,
    _entries: &Vec<crate::types::PoolBorrowEntry>,
) -> Vec<PoolPositionMutation> {
    unimplemented!("opaque: Pool Borrow child call")
}
