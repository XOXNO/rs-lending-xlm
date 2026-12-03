use common::errors::{GenericError, StrategyError};
use common::validation::require_positive_amount;
use soroban_sdk::{assert_with_error, Address, Bytes, Env};

use crate::payments::balance_delta_since;

pub(super) fn require_router_input(env: &Env, amount_in: i128, swap: &Bytes) {
    require_positive_amount(env, amount_in);
    assert_with_error!(env, !swap.is_empty(), GenericError::InvalidPayments);
}

pub(super) fn use_passthrough(
    env: &Env,
    token_in: &Address,
    token_out: &Address,
    swap: &Bytes,
) -> bool {
    if token_in == token_out {
        assert_with_error!(env, swap.is_empty(), GenericError::InvalidPayments);
        true
    } else {
        false
    }
}

/// Returns the output balance increase. Rejects zero or negative receipts.
pub(super) fn verify_router_output(env: &Env, token_out: &Address, balance_before: i128) -> i128 {
    let received = balance_delta_since(
        env,
        token_out,
        &env.current_contract_address(),
        balance_before,
    );
    assert_with_error!(env, received > 0, StrategyError::NoSwapOutput);
    received
}
