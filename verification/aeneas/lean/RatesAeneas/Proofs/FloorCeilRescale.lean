-- Directed decimal rescaling specifications (`fp_core::rescale`, `rescale_floor`, `rescale_ceil`).
import RatesAeneas.Proofs.FloorCeilCore

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

private theorem tryMk_u32_of_lt {n : Nat} (hn : n < 2^32) :
    ∃ k : Std.U32, UScalar.tryMk .U32 n = ok k ∧ k.val = n := by
  have hk := UScalar.tryMkOpt_eq .U32 n
  cases hko : UScalar.tryMkOpt .U32 n with
  | none => exfalso; rw [hko] at hk; apply hk; simp [UScalar.inBounds, UScalarTy.numBits]; omega
  | some k => rw [hko] at hk; exact ⟨k, by simp [UScalar.tryMk, hko, Result.ofOption], hk.1⟩

theorem rescale_eq {T0 : Type} (inst : core.ops.function.Fn T0 (Std.I128 × Option Std.I128) Std.I128)
    (env : Env) (a : Std.I128) (fr dst : Std.U32) (rd : T0) (h : fr = dst) :
    math.fp_core.rescale inst env a fr dst rd = ok a := by
  unfold math.fp_core.rescale; simp [h]

theorem rescale_down_eq {T0 : Type}
    (inst : core.ops.function.Fn T0 (Std.I128 × Option Std.I128) Std.I128)
    (env : Env) (a : Std.I128) (fr dst : Std.U32) (rd : T0) (h : dst.val < fr.val) :
    math.fp_core.rescale inst env a fr dst rd =
      inst.call rd (a, IScalar.tryMkOpt .I128 ((10 : Int) ^ (fr.val - dst.val))) := by
  unfold math.fp_core.rescale
  have hne : ¬ (fr = dst) := fun e => by rw [e] at h; omega
  have hngt : ¬ (dst > fr) := by simp only [gt_iff_lt, UScalar.lt_equiv]; omega
  have hfr := SorobanLeanAeneas.ResultLemmas.u32_bounds fr
  obtain ⟨k, hk, hkv⟩ := tryMk_u32_of_lt (n := fr.val - dst.val) (by omega)
  simp only [hne, hngt, ↓reduceIte, core.num.U32.abs_diff, show ¬ fr.val ≤ dst.val by omega,
    hk, bind_ok, core.num.I128.checked_pow]
  have h10 : (10#i128).val = 10 := by simp
  rw [h10, hkv]

theorem rescale_up_spec {T0 : Type}
    (inst : core.ops.function.Fn T0 (Std.I128 × Option Std.I128) Std.I128)
    (env : Env) (a : Std.I128) (fr dst : Std.U32) (rd : T0) (h : fr.val < dst.val)
    (hk : dst.val - fr.val ≤ 38)
    (hfit : -2^127 ≤ a.val * 10^(dst.val - fr.val) ∧ a.val * 10^(dst.val - fr.val) < 2^127) :
    math.fp_core.rescale inst env a fr dst rd ⦃ r => r.val = a.val * 10^(dst.val - fr.val) ⦄ := by
  unfold math.fp_core.rescale
  have hne : ¬ (fr = dst) := fun e => by rw [e] at h; omega
  have hgt : (dst > fr) := by simp only [gt_iff_lt, UScalar.lt_equiv]; omega
  have hle : fr.val ≤ dst.val := by omega
  simp only [hne, hgt, ↓reduceIte, core.num.U32.abs_diff, hle, UScalar.tryMk]
  have hkk := UScalar.tryMkOpt_eq .U32 (dst.val - fr.val)
  have hdst := dst.hBounds
  cases hko : UScalar.tryMkOpt .U32 (dst.val - fr.val) with
  | none => exfalso; rw [hko] at hkk; apply hkk; simp [UScalar.inBounds] at hdst ⊢; omega
  | some k =>
    rw [hko] at hkk; simp only [Result.ofOption, bind_ok, core.num.I128.checked_pow]
    have h10 : (10#i128).val = 10 := by simp
    rw [h10, hkk.1]
    have hpl := pow10_lt_i128 _ hk
    have hpos := pow_pos (show (0:Int) < 10 by norm_num) (dst.val - fr.val)
    generalize hx : (10 : Int) ^ (dst.val - fr.val) = x at hfit hpl hpos ⊢
    have hp := IScalar.tryMkOpt_eq .I128 x
    cases hpo : IScalar.tryMkOpt .I128 x with
    | none =>
      exfalso; rw [hpo] at hp; apply hp
      simp only [IScalar.inBounds, IScalarTy.numBits]; constructor <;> omega
    | some f =>
      rw [hpo] at hp; simp only [core.option.Option.and_then,
        math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once, bind_ok]
      rw [show I128.checked_mul a f = core.num.checked_mul_IScalar a f from rfl]
      have hm := core.num.checked_mul_IScalar_bv_spec a f
      cases hmo : core.num.checked_mul_IScalar a f with
      | none =>
        exfalso; rw [hmo] at hm; apply hm; rw [hp.1]
        simp only [IScalar.min, IScalar.max, IScalarTy.numBits]; omega
      | some r =>
        rw [hmo] at hm; simp only [core.option.Option.unwrap_or_else, WP.spec_ok]; rw [hm.2.2.1, hp.1]

theorem rescale_up_overflow {T0 : Type}
    (inst : core.ops.function.Fn T0 (Std.I128 × Option Std.I128) Std.I128)
    (env : Env) (a : Std.I128) (fr dst : Std.U32) (rd : T0) (h : fr.val < dst.val)
    (hover : 38 < dst.val - fr.val ∨
      ¬ (-2^127 ≤ a.val * 10^(dst.val - fr.val) ∧ a.val * 10^(dst.val - fr.val) < 2^127)) :
    math.fp_core.rescale inst env a fr dst rd = fail .panic := by
  unfold math.fp_core.rescale
  have hne : ¬ (fr = dst) := fun e => by rw [e] at h; omega
  have hgt : (dst > fr) := by simp only [gt_iff_lt, UScalar.lt_equiv]; omega
  have hdst := SorobanLeanAeneas.ResultLemmas.u32_bounds dst
  obtain ⟨k, hko, hkv⟩ := tryMk_u32_of_lt (n := dst.val - fr.val) (by omega)
  simp only [hne, hgt, ↓reduceIte, core.num.U32.abs_diff, show fr.val ≤ dst.val by omega,
    hko, bind_ok, core.num.I128.checked_pow]
  have h10 : (10#i128).val = 10 := by simp
  rw [h10, hkv]
  have hbig : 38 < dst.val - fr.val → (2 : Int) ^ 127 < 10 ^ (dst.val - fr.val) := pow10_ge_i128 _
  generalize hx : (10 : Int) ^ (dst.val - fr.val) = x at hover hbig ⊢
  have hp := IScalar.tryMkOpt_eq .I128 x
  cases hpo : IScalar.tryMkOpt .I128 x with
  | none =>
    simp [core.option.Option.and_then, core.option.Option.unwrap_or_else,
      math.fp_core.rescale.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
  | some f =>
    rw [hpo] at hp; obtain ⟨hfv, hin⟩ := hp
    simp only [IScalar.inBounds, IScalarTy.numBits] at hin
    have hover' : ¬ (-2^127 ≤ a.val * x ∧ a.val * x < 2^127) :=
      hover.elim (fun h1 => by have := hbig h1; omega) id
    simp only [core.option.Option.and_then,
      math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once, bind_ok]
    rw [show I128.checked_mul a f = core.num.checked_mul_IScalar a f from rfl]
    have hm := core.num.checked_mul_IScalar_bv_spec a f
    cases hmo : core.num.checked_mul_IScalar a f with
    | none =>
      simp [core.option.Option.unwrap_or_else,
        math.fp_core.rescale.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
    | some r =>
      exfalso; rw [hmo] at hm; obtain ⟨h1, h2, _, _⟩ := hm; rw [hfv] at h1 h2
      simp only [IScalar.min, IScalar.max, IScalarTy.numBits] at h1 h2
      exact hover' ⟨by omega, by omega⟩

theorem rescale_floor_down_spec (env : Env) (a : Std.I128) (fr dst : Std.U32)
    (h : dst.val < fr.val) :
    math.fp_core.rescale_floor env a fr dst ⦃ r =>
      (0 ≤ a.val → IsFloor a.val (10 ^ (fr.val - dst.val)) r.val) ∧
      (a.val < 0 → IsCeil a.val (10 ^ (fr.val - dst.val)) r.val) ⦄ := by
  unfold math.fp_core.rescale_floor; rw [rescale_down_eq _ env a fr dst () h]
  have ha := SorobanLeanAeneas.ResultLemmas.i128_bounds a
  have hpos := pow_pos (show (0:Int) < 10 by norm_num) (fr.val - dst.val)
  have hbig : 38 < fr.val - dst.val → (2 : Int) ^ 127 < 10 ^ (fr.val - dst.val) := pow10_ge_i128 _
  have hsmall : fr.val - dst.val ≤ 38 → (10 : Int) ^ (fr.val - dst.val) < 2 ^ 127 := pow10_lt_i128 _
  generalize hx : (10 : Int) ^ (fr.val - dst.val) = x at hpos hbig hsmall ⊢
  have hp := IScalar.tryMkOpt_eq .I128 x
  simp only [math.fp_core.rescale_floor.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128.call]
  cases hpo : IScalar.tryMkOpt .I128 x with
  | none =>
    rw [hpo] at hp; simp only [IScalar.inBounds, IScalarTy.numBits] at hp
    have hx2 : 2 ^ 127 < x := hbig (by by_contra hc; have := hsmall (by omega); exact hp ⟨by omega, by omega⟩)
    refine (WP.spec_ok _).mpr ?_; rw [show (0#i128 : Std.I128).val = 0 by simp]
    exact ⟨fun h1 => isFloor_zero_of_small _ _ hpos h1 (by omega),
      fun h1 => isCeil_zero_of_small_neg _ _ hpos h1 (by omega)⟩
  | some f =>
    rw [hpo] at hp; step as ⟨q, hq⟩; rw [hq, hp.1]
    exact ⟨tdiv_isFloor_of_nonneg _ _ hpos, tdiv_isCeil_of_neg _ _ hpos⟩

theorem rescale_floor_eq (env : Env) (a : Std.I128) (fr dst : Std.U32) (h : fr = dst) :
    math.fp_core.rescale_floor env a fr dst = ok a := rescale_eq _ env a fr dst () h

theorem rescale_floor_up_spec (env : Env) (a : Std.I128) (fr dst : Std.U32)
    (h : fr.val < dst.val) (hk : dst.val - fr.val ≤ 38)
    (hfit : -2^127 ≤ a.val * 10^(dst.val - fr.val) ∧ a.val * 10^(dst.val - fr.val) < 2^127) :
    math.fp_core.rescale_floor env a fr dst ⦃ r => r.val = a.val * 10^(dst.val - fr.val) ⦄ :=
  rescale_up_spec _ env a fr dst () h hk hfit

theorem rescale_ceil_down_spec (env : Env) (a : Std.I128) (fr dst : Std.U32)
    (h : dst.val < fr.val) :
    math.fp_core.rescale_ceil env a fr dst ⦃ r =>
      IsCeil a.val (10 ^ (fr.val - dst.val)) r.val ⦄ := by
  unfold math.fp_core.rescale_ceil; rw [rescale_down_eq _ env a fr dst () h]
  have ha := SorobanLeanAeneas.ResultLemmas.i128_bounds a
  have hpos := pow_pos (show (0:Int) < 10 by norm_num) (fr.val - dst.val)
  have hbig : 38 < fr.val - dst.val → (2 : Int) ^ 127 < 10 ^ (fr.val - dst.val) := pow10_ge_i128 _
  have hsmall : fr.val - dst.val ≤ 38 → (10 : Int) ^ (fr.val - dst.val) < 2 ^ 127 := pow10_lt_i128 _
  generalize hx : (10 : Int) ^ (fr.val - dst.val) = x at hpos hbig hsmall ⊢
  have hp := IScalar.tryMkOpt_eq .I128 x
  simp only [math.fp_core.rescale_ceil.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128.call]
  cases hpo : IScalar.tryMkOpt .I128 x with
  | none =>
    rw [hpo] at hp; simp only [IScalar.inBounds, IScalarTy.numBits] at hp
    have hx2 : 2 ^ 127 < x := hbig (by by_contra hc; have := hsmall (by omega); exact hp ⟨by omega, by omega⟩)
    refine (WP.spec_ok _).mpr ?_
    by_cases hap : 0 < a.val
    · rw [show (core.convert.num.FromI128Bool.from (decide (a > 0#i128))).val = 1 by
        simp [core.convert.num.FromI128Bool.from, IScalar.lt_equiv, hap]]
      exact isCeil_one_of_small_pos _ _ hpos hap (by omega)
    · rw [show (core.convert.num.FromI128Bool.from (decide (a > 0#i128))).val = 0 by
        simp [core.convert.num.FromI128Bool.from, IScalar.lt_equiv, hap]]
      unfold IsCeil; rw [ite_eq_left hpos]; omega
  | some f =>
    rw [hpo] at hp; obtain ⟨hfv, _⟩ := hp
    step as ⟨q, hq⟩
    have hcl := truncCeil_isCeil a.val x (by omega) (decide (Int.tmod a.val x ≠ 0))
      (by rw [decide_eq_true_iff, Int.dvd_iff_tmod_eq_zero])
    unfold truncCeil at hcl
    by_cases ha0 : 0 ≤ a.val
    · simp only [show (a >= 0#i128) = true by simp [IScalar.le_equiv, ha0], ↓reduceIte]
      step as ⟨m, hm⟩; rw [hfv] at hm hq
      by_cases hex : Int.tmod a.val x = 0
      · have hm0 : (m != 0#i128) = false := bne_eq_false_iff_eq.mpr (IScalar.eq_of_val_eq (by simp [hm, hex]))
        simp only [hm0, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]; rw [hq]; simpa [hex] using hcl
      · have hm0 : (m != 0#i128) = true := bne_iff_ne.mpr fun e => hex (by rw [← hm, e]; rfl)
        simp only [hm0, ↓reduceIte]
        rw [ite_eq_left (by simp [hex]; omega)] at hcl
        have hlt : Int.tdiv a.val x < a.val := by
          have h2 := hcl; unfold IsCeil at h2; rw [ite_eq_left hpos] at h2; nlinarith [Int.tdiv_nonneg ha0 hpos.le]
        step as ⟨c, hc⟩; rwa [hc, hq]
    · simp only [show (a >= 0#i128) = false by simp [IScalar.le_equiv]; omega,
        Bool.false_eq_true, ↓reduceIte, WP.spec_ok, hq, hfv]
      exact tdiv_isCeil_of_neg _ _ hpos (by omega)

theorem rescale_ceil_eq (env : Env) (a : Std.I128) (fr dst : Std.U32) (h : fr = dst) :
    math.fp_core.rescale_ceil env a fr dst = ok a := rescale_eq _ env a fr dst () h

theorem rescale_ceil_up_spec (env : Env) (a : Std.I128) (fr dst : Std.U32)
    (h : fr.val < dst.val) (hk : dst.val - fr.val ≤ 38)
    (hfit : -2^127 ≤ a.val * 10^(dst.val - fr.val) ∧ a.val * 10^(dst.val - fr.val) < 2^127) :
    math.fp_core.rescale_ceil env a fr dst ⦃ r => r.val = a.val * 10^(dst.val - fr.val) ⦄ :=
  rescale_up_spec _ env a fr dst () h hk hfit

end RatesAeneas.Proofs
