-- Division-free half-up and ties-away rounding specifications (`IsHalfUp`, `IsHalfAway`, `SegContrib`).
import FixedPoint.Spec
import SorobanLeanAeneas.RoundingSigned

open FixedPoint.Spec

namespace FixedPoint.HalfUpSpec

def IsHalfUp (n d q : Int) : Prop :=
  2 * q * d ≤ 2 * n + d ∧ 2 * n + d < 2 * q * d + 2 * d

def IsHalfAway (n d q : Int) : Prop :=
  if 0 ≤ n then IsHalfUp n d q else IsHalfUp (-n) d (-q)

/-- `IsHalfUp` is soroban-lean's `Rounding.IsHalfUp` (same inequalities, rearranged). -/
theorem isHalfUp_iff_rounding {n d q : Int} : IsHalfUp n d q ↔ SorobanLeanAeneas.Rounding.IsHalfUp n d q := by
  unfold IsHalfUp SorobanLeanAeneas.Rounding.IsHalfUp
  constructor <;> rintro ⟨h1, h2⟩ <;> constructor <;> linarith

theorem IsHalfUp.iff_isFloor {n d q : Int} (hd : 0 < d) :
    IsHalfUp n d q ↔ IsFloor (2 * n + d) (2 * d) q := by
  unfold IsHalfUp IsFloor; rw [ite_eq_left (by omega)]
  constructor <;> rintro ⟨h1, h2⟩ <;> constructor <;> linarith

theorem IsHalfUp.unique {n d q₁ q₂ : Int} (hd : 0 < d)
    (h₁ : IsHalfUp n d q₁) (h₂ : IsHalfUp n d q₂) : q₁ = q₂ :=
  SorobanLeanAeneas.Rounding.isHalfUp_unique (num := n) hd ⟨by linarith [h₁.1], by linarith [h₁.2]⟩
    ⟨by linarith [h₂.1], by linarith [h₂.2]⟩

theorem IsHalfUp.nonneg {n d q : Int} (hd : 0 < d) (hn : 0 ≤ n) (h : IsHalfUp n d q) : 0 ≤ q :=
  SorobanLeanAeneas.Rounding.IsHalfUp.nonneg hd hn (isHalfUp_iff_rounding.mp h)

theorem IsHalfUp.mono {n₁ n₂ d q₁ q₂ : Int} (hd : 0 < d) (hn : n₁ ≤ n₂)
    (h₁ : IsHalfUp n₁ d q₁) (h₂ : IsHalfUp n₂ d q₂) : q₁ ≤ q₂ :=
  SorobanLeanAeneas.Rounding.IsHalfUp.mono hd hn (isHalfUp_iff_rounding.mp h₁) (isHalfUp_iff_rounding.mp h₂)

theorem IsHalfUp.anti_div {n d₁ d₂ q₁ q₂ : Int} (hn : 0 ≤ n) (hd : 0 < d₁) (hdd : d₁ ≤ d₂)
    (h₁ : IsHalfUp n d₁ q₁) (h₂ : IsHalfUp n d₂ q₂) : q₂ ≤ q₁ :=
  SorobanLeanAeneas.Rounding.IsHalfUp.anti_div hn hd hdd (isHalfUp_iff_rounding.mp h₁) (isHalfUp_iff_rounding.mp h₂)

theorem isHalfUp_tdiv (n d : Int) (hn : 0 ≤ n) (hd : 0 < d) :
    IsHalfUp n d (Int.tdiv (n + Int.tdiv d 2) d) := by
  rw [Int.tdiv_eq_ediv_of_nonneg (by omega : 0 ≤ d), Int.tdiv_eq_ediv_of_nonneg (by omega : 0 ≤ n + d / 2)]
  unfold IsHalfUp; constructor <;>
    nlinarith [Int.mul_ediv_add_emod (n + d / 2) d, Int.emod_nonneg (n + d / 2) (by omega : d ≠ 0),
      Int.emod_lt_of_pos (n + d / 2) hd, Int.mul_ediv_add_emod d 2,
      Int.emod_nonneg d (by decide : (2:Int) ≠ 0), Int.emod_lt_of_pos d (by decide : (0:Int) < 2)]

theorem IsHalfUp.isHalfAway {n d q : Int} (hn : 0 ≤ n) (h : IsHalfUp n d q) : IsHalfAway n d q := by
  unfold IsHalfAway; rw [ite_eq_left hn]; exact h

theorem IsHalfUp.exists (n d : Int) (hd : 0 < d) : ∃ q, IsHalfUp n d q :=
  let ⟨q, hq⟩ := SorobanLeanAeneas.Rounding.IsHalfUp.exists n hd; ⟨q, isHalfUp_iff_rounding.mpr hq⟩

theorem IsHalfUp.mul_self (x d : Int) (hd : 0 < d) : IsHalfUp (x * d) d x :=
  isHalfUp_iff_rounding.mpr (SorobanLeanAeneas.Rounding.IsHalfUp.mul_self x hd)

theorem IsHalfUp.le_of_ratio_le_one {x y d q : Int} (hd : 0 < d) (hx : 0 ≤ x) (hy : 0 ≤ y)
    (hyd : y ≤ d) (h : IsHalfUp (x * y) d q) : 0 ≤ q ∧ q ≤ x :=
  ⟨IsHalfUp.nonneg hd (Int.mul_nonneg hx hy) h,
   IsHalfUp.mono hd (Int.mul_le_mul_of_nonneg_left hyd hx) h (IsHalfUp.mul_self x d hd)⟩

