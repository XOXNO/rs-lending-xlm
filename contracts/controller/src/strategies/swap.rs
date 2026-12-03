use common::token::authorize_transfer_as_current;
use common::types::StrategySwap;
use soroban_sdk::{token, Address, Env};
use swap_aggregator_interface::SwapAggregatorClient;

use crate::storage;

mod refund;
mod settlement;
mod validation;

/// Swaps through the configured router and guards its execution against reentry. Refunds unspent
/// input and returns the controller's measured output receipt.
pub(crate) fn swap_tokens(
    env: &Env,
    refund_to: &Address,
    token_in: &Address,
    amount_in: i128,
    token_out: &Address,
    swap: &StrategySwap,
) -> i128 {
    validation::require_router_input(env, amount_in, swap);

    let controller = env.current_contract_address();
    let router_addr = storage::get_swap_aggregator(env);
    let router = SwapAggregatorClient::new(env, &router_addr);
    let token_in_client = token::Client::new(env, token_in);

    // Snapshot before router execution to measure its spend and output.
    let in_before = token_in_client.balance(&controller);
    let out_before = token::Client::new(env, token_out).balance(&controller);

    // Authorize only this token transfer to this router for this exact amount.
    authorize_transfer_as_current(env, token_in, &controller, &router_addr, amount_in);

    storage::with_flash_guard(env, || {
        let _ = router.execute_strategy(&controller, &amount_in, swap);
    });

    // Reject input gains or overspending. Refund only this swap's unused input.
    let in_after = token_in_client.balance(&controller);
    refund::refund_router_input(
        env,
        &token_in_client,
        &controller,
        refund_to,
        amount_in,
        in_before,
        in_after,
    );

    validation::verify_router_output(env, token_out, out_before)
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
