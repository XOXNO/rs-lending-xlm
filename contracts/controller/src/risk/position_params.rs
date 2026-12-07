use common::math::fp::{Bps, Wad};
use common::types::{AccountPosition, AssetConfig};
use soroban_sdk::Env;

use crate::constants::THRESHOLD_UPDATE_MIN_HF_RAW;

/// Detects a lower threshold or fee, or a higher bonus, than the stored tuple.
pub(crate) fn favors_liquidator(
    position: &AccountPosition,
    effective_config: &AssetConfig,
) -> bool {
    effective_config.liquidation_threshold < position.liquidation_threshold
        || effective_config.liquidation_bonus > position.liquidation_bonus
        || effective_config.liquidation_fees < position.liquidation_fees
}

/// Checks the minimum hypothetical health needed to refresh liquidation terms.
pub(crate) fn clears_refresh_health_gate(health: Wad) -> bool {
    health >= Wad::from(THRESHOLD_UPDATE_MIN_HF_RAW)
}

/// Applies the permitted listing fields and clamps LTV under the resulting threshold.
pub(crate) fn refresh_listed_supply_params(
    env: &Env,
    mut position: AccountPosition,
    config: &AssetConfig,
    refresh_liquidation: bool,
) -> AccountPosition {
    if refresh_liquidation {
        position.liquidation_threshold = config.liquidation_threshold;
        position.liquidation_bonus = config.liquidation_bonus;
        position.liquidation_fees = config.liquidation_fees;
    }
    position.loan_to_value =
        ltv_under_stored_threshold(env, position.liquidation_threshold, config);
    position
}

/// Listed LTV to store beside `stored_threshold`, in BPS. A stored threshold
/// below the listed one lowers the LTV by the same amount, floored at zero.
/// The position then keeps the listing's `threshold - LTV` gap, so its borrow
/// limit stays below its liquidation line.
pub(super) fn ltv_under_stored_threshold(
    env: &Env,
    stored_threshold: Bps,
    config: &AssetConfig,
) -> Bps {
    let listed_ltv = config.loan_to_value;
    if stored_threshold >= config.liquidation_threshold {
        return listed_ltv;
    }
    let shortfall = config
        .liquidation_threshold
        .checked_sub(env, stored_threshold);
    if shortfall >= listed_ltv {
        return Bps::from(0);
    }
    listed_ltv.checked_sub(env, shortfall)
}
