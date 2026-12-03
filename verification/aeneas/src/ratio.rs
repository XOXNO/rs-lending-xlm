//! Verification entry points for the verbatim `common::math::RatioRounding` helper.
//! This crate is never linked into a protocol contract.

use soroban_sdk::Env;

pub fn checked_scale_floor(
    env: &Env,
    amount: i128,
    numerator: i128,
    denominator: i128,
) -> Option<i128> {
    crate::math::RatioRounding::Floor.checked_scale(env, amount, numerator, denominator)
}

pub fn checked_scale_ceil(
    env: &Env,
    amount: i128,
    numerator: i128,
    denominator: i128,
) -> Option<i128> {
    crate::math::RatioRounding::Ceil.checked_scale(env, amount, numerator, denominator)
}
