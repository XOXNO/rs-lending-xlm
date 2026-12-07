//! Stand-in for `contracts/controller/src/storage/`.
//! `with_flash_guard` is verbatim from `contracts/controller/src/storage/account.rs`;
//! storage reads/writes are opaque to Charon.
use common::types::{Account, PositionLimits};
use soroban_sdk::{Address, Env};

pub(crate) fn get_account(_env: &Env, _account_id: u64) -> Account {
    unimplemented!("account storage")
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
