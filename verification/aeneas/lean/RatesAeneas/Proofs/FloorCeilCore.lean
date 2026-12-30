-- Exact specifications for `fp_core::mul_div_ceil` and `fp_core::mul_div_floor_saturating`.
import RatesAeneas.Proofs.MulDiv
import FixedPoint.FloorCeilSpec

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

namespace RatesAeneas.Proofs

theorem div_ceil_i256_spec (env : Env) (n d : Int) (hd : d ≠ 0)
    (hn : -2^254 ≤ n ∧ n ≤ 2^254)
    (nonneg : Bool) (hnn : nonneg = true → n = 0 ∨ ((n < 0) = (d < 0))) :
    math.fp_core.div_ceil_i256 env n d nonneg ⦃ c => IsCeil n d c ⦄ := by
  have hle : (Int.tdiv n d).natAbs ≤ n.natAbs := Int.natAbs_tdiv n d ▸ Nat.div_le_self _ _
  have hcl := truncCeil_isCeil n d hd (decide (Int.emod n d ≠ 0)) (emod_flag n d)
  have hMIN : rates_soroban_sdk_aeneas_shim.I256.MIN = -2^255 := rfl
  have hMAX : rates_soroban_sdk_aeneas_shim.I256.MAX = 2^255 - 1 := rfl
  unfold truncCeil at hcl; unfold math.fp_core.div_ceil_i256
  step as ⟨z, hz⟩
  step as ⟨q, hq⟩; · simp only [rates_soroban_sdk_aeneas_shim.I256.InRange, hMIN, hMAX]; omega
  step as ⟨r, hr⟩
  step as ⟨b, hb⟩; · exact rates_soroban_sdk_aeneas_shim.I256.eq_spec _ _
  subst hz hq hr
  have hadd : ∀ (one : rates_soroban_sdk_aeneas_shim.I256), (one : Int) = 1 →
      (rates_soroban_sdk_aeneas_shim.I256.add (Int.tdiv n d : rates_soroban_sdk_aeneas_shim.I256) one)
        ⦃ c => (c : Int) = Int.tdiv n d + 1 ⦄ := fun one hone => by
    step as ⟨c, hc⟩; · simp only [rates_soroban_sdk_aeneas_shim.I256.InRange, hMIN, hMAX, hone]; omega
    rw [hc, hone]
  by_cases hex : Int.emod n d = 0
  · have hbf : b = false := Bool.eq_false_iff.mpr fun ht => absurd (hb.mp ht) (by simp [hex])
    subst hbf
    cases nonneg <;> simp only [Bool.false_eq_true, ↓reduceIte, bind_ok, WP.spec_ok] <;>
      simpa [hex] using hcl
  · obtain rfl : b = true := hb.mpr (by simpa using hex)
    cases nonneg with
    | true =>
      simp only [↓reduceIte, bind_ok]
      rcases hnn rfl with rfl | hs
      · exact absurd (show Int.emod 0 d = 0 from Int.zero_emod d) hex
      · rw [ite_eq_left (by simp [hex, hs])] at hcl
        step as ⟨one, hone⟩
        exact WP.spec_mono (hadd one (by simp [hone])) fun c hc => hc ▸ hcl
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte, i256_lt_eq, bind_ok]
      by_cases hs : (n < 0) = (d < 0)
      · simp only [show (decide (decide (n < 0) = decide ((d : Int) < 0))) = true by simp [hs], ↓reduceIte]
        rw [ite_eq_left (by simp [hex, hs])] at hcl
        step as ⟨one, hone⟩
        exact WP.spec_mono (hadd one (by simp [hone])) fun c hc => hc ▸ hcl
      · have hdec : (decide (decide (n < 0) = decide ((d : Int) < 0))) = false := by
          by_cases hn0 : n < 0 <;> by_cases hd0 : d < 0 <;> simp_all
        simp only [hdec, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]
        rwa [ite_eq_right (by simp [hs])] at hcl

