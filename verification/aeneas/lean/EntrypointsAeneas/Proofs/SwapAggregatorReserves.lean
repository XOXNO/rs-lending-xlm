/-
Formal security proofs for Aeneas-extracted `contracts/swap-aggregator/src/{math,storage,fees}.rs`:
1. Checked arithmetic (`checked_add`, `checked_mul`) & `scale_amount` floor/ceil semantics (`math.rs`).
2. Persistent `FeeStorageState` correspondence, `ReserveAccountingInv` preservation, monotonicity,
   and non-underflow across arbitrary operation traces (`storage.rs`).
3. Fee caps (`FEE_CAP = 1000`), negative/`i128::MIN`/overflow/slippage fail-closed rejection,
   and `≤ 10%` fee conservation (`fees.rs`), plus concrete wide-`I256` and multi-step trace witnesses.
-/
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.SwapAggregator
import FixedPoint.FloorCeilSpec
import FixedPoint.Rounding
import SorobanLeanAeneas.Rounding

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open SorobanLeanAeneas
open SorobanLeanAeneas.Tactics (unwrap_ok_inj)
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge
open EntrypointsAeneas.Proofs.SwapAggregator

namespace EntrypointsAeneas.Proofs.SwapAggregatorReserves

/-! ## 1. Checked Arithmetic & `scale_amount` (`math.rs`) -/

private theorem checked_add_none_iff (a b : Std.I128) :
    I128.checked_add a b = none ↔ (a.val + b.val < -2^127 ∨ 2^127 ≤ a.val + b.val) := by
  have hs := I128.checked_add_bv_spec a b
  rw [show I128.checked_add a b = core.num.checked_add_IScalar a b from rfl]
  cases hc : core.num.checked_add_IScalar a b with
  | none =>
    rw [hc] at hs; simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs
    exact ⟨fun _ => by omega, fun _ => rfl⟩
  | some z =>
    rw [hc] at hs; have := i128_bounds z; have := hs.2.2.1
    exact ⟨fun h => by simp at h, fun _ => by omega⟩

private theorem checked_mul_none_iff (a b : Std.I128) :
    I128.checked_mul a b = none ↔ (a.val * b.val < -2^127 ∨ 2^127 ≤ a.val * b.val) := by
  have hs := I128.checked_mul_bv_spec a b
  rw [show I128.checked_mul a b = core.num.checked_mul_IScalar a b from rfl]
  cases hc : core.num.checked_mul_IScalar a b with
  | none =>
    rw [hc] at hs; simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs
    exact ⟨fun _ => by omega, fun _ => rfl⟩
  | some z =>
    rw [hc] at hs; have := i128_bounds z; have := hs.2.2.1
    exact ⟨fun h => by simp at h, fun _ => by omega⟩

theorem checked_add_overflow_fails (env : entrypoints_soroban_sdk_aeneas_shim.Env) (a b : Std.I128)
    (hout : a.val + b.val < -2^127 ∨ 2^127 ≤ a.val + b.val) :
    swap_agg_aeneas.math.checked_add env a b = fail .panic := by
  unfold swap_agg_aeneas.math.checked_add
  simp [(checked_add_none_iff a b).mpr hout, lift, core.option.Option.unwrap_or_else,
    swap_agg_aeneas.math.checked_add.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

theorem checked_add_ok_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env) (a b : Std.I128) :
    (∃ r, swap_agg_aeneas.math.checked_add env a b = ok r ∧ r.val = a.val + b.val) ↔
      (-2^127 ≤ a.val + b.val ∧ a.val + b.val < 2^127) := by
  refine ⟨fun ⟨r, _, hval⟩ => by have := i128_bounds r; omega, fun ⟨hlo, hhi⟩ => ?_⟩
  obtain ⟨c, _, hcv⟩ := ResultLemmas.tryMkOpt_i128_of_bounds hlo hhi
  refine ⟨c, ?_, hcv⟩
  unfold swap_agg_aeneas.math.checked_add
  simp [i128_checked_add_some a b c hcv.symm, lift, core.option.Option.unwrap_or_else]

private theorem checked_add_cases (env : entrypoints_soroban_sdk_aeneas_shim.Env) (a b : Std.I128) :
    (∃ r, swap_agg_aeneas.math.checked_add env a b = ok r) ∨
      swap_agg_aeneas.math.checked_add env a b = fail .panic := by
  by_cases h : -2^127 ≤ a.val + b.val ∧ a.val + b.val < 2^127
  · obtain ⟨r, hr, _⟩ := (checked_add_ok_iff env a b).mpr h; exact Or.inl ⟨r, hr⟩
  · exact Or.inr (checked_add_overflow_fails env a b (by omega))

private theorem i128_sub_cases (a b : Std.I128) :
    (∃ r, a - b = ok r) ∨ a - b = fail .integerOverflow := by
  by_cases h : -2^127 ≤ a.val - b.val ∧ a.val - b.val < 2^127
  · obtain ⟨r, hr, _⟩ := ResultLemmas.tryMkOpt_i128_of_bounds h.1 h.2
    exact Or.inl ⟨r, by change IScalar.tryMk .I128 _ = ok r; simp [IScalar.tryMk, hr, Result.ofOption]⟩
  · have hopt := IScalar.tryMkOpt_eq .I128 (a.val - b.val)
    cases ho : IScalar.tryMkOpt .I128 (a.val - b.val) with
    | none => exact Or.inr (by change IScalar.tryMk .I128 _ = _; simp [IScalar.tryMk, ho, Result.ofOption])
    | some z => rw [ho] at hopt; have := i128_bounds z; omega

theorem checked_add_i128_min_neg_fails (env : entrypoints_soroban_sdk_aeneas_shim.Env) (b : Std.I128)
    (hb : b.val < 0) :
    swap_agg_aeneas.math.checked_add env core.num.I128.MIN b = fail .panic := by
  apply checked_add_overflow_fails
  have : (core.num.I128.MIN).val = -2^127 := by simp [core.num.I128.MIN, I128.rMin]
  omega

theorem checked_mul_overflow_fails (env : entrypoints_soroban_sdk_aeneas_shim.Env) (a b : Std.I128)
    (hout : a.val * b.val < -2^127 ∨ 2^127 ≤ a.val * b.val) :
    swap_agg_aeneas.math.checked_mul env a b = fail .panic := by
  unfold swap_agg_aeneas.math.checked_mul
  simp [(checked_mul_none_iff a b).mpr hout, lift, core.option.Option.unwrap_or_else,
    swap_agg_aeneas.math.checked_mul.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

theorem checked_mul_ok_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env) (a b : Std.I128) :
    (∃ r, swap_agg_aeneas.math.checked_mul env a b = ok r ∧ r.val = a.val * b.val) ↔
      (-2^127 ≤ a.val * b.val ∧ a.val * b.val < 2^127) := by
  refine ⟨fun ⟨r, _, hval⟩ => by have := i128_bounds r; omega, fun ⟨hlo, hhi⟩ => ?_⟩
  obtain ⟨c, _, hcv⟩ := ResultLemmas.tryMkOpt_i128_of_bounds hlo hhi
  refine ⟨c, ?_, hcv⟩
  unfold swap_agg_aeneas.math.checked_mul
  simp [i128_checked_mul_some a b c hcv.symm, lift, core.option.Option.unwrap_or_else]

