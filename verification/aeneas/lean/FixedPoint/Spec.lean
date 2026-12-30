-- Division-free floor rounding specification (`IsFloor`, `truncFloor`).
module
public import Mathlib.Tactic
public import SorobanLeanAeneas.RoundingSigned
@[expose] public section

namespace FixedPoint.Spec

def IsFloor (n d q : Int) : Prop :=
  if 0 < d then q * d ≤ n ∧ n < q * d + d else n ≤ q * d ∧ q * d + d < n

theorem IsFloor.unique {n d q₁ q₂ : Int} (hd : d ≠ 0)
    (h₁ : IsFloor n d q₁) (h₂ : IsFloor n d q₂) : q₁ = q₂ :=
  SorobanLeanAeneas.Rounding.IsFloorSigned.unique hd h₁ h₂

def truncFloor (n d : Int) (inexact : Bool) : Int :=
  if inexact ∧ ((n < 0) ≠ (d < 0)) then Int.tdiv n d - 1 else Int.tdiv n d

theorem truncFloor_isFloor (n d : Int) (hd : d ≠ 0) (inexact : Bool)
    (hinex : inexact = true ↔ ¬ d ∣ n) : IsFloor n d (truncFloor n d inexact) :=
  SorobanLeanAeneas.Rounding.truncFloor_isFloorSigned n d hd inexact hinex

theorem emod_flag (n d : Int) : decide (Int.emod n d ≠ 0) = true ↔ ¬ d ∣ n := by
  rw [decide_eq_true_iff, Int.dvd_iff_emod_eq_zero]; exact Iff.rfl

theorem IsFloor.exists (n d : Int) (hd : d ≠ 0) : ∃ q, IsFloor n d q :=
  ⟨_, truncFloor_isFloor n d hd (decide (¬ d ∣ n)) (by simp)⟩

theorem IsFloor.neg_iff {n d f : Int} (hd : d ≠ 0) (hf : IsFloor n d f) :
    f < 0 ↔ (n ≠ 0 ∧ ((n < 0) ≠ (d < 0))) :=
  SorobanLeanAeneas.Rounding.IsFloorSigned.neg_iff hd hf

theorem IsFloor.nest {n a b m r : Int} (ha : 0 < a) (hb : 0 < b)
    (h1 : IsFloor n a m) (h2 : IsFloor m b r) : IsFloor n (a * b) r := by
  unfold IsFloor at *; rw [ite_eq_left ha] at h1; rw [ite_eq_left hb] at h2; rw [ite_eq_left (mul_pos ha hb)]
  exact ⟨by nlinarith [mul_le_mul_of_nonneg_right h2.1 ha.le],
    by nlinarith [mul_le_mul_of_nonneg_right (by omega : m + 1 ≤ r * b + b) ha.le]⟩

theorem isFloor_one (a : Int) : IsFloor a 1 a := by unfold IsFloor; simp

theorem tdiv_isFloor_of_nonneg (a p : Int) (hp : 0 < p) (ha : 0 ≤ a) : IsFloor a p (Int.tdiv a p) := by
  have := truncFloor_isFloor a p (by omega) (decide (¬ p ∣ a)) (by simp)
  unfold truncFloor at this; rwa [ite_eq_right (by simp; omega)] at this

theorem isFloor_zero_of_small (a p : Int) (hp : 0 < p) (ha : 0 ≤ a) (hap : a < p) : IsFloor a p 0 := by
  unfold IsFloor; rw [ite_eq_left hp]; omega

theorem pow10_lt_i128 (k : Nat) (hk : k ≤ 38) : (10 : Int) ^ k < 2 ^ 127 :=
  lt_of_le_of_lt (pow_le_pow_right₀ (by norm_num) hk) (by norm_num)

theorem pow10_ge_i128 (k : Nat) (hk : 39 ≤ k) : (2 : Int) ^ 127 < 10 ^ k :=
  lt_of_lt_of_le (by norm_num) (pow_le_pow_right₀ (by norm_num) hk)

end FixedPoint.Spec
