use common::errors::StrategyError;
use common::types::{Account, HubAssetKey};
use soroban_sdk::{assert_with_error, panic_with_error, Env};

/// Requires positive scaled debt in the borrowed market and remaining supply
/// so the flash-position flow cannot finish as an empty round trip.
pub(crate) fn require_flash_position_still_open(env: &Env, account: &Account, debt: &HubAssetKey) {
    assert_with_error!(
        env,
        !account.is_empty() && !account.debt_free(),
        StrategyError::FlashPositionClosed
    );
    let Some(pos) = account.borrow_positions.get(debt.clone()) else {
        panic_with_error!(env, StrategyError::FlashPositionClosed);
    };
    assert_with_error!(
        env,
        pos.scaled_amount > 0 && !account.supply_positions.is_empty(),
        StrategyError::FlashPositionClosed
    );
}
