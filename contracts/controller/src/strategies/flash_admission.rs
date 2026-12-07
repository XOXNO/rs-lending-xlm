use common::errors::{CollateralError, FlashLoanError};
use common::types::{HubAssetKey, PositionMode};
use soroban_sdk::{assert_with_error, Address, Env};

use crate::context::Context;

pub(super) fn require_flash_position_mode(env: &Env, mode: PositionMode) {
    assert_with_error!(
        env,
        matches!(
            mode,
            PositionMode::Multiply | PositionMode::Long | PositionMode::Short
        ),
        CollateralError::InvalidPositionMode
    );
}

pub(super) fn require_flash_position_receiver(
    env: &Env,
    receiver: &Address,
    debt: &HubAssetKey,
) -> (Address, Context) {
    let controller = env.current_contract_address();
    assert_with_error!(
        env,
        *receiver != controller,
        FlashLoanError::InvalidFlashloanReceiver
    );

    let mut cache = Context::new(env);
    let pool_addr = cache.cached_pool_address();
    assert_with_error!(
        env,
        *receiver != pool_addr,
        FlashLoanError::InvalidFlashloanReceiver
    );
    // Caller-selected receivers require flash loans to be enabled. Multiply uses the configured
    // router and does not require this flag.
    assert_with_error!(
        env,
        cache.cached_pool_sync_data(debt).params.is_flashloanable,
        FlashLoanError::FlashloanNotEnabled
    );
    (controller, cache)
}
