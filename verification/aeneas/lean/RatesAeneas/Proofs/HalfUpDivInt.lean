-- Ties-away integer division specification (`fp_core::div_by_int_half_up`).
import RatesAeneas.Proofs.HalfUp

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem div_by_int_half_up_spec (env : Env) (a b : Std.I128) (hb : 0 < b.val) :
    math.fp_core.div_by_int_half_up env a b ⦃ q => IsHalfAway a.val b.val q.val ⦄ := by
  have hab := SorobanLeanAeneas.ResultLemmas.i128_bounds a
  have hbb := SorobanLeanAeneas.ResultLemmas.i128_bounds b
  unfold math.fp_core.div_by_int_half_up math.fp_core.require_nonzero_divisor
  simp only [massert, show ¬ b = 0#i128 from fun h => by rw [h] at hb; simp at hb,
    show ¬ b < 0#i128 by simp [IScalar.lt_equiv]; omega, not_false_eq_true, ↓reduceIte, bind_ok]
  have hsum := Int.mul_tdiv_add_tmod a.val b.val
  have hlt : (Int.tmod a.val b.val).natAbs < b.val.natAbs :=
    Int.natAbs_tmod a.val b.val ▸ Nat.mod_lt _ (Int.natAbs_pos.mpr (by omega))
  have hs1 : 0 ≤ a.val → 0 ≤ Int.tmod a.val b.val := Int.tmod_nonneg _
  have hs2 : a.val < 0 → Int.tmod a.val b.val ≤ 0 := fun h => by
    have := Int.tmod_nonneg b.val (Int.neg_nonneg_of_nonpos h.le); rw [Int.neg_tmod] at this; omega
  have htabs : (Int.tdiv a.val b.val).natAbs ≤ a.val.natAbs :=
    Int.natAbs_tdiv a.val b.val ▸ Nat.div_le_self _ _
  step as ⟨t, ht⟩; step as ⟨r, hr⟩; step as ⟨h2, hh2⟩; step as ⟨m2, hm2⟩
  rw [Int.tdiv_eq_ediv_of_nonneg (by omega)] at hh2
  rw [Int.tmod_eq_emod_of_nonneg (by omega)] at hm2
  step as ⟨h, hh⟩
  have hsum' : b.val * t.val + r.val = a.val := by rwa [ht, hr]
  have hrb : -b.val < r.val ∧ r.val < b.val := by rw [hr]; omega
  have hs1' : 0 ≤ a.val → 0 ≤ r.val := by rwa [hr]
  have hs2' : a.val < 0 → r.val ≤ 0 := by rwa [hr]
  have key := halfAway_of_trunc a.val b.val t.val r.val h.val hb hsum' hrb hs1' hs2' (by omega)
  by_cases c1 : r ≥ h
  · have c1' : r.val ≥ h.val := by simpa [IScalar.le_equiv] using c1
    rw [ite_eq_left c1'] at key; simp only [c1, ↓reduceIte]
    have hb2 : 1 ≤ r.val ∧ 2 ≤ b.val := ⟨by omega, by omega⟩
    have ha0 : 0 < a.val := by
      by_contra hneg; rcases lt_or_eq_of_le (not_lt.mp hneg) with h1 | h1
      · have := hs2' h1; omega
      · have : r.val = 0 := by rw [hr, h1]; simp
        omega
    have ht0 : 0 ≤ t.val := by nlinarith
    have : 2 * t.val ≤ b.val * t.val := by nlinarith
    step as ⟨q, hq⟩; rwa [hq]
  · have c1' : ¬ r.val ≥ h.val := by simpa [IScalar.le_equiv] using c1
    rw [ite_eq_right c1'] at key; simp only [c1, ↓reduceIte]; step as ⟨nh, hnh⟩
    by_cases c2 : r ≤ nh
    · have c2' : r.val ≤ -h.val := by simpa [IScalar.le_equiv, hnh] using c2
      rw [ite_eq_left c2'] at key; simp only [c2, ↓reduceIte]
      have hb2 : r.val ≤ -1 ∧ 2 ≤ b.val := ⟨by omega, by omega⟩
      have ha0 : a.val < 0 := by
        by_contra hneg; rcases lt_or_eq_of_le (not_lt.mp hneg) with h1 | h1
        · have := hs1' h1.le; omega
        · have : r.val = 0 := by rw [hr, ← h1]; simp
          omega
      have ht0 : t.val ≤ 0 := by nlinarith
      have : b.val * t.val ≤ 2 * t.val := by nlinarith
      step as ⟨q, hq⟩; rwa [hq]
    · have c2' : ¬ r.val ≤ -h.val := by simpa [IScalar.le_equiv, hnh] using c2
      rw [ite_eq_right c2'] at key
      simpa only [c2, ↓reduceIte, WP.spec_ok] using key

theorem div_by_int_half_up_aborts (env : Env) (a b : Std.I128) (hb : b.val ≤ 0) :
    ¬ (math.fp_core.div_by_int_half_up env a b ⦃ _ => True ⦄) := by
  unfold math.fp_core.div_by_int_half_up math.fp_core.require_nonzero_divisor
  by_cases hb0 : b = 0#i128; · simp [massert, hb0]
  have : b < 0#i128 := by
    have : b.val ≠ 0 := fun h => hb0 (IScalar.eq_of_val_eq (by simp [h]))
    simp [IScalar.lt_equiv]; omega
  simp [massert, hb0, this]

end RatesAeneas.Proofs
