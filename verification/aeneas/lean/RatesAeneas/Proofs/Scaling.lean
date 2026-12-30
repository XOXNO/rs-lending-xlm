-- Rate scaling formulas (`Ray::from_asset`, `calculate_scaled_supply`).
import RatesAeneas.Proofs.MulDiv

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem from_asset_spec (env : Env) (amount : Std.I128) (dec : Std.U32) (hdec : dec.val < 27)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127) :
    math.fp.Ray.from_asset env amount dec ⦃ r =>
      IScalar.val (ty := .I128) r = amount.val * 10^(27 - dec.val) ⦄ := by
  have hRD : constants.production.shared.RAY_DECIMALS = 27#u32 := by
    unfold constants.production.shared.RAY_DECIMALS; rfl
  unfold math.fp.Ray.from_asset math.fp_core.rescale_half_up math.fp_core.rescale; rw [hRD]
  have hne : ¬ (dec = 27#u32) := fun h => by rw [h] at hdec; simp at hdec
  have hgt : (27#u32 > dec) := by simp only [gt_iff_lt, UScalar.lt_equiv]; simpa using hdec
  simp only [hne, hgt, ↓reduceIte, core.num.U32.abs_diff, show (27#u32).val = 27 by simp,
    show dec.val ≤ 27 by omega, UScalar.tryMk]
  have hk := UScalar.tryMkOpt_eq .U32 (27 - dec.val)
  cases hko : UScalar.tryMkOpt .U32 (27 - dec.val) with
  | none => exfalso; rw [hko] at hk; apply hk; simp [UScalarTy.numBits]; omega
  | some k =>
    rw [hko] at hk
    have hpl := pow10_lt_i128 (27 - dec.val) (by omega)
    have hpos := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
    obtain ⟨f, hfo, hfv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
      (v := (10 : Int) ^ (27 - dec.val)) (by omega) hpl
    obtain ⟨r, _, hrv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
      (v := amount.val * 10^(27 - dec.val)) hA.1 hA.2
    have hmul := SorobanLeanAeneas.ResultLemmas.i128_checked_mul_some amount f r (by rw [hfv, hrv])
    simp only [Result.ofOption, bind_ok, core.num.I128.checked_pow, show (10#i128).val = 10 by simp,
      hk.1, hfo, core.option.Option.and_then,
      math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once,
      hmul, core.option.Option.unwrap_or_else, WP.spec_ok, hrv]

theorem calculate_scaled_supply_spec (env : Env) (amount : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : 0 < index.val)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.calculate_scaled_supply env amount dec index ⦃ s =>
      IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val (IScalar.val (ty := .I128) s) ⦄ := by
  unfold rates.scaling.calculate_scaled_supply math.fp.Ray.div_floor
  step with from_asset_spec env amount dec hdec hA as ⟨r, hr⟩
  step with mul_div_floor_spec env r constants.production.shared.RAY index (by omega)
    (by rwa [hr, ray_val]) as ⟨q, hq⟩
  rwa [hr, ray_val] at hq

theorem calculate_scaled_supply_favours_protocol (env : Env) (amount : Std.I128)
    (dec : Std.U32) (index : Std.I128) (hdec : dec.val < 27) (hidx : 0 < index.val)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.calculate_scaled_supply env amount dec index ⦃ s =>
      IScalar.val (ty := .I128) s * index.val ≤ amount.val * 10^(27 - dec.val) * 10^27 ∧
      amount.val * 10^(27 - dec.val) * 10^27 < (IScalar.val (ty := .I128) s + 1) * index.val ⦄ :=
  WP.spec_mono (calculate_scaled_supply_spec env amount dec index hdec hidx hA hfit) fun _ hs => by
    unfold IsFloor at hs; rw [ite_eq_left hidx] at hs; exact ⟨hs.1, by linarith [hs.2]⟩

end RatesAeneas.Proofs
