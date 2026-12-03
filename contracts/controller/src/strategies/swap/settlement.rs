use common::errors::StrategyError;
use soroban_sdk::{assert_with_error, Env};

/// Calculates unused router input after rejecting an increased balance or excess spend.
pub(crate) fn remaining_router_input(
    env: &Env,
    amount_in: i128,
    in_before: i128,
    in_after: i128,
) -> i128 {
    assert_with_error!(env, in_after <= in_before, StrategyError::RouterOverspend);
    let actual_spent = in_before - in_after;
    assert_with_error!(
        env,
        actual_spent <= amount_in,
        StrategyError::RouterOverspend
    );
    amount_in - actual_spent
}
