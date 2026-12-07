/-
Reference semantics for the proofs: exact integer statements that never
divide. `IsFloor n d q` says `q = ⌊n / d⌋`, checked as `q*d ≤ n < q*d + d`
(for `d > 0`; mirrored for `d < 0`), the same formulation the Kani harnesses
use.
-/
module
public import Mathlib.Tactic
@[expose] public section

namespace FixedPoint.Spec

/-- `q` is `⌊n / d⌋` (rounding toward negative infinity), for `d ≠ 0`. -/
def IsFloor (n d q : Int) : Prop :=
  if 0 < d then q * d ≤ n ∧ n < q * d + d else n ≤ q * d ∧ q * d + d < n

/-- The floor is unique. -/
theorem IsFloor.unique {n d q₁ q₂ : Int} (hd : d ≠ 0)
    (h₁ : IsFloor n d q₁) (h₂ : IsFloor n d q₂) : q₁ = q₂ := by
  unfold IsFloor at h₁ h₂
  rcases lt_or_gt_of_ne hd with hneg | hpos
  · rw [ite_eq_right (by omega)] at h₁ h₂
    rcases lt_trichotomy q₁ q₂ with hlt | heq | hgt
    · have : q₂ * d ≤ (q₁ + 1) * d := mul_le_mul_of_nonpos_right (by omega) (by omega)
      nlinarith
    · exact heq
    · have : q₁ * d ≤ (q₂ + 1) * d := mul_le_mul_of_nonpos_right (by omega) (by omega)
      nlinarith
  · rw [ite_eq_left hpos] at h₁ h₂
    rcases lt_trichotomy q₁ q₂ with hlt | heq | hgt
    · have : (q₁ + 1) * d ≤ q₂ * d := mul_le_mul_of_nonneg_right (by omega) (by omega)
      nlinarith
    · exact heq
    · have : (q₂ + 1) * d ≤ q₁ * d := mul_le_mul_of_nonneg_right (by omega) (by omega)
      nlinarith

/-- The candidate both production paths compute: truncating division, minus
one when the division is inexact and the operands have opposite signs. -/
def truncFloor (n d : Int) (inexact : Bool) : Int :=
  if inexact ∧ ((n < 0) ≠ (d < 0)) then Int.tdiv n d - 1 else Int.tdiv n d

/-- Core lemma: the truncation-based candidate is the floor, provided
`inexact` says exactly whether `d` divides `n`. -/
theorem truncFloor_isFloor (n d : Int) (hd : d ≠ 0) (inexact : Bool)
    (hinex : inexact = true ↔ ¬ d ∣ n) : IsFloor n d (truncFloor n d inexact) := by
  unfold truncFloor IsFloor
  have hsum : d * Int.tdiv n d + Int.tmod n d = n := Int.mul_tdiv_add_tmod n d
  have hlt : (Int.tmod n d).natAbs < d.natAbs := by
    rw [Int.natAbs_tmod]; exact Nat.mod_lt _ (Int.natAbs_pos.mpr hd)
  have hdvd : d ∣ n ↔ Int.tmod n d = 0 := Int.dvd_iff_tmod_eq_zero
  have hsign_nonneg : 0 ≤ n → 0 ≤ Int.tmod n d := fun h => Int.tmod_nonneg d h
  have hsign_nonpos : n ≤ 0 → Int.tmod n d ≤ 0 := fun h => by
    have := Int.tmod_nonneg d (Int.neg_nonneg_of_nonpos h)
    rw [Int.neg_tmod] at this
    omega
  set t := Int.tdiv n d
  set r := Int.tmod n d
  have hrabs : r < d.natAbs ∧ -r < d.natAbs := by omega
  rcases lt_or_gt_of_ne hd with hneg | hpos
  · -- d < 0
    have hdabs : (d.natAbs : Int) = -d := by omega
    rw [ite_eq_right (by omega)]
    by_cases hi : inexact = true <;> by_cases hn : n < 0
    · rw [ite_eq_right (by simp [hn, hneg])]
      constructor <;> nlinarith [hsign_nonpos (by omega)]
    · have hr : r ≠ 0 := by
        intro h0; exact (hinex.mp hi) (hdvd.mpr h0)
      rw [ite_eq_left (by simp [hi, hn, hneg])]
      have hr' : 0 < r := lt_of_le_of_ne (hsign_nonneg (by omega)) (Ne.symm hr)
      constructor <;> nlinarith
    · have hr : r = 0 := by
        by_contra h0; exact hi (hinex.mpr (fun hd' => h0 (hdvd.mp hd')))
      rw [ite_eq_right (by simp [hi])]
      constructor <;> nlinarith
    · have hr : r = 0 := by
        by_contra h0; exact hi (hinex.mpr (fun hd' => h0 (hdvd.mp hd')))
      rw [ite_eq_right (by simp [hi])]
      constructor <;> nlinarith
  · -- d > 0
    have hdabs : (d.natAbs : Int) = d := by omega
    rw [ite_eq_left hpos]
    by_cases hi : inexact = true <;> by_cases hn : n < 0
    · have hr : r ≠ 0 := by
        intro h0; exact (hinex.mp hi) (hdvd.mpr h0)
      rw [ite_eq_left (by simp [hi, hn, show ¬ d < 0 by omega])]
      have hr' : r < 0 := lt_of_le_of_ne (hsign_nonpos (by omega)) hr
      constructor <;> nlinarith
    · rw [ite_eq_right (by simp [hn, show ¬ d < 0 by omega])]
      have := hsign_nonneg (by omega)
      constructor <;> nlinarith
    · have hr : r = 0 := by
        by_contra h0; exact hi (hinex.mpr (fun hd' => h0 (hdvd.mp hd')))
      rw [ite_eq_right (by simp [hi])]
      constructor <;> nlinarith
    · have hr : r = 0 := by
        by_contra h0; exact hi (hinex.mpr (fun hd' => h0 (hdvd.mp hd')))
      rw [ite_eq_right (by simp [hi])]
      constructor <;> nlinarith

