/-
Direct source theorem for `common/src/math/mod.rs::RatioRounding::checked_scale`.
The helper is reached through the verification-only `ratio` wrappers, while
the extracted body comes from the verbatim production file.
-/
import RatesAeneas.Proofs.FloorCeilCore

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

namespace RatesAeneas.Proofs

/-- A zero denominator returns `None` before attempting multiplication or
signed division, for either rounding mode and every `i128` input. -/
theorem ratio_checked_scale_zero (mode : math.RatioRounding)
    (env : aeneas_soroban_shim.Env) (amount numerator : Std.I128) :
    math.RatioRounding.checked_scale mode env amount numerator 0#i128 = ok none := by
  simp [math.RatioRounding.checked_scale]

/-- The source-linked verification entry points retain the same zero-divisor
behavior. -/
theorem ratio_checked_scale_floor_zero
    (env : aeneas_soroban_shim.Env) (amount numerator : Std.I128) :
    ratio.checked_scale_floor env amount numerator 0#i128 = ok none := by
  simpa [ratio.checked_scale_floor] using
    ratio_checked_scale_zero math.RatioRounding.Floor env amount numerator

theorem ratio_checked_scale_ceil_zero
    (env : aeneas_soroban_shim.Env) (amount numerator : Std.I128) :
    ratio.checked_scale_ceil env amount numerator 0#i128 = ok none := by
  simpa [ratio.checked_scale_ceil] using
    ratio_checked_scale_zero math.RatioRounding.Ceil env amount numerator

/-- On the native-multiplication branch, every returned floor is the exact
signed floor of the unbounded product, including negative denominators. A
`None` result is allowed here; its characterization is the remaining total
`Option` obligation. -/
theorem ratio_checked_scale_fast_floor_sound
    (env : aeneas_soroban_shim.Env) (amount numerator denominator product : Std.I128)
    (hd : denominator.val ≠ 0)
    (hproduct : I128.checked_mul amount numerator = some product) :
    math.RatioRounding.checked_scale math.RatioRounding.Floor env amount numerator denominator
      ⦃ out => ∀ q, out = some q → IsFloor (amount.val * numerator.val) denominator.val q.val ⦄ := by
  have hmul := I128.checked_mul_bv_spec amount numerator
  change core.num.checked_mul_IScalar amount numerator = some product at hproduct
  rw [hproduct] at hmul
  obtain ⟨_, _, hval, _⟩ := hmul
  change I128.checked_mul amount numerator = some product at hproduct
  have hden : denominator ≠ 0#i128 := fun h => hd (by simp [h])
  unfold math.RatioRounding.checked_scale
  simp only [hden, ↓reduceIte, bind_ok, lift]
  rw [hproduct]
  apply WP.spec_mono (div_floor_i128_spec product denominator hd)
  intro out hout q hq
  rw [← hval]
  exact hout q hq

/-- The corresponding fast-path ceiling result. -/
theorem ratio_checked_scale_fast_ceil_sound
    (env : aeneas_soroban_shim.Env) (amount numerator denominator product : Std.I128)
    (hd : denominator.val ≠ 0)
    (hproduct : I128.checked_mul amount numerator = some product) :
    math.RatioRounding.checked_scale math.RatioRounding.Ceil env amount numerator denominator
      ⦃ out => ∀ q, out = some q → IsCeil (amount.val * numerator.val) denominator.val q.val ⦄ := by
  have hmul := I128.checked_mul_bv_spec amount numerator
  change core.num.checked_mul_IScalar amount numerator = some product at hproduct
  rw [hproduct] at hmul
  obtain ⟨_, _, hval, _⟩ := hmul
  change I128.checked_mul amount numerator = some product at hproduct
  have hden : denominator ≠ 0#i128 := fun h => hd (by simp [h])
  unfold math.RatioRounding.checked_scale
  simp only [hden, ↓reduceIte, bind_ok, lift]
  rw [hproduct]
  apply WP.spec_mono (div_ceil_i128_spec product denominator hd)
  intro out hout q hq
  rw [← hval]
  exact hout q hq

