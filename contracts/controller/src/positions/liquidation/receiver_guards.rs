//! Ordered admission checks for a loaded liquidation Credit receiver.

use common::errors::{CollateralError, GenericError, SpokeError};
use common::types::PositionMode;
use soroban_sdk::{assert_with_error, Env};

/// Rejects self-credit before loading the requested account.
pub(super) fn require_distinct(env: &Env, target_id: u64, receiver_id: u64) {
    assert_with_error!(
        env,
        receiver_id != target_id,
        CollateralError::SelfLiquidationNotAllowed
    );
}

/// A Credit receiver must belong to the target account's spoke.
pub(super) fn require_same_spoke(env: &Env, target_spoke: u32, receiver_spoke: u32) {
    assert_with_error!(
        env,
        receiver_spoke == target_spoke,
        SpokeError::SpokeMismatch
    );
}

/// A Credit receiver must use Normal mode after the spoke check passes.
pub(super) fn require_normal_mode(env: &Env, receiver_mode: PositionMode) {
    assert_with_error!(
        env,
        receiver_mode == PositionMode::Normal,
        GenericError::AccountModeMismatch
    );
}
