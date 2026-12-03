//! Token observations at the distinct read sites in the migration.
use common::errors::GenericError;
use soroban_sdk::{panic_with_error, Address, Env, Map};

#[derive(Clone, Copy)]
pub(crate) enum BalanceStage {
    BeforeDebt,
    AfterDebt,
    BeforeWithdraw,
    AfterWithdraw,
}

fn observe_balance(_env: &Env, _asset: &Address, _holder: &Address, _stage: BalanceStage) -> i128 {
    unimplemented!("opaque: token balance observation at the named source phase")
}

pub(crate) fn balance_delta_since(
    env: &Env,
    asset: &Address,
    holder: &Address,
    before: i128,
    stage: BalanceStage,
) -> i128 {
    observe_balance(env, asset, holder, stage)
        .checked_sub(before)
        .unwrap_or_else(|| panic_with_error!(env, GenericError::InternalError))
}

pub(crate) fn snapshot_balances(
    env: &Env,
    holder: &Address,
    assets: impl IntoIterator<Item = Address>,
    stage: BalanceStage,
) -> Map<Address, i128> {
    let mut snapshot = Map::new(env);
    for asset in assets {
        if snapshot.contains_key(asset.clone()) {
            continue;
        }
        let balance = observe_balance(env, &asset, holder, stage);
        snapshot.set(asset, balance);
    }
    snapshot
}
