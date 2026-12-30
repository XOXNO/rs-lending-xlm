//! Stand-in for `contracts/controller/src/account.rs`.
//! `AccountGuard` is verbatim; functions are opaque to Charon.
use common::math::fp::Ray;
use common::types::{Account, AccountPosition, DebtPosition, HubAssetKey, PositionMode};
use soroban_sdk::{Address, Env, Map};

use crate::context::Context;

#[derive(Clone, Copy)]
pub(crate) enum AccountGuard {
    Supply,
    Migrate,
    Multiply,
}

pub(crate) fn load_or_create_account(
    _env: &Env,
    _caller: &Address,
    _account_id: u64,
    _spoke_id: u32,
    _mode: PositionMode,
    _guard: AccountGuard,
    _cache: &mut Context,
) -> (u64, Account) {
    unimplemented!("account storage")
}

pub(crate) fn require_owner_or_delegate(
    _env: &Env,
    _account_id: u64,
    _caller: &Address,
    _owner: &Address,
) {
    unimplemented!("account auth")
}

pub(crate) fn cleanup_account_if_empty(_env: &Env, _account: &Account, _account_id: u64) {
    unimplemented!("account cleanup")
}

// The extraction shim omits Soroban's value-conversion bounds; the branch body is verbatim.
fn upsert_or_remove_position<V>(
    map: &mut Map<HubAssetKey, V>,
    hub_asset: &HubAssetKey,
    value: Option<V>,
) {
    match value {
        None => {
            map.remove(hub_asset.clone());
        }
        Some(value) => {
            map.set(hub_asset.clone(), value);
        }
    }
}

pub(crate) fn update_or_remove_supply_position(
    account: &mut Account,
    hub_asset: &HubAssetKey,
    position: &AccountPosition,
) {
    upsert_or_remove_position(
        &mut account.supply_positions,
        hub_asset,
        (position.scaled_amount != Ray::ZERO).then(|| position.into()),
    );
}

pub(crate) fn update_or_remove_debt_position(
    account: &mut Account,
    hub_asset: &HubAssetKey,
    position: &DebtPosition,
) {
    upsert_or_remove_position(
        &mut account.borrow_positions,
        hub_asset,
        (position.scaled_amount != Ray::ZERO).then(|| position.into()),
    );
}