theorem IsHalfUp.mul_le {n d q : Int} (h : IsHalfUp n d q) : 2 * (q * d) ≤ 2 * n + d := by
  unfold IsHalfUp at h; linarith [h.1]

theorem IsHalfUp.lt_mul {n d q : Int} (h : IsHalfUp n d q) : 2 * n < 2 * (q * d) + d := by
  unfold IsHalfUp at h; linarith [h.2]

theorem halfAway_of_trunc (a b t r h : Int) (hb : 0 < b) (hsum : b * t + r = a)
    (hr : -b < r ∧ r < b) (hsign1 : 0 ≤ a → 0 ≤ r) (hsign2 : a < 0 → r ≤ 0)
    (hh : h = b / 2 + b % 2) :
    IsHalfAway a b (if r ≥ h then t + 1 else if r ≤ -h then t - 1 else t) := by
  have hb2 : b = 2 * (b / 2) + b % 2 ∧ 0 ≤ b % 2 ∧ b % 2 ≤ 1 := by omega
  unfold IsHalfAway IsHalfUp
  by_cases ha : 0 ≤ a
  · have := hsign1 ha; rw [ite_eq_left ha]; split_ifs <;> (try omega) <;> constructor <;> nlinarith
  · have := hsign2 (by omega); rw [ite_eq_right ha]; split_ifs <;> (try omega) <;> constructor <;> nlinarith

theorem isHalfAway_zero (a D : Int) (hD : 0 < D) (h : 2 * |a| < D) : IsHalfAway a D 0 := by
  unfold IsHalfAway IsHalfUp; split_ifs with ha
  · rw [abs_of_nonneg ha] at h; constructor <;> linarith
  · rw [abs_of_neg (by omega)] at h; constructor <;> linarith

theorem halfUp_ratio_fits (x y d : Int) (hd : 0 < d) (hx : 0 ≤ x) (hxb : x < 2^127)
    (hy : 0 ≤ y) (hyd : y ≤ d) : ∃ q, IsHalfUp (x * y) d q ∧ q < 2^127 := by
  obtain ⟨q, hq⟩ := IsHalfUp.exists (x * y) d hd
  exact ⟨q, hq, lt_of_le_of_lt (IsHalfUp.le_of_ratio_le_one hd hx hy hyd hq).2 hxb⟩

theorem withdrawal_partial_le {N r H amount D : Int} (hD : 1 ≤ D)
    (hr : IsHalfUp N (10^27) r) (hH : IsHalfUp r D H) (hlt : amount < H) :
    amount * D * 10^27 ≤ N := by
  have h4 : 2 * (amount * D) + D ≤ 2 * r := by
    nlinarith [hH.mul_le, mul_le_mul_of_nonneg_right (by omega : amount + 1 ≤ H) (by omega : 0 ≤ D)]
  nlinarith [hr.mul_le, mul_le_mul_of_nonneg_right h4 (by norm_num : (0:Int) ≤ 10^27)]

theorem withdrawal_floor_le_halfup {N r H F D : Int} (hD : 1 ≤ D)
    (hr : IsHalfUp N (10^27) r) (hH : IsHalfUp r D H) (hF : IsFloor N (10^27 * D) F) : F ≤ H := by
  unfold IsFloor at hF; rw [ite_eq_left (by positivity)] at hF
  have hFD : F * D ≤ r := by
    by_contra h; nlinarith [hr.lt_mul, mul_le_mul_of_nonneg_right (by omega : r + 1 ≤ F * D) (by norm_num : (0:Int) ≤ 10^27)]
  by_contra h; nlinarith [hH.lt_mul, mul_le_mul_of_nonneg_right (by omega : H + 1 ≤ F) (by omega : 0 ≤ D)]

def SegContrib (e s g c : Int) : Prop := IsHalfUp (s * e) g c

theorem SegContrib.mono {e₁ e₂ s g c₁ c₂ : Int} (hs : 0 ≤ s) (hg : 0 < g) (he : e₁ ≤ e₂)
    (h₁ : SegContrib e₁ s g c₁) (h₂ : SegContrib e₂ s g c₂) : c₁ ≤ c₂ :=
  IsHalfUp.mono hg (Int.mul_le_mul_of_nonneg_left he hs) h₁ h₂

theorem SegContrib.bound {e s g c : Int} (he : 0 ≤ e) (heg : e ≤ g) (hg : 0 < g) (hs : 0 ≤ s)
    (h : SegContrib e s g c) : 0 ≤ c ∧ c ≤ s := IsHalfUp.le_of_ratio_le_one hg hs he heg h

theorem SegContrib.zero {s g c : Int} (hg : 0 < g) (h : SegContrib 0 s g c) : c = 0 :=
  IsHalfUp.unique hg h (by unfold IsHalfUp; simp; omega)

theorem SegContrib.full {s g c : Int} (hg : 0 < g) (h : SegContrib g s g c) : c = s :=
  IsHalfUp.unique hg h (IsHalfUp.mul_self s g hg)

end FixedPoint.HalfUpSpec