theorem div_ceil_i128_spec (p d : Std.I128) (hd : d.val ≠ 0) :
    math.fp_core.div_ceil_i128 p d ⦃ o => ∀ q, o = some q → IsCeil p.val d.val q.val ⦄ := by
  have hcl := truncCeil_isCeil p.val d.val hd (decide (Int.tmod p.val d.val ≠ 0))
    (by rw [decide_eq_true_iff, Int.dvd_iff_tmod_eq_zero])
  unfold truncCeil at hcl; unfold math.fp_core.div_ceil_i128
  have hdiv := I128.checked_div_bv_spec p d
  rw [show I128.checked_div p d = core.num.checked_div_IScalar p d from rfl]
  cases hc : core.num.checked_div_IScalar p d with
  | none =>
    simp [lift, core.option.Option.Insts.CoreOpsTry_traitTry.branch,
      core.option.Option.Insts.CoreOpsTry_traitFromResidualOptionNever.from_residual]
  | some t =>
    rw [hc] at hdiv; obtain ⟨_, _, ht, _⟩ := hdiv
    simp only [lift, bind_ok, core.option.Option.Insts.CoreOpsTry_traitTry.branch]
    step as ⟨r, hr⟩
    by_cases hex : Int.tmod p.val d.val = 0
    · have hr0 : (r != 0#i128) = false := bne_eq_false_iff_eq.mpr (IScalar.eq_of_val_eq (by simp [hr, hex]))
      simp only [hr0, Bool.false_eq_true, ↓reduceIte, WP.spec_ok, Option.some.injEq]
      rintro q rfl; rw [ht]; simpa [hex] using hcl
    · have hr0 : (r != 0#i128) = true := bne_iff_ne.mpr fun h => hex (by rw [← hr, h]; rfl)
      simp only [hr0, ↓reduceIte]
      by_cases hs : (p.val < 0) = (d.val < 0)
      · simp only [show (p < 0#i128) = (d < 0#i128) by simp [IScalar.lt_equiv, hs], ↓reduceIte, WP.spec_ok]
        have hadd := I128.checked_add_bv_spec t 1#i128
        intro q hq
        rw [show I128.checked_add t 1#i128 = core.num.checked_add_IScalar t 1#i128 from rfl] at hq
        rw [hq] at hadd; obtain ⟨_, _, hqv, _⟩ := hadd
        rw [hqv, ht]; rw [ite_eq_left (by simp [hex, hs])] at hcl; simpa using hcl
      · have hne : ¬ ((p < 0#i128) = (d < 0#i128)) := fun h => hs (by simpa [IScalar.lt_equiv] using h)
        simp only [hne, ↓reduceIte, WP.spec_ok, Option.some.injEq]
        rintro q rfl; rw [ht]; rwa [ite_eq_right (by simp [hs])] at hcl

theorem mul_div_ceil_spec (env : Env) (x y d : Std.I128) (hd : d.val ≠ 0)
    (hfit : ∃ q : Int, IsCeil (x.val * y.val) d.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp_core.mul_div_ceil env x y d ⦃ q => IsCeil (x.val * y.val) d.val q.val ⦄ := by
  obtain ⟨qc, hqc, hlo, hhi⟩ := hfit
  have hpb := SorobanLeanAeneas.SdkModels.I256.i128_mul_bound x y
  have hd' : ¬ (d = 0#i128) := fun h => hd (by simp [h])
  have hMIN : rates_soroban_sdk_aeneas_shim.I256.MIN = -2^255 := rfl
  have hMAX : rates_soroban_sdk_aeneas_shim.I256.MAX = 2^255 - 1 := rfl
  have wide : (do
      let (x256, y256, d256) ← math.fp_core.to_i256_operands env x y d
      let nonneg ← math.fp_core.quotient_is_nonnegative x y d
      let i ← rates_soroban_sdk_aeneas_shim.I256.mul x256 y256
      let i1 ← math.fp_core.div_ceil_i256 env i d256 nonneg
      math.fp_core.to_i128 env i1) ⦃ q => IsCeil (x.val * y.val) d.val q.val ⦄ := by
    unfold math.fp_core.to_i256_operands
    step as ⟨a, ha⟩; step as ⟨b, hb⟩; step as ⟨c, hc⟩
    step with quotient_is_nonnegative_spec x y d hd as ⟨nn, hnn⟩
    step as ⟨i, hi⟩
    rw [ha, hb] at hi; rw [hc] at *
    step with div_ceil_i256_spec env i d.val hd (by rwa [hi]) nn (by rwa [hi]) as ⟨f, hf⟩
    rw [hi] at hf
    have hfq : f = qc := IsCeil.unique hd hf hqc
    unfold math.fp_core.to_i128; step as ⟨o, ho⟩
    obtain ⟨v, hv, hvv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
      (v := f) (by rw [hfq]; exact hlo) (by rw [hfq]; exact hhi)
    rw [hv] at ho; subst ho
    simp only [core.option.Option.unwrap_or_else, WP.spec_ok, hvv]; exact hf
  unfold math.fp_core.mul_div_ceil math.fp_core.require_nonzero_divisor
  simp only [massert, hd', not_false_eq_true, ↓reduceIte, bind_ok, lift]
  have hmul := I128.checked_mul_bv_spec x y
  rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl]
  cases hc : core.num.checked_mul_IScalar x y with
  | none => simp only [core.option.Option.and_then, bind_ok]; exact wide
  | some m =>
    rw [hc] at hmul; obtain ⟨_, _, hm, _⟩ := hmul
    simp only [core.option.Option.and_then,
      math.fp_core.mul_div_ceil.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once]
    step with div_ceil_i128_spec m d hd as ⟨o1, ho1⟩
    cases o1 with
    | none => exact wide
    | some q => simp only [WP.spec_ok]; rw [← hm]; exact ho1 q rfl

theorem i128_min_val : (core.num.I128.MIN).val = -2^127 := by simp [core.num.I128.MIN, I128.rMin]
theorem i128_max_val : (core.num.I128.MAX).val = 2^127 - 1 := by simp [core.num.I128.MAX, I128.rMax]

theorem quotient_is_negative_spec (x y d : Std.I128) :
    math.fp_core.quotient_is_negative x y d ⦃ b => b = true ↔
      (x.val * y.val ≠ 0 ∧ ((x.val * y.val < 0) ≠ (d.val < 0))) ⦄ := by
  unfold math.fp_core.quotient_is_negative
  by_cases hx : x = 0#i128; · simp [hx]
  by_cases hy : y = 0#i128; · simp [hy]
  have hx0 : x.val ≠ 0 := fun h => hx (IScalar.eq_of_val_eq (by simp [h]))
  have hy0 : y.val ≠ 0 := fun h => hy (IScalar.eq_of_val_eq (by simp [h]))
  simp only [hx, hy, ↓reduceIte, WP.spec_ok, IScalar.lt_equiv, mul_neg_iff]
  by_cases hxn : x.val < 0 <;> by_cases hyn : y.val < 0 <;> by_cases hdn : d.val < 0 <;>
    simp [hxn, hyn, hdn, mul_ne_zero hx0 hy0] <;> omega

theorem mul_div_floor_saturating_spec (env : Env) (x y d : Std.I128) (hd : d.val ≠ 0) :
    math.fp_core.mul_div_floor_saturating env x y d ⦃ r => ∀ q : Int,
      IsFloor (x.val * y.val) d.val q → r.val = max (-2^127) (min (2^127 - 1) q) ⦄ := by
  have hbounds := i128_prod_bounds x y
  have hd' : ¬ (d = 0#i128) := fun h => hd (by simp [h])
  have hMIN : rates_soroban_sdk_aeneas_shim.I256.MIN = -2^255 := rfl
  have hMAX : rates_soroban_sdk_aeneas_shim.I256.MAX = 2^255 - 1 := rfl
  have wide : (do
      let (x256, y256, d256) ← math.fp_core.to_i256_operands env x y d
      let i ← rates_soroban_sdk_aeneas_shim.I256.mul x256 y256
      let b ← math.fp_core.quotient_is_nonnegative x y d
      let i1 ← math.fp_core.div_floor_i256 env i d256 b
      let o2 ← rates_soroban_sdk_aeneas_shim.I256.to_i128 i1
      let b1 ← math.fp_core.quotient_is_negative x y d
      let i2 ← if b1 then ok core.num.I128.MIN else ok core.num.I128.MAX
      ok (core.option.Option.unwrap_or o2 i2)) ⦃ r => ∀ q : Int,
        IsFloor (x.val * y.val) d.val q → r.val = max (-2^127) (min (2^127 - 1) q) ⦄ := by
    unfold math.fp_core.to_i256_operands
    step as ⟨a, ha⟩; step as ⟨b, hb⟩; step as ⟨c, hc⟩
    step as ⟨i, hi⟩
    rw [ha, hb] at hi; rw [hc] at *
    step with quotient_is_nonnegative_spec x y d hd as ⟨nn, hnn⟩
    step with div_floor_i256_spec env i d.val hd (by rw [hi, hMIN, hMAX]; omega) nn (by rwa [hi]) as ⟨f, hf⟩
    rw [hi] at hf
    step as ⟨o, ho⟩; step with quotient_is_negative_spec x y d as ⟨neg, hneg⟩
    have hsign := IsFloor.neg_iff hd hf
    have htm := IScalar.tryMkOpt_eq .I128 f; rw [← ho] at htm
    cases o with
    | some v =>
      obtain ⟨hv, hin⟩ := htm; simp only [IScalar.inBounds, IScalarTy.numBits] at hin
      cases neg <;> simp only [Bool.false_eq_true, ↓reduceIte, bind_ok, WP.spec_ok, core.option.Option.unwrap_or] <;>
        (intro q hq; obtain rfl := IsFloor.unique hd hq hf; rw [hv]; omega)
    | none =>
      simp only [IScalar.inBounds, IScalarTy.numBits] at htm
      cases neg with
      | true =>
        simp only [↓reduceIte, bind_ok, WP.spec_ok, core.option.Option.unwrap_or]
        intro q hq; obtain rfl := IsFloor.unique hd hq hf
        have : q < 0 := hsign.mpr (hneg.mp rfl)
        rw [i128_min_val]; omega
      | false =>
        simp only [Bool.false_eq_true, ↓reduceIte, bind_ok, WP.spec_ok, core.option.Option.unwrap_or]
        intro q hq; obtain rfl := IsFloor.unique hd hq hf
        have : ¬ q < 0 := fun h => by simpa using hneg.mpr (hsign.mp h)
        rw [i128_max_val]; omega
  unfold math.fp_core.mul_div_floor_saturating math.fp_core.require_nonzero_divisor
  simp only [massert, hd', not_false_eq_true, ↓reduceIte, bind_ok, lift]
  have hmul := I128.checked_mul_bv_spec x y
  rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl]
  cases hc : core.num.checked_mul_IScalar x y with
  | none => simp only [core.option.Option.and_then, bind_ok]; exact wide
  | some m =>
    rw [hc] at hmul; obtain ⟨_, _, hm, _⟩ := hmul
    simp only [core.option.Option.and_then,
      math.fp_core.mul_div_floor_saturating.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once]
    step with div_floor_i128_spec m d hd as ⟨o1, ho1⟩
    cases o1 with
    | none => exact wide
    | some q =>
      simp only [WP.spec_ok]; intro q' hq'
      have h1 := ho1 q rfl; rw [hm] at h1
      obtain rfl := IsFloor.unique hd hq' h1
      have := SorobanLeanAeneas.ResultLemmas.i128_bounds q; omega

theorem mul_div_floor_saturating_exact (env : Env) (x y d : Std.I128) (hd : d.val ≠ 0)
    (q : Int) (hq : IsFloor (x.val * y.val) d.val q) (hlo : -2^127 ≤ q) (hhi : q < 2^127) :
    math.fp_core.mul_div_floor_saturating env x y d ⦃ r => r.val = q ⦄ :=
  WP.spec_mono (mul_div_floor_saturating_spec env x y d hd) fun r hr => by rw [hr q hq]; omega

end RatesAeneas.Proofs
