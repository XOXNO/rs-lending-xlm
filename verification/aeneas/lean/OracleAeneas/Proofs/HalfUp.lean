import OracleAeneas.Proofs.Host
import FixedPoint.HalfUpSpec
import SorobanLeanAeneas.ResultLemmas

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open SorobanLeanAeneas.ResultLemmas
open oracle_aeneas

namespace OracleAeneas.Proofs

theorem i128_prod_bounds (x y : Std.I128) :
    -2^254 ≤ x.val * y.val ∧ x.val * y.val ≤ 2^254 :=
  SorobanLeanAeneas.SdkModels.I256.i128_mul_bound x y

theorem try_mul_div_half_up_spec (env : oracle_soroban_sdk_aeneas_shim.Env) (x y d : Std.I128)
    (hx : 0 ≤ x.val) (hy : 0 ≤ y.val) (hd : 0 < d.val) :
    math.fp_core.try_mul_div_half_up env x y d ⦃ o =>
      match o with
      | some q => IsHalfUp (x.val * y.val) d.val q.val
      | none => ∀ q : Int, IsHalfUp (x.val * y.val) d.val q → 2^127 ≤ q ⦄ := by
  have hb := i128_prod_bounds x y
  have hdb := i128_bounds d
  have hnn : 0 ≤ x.val * y.val := Int.mul_nonneg hx hy
  have hhu := isHalfUp_tdiv (x.val * y.val) d.val hnn hd
  unfold math.fp_core.try_mul_div_half_up
  simp only [show ¬ (x < 0#i128) by simp [IScalar.lt_equiv]; omega,
    show ¬ (y < 0#i128) by simp [IScalar.lt_equiv]; omega,
    show ¬ (d ≤ 0#i128) by simp [IScalar.le_equiv]; omega, ↓reduceIte]
  step as ⟨half, hhalf⟩
  have hhalf' : half.val = d.val / 2 := by rw [hhalf, Int.tdiv_eq_ediv_of_nonneg (by omega)]
  rw [← hhalf] at hhu
  simp only [lift, bind_ok]
  rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl]
  have hmul := core.num.checked_mul_IScalar_bv_spec x y
  have wide : (do
      let (x256, y256, d256) ← math.fp_core.to_i256_operands env x y d
      let i ← oracle_soroban_sdk_aeneas_shim.I256.mul x256 y256
      let i1 ← oracle_soroban_sdk_aeneas_shim.I256.from_i128 env half
      let i2 ← oracle_soroban_sdk_aeneas_shim.I256.add i i1
      let i3 ← oracle_soroban_sdk_aeneas_shim.I256.div i2 d256
      oracle_soroban_sdk_aeneas_shim.I256.to_i128 i3) ⦃ o =>
      match o with
      | some q => IsHalfUp (x.val * y.val) d.val q.val
      | none => ∀ q : Int, IsHalfUp (x.val * y.val) d.val q → 2^127 ≤ q ⦄ := by
    unfold math.fp_core.to_i256_operands
    step as ⟨a, ha⟩; step as ⟨b, hb2⟩; step as ⟨c, hc⟩
    step as ⟨i, hi⟩
    · simp only [oracle_soroban_sdk_aeneas_shim.I256.InRange, ha, hb2, oracle_soroban_sdk_aeneas_shim.I256.MIN_eq,
        oracle_soroban_sdk_aeneas_shim.I256.MAX_eq]; omega
    step as ⟨i1, hi1⟩
    step as ⟨i2, hi2⟩
    · simp only [oracle_soroban_sdk_aeneas_shim.I256.InRange, hi, hi1, ha, hb2, hhalf',
        oracle_soroban_sdk_aeneas_shim.I256.MIN_eq, oracle_soroban_sdk_aeneas_shim.I256.MAX_eq]; omega
    rw [hi, hi1, ha, hb2] at hi2
    have hsn : 0 ≤ x.val * y.val + half.val := by omega
    have hqle : Int.tdiv (x.val * y.val + half.val) d.val ≤ x.val * y.val + half.val := by
      rw [Int.tdiv_eq_ediv_of_nonneg hsn]; exact Int.ediv_le_self _ hsn
    have hq0 : 0 ≤ Int.tdiv (x.val * y.val + half.val) d.val := by
      rw [Int.tdiv_eq_ediv_of_nonneg hsn]; exact Int.ediv_nonneg hsn (by omega)
    step as ⟨i3, hi3⟩
    · simp only [oracle_soroban_sdk_aeneas_shim.I256.InRange, hi2, hc, oracle_soroban_sdk_aeneas_shim.I256.MIN_eq,
        oracle_soroban_sdk_aeneas_shim.I256.MAX_eq]; omega
    rw [hi2, hc] at hi3
    step as ⟨o, ho⟩
    have htm := IScalar.tryMkOpt_eq .I128 (i3 : Int)
    rw [← ho] at htm
    cases o with
    | none =>
      intro q hq; have := IsHalfUp.unique hd hq hhu
      simp only [IScalar.inBounds, IScalarTy.numBits] at htm; rw [this, hi3] at *; omega
    | some v => show IsHalfUp _ _ v.val; rw [htm.1, hi3]; exact hhu
  cases hc : core.num.checked_mul_IScalar x y with
  | none => simp only [core.option.Option.and_then, bind_ok]; exact wide
  | some m =>
    rw [hc] at hmul; obtain ⟨_, _, hm, _⟩ := hmul
    simp only [core.option.Option.and_then,
      math.fp_core.try_mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once]
    rw [show I128.checked_add m half = core.num.checked_add_IScalar m half from rfl]
    have hadd := core.num.checked_add_IScalar_bv_spec m half
    cases ha : core.num.checked_add_IScalar m half with
    | none => simp only [bind_ok]; exact wide
    | some s =>
      rw [ha] at hadd; obtain ⟨_, _, hs, _⟩ := hadd; simp only [bind_ok]
      step as ⟨q, hq⟩; show IsHalfUp _ _ q.val; rw [hq, hs, hm]; exact hhu

theorem try_mul_div_half_up_rejects (env : oracle_soroban_sdk_aeneas_shim.Env) (x y d : Std.I128)
    (h : x.val < 0 ∨ y.val < 0 ∨ d.val ≤ 0) :
    math.fp_core.try_mul_div_half_up env x y d ⦃ o => o = none ⦄ := by
  unfold math.fp_core.try_mul_div_half_up
  rcases h with h | h | h
  · simp [IScalar.lt_equiv, h]
  · by_cases hx : x < 0#i128 <;> simp [hx, IScalar.lt_equiv, h]
  · by_cases hx : x < 0#i128 <;> by_cases hy : y < 0#i128 <;> simp [hx, hy, IScalar.le_equiv, h]

end OracleAeneas.Proofs
