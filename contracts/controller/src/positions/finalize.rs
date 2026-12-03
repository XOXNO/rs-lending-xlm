use common::types::Account;
use soroban_sdk::Env;

use crate::{account, context::Context, storage};

/// Which position maps a flow writes back to storage.
#[derive(Copy, Clone, PartialEq)]
pub(crate) enum PositionSides {
    Supply,
    Debt,
    Both,
}

/// Persists the selected position maps, renews account TTL, and optionally
/// removes an empty account.
pub(crate) fn persist_account_positions(
    env: &Env,
    account_id: u64,
    account: &Account,
    sides: PositionSides,
    remove_if_empty: bool,
) {
    if sides != PositionSides::Debt {
        storage::set_supply_positions(env, account_id, &account.supply_positions);
    }
    if sides != PositionSides::Supply {
        storage::set_debt_positions(env, account_id, &account.borrow_positions);
    }
    storage::renew_user_account(env, account_id);
    if remove_if_empty {
        account::cleanup_account_if_empty(env, account, account_id);
    }
}

/// Persists spoke usage and positions, then emits the position-update batch.
pub(crate) fn finalize_position_flow(
    env: &Env,
    account_id: u64,
    account: &Account,
    cache: &mut Context,
    sides: PositionSides,
    remove_if_empty: bool,
) {
    cache.persist_spoke_usage();
    persist_account_positions(env, account_id, account, sides, remove_if_empty);
    cache.emit_position_batch(account_id, account);
}
