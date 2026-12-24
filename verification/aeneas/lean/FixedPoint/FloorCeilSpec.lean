-- Division-free ceiling rounding specification (`IsCeil`, `truncCeil`), dual to `FixedPoint.Spec.IsFloor`.
import FixedPoint.Spec

namespace FixedPoint.Spec

def IsCeil (n d q : Int) : Prop :=
  if 0 < d then n ≤ q * d ∧ q * d < n + d else q * d ≤ n ∧ n + d < q * d

private theorem isCeil_iff_isFloor_neg {n d q : Int} : IsCeil n d q ↔ IsFloor (-n) d (-q) :=
  SorobanLeanAeneas.Rounding.isCeilSigned_iff_isFloorSigned_neg

theorem IsCeil.unique {n d q₁ q₂ : Int} (hd : d ≠ 0) (h₁ : IsCeil n d q₁) (h₂ : IsCeil n d q₂) : q₁ = q₂ :=
  SorobanLeanAeneas.Rounding.IsCeilSigned.unique hd h₁ h₂

theorem IsFloor.le_IsCeil {n d f c : Int} (hd : 0 < d) (hf : IsFloor n d f) (hc : IsCeil n d c) : f ≤ c :=
  SorobanLeanAeneas.Rounding.IsFloorSigned.le_isCeilSigned hf hc

def truncCeil (n d : Int) (inexact : Bool) : Int :=
  if inexact ∧ ((n < 0) = (d < 0)) then Int.tdiv n d + 1 else Int.tdiv n d

theorem truncCeil_isCeil (n d : Int) (hd : d ≠ 0) (inexact : Bool)
    (hinex : inexact = true ↔ ¬ d ∣ n) : IsCeil n d (truncCeil n d inexact) :=
  SorobanLeanAeneas.Rounding.truncCeil_isCeilSigned n d hd inexact hinex

theorem IsCeil.exists (n d : Int) (hd : d ≠ 0) : ∃ q, IsCeil n d q :=
  ⟨_, truncCeil_isCeil n d hd (decide (¬ d ∣ n)) (by simp)⟩

theorem IsCeil.nest {n a b m r : Int} (ha : 0 < a) (hb : 0 < b)
    (h1 : IsCeil n a m) (h2 : IsCeil m b r) : IsCeil n (a * b) r :=
  isCeil_iff_isFloor_neg.mpr (IsFloor.nest ha hb (isCeil_iff_isFloor_neg.mp h1) (isCeil_iff_isFloor_neg.mp h2))

theorem isCeil_one (a : Int) : IsCeil a 1 a := by unfold IsCeil; simp

theorem tdiv_isCeil_of_neg (a p : Int) (hp : 0 < p) (ha : a < 0) : IsCeil a p (Int.tdiv a p) := by
  rw [isCeil_iff_isFloor_neg, ← Int.neg_tdiv]; exact tdiv_isFloor_of_nonneg (-a) p hp (by omega)

theorem isCeil_zero_of_small_neg (a p : Int) (hp : 0 < p) (ha : a < 0) (hap : -p < a) : IsCeil a p 0 := by
  unfold IsCeil; rw [ite_eq_left hp]; omega

theorem isCeil_one_of_small_pos (a p : Int) (hp : 0 < p) (ha : 0 < a) (hap : a < p) : IsCeil a p 1 := by
  unfold IsCeil; rw [ite_eq_left hp]; omega

theorem isCeil_ratio_bounds {x y d q : Int} (hd : 0 < d) (hx : 0 ≤ x) (hy : 0 ≤ y)
    (hyd : y ≤ d) (h : IsCeil (x * y) d q) : 0 ≤ q ∧ q ≤ x := by
  unfold IsCeil at h; rw [ite_eq_left hd] at h
  have hxy : 0 ≤ x * y := Int.mul_nonneg hx hy
  have hxyd : x * y ≤ x * d := Int.mul_le_mul_of_nonneg_left hyd hx
  exact ⟨by by_contra hc; nlinarith [Int.mul_neg_of_neg_of_pos (by omega : q < 0) hd],
    by by_contra hc; nlinarith [mul_le_mul_of_nonneg_right (by omega : x + 1 ≤ q) hd.le]⟩

end FixedPoint.Spec
