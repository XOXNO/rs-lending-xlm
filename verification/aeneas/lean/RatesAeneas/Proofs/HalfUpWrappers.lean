-- Half-up wrappers (`rescale_half_up`, `Ray::{to_asset, mul, div}`, `Bps::{apply_to, apply_to_ray, flash_loan_fee_on}`).
import RatesAeneas.Proofs.HalfUpDivInt
import RatesAeneas.Proofs.FloorCeilRescale

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem ray_val_hu : IScalar.val (ty := .I128) constants.production.shared.RAY = 10^27 := by
  unfold constants.production.shared.RAY; simp

theorem bps_val : IScalar.val (ty := .I128) constants.production.shared.BPS = 10000 := by
  unfold constants.production.shared.BPS; simp

theorem rescale_half_up_down_spec (env : Env) (a : Std.I128) (fromD toD : Std.U32)
    (h : toD.val < fromD.val) :
    math.fp_core.rescale_half_up env a fromD toD ⦃ q =>
      IsHalfAway a.val (10 ^ (fromD.val - toD.val)) q.val ⦄ := by
  unfold math.fp_core.rescale_half_up; rw [rescale_down_eq _ env a fromD toD () h]
  have hab := SorobanLeanAeneas.ResultLemmas.i128_bounds a
  have hxpos := pow_pos (show (0:Int) < 10 by norm_num) (fromD.val - toD.val)
  have hsmall : fromD.val - toD.val ≤ 38 → (10 : Int) ^ (fromD.val - toD.val) < 2 ^ 127 := pow10_lt_i128 _
  have hbig39 : 39 ≤ fromD.val - toD.val → (2 : Int) ^ 128 < 10 ^ (fromD.val - toD.val) := fun h' =>
    lt_of_lt_of_le (by norm_num) (pow_le_pow_right₀ (by norm_num) h')
  generalize hx : (10 : Int) ^ (fromD.val - toD.val) = x at hxpos hsmall hbig39 ⊢
  have hp := IScalar.tryMkOpt_eq .I128 x
  simp only [math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128.call]
  cases hpo : IScalar.tryMkOpt .I128 x with
  | none =>
    rw [hpo] at hp; simp only [IScalar.inBounds, IScalarTy.numBits] at hp
    have hbig : (2 : Int) ^ 128 < x := by
      by_cases hn : fromD.val - toD.val ≤ 38
      · exact absurd ⟨by omega, hsmall hn⟩ hp
      · exact hbig39 (by omega)
    refine (WP.spec_ok _).mpr ?_; rw [show (0#i128 : Std.I128).val = 0 by simp]
    exact isHalfAway_zero _ _ hxpos (by have : |a.val| ≤ 2^127 := abs_le.mpr ⟨by omega, by omega⟩; omega)
  | some f =>
    rw [hpo] at hp
    exact WP.spec_mono (div_by_int_half_up_spec env a f (by omega)) fun _ hq => hp.1 ▸ hq

theorem ray_to_asset_spec (env : Env) (r : math.fp.Ray) (dec : Std.U32) (hdec : dec.val < 27) :
    math.fp.Ray.to_asset r env dec ⦃ q =>
      IsHalfAway (IScalar.val (ty := .I128) r) (10 ^ (27 - dec.val)) q.val ⦄ := by
  unfold math.fp.Ray.to_asset
  have hRD : (constants.production.shared.RAY_DECIMALS).val = 27 := by
    unfold constants.production.shared.RAY_DECIMALS; simp
  simpa only [hRD] using
    rescale_half_up_down_spec env r constants.production.shared.RAY_DECIMALS dec (by rwa [hRD])

theorem ray_mul_spec (env : Env) (a b : math.fp.Ray)
    (ha : 0 ≤ IScalar.val (ty := .I128) a) (hb : 0 ≤ IScalar.val (ty := .I128) b)
    (hfit : ∃ q : Int, IsHalfUp (IScalar.val (ty := .I128) a * IScalar.val (ty := .I128) b)
      (10^27) q ∧ q < 2^127) :
    math.fp.Ray.mul a env b ⦃ q =>
      IsHalfUp (IScalar.val (ty := .I128) a * IScalar.val (ty := .I128) b) (10^27)
        (IScalar.val (ty := .I128) q) ⦄ := by
  unfold math.fp.Ray.mul
  have h := mul_div_half_up_spec env a b constants.production.shared.RAY ha hb
    (by rw [ray_val_hu]; norm_num) (by rwa [ray_val_hu])
  rw [ray_val_hu] at h; step with h as ⟨q, hq⟩; exact hq

theorem ray_div_spec (env : Env) (a b : math.fp.Ray)
    (ha : 0 ≤ IScalar.val (ty := .I128) a) (hb : 0 < IScalar.val (ty := .I128) b)
    (hfit : ∃ q : Int, IsHalfUp (IScalar.val (ty := .I128) a * 10^27)
      (IScalar.val (ty := .I128) b) q ∧ q < 2^127) :
    math.fp.Ray.div a env b ⦃ q =>
      IsHalfUp (IScalar.val (ty := .I128) a * 10^27) (IScalar.val (ty := .I128) b)
        (IScalar.val (ty := .I128) q) ⦄ := by
  unfold math.fp.Ray.div
  have h := mul_div_half_up_spec env a constants.production.shared.RAY b ha
    (by rw [ray_val_hu]; norm_num) hb (by rwa [ray_val_hu])
  rw [ray_val_hu] at h; step with h as ⟨q, hq⟩; exact hq

theorem bps_apply_to_spec (env : Env) (bps : math.fp.Bps) (amount : Std.I128)
    (hbps : 0 ≤ IScalar.val (ty := .I128) bps ∧ IScalar.val (ty := .I128) bps ≤ 10000)
    (hamt : 0 ≤ amount.val) :
    math.fp.Bps.apply_to bps env amount ⦃ q =>
      IsHalfUp (amount.val * IScalar.val (ty := .I128) bps) 10000 q.val ∧
      0 ≤ q.val ∧ q.val ≤ amount.val ⦄ := by
  unfold math.fp.Bps.apply_to
  have hab := SorobanLeanAeneas.ResultLemmas.i128_bounds amount
  have h := mul_div_half_up_spec env amount bps constants.production.shared.BPS hamt hbps.1
    (by rw [bps_val]; norm_num) (by rw [bps_val]; exact halfUp_ratio_fits _ _ _ (by norm_num) hamt hab.2 hbps.1 hbps.2)
  rw [bps_val] at h
  exact WP.spec_mono h fun _ hq => ⟨hq, IsHalfUp.le_of_ratio_le_one (by norm_num) hamt hbps.1 hbps.2 hq⟩

theorem bps_apply_to_ray_spec (env : Env) (bps : math.fp.Bps) (v : math.fp.Ray)
    (hbps : 0 ≤ IScalar.val (ty := .I128) bps ∧ IScalar.val (ty := .I128) bps ≤ 10000)
    (hv : 0 ≤ IScalar.val (ty := .I128) v) :
    math.fp.Bps.apply_to_ray bps env v ⦃ q =>
      IsHalfUp (IScalar.val (ty := .I128) v * IScalar.val (ty := .I128) bps) 10000
        (IScalar.val (ty := .I128) q) ∧
      0 ≤ IScalar.val (ty := .I128) q ∧ IScalar.val (ty := .I128) q ≤ IScalar.val (ty := .I128) v ⦄ := by
  unfold math.fp.Bps.apply_to_ray math.fp.Ray.raw
  have := bps_apply_to_spec env bps v hbps hv
  unfold math.fp.Bps.apply_to at this
  step with this as ⟨q, hq1, hq2, hq3⟩; exact ⟨hq1, hq2, hq3⟩

theorem flash_loan_fee_on_spec (env : Env) (bps : math.fp.Bps) (amount : Std.I128)
    (hbps : 0 ≤ IScalar.val (ty := .I128) bps ∧ IScalar.val (ty := .I128) bps ≤ 10000)
    (hamt : 1 ≤ amount.val) :
    math.fp.Bps.flash_loan_fee_on bps env amount ⦃ f =>
      f.val ≤ amount.val ∧ 0 ≤ f.val ∧
      (0 < IScalar.val (ty := .I128) bps → 1 ≤ f.val) ∧
      (∀ h, IsHalfUp (amount.val * IScalar.val (ty := .I128) bps) 10000 h →
        f.val = (if 0 < IScalar.val (ty := .I128) bps ∧ h = 0 then 1 else h)) ⦄ := by
  unfold math.fp.Bps.flash_loan_fee_on math.fp.Bps.raw
  step with bps_apply_to_spec env bps amount hbps (by omega) as ⟨fee, hf1, hf2, hf3⟩
  have uniq : ∀ h, IsHalfUp (amount.val * IScalar.val (ty := .I128) bps) 10000 h → h = fee.val :=
    fun _ hh => IsHalfUp.unique (by norm_num) hh hf1
  by_cases hp : bps > 0#i128
  · have hp' : 0 < IScalar.val (ty := .I128) bps := by simpa [IScalar.lt_equiv] using hp
    simp only [hp, ↓reduceIte]
    by_cases hz : fee = 0#i128
    · simp only [hz, ↓reduceIte, WP.spec_ok]
      exact ⟨by simp; omega, by simp, fun _ => by simp, fun h hh => by rw [uniq h hh, hz]; simp [hp']⟩
    · have hz' : fee.val ≠ 0 := fun h => hz (IScalar.eq_of_val_eq (by simp [h]))
      simp only [hz, ↓reduceIte, WP.spec_ok]
      exact ⟨hf3, hf2, fun _ => by omega, fun h hh => by rw [uniq h hh]; simp [hz']⟩
  · have hp' : ¬ 0 < IScalar.val (ty := .I128) bps := by simpa [IScalar.lt_equiv] using hp
    simp only [hp, ↓reduceIte, WP.spec_ok]
    exact ⟨hf3, hf2, fun h => absurd h hp', fun h hh => by rw [uniq h hh]; simp [hp']⟩

end RatesAeneas.Proofs
