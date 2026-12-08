-- Division-free ordering and ratio-fit lemmas across `IsFloor`, `IsCeil`, and `IsHalfUp`.
import FixedPoint.FloorCeilSpec
import FixedPoint.HalfUpSpec
import SorobanLeanAeneas.Rounding

open FixedPoint.Spec FixedPoint.HalfUpSpec

namespace FixedPoint.Rounding

theorem isFloor_pos {n d q : Int} (hd : 0 < d) : IsFloor n d q ↔ q * d ≤ n ∧ n < q * d + d := by
  unfold IsFloor; rw [ite_eq_left hd]

theorem isCeil_pos {n d q : Int} (hd : 0 < d) : IsCeil n d q ↔ n ≤ q * d ∧ q * d < n + d := by
  unfold IsCeil; rw [ite_eq_left hd]

theorem isFloor_exists (n d : Int) (hd : 0 < d) : ∃ q, IsFloor n d q := by
  have hf := SorobanLeanAeneas.Rounding.ediv_isFloor n hd
  exact ⟨n / d, (isFloor_pos hd).mpr ⟨hf.1, by linarith [hf.2]⟩⟩

theorem isCeil_exists (n d : Int) (hd : 0 < d) : ∃ q, IsCeil n d q := by
  have hc := SorobanLeanAeneas.Rounding.ceilDiv_isCeil n hd
  exact ⟨-((-n) / d), (isCeil_pos hd).mpr ⟨hc.2, by linarith [hc.1]⟩⟩

theorem IsFloor.le_of {n d f c : Int} (hd : 0 < d) (hf : IsFloor n d f) (h : n ≤ c * d) : f ≤ c := by
  rw [isFloor_pos hd] at hf; by_contra hc
  linarith [hf.1, mul_le_mul_of_nonneg_right (by omega : c + 1 ≤ f) hd.le]

theorem IsCeil.ge_of {n d f c : Int} (hd : 0 < d) (hc : IsCeil n d c) (h : f * d ≤ n) : f ≤ c := by
  rw [isCeil_pos hd] at hc; by_contra hh
  linarith [hc.2, mul_le_mul_of_nonneg_right (by omega : c + 1 ≤ f) hd.le]

theorem IsHalfUp.le_of {n d h c : Int} (hd : 0 < d) (hh : IsHalfUp n d h) (hn : n ≤ c * d) : h ≤ c := by
  unfold IsHalfUp at hh; by_contra hc
  nlinarith [hh.1, mul_le_mul_of_nonneg_right (by omega : c + 1 ≤ h) hd.le]

theorem IsHalfUp.ge_of {n d h f : Int} (hd : 0 < d) (hh : IsHalfUp n d h) (hn : f * d ≤ n) : f ≤ h := by
  unfold IsHalfUp at hh; by_contra hc
  nlinarith [hh.2, mul_le_mul_of_nonneg_right (by omega : h + 1 ≤ f) hd.le]

theorem IsFloor.nonneg_of {n d f : Int} (hd : 0 < d) (hf : IsFloor n d f) (hn : 0 ≤ n) : 0 ≤ f := by
  rw [isFloor_pos hd] at hf; by_contra h
  linarith [hf.2, mul_le_mul_of_nonneg_right (by omega : f + 1 ≤ 0) hd.le]

theorem floor_ratio_fits (x num den : Int) (hn : 0 ≤ num) (hnd : num < den)
    (hx : -2^127 ≤ x ∧ x < 2^127) :
    ∃ q, IsFloor (x * num) den q ∧ -2^127 ≤ q ∧ q < 2^127 := by
  have hd : 0 < den := by omega
  obtain ⟨q, hq⟩ := isFloor_exists (x * num) den hd
  have hlo : (-2^127 : Int) * den ≤ x * num := by
    rcases le_or_gt 0 x with hx0 | hx0
    · nlinarith
    · nlinarith [mul_le_mul_of_nonpos_left hnd.le hx0.le]
  have hhi : x * num ≤ (2^127 - 1 : Int) * den := by
    rcases le_or_gt 0 x with hx0 | hx0
    · nlinarith [mul_le_mul_of_nonneg_left hnd.le hx0]
    · nlinarith [mul_nonpos_of_nonpos_of_nonneg hx0.le hn]
  have hq' := (isFloor_pos hd).mp hq
  refine ⟨q, hq, ?_, by have := IsFloor.le_of hd hq hhi; omega⟩
  by_contra hc; nlinarith [mul_le_mul_of_nonneg_right (by omega : q + 1 ≤ -2^127) hd.le]

theorem floor_ratio_le (x num den : Int) (hx : 0 ≤ x) (hn : 0 ≤ num) (hnd : num ≤ den)
    (hd : 0 < den) {q : Int} (hq : IsFloor (x * num) den q) : 0 ≤ q ∧ q ≤ x :=
  ⟨IsFloor.nonneg_of hd hq (mul_nonneg hx hn), IsFloor.le_of hd hq (mul_le_mul_of_nonneg_left hnd hx)⟩

theorem ceil_ratio_le (x num den : Int) (hx : 0 ≤ x) (hn : 0 ≤ num) (hnd : num ≤ den)
    (hd : 0 < den) : ∃ c, IsCeil (x * num) den c ∧ 0 ≤ c ∧ c ≤ x := by
  obtain ⟨c, hc⟩ := isCeil_exists (x * num) den hd
  exact ⟨c, hc, isCeil_ratio_bounds hd hx hn hnd hc⟩

end FixedPoint.Rounding
