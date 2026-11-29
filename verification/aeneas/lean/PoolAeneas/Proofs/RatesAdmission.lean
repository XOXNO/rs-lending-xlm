import PoolAeneas.Proofs.Basic

open Aeneas Aeneas.Std
open FixedPoint.Spec
open pool_aeneas

namespace PoolAeneas.Proofs

/-- The saturating floor kernel in the rate-model steepness check compares
    the two rational slopes exactly for a nonnegative current rise and
    a positive next width. Saturation cannot hide a drop at the kink. -/
theorem steepness_kernel_exact
    (env : Env) (rise width nextRise nextWidth : I128)
    (riseNonnegative : 0 ≤ rise.val) (nextWidthPositive : 0 < nextWidth.val) :
    math.fp_core.mul_div_floor_saturating env nextRise width nextWidth ⦃ result =>
      rise.val ≤ result.val ↔ rise.val * nextWidth.val ≤ nextRise.val * width.val ⦄ := by
  let numerator := nextRise.val * width.val
  let quotient := numerator / nextWidth.val
  have floor := isFloor_ediv numerator nextWidth.val nextWidthPositive
  apply WP.spec_mono (mul_div_floor_saturating_spec env nextRise width nextWidth (by omega))
  intro result comparison
  rw [comparison quotient floor]
  have riseBound := (i128_bounds rise).2
  have clamp : rise.val ≤ max (-2^127) (min (2^127 - 1) quotient) ↔
      rise.val ≤ quotient := by
    constructor
    · intro compared
      rcases le_max_iff.mp compared with belowMin | belowClamped
      · omega
      · exact (le_min_iff.mp belowClamped).2
    · intro belowQuotient
      exact le_max_of_le_right (le_min (by omega) belowQuotient)
  rw [clamp]
  have interval : quotient * nextWidth.val ≤ numerator ∧
      numerator < (quotient + 1) * nextWidth.val := by
    unfold IsFloor at floor
    rw [ite_eq_left nextWidthPositive] at floor
    simpa [add_mul] using floor
  constructor
  · intro within
    exact (mul_le_mul_of_nonneg_right within nextWidthPositive.le).trans interval.1
  · intro within
    by_contra outside
    have next : quotient + 1 ≤ rise.val := by omega
    exact (not_lt_of_ge (within.trans'
      (mul_le_mul_of_nonneg_right next nextWidthPositive.le))) interval.2

end PoolAeneas.Proofs
