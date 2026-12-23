//! Fair-value pricing for two-coin StableSwap-style LP pools, solving the
//! invariant `D` via Newton-Raphson iteration on WAD-normalized reserves.

use crate::errors::OracleError;
use crate::oracle::lp::{LpLeg, LpSupply};
use crate::oracle::observation::{try_amount_to_wad, try_u256_to_i128};
use soroban_sdk::{Env, U256};

/// Number of coins the invariant computations in this module support.
const N_COINS: u32 = 2;

/// Inclusive bounds on the amplification coefficient accepted by
/// [`solve_stable_d`].
const MIN_AMP: u128 = 1;
const MAX_AMP: u128 = 1_000_000;

/// Maximum Newton-Raphson iterations attempted when solving for `D` before
/// [`solve_stable_d`] returns an error.
const MAX_D_ITERATIONS: u32 = 255;

/// Maximum WAD-normalized reserve accepted per leg by [`solve_stable_d`].
const MAX_NORMALIZED_RESERVE_WAD: u128 = 10u128.pow(34);

/// Solves the two-coin StableSwap invariant `D` for WAD-normalized reserves
/// `xa_wad` and `xb_wad` at amplification `amp`, via Newton-Raphson
/// iteration. The result does not depend on the order of the two reserves.
/// Returns `OracleError::InvalidPrice` if either reserve is not positive,
/// `amp` is outside `[MIN_AMP, MAX_AMP]`, either reserve exceeds
/// `MAX_NORMALIZED_RESERVE_WAD`, an intermediate product overflows `U256`
/// (extreme reserve imbalance), or the iteration does not converge within
/// `MAX_D_ITERATIONS` steps.
fn solve_stable_d(env: &Env, xa_wad: i128, xb_wad: i128, amp: u128) -> Result<U256, OracleError> {
    if xa_wad <= 0
        || xb_wad <= 0
        || !(MIN_AMP..=MAX_AMP).contains(&amp)
        || xa_wad as u128 > MAX_NORMALIZED_RESERVE_WAD
        || xb_wad as u128 > MAX_NORMALIZED_RESERVE_WAD
    {
        return Err(OracleError::InvalidPrice);
    }

    let n = U256::from_u32(env, N_COINS);
    let one = U256::from_u32(env, 1);
    let x_smaller = U256::from_u128(env, xa_wad.min(xb_wad) as u128);
    let x_larger = U256::from_u128(env, xa_wad.max(xb_wad) as u128);

    let sum = x_smaller.add(&x_larger);
    let ann = U256::from_u128(env, amp).mul(&n);

    let mut d = sum.clone();
    for _ in 0..MAX_D_ITERATIONS {
        let d_p = d.mul(&d).div(&x_smaller.mul(&n));
        let d_p = d_p
            .checked_mul(&d)
            .ok_or(OracleError::InvalidPrice)?
            .div(&x_larger.mul(&n));

        let d_prev = d.clone();
        let numerator = ann
            .mul(&sum)
            .add(&n.mul(&d_p))
            .checked_mul(&d)
            .ok_or(OracleError::InvalidPrice)?;
        let denominator = ann.sub(&one).mul(&d).add(&n.add(&one).mul(&d_p));
        d = numerator.div(&denominator);

        let converged = if d >= d_prev {
            d.sub(&d_prev) <= one
        } else {
            d_prev.sub(&d) <= one
        };
        if converged {
            return Ok(d);
        }
    }
    Err(OracleError::InvalidPrice)
}

/// Computes the fair-value price of one LP share, in WAD (1e18) scale, for a
/// two-coin StableSwap pool.
///
/// Converts both reserves to WAD, solves the invariant `D` via
/// [`solve_stable_d`], multiplies `D` by the lower of the two legs'
/// WAD-scaled prices, and divides by the share supply converted to WAD.
/// Returns `OracleError::InvalidPrice` if any reserve, price, or share
/// amount is not positive, if `D` fails to solve, or if the result does not
/// fit in `i128`.
pub fn fair_stable_lp_price_wad(
    env: &Env,
    a: &LpLeg,
    b: &LpLeg,
    supply: &LpSupply,
    amp: u128,
) -> Result<i128, OracleError> {
    if a.reserve <= 0
        || b.reserve <= 0
        || a.price_wad <= 0
        || b.price_wad <= 0
        || supply.total_shares <= 0
    {
        return Err(OracleError::InvalidPrice);
    }

    let xa_wad = try_amount_to_wad(a.reserve, a.decimals)?;
    let xb_wad = try_amount_to_wad(b.reserve, b.decimals)?;
    let d = solve_stable_d(env, xa_wad, xb_wad, amp)?;

    let min_price = a.price_wad.min(b.price_wad);
    let share_supply_wad = try_amount_to_wad(supply.total_shares, supply.decimals)?;
    if share_supply_wad <= 0 {
        return Err(OracleError::InvalidPrice);
    }

    let fair = d
        .mul(&U256::from_u128(env, min_price as u128))
        .div(&U256::from_u128(env, share_supply_wad as u128));
    try_u256_to_i128(&fair).ok_or(OracleError::InvalidPrice)
}

#[cfg(test)]
#[path = "../../tests/oracle/lp_stable_invariant.rs"]
mod tests;