/-- When native multiplication overflows, the extracted source returns the
exact signed floor if it fits `i128`, and `None` otherwise.  In particular,
the host `I256` operations cannot trap on this path. -/
theorem ratio_checked_scale_wide_floor_exact
    (env : aeneas_soroban_shim.Env) (amount numerator denominator : Std.I128)
    (hd : denominator.val ≠ 0)
    (hproduct : I128.checked_mul amount numerator = none)
    (f : Int) (hf : IsFloor (amount.val * numerator.val) denominator.val f) :
    math.RatioRounding.checked_scale math.RatioRounding.Floor env amount numerator denominator
      ⦃ out => out = IScalar.tryMkOpt .I128 f ⦄ := by
  have hbounds := i128_prod_bounds amount numerator
  have hden : denominator ≠ 0#i128 := fun h => hd (by simp [h])
  unfold math.RatioRounding.checked_scale
  simp only [hden, ↓reduceIte, bind_ok, lift]
  rw [hproduct]
  unfold math.fp_core.to_i256_operands
  step as ⟨a, ha⟩
  step as ⟨b, hb⟩
  step as ⟨d, hc⟩
  step as ⟨p, hp⟩
  · simp only [aeneas_soroban_shim.I256.InRange, ha, hb,
      show aeneas_soroban_shim.I256.MIN = -2^255 from rfl,
      show aeneas_soroban_shim.I256.MAX = 2^255 - 1 from rfl]; omega
  rw [ha, hb] at hp
  rw [hc] at *
  step with quotient_is_nonnegative_spec amount numerator denominator hd as ⟨nn, hnn⟩
  step with div_floor_i256_spec env p denominator.val hd (by
      rw [hp, show aeneas_soroban_shim.I256.MIN = -2^255 from rfl,
        show aeneas_soroban_shim.I256.MAX = 2^255 - 1 from rfl]; omega)
      nn (by rw [hp]; exact hnn) as ⟨q, hq⟩
  rw [hp] at hq
  have hqf : q = f := IsFloor.unique hd hq hf
  apply WP.spec_mono (aeneas_soroban_shim.I256.to_i128_spec q)
  intro out hout
  rw [hqf] at hout
  exact hout

