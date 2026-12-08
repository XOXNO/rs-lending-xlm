//! Stand-in for `contracts/controller/src/account.rs`.
//! `AccountGuard` is verbatim; functions are opaque to Charon.
use common::types::{Account, PositionMode};
use soroban_sdk::{Address, Env};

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
