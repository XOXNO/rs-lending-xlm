-- Half-up multiply-divide specifications (`fp_core::try_mul_div_half_up`, `mul_div_half_up`).
import RatesAeneas.Proofs.MulDiv
import FixedPoint.HalfUpSpec
import SorobanLeanAeneas.ResultLemmas

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

abbrev spec_imp_eq_ok := @SorobanLeanAeneas.ResultLemmas.spec_imp_eq_ok

def HalfUpResult (n d : Int) (o : Option Std.I128) : Prop :=
  match o with
  | some v => IsHalfUp n d v.val
  | none => ∀ q, IsHalfUp n d q → ¬ q < 2^127

theorem try_mul_div_half_up_spec (env : Env) (x y d : Std.I128) :
    math.fp_core.try_mul_div_half_up env x y d ⦃ o =>
      ((x.val < 0 ∨ y.val < 0 ∨ d.val ≤ 0) → o = none) ∧
      ((0 ≤ x.val ∧ 0 ≤ y.val ∧ 0 < d.val) → HalfUpResult (x.val * y.val) d.val o) ⦄ := by
  unfold math.fp_core.try_mul_div_half_up
  by_cases hx : x.val < 0; · simp [IScalar.lt_equiv, hx]
  by_cases hy : y.val < 0; · simp [IScalar.lt_equiv, hx, hy]
  by_cases hd : d.val ≤ 0; · simp [IScalar.lt_equiv, IScalar.le_equiv, hx, hy, hd]
  simp only [show ¬ x < 0#i128 by simp [IScalar.lt_equiv]; omega,
    show ¬ y < 0#i128 by simp [IScalar.lt_equiv]; omega,
    show ¬ d <= 0#i128 by simp [IScalar.le_equiv]; omega, ↓reduceIte]
  have hdp : 0 < d.val := by omega
  have hpn : 0 ≤ x.val * y.val := Int.mul_nonneg (by omega) (by omega)
  have hbounds := SorobanLeanAeneas.SdkModels.I256.i128_mul_bound x y
  have hdb := SorobanLeanAeneas.ResultLemmas.i128_bounds d
  have hMIN : rates_soroban_sdk_aeneas_shim.I256.MIN = -2^255 := rfl
  have hMAX : rates_soroban_sdk_aeneas_shim.I256.MAX = 2^255 - 1 := rfl
  suffices key : (do
      let half ← d / 2#i128
      let o ← lift (I128.checked_mul x y)
      let o1 ← core.option.Option.and_then
        math.fp_core.try_mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128 o half
      match o1 with
      | none => do
        let (x256, y256, d256) ← math.fp_core.to_i256_operands env x y d
        let i ← rates_soroban_sdk_aeneas_shim.I256.mul x256 y256
        let i1 ← rates_soroban_sdk_aeneas_shim.I256.from_i128 env half
        let i2 ← rates_soroban_sdk_aeneas_shim.I256.add i i1
        let i3 ← rates_soroban_sdk_aeneas_shim.I256.div i2 d256
        rates_soroban_sdk_aeneas_shim.I256.to_i128 i3
      | some biased => do let i ← biased / d; ok (some i))
        ⦃ o => HalfUpResult (x.val * y.val) d.val o ⦄ from
    WP.spec_mono key fun o ho => ⟨fun _ => by omega, fun _ => ho⟩
  have hspec := isHalfUp_tdiv (x.val * y.val) d.val hpn hdp
  step as ⟨half, hhalf⟩
  rw [← hhalf] at hspec
  rw [Int.tdiv_eq_ediv_of_nonneg (by omega)] at hhalf
  have wide : (do
      let (x256, y256, d256) ← math.fp_core.to_i256_operands env x y d
      let i ← rates_soroban_sdk_aeneas_shim.I256.mul x256 y256
      let i1 ← rates_soroban_sdk_aeneas_shim.I256.from_i128 env half
      let i2 ← rates_soroban_sdk_aeneas_shim.I256.add i i1
      let i3 ← rates_soroban_sdk_aeneas_shim.I256.div i2 d256
      rates_soroban_sdk_aeneas_shim.I256.to_i128 i3) ⦃ o => HalfUpResult (x.val * y.val) d.val o ⦄ := by
    unfold math.fp_core.to_i256_operands
    step as ⟨a, ha⟩; step as ⟨b, hb⟩; step as ⟨c, hc⟩
    step as ⟨i, hi⟩
    step as ⟨h1, hh1⟩
    step as ⟨s, hs⟩; · simp only [rates_soroban_sdk_aeneas_shim.I256.InRange, hi, hh1, ha, hb, hMIN, hMAX]; omega
    rw [hi, hh1, ha, hb] at hs
    have hsn : 0 ≤ x.val * y.val + half.val := by omega
    have hq0 : 0 ≤ Int.tdiv (x.val * y.val + half.val) d.val :=
      Int.tdiv_eq_ediv_of_nonneg hsn ▸ Int.ediv_nonneg hsn hdp.le
    have hq1 : Int.tdiv (x.val * y.val + half.val) d.val ≤ x.val * y.val + half.val :=
      Int.tdiv_eq_ediv_of_nonneg hsn ▸ Int.ediv_le_self _ hsn
    step as ⟨t, ht⟩; · simp only [rates_soroban_sdk_aeneas_shim.I256.InRange, hs, hc, hMIN, hMAX]; omega
    rw [hs, hc] at ht; step as ⟨o, ho⟩
    have htm := IScalar.tryMkOpt_eq .I128 t; rw [← ho] at htm
    cases o with
    | none =>
      intro q hq; rw [IsHalfUp.unique hdp hq hspec]
      rw [ht] at htm; simp only [IScalar.inBounds, IScalarTy.numBits] at htm
      exact fun hlt => by omega
    | some v => show IsHalfUp _ _ v.val; rw [htm.1, ht]; exact hspec
  have hmul := I128.checked_mul_bv_spec x y
  rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl]
  cases hc : core.num.checked_mul_IScalar x y with
  | none => simp only [lift, bind_ok, core.option.Option.and_then]; exact wide
  | some m =>
    rw [hc] at hmul; obtain ⟨_, _, hm, _⟩ := hmul
    simp only [lift, bind_ok, core.option.Option.and_then,
      math.fp_core.try_mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once]
    have hadd := I128.checked_add_bv_spec m half
    rw [show I128.checked_add m half = core.num.checked_add_IScalar m half from rfl]
    cases ha : core.num.checked_add_IScalar m half with
    | none => exact wide
    | some b =>
      rw [ha] at hadd; obtain ⟨_, _, hb, _⟩ := hadd
      step as ⟨q, hq⟩; show IsHalfUp _ _ q.val; rwa [hq, hb, hm]

