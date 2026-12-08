-- Division-free floor rounding specification (`IsFloor`, `truncFloor`).
module
public import Mathlib.Tactic
@[expose] public section

namespace FixedPoint.Spec

def IsFloor (n d q : Int) : Prop :=
  if 0 < d then q * d ≤ n ∧ n < q * d + d else n ≤ q * d ∧ q * d + d < n

theorem IsFloor.unique {n d q₁ q₂ : Int} (hd : d ≠ 0)
    (h₁ : IsFloor n d q₁) (h₂ : IsFloor n d q₂) : q₁ = q₂ := by
  by_contra hne; wlog hlt : q₁ < q₂
  · exact this hd h₂ h₁ (Ne.symm hne) (by omega)
  unfold IsFloor at h₁ h₂; split_ifs at h₁ h₂ with h
  · nlinarith [mul_le_mul_of_nonneg_right (by omega : q₁ + 1 ≤ q₂) h.le]
  · nlinarith [mul_le_mul_of_nonpos_right (by omega : q₁ + 1 ≤ q₂) (by omega : d ≤ 0)]

def truncFloor (n d : Int) (inexact : Bool) : Int :=
  if inexact ∧ ((n < 0) ≠ (d < 0)) then Int.tdiv n d - 1 else Int.tdiv n d

theorem truncFloor_isFloor (n d : Int) (hd : d ≠ 0) (inexact : Bool)
    (hinex : inexact = true ↔ ¬ d ∣ n) : IsFloor n d (truncFloor n d inexact) := by
  unfold truncFloor IsFloor
  have hsum := Int.mul_tdiv_add_tmod n d
  have hlt : (Int.tmod n d).natAbs < d.natAbs :=
    Int.natAbs_tmod n d ▸ Nat.mod_lt _ (Int.natAbs_pos.mpr hd)
  have hr0 : inexact = true ↔ Int.tmod n d ≠ 0 := hinex.trans Int.dvd_iff_tmod_eq_zero.not
  have hnn : 0 ≤ n → 0 ≤ Int.tmod n d := Int.tmod_nonneg d
  have hnp : n ≤ 0 → Int.tmod n d ≤ 0 := fun h => by
    have := Int.tmod_nonneg d (Int.neg_nonneg_of_nonpos h); rw [Int.neg_tmod] at this; omega
  cases inexact with
  | false =>
    have hz : Int.tmod n d = 0 := by simpa using hr0.not.mp (by decide)
    simp only [Bool.false_eq_true, false_and, ↓reduceIte]
    rcases lt_or_gt_of_ne hd with hneg | hpos <;> split_ifs <;> constructor <;> nlinarith
  | true =>
    have hnz : Int.tmod n d ≠ 0 := hr0.mp rfl
    rcases lt_or_gt_of_ne hd with hneg | hpos <;> by_cases hn : n < 0
    · have : d < Int.tmod n d ∧ Int.tmod n d ≤ 0 := ⟨by omega, hnp hn.le⟩
      rw [ite_eq_right (by omega), ite_eq_right (by simp [hn, hneg])]; constructor <;> nlinarith
    · have : 0 < Int.tmod n d ∧ Int.tmod n d < -d := ⟨by have := hnn (by omega); omega, by omega⟩
      rw [ite_eq_right (by omega), ite_eq_left (by simp [hn, hneg])]; constructor <;> nlinarith
    · have : -d < Int.tmod n d ∧ Int.tmod n d < 0 := ⟨by omega, by have := hnp hn.le; omega⟩
      rw [ite_eq_left hpos, ite_eq_left (by simp [hn, show ¬ d < 0 by omega])]; constructor <;> nlinarith
    · have : 0 ≤ Int.tmod n d ∧ Int.tmod n d < d := ⟨hnn (by omega), by omega⟩
      rw [ite_eq_left hpos, ite_eq_right (by simp [hn, show ¬ d < 0 by omega])]; constructor <;> nlinarith

theorem emod_flag (n d : Int) : decide (Int.emod n d ≠ 0) = true ↔ ¬ d ∣ n := by
  rw [decide_eq_true_iff, Int.dvd_iff_emod_eq_zero]; exact Iff.rfl

theorem IsFloor.exists (n d : Int) (hd : d ≠ 0) : ∃ q, IsFloor n d q :=
  ⟨_, truncFloor_isFloor n d hd (decide (¬ d ∣ n)) (by simp)⟩

theorem IsFloor.neg_iff {n d f : Int} (hd : d ≠ 0) (hf : IsFloor n d f) :
    f < 0 ↔ (n ≠ 0 ∧ ((n < 0) ≠ (d < 0))) := by
  unfold IsFloor at hf
  rcases lt_or_gt_of_ne hd with hneg | hpos
  · rw [ite_eq_right (by omega)] at hf
    refine ⟨fun hf0 => ⟨by nlinarith, by simp [hneg]; nlinarith⟩, fun ⟨_, hs⟩ => ?_⟩
    have hn : 0 < n := by simp [hneg] at hs; omega
    by_contra hf0; nlinarith
  · rw [ite_eq_left hpos] at hf
    refine ⟨fun hf0 => ⟨by nlinarith, by simp [show ¬ d < 0 by omega]; nlinarith⟩, fun ⟨_, hs⟩ => ?_⟩
    have hn : n < 0 := by simp [show ¬ d < 0 by omega] at hs; omega
    by_contra hf0; nlinarith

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
