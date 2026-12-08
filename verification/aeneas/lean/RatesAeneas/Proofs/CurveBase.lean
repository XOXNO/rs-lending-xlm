-- `Ray` comparisons, checked add/sub, fractional `Ray::mul`, and `rates::curve::utilization`.
import RatesAeneas.Proofs.HalfUpWrappers

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

local notation "rv " r:max => IScalar.val (ty := IScalarTy.I128) r

private theorem ray_partial_cmp_eq (a b : math.fp.Ray) :
    math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp a b =
      ok (some (core.cmp.impls.OrdI128.cmp a b)) := by
  simp [math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp, math.fp.Ray.Insts.CoreCmpOrd.cmp]

theorem ray_lt_eq (a b : math.fp.Ray) :
    core.cmp.PartialOrd.lt.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay a b
      = ok (decide (rv a < rv b)) := ordI128Newtype_lt_eq ray_partial_cmp_eq a b

theorem ray_gt_eq (a b : math.fp.Ray) :
    core.cmp.PartialOrd.gt.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay a b
      = ok (decide (rv b < rv a)) := ordI128Newtype_gt_eq ray_partial_cmp_eq a b

theorem ray_ge_eq (a b : math.fp.Ray) :
    core.cmp.PartialOrd.ge.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay a b
      = ok (decide (rv b ≤ rv a)) := ordI128Newtype_ge_eq ray_partial_cmp_eq a b

theorem ray_eq_eq (a b : math.fp.Ray) :
    math.fp.Ray.Insts.CoreCmpPartialEqRay.eq a b = ok (decide (rv a = rv b)) := by
  simp only [math.fp.Ray.Insts.CoreCmpPartialEqRay.eq]; congr 1
  exact decide_eq_decide.mpr ⟨fun h => by rw [h], IScalar.eq_of_val_eq⟩

theorem ray_one_val : rv math.fp.Ray.ONE = 10^27 := by
  unfold math.fp.Ray.ONE constants.production.shared.RAY; simp

theorem ray_zero_val_hu : rv math.fp.Ray.ZERO = 0 := by unfold math.fp.Ray.ZERO; simp

theorem ray_checked_add_spec (env : Env) (a b : math.fp.Ray)
    (h : -2^127 ≤ rv a + rv b ∧ rv a + rv b < 2^127) :
    math.fp.Ray.checked_add a env b ⦃ c => rv c = rv a + rv b ⦄ := by
  unfold math.fp.Ray.checked_add math.fp.checked_add_raw
  obtain ⟨c, _, hcv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds h.1 h.2
  simp [SorobanLeanAeneas.ResultLemmas.i128_checked_add_some a b c hcv.symm,
    lift, core.option.Option.unwrap_or_else, hcv]

theorem ray_checked_sub_spec (env : Env) (a b : math.fp.Ray)
    (hb : 0 ≤ rv b) (hba : rv b ≤ rv a) :
    math.fp.Ray.checked_sub a env b ⦃ c => rv c = rv a - rv b ⦄ := by
  unfold math.fp.Ray.checked_sub math.fp.checked_sub_nonneg
  have hab := SorobanLeanAeneas.ResultLemmas.i128_bounds a
  have hbb := SorobanLeanAeneas.ResultLemmas.i128_bounds b
  simp only [massert, show ¬ a < 0#i128 by simp [IScalar.lt_equiv]; omega,
    show ¬ b < 0#i128 by simp [IScalar.lt_equiv]; omega,
    show ¬ b > a by simp [IScalar.lt_equiv]; omega, not_false_eq_true, ↓reduceIte, bind_ok]
  step as ⟨c, hc⟩; simpa using hc

theorem ray_checked_sub_aborts (env : Env) (a b : math.fp.Ray)
    (h : rv a < 0 ∨ rv b < 0 ∨ rv a < rv b) :
    ¬ (math.fp.Ray.checked_sub a env b ⦃ _ => True ⦄) := by
  unfold math.fp.Ray.checked_sub math.fp.checked_sub_nonneg
  by_cases h1 : a < 0#i128; · simp [massert, h1]
  by_cases h2 : b < 0#i128; · simp [massert, h1, h2]
  have h3 : b > a := by simp [IScalar.lt_equiv] at h1 h2 ⊢; omega
  simp [massert, h1, h2, h3]

theorem ray_mul_frac_spec (env : Env) (a b : math.fp.Ray)
    (ha : 0 ≤ rv a) (haR : rv a ≤ 10^27) (hb : 0 ≤ rv b) :
    math.fp.Ray.mul a env b ⦃ q =>
      IsHalfUp (rv a * rv b) (10^27) (rv q) ∧ 0 ≤ rv q ∧ rv q ≤ rv b ⦄ := by
  have hbb := SorobanLeanAeneas.ResultLemmas.i128_bounds b
  have hfit := halfUp_ratio_fits (rv b) (rv a) (10^27) (by norm_num) hb hbb.2 ha haR
  rw [mul_comm] at hfit
  exact WP.spec_mono (ray_mul_spec env a b ha hb hfit) fun _ hq =>
    ⟨hq, IsHalfUp.le_of_ratio_le_one (by norm_num) hb ha haR (mul_comm (rv a) (rv b) ▸ hq)⟩

theorem utilization_spec (env : Env) (b s : math.fp.Ray) (hb : 0 ≤ rv b) (hs : 0 ≤ rv s) :
    rates.curve.utilization env b s ⦃ u =>
      0 ≤ rv u ∧ rv u ≤ 10^27 ∧
      (rv s = 0 → rv u = 0) ∧
      (0 < rv s → rv s ≤ rv b → rv u = 10^27) ∧
      (rv b < rv s → IsHalfUp (rv b * 10^27) (rv s) (rv u)) ⦄ := by
  unfold rates.curve.utilization
  simp only [ray_eq_eq, ray_lt_eq, ray_ge_eq, bind_ok, ray_zero_val_hu]
  by_cases hs0 : rv s = 0
  · simp only [hs0, decide_true, ↓reduceIte, WP.spec_ok]; rw [ray_zero_val_hu]
    exact ⟨le_refl _, by norm_num, fun _ => rfl, fun h => absurd h (by omega), fun _ => by omega⟩
  · simp only [hs0, show ¬ rv b < 0 by omega, show ¬ rv s < 0 by omega, decide_false,
      Bool.false_eq_true, ↓reduceIte, massert, not_false_eq_true, bind_ok]
    by_cases hge : rv s ≤ rv b
    · simp only [hge, decide_true, ↓reduceIte, WP.spec_ok]; rw [ray_one_val]
      exact ⟨by norm_num, le_refl _, False.elim, fun _ _ => rfl, fun h => absurd h (by omega)⟩
    · simp only [hge, decide_false, Bool.false_eq_true, ↓reduceIte]
      have hsp : 0 < rv s := by omega
      have hfit := halfUp_ratio_fits (10^27) (rv b) (rv s) hsp (by norm_num) (by norm_num) hb (by omega)
      rw [mul_comm] at hfit
      refine WP.spec_mono (ray_div_spec env b s hb hsp hfit) fun u hu => ?_
      have hbound := IsHalfUp.le_of_ratio_le_one hsp (by norm_num) hb (by omega) (mul_comm (rv b) (10^27) ▸ hu)
      exact ⟨hbound.1, hbound.2, False.elim, fun _ => False.elim, fun _ => hu⟩

end RatesAeneas.Proofs
