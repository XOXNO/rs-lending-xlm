import PoolAeneas.Proofs.Basic

open Aeneas Aeneas.Std
open FixedPoint.Spec
open pool_aeneas

namespace PoolAeneas.Proofs

private theorem le_clamped_floor (amount : I128) (nonnegative : 0 ≤ amount.val)
    (numerator denominator quotient : Int) (positive : 0 < denominator)
    (floor : IsFloor numerator denominator quotient) :
    amount.val ≤ max (-2^127) (min (2^127 - 1) quotient) ↔
      amount.val * denominator ≤ numerator := by
  have amountBound := (i128_bounds amount).2
  have clamp : amount.val ≤ max (-2^127) (min (2^127 - 1) quotient) ↔
      amount.val ≤ quotient := by
    constructor
    · intro compared
      rcases le_max_iff.mp compared with belowMin | belowClamped
      · omega
      · exact (le_min_iff.mp belowClamped).2
    · intro belowQuotient
      exact le_max_of_le_right (le_min (by omega) belowQuotient)
  rw [clamp]
  have interval : quotient * denominator ≤ numerator ∧
      numerator < (quotient + 1) * denominator := by
    unfold IsFloor at floor
    rw [ite_eq_left positive] at floor
    simpa [add_mul] using floor
  constructor
  · intro within
    exact (mul_le_mul_of_nonneg_right within positive.le).trans interval.1
  · intro within
    by_contra outside
    have next : quotient + 1 ≤ amount.val := by omega
    exact (not_lt_of_ge (within.trans'
      (mul_le_mul_of_nonneg_right next positive.le))) interval.2

/-- The saturating floor kernel in the rate-model steepness check compares
    the two rational slopes exactly for a nonnegative current rise and
    a positive next width. Saturation preserves the comparison at the kink. -/
theorem steepness_kernel_exact
    (env : Env) (rise width nextRise nextWidth : I128)
    (riseNonnegative : 0 ≤ rise.val) (nextWidthPositive : 0 < nextWidth.val) :
    math.fp_core.mul_div_floor_saturating env nextRise width nextWidth ⦃ result =>
      rise.val ≤ result.val ↔ rise.val * nextWidth.val ≤ nextRise.val * width.val ⦄ := by
  let numerator := nextRise.val * width.val
  let quotient := numerator / nextWidth.val
  have floor := isFloor_ediv numerator nextWidth.val nextWidthPositive
  apply WP.spec_mono (mul_div_floor_saturating_spec env nextRise width nextWidth (by omega))
  intro result computed
  rw [computed quotient floor]
  exact le_clamped_floor rise riseNonnegative numerator nextWidth.val quotient nextWidthPositive floor

/-- The same exact comparison applies to a proposed scaled spoke total.
    Equality at the configured cap satisfies the guard. -/
theorem scaled_cap_comparison_exact
    (env : Env) (cap index proposed : I128) (decimals : U32)
    (nonnegative : 0 ≤ proposed.val) (positive : 0 < index.val) (decimalsFit : decimals.val < 27)
    (assetFits : -2^127 ≤ cap.val * 10^(27 - decimals.val) ∧
      cap.val * 10^(27 - decimals.val) < 2^127) :
    rates.scaling.calculate_scaled_cap env cap decimals index ⦃ scaled =>
      proposed.val ≤ scaled.val ↔
        proposed.val * index.val ≤ cap.val * 10^(27 - decimals.val) * 10^27 ⦄ := by
  let numerator := cap.val * 10^(27 - decimals.val) * 10^27
  let quotient := numerator / index.val
  have floor := isFloor_ediv numerator index.val positive
  apply WP.spec_mono (calculate_scaled_cap_spec env cap decimals index decimalsFit (by omega) assetFits)
  intro scaled computed
  rw [computed quotient floor]
  exact le_clamped_floor proposed nonnegative numerator index.val quotient positive floor

end PoolAeneas.Proofs
