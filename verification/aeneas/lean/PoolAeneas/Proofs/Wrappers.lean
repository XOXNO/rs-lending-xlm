import PoolAeneas.Proofs.Basic

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

theorem bps_val : (constants.shared.BPS).val = 10000 := by unfold constants.shared.BPS; simp

theorem i128_from_u64_spec (x : Std.U64) :
    I128.Insts.CoreConvertFromU64.from x ⦃ r => r.val = x.val ⦄ := by
  have hxb := x.hBounds; simp only [UScalarTy.numBits] at hxb
  obtain ⟨z, hz, hzv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds (v := (x.val : Int)) (by omega) (by omega)
  unfold I128.Insts.CoreConvertFromU64.from IScalar.tryMk; rw [hz]; simpa [Result.ofOption] using hzv

theorem bps_from_same (v : Std.I128) :
    math.fp.Bps.from (core.convert.IntoFrom (core.convert.FromSame Std.I128)) v = ok v := by
  simp [math.fp.Bps.from, core.convert.IntoFrom.into, core.convert.FromSame.from]

theorem bps_apply_to_ceil_spec (env : Env) (k amount : Std.I128)
    (hfit : ∃ q : Int, IsCeil (amount.val * k.val) 10000 q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Bps.apply_to_ceil k env amount ⦃ r => IsCeil (amount.val * k.val) 10000 r.val ⦄ := by
  unfold math.fp.Bps.apply_to_ceil
  have h := mul_div_ceil_spec env amount k constants.shared.BPS (by rw [bps_val]; norm_num) (by rw [bps_val]; exact hfit)
  rwa [bps_val] at h

theorem ray_try_mul_spec (env : Env) (a b : Std.I128) :
    math.fp.Ray.try_mul a env b ⦃ o =>
      ((a.val < 0 ∨ b.val < 0) → o = none) ∧
      ((0 ≤ a.val ∧ 0 ≤ b.val) → HalfUpResult (a.val * b.val) (10^27) o) ⦄ := by
  unfold math.fp.Ray.try_mul
  step with try_mul_div_half_up_spec env a b constants.shared.RAY as ⟨o, h1, h2⟩
  rw [ray_val] at h1 h2
  have hR : (0 : Int) < 10^27 := by norm_num
  cases o with
  | none => rw [core.option.Option.map_none, WP.spec_ok]; exact ⟨fun _ => rfl, fun ha hb => h2 ha hb hR⟩
  | some v =>
    rw [core.option.Option.map_some]
    simp only [P.Insts.CoreOpsFunctionFnOnceTupleI128Ray.call_once, math.fp.Ray.constructor]
    apply WP.spec_bind ((WP.spec_ok _).mpr (rfl : v = v)); rintro _ rfl; rw [WP.spec_ok]
    refine ⟨fun h => ?_, fun ha hb => h2 ha hb hR⟩
    have := h1 (by rcases h with h | h <;> simp [h]); simp at this

theorem ray_mul_int_spec (env : Env) (a m : Std.I128)
    (hfit : -2^127 ≤ a.val * m.val ∧ a.val * m.val < 2^127) :
    math.fp.Ray.mul_int a env m ⦃ r => r.val = a.val * m.val ⦄ := by
  obtain ⟨z, _, hzv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds hfit.1 hfit.2
  unfold math.fp.Ray.mul_int
  rw [SorobanLeanAeneas.ResultLemmas.i128_checked_mul_some a m z hzv.symm]
  simp [lift, core.option.Option.unwrap_or_else, hzv]

theorem ray_mul_int_overflow (env : Env) (a m : Std.I128)
    (hov : ¬ (-2^127 ≤ a.val * m.val ∧ a.val * m.val < 2^127)) :
    ¬ ∃ r, math.fp.Ray.mul_int a env m = ok r := by
  unfold math.fp.Ray.mul_int
  have hmul := I128.checked_mul_bv_spec a m
  rw [show I128.checked_mul a m = core.num.checked_mul_IScalar a m from rfl]; simp only [lift, bind_ok]
  cases hc : core.num.checked_mul_IScalar a m with
  | none => simp [core.option.Option.unwrap_or_else, math.fp.Ray.mul_int.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
  | some z => rw [hc] at hmul; exfalso; apply hov; simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hmul; omega

theorem ray_from_same (v : Std.I128) :
    math.fp.Ray.from (core.convert.IntoFrom (core.convert.FromSame Std.I128)) v = ok v := by
  simp [math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from]

end PoolAeneas.Proofs
