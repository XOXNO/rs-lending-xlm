//! Stand-in for `contracts/controller/src/storage/`.
//! `with_flash_guard` and the position-map writers copy `contracts/controller/src/storage/account.rs`.
//! Other storage effects remain opaque to Charon.
use common::types::{
    Account, AccountPositionRaw, ControllerKey, DebtPositionRaw, HubAssetKey, PositionLimits,
};
use soroban_sdk::{Address, Env, Map};

pub(crate) fn get_account(_env: &Env, _account_id: u64) -> Account {
    unimplemented!("account storage")
}

pub(crate) fn set_supply_positions(
    env: &Env,
    account_id: u64,
    map: &Map<HubAssetKey, AccountPositionRaw>,
) {
    write_side_map(env, &ControllerKey::SupplyPositions(account_id), map);
}

pub(crate) fn set_debt_positions(
    env: &Env,
    account_id: u64,
    map: &Map<HubAssetKey, DebtPositionRaw>,
) {
    write_side_map(env, &ControllerKey::BorrowPositions(account_id), map);
}

// The extraction shim omits Soroban's value-conversion bounds; the branch body is verbatim.
fn write_side_map<V>(env: &Env, key: &ControllerKey, map: &Map<HubAssetKey, V>) {
    let persistent = env.storage().persistent();
    if map.is_empty() {
        persistent.remove(key);
    } else {
        persistent.set(key, map);
    }
}

pub(crate) fn renew_user_account(_env: &Env, _account_id: u64) {
    unimplemented!("account TTL")
}

pub(crate) fn get_position_limits(_env: &Env) -> PositionLimits {
    unimplemented!("position limits")
}

pub(crate) fn get_swap_aggregator(_env: &Env) -> Address {
    unimplemented!("swap aggregator addr")
}

pub(crate) fn is_blend_pool_approved(_env: &Env, _pool: &Address) -> bool {
    unimplemented!("blend approval")
}

pub(crate) fn is_flash_loan_ongoing(_env: &Env) -> bool {
    unimplemented!("flash guard flag")
}

pub(crate) fn set_flash_loan_ongoing(_env: &Env, _ongoing: bool) {
    unimplemented!("flash guard flag")
}

pub(crate) fn with_flash_guard<T>(env: &Env, f: impl FnOnce() -> T) -> T {
    let prev = is_flash_loan_ongoing(env);
    set_flash_loan_ongoing(env, true);
    let out = f();
    if !prev {
        set_flash_loan_ongoing(env, false);
    }
    out
}