theorem mul_div_half_up_spec (env : Env) (x y d : Std.I128)
    (hx : 0 ≤ x.val) (hy : 0 ≤ y.val) (hd : 0 < d.val)
    (hfit : ∃ q : Int, IsHalfUp (x.val * y.val) d.val q ∧ q < 2^127) :
    math.fp_core.mul_div_half_up env x y d ⦃ q => IsHalfUp (x.val * y.val) d.val q.val ⦄ := by
  obtain ⟨qf, hqf, hlt⟩ := hfit
  unfold math.fp_core.mul_div_half_up math.fp_core.require_nonzero_divisor
  simp only [massert, show ¬ d = 0#i128 from fun h => by rw [h] at hd; simp at hd,
    show x >= 0#i128 by simp [IScalar.le_equiv, hx], show y >= 0#i128 by simp [IScalar.le_equiv, hy],
    show d > 0#i128 by simp [IScalar.lt_equiv, hd], not_false_eq_true, ↓reduceIte, bind_ok]
  step with try_mul_div_half_up_spec env x y d as ⟨o, _, ho⟩
  have h := ho hx hy hd
  cases o with
  | none => exact absurd hlt (h qf hqf)
  | some v => simpa [core.option.Option.unwrap_or_else, HalfUpResult] using h

theorem mul_div_half_up_returns_iff (env : Env) (x y d : Std.I128) :
    (math.fp_core.mul_div_half_up env x y d ⦃ _ => True ⦄) ↔
      (0 ≤ x.val ∧ 0 ≤ y.val ∧ 0 < d.val ∧
        ∃ q : Int, IsHalfUp (x.val * y.val) d.val q ∧ q < 2^127) := by
  refine ⟨fun h => ?_, fun ⟨hx, hy, hd, hfit⟩ =>
    WP.spec_mono (mul_div_half_up_spec env x y d hx hy hd hfit) fun _ _ => trivial⟩
  obtain ⟨r, hr, _⟩ := spec_imp_eq_ok h
  unfold math.fp_core.mul_div_half_up math.fp_core.require_nonzero_divisor at hr
  by_cases hd0 : d = 0#i128; · simp [massert, hd0] at hr
  by_cases hx : x >= 0#i128; swap; · simp [massert, hd0, hx] at hr
  by_cases hy : y >= 0#i128; swap; · simp [massert, hd0, hx, hy] at hr
  by_cases hdp : d > 0#i128; swap; · simp [massert, hd0, hx, hy, hdp] at hr
  simp only [massert, hd0, hx, hy, hdp, not_false_eq_true, ↓reduceIte, bind_ok] at hr
  simp only [IScalar.le_equiv, IScalar.lt_equiv, GE.ge, GT.gt] at hx hy hdp; simp at hx hy hdp
  obtain ⟨o, ho, hP⟩ := spec_imp_eq_ok (try_mul_div_half_up_spec env x y d)
  rw [ho] at hr
  cases o with
  | none =>
    simp [core.option.Option.unwrap_or_else,
      math.fp_core.mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hr
  | some v =>
    exact ⟨hx, hy, hdp, v.val, hP.2 ⟨hx, hy, hdp⟩, (SorobanLeanAeneas.ResultLemmas.i128_bounds v).2⟩

end RatesAeneas.Proofs
