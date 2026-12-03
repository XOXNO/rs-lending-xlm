//! Source-checked strategy routing. The distinct-token router body remains an SDK boundary.
use crate::router_validation as validation;
use soroban_sdk::{Address, Bytes, Env};

pub(crate) type StrategySwap = Bytes;

pub(crate) fn swap_tokens(
    _env: &Env,
    _refund_to: &Address,
    _token_in: &Address,
    _amount_in: i128,
    _token_out: &Address,
    _swap: &StrategySwap,
) -> i128 {
    unimplemented!("opaque: distinct-token router call and settlement")
}

/// Passes matching assets through only with an empty route. Otherwise the function swaps.
pub(crate) fn swap_tokens_or_passthrough(
    env: &Env,
    refund_to: &Address,
    token_in: &Address,
    amount_in: i128,
    token_out: &Address,
    swap: &StrategySwap,
) -> i128 {
    if validation::use_passthrough(env, token_in, token_out, swap) {
        amount_in
    } else {
        swap_tokens(env, refund_to, token_in, amount_in, token_out, swap)
    }
}