/-- The corresponding widened ceiling result, including checked conversion
to `None` when the exact ceiling is outside `i128`. -/
theorem ratio_checked_scale_wide_ceil_exact
    (env : aeneas_soroban_shim.Env) (amount numerator denominator : Std.I128)
    (hd : denominator.val ≠ 0)
    (hproduct : I128.checked_mul amount numerator = none)
    (c : Int) (hc : IsCeil (amount.val * numerator.val) denominator.val c) :
    math.RatioRounding.checked_scale math.RatioRounding.Ceil env amount numerator denominator
      ⦃ out => out = IScalar.tryMkOpt .I128 c ⦄ := by
  have hbounds := i128_prod_bounds amount numerator
  have hpb : -2^254 ≤ amount.val * numerator.val ∧
      amount.val * numerator.val ≤ 2^254 := by
    have ha := amount.hBounds
    have hn := numerator.hBounds
    simp only [IScalarTy.numBits] at ha hn
    have haa : amount.val.natAbs ≤ 2^127 := by omega
    have hna : numerator.val.natAbs ≤ 2^127 := by omega
    have hp : (amount.val * numerator.val).natAbs ≤ 2^254 := by
      rw [Int.natAbs_mul]
      calc amount.val.natAbs * numerator.val.natAbs ≤ 2^127 * 2^127 :=
          Nat.mul_le_mul haa hna
        _ = 2^254 := by norm_num
    omega
  have hden : denominator ≠ 0#i128 := fun h => hd (by simp [h])
  unfold math.RatioRounding.checked_scale
  simp only [hden, ↓reduceIte, bind_ok, lift]
  rw [hproduct]
  unfold math.fp_core.to_i256_operands
  step as ⟨a, ha⟩
  step as ⟨b, hb⟩
  step as ⟨d, hc'⟩
  step as ⟨p, hp⟩
  · simp only [aeneas_soroban_shim.I256.InRange, ha, hb,
      show aeneas_soroban_shim.I256.MIN = -2^255 from rfl,
      show aeneas_soroban_shim.I256.MAX = 2^255 - 1 from rfl]; omega
  rw [ha, hb] at hp
  rw [hc'] at *
  step with quotient_is_nonnegative_spec amount numerator denominator hd as ⟨nn, hnn⟩
  step with div_ceil_i256_spec env p denominator.val hd (by rw [hp]; exact hpb)
      nn (by rw [hp]; exact hnn) as ⟨q, hq⟩
  rw [hp] at hq
  have hqc : q = c := IsCeil.unique hd hq hc
  apply WP.spec_mono (aeneas_soroban_shim.I256.to_i128_spec q)
  intro out hout
  rw [hqc] at hout
  exact hout

/-- A fitting native floor cannot be lost to either checked division or the
minus-one correction. -/
theorem div_floor_i128_fitting
    (p d : Std.I128) (hd : d.val ≠ 0) (f : Int)
    (hf : IsFloor p.val d.val f) (hfit : IScalar.inBounds .I128 f) :
    math.fp_core.div_floor_i128 p d ⦃ out => ∃ q : Std.I128, out = some q ∧ q.val = f ⦄ := by
  have hfl := truncFloor_isFloor p.val d.val hd (decide (Int.tmod p.val d.val ≠ 0))
    (by rw [decide_eq_true_iff, Int.dvd_iff_tmod_eq_zero])
  unfold truncFloor at hfl
  have hdiv := I128.checked_div_bv_spec p d
  unfold math.fp_core.div_floor_i128
  rw [show I128.checked_div p d = core.num.checked_div_IScalar p d from rfl]
  cases hc : core.num.checked_div_IScalar p d with
  | none =>
    rw [hc] at hdiv
    rcases hdiv with hz | ⟨hpmin, hdneg⟩
    · exact False.elim (hd hz)
    · have hfb : f = 2^127 := by
        unfold IsFloor at hf
        simp [hdneg, hpmin, I128.min, I128.numBits] at hf
        omega
      simp [IScalar.inBounds, IScalarTy.numBits, hfb] at hfit
  | some t =>
    rw [hc] at hdiv
    obtain ⟨_, _, ht, _⟩ := hdiv
    simp only [lift, bind_ok, core.option.Option.Insts.CoreOpsTry_traitTry.branch]
    step as ⟨r, hr⟩
    by_cases hex : Int.tmod p.val d.val = 0
    · have hr0 : (r != 0#i128) = false := by
        simp only [bne_eq_false_iff_eq]; apply IScalar.eq_of_val_eq; simp [hr, hex]
      simp only [hr0, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]
      refine ⟨t, rfl, ?_⟩
      have htf : IsFloor p.val d.val t.val := by rw [ht]; simpa [truncFloor, hex] using hfl
      exact IsFloor.unique hd htf hf
    · have hr0 : (r != 0#i128) = true := by
        simp only [bne_iff_ne, ne_eq]; intro h; apply hex; rw [← hr, h]; rfl
      simp only [hr0, ↓reduceIte]
      by_cases hs : (p.val < 0) = (d.val < 0)
      · have hne : (decide (p < 0#i128) != decide (d < 0#i128)) = false := by
          simp [IScalar.lt_equiv, hs]
        simp only [hne, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]
        refine ⟨t, rfl, ?_⟩
        have htf : IsFloor p.val d.val t.val := by
          rw [ht]; rwa [ite_eq_right (by simp [hex, hs])] at hfl
        exact IsFloor.unique hd htf hf
      · have hne : (decide (p < 0#i128) != decide (d < 0#i128)) = true := by
          by_cases hp0 : p.val < 0 <;> by_cases hd0 : d.val < 0 <;>
            simp_all [IScalar.lt_equiv]
        simp only [hne, ↓reduceIte, WP.spec_ok]
        have htf : IsFloor p.val d.val (t.val - 1) := by
          rw [ht]; rwa [ite_eq_left (by simp [hex, hs])] at hfl
        have hfe : t.val - 1 = f := IsFloor.unique hd htf hf
        have hsub := I128.checked_sub_bv_spec t 1#i128
        rw [show I128.checked_sub t 1#i128 =
          core.num.checked_sub_IScalar t 1#i128 from rfl]
        cases hcs : core.num.checked_sub_IScalar t 1#i128 with
        | none =>
          rw [hcs] at hsub
          simp only [IScalar.inBounds, IScalarTy.numBits] at hfit
          simp [I128.min, I128.max, I128.numBits] at hsub
          omega
        | some q =>
          rw [hcs] at hsub
          obtain ⟨_, _, hq, _⟩ := hsub
          exact ⟨q, rfl, by simpa [hfe] using hq⟩

/-- A fitting native ceiling cannot be lost to either checked division or
the plus-one correction. -/
theorem div_ceil_i128_fitting
    (p d : Std.I128) (hd : d.val ≠ 0) (c : Int)
    (hc : IsCeil p.val d.val c) (hfit : IScalar.inBounds .I128 c) :
    math.fp_core.div_ceil_i128 p d ⦃ out => ∃ q : Std.I128, out = some q ∧ q.val = c ⦄ := by
  have hcl := truncCeil_isCeil p.val d.val hd (decide (Int.tmod p.val d.val ≠ 0))
    (by rw [decide_eq_true_iff, Int.dvd_iff_tmod_eq_zero])
  unfold truncCeil at hcl
  have hdiv := I128.checked_div_bv_spec p d
  unfold math.fp_core.div_ceil_i128
  rw [show I128.checked_div p d = core.num.checked_div_IScalar p d from rfl]
  cases hdivres : core.num.checked_div_IScalar p d with
  | none =>
    rw [hdivres] at hdiv
    rcases hdiv with hz | ⟨hpmin, hdneg⟩
    · exact False.elim (hd hz)
    · have hcb : c = 2^127 := by
        unfold IsCeil at hc
        simp [hdneg, hpmin, I128.min, I128.numBits] at hc
        omega
      simp [IScalar.inBounds, IScalarTy.numBits, hcb] at hfit
  | some t =>
    rw [hdivres] at hdiv
    obtain ⟨_, _, ht, _⟩ := hdiv
    simp only [lift, bind_ok, core.option.Option.Insts.CoreOpsTry_traitTry.branch]
    step as ⟨r, hr⟩
    by_cases hex : Int.tmod p.val d.val = 0
    · have hr0 : (r != 0#i128) = false := by
        simp only [bne_eq_false_iff_eq]; apply IScalar.eq_of_val_eq; simp [hr, hex]
      simp only [hr0, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]
      refine ⟨t, rfl, ?_⟩
      have htc : IsCeil p.val d.val t.val := by rw [ht]; simpa [hex] using hcl
      exact IsCeil.unique hd htc hc
    · have hr0 : (r != 0#i128) = true := by
        simp only [bne_iff_ne, ne_eq]; intro h; apply hex; rw [← hr, h]; rfl
      simp only [hr0, ↓reduceIte]
      by_cases hs : (p.val < 0) = (d.val < 0)
      · have heq : (p < 0#i128) = (d < 0#i128) := by
          simp [IScalar.lt_equiv, hs]
        simp only [heq, ↓reduceIte, WP.spec_ok]
        have htc : IsCeil p.val d.val (t.val + 1) := by
          rw [ht]; rwa [ite_eq_left (by simp [hex, hs])] at hcl
        have hce : t.val + 1 = c := IsCeil.unique hd htc hc
        have hadd := I128.checked_add_bv_spec t 1#i128
        rw [show I128.checked_add t 1#i128 =
          core.num.checked_add_IScalar t 1#i128 from rfl]
        cases hca : core.num.checked_add_IScalar t 1#i128 with
        | none =>
          rw [hca] at hadd
          simp only [IScalar.inBounds, IScalarTy.numBits] at hfit
          simp [I128.min, I128.max, I128.numBits] at hadd
          omega
        | some q =>
          rw [hca] at hadd
          obtain ⟨_, _, hq, _⟩ := hadd
          exact ⟨q, rfl, by simpa [hce] using hq⟩
      · have hne : ¬ ((p < 0#i128) = (d < 0#i128)) := by
          intro h; apply hs; simpa [IScalar.lt_equiv] using h
        simp only [hne, ↓reduceIte, WP.spec_ok]
        refine ⟨t, rfl, ?_⟩
        have htc : IsCeil p.val d.val t.val := by
          rw [ht]; rwa [ite_eq_right (by simp [hex, hs])] at hcl
        exact IsCeil.unique hd htc hc

/-- Total native floor result, including the out-of-range `None` case. -/
theorem div_floor_i128_exact
    (p d : Std.I128) (hd : d.val ≠ 0) (f : Int)
    (hf : IsFloor p.val d.val f) :
    math.fp_core.div_floor_i128 p d ⦃ out => out = IScalar.tryMkOpt .I128 f ⦄ := by
  have hmk := IScalar.tryMkOpt_eq .I128 f
  cases hopt : IScalar.tryMkOpt .I128 f with
  | none =>
    rw [hopt] at hmk
    apply WP.spec_mono (div_floor_i128_spec p d hd)
    intro out hout
    cases out with
    | none => rfl
    | some q =>
      have hq := hout q rfl
      have he := IsFloor.unique hd hq hf
      exact False.elim (hmk (by rw [← he]; exact q.hBounds))
  | some v =>
    rw [hopt] at hmk
    apply WP.spec_mono (div_floor_i128_fitting p d hd f hf hmk.2)
    intro out hout
    obtain ⟨q, hq, hqval⟩ := hout
    rw [hq]
    congr 1
    apply IScalar.eq_of_val_eq
    rw [hqval]
    exact hmk.1.symm

/-- Total native ceiling result, including the out-of-range `None` case. -/
theorem div_ceil_i128_exact
    (p d : Std.I128) (hd : d.val ≠ 0) (c : Int)
    (hc : IsCeil p.val d.val c) :
    math.fp_core.div_ceil_i128 p d ⦃ out => out = IScalar.tryMkOpt .I128 c ⦄ := by
  have hmk := IScalar.tryMkOpt_eq .I128 c
  cases hopt : IScalar.tryMkOpt .I128 c with
  | none =>
    rw [hopt] at hmk
    apply WP.spec_mono (div_ceil_i128_spec p d hd)
    intro out hout
    cases out with
    | none => rfl
    | some q =>
      have hq := hout q rfl
      have he := IsCeil.unique hd hq hc
      exact False.elim (hmk (by rw [← he]; exact q.hBounds))
  | some v =>
    rw [hopt] at hmk
    apply WP.spec_mono (div_ceil_i128_fitting p d hd c hc hmk.2)
    intro out hout
    obtain ⟨q, hq, hqval⟩ := hout
    rw [hq]
    congr 1
    apply IScalar.eq_of_val_eq
    rw [hqval]
    exact hmk.1.symm

/-- Exact `Option` result of the verbatim production helper for every signed
`i128` input with a nonzero denominator.  `tryMkOpt` is `Some` exactly when
the unbounded floor fits `i128`. -/
theorem ratio_checked_scale_floor_exact
    (env : aeneas_soroban_shim.Env) (amount numerator denominator : Std.I128)
    (hd : denominator.val ≠ 0) (f : Int)
    (hf : IsFloor (amount.val * numerator.val) denominator.val f) :
    math.RatioRounding.checked_scale math.RatioRounding.Floor env amount numerator denominator
      ⦃ out => out = IScalar.tryMkOpt .I128 f ⦄ := by
  cases hproduct : I128.checked_mul amount numerator with
  | none =>
    exact ratio_checked_scale_wide_floor_exact env amount numerator denominator hd hproduct f hf
  | some product =>
    have hmul := I128.checked_mul_bv_spec amount numerator
    change core.num.checked_mul_IScalar amount numerator = some product at hproduct
    rw [hproduct] at hmul
    obtain ⟨_, _, hval, _⟩ := hmul
    change I128.checked_mul amount numerator = some product at hproduct
    have hden : denominator ≠ 0#i128 := fun h => hd (by simp [h])
    have hsrc : math.RatioRounding.checked_scale math.RatioRounding.Floor env
        amount numerator denominator = math.fp_core.div_floor_i128 product denominator := by
      simp [math.RatioRounding.checked_scale, hden, hproduct, lift]
    rw [hsrc]
    apply div_floor_i128_exact product denominator hd f
    rwa [hval]

/-- Exact ceiling counterpart, including the native and widened paths. -/
theorem ratio_checked_scale_ceil_exact
    (env : aeneas_soroban_shim.Env) (amount numerator denominator : Std.I128)
    (hd : denominator.val ≠ 0) (c : Int)
    (hc : IsCeil (amount.val * numerator.val) denominator.val c) :
    math.RatioRounding.checked_scale math.RatioRounding.Ceil env amount numerator denominator
      ⦃ out => out = IScalar.tryMkOpt .I128 c ⦄ := by
  cases hproduct : I128.checked_mul amount numerator with
  | none =>
    exact ratio_checked_scale_wide_ceil_exact env amount numerator denominator hd hproduct c hc
  | some product =>
    have hmul := I128.checked_mul_bv_spec amount numerator
    change core.num.checked_mul_IScalar amount numerator = some product at hproduct
    rw [hproduct] at hmul
    obtain ⟨_, _, hval, _⟩ := hmul
    change I128.checked_mul amount numerator = some product at hproduct
    have hden : denominator ≠ 0#i128 := fun h => hd (by simp [h])
    have hsrc : math.RatioRounding.checked_scale math.RatioRounding.Ceil env
        amount numerator denominator = math.fp_core.div_ceil_i128 product denominator := by
      simp [math.RatioRounding.checked_scale, hden, hproduct, lift]
    rw [hsrc]
    apply div_ceil_i128_exact product denominator hd c
    rwa [hval]

/-- A closed exact floor formula requiring only a nonzero denominator. -/
theorem ratio_checked_scale_floor_total
    (env : aeneas_soroban_shim.Env) (amount numerator denominator : Std.I128)
    (hd : denominator.val ≠ 0) :
    math.RatioRounding.checked_scale math.RatioRounding.Floor env amount numerator denominator
      ⦃ out => out = IScalar.tryMkOpt .I128
        (truncFloor (amount.val * numerator.val) denominator.val
          (decide (Int.tmod (amount.val * numerator.val) denominator.val ≠ 0))) ⦄ := by
  apply ratio_checked_scale_floor_exact env amount numerator denominator hd
  exact truncFloor_isFloor _ _ hd _
    (by rw [decide_eq_true_iff, Int.dvd_iff_tmod_eq_zero])

/-- A closed exact ceiling formula requiring only a nonzero denominator. -/
theorem ratio_checked_scale_ceil_total
    (env : aeneas_soroban_shim.Env) (amount numerator denominator : Std.I128)
    (hd : denominator.val ≠ 0) :
    math.RatioRounding.checked_scale math.RatioRounding.Ceil env amount numerator denominator
      ⦃ out => out = IScalar.tryMkOpt .I128
        (truncCeil (amount.val * numerator.val) denominator.val
          (decide (Int.tmod (amount.val * numerator.val) denominator.val ≠ 0))) ⦄ := by
  apply ratio_checked_scale_ceil_exact env amount numerator denominator hd
  exact truncCeil_isCeil _ _ hd _
    (by rw [decide_eq_true_iff, Int.dvd_iff_tmod_eq_zero])

end RatesAeneas.Proofs
