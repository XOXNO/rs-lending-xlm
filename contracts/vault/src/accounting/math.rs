//! Shared arithmetic for share pricing, exposure limits and provider valuation.
use crate::errors::VaultError;
use common::constants::BPS;
use common::math::RatioRounding::{self, Ceil, Floor};
use soroban_sdk::{panic_with_error, Env};

/// All vault ratios have positive denominators. Two i128 factors fit in
/// the host's signed 256-bit product, including the rounding adjustment.
pub(crate) fn checked_scale(
    e: &Env,
    rounding: RatioRounding,
    amount: i128,
    num: i128,
    den: i128,
) -> Option<i128> {
    use soroban_sdk::I256;
    if den <= 0 {
        return None;
    }
    // Small ratios fit a single WASM integer division.
    if let (Ok(x), Ok(y), Ok(d)) = (
        u64::try_from(amount),
        u64::try_from(num),
        u64::try_from(den),
    ) {
        if let Some(product) = x.checked_mul(y) {
            return Some(i128::from(match rounding {
                Floor => product / d,
                Ceil => product.div_ceil(d),
            }));
        }
    }
    let wide = |n| I256::from_i128(e, n);
    let product = wide(amount).mul(&wide(num));
    // Division truncates toward zero. Bias only the side rounding away from zero.
    let adjusted = match (rounding, (amount < 0) != (num < 0)) {
        (Ceil, false) => product.add(&wide(den - 1)),
        (Floor, true) => product.sub(&wide(den - 1)),
        _ => product,
    };
    adjusted.div(&wide(den)).to_i128()
}

pub(crate) fn bps_floor(e: &Env, amount: i128, bps: u32) -> i128 {
    scale(e, Floor, amount, bps.into(), BPS)
}

pub(crate) fn scale(e: &Env, rounding: RatioRounding, amount: i128, num: i128, den: i128) -> i128 {
    checked_scale(e, rounding, amount, num, den)
        .unwrap_or_else(|| panic_with_error!(e, VaultError::MathOverflow))
}