/-- `inexact` flag from the Euclidean remainder: true exactly when `d ∤ n`. -/
theorem emod_flag (n d : Int) : decide (Int.emod n d ≠ 0) = true ↔ ¬ d ∣ n := by
  rw [decide_eq_true_iff, Int.dvd_iff_emod_eq_zero]
  exact Iff.rfl

/-- Every `n` has a floor by a nonzero `d` (the truncation candidate). -/
theorem IsFloor.exists (n d : Int) (hd : d ≠ 0) : ∃ q, IsFloor n d q :=
  ⟨_, truncFloor_isFloor n d hd (decide (¬ d ∣ n)) (by simp)⟩

/-- The sign of a floor: `⌊n/d⌋ < 0` exactly when the exact quotient is
negative, that is `n ≠ 0` and `n`, `d` have opposite signs. -/
theorem IsFloor.neg_iff {n d f : Int} (hd : d ≠ 0) (hf : IsFloor n d f) :
    f < 0 ↔ (n ≠ 0 ∧ ((n < 0) ≠ (d < 0))) := by
  unfold IsFloor at hf
  rcases lt_or_gt_of_ne hd with hneg | hpos
  · rw [ite_eq_right (by omega)] at hf
    constructor
    · intro hf0
      have : 0 ≤ f * d + d := by nlinarith
      refine ⟨by omega, ?_⟩
      simp only [ne_eq, eq_iff_iff, hneg, iff_true]; omega
    · rintro ⟨hn0, hs⟩
      have hn : 0 < n := by simp [hneg] at hs; omega
      by_contra hf0
      have : f * d ≤ 0 := by nlinarith
      omega
  · rw [ite_eq_left hpos] at hf
    constructor
    · intro hf0
      have : f * d + d ≤ 0 := by nlinarith
      refine ⟨by omega, ?_⟩
      simp only [ne_eq, eq_iff_iff, show ¬ d < 0 by omega, iff_false]; omega
    · rintro ⟨hn0, hs⟩
      have hn : n < 0 := by simp [show ¬ d < 0 by omega] at hs; omega
      by_contra hf0
      have : 0 ≤ f * d := by nlinarith
      omega

/-- Flooring twice is flooring once by the product of the divisors:
`⌊⌊n/a⌋/b⌋ = ⌊n/(a*b)⌋` for `a, b > 0`. -/
theorem IsFloor.nest {n a b m r : Int} (ha : 0 < a) (hb : 0 < b)
    (h1 : IsFloor n a m) (h2 : IsFloor m b r) : IsFloor n (a * b) r := by
  unfold IsFloor at *
  rw [ite_eq_left ha] at h1; rw [ite_eq_left hb] at h2; rw [ite_eq_left (mul_pos ha hb)]
  obtain ⟨h1a, h1b⟩ := h1; obtain ⟨h2a, h2b⟩ := h2
  constructor
  · have : r * b * a ≤ m * a := mul_le_mul_of_nonneg_right h2a (by omega)
    nlinarith
  · have : (m + 1) * a ≤ (r * b + b) * a := mul_le_mul_of_nonneg_right (by omega) (by omega)
    nlinarith

/-- Dividing by one is exact (floor). -/
theorem isFloor_one (a : Int) : IsFloor a 1 a := by unfold IsFloor; simp

/-- Truncating division of a non-negative value by a positive divisor is the floor. -/
theorem tdiv_isFloor_of_nonneg (a p : Int) (hp : 0 < p) (ha : 0 ≤ a) :
    IsFloor a p (Int.tdiv a p) := by
  have := truncFloor_isFloor a p (by omega) (decide (¬ p ∣ a)) (by simp)
  unfold truncFloor at this
  rwa [ite_eq_right (by simp; omega)] at this

/-- When `0 ≤ a < p`, the floor of `a / p` is 0. -/
theorem isFloor_zero_of_small (a p : Int) (hp : 0 < p) (ha : 0 ≤ a) (hap : a < p) :
    IsFloor a p 0 := by
  unfold IsFloor; rw [ite_eq_left hp]; omega

/-- `10^k` fits `i128` exactly when `k ≤ 38`. -/
theorem pow10_lt_i128 (k : Nat) (hk : k ≤ 38) : (10 : Int) ^ k < 2 ^ 127 := by
  calc (10 : Int) ^ k ≤ 10 ^ 38 := pow_le_pow_right₀ (by norm_num) hk
    _ < 2 ^ 127 := by norm_num

/-- `10^k` exceeds the `i128` range for `k ≥ 39`. -/
theorem pow10_ge_i128 (k : Nat) (hk : 39 ≤ k) : (2 : Int) ^ 127 < 10 ^ k := by
  calc (2 : Int) ^ 127 < 10 ^ 39 := by norm_num
    _ ≤ 10 ^ k := pow_le_pow_right₀ (by norm_num) hk

end FixedPoint.Spec
