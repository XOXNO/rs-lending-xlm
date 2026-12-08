-- Specifications of the typed fixed-point wrappers (`Ray`, `Wad`, `Bps` in `common/src/math/fp.rs`).
import RatesAeneas.Proofs.FloorCeilResolve
import RatesAeneas.Proofs.HalfUpWrappers
import RatesAeneas.Proofs.RayRatio

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem wad_val : IScalar.val (ty := .I128) constants.production.shared.WAD = 10^18 := by
  unfold constants.production.shared.WAD; simp

theorem wad_decimals_val : (constants.production.shared.WAD_DECIMALS).val = 18 := by
  unfold constants.production.shared.WAD_DECIMALS; simp

private theorem option_map_id {F : Type} (inst : core.ops.function.FnOnce F Std.I128 Std.I128)
    (f : F) (h : ∀ v, inst.call_once f v = ok v) (o : Option Std.I128) :
    Aeneas.Std.core.option.Option.map inst o f = ok o := by
  cases o with
  | none => exact Aeneas.Std.core.option.Option.map_none inst f
  | some v => simp [Aeneas.Std.core.option.Option.map_some, h v]

theorem ray_mul_wad_ratio_floor_spec (env : Env) (a num den : Std.I128) (hd : den.val ≠ 0)
    (hfit : ∃ q : Int, IsFloor (a.val * num.val) den.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.mul_wad_ratio_floor a env num den ⦃ r => IsFloor (a.val * num.val) den.val r.val ⦄ := by
  unfold math.fp.Ray.mul_wad_ratio_floor
  step with mul_div_floor_spec env a num den hd hfit as ⟨q, hq⟩; exact hq

theorem wad_div_ceil_spec (env : Env) (a b : Std.I128) (hb : b.val ≠ 0)
    (hfit : ∃ q : Int, IsCeil (a.val * 10^18) b.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Wad.div_ceil a env b ⦃ r => IsCeil (a.val * 10^18) b.val r.val ⦄ := by
  unfold math.fp.Wad.div_ceil
  step with mul_div_ceil_spec env a constants.production.shared.WAD b hb (by rwa [wad_val]) as ⟨q, hq⟩
  rwa [wad_val] at hq

theorem wad_mul_floor_saturating_spec (env : Env) (a b : Std.I128) :
    math.fp.Wad.mul_floor_saturating a env b ⦃ r => ∀ q : Int,
      IsFloor (a.val * b.val) (10^18) q → r.val = max (-2^127) (min (2^127 - 1) q) ⦄ := by
  unfold math.fp.Wad.mul_floor_saturating
  step with mul_div_floor_saturating_spec env a b constants.production.shared.WAD
    (by rw [wad_val]; norm_num) as ⟨q, hq⟩
  rwa [wad_val] at hq

theorem wad_mul_ratio_floor_spec (env : Env) (a num den : Std.I128) (hd : den.val ≠ 0)
    (hfit : ∃ q : Int, IsFloor (a.val * num.val) den.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Wad.mul_ratio_floor a env num den ⦃ r => IsFloor (a.val * num.val) den.val r.val ⦄ := by
  unfold math.fp.Wad.mul_ratio_floor
  step with mul_div_floor_spec env a num den hd hfit as ⟨q, hq⟩; exact hq

theorem wad_apply_ratio_to_amount_floor_spec (env : Env) (self den amount : Std.I128)
    (hd : den.val ≠ 0)
    (hfit : ∃ q : Int, IsFloor (amount.val * self.val) den.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Wad.apply_ratio_to_amount_floor self env den amount ⦃ r =>
      IsFloor (amount.val * self.val) den.val r.val ⦄ := by
  unfold math.fp.Wad.apply_ratio_to_amount_floor
  exact mul_div_floor_spec env amount self den hd hfit

theorem bps_from_fraction_floor_spec (env : Env) (num den : Std.I128) (hd : den.val ≠ 0)
    (hfit : ∃ q : Int, IsFloor (num.val * 10000) den.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Bps.from_fraction_floor env num den ⦃ r => IsFloor (num.val * 10000) den.val r.val ⦄ := by
  unfold math.fp.Bps.from_fraction_floor
  step with mul_div_floor_spec env num constants.production.shared.BPS den hd (by rwa [bps_val]) as ⟨q, hq⟩
  rwa [bps_val] at hq

theorem bps_from_fraction_ceil_spec (env : Env) (num den : Std.I128) (hd : den.val ≠ 0)
    (hfit : ∃ q : Int, IsCeil (num.val * 10000) den.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Bps.from_fraction_ceil env num den ⦃ r => IsCeil (num.val * 10000) den.val r.val ⦄ := by
  unfold math.fp.Bps.from_fraction_ceil
  step with mul_div_ceil_spec env num constants.production.shared.BPS den hd (by rwa [bps_val]) as ⟨q, hq⟩
  rwa [bps_val] at hq

theorem bps_apply_to_ceil_spec (env : Env) (bps amount : Std.I128)
    (hbps : 0 ≤ bps.val ∧ bps.val ≤ 10000) (hamt : 0 ≤ amount.val) :
    math.fp.Bps.apply_to_ceil bps env amount ⦃ q =>
      IsCeil (amount.val * bps.val) 10000 q.val ∧ 0 ≤ q.val ∧ q.val ≤ amount.val ⦄ := by
  unfold math.fp.Bps.apply_to_ceil
  have hab := SorobanLeanAeneas.ResultLemmas.i128_bounds amount
  obtain ⟨c, hc⟩ := IsCeil.exists (amount.val * bps.val) 10000 (by norm_num)
  have hcb := isCeil_ratio_bounds (by norm_num) hamt hbps.1 hbps.2 hc
  have h := mul_div_ceil_spec env amount bps constants.production.shared.BPS
    (by rw [bps_val]; norm_num) (by rw [bps_val]; exact ⟨c, hc, by omega, by omega⟩)
  rw [bps_val] at h
  exact WP.spec_mono h fun _ hq => ⟨hq, isCeil_ratio_bounds (by norm_num) hamt hbps.1 hbps.2 hq⟩

theorem bps_apply_to_ray_ceil_spec (env : Env) (bps v : Std.I128)
    (hbps : 0 ≤ bps.val ∧ bps.val ≤ 10000) (hv : 0 ≤ v.val) :
    math.fp.Bps.apply_to_ray_ceil bps env v ⦃ q =>
      IsCeil (v.val * bps.val) 10000 q.val ∧ 0 ≤ q.val ∧ q.val ≤ v.val ⦄ := by
  unfold math.fp.Bps.apply_to_ray_ceil
  have := bps_apply_to_ceil_spec env bps v hbps hv
  unfold math.fp.Bps.apply_to_ceil at this
  step with this as ⟨q, hq1, hq2, hq3⟩; exact ⟨hq1, hq2, hq3⟩

theorem bps_div_spec (env : Env) (a b : Std.I128) (ha : 0 ≤ a.val) (hb : 0 < b.val)
    (hfit : ∃ q : Int, IsHalfUp (a.val * 10000) b.val q ∧ q < 2^127) :
    math.fp.Bps.div a env b ⦃ q => IsHalfUp (a.val * 10000) b.val q.val ⦄ := by
  unfold math.fp.Bps.div
  have h := mul_div_half_up_spec env a constants.production.shared.BPS b ha
    (by rw [bps_val]; norm_num) hb (by rwa [bps_val])
  rw [bps_val] at h; step with h as ⟨q, hq⟩; exact hq

theorem bps_try_from_fraction_spec (env : Env) (num den : Std.I128) :
    math.fp.Bps.try_from_fraction env num den ⦃ o =>
      ((num.val < 0 ∨ den.val ≤ 0) → o = none) ∧
      ((0 ≤ num.val ∧ 0 < den.val) → HalfUpResult (num.val * 10000) den.val o) ⦄ := by
  unfold math.fp.Bps.try_from_fraction
  step with try_mul_div_half_up_spec env num constants.production.shared.BPS den as ⟨o, h1, h2⟩
  rw [bps_val] at h1 h2
  rw [option_map_id _ _ (fun _ => rfl), WP.spec_ok]
  exact ⟨fun h => h1 (h.elim Or.inl (Or.inr ∘ Or.inr)), fun ha hb => h2 ha (by norm_num) hb⟩

theorem bps_from_weighted_sum_spec (env : Env) (ws w : Std.I128) (hw : 0 < w.val) :
    math.fp.Bps.from_weighted_sum env ws w ⦃ q => IsHalfAway ws.val w.val q.val ⦄ := by
  unfold math.fp.Bps.from_weighted_sum
  step with div_by_int_half_up_spec env ws w hw as ⟨q, hq⟩; exact hq

theorem checked_pow10_some (e : Std.U32) (he : e.val ≤ 38) :
    ∃ f : Std.I128, core.num.I128.checked_pow 10#i128 e = ok (some f) ∧ f.val = 10^e.val := by
  simp only [core.num.I128.checked_pow]
  have h10 : (10#i128).val = 10 := by simp
  rw [h10]
  have hpl := pow10_lt_i128 _ he
  have hpos := pow_pos (show (0:Int) < 10 by norm_num) e.val
  generalize hx : (10 : Int) ^ e.val = x at hpl hpos ⊢
  have hp := IScalar.tryMkOpt_eq .I128 x
  cases hpo : IScalar.tryMkOpt .I128 x with
  | none =>
    exfalso; rw [hpo] at hp; apply hp
    simp only [IScalar.inBounds, IScalarTy.numBits]; constructor <;> omega
  | some f => rw [hpo] at hp; exact ⟨f, rfl, hp.1⟩

theorem wad_try_value_of_token_spec (env : Env) (price amount : Std.I128) (dec : Std.U32) :
    math.fp.Wad.try_value_of_token price env amount dec ⦃ o =>
      (38 < dec.val → o = none) ∧
      (dec.val ≤ 38 → (amount.val < 0 ∨ price.val < 0) → o = none) ∧
      (dec.val ≤ 38 → 0 ≤ amount.val → 0 ≤ price.val →
        HalfUpResult (amount.val * price.val) (10^dec.val) o) ⦄ := by
  unfold math.fp.Wad.try_value_of_token
  by_cases hd : dec.val ≤ 38
  · obtain ⟨f, hf, hfv⟩ := checked_pow10_some dec hd
    rw [hf]; simp only [bind_ok, core.option.Option.Insts.CoreOpsTry_traitTry.branch]
    step with try_mul_div_half_up_spec env amount price f as ⟨o, h1, h2⟩
    rw [hfv] at h1 h2
    rw [option_map_id _ _ (fun _ => rfl), WP.spec_ok]
    exact ⟨fun h => absurd hd (by omega), fun _ h => h1 (h.elim Or.inl (Or.inr ∘ Or.inl)),
      fun _ ha hp => h2 ha hp (pow_pos (by norm_num) _)⟩
  · simp only [core.num.I128.checked_pow, bind_ok]
    have h10 : (10#i128).val = 10 := by simp
    rw [h10]
    have hpg := pow10_ge_i128 _ (by omega : 39 ≤ dec.val)
    generalize hx : (10 : Int) ^ dec.val = x at hpg ⊢
    cases hpo : IScalar.tryMkOpt .I128 x with
    | none =>
      simp only [core.option.Option.Insts.CoreOpsTry_traitTry.branch, bind_ok,
        core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual, WP.spec_ok]
      exact ⟨fun _ => trivial, fun h => absurd h hd, fun h => absurd h hd⟩
    | some f =>
      have hp := IScalar.tryMkOpt_eq .I128 x; rw [hpo] at hp
      have := SorobanLeanAeneas.ResultLemmas.i128_bounds f; omega

theorem ray_try_div_spec (env : Env) (a b : Std.I128) :
    math.fp.Ray.try_div a env b ⦃ o =>
      ((a.val < 0 ∨ b.val ≤ 0) → o = none) ∧
      ((0 ≤ a.val ∧ 0 < b.val) → HalfUpResult (a.val * 10^27) b.val o) ⦄ := by
  unfold math.fp.Ray.try_div
  step with try_mul_div_half_up_spec env a constants.production.shared.RAY b as ⟨o, h1, h2⟩
  rw [ray_val_hu] at h1 h2
  rw [option_map_id _ _ (fun _ => rfl), WP.spec_ok]
  exact ⟨fun h => h1 (h.elim Or.inl (Or.inr ∘ Or.inr)), fun ha hb => h2 ha (by norm_num) hb⟩

theorem ray_try_mul_spec (env : Env) (a b : Std.I128) :
    math.fp.Ray.try_mul a env b ⦃ o =>
      ((a.val < 0 ∨ b.val < 0) → o = none) ∧
      ((0 ≤ a.val ∧ 0 ≤ b.val) → HalfUpResult (a.val * b.val) (10^27) o) ⦄ := by
  unfold math.fp.Ray.try_mul
  step with try_mul_div_half_up_spec env a b constants.production.shared.RAY as ⟨o, h1, h2⟩
  rw [ray_val_hu] at h1 h2
  rw [option_map_id _ _ (fun _ => rfl), WP.spec_ok]
  exact ⟨fun h => h1 (h.elim Or.inl (Or.inr ∘ Or.inl)), fun ha hb => h2 ha hb (by norm_num)⟩

theorem ray_mul_int_spec (env : Env) (a m : Std.I128)
    (h : -2^127 ≤ a.val * m.val ∧ a.val * m.val < 2^127) :
    math.fp.Ray.mul_int a env m ⦃ r => r.val = a.val * m.val ⦄ := by
  unfold math.fp.Ray.mul_int
  obtain ⟨c, _, hcv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds h.1 h.2
  simp [SorobanLeanAeneas.ResultLemmas.i128_checked_mul_some a m c hcv.symm,
    lift, core.option.Option.unwrap_or_else, hcv]

theorem ray_mul_int_aborts (env : Env) (a m : Std.I128)
    (h : a.val * m.val < -2^127 ∨ 2^127 ≤ a.val * m.val) :
    ¬ (math.fp.Ray.mul_int a env m ⦃ _ => True ⦄) := by
  unfold math.fp.Ray.mul_int
  have hm := core.num.checked_mul_IScalar_bv_spec a m
  rw [show I128.checked_mul a m = core.num.checked_mul_IScalar a m from rfl]
  cases hc : core.num.checked_mul_IScalar a m with
  | none =>
    simp [lift, core.option.Option.unwrap_or_else,
      math.fp.Ray.mul_int.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
  | some c =>
    rw [hc] at hm; obtain ⟨h1, h2, _, _⟩ := hm
    simp only [IScalar.min, IScalar.max, IScalarTy.numBits] at h1 h2; omega

theorem wad_try_from_token_upscale_spec (amount : Std.I128) (dec : Std.U32) :
    math.fp.Wad.try_from_token_upscale amount dec ⦃ o =>
      (amount.val < 0 → o = none) ∧
      (18 < dec.val → o = none) ∧
      (0 ≤ amount.val → dec.val ≤ 18 → match o with
        | some w => w.val = amount.val * 10^(18 - dec.val)
        | none => 2^127 ≤ amount.val * 10^(18 - dec.val)) ⦄ := by
  unfold math.fp.Wad.try_from_token_upscale
  by_cases ha : amount.val < 0
  · simp only [show amount < 0#i128 by simp [IScalar.lt_equiv, ha], ↓reduceIte, WP.spec_ok]
    exact ⟨fun _ => trivial, fun _ => trivial, fun h => absurd h (by omega)⟩
  simp only [show ¬ amount < 0#i128 by simp [IScalar.lt_equiv]; omega, ↓reduceIte, lift, bind_ok]
  rw [show U32.checked_sub constants.production.shared.WAD_DECIMALS dec
      = core.num.checked_sub_UScalar constants.production.shared.WAD_DECIMALS dec from rfl]
  have hs := core.num.checked_sub_UScalar_bv_spec constants.production.shared.WAD_DECIMALS dec
  rw [wad_decimals_val] at hs
  cases hsc : core.num.checked_sub_UScalar constants.production.shared.WAD_DECIMALS dec with
  | none =>
    rw [hsc] at hs
    simp only [core.option.Option.Insts.CoreOpsTry_traitTry.branch, bind_ok,
      core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual, WP.spec_ok]
    exact ⟨fun h => absurd h ha, fun _ => trivial, fun _ h => absurd h (by omega)⟩
  | some k =>
    rw [hsc] at hs; obtain ⟨hle, hkv, _⟩ := hs
    obtain ⟨f, hf, hfv⟩ := checked_pow10_some k (by omega)
    rw [hkv] at hfv
    have hpos := pow_pos (show (0:Int) < 10 by norm_num) (18 - dec.val)
    simp only [core.option.Option.Insts.CoreOpsTry_traitTry.branch, bind_ok, hf]
    rw [option_map_id _ _ (fun _ => rfl), WP.spec_ok]
    rw [show I128.checked_mul amount f = core.num.checked_mul_IScalar amount f from rfl]
    have hm := core.num.checked_mul_IScalar_bv_spec amount f
    have hprod : 0 ≤ amount.val * 10^(18 - dec.val) := Int.mul_nonneg (by omega) hpos.le
    cases hmo : core.num.checked_mul_IScalar amount f with
    | none =>
      rw [hmo] at hm; rw [hfv] at hm
      simp only [IScalar.min, IScalar.max, IScalarTy.numBits] at hm
      exact ⟨fun h => absurd h ha, fun h => absurd hle (by omega), fun _ _ => by omega⟩
    | some r =>
      rw [hmo] at hm; obtain ⟨_, _, hr, _⟩ := hm
      exact ⟨fun h => absurd h ha, fun h => absurd hle (by omega), fun _ _ => hr.trans (by rw [hfv])⟩

end RatesAeneas.Proofs
