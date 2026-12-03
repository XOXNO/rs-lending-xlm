use crate::constants::{BPS, MAX_LIQUIDATION_TARGET_HF_WAD, WAD};
use crate::errors::CollateralError;
use soroban_sdk::{assert_with_error, Env};

/// Asserts that `target_hf_wad` lies in `(WAD, MAX_LIQUIDATION_TARGET_HF_WAD]`,
/// that `hf_for_max_bonus_wad` lies in `(0, target_hf_wad)`, and that
/// `bonus_factor_bps` lies in `(0, BPS]`. Panics with
/// `CollateralError::InvalidLiquidationCurve` if any check fails.
pub fn validate_liquidation_curve(
    env: &Env,
    target_hf_wad: i128,
    hf_for_max_bonus_wad: i128,
    bonus_factor_bps: u32,
) {
    assert_with_error!(
        env,
        target_hf_wad > WAD && target_hf_wad <= MAX_LIQUIDATION_TARGET_HF_WAD,
        CollateralError::InvalidLiquidationCurve
    );
    assert_with_error!(
        env,
        hf_for_max_bonus_wad > 0 && hf_for_max_bonus_wad < target_hf_wad,
        CollateralError::InvalidLiquidationCurve
    );
    assert_with_error!(
        env,
        bonus_factor_bps > 0 && i128::from(bonus_factor_bps) <= BPS,
        CollateralError::InvalidLiquidationCurve
    );
}
