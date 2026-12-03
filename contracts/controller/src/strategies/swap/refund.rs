use soroban_sdk::{token, Address, Env};

use super::settlement;

/// Refunds the unused authorized router input to the designated beneficiary.
pub(super) fn refund_router_input(
    env: &Env,
    token_in_client: &token::Client<'_>,
    controller: &Address,
    refund_to: &Address,
    amount_in: i128,
    in_before: i128,
    in_after: i128,
) {
    let leftover = settlement::remaining_router_input(env, amount_in, in_before, in_after);
    if leftover > 0 {
        token_in_client.transfer(controller, refund_to, &leftover);
    }
}
