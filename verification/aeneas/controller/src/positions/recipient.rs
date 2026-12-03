//! Verbatim Controller recipient guard. check_standins.py checks its source.

use crate::context::Context;
use crate::errors::FlashLoanError;
use soroban_sdk::{assert_with_error, Address, Env};

/// Rejects pool and controller recipients with `InvalidFlashloanReceiver`. Pool self-transfers
/// debit cash without moving tokens. Controller receipts would remain unclaimed by balance-delta
/// accounting.
pub(crate) fn require_external_recipient(env: &Env, cache: &mut Context, recipient: &Address) {
    let pool = cache.cached_pool_address();
    assert_with_error!(
        env,
        *recipient != env.current_contract_address() && *recipient != pool,
        FlashLoanError::InvalidFlashloanReceiver
    );
}