theorem checked_mul_i128_min_neg_one_fails (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (negOne : Std.I128) (hneg1 : negOne.val = -1) :
    swap_agg_aeneas.math.checked_mul env core.num.I128.MIN negOne = fail .panic := by
  apply checked_mul_overflow_fails
  have hmin : (core.num.I128.MIN).val = -2^127 := by simp [core.num.I128.MIN, I128.rMin]
  rw [hmin, hneg1]; omega

theorem checked_mul_i128_min_neg_fails (env : entrypoints_soroban_sdk_aeneas_shim.Env) (b : Std.I128)
    (hb : b.val < 0) :
    swap_agg_aeneas.math.checked_mul env core.num.I128.MIN b = fail .panic := by
  apply checked_mul_overflow_fails
  have hmin : (core.num.I128.MIN).val = -2^127 := by simp [core.num.I128.MIN, I128.rMin]
  exact Or.inr (by rw [hmin]; nlinarith)

/-! ### Exact `RatioRounding.checked_scale` and `scale_amount` Semantics (via `Rounding`) -/

private def scaleExact (rnd : common.math.RatioRounding) (amount num den : Int) : Int :=
  match rnd with
  | .Floor => (amount * num) / den
  | .Ceil => (amount * num + den - 1) / den

private theorem ceil_ite_eq {p d : Int} (hd : 0 < d) :
    (if p % d = 0 then p / d else p / d + 1) = (p + d - 1) / d := by
  refine Rounding.isCeil_unique hd ?_ (Rounding.add_sub_one_ediv_isCeil p hd)
  unfold Rounding.IsCeil
  have := Int.ediv_mul_add_emod p d
  have := Int.emod_nonneg p (by omega : d ≠ 0)
  have := Int.emod_lt_of_pos p hd
  split_ifs with hm
  · have : (p / d - 1) * d = (p / d) * d - d := by rw [sub_mul, one_mul]
    omega
  · have : (p / d + 1) * d = (p / d) * d + d := by rw [add_mul, one_mul]
    have : p / d + 1 - 1 = p / d := by omega
    rw [this]; omega

private theorem div_rem_i128_nonneg_pos (p d : Std.I128) (hp : 0 ≤ p.val) (hd : 0 < d.val) :
    ∃ val rem : Std.I128,
      core.num.checked_div_IScalar p d = some val ∧
      val.val = p.val / d.val ∧
      p % d = ok rem ∧
      rem.val = p.val % d.val ∧
      ¬ (p < 0#i128) ∧ ¬ (d < 0#i128) := by
  have hdiv := I128.checked_div_bv_spec p d
  cases hc : core.num.checked_div_IScalar p d with
  | none => rw [hc] at hdiv; rcases hdiv with _ | ⟨_, _⟩ <;> omega
  | some val =>
    rw [hc] at hdiv
    have hvt : val.val = p.val / d.val := by
      rw [show val.val = Int.tdiv p.val d.val by simpa using hdiv.2.2.1, Int.tdiv_eq_ediv_of_nonneg hp]
    obtain ⟨rem, hrem, hremv⟩ := ResultLemmas.spec_imp_eq_ok (IScalar.rem_bv_spec (x := p) (y := d) (by omega))
    have hrt : rem.val = p.val % d.val := by
      rw [show rem.val = Int.tmod p.val d.val by simpa using hremv.1, Int.tmod_eq_emod_of_nonneg hp]
    refine ⟨val, rem, rfl, hvt, hrem, hrt, ?_, ?_⟩ <;> (rw [IScalar.lt_equiv]; simp; omega)

private theorem div_floor_i128_nonneg_pos (p d : Std.I128) (hp : 0 ≤ p.val) (hd : 0 < d.val) :
    ∃ q : Std.I128,
      common.math.fp_core.div_floor_i128 p d = ok (some q) ∧
      q.val = p.val / d.val ∧ IsFloor p.val d.val q.val := by
  obtain ⟨val, rem, hc, hvt, hrem, _, hnp, hnd⟩ := div_rem_i128_nonneg_pos p d hp hd
  refine ⟨val, ?_, hvt, hvt ▸ FixedPoint.Rounding.ediv_isFloor p.val hd⟩
  unfold common.math.fp_core.div_floor_i128
  rw [show I128.checked_div p d = core.num.checked_div_IScalar p d from rfl, hc]
  simp only [lift, bind_ok, core.option.Option.Insts.CoreOpsTry_traitTry.branch, hrem]
  by_cases hrz : rem = 0#i128 <;> simp [hrz, hnp, hnd]

private theorem div_ceil_i128_nonneg_pos (p d : Std.I128) (hp : 0 ≤ p.val) (hd : 0 < d.val) :
    ∃ q : Std.I128,
      common.math.fp_core.div_ceil_i128 p d = ok (some q) ∧
      q.val = (p.val + d.val - 1) / d.val ∧ IsCeil p.val d.val q.val := by
  obtain ⟨val, rem, hc, hvt, hrem, hrt, hnp, hnd⟩ := div_rem_i128_nonneg_pos p d hp hd
  unfold common.math.fp_core.div_ceil_i128
  rw [show I128.checked_div p d = core.num.checked_div_IScalar p d from rfl, hc]
  have hceil := ceil_ite_eq (p := p.val) hd
  by_cases hrz : rem = 0#i128
  · have hm0 : p.val % d.val = 0 := by rw [← hrt, hrz]; rfl
    have hveq : val.val = (p.val + d.val - 1) / d.val := by rw [hvt, ← hceil, ite_eq_left hm0]
    refine ⟨val, ?_, hveq, hveq ▸ FixedPoint.Rounding.add_sub_one_ediv_isCeil p.val hd⟩
    simp [lift, core.option.Option.Insts.CoreOpsTry_traitTry.branch, hrem, hrz]
  · have hmnz : p.val % d.val ≠ 0 := fun h0 => hrz (IScalar.eq_of_val_eq (by simp [hrt, h0]))
    have hd2 : 2 ≤ d.val := by
      by_contra h1; have hd1 : d.val = 1 := by omega
      rw [hd1, Int.emod_one] at hmnz; exact hmnz rfl
    have hsum := Int.mul_ediv_add_emod p.val d.val
    have hm_pos : 0 ≤ p.val % d.val := Int.emod_nonneg p.val (by omega)
    have hq_nn : 0 ≤ p.val / d.val := Int.ediv_nonneg hp (by omega)
    have h2le : 2 * (p.val / d.val) ≤ d.val * (p.val / d.val) :=
      mul_le_mul_of_nonneg_right hd2 hq_nn
    have hp_bd := i128_bounds p
    obtain ⟨q, _, hqv⟩ := ResultLemmas.tryMkOpt_i128_of_bounds (v := val.val + 1) (by omega) (by omega)
    have hqeq : q.val = (p.val + d.val - 1) / d.val := by rw [hqv, hvt, ← hceil, ite_eq_right hmnz]
    refine ⟨q, ?_, hqeq, hqeq ▸ FixedPoint.Rounding.add_sub_one_ediv_isCeil p.val hd⟩
    have hadd1 := i128_checked_add_some val 1#i128 q (by
      rw [hqv, show (1#i128 : Std.I128).val = 1 by decide])
    have hrem_nz : rem.val ≠ 0 := by omega
    simp [lift, core.option.Option.Insts.CoreOpsTry_traitTry.branch, hrem, hrem_nz, hnp, hnd, hadd1]

private theorem checked_scale_nonneg_pos_spec
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (amount num den : Std.I128)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : 0 < den.val)
    (rnd : common.math.RatioRounding) :
    (scaleExact rnd amount.val num.val den.val < 2^127 → ∃ r : Std.I128,
      common.math.RatioRounding.checked_scale rnd env amount num den = ok (some r) ∧
      r.val = scaleExact rnd amount.val num.val den.val ∧
      0 ≤ r.val ∧
      (rnd = .Floor → IsFloor (amount.val * num.val) den.val r.val) ∧
      (rnd = .Ceil → IsCeil (amount.val * num.val) den.val r.val)) ∧
    (2^127 ≤ scaleExact rnd amount.val num.val den.val →
      common.math.RatioRounding.checked_scale rnd env amount num den = ok none) := by
  have hdnz : den ≠ 0#i128 := fun h => by rw [h] at hd; simp at hd
  have hprod_nn : 0 ≤ amount.val * num.val := mul_nonneg ha hn
  have hfl_nn : 0 ≤ (amount.val * num.val) / den.val := Int.ediv_nonneg hprod_nn (by omega)
  have hcl_nn : 0 ≤ (amount.val * num.val + den.val - 1) / den.val :=
    Int.ediv_nonneg (by omega) (by omega)
  unfold common.math.RatioRounding.checked_scale
  simp only [hdnz, ↓reduceIte, lift, bind_ok]
  have hmul := I128.checked_mul_bv_spec amount num
  rw [show I128.checked_mul amount num = core.num.checked_mul_IScalar amount num from rfl]
  cases hm : core.num.checked_mul_IScalar amount num with
  | some prod =>
    rw [hm] at hmul; have hpm := hmul.2.2.1
    have hpnn : 0 ≤ prod.val := by rw [hpm]; exact hprod_nn
    cases rnd with
    | Floor =>
      obtain ⟨q, hq, hqv, hqf⟩ := div_floor_i128_nonneg_pos prod den hpnn hd
      have hqex : q.val = (amount.val * num.val) / den.val := by rw [hqv, hpm]
      have := (i128_bounds q).2
      exact ⟨fun _ => ⟨q, hq, hqex, by omega, fun _ => by simpa [hpm] using hqf, by intro; contradiction⟩,
        fun _ => by simp only [scaleExact] at *; omega⟩
    | Ceil =>
      obtain ⟨q, hq, hqv, hqc⟩ := div_ceil_i128_nonneg_pos prod den hpnn hd
      have hqex : q.val = (amount.val * num.val + den.val - 1) / den.val := by rw [hqv, hpm]
      have := (i128_bounds q).2
      exact ⟨fun _ => ⟨q, hq, hqex, by omega, by intro; contradiction, fun _ => by simpa [hpm] using hqc⟩,
        fun _ => by simp only [scaleExact] at *; omega⟩
  | none =>
    have hfits := SdkModels.I256.i128_mul_fits_i256 amount num
    have hi256_prod : SdkModels.I256.mul amount.val num.val = ok (amount.val * num.val) :=
      (SdkModels.I256.mul_ok_iff _ _ _).mpr ⟨hfits, rfl⟩
    have hnonneg : common.math.fp_core.quotient_is_nonnegative amount num den = ok true := by
      unfold common.math.fp_core.quotient_is_nonnegative common.math.fp_core.quotient_is_negative
      by_cases ha0 : amount = 0#i128
      · simp [ha0]
      · by_cases hn0 : num = 0#i128
        · simp [ha0, hn0]
        · have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          have h2 : ¬ (num < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          have h3 : ¬ (den < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          simp [ha0, hn0, h1, h2, h3]
    have hdiv256 : SdkModels.I256.div (amount.val * num.val) den.val =
        ok ((amount.val * num.val) / den.val) :=
      SdkModels.I256.div_ok_of_nonneg_pos hprod_nn hfits.2 hd
    simp only [common.math.fp_core.to_i256_operands, SdkModels.I256.from_i128, bind_ok, hnonneg]
    have hfinish : ∀ (q : Int),
        q = scaleExact rnd amount.val num.val den.val →
        0 ≤ q →
        (do
          let product ← entrypoints_soroban_sdk_aeneas_shim.I256.mul amount.val num.val
          let i ← match rnd with
            | .Floor => common.math.fp_core.div_floor_i256 env product den.val true
            | .Ceil => common.math.fp_core.div_ceil_i256 env product den.val true
          entrypoints_soroban_sdk_aeneas_shim.I256.to_i128 i) = ok (IScalar.tryMkOpt .I128 q) →
        (scaleExact rnd amount.val num.val den.val < 2^127 → ∃ r : Std.I128,
          (do
            let product ← entrypoints_soroban_sdk_aeneas_shim.I256.mul amount.val num.val
            let i ← match rnd with
              | .Floor => common.math.fp_core.div_floor_i256 env product den.val true
              | .Ceil => common.math.fp_core.div_ceil_i256 env product den.val true
            entrypoints_soroban_sdk_aeneas_shim.I256.to_i128 i) = ok (some r) ∧
          r.val = scaleExact rnd amount.val num.val den.val ∧ 0 ≤ r.val ∧
          (rnd = .Floor → IsFloor (amount.val * num.val) den.val r.val) ∧
          (rnd = .Ceil → IsCeil (amount.val * num.val) den.val r.val)) ∧
        (2^127 ≤ scaleExact rnd amount.val num.val den.val →
          (do
            let product ← entrypoints_soroban_sdk_aeneas_shim.I256.mul amount.val num.val
            let i ← match rnd with
              | .Floor => common.math.fp_core.div_floor_i256 env product den.val true
              | .Ceil => common.math.fp_core.div_ceil_i256 env product den.val true
            entrypoints_soroban_sdk_aeneas_shim.I256.to_i128 i) = ok none) := by
      intro q hq hqnn heval
      refine ⟨fun hlt => ?_, fun hge => ?_⟩
      · obtain ⟨r, hr, hrv⟩ := ResultLemmas.tryMkOpt_i128_of_bounds (v := q) (by omega) (by omega)
        refine ⟨r, by rw [heval, hr], hrv.trans hq, by omega,
          fun hf => by subst hf; rw [hrv, hq]; exact FixedPoint.Rounding.ediv_isFloor _ hd,
          fun hc => by subst hc; rw [hrv, hq]; exact FixedPoint.Rounding.add_sub_one_ediv_isCeil _ hd⟩
      · rw [heval, ← SdkModels.I256.to_i128]
        refine (SdkModels.I256.to_i128_none_iff q).mpr ?_
        change ¬ ((-2^127 : Int) ≤ q ∧ q < 2^127); omega
    cases rnd with
    | Floor =>
      apply hfinish ((amount.val * num.val) / den.val) rfl hfl_nn
      simp [hi256_prod, common.math.fp_core.div_floor_i256, hdiv256, SdkModels.I256.to_i128]
    | Ceil =>
      apply hfinish ((amount.val * num.val + den.val - 1) / den.val) rfl hcl_nn
      have hrem256 : SdkModels.I256.rem_euclid (amount.val * num.val) den.val =
          ok ((amount.val * num.val) % den.val) := by
        simp [SdkModels.I256.rem_euclid, show den.val ≠ 0 by omega, show den.val ≠ -1 by omega]; rfl
      have hdiv_le : (amount.val * num.val) / den.val ≤ amount.val * num.val := by
        have := Int.mul_ediv_add_emod (amount.val * num.val) den.val
        have := Int.emod_nonneg (amount.val * num.val) (by omega : den.val ≠ 0)
        nlinarith
      have hadd256 : SdkModels.I256.add ((amount.val * num.val) / den.val) 1 =
          ok ((amount.val * num.val) / den.val + 1) := by
        refine (SdkModels.I256.add_ok_iff _ _ _).mpr ⟨?_, rfl⟩
        have := i128_bounds amount; have := i128_bounds num
        unfold SdkModels.I256.InRange SdkModels.I256.MIN SdkModels.I256.MAX at hfits ⊢
        have : amount.val * num.val < 2^254 := by nlinarith
        omega
      have hceil256 : common.math.fp_core.div_ceil_i256 env (amount.val * num.val) den.val true =
          ok ((amount.val * num.val + den.val - 1) / den.val) := by
        unfold common.math.fp_core.div_ceil_i256
        simp only [SdkModels.I256.from_i128, bind_ok, hdiv256, hrem256,
          core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default, SdkModels.I256.eq]
        by_cases hm : (amount.val * num.val) % den.val = 0 <;>
          simp [hm, hadd256, ← ceil_ite_eq (p := amount.val * num.val) hd]
      simp [hi256_prod, hceil256, SdkModels.I256.to_i128]

private theorem scale_amount_eval_of_valid (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : 0 < den.val) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = (do
      let o ← common.math.RatioRounding.checked_scale rnd env amount num den
      core.option.Option.unwrap_or_else
        swap_agg_aeneas.math.scale_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128 o env) := by
  unfold swap_agg_aeneas.math.scale_amount
  have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h2 : ¬ (num < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h3 : ¬ (den ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
  simp [massert, h1, h2, h3]

private theorem scale_amount_spec_aux (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den r : Std.I128) (rnd : common.math.RatioRounding)
    (h : swap_agg_aeneas.math.scale_amount env amount num den rnd = ok r) :
    0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val ∧ 0 ≤ r.val ∧
    r.val = scaleExact rnd amount.val num.val den.val ∧
    (rnd = .Floor → IsFloor (amount.val * num.val) den.val r.val) ∧
    (rnd = .Ceil → IsCeil (amount.val * num.val) den.val r.val) := by
  have ⟨ha, hn, hd⟩ := scale_amount_ok_implies_valid_operands env amount num den r rnd h
  rw [scale_amount_eval_of_valid env amount num den rnd ha hn hd] at h
  obtain ⟨o, ho, hunwrap⟩ := bind_eq_ok h
  have hOpt : o = some r := unwrap_or_else_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      swap_agg_aeneas.math.scale_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc)
    hunwrap
  subst hOpt
  have hs := checked_scale_nonneg_pos_spec env amount num den ha hn hd rnd
  by_cases hfit : scaleExact rnd amount.val num.val den.val < 2^127
  · obtain ⟨r', hr', hrv, hnn, hfl, hcl⟩ := hs.1 hfit
    rw [hr'] at ho; simp only [ok.injEq, Option.some.injEq] at ho; subst ho
    exact ⟨ha, hn, hd, hnn, hrv, hfl, hcl⟩
  · rw [hs.2 (by omega)] at ho; simp at ho

theorem scale_amount_floor_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den r : Std.I128)
    (h : swap_agg_aeneas.math.scale_amount env amount num den .Floor = ok r) :
    0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val ∧ 0 ≤ r.val ∧
    IsFloor (amount.val * num.val) den.val r.val ∧
    r.val = (amount.val * num.val) / den.val := by
  have ⟨ha, hn, hd, hnn, hrv, hfl, _⟩ := scale_amount_spec_aux env amount num den r .Floor h
  exact ⟨ha, hn, hd, hnn, hfl rfl, hrv⟩

theorem scale_amount_ceil_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den r : Std.I128)
    (h : swap_agg_aeneas.math.scale_amount env amount num den .Ceil = ok r) :
    0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val ∧ 0 ≤ r.val ∧
    IsCeil (amount.val * num.val) den.val r.val ∧
    r.val = (amount.val * num.val + den.val - 1) / den.val := by
  have ⟨ha, hn, hd, hnn, hrv, _, hcl⟩ := scale_amount_spec_aux env amount num den r .Ceil h
  exact ⟨ha, hn, hd, hnn, hcl rfl, hrv⟩

theorem scale_amount_floor_le_ceil (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den rf rc : Std.I128)
    (hf : swap_agg_aeneas.math.scale_amount env amount num den .Floor = ok rf)
    (hc : swap_agg_aeneas.math.scale_amount env amount num den .Ceil = ok rc) :
    rf.val ≤ rc.val ∧ rc.val ≤ rf.val + 1 := by
  have ⟨_, _, hd, _, hfl, _⟩ := scale_amount_floor_spec env amount num den rf hf
  have ⟨_, _, _, _, hcl, _⟩ := scale_amount_ceil_spec env amount num den rc hc
  have hfl' := (FixedPoint.Rounding.isFloor_iff_rounding hd).mp hfl
  have hcl' := (FixedPoint.Rounding.isCeil_iff_rounding hd).mp hcl
  have := Rounding.isFloor_le_isCeil hd hfl' hcl'
  have := Rounding.isCeil_sub_isFloor_le_one hd hfl' hcl'
  omega

theorem scale_amount_zero_operand (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : 0 < den.val)
    (hz : amount.val = 0 ∨ num.val = 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = ok 0#i128 := by
  have hprod0 : amount.val * num.val = 0 := by rcases hz with h | h <;> simp [h]
  have hex0 : scaleExact rnd amount.val num.val den.val = 0 := by
    cases rnd <;> simp [scaleExact, hprod0]
    exact Int.ediv_eq_zero_of_lt (by omega) (by omega)
  obtain ⟨r, hr, hrv, _⟩ := (checked_scale_nonneg_pos_spec env amount num den ha hn hd rnd).1 (by omega)
  have hr0 : r = 0#i128 := IScalar.eq_of_val_eq (by rw [hrv, hex0]; decide)
  subst hr0
  rw [scale_amount_eval_of_valid env amount num den rnd ha hn hd]
  simp [hr, core.option.Option.unwrap_or_else]

theorem scale_amount_rejects_invalid_or_i128_min (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (hbad : amount.val < 0 ∨ num.val < 0 ∨ den.val ≤ 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .assertionFailure := by
  by_cases ha : amount.val < 0
  · exact scale_amount_rejects_neg_amount env amount num den rnd ha
  · by_cases hn : num.val < 0
    · exact scale_amount_rejects_neg_numerator env amount num den rnd (by omega) hn
    · exact scale_amount_rejects_nonpos_denominator env amount num den rnd (by omega) (by omega) (by omega)

theorem scale_amount_overflow_fails (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : 0 < den.val)
    (hover : 2^127 ≤ match rnd with
      | .Floor => (amount.val * num.val) / den.val
      | .Ceil => (amount.val * num.val + den.val - 1) / den.val) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .panic := by
  have hnone := (checked_scale_nonneg_pos_spec env amount num den ha hn hd rnd).2
    (by cases rnd <;> exact hover)
  rw [scale_amount_eval_of_valid env amount num den rnd ha hn hd]
  simp [hnone, core.option.Option.unwrap_or_else,
    swap_agg_aeneas.math.scale_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

theorem scale_amount_ok_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding) :
    (∃ r, swap_agg_aeneas.math.scale_amount env amount num den rnd = ok r) ↔
      (0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val ∧
        (match rnd with
         | .Floor => (amount.val * num.val) / den.val
         | .Ceil => (amount.val * num.val + den.val - 1) / den.val) < 2^127) := by
  refine ⟨fun ⟨r, hr⟩ => ?_, fun ⟨ha, hn, hd, hfit⟩ => ?_⟩
  · have ⟨ha, hn, hd, _, hrv, _⟩ := scale_amount_spec_aux env amount num den r rnd hr
    exact ⟨ha, hn, hd, by cases rnd <;> (simp only [scaleExact] at hrv; rw [← hrv]; exact (i128_bounds r).2)⟩
  · obtain ⟨r, hr, _⟩ := (checked_scale_nonneg_pos_spec env amount num den ha hn hd rnd).1
      (by cases rnd <;> exact hfit)
    exact ⟨r, by rw [scale_amount_eval_of_valid env amount num den rnd ha hn hd]; simp [hr, core.option.Option.unwrap_or_else]⟩

/-! ## 2. Storage Reserve Accounting & Monotonicity (`storage.rs`) -/

structure FeeStorageState where
  get : swap_agg_aeneas.types.DataKey → Option Std.I128

namespace FeeStorageState

def empty : FeeStorageState := ⟨fun _ => none⟩

open Classical in
noncomputable def set (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) (v : Std.I128) :
    FeeStorageState :=
  ⟨fun k' => if k' = k then some v else s.get k'⟩

open Classical in
noncomputable def remove (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) :
    FeeStorageState :=
  ⟨fun k' => if k' = k then none else s.get k'⟩

def readVal (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) : Int :=
  match s.get k with | some v => v.val | none => 0

def readI128 (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) : Std.I128 :=
  (s.get k).getD 0#i128

theorem readI128_val (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) :
    (s.readI128 k).val = s.readVal k := by
  unfold readI128 readVal; cases s.get k <;> simp

def adminFee (s : FeeStorageState) (tok : entrypoints_soroban_sdk_aeneas_shim.Address) : Int :=
  s.readVal (.AdminFee tok)

def referralFee (s : FeeStorageState) (id : Std.U64) (tok : entrypoints_soroban_sdk_aeneas_shim.Address) :
    Int :=
  s.readVal (.ReferralFee id tok)

def reservedTotal (s : FeeStorageState) (tok : entrypoints_soroban_sdk_aeneas_shim.Address) : Int :=
  s.readVal (.ReservedTotal tok)

noncomputable def totalReferralFee (s : FeeStorageState)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) : Int :=
  ∑ᶠ id : Std.U64, s.referralFee id tok

theorem readVal_set_same (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) (v : Std.I128) :
    (s.set k v).readVal k = v.val := by simp [set, readVal]

theorem readVal_set_other (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (v : Std.I128) (hne : k' ≠ k) :
    (s.set k v).readVal k' = s.readVal k' := by simp [set, readVal, hne]

theorem readVal_remove_same (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) :
    (s.remove k).readVal k = 0 := by simp [remove, readVal]

theorem readVal_remove_other (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (hne : k' ≠ k) :
    (s.remove k).readVal k' = s.readVal k' := by simp [remove, readVal, hne]

theorem get_set_other (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (v : Std.I128) (hne : k' ≠ k) :
    (s.set k v).get k' = s.get k' := by simp [set, hne]

theorem get_remove_other (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (hne : k' ≠ k) :
    (s.remove k).get k' = s.get k' := by simp [remove, hne]

end FeeStorageState

open Classical in
private theorem readVal_set_ite (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (v : Std.I128) :
    (s.set k v).readVal k' = if k' = k then v.val else s.readVal k' := by
  by_cases h : k' = k <;> simp [FeeStorageState.set, FeeStorageState.readVal, h]

open Classical in
private theorem readVal_remove_ite (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey) :
    (s.remove k).readVal k' = if k' = k then 0 else s.readVal k' := by
  by_cases h : k' = k <;> simp [FeeStorageState.remove, FeeStorageState.readVal, h]

structure ReserveAccountingInv (s : FeeStorageState) : Prop where
  finiteSupport : ∀ tok, (Function.support (fun id => s.referralFee id tok)).Finite
  reservedNonneg : ∀ tok, 0 ≤ s.reservedTotal tok
  adminNonneg : ∀ tok, 0 ≤ s.adminFee tok
  referralNonneg : ∀ id tok, 0 ≤ s.referralFee id tok
  reserveEq : ∀ tok, s.reservedTotal tok = s.adminFee tok + s.totalReferralFee tok

theorem empty_satisfies_ReserveAccountingInv : ReserveAccountingInv FeeStorageState.empty where
  finiteSupport _ := by simp [FeeStorageState.empty, FeeStorageState.referralFee, FeeStorageState.readVal]
  reservedNonneg _ := by simp [FeeStorageState.empty, FeeStorageState.reservedTotal, FeeStorageState.readVal]
  adminNonneg _ := by simp [FeeStorageState.empty, FeeStorageState.adminFee, FeeStorageState.readVal]
  referralNonneg _ _ := by simp [FeeStorageState.empty, FeeStorageState.referralFee, FeeStorageState.readVal]
  reserveEq _ := by
    simp [FeeStorageState.empty, FeeStorageState.reservedTotal, FeeStorageState.adminFee,
      FeeStorageState.totalReferralFee, FeeStorageState.referralFee, FeeStorageState.readVal]

private theorem finsum_update_add {α : Type _} [DecidableEq α] (f : α → Int)
    (hfin : (Function.support f).Finite) (k : α) (newVal : Int) :
    (Function.support (Function.update f k newVal)).Finite ∧
    (∑ᶠ x : α, Function.update f k newVal x) = (∑ᶠ x : α, f x) - f k + newVal := by
  have hsub : Function.support (Function.update f k newVal) ⊆ insert k (Function.support f) := fun x hx => by
    simp only [Function.mem_support, Function.update, ne_eq] at hx
    by_cases hxk : x = k
    · subst hxk; simp
    · simp only [hxk, ↓reduceDIte] at hx; exact Set.mem_insert_of_mem k hx
  refine ⟨(hfin.insert k).subset hsub, ?_⟩
  let S : Finset α := insert k hfin.toFinset
  have hS1 : Function.support f ⊆ (S : Set α) := fun x hx => by simp [S, hx]
  have hS2 : Function.support (Function.update f k newVal) ⊆ (S : Set α) := fun x hx => by
    rcases hsub hx with rfl | hx' <;> simp [S, *]
  rw [finsum_eq_sum_of_support_subset f hS1, finsum_eq_sum_of_support_subset _ hS2]
  have hkS : k ∈ S := Finset.mem_insert_self k _
  rw [← Finset.add_sum_erase S f hkS, ← Finset.add_sum_erase S (Function.update f k newVal) hkS]
  have her : (∑ x ∈ S.erase k, Function.update f k newVal x) = ∑ x ∈ S.erase k, f x :=
    Finset.sum_congr rfl fun x hx => by simp [Function.update, (Finset.mem_erase.mp hx).1]
  rw [her, Function.update_self]; omega

private theorem single_le_finsum_of_nonneg {α : Type _} [DecidableEq α] (f : α → Int)
    (hfin : (Function.support f).Finite) (hnn : ∀ x, 0 ≤ f x) (k : α) :
    f k ≤ ∑ᶠ x : α, f x := by
  have hS : Function.support f ⊆ ((insert k hfin.toFinset : Finset α) : Set α) := fun x hx => by
    simp [hx]
  rw [finsum_eq_sum_of_support_subset f hS]
  exact Finset.single_le_sum (fun x _ => hnn x) (Finset.mem_insert_self k _)

/-- Reusable delta-preservation combinator for `ReserveAccountingInv`. -/
private theorem reserveInv_of_deltas {s s' : FeeStorageState} (hinv : ReserveAccountingInv s)
    (t0 : entrypoints_soroban_sdk_aeneas_shim.Address) (id0 : Std.U64) (da dr : Int)
    (hadm_nn : 0 ≤ s.adminFee t0 + da) (href_nn : 0 ≤ s.referralFee id0 t0 + dr)
    (hadm : ∀ t, s'.adminFee t = if t = t0 then s.adminFee t0 + da else s.adminFee t)
    (href : ∀ id t, s'.referralFee id t =
      if id = id0 ∧ t = t0 then s.referralFee id0 t0 + dr else s.referralFee id t)
    (hres : ∀ t, s'.reservedTotal t =
      if t = t0 then s.reservedTotal t0 + da + dr else s.reservedTotal t) :
    ReserveAccountingInv s' := by
  have hUpd : (fun id => s'.referralFee id t0) =
      Function.update (fun id => s.referralFee id t0) id0 (s.referralFee id0 t0 + dr) := by
    funext id; rw [href id t0]
    by_cases hid : id = id0 <;> simp [Function.update, hid]
  have hRefOth : ∀ t, t ≠ t0 → (fun id => s'.referralFee id t) = (fun id => s.referralFee id t) := by
    intro t ht; funext id; simp [href id t, ht]
  have hFinsum := finsum_update_add (fun id => s.referralFee id t0) (hinv.finiteSupport t0) id0
    (s.referralFee id0 t0 + dr)
  have hfin' : ∀ t, (Function.support (fun id => s'.referralFee id t)).Finite := fun t => by
    by_cases ht : t = t0
    · rw [ht, hUpd]; exact hFinsum.1
    · rw [hRefOth t ht]; exact hinv.finiteSupport t
  have hadm' : ∀ t, 0 ≤ s'.adminFee t := fun t => by
    rw [hadm t]; split_ifs; exacts [hadm_nn, hinv.adminNonneg t]
  have href' : ∀ id t, 0 ≤ s'.referralFee id t := fun id t => by
    rw [href id t]; split_ifs; exacts [href_nn, hinv.referralNonneg id t]
  have heq' : ∀ t, s'.reservedTotal t = s'.adminFee t + s'.totalReferralFee t := fun t => by
    rw [hres t, hadm t]
    by_cases ht : t = t0
    · subst ht; simp only [↓reduceIte, FeeStorageState.totalReferralFee] at *
      rw [hUpd, hFinsum.2]; have := hinv.reserveEq t; unfold FeeStorageState.totalReferralFee at this; omega
    · simp only [ht, ↓reduceIte, FeeStorageState.totalReferralFee, hRefOth t ht]
      exact hinv.reserveEq t
  refine ⟨hfin', fun t => ?_, hadm', href', heq'⟩
  have h0 := single_le_finsum_of_nonneg (fun id => s'.referralFee id t) (hfin' t) (fun id => href' id t) 0#u64
  have := hadm' t; have := href' 0#u64 t
  rw [heq' t]; unfold FeeStorageState.totalReferralFee; omega

def HostMatchesFeeStorage (s : FeeStorageState) : Prop :=
  ∀ k, hostPersistentGet Std.I128 k = ok (s.get k)

private theorem unwrap_or_get_eq (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) :
    core.option.Option.unwrap_or (s.get k) 0#i128 = s.readI128 k := by
  unfold FeeStorageState.readI128; cases s.get k <;> rfl

private theorem extend_persistent_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : swap_agg_aeneas.types.DataKey) :
    swap_agg_aeneas.storage.extend_persistent env key = ok () := by
  unfold swap_agg_aeneas.storage.extend_persistent
  have h1 : common.constants.shared.TTL_THRESHOLD_SHARED = ok 518400#u32 := by
    unfold common.constants.shared.TTL_THRESHOLD_SHARED
      common.constants.shared.TTL_THRESHOLD_SAFETY_DAYS common.constants.shared.ONE_DAY_LEDGERS
    exact u32_mul_ok _ _ _ (by decide)
  have h2 : common.constants.shared.TTL_BUMP_SHARED = ok 3110400#u32 := by
    unfold common.constants.shared.TTL_BUMP_SHARED common.constants.shared.TTL_BUMP_SHARED_DAYS
      common.constants.shared.ONE_DAY_LEDGERS
    exact u32_mul_ok _ _ _ (by decide)
  simp [entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.extend_ttl, h1, h2]

def bucketTokenPure (key : swap_agg_aeneas.types.DataKey) :
    Result entrypoints_soroban_sdk_aeneas_shim.Address :=
  match key with
  | .AdminFee tok => ok tok
  | .ReferralFee _ tok => ok tok
  | _ => fail .panic

theorem bucket_token_eq_pure (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : swap_agg_aeneas.types.DataKey) :
    swap_agg_aeneas.storage.bucket_token env key = bucketTokenPure key := by
  cases key <;>
    simp [swap_agg_aeneas.storage.bucket_token, bucketTokenPure,
      entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone]

noncomputable def creditBucketStep (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey)
    (amount : Std.I128) : Result FeeStorageState := do
  let cur := s.readI128 key
  let next ← swap_agg_aeneas.math.checked_add () cur amount
  ok (s.set key next)

noncomputable def reserveStep (s : FeeStorageState) (tok : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) : Result FeeStorageState := do
  massert (¬ (amount < 0#i128))
  if amount = 0#i128 then ok s
  else
    let cur := s.readI128 (.ReservedTotal tok)
    let next ← swap_agg_aeneas.math.checked_add () cur amount
    ok (s.set (.ReservedTotal tok) next)

noncomputable def accumulateSwapFeesStep (s : FeeStorageState)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (static_amount referral_amount : Std.I128) : Result FeeStorageState := do
  let p1 ←
    if static_amount > 0#i128 then
      let s' ← creditBucketStep s (.AdminFee tok) static_amount
      let r ← swap_agg_aeneas.math.checked_add () 0#i128 static_amount
      ok (s', r)
    else ok (s, 0#i128)
  let p2 ←
    if referral_amount > 0#i128 then
      let s' ← creditBucketStep p1.1 (.ReferralFee referral_id tok) referral_amount
      let r ← swap_agg_aeneas.math.checked_add () p1.2 referral_amount
      ok (s', r)
    else ok p1
  reserveStep p2.1 tok p2.2

noncomputable def releaseStep (s : FeeStorageState) (tok : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) : Result FeeStorageState := do
  let cur := s.readI128 (.ReservedTotal tok)
  massert (¬ (cur < amount))
  let next ← cur - amount
  if next = 0#i128 then ok (s.remove (.ReservedTotal tok))
  else ok (s.set (.ReservedTotal tok) next)

noncomputable def takeFeeBucketStep (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey) :
    Result (Std.I128 × FeeStorageState) := do
  let amount := s.readI128 key
  if amount > 0#i128 then
    let s1 := s.remove key
    let tok ← bucketTokenPure key
    let s2 ← releaseStep s1 tok amount
    ok (amount, s2)
  else ok (amount, s)

noncomputable def accumulateFeeStep (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey)
    (amount : Std.I128) : Result FeeStorageState := do
  let tok ← bucketTokenPure key
  let s1 ← creditBucketStep s key amount
  reserveStep s1 tok amount

private def eraseResult {α : Type _} (r : Result α) : Result Unit :=
  do let _ ← r; ok ()

private def mapFst {α β : Type _} (r : Result (α × β)) : Result α :=
  do let p ← r; ok p.1

/-! ### Exact Correspondence Between Aeneas `swap_agg_aeneas.storage.*` and `FeeStorageState` -/

theorem credit_bucket_corresponds_of_key (s : FeeStorageState)
    (key : swap_agg_aeneas.types.DataKey) (amount : Std.I128)
    (hk : hostPersistentGet Std.I128 key = ok (s.get key)) :
    swap_agg_aeneas.storage.credit_bucket () key amount =
      eraseResult (creditBucketStep s key amount) := by
  unfold swap_agg_aeneas.storage.credit_bucket creditBucketStep eraseResult
  simp only [entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.get, hk, bind_ok, unwrap_or_get_eq, lift,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set, extend_persistent_ok]
  rcases checked_add_cases () (s.readI128 key) amount with ⟨r, hr⟩ | hf <;> simp [*]

theorem reserve_corresponds_of_key (s : FeeStorageState)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (amount : Std.I128)
    (hk : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
      ok (s.get (.ReservedTotal tok))) :
    swap_agg_aeneas.storage.reserve () tok amount =
      eraseResult (reserveStep s tok amount) := by
  unfold swap_agg_aeneas.storage.reserve reserveStep eraseResult
  by_cases hneg : amount < 0#i128
  · simp [massert, hneg]
  · simp only [massert, hneg, not_false_eq_true, ↓reduceIte, bind_ok]
    by_cases hz : amount = 0#i128
    · simp [hz]
    · simp only [hz, ↓reduceIte, entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
        entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
        entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.get, hk, bind_ok, unwrap_or_get_eq, lift,
        entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set, extend_persistent_ok]
      rcases checked_add_cases () (s.readI128 (.ReservedTotal tok)) amount with ⟨r, hr⟩ | hf <;> simp [*]

theorem release_corresponds_of_key (s : FeeStorageState)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (amount : Std.I128)
    (hk : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
      ok (s.get (.ReservedTotal tok))) :
    swap_agg_aeneas.storage.release () tok amount =
      eraseResult (releaseStep s tok amount) := by
  unfold swap_agg_aeneas.storage.release releaseStep eraseResult
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.get, hk, bind_ok, unwrap_or_get_eq, lift]
  by_cases hlt : s.readI128 (.ReservedTotal tok) < amount
  · simp [massert, hlt]
  · simp only [massert, hlt, not_false_eq_true, ↓reduceIte, bind_ok]
    rcases i128_sub_cases (s.readI128 (.ReservedTotal tok)) amount with ⟨next, hsub⟩ | hfail
    · by_cases hnz : next = 0#i128 <;>
        simp [hsub, hnz, entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.remove,
          entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set, extend_persistent_ok]
    · simp [hfail]

theorem accumulate_swap_fees_corresponds (s : FeeStorageState) (hmatch : HostMatchesFeeStorage s)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (static_amount referral_amount : Std.I128) :
    swap_agg_aeneas.storage.accumulate_swap_fees () tok referral_id static_amount referral_amount =
      eraseResult (accumulateSwapFeesStep s tok referral_id static_amount referral_amount) := by
  unfold swap_agg_aeneas.storage.accumulate_swap_fees accumulateSwapFeesStep eraseResult
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, bind_ok]
  by_cases hs : static_amount > 0#i128
  · simp only [hs, ↓reduceIte,
      credit_bucket_corresponds_of_key s (.AdminFee tok) static_amount (hmatch (.AdminFee tok))]
    unfold eraseResult creditBucketStep
    rcases checked_add_cases () (s.readI128 (.AdminFee tok)) static_amount with ⟨v1, hca1⟩ | hf
    · simp only [hca1, bind_ok]
      rcases checked_add_cases () 0#i128 static_amount with ⟨r1, hra1⟩ | hf2
      · simp only [hra1, bind_ok]
        have hkRef1 : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReferralFee referral_id tok) =
            ok ((s.set (.AdminFee tok) v1).get (.ReferralFee referral_id tok)) := by
          rw [FeeStorageState.get_set_other _ _ _ _ (by simp), hmatch]
        have hkRes1 : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
            ok ((s.set (.AdminFee tok) v1).get (.ReservedTotal tok)) := by
          rw [FeeStorageState.get_set_other _ _ _ _ (by simp), hmatch]
        by_cases hr : referral_amount > 0#i128
        · simp only [hr, ↓reduceIte,
            credit_bucket_corresponds_of_key _ (.ReferralFee referral_id tok) referral_amount hkRef1]
          unfold eraseResult creditBucketStep
          rcases checked_add_cases ()
              ((s.set (.AdminFee tok) v1).readI128 (.ReferralFee referral_id tok)) referral_amount with
            ⟨v2, hca2⟩ | hf3
          · simp only [hca2, bind_ok]
            rcases checked_add_cases () r1 referral_amount with ⟨r2, hra2⟩ | hf4
            · simp only [hra2, bind_ok]
              exact reserve_corresponds_of_key _ tok r2
                (by rw [FeeStorageState.get_set_other _ _ _ _ (by simp)]; exact hkRes1)
            · simp [hf4]
          · simp [hf3]
        · simp only [hr, ↓reduceIte, bind_ok]
          exact reserve_corresponds_of_key _ tok r1 hkRes1
      · simp [hf2]
    · simp [hf]
  · simp only [hs, ↓reduceIte, bind_ok]
    by_cases hr : referral_amount > 0#i128
    · simp only [hr, ↓reduceIte, credit_bucket_corresponds_of_key s (.ReferralFee referral_id tok)
        referral_amount (hmatch (.ReferralFee referral_id tok))]
      unfold eraseResult creditBucketStep
      rcases checked_add_cases () (s.readI128 (.ReferralFee referral_id tok)) referral_amount with
        ⟨v2, hca2⟩ | hf3
      · simp only [hca2, bind_ok]
        rcases checked_add_cases () 0#i128 referral_amount with ⟨r2, hra2⟩ | hf4
        · simp only [hra2, bind_ok]
          exact reserve_corresponds_of_key _ tok r2
            (by rw [FeeStorageState.get_set_other _ _ _ _ (by simp), hmatch])
        · simp [hf4]
      · simp [hf3]
    · simp only [hr, ↓reduceIte, bind_ok]
      exact reserve_corresponds_of_key s tok 0#i128 (hmatch (.ReservedTotal tok))

theorem take_fee_bucket_corresponds (s : FeeStorageState) (hmatch : HostMatchesFeeStorage s)
    (key : swap_agg_aeneas.types.DataKey) :
    swap_agg_aeneas.storage.take_fee_bucket () key =
      mapFst (takeFeeBucketStep s key) := by
  unfold swap_agg_aeneas.storage.take_fee_bucket takeFeeBucketStep mapFst
  simp only [entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.get, hmatch key, bind_ok, unwrap_or_get_eq, lift,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.remove, bucket_token_eq_pure]
  by_cases hpos : s.readI128 key > 0#i128
  · simp only [hpos, ↓reduceIte]
    have hbt : (∃ tok, bucketTokenPure key = ok tok ∧
          swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠ key) ∨
        bucketTokenPure key = fail .panic := by
      cases key <;> simp [bucketTokenPure]
    rcases hbt with ⟨tok, hbt, hne⟩ | hfail
    · have hk : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
          ok ((s.remove key).get (.ReservedTotal tok)) := by
        rw [FeeStorageState.get_remove_other _ _ _ hne, hmatch]
      simp only [hbt, bind_ok, release_corresponds_of_key (s.remove key) tok (s.readI128 key) hk]
      unfold eraseResult releaseStep
      by_cases hlt : (s.remove key).readI128 (.ReservedTotal tok) < s.readI128 key
      · simp [massert, hlt]
      · simp only [massert, hlt, not_false_eq_true, ↓reduceIte, bind_ok]
        rcases i128_sub_cases ((s.remove key).readI128 (.ReservedTotal tok)) (s.readI128 key) with
          ⟨next, hsub⟩ | hfail2
        · by_cases hnz : next = 0#i128 <;> simp [hsub, hnz]
        · simp [hfail2]
    · simp [hfail]
  · simp [hpos]

/-! ### Direct Aeneas Function Specs (`storage.rs`) & Stateful Invariant Preservation -/

theorem credit_bucket_ok_iff (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey)
    (amount : Std.I128) (hk : hostPersistentGet Std.I128 key = ok (s.get key)) :
    (swap_agg_aeneas.storage.credit_bucket () key amount = ok ()) ↔
      (-2^127 ≤ s.readVal key + amount.val ∧ s.readVal key + amount.val < 2^127) := by
  rw [credit_bucket_corresponds_of_key s key amount hk]
  unfold creditBucketStep eraseResult
  simp only [← FeeStorageState.readI128_val]
  refine ⟨fun h => ?_, fun hrange => ?_⟩
  · obtain ⟨v, hv, _⟩ := bind_eq_ok h; obtain ⟨w, hadd, _⟩ := bind_eq_ok hv
    exact (checked_add_ok_iff () (s.readI128 key) amount).mp ⟨w, hadd, checked_add_eq_ok () _ _ w hadd⟩
  · obtain ⟨r, hr, _⟩ := (checked_add_ok_iff () (s.readI128 key) amount).mpr hrange
    simp [hr]

theorem reserveStep_spec {s s' : FeeStorageState} {tok : entrypoints_soroban_sdk_aeneas_shim.Address}
    {amt : Std.I128} (h : reserveStep s tok amt = ok s') :
    0 ≤ amt.val ∧
    s'.reservedTotal tok = s.reservedTotal tok + amt.val ∧
    s.reservedTotal tok ≤ s'.reservedTotal tok ∧
    (0 ≤ s.reservedTotal tok → 0 ≤ s'.reservedTotal tok) ∧
    (∀ k, k ≠ .ReservedTotal tok → s'.get k = s.get k) := by
  unfold reserveStep at h
  obtain ⟨_, hnn, h⟩ := bind_eq_ok h
  have hge0 : 0 ≤ amt.val := by
    have h' := massert_eq_ok hnn; rw [IScalar.lt_equiv] at h'; simpa using h'
  by_cases hz : amt = 0#i128
  · subst hz; simp only [↓reduceIte, ok.injEq] at h; subst h
    exact ⟨by decide, by simp, le_rfl, id, fun _ _ => rfl⟩
  · simp only [hz, ↓reduceIte] at h
    obtain ⟨next, hadd, hret⟩ := bind_eq_ok h; cases unwrap_ok_inj hret
    have hnv := checked_add_eq_ok () (s.readI128 (.ReservedTotal tok)) amt next hadd
    rw [FeeStorageState.readI128_val] at hnv
    unfold FeeStorageState.reservedTotal
    refine ⟨hge0, ?_, ?_, ?_, fun k hk => FeeStorageState.get_set_other s _ k next hk⟩ <;>
      simp [FeeStorageState.readVal_set_same, hnv] <;> omega

theorem reserveStep_rejects_negative (s : FeeStorageState) (tok : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amt : Std.I128) (hneg : amt.val < 0) :
    reserveStep s tok amt = fail .assertionFailure := by
  unfold reserveStep
  have hlt : amt < 0#i128 := by rw [IScalar.lt_equiv]; simpa using hneg
  simp [massert, hlt]

theorem releaseStep_spec {s s' : FeeStorageState} {tok : entrypoints_soroban_sdk_aeneas_shim.Address}
    {amt : Std.I128} (h : releaseStep s tok amt = ok s') :
    amt.val ≤ s.reservedTotal tok ∧
    0 ≤ s.reservedTotal tok - amt.val ∧
    s'.reservedTotal tok = s.reservedTotal tok - amt.val ∧
    0 ≤ s'.reservedTotal tok ∧
    (0 ≤ amt.val → s'.reservedTotal tok ≤ s.reservedTotal tok) ∧
    (∀ k, k ≠ .ReservedTotal tok → s'.get k = s.get k) := by
  unfold releaseStep at h
  obtain ⟨_, hle, h⟩ := bind_eq_ok h
  have hle' : amt.val ≤ s.reservedTotal tok := by
    have ha := massert_eq_ok hle
    rw [IScalar.lt_equiv, FeeStorageState.readI128_val] at ha
    unfold FeeStorageState.reservedTotal; omega
  obtain ⟨next, hsub, hret⟩ := bind_eq_ok h
  have hnv := i128_sub_eq_ok hsub; rw [FeeStorageState.readI128_val] at hnv
  unfold FeeStorageState.reservedTotal at hle' ⊢
  by_cases hz : next = 0#i128
  · simp only [hz, ↓reduceIte, ok.injEq] at hret; subst hret
    have hn0 : next.val = 0 := by rw [hz]; rfl
    refine ⟨hle', by omega, ?_, ?_, ?_, fun k hk => FeeStorageState.get_remove_other s _ k hk⟩ <;>
      simp [FeeStorageState.readVal_remove_same] <;> omega
  · simp only [hz, ↓reduceIte, ok.injEq] at hret; subst hret
    refine ⟨hle', by omega, ?_, ?_, ?_, fun k hk => FeeStorageState.get_set_other s _ k next hk⟩ <;>
      simp [FeeStorageState.readVal_set_same] <;> omega

theorem releaseStep_rejects_underflow (s : FeeStorageState) (tok : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amt : Std.I128) (hunder : s.reservedTotal tok < amt.val) :
    releaseStep s tok amt = fail .assertionFailure := by
  unfold releaseStep
  have hlt : s.readI128 (.ReservedTotal tok) < amt := by
    rw [IScalar.lt_equiv, FeeStorageState.readI128_val]; exact hunder
  simp [massert, hlt]

private theorem readVal_eq_of_get_eq {s1 s2 : FeeStorageState} {k : swap_agg_aeneas.types.DataKey}
    (h : s1.get k = s2.get k) : s1.readVal k = s2.readVal k := by
  unfold FeeStorageState.readVal; rw [h]

theorem accumulateSwapFeesStep_preserves_inv
    (s s' : FeeStorageState) (hinv : ReserveAccountingInv s)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (static_amount referral_amount : Std.I128)
    (h : accumulateSwapFeesStep s tok referral_id static_amount referral_amount = ok s') :
    ReserveAccountingInv s' ∧
    0 ≤ s'.reservedTotal tok ∧
    s.reservedTotal tok ≤ s'.reservedTotal tok ∧
    s'.reservedTotal tok = s.reservedTotal tok +
      (if 0 < static_amount.val then static_amount.val else 0) +
      (if 0 < referral_amount.val then referral_amount.val else 0) ∧
    s'.adminFee tok = s.adminFee tok + (if 0 < static_amount.val then static_amount.val else 0) ∧
    s'.referralFee referral_id tok =
      s.referralFee referral_id tok + (if 0 < referral_amount.val then referral_amount.val else 0) ∧
    (∀ t, t ≠ tok → s'.reservedTotal t = s.reservedTotal t) := by
  unfold accumulateSwapFeesStep at h
  obtain ⟨⟨s1, r1⟩, h1, h⟩ := bind_eq_ok h
  obtain ⟨⟨s2, r2⟩, h2, h3⟩ := bind_eq_ok h
  let da := if 0 < static_amount.val then static_amount.val else 0
  let dr := if 0 < referral_amount.val then referral_amount.val else 0
  have hStep1 : (∀ t, s1.adminFee t = if t = tok then s.adminFee tok + da else s.adminFee t) ∧
      (∀ id t, s1.referralFee id t = s.referralFee id t) ∧
      (∀ t, s1.reservedTotal t = s.reservedTotal t) ∧ r1.val = da := by
    by_cases hs : static_amount > 0#i128
    · have hs' : 0 < static_amount.val := by
        change 0#i128 < static_amount at hs; rw [IScalar.lt_equiv] at hs; simpa using hs
      simp only [hs, ↓reduceIte] at h1
      obtain ⟨sa, hsa, h1⟩ := bind_eq_ok h1
      obtain ⟨ra, hra, hret⟩ := bind_eq_ok h1
      obtain ⟨rfl, rfl⟩ := Prod.mk.inj (unwrap_ok_inj hret)
      unfold creditBucketStep at hsa
      obtain ⟨nx, hnx, hsa⟩ := bind_eq_ok hsa; cases unwrap_ok_inj hsa
      have hv := checked_add_eq_ok () (s.readI128 (.AdminFee tok)) static_amount nx hnx
      have hrv := checked_add_eq_ok () 0#i128 static_amount ra hra
      rw [FeeStorageState.readI128_val] at hv
      refine ⟨fun t => ?_, fun id t => ?_, fun t => ?_, by simp [da, hs', hrv]⟩
      · by_cases ht : t = tok <;> simp [FeeStorageState.adminFee, readVal_set_ite, hv, da, hs', ht]
      · simp [FeeStorageState.referralFee, readVal_set_ite]
      · simp [FeeStorageState.reservedTotal, readVal_set_ite]
    · have hs' : ¬ (0 < static_amount.val) := by
        change ¬ (0#i128 < static_amount) at hs; rw [IScalar.lt_equiv] at hs; simpa using hs
      simp only [hs, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h1; obtain ⟨rfl, rfl⟩ := h1
      exact ⟨fun t => by by_cases ht : t = tok <;> simp [da, hs', ht],
        fun _ _ => rfl, fun _ => rfl, by simp [da, hs']⟩
  have hStep2 : (∀ t, s2.adminFee t = s1.adminFee t) ∧
      (∀ id t, s2.referralFee id t =
        if id = referral_id ∧ t = tok then s1.referralFee referral_id tok + dr else s1.referralFee id t) ∧
      (∀ t, s2.reservedTotal t = s1.reservedTotal t) ∧ r2.val = r1.val + dr := by
    by_cases hr : referral_amount > 0#i128
    · have hr' : 0 < referral_amount.val := by
        change 0#i128 < referral_amount at hr; rw [IScalar.lt_equiv] at hr; simpa using hr
      simp only [hr, ↓reduceIte] at h2
      obtain ⟨sa, hsa, h2⟩ := bind_eq_ok h2
      obtain ⟨ra, hra, hret⟩ := bind_eq_ok h2
      obtain ⟨rfl, rfl⟩ := Prod.mk.inj (unwrap_ok_inj hret)
      unfold creditBucketStep at hsa
      obtain ⟨nx, hnx, hsa⟩ := bind_eq_ok hsa; cases unwrap_ok_inj hsa
      have hv := checked_add_eq_ok () (s1.readI128 (.ReferralFee referral_id tok)) referral_amount nx hnx
      have hrv := checked_add_eq_ok () r1 referral_amount ra hra
      rw [FeeStorageState.readI128_val] at hv
      refine ⟨fun t => ?_, fun id t => ?_, fun t => ?_, by simp [dr, hr', hrv]⟩
      · simp [FeeStorageState.adminFee, readVal_set_ite]
      · by_cases h : id = referral_id ∧ t = tok <;>
          simp [FeeStorageState.referralFee, readVal_set_ite, hv, dr, hr', h]
      · simp [FeeStorageState.reservedTotal, readVal_set_ite]
    · have hr' : ¬ (0 < referral_amount.val) := by
        change ¬ (0#i128 < referral_amount) at hr; rw [IScalar.lt_equiv] at hr; simpa using hr
      simp only [hr, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h2; obtain ⟨rfl, rfl⟩ := h2
      exact ⟨fun _ => rfl,
        fun id t => by by_cases h : id = referral_id ∧ t = tok <;> simp [dr, hr', h],
        fun _ => rfl, by simp [dr, hr']⟩
  have ⟨_, h3_res, _, _, h3_oth⟩ := reserveStep_spec h3
  have hadm' : ∀ t, s'.adminFee t = if t = tok then s.adminFee tok + da else s.adminFee t := fun t => by
    rw [show s'.adminFee t = s2.adminFee t from readVal_eq_of_get_eq (h3_oth _ (by simp)), hStep2.1, hStep1.1]
  have href' : ∀ id t, s'.referralFee id t =
      if id = referral_id ∧ t = tok then s.referralFee referral_id tok + dr else s.referralFee id t := fun id t => by
    rw [show s'.referralFee id t = s2.referralFee id t from readVal_eq_of_get_eq (h3_oth _ (by simp)),
      hStep2.2.1, hStep1.2.1, hStep1.2.1]
  have hres' : ∀ t, s'.reservedTotal t =
      if t = tok then s.reservedTotal tok + da + dr else s.reservedTotal t := fun t => by
    by_cases ht : t = tok
    · subst ht; simp only [↓reduceIte, h3_res, hStep2.2.2.1, hStep1.2.2.1, hStep2.2.2.2, hStep1.2.2.2]; omega
    · simp only [ht, ↓reduceIte]
      rw [show s'.reservedTotal t = s2.reservedTotal t from readVal_eq_of_get_eq (h3_oth _ (by simp [ht])),
        hStep2.2.2.1, hStep1.2.2.1]
  have hda0 : 0 ≤ da := by dsimp [da]; split_ifs <;> omega
  have hdr0 : 0 ≤ dr := by dsimp [dr]; split_ifs <;> omega
  have hinv' := reserveInv_of_deltas hinv tok referral_id da dr
    (by have := hinv.adminNonneg tok; omega) (by have := hinv.referralNonneg referral_id tok; omega)
    hadm' href' hres'
  refine ⟨hinv', hinv'.reservedNonneg tok, ?_, ?_, ?_, ?_, fun t ht => by simp [hres' t, ht]⟩
  · simp only [hres' tok, ↓reduceIte]; omega
  · simp [hres' tok, da, dr]
  · simp [hadm' tok, da]
  · simp [href' referral_id tok, dr]

private theorem bucket_bounds_of_inv {s : FeeStorageState} (hinv : ReserveAccountingInv s)
    {key : swap_agg_aeneas.types.DataKey} {tok : entrypoints_soroban_sdk_aeneas_shim.Address}
    (hbt : bucketTokenPure key = ok tok) :
    0 ≤ s.readVal key ∧ s.readVal key ≤ s.reservedTotal tok := by
  cases key with
  | AdminFee t0 =>
    simp only [bucketTokenPure, ok.injEq] at hbt; subst tok
    have htot : 0 ≤ s.totalReferralFee t0 := by
      have := single_le_finsum_of_nonneg (fun i => s.referralFee i t0) (hinv.finiteSupport t0)
        (fun i => hinv.referralNonneg i t0) 0#u64
      have := hinv.referralNonneg 0#u64 t0
      unfold FeeStorageState.totalReferralFee; omega
    have hadm := hinv.adminNonneg t0; have heq := hinv.reserveEq t0
    unfold FeeStorageState.adminFee at hadm heq; omega
  | ReferralFee id0 t0 =>
    simp only [bucketTokenPure, ok.injEq] at hbt; subst tok
    have hsing := single_le_finsum_of_nonneg (fun i => s.referralFee i t0) (hinv.finiteSupport t0)
      (fun i => hinv.referralNonneg i t0) id0
    have href := hinv.referralNonneg id0 t0; have hadm := hinv.adminNonneg t0; have heq := hinv.reserveEq t0
    unfold FeeStorageState.totalReferralFee at heq
    have hrv : s.readVal (.ReferralFee id0 t0) = s.referralFee id0 t0 := rfl
    omega
  | _ => simp [bucketTokenPure] at hbt

theorem takeFeeBucketStep_preserves_inv
    (s s' : FeeStorageState) (hinv : ReserveAccountingInv s)
    (key : swap_agg_aeneas.types.DataKey) (amt : Std.I128)
    (h : takeFeeBucketStep s key = ok (amt, s')) :
    ReserveAccountingInv s' ∧
    (∀ t, 0 ≤ s'.reservedTotal t ∧ s'.reservedTotal t ≤ s.reservedTotal t) ∧
    ((∃ tok, key = .AdminFee tok ∨ ∃ id, key = .ReferralFee id tok) → 0 ≤ amt.val) := by
  unfold takeFeeBucketStep at h
  by_cases hpos : s.readI128 key > 0#i128
  · simp only [hpos, ↓reduceIte] at h
    obtain ⟨tok, hbt, h⟩ := bind_eq_ok h
    obtain ⟨s2, hrel, hret⟩ := bind_eq_ok h
    obtain ⟨rfl, rfl⟩ := Prod.mk.inj (unwrap_ok_inj hret)
    have hpos' : 0 < (s.readI128 key).val := by
      change 0#i128 < s.readI128 key at hpos; rw [IScalar.lt_equiv] at hpos; simpa using hpos
    have ⟨_, _, hs2_res, hs2_nn, hs2_mono, hs2_oth⟩ := releaseStep_spec hrel
    cases key with
    | AdminFee t0 =>
      simp only [bucketTokenPure, ok.injEq] at hbt; subst tok
      have hinv2 := reserveInv_of_deltas (s' := s2) hinv t0 0#u64 (-s.adminFee t0) 0
        (by omega) (by simpa using hinv.referralNonneg 0#u64 t0)
        (fun t => by
          rw [show s2.adminFee t = (s.remove (.AdminFee t0)).adminFee t from
            readVal_eq_of_get_eq (hs2_oth _ (by simp))]
          by_cases ht : t = t0 <;> simp [FeeStorageState.adminFee, readVal_remove_ite, ht])
        (fun id t => by
          rw [show s2.referralFee id t = (s.remove (.AdminFee t0)).referralFee id t from
            readVal_eq_of_get_eq (hs2_oth _ (by simp))]
          by_cases h : id = 0#u64 ∧ t = t0 <;> simp [FeeStorageState.referralFee, readVal_remove_ite, h])
        (fun t => by
          by_cases ht : t = t0
          · subst ht; rw [hs2_res, FeeStorageState.readI128_val]
            simp [FeeStorageState.reservedTotal, FeeStorageState.adminFee, readVal_remove_ite]; omega
          · simp only [ht, ↓reduceIte]
            rw [show s2.reservedTotal t = (s.remove (.AdminFee t0)).reservedTotal t from
              readVal_eq_of_get_eq (hs2_oth _ (by simp [ht]))]
            simp [FeeStorageState.reservedTotal, readVal_remove_ite])
      refine ⟨hinv2, fun t => ⟨hinv2.reservedNonneg t, ?_⟩, fun _ => by omega⟩
      by_cases ht : t = t0
      · subst ht
        have hr1 : (s.remove (.AdminFee t)).reservedTotal t = s.reservedTotal t := by
          simp [FeeStorageState.reservedTotal, readVal_remove_ite]
        rw [← hr1]; exact hs2_mono (by omega)
      · rw [show s2.reservedTotal t = (s.remove (.AdminFee t0)).reservedTotal t from
          readVal_eq_of_get_eq (hs2_oth _ (by simp [ht]))]
        simp [FeeStorageState.reservedTotal, readVal_remove_ite]
    | ReferralFee id0 t0 =>
      simp only [bucketTokenPure, ok.injEq] at hbt; subst tok
      have hinv2 := reserveInv_of_deltas (s' := s2) hinv t0 id0 0 (-s.referralFee id0 t0)
        (by simpa using hinv.adminNonneg t0) (by omega)
        (fun t => by
          rw [show s2.adminFee t = (s.remove (.ReferralFee id0 t0)).adminFee t from
            readVal_eq_of_get_eq (hs2_oth _ (by simp))]
          by_cases ht : t = t0 <;> simp [FeeStorageState.adminFee, readVal_remove_ite, ht])
        (fun id t => by
          rw [show s2.referralFee id t = (s.remove (.ReferralFee id0 t0)).referralFee id t from
            readVal_eq_of_get_eq (hs2_oth _ (by simp))]
          by_cases h : id = id0 ∧ t = t0 <;> simp [FeeStorageState.referralFee, readVal_remove_ite, h])
        (fun t => by
          by_cases ht : t = t0
          · subst ht; rw [hs2_res, FeeStorageState.readI128_val]
            simp [FeeStorageState.reservedTotal, FeeStorageState.referralFee, readVal_remove_ite]; omega
          · simp only [ht, ↓reduceIte]
            rw [show s2.reservedTotal t = (s.remove (.ReferralFee id0 t0)).reservedTotal t from
              readVal_eq_of_get_eq (hs2_oth _ (by simp [ht]))]
            simp [FeeStorageState.reservedTotal, readVal_remove_ite])
      refine ⟨hinv2, fun t => ⟨hinv2.reservedNonneg t, ?_⟩, fun _ => by omega⟩
      by_cases ht : t = t0
      · subst ht
        have hr1 : (s.remove (.ReferralFee id0 t)).reservedTotal t = s.reservedTotal t := by
          simp [FeeStorageState.reservedTotal, readVal_remove_ite]
        rw [← hr1]; exact hs2_mono (by omega)
      · rw [show s2.reservedTotal t = (s.remove (.ReferralFee id0 t0)).reservedTotal t from
          readVal_eq_of_get_eq (hs2_oth _ (by simp [ht]))]
        simp [FeeStorageState.reservedTotal, readVal_remove_ite]
    | _ => simp [bucketTokenPure] at hbt
  · simp only [hpos, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h; obtain ⟨rfl, rfl⟩ := h
    refine ⟨hinv, fun t => ⟨hinv.reservedNonneg t, le_rfl⟩, ?_⟩
    rintro ⟨tok, rfl | ⟨id, rfl⟩⟩ <;> rw [FeeStorageState.readI128_val]
    · exact hinv.adminNonneg tok
    · exact hinv.referralNonneg id tok

theorem takeFeeBucketStep_never_underflows
    (s : FeeStorageState) (hinv : ReserveAccountingInv s)
    (key : swap_agg_aeneas.types.DataKey)
    (hb : ∃ tok, key = .AdminFee tok ∨ ∃ id, key = .ReferralFee id tok) :
    ∃ s', takeFeeBucketStep s key = ok (s.readI128 key, s') ∧
      ReserveAccountingInv s' ∧
      0 ≤ (s.readI128 key).val := by
  obtain ⟨tok, hbt, hne⟩ : ∃ tok, bucketTokenPure key = ok tok ∧
      swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠ key := by
    rcases hb with ⟨tok, rfl | ⟨id, rfl⟩⟩ <;> exact ⟨tok, rfl, by simp⟩
  have ⟨hnn, hle⟩ := bucket_bounds_of_inv hinv hbt
  by_cases hpos : s.readI128 key > 0#i128
  · have hres1 : (s.remove key).readI128 (.ReservedTotal tok) = s.readI128 (.ReservedTotal tok) :=
      IScalar.eq_of_val_eq (by
        rw [FeeStorageState.readI128_val, FeeStorageState.readI128_val]
        exact FeeStorageState.readVal_remove_other _ _ _ hne)
    have hcur_le : ¬ ((s.remove key).readI128 (.ReservedTotal tok) < s.readI128 key) := by
      rw [IScalar.lt_equiv, hres1, FeeStorageState.readI128_val, FeeStorageState.readI128_val]
      unfold FeeStorageState.reservedTotal at hle; omega
    have hcb := i128_bounds (s.readI128 (.ReservedTotal tok))
    rw [FeeStorageState.readI128_val] at hcb; unfold FeeStorageState.reservedTotal at hle
    obtain ⟨next, hnextOpt, _⟩ := ResultLemmas.tryMkOpt_i128_of_bounds
      (v := ((s.remove key).readI128 (.ReservedTotal tok)).val - (s.readI128 key).val)
      (by rw [hres1, FeeStorageState.readI128_val, FeeStorageState.readI128_val]; omega)
      (by rw [hres1, FeeStorageState.readI128_val, FeeStorageState.readI128_val]; omega)
    have hsub : (s.remove key).readI128 (.ReservedTotal tok) - s.readI128 key = ok next := by
      change IScalar.tryMk .I128 _ = ok next; simp [IScalar.tryMk, hnextOpt, Result.ofOption]
    obtain ⟨s2, hs2⟩ : ∃ s2, releaseStep (s.remove key) tok (s.readI128 key) = ok s2 := by
      unfold releaseStep; simp only [massert, hcur_le, not_false_eq_true, ↓reduceIte, bind_ok, hsub]
      by_cases hnz : next = 0#i128 <;> simp [hnz]
    have htake : takeFeeBucketStep s key = ok (s.readI128 key, s2) := by
      unfold takeFeeBucketStep; simp [hpos, hbt, hs2]
    have ⟨hinv2, _, _⟩ := takeFeeBucketStep_preserves_inv s s2 hinv key (s.readI128 key) htake
    exact ⟨s2, htake, hinv2, by rwa [FeeStorageState.readI128_val]⟩
  · refine ⟨s, by unfold takeFeeBucketStep; simp [hpos], hinv, by rwa [FeeStorageState.readI128_val]⟩

theorem accumulateFeeStep_preserves_inv
    (s s' : FeeStorageState) (hinv : ReserveAccountingInv s)
    (key : swap_agg_aeneas.types.DataKey) (amt : Std.I128)
    (hamt : 0 ≤ amt.val) (h : accumulateFeeStep s key amt = ok s') :
    ReserveAccountingInv s' ∧
    (∀ t, 0 ≤ s'.reservedTotal t ∧ s.reservedTotal t ≤ s'.reservedTotal t) := by
  unfold accumulateFeeStep creditBucketStep at h
  obtain ⟨tok, hbt, h⟩ := bind_eq_ok h
  obtain ⟨s1, hcred, hres⟩ := bind_eq_ok h
  obtain ⟨next, hadd, hs1⟩ := bind_eq_ok hcred; cases unwrap_ok_inj hs1
  have hnv := checked_add_eq_ok () (s.readI128 key) amt next hadd
  rw [FeeStorageState.readI128_val] at hnv
  have ⟨_, hs'_res, hs'_mono, _, hs'_oth⟩ := reserveStep_spec hres
  cases key with
  | AdminFee t0 =>
    simp only [bucketTokenPure, ok.injEq] at hbt; subst tok
    have hinv' := reserveInv_of_deltas (s' := s') hinv t0 0#u64 amt.val 0
      (by have := hinv.adminNonneg t0; omega) (by simpa using hinv.referralNonneg 0#u64 t0)
      (fun t => by
        rw [show s'.adminFee t = (s.set (.AdminFee t0) next).adminFee t from
          readVal_eq_of_get_eq (hs'_oth _ (by simp))]
        by_cases ht : t = t0 <;> simp [FeeStorageState.adminFee, readVal_set_ite, hnv, ht])
      (fun id t => by
        rw [show s'.referralFee id t = (s.set (.AdminFee t0) next).referralFee id t from
          readVal_eq_of_get_eq (hs'_oth _ (by simp))]
        by_cases h : id = 0#u64 ∧ t = t0 <;> simp [FeeStorageState.referralFee, readVal_set_ite, h])
      (fun t => by
        by_cases ht : t = t0
        · subst ht; rw [hs'_res]; simp [FeeStorageState.reservedTotal, readVal_set_ite]
        · simp only [ht, ↓reduceIte]
          rw [show s'.reservedTotal t = (s.set (.AdminFee t0) next).reservedTotal t from
            readVal_eq_of_get_eq (hs'_oth _ (by simp [ht]))]
          simp [FeeStorageState.reservedTotal, readVal_set_ite])
    refine ⟨hinv', fun t => ⟨hinv'.reservedNonneg t, ?_⟩⟩
    by_cases ht : t = t0
    · subst ht
      have hr1 : (s.set (.AdminFee t) next).reservedTotal t = s.reservedTotal t := by
        simp [FeeStorageState.reservedTotal, readVal_set_ite]
      rw [← hr1]; exact hs'_mono
    · rw [show s'.reservedTotal t = (s.set (.AdminFee t0) next).reservedTotal t from
        readVal_eq_of_get_eq (hs'_oth _ (by simp [ht]))]
      simp [FeeStorageState.reservedTotal, readVal_set_ite]
  | ReferralFee id0 t0 =>
    simp only [bucketTokenPure, ok.injEq] at hbt; subst tok
    have hinv' := reserveInv_of_deltas (s' := s') hinv t0 id0 0 amt.val
      (by simpa using hinv.adminNonneg t0) (by have := hinv.referralNonneg id0 t0; omega)
      (fun t => by
        rw [show s'.adminFee t = (s.set (.ReferralFee id0 t0) next).adminFee t from
          readVal_eq_of_get_eq (hs'_oth _ (by simp))]
        by_cases ht : t = t0 <;> simp [FeeStorageState.adminFee, readVal_set_ite, ht])
      (fun id t => by
        rw [show s'.referralFee id t = (s.set (.ReferralFee id0 t0) next).referralFee id t from
          readVal_eq_of_get_eq (hs'_oth _ (by simp))]
        by_cases h : id = id0 ∧ t = t0 <;> simp [FeeStorageState.referralFee, readVal_set_ite, hnv, h])
      (fun t => by
        by_cases ht : t = t0
        · subst ht; rw [hs'_res]; simp [FeeStorageState.reservedTotal, readVal_set_ite]
        · simp only [ht, ↓reduceIte]
          rw [show s'.reservedTotal t = (s.set (.ReferralFee id0 t0) next).reservedTotal t from
            readVal_eq_of_get_eq (hs'_oth _ (by simp [ht]))]
          simp [FeeStorageState.reservedTotal, readVal_set_ite])
    refine ⟨hinv', fun t => ⟨hinv'.reservedNonneg t, ?_⟩⟩
    by_cases ht : t = t0
    · subst ht
      have hr1 : (s.set (.ReferralFee id0 t) next).reservedTotal t = s.reservedTotal t := by
        simp [FeeStorageState.reservedTotal, readVal_set_ite]
      rw [← hr1]; exact hs'_mono
    · rw [show s'.reservedTotal t = (s.set (.ReferralFee id0 t0) next).reservedTotal t from
        readVal_eq_of_get_eq (hs'_oth _ (by simp [ht]))]
      simp [FeeStorageState.reservedTotal, readVal_set_ite]
  | _ => simp [bucketTokenPure] at hbt

inductive FeeStorageOp where
  | accumulateSwapFees (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (referralId : Std.U64)
      (staticAmount referralAmount : Std.I128)
  | takeFeeBucket (key : swap_agg_aeneas.types.DataKey)
  | accumulateFee (key : swap_agg_aeneas.types.DataKey) (amount : Std.I128)
      (hnonneg : 0 ≤ amount.val)

noncomputable def runFeeStorageOp (s : FeeStorageState) : FeeStorageOp → Result FeeStorageState
  | .accumulateSwapFees tok id sf rf => accumulateSwapFeesStep s tok id sf rf
  | .takeFeeBucket key => do let (_, s') ← takeFeeBucketStep s key; ok s'
  | .accumulateFee key amt _ => accumulateFeeStep s key amt

noncomputable def runFeeStorageOps (s : FeeStorageState) : List FeeStorageOp → Result FeeStorageState
  | [] => ok s
  | op :: rest => do
    let s1 ← runFeeStorageOp s op
    runFeeStorageOps s1 rest

theorem runFeeStorageOps_preserves_inv (ops : List FeeStorageOp)
    (s s' : FeeStorageState) (hinv : ReserveAccountingInv s)
    (h : runFeeStorageOps s ops = ok s') :
    ReserveAccountingInv s' ∧ (∀ tok, 0 ≤ s'.reservedTotal tok) := by
  induction ops generalizing s with
  | nil => simp only [runFeeStorageOps, ok.injEq] at h; subst h; exact ⟨hinv, hinv.reservedNonneg⟩
  | cons op rest ih =>
    obtain ⟨s1, hop, hrest⟩ := bind_eq_ok h
    have hinv1 : ReserveAccountingInv s1 := by
      cases op with
      | accumulateSwapFees tok id sf rf =>
        exact (accumulateSwapFeesStep_preserves_inv s s1 hinv tok id sf rf hop).1
      | takeFeeBucket key =>
        obtain ⟨⟨amt, s2⟩, htake, hret⟩ := bind_eq_ok hop; cases unwrap_ok_inj hret
        exact (takeFeeBucketStep_preserves_inv s s1 hinv key amt htake).1
      | accumulateFee key amt hamt =>
        exact (accumulateFeeStep_preserves_inv s s1 hinv key amt hamt hop).1
    exact ih s1 hinv1 hrest

theorem runFeeStorageOps_from_empty_preserves_inv (ops : List FeeStorageOp) (s' : FeeStorageState)
    (h : runFeeStorageOps FeeStorageState.empty ops = ok s') :
    ReserveAccountingInv s' ∧ (∀ tok, 0 ≤ s'.reservedTotal tok) :=
  runFeeStorageOps_preserves_inv ops FeeStorageState.empty s' empty_satisfies_ReserveAccountingInv h

/-! ## 3. Fee Caps, Negative/Extreme Input Rejection & Conservation (`fees.rs`) -/

theorem set_static_fee_rejects_above_cap (env : entrypoints_soroban_sdk_aeneas_shim.Env) (fee_bps : Std.U32)
    (hgt : 1000 < fee_bps.val) :
    swap_agg_aeneas.fees.set_static_fee env fee_bps = fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.set_static_fee swap_agg_aeneas.constants.FEE_CAP
  have hlt : 1000#u32 < fee_bps := by rw [UScalar.lt_equiv]; simp; omega
  simp [massert, hlt]

private theorem u32_saturating_add_gt_cap (a b : Std.U32) (hgt : 1000 < a.val + b.val) :
    ¬ ((core.num.U32.saturating_add a b).val ≤ 1000) := by
  have hsatv : (core.num.U32.saturating_add a b).val = min (2^32 - 1) (a.val + b.val) := by
    simp only [core.num.U32.saturating_add, UScalar.saturating_add, UScalar.val,
      BitVec.toNat_ofNat, UScalar.max_UScalarTy_U32_eq, U32.max, U32.numBits, UScalarTy.numBits]
    exact Nat.mod_eq_of_lt (by omega)
  rw [hsatv]; omega

theorem checked_protocol_fee_bps_rejects_some_above_cap
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (referral_bps p : Std.U32)
    (hgt : 1000 < referral_bps.val + p.val) :
    swap_agg_aeneas.fees.checked_protocol_fee_bps env referral_bps (some p) =
      fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.checked_protocol_fee_bps swap_agg_aeneas.constants.FEE_CAP
  simp [core.option.Option.unwrap_or_else, lift, massert, u32_saturating_add_gt_cap referral_bps p hgt]

theorem checked_protocol_fee_bps_rejects_none_above_cap
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (referral_bps : Std.U32) (o : Option Std.U32)
    (ho : hostInstanceGet Std.U32 swap_agg_aeneas.types.DataKey.StaticFeeBps = ok o)
    (hgt : 1000 < referral_bps.val + (o.getD 0#u32).val) :
    swap_agg_aeneas.fees.checked_protocol_fee_bps env referral_bps none =
      fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.checked_protocol_fee_bps swap_agg_aeneas.constants.FEE_CAP
  have huw : core.option.Option.unwrap_or o 0#u32 = o.getD 0#u32 := by cases o <;> rfl
  simp [core.option.Option.unwrap_or_else,
    swap_agg_aeneas.fees.checked_protocol_fee_bps.closure.Insts.CoreOpsFunctionFnOnceTupleU32.call_once,
    swap_agg_aeneas.storage.static_fee_bps, entrypoints_soroban_sdk_aeneas_shim.Env.storage,
    entrypoints_soroban_sdk_aeneas_shim.storage.Storage.instance, entrypoints_soroban_sdk_aeneas_shim.storage.Instance.get,
    ho, lift, huw, massert, u32_saturating_add_gt_cap referral_bps (o.getD 0#u32) hgt]

theorem fee_amount_zero_balance (env : entrypoints_soroban_sdk_aeneas_shim.Env) (fee_bps : Std.U32) :
    swap_agg_aeneas.fees.fee_amount env 0#i128 fee_bps = ok 0#i128 := by
  unfold swap_agg_aeneas.fees.fee_amount swap_agg_aeneas.math.checked_mul common.constants.shared.BPS
  simp [lift, i128_checked_mul_some 0#i128 (UScalar.hcast .I128 fee_bps) 0#i128 (by simp),
    core.option.Option.unwrap_or_else, i128_div_ok 0#i128 10000#i128 0#i128 (by decide) (by decide) (by decide)]

theorem fee_amount_overflow_fails (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (balance : Std.I128) (fee_bps : Std.U32)
    (hout : balance.val * fee_bps.val < -2^127 ∨ 2^127 ≤ balance.val * fee_bps.val) :
    swap_agg_aeneas.fees.fee_amount env balance fee_bps = fail .panic := by
  unfold swap_agg_aeneas.fees.fee_amount
  simp [lift, checked_mul_overflow_fails env balance (UScalar.hcast .I128 fee_bps)
    (by simpa [u32_hcast_i128_val fee_bps] using hout)]

theorem fee_amount_nonpos_balance (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (balance f : Std.I128) (fee_bps : Std.U32)
    (hnp : balance.val ≤ 0)
    (h : swap_agg_aeneas.fees.fee_amount env balance fee_bps = ok f) :
    f.val ≤ 0 := by
  unfold swap_agg_aeneas.fees.fee_amount common.constants.shared.BPS at h
  simp only [lift, bind_ok] at h
  obtain ⟨prod, hmul, hdiv⟩ := bind_eq_ok h
  have hpnp : prod.val ≤ 0 := by
    rw [checked_mul_eq_ok env balance _ prod hmul, u32_hcast_i128_val]
    exact mul_nonpos_of_nonpos_of_nonneg hnp (Int.natCast_nonneg fee_bps.val)
  obtain ⟨q, hq, hqv, _⟩ := IScalar.div_bv_spec (x := prod) (y := 10000#i128)
    (by decide) (by have : (10000#i128 : Std.I128).val = 10000 := rfl; omega)
  rw [hq] at hdiv; cases unwrap_ok_inj hdiv
  have : f.val = Int.tdiv prod.val 10000 := by simpa using hqv
  have := Int.neg_tdiv prod.val 10000
  have := Int.tdiv_eq_ediv_of_nonneg (a := -prod.val) (b := 10000) (by omega)
  have := Int.ediv_nonneg (a := -prod.val) (b := 10000) (by omega) (by decide)
  omega

theorem fee_amounts_rejects_neg_and_i128_min (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount : Std.I128) (referral_id : Std.U64) (hle : amount.val ≤ 0) :
    swap_agg_aeneas.fees.fee_amounts env amount referral_id = ok (0#i128, 0#i128) :=
  fee_amounts_zero_when_nonpos env amount referral_id hle

theorem fee_amounts_rejects_cap_exceeded (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount : Std.I128) (referral_id : Std.U64)
    (cfg : swap_aggregator_interface.ReferralConfig)
    (hpos : 0 < amount.val) (hnz : referral_id ≠ 0#u64)
    (hload : swap_agg_aeneas.storage.try_load_referral env referral_id = ok (some cfg))
    (hact : cfg.active = true)
    (hcap : swap_agg_aeneas.fees.checked_protocol_fee_bps env cfg.fee_bps cfg.protocol_fee_bps =
      fail .assertionFailure) :
    swap_agg_aeneas.fees.fee_amounts env amount referral_id = fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.fee_amounts
  have hnle : ¬ (amount ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
  simp [hnz, hnle, hload, core.option.Option.filter,
    swap_agg_aeneas.fees.fee_amounts.closure.Insts.CoreOpsFunctionFnOnceTupleShared0ReferralConfigBool.call_once,
    hact, hcap]

theorem fee_amounts_rejects_overflow (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (amount : Std.I128) (referral_id : Std.U64)
    (cfg : swap_aggregator_interface.ReferralConfig) (sbps : Std.U32)
    (hpos : 0 < amount.val) (hnz : referral_id ≠ 0#u64)
    (hload : swap_agg_aeneas.storage.try_load_referral env referral_id = ok (some cfg))
    (hact : cfg.active = true)
    (hcap : swap_agg_aeneas.fees.checked_protocol_fee_bps env cfg.fee_bps cfg.protocol_fee_bps =
      ok sbps)
    (hover : 2^127 ≤ amount.val * sbps.val ∨ 2^127 ≤ amount.val * cfg.fee_bps.val) :
    swap_agg_aeneas.fees.fee_amounts env amount referral_id = fail .panic := by
  unfold swap_agg_aeneas.fees.fee_amounts
  have hnle : ¬ (amount ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
  simp only [hnz, ↓reduceIte, hnle, hload, bind_ok, core.option.Option.filter,
    swap_agg_aeneas.fees.fee_amounts.closure.Insts.CoreOpsFunctionFnOnceTupleShared0ReferralConfigBool.call_once,
    hact, hcap]
  rcases hover with hs_over | hr_over
  · simp [fee_amount_overflow_fails env amount sbps (Or.inr hs_over)]
  · by_cases h1 : amount.val * sbps.val < 2^127
    · have hnn : 0 ≤ amount.val * sbps.val := mul_nonneg (by omega) (Int.natCast_nonneg _)
      obtain ⟨p, hp, hpv⟩ := (checked_mul_ok_iff env amount (UScalar.hcast .I128 sbps)).mpr
        (by rw [u32_hcast_i128_val]; exact ⟨by omega, h1⟩)
      rw [u32_hcast_i128_val] at hpv
      obtain ⟨q, hq, _, _⟩ := IScalar.div_bv_spec (x := p) (y := 10000#i128)
        (by decide) (by have : (10000#i128 : Std.I128).val = 10000 := rfl; omega)
      have hqOk : swap_agg_aeneas.fees.fee_amount env amount sbps = ok q := by
        unfold swap_agg_aeneas.fees.fee_amount common.constants.shared.BPS; simp [lift, hp, hq]
      simp [hqOk, fee_amount_overflow_fails env amount cfg.fee_bps (Or.inr hr_over)]
    · simp [fee_amount_overflow_fails env amount sbps (Or.inr (by omega))]

theorem apply_fees_on_token_nonpos_vault_noop (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (vault : swap_agg_aeneas.vault.Vault) (token : entrypoints_soroban_sdk_aeneas_shim.Address)
    (referral_id : Std.U64) (hle : (vaultBal vault token).val ≤ 0) :
    swap_agg_aeneas.fees.apply_fees_on_token env vault token referral_id =
      ok ((0#i128, 0#i128), vault) := by
  unfold swap_agg_aeneas.fees.apply_fees_on_token
  have hadd0 : swap_agg_aeneas.math.checked_add env 0#i128 0#i128 = ok 0#i128 := by
    unfold swap_agg_aeneas.math.checked_add
    simp [lift, i128_checked_add_some 0#i128 0#i128 0#i128 (by decide), core.option.Option.unwrap_or_else]
  simp [vault_balance_of_eq, fee_amounts_zero_when_nonpos env _ referral_id hle, hadd0]

theorem apply_fees_on_token_ten_percent_conservation
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (sf rf : Std.I128)
    (hgross : 0 ≤ (vaultBal vault token).val)
    (h : swap_agg_aeneas.fees.apply_fees_on_token env vault token referral_id =
      ok ((sf, rf), vault')) :
    0 ≤ sf.val ∧ 0 ≤ rf.val ∧
    sf.val + rf.val ≤ (vaultBal vault token).val / 10 ∧
    (vaultBal vault' token).val + sf.val + rf.val = (vaultBal vault token).val ∧
    (∀ t, t ≠ token → vaultBal vault' t = vaultBal vault t) ∧
    (∀ t, vaultCred vault' t = vaultCred vault t) := by
  have hcons := apply_fees_on_token_conserves_balance env vault vault' token referral_id sf rf hgross h
  unfold swap_agg_aeneas.fees.apply_fees_on_token at h
  simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨⟨sf', rf'⟩, hfa, h⟩ := bind_eq_ok h
  obtain ⟨tot, _, h⟩ := bind_eq_ok h
  have ⟨_, _, hnp, hpos⟩ := fee_amounts_bounds env (vaultBal vault token) sf' rf' referral_id hfa
  have ⟨rfl, rfl⟩ : sf = sf' ∧ rf = rf' := by
    by_cases hnz : tot = 0#i128
    · simp only [hnz, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h
      exact ⟨h.1.1.symm, h.1.2.symm⟩
    · simp only [bne_iff_ne.mpr hnz, ↓reduceIte] at h
      obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, hret⟩ := bind_eq_ok h
      simp only [ok.injEq, Prod.mk.injEq] at hret; exact ⟨hret.1.1.symm, hret.1.2.symm⟩
  have hten : sf.val + rf.val ≤ (vaultBal vault token).val / 10 := by
    by_cases hp : 0 < (vaultBal vault token).val
    · exact (hpos hp).1
    · have := hnp (by omega); have h0 : (vaultBal vault token).val = 0 := by omega
      simp [h0, this]
  exact ⟨hcons.1, hcons.2.1, hten, hcons.2.2.2.1, hcons.2.2.2.2.1, hcons.2.2.2.2.2⟩

theorem apply_fees_on_token_fails_on_fee_error (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (vault : swap_agg_aeneas.vault.Vault) (token : entrypoints_soroban_sdk_aeneas_shim.Address)
    (referral_id : Std.U64) (e : Error)
    (hfail : swap_agg_aeneas.fees.fee_amounts env (vaultBal vault token) referral_id = fail e) :
    swap_agg_aeneas.fees.apply_fees_on_token env vault token referral_id = fail e := by
  unfold swap_agg_aeneas.fees.apply_fees_on_token; simp [vault_balance_of_eq, hfail]

theorem apply_fees_on_token_preserves_reserves
    (s : FeeStorageState) (hmatch : HostMatchesFeeStorage s) (hinv : ReserveAccountingInv s)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (sf rf : Std.I128)
    (hgross : 0 ≤ (vaultBal vault token).val)
    (h : swap_agg_aeneas.fees.apply_fees_on_token () vault token referral_id =
      ok ((sf, rf), vault')) :
    ∃ s',
      accumulateSwapFeesStep s token referral_id sf rf = ok s' ∧
      ReserveAccountingInv s' ∧
      s'.reservedTotal token = s.reservedTotal token + sf.val + rf.val ∧
      s.reservedTotal token ≤ s'.reservedTotal token ∧
      (vaultBal vault' token).val + sf.val + rf.val = (vaultBal vault token).val := by
  have hcons := apply_fees_on_token_ten_percent_conservation () vault vault' token referral_id sf rf hgross h
  unfold swap_agg_aeneas.fees.apply_fees_on_token at h
  simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨⟨sf', rf'⟩, _, h⟩ := bind_eq_ok h
  obtain ⟨tot, htot, h⟩ := bind_eq_ok h
  have htotv := checked_add_eq_ok () sf' rf' tot htot
  by_cases hnz : tot = 0#i128
  · simp only [hnz, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h
    obtain ⟨⟨rfl, rfl⟩, rfl⟩ := h
    have h0t : tot.val = 0 := by rw [hnz]; rfl
    have hsf0 : sf' = 0#i128 := IScalar.eq_of_val_eq (by have := hcons.1; have := hcons.2.1; simp; omega)
    have hrf0 : rf' = 0#i128 := IScalar.eq_of_val_eq (by have := hcons.1; have := hcons.2.1; simp; omega)
    subst hsf0 hrf0
    exact ⟨s, by unfold accumulateSwapFeesStep reserveStep; simp [massert], hinv, by simp, le_rfl, hcons.2.2.2.1⟩
  · simp only [bne_iff_ne.mpr hnz, ↓reduceIte] at h
    obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, hacc, hret⟩ := bind_eq_ok h
    simp only [ok.injEq, Prod.mk.injEq] at hret; obtain ⟨⟨rfl, rfl⟩, rfl⟩ := hret
    rw [accumulate_swap_fees_corresponds s hmatch token referral_id sf' rf'] at hacc
    obtain ⟨s', hs', _⟩ := bind_eq_ok hacc
    obtain ⟨hinv', _, hmono, hres_eq, _⟩ := accumulateSwapFeesStep_preserves_inv s s' hinv token referral_id sf' rf' hs'
    refine ⟨s', hs', hinv', ?_, hmono, hcons.2.2.2.1⟩
    rw [hres_eq]
    by_cases hsf0 : 0 < sf'.val <;> by_cases hrf0 : 0 < rf'.val <;>
      (have := hcons.1; have := hcons.2.1; simp only [hsf0, hrf0, ↓reduceIte]; try omega)

theorem accrue_fixed_output_fees_rejects_overflow_fees
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (vault : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (payout sf rf : Std.I128)
    (hover : sf.val + rf.val < -2^127 ∨ 2^127 ≤ sf.val + rf.val) :
    swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) =
      fail .panic := by
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees
  simp [checked_add_overflow_fails env sf rf hover]

theorem accrue_fixed_output_fees_rejects_sub_overflow
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (vault : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (payout sf rf cfg : Std.I128)
    (hcfg : swap_agg_aeneas.math.checked_add env sf rf = ok cfg)
    (hover : (vaultBal vault token).val - payout.val < -2^127 ∨
      2^127 ≤ (vaultBal vault token).val - payout.val) :
    swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) =
      fail .integerOverflow := by
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees
  rcases i128_sub_cases (vaultBal vault token) payout with ⟨z, hz⟩ | hsub
  · have := i128_sub_eq_ok hz; have := i128_bounds z; omega
  · change (do
      let configured_fees ← swap_agg_aeneas.math.checked_add env sf rf
      let i ← vault.balance_of token
      let revenue ← i - payout
      massert ¬revenue < configured_fees
      let protocol_revenue ← revenue - rf
      let vault1 ← vault.withdraw token revenue
      swap_agg_aeneas.storage.accumulate_swap_fees env token referral_id protocol_revenue rf
      ok ((protocol_revenue, rf), vault1)) = fail .integerOverflow
    simp [hcfg, vault_balance_of_eq, hsub]

theorem accrue_fixed_output_fees_rejects_slippage
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (vault : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (payout sf rf cfg rev : Std.I128)
    (hcfg : swap_agg_aeneas.math.checked_add env sf rf = ok cfg)
    (hrev : vaultBal vault token - payout = ok rev)
    (hslip : rev.val < cfg.val) :
    swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) =
      fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees
  have hnotle : ¬ (cfg.val ≤ rev.val) := by omega
  simp [hcfg, vault_balance_of_eq, hrev, massert, hnotle]

theorem accrue_fixed_output_fees_rejects_neg_revenue
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (vault : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (payout sf rf : Std.I128)
    (hlt : (vaultBal vault token).val < payout.val) :
    ∀ res, swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) ≠
      ok res := by
  intro ⟨⟨prev, rfee⟩, v'⟩ h
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨rev, hrev, h⟩ := bind_eq_ok h; obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨v1, hwd, _⟩ := bind_eq_ok h
  have := i128_sub_eq_ok hrev; have := (vault_withdraw_spec vault v1 token rev hwd).1
  omega

theorem accrue_fixed_output_fees_conservation_and_reserves
    (s : FeeStorageState) (hmatch : HostMatchesFeeStorage s) (hinv : ReserveAccountingInv s)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : entrypoints_soroban_sdk_aeneas_shim.Address) (referral_id : Std.U64)
    (payout sf rf proto_rev ref_fee : Std.I128)
    (hsf : 0 ≤ sf.val) (hrf : 0 ≤ rf.val)
    (h : swap_agg_aeneas.fees.accrue_fixed_output_fees () vault token referral_id payout (sf, rf) =
      ok ((proto_rev, ref_fee), vault')) :
    0 ≤ proto_rev.val ∧ 0 ≤ ref_fee.val ∧
    payout.val ≤ (vaultBal vault token).val ∧
    payout.val + proto_rev.val + ref_fee.val = (vaultBal vault token).val ∧
    (vaultBal vault' token).val = payout.val ∧
    ∃ s',
      accumulateSwapFeesStep s token referral_id proto_rev ref_fee = ok s' ∧
      ReserveAccountingInv s' ∧
      s'.reservedTotal token = s.reservedTotal token + proto_rev.val + ref_fee.val ∧
      s.reservedTotal token ≤ s'.reservedTotal token := by
  have hspec := accrue_fixed_output_fees_spec () vault vault' token referral_id
    payout sf rf proto_rev ref_fee h
  have hprev0 : 0 ≤ proto_rev.val := by omega
  have href0 : 0 ≤ ref_fee.val := by rw [hspec.1]; exact hrf
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hacc, hret⟩ := bind_eq_ok h
  simp only [ok.injEq, Prod.mk.injEq] at hret; obtain ⟨⟨hpr_eq, hrf_eq⟩, rfl⟩ := hret
  rw [hpr_eq, hrf_eq, accumulate_swap_fees_corresponds s hmatch token referral_id proto_rev ref_fee] at hacc
  obtain ⟨s', hs', _⟩ := bind_eq_ok hacc
  obtain ⟨hinv', _, hmono, hres_eq, _⟩ :=
    accumulateSwapFeesStep_preserves_inv s s' hinv token referral_id proto_rev ref_fee hs'
  refine ⟨hprev0, href0, by omega, hspec.2.2.2.1, hspec.2.2.2.2.1, s', hs', hinv', ?_, hmono⟩
  rw [hres_eq]
  by_cases h1 : 0 < proto_rev.val <;> by_cases h2 : 0 < ref_fee.val <;> simp [h1, h2] <;> omega

/-! ## 4. Concrete Non-Vacuity Witnesses -/

theorem scale_amount_wide_fallback_nonvacuous :
    let a : Std.I128 := 1208925819614629174706176#i128       -- 2^80
    let n : Std.I128 := 1208925819614629174706176#i128       -- 2^80
    let d : Std.I128 := 1267650600228229401496703205377#i128 -- 2^100 + 1
    swap_agg_aeneas.math.scale_amount () a n d .Floor =
      ok 1152921504606846975#i128 ∧  -- 2^60 - 1
    swap_agg_aeneas.math.scale_amount () a n d .Ceil =
      ok 1152921504606846976#i128    -- 2^60
    := by
  dsimp; constructor
  · obtain ⟨r, hr⟩ := (scale_amount_ok_iff () 1208925819614629174706176#i128
      1208925819614629174706176#i128 1267650600228229401496703205377#i128 .Floor).mpr
      ⟨by decide, by decide, by decide, by decide⟩
    have ⟨_, _, _, _, _, hval⟩ := scale_amount_floor_spec () _ _ _ r hr
    exact (IScalar.eq_of_val_eq (by rw [hval]; decide) : r = 1152921504606846975#i128) ▸ hr
  · obtain ⟨r, hr⟩ := (scale_amount_ok_iff () 1208925819614629174706176#i128
      1208925819614629174706176#i128 1267650600228229401496703205377#i128 .Ceil).mpr
      ⟨by decide, by decide, by decide, by decide⟩
    have ⟨_, _, _, _, _, hval⟩ := scale_amount_ceil_spec () _ _ _ r hr
    exact (IScalar.eq_of_val_eq (by rw [hval]; decide) : r = 1152921504606846976#i128) ▸ hr

private theorem checked_add_val_ok (a b c : Std.I128) (h : a.val + b.val = c.val) :
    swap_agg_aeneas.math.checked_add () a b = ok c := by
  have := i128_bounds c
  obtain ⟨r, hr, hrv⟩ := (checked_add_ok_iff () a b).mpr (by omega)
  exact (IScalar.eq_of_val_eq (by omega) : r = c) ▸ hr

private theorem accumulateSwapFeesStep_pos_ok (s : FeeStorageState)
    (tok : entrypoints_soroban_sdk_aeneas_shim.Address) (id : Std.U64)
    (sf rf admNext refNext tot resNext : Std.I128)
    (hsf : sf > 0#i128) (hrf : rf > 0#i128) (htotPos : 0 < tot.val)
    (hadm : (s.readI128 (.AdminFee tok)).val + sf.val = admNext.val)
    (href : ((s.set (.AdminFee tok) admNext).readI128 (.ReferralFee id tok)).val + rf.val = refNext.val)
    (htot : sf.val + rf.val = tot.val)
    (hres : (((s.set (.AdminFee tok) admNext).set (.ReferralFee id tok) refNext).readI128
      (.ReservedTotal tok)).val + tot.val = resNext.val) :
    accumulateSwapFeesStep s tok id sf rf =
      ok (((s.set (.AdminFee tok) admNext).set (.ReferralFee id tok) refNext).set
        (.ReservedTotal tok) resNext) := by
  unfold accumulateSwapFeesStep creditBucketStep reserveStep
  have hnneg : ¬ (tot < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have hnz : tot ≠ 0#i128 := fun h => by rw [h] at htotPos; simp at htotPos
  simp only [hsf, hrf, ↓reduceIte,
    checked_add_val_ok _ _ admNext hadm,
    checked_add_val_ok 0#i128 sf sf (by simp),
    checked_add_val_ok _ _ refNext href,
    checked_add_val_ok sf rf tot htot,
    massert, hnneg, not_false_eq_true, hnz,
    checked_add_val_ok _ _ resNext hres, bind_ok]

theorem reserve_accounting_trace_nonvacuous :
    ∃ s1 s2 s3,
      accumulateSwapFeesStep FeeStorageState.empty 7 1#u64 30#i128 20#i128 = ok s1 ∧
      accumulateSwapFeesStep s1 7 2#u64 15#i128 25#i128 = ok s2 ∧
      takeFeeBucketStep s2 (.AdminFee 7) = ok (45#i128, s3) ∧
      ReserveAccountingInv s3 ∧
      s1.reservedTotal 7 = 50 ∧
      s2.reservedTotal 7 = 90 ∧
      s3.reservedTotal 7 = 45 := by
  let s1 := ((FeeStorageState.empty.set (.AdminFee 7) 30#i128).set (.ReferralFee 1#u64 7) 20#i128).set
    (.ReservedTotal 7) 50#i128
  let s2 := ((s1.set (.AdminFee 7) 45#i128).set (.ReferralFee 2#u64 7) 25#i128).set
    (.ReservedTotal 7) 90#i128
  have hs1 : accumulateSwapFeesStep FeeStorageState.empty 7 1#u64 30#i128 20#i128 = ok s1 :=
    accumulateSwapFeesStep_pos_ok FeeStorageState.empty 7 1#u64
      30#i128 20#i128 30#i128 20#i128 50#i128 50#i128
      (by decide) (by decide) (by decide) (by decide)
      (by simp [FeeStorageState.readI128, FeeStorageState.set, FeeStorageState.empty])
      (by decide)
      (by simp [FeeStorageState.readI128, FeeStorageState.set, FeeStorageState.empty])
  have hs2 : accumulateSwapFeesStep s1 7 2#u64 15#i128 25#i128 = ok s2 :=
    accumulateSwapFeesStep_pos_ok s1 7 2#u64
      15#i128 25#i128 45#i128 25#i128 40#i128 90#i128
      (by decide) (by decide) (by decide)
      (by simp [s1, FeeStorageState.readI128, FeeStorageState.set])
      (by simp [s1, FeeStorageState.readI128, FeeStorageState.set, FeeStorageState.empty])
      (by decide)
      (by simp [s1, FeeStorageState.readI128, FeeStorageState.set])
  have ⟨hinv1, _, _, h1_res, _⟩ := accumulateSwapFeesStep_preserves_inv _ s1
    empty_satisfies_ReserveAccountingInv 7 1#u64 30#i128 20#i128 hs1
  have ⟨hinv2, _, _, h2_res, _⟩ := accumulateSwapFeesStep_preserves_inv s1 s2
    hinv1 7 2#u64 15#i128 25#i128 hs2
  have hs2_adm : s2.readI128 (.AdminFee 7) = 45#i128 := by
    simp [s2, FeeStorageState.readI128, FeeStorageState.set]
  obtain ⟨s3, hs3, hinv3, _⟩ := takeFeeBucketStep_never_underflows s2 hinv2 (.AdminFee 7) ⟨7, Or.inl rfl⟩
  rw [hs2_adm] at hs3
  have hs1_val : s1.reservedTotal 7 = 50 := by
    rw [h1_res]; simp [FeeStorageState.empty, FeeStorageState.reservedTotal, FeeStorageState.readVal]
  have hs2_val : s2.reservedTotal 7 = 90 := by rw [h2_res, hs1_val]; decide
  have hs3_val : s3.reservedTotal 7 = 45 := by
    unfold takeFeeBucketStep at hs3
    simp only [hs2_adm, show (45#i128 : Std.I128) > 0#i128 by decide, ↓reduceIte,
      bucketTokenPure, bind_ok] at hs3
    obtain ⟨s3', hrel, hret⟩ := bind_eq_ok hs3
    obtain ⟨_, rfl⟩ := Prod.mk.inj (unwrap_ok_inj hret)
    rw [(releaseStep_spec hrel).2.2.1,
      show (s2.remove (.AdminFee 7)).reservedTotal 7 = s2.reservedTotal 7 by
        simp [FeeStorageState.reservedTotal, readVal_remove_ite], hs2_val]
    decide
  exact ⟨s1, s2, s3, hs1, hs2, hs3, hinv3, hs1_val, hs2_val, hs3_val⟩

end EntrypointsAeneas.Proofs.SwapAggregatorReserves
