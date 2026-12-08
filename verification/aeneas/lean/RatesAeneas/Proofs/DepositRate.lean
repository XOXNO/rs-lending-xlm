-- Deposit rate specification (`rates::curve::calculate_deposit_rate`).
import RatesAeneas.Proofs.CurveRates

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

local notation "rv " r:max => IScalar.val (ty := IScalarTy.I128) r

theorem range_contains_eq (lo hi x : Std.I128) :
    core.ops.range.Range.contains core.cmp.PartialOrdI128 core.cmp.PartialOrdI128
      core.cmp.PartialOrdI128 { start := lo, «end» := hi } x
      = ok (decide (lo.val ≤ x.val ∧ x.val < hi.val)) := by
  simp only [core.ops.range.Range.contains, core.cmp.PartialOrdI128, liftFun2,
    core.cmp.impls.PartialOrdI128.le, core.cmp.impls.PartialOrdI128.lt]
  by_cases h : lo.val ≤ x.val <;> simp [h]

theorem calculate_deposit_rate_spec (env : Env) (u br : math.fp.Ray) (rf : math.fp.Bps)
    (hu : 0 ≤ rv u) (huR : rv u ≤ 10^27) (hbr : 0 ≤ rv br) :
    rates.curve.calculate_deposit_rate env u br rf ⦃ d =>
      0 ≤ rv d ∧ rv d ≤ rv br ∧
      ((rv u = 0 ∨ ¬ (0 ≤ rv rf ∧ rv rf < 10000)) → rv d = 0) ∧
      ((rv u ≠ 0 ∧ 0 ≤ rv rf ∧ rv rf < 10000) →
        ∃ x, IsHalfUp (rv u * rv br) (10^27) x ∧
          IsHalfUp (x * (10000 - rv rf)) 10000 (rv d)) ⦄ := by
  unfold rates.curve.calculate_deposit_rate
  simp only [ray_eq_eq, bind_ok, ray_zero_val_hu, math.fp.Bps.raw]
  by_cases h0 : rv u = 0
  · simp only [h0, decide_true, ↓reduceIte, WP.spec_ok, ray_zero_val_hu]
    exact ⟨le_refl _, hbr, fun _ => by simp_all, fun h => by simp_all⟩
  · simp only [h0, decide_false, Bool.false_eq_true, ↓reduceIte, range_contains_eq, bind_ok]
    have hbps : (constants.production.shared.BPS : Std.I128).val = 10000 := bps_val
    rw [hbps, show (0#i128 : Std.I128).val = 0 by simp]
    by_cases hr : 0 ≤ rv rf ∧ rv rf < 10000
    · simp only [hr, and_self, decide_true, ↓reduceIte]
      step with ray_mul_frac_spec env u br hu huR hbr as ⟨x, hx, hx0, hxb⟩
      step as ⟨i1, hi1⟩; try rw [hbps] at hi1
      simp only [math.fp.Bps.from, core.convert.IntoFrom, core.convert.IntoFrom.into,
        core.convert.FromSame, core.convert.FromSame.from, bind_ok]
      step with bps_apply_to_ray_spec env i1 x (by omega) hx0 as ⟨d, hd, hd0, hdx⟩
      exact ⟨hd0, by omega, fun h => by simp_all, fun _ => ⟨rv x, hx, hi1 ▸ hd⟩⟩
    · simp only [hr, decide_false, Bool.false_eq_true, ↓reduceIte, WP.spec_ok, ray_zero_val_hu]
      exact ⟨le_refl _, hbr, fun _ => by simp_all, fun h => by simp_all⟩

end RatesAeneas.Proofs
