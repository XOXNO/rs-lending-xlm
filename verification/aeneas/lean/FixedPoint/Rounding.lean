/-
Division-free facts relating floor, half-up and ceiling quotients by a
positive divisor, plus ratio-fit/bound helpers for `[0, x]` scaling.
Every statement is about `IsFloor`, `IsCeil` and `IsHalfUp`; nothing here
mentions generated code.
-/
import FixedPoint.FloorCeilSpec
import FixedPoint.HalfUpSpec

open FixedPoint.Spec FixedPoint.HalfUpSpec

namespace FixedPoint.Rounding

theorem isFloor_pos {n d q : Int} (hd : 0 < d) :
    IsFloor n d q ↔ q * d ≤ n ∧ n < q * d + d := by
  unfold IsFloor; rw [ite_eq_left hd]

theorem isCeil_pos {n d q : Int} (hd : 0 < d) :
    IsCeil n d q ↔ n ≤ q * d ∧ q * d < n + d := by
  unfold IsCeil; rw [ite_eq_left hd]

/-- The floor exists (it is `Int.ediv`). -/
theorem isFloor_exists (n d : Int) (hd : 0 < d) : ∃ q, IsFloor n d q := by
  refine ⟨n / d, (isFloor_pos hd).mpr ⟨Int.ediv_mul_le n (by omega), ?_⟩⟩
  have := Int.lt_ediv_add_one_mul_self n hd
  linarith

/-- The ceiling exists (it is `-((-n) / d)`). -/
theorem isCeil_exists (n d : Int) (hd : 0 < d) : ∃ q, IsCeil n d q := by
  obtain ⟨f, hf⟩ := isFloor_exists (-n) d hd
  rw [isFloor_pos hd] at hf
  exact ⟨-f, (isCeil_pos hd).mpr ⟨by linarith [hf.1], by linarith [hf.2]⟩⟩

/-- A floor is at most any `c` with `n ≤ c*d`. -/
theorem IsFloor.le_of {n d f c : Int} (hd : 0 < d) (hf : IsFloor n d f) (h : n ≤ c * d) :
    f ≤ c := by
  rw [isFloor_pos hd] at hf
  by_contra hc
  have : (c + 1) * d ≤ f * d := mul_le_mul_of_nonneg_right (by omega) (by omega)
  linarith [hf.1]

/-- A ceiling is at least any `f` with `f*d ≤ n`. -/
theorem IsCeil.ge_of {n d f c : Int} (hd : 0 < d) (hc : IsCeil n d c) (h : f * d ≤ n) :
    f ≤ c := by
  rw [isCeil_pos hd] at hc
  by_contra hh
  have : (c + 1) * d ≤ f * d := mul_le_mul_of_nonneg_right (by omega) (by omega)
  linarith [hc.2]

/-- A half-up quotient is at most any `c` with `n ≤ c*d`. -/
theorem IsHalfUp.le_of {n d h c : Int} (hd : 0 < d) (hh : IsHalfUp n d h) (hn : n ≤ c * d) :
    h ≤ c := by
  unfold IsHalfUp at hh
  by_contra hc
  have : (c + 1) * d ≤ h * d := mul_le_mul_of_nonneg_right (by omega) (by omega)
  nlinarith [hh.1]

/-- A half-up quotient is at least any `f` with `f*d ≤ n`. -/
theorem IsHalfUp.ge_of {n d h f : Int} (hd : 0 < d) (hh : IsHalfUp n d h) (hn : f * d ≤ n) :
    f ≤ h := by
  unfold IsHalfUp at hh
  by_contra hc
  have : (h + 1) * d ≤ f * d := mul_le_mul_of_nonneg_right (by omega) (by omega)
  nlinarith [hh.2]

/-- The floor of a non-negative quotient is non-negative. -/
theorem IsFloor.nonneg_of {n d f : Int} (hd : 0 < d) (hf : IsFloor n d f) (hn : 0 ≤ n) :
    0 ≤ f := by
  rw [isFloor_pos hd] at hf
  by_contra h
  have : (f + 1) * d ≤ 0 * d := mul_le_mul_of_nonneg_right (by omega) (by omega)
  linarith [hf.2]

/-- A floor `⌊x·num/den⌋` with `0 ≤ num < den` lies between `x` and 0, so it fits `i128`. -/
theorem floor_ratio_fits (x num den : Int) (hn : 0 ≤ num) (hnd : num < den)
    (hx : -2^127 ≤ x ∧ x < 2^127) :
    ∃ q, IsFloor (x * num) den q ∧ -2^127 ≤ q ∧ q < 2^127 := by
  obtain ⟨q, hq⟩ := isFloor_exists (x * num) den (by omega)
  have hq' := (isFloor_pos (by omega)).mp hq
  refine ⟨q, hq, ?_, ?_⟩
  · by_contra h
    have : q + 1 ≤ -2^127 := by omega
    have h1 : (q + 1) * den ≤ -2^127 * den := mul_le_mul_of_nonneg_right this (by omega)
    rcases le_or_gt 0 x with hx0 | hx0
    · nlinarith
    · have : x * den ≤ x * num := mul_le_mul_of_nonpos_left hnd.le hx0.le
      nlinarith
  · by_contra h
    have h1 : 2^127 * den ≤ q * den := mul_le_mul_of_nonneg_right (by omega) (by omega)
    rcases le_or_gt 0 x with hx0 | hx0
    · have : x * num ≤ x * den := mul_le_mul_of_nonneg_left hnd.le hx0
      nlinarith
    · have : x * num ≤ 0 := mul_nonpos_of_nonpos_of_nonneg hx0.le hn
      nlinarith

/-- For `0 ≤ num ≤ den`, `0 < den`, and `0 ≤ x`, the floor `⌊x·num/den⌋` lies in `[0, x]`. -/
theorem floor_ratio_le (x num den : Int) (hx : 0 ≤ x) (hn : 0 ≤ num) (hnd : num ≤ den)
    (hd : 0 < den) {q : Int} (hq : IsFloor (x * num) den q) : 0 ≤ q ∧ q ≤ x := by
  have hq' := (isFloor_pos hd).mp hq
  have h1 : x * num ≤ x * den := mul_le_mul_of_nonneg_left hnd hx
  have h2 : 0 ≤ x * num := mul_nonneg hx hn
  constructor
  · by_contra h
    have : (q + 1) * den ≤ 0 := mul_nonpos_of_nonpos_of_nonneg (by omega) hd.le
    nlinarith
  · by_contra h
    have : (x + 1) * den ≤ q * den := mul_le_mul_of_nonneg_right (by omega) hd.le
    nlinarith

/-- Ceiling counterpart: for `0 ≤ x`, `0 ≤ num ≤ den`, `0 < den`, the
ceiling `⌈x·num/den⌉` exists and lies in `[0, x]`. -/
theorem ceil_ratio_le (x num den : Int) (hx : 0 ≤ x) (hn : 0 ≤ num) (hnd : num ≤ den)
    (hd : 0 < den) : ∃ c, IsCeil (x * num) den c ∧ 0 ≤ c ∧ c ≤ x := by
  obtain ⟨c, hc⟩ := isCeil_exists (x * num) den (by omega)
  exact ⟨c, hc, isCeil_ratio_bounds hd hx hn hnd hc⟩

end FixedPoint.Rounding