use common::errors::GenericError;
use common::types::PositionMode;
use soroban_sdk::{assert_with_error, Env};

/// Requires the stored account mode to match the requested strategy mode.
pub(super) fn require_matching_position_mode(
    env: &Env,
    stored: PositionMode,
    requested: PositionMode,
) {
    assert_with_error!(env, stored == requested, GenericError::AccountModeMismatch);
}
