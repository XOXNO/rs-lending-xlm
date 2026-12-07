import SorobanLeanAeneas.HostBridge
import RatesAeneas.FunsExternal
import RatesAeneas
import Audit

/-! # RatesAeneas ↔ SorobanLean Host Arithmetic Correspondence

Connects the external `I256` operations assumed by `RatesAeneas`
(`rates_aeneas.aeneas_soroban_shim.I256.*`) directly to
`SorobanLeanAeneas.HostBridge.I256.*` and `SorobanLean.Host.Math.i256_*`
/ `SorobanLean.SDK.Int256.I256.from_i128`, without modifying the untouched
production contracts or `RatesAeneas`. Also proves host-correspondence
fail-closed behavior for negative, zero, `i128::MIN`, overflow, zero-divisor,
and extreme scaling / rate inputs across `RatesAeneas` math and rate modules.
-/

namespace SorobanBridge.RatesHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open _root_.aeneas_soroban_shim
open rates_aeneas
open RatesAeneas.Proofs
open FixedPoint.Spec FixedPoint.HalfUpSpec

theorem from_i128_eq_bridge (env : Unit) (i : Std.I128) :
    I256.from_i128 env i = SorobanLeanAeneas.HostBridge.I256.from_i128 () i := rfl

theorem from_i128_eq_sdk (env : Unit) (i : Std.I128) :
    I256.from_i128 env i = ok (SorobanLean.SDK.Int256.I256.from_i128 i.bv).toInt :=
  SorobanLeanAeneas.HostBridge.I256.from_i128_eq_sdk i

theorem to_i128_eq_bridge (v : Int) :
    I256.to_i128 v = SorobanLeanAeneas.HostBridge.I256.to_i128 v := rfl

theorem add_eq_bridge (a b : Int) :
    I256.add a b = SorobanLeanAeneas.HostBridge.I256.add a b := rfl

theorem sub_eq_bridge (a b : Int) :
    I256.sub a b = SorobanLeanAeneas.HostBridge.I256.sub a b := rfl

theorem mul_eq_bridge (a b : Int) :
    I256.mul a b = SorobanLeanAeneas.HostBridge.I256.mul a b := rfl

theorem div_eq_bridge (a b : Int) :
    I256.div a b = SorobanLeanAeneas.HostBridge.I256.div a b := rfl

theorem rem_euclid_eq_bridge (a b : Int) :
    I256.rem_euclid a b = SorobanLeanAeneas.HostBridge.I256.rem_euclid a b := rfl

theorem add_eq_host (lhs rhs : Math.Word) :
    I256.add lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_add lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.add_eq_host lhs rhs

theorem sub_eq_host (lhs rhs : Math.Word) :
    I256.sub lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_sub lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.sub_eq_host lhs rhs

theorem mul_eq_host (lhs rhs : Math.Word) :
    I256.mul lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_mul lhs rhs).map BitVec.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.mul_eq_host lhs rhs

theorem div_eq_host (lhs rhs : Math.Word) :
    I256.div lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_div lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.div_eq_host lhs rhs

theorem rem_eq_host (lhs rhs : Math.Word) :
    I256.rem_euclid lhs.toInt rhs.toInt =
      SorobanLeanAeneas.HostBridge.I256.hostResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (SorobanLeanAeneas.HostBridge.I256.divisionError rhs.toInt) :=
  SorobanLeanAeneas.HostBridge.I256.rem_eq_host lhs rhs

/-! ## Host `I256` Fail-Closed Checks (Zero-Div, Overflow, `i128` Bounds) -/

private theorem bind_eq_ok_elim {α β : Type _} {m : Result α} {f : α → Result β} {b : β}
    (h : (Std.bind m f) = ok b) : ∃ a, m = ok a ∧ f a = ok b := by
  cases m using Result.cases with
  | ret a => exact ⟨a, rfl, by simpa using h⟩
  | vis e k => simp at h
  | div => simp at h

theorem i256_div_zero_fails (a : Int) :
    I256.div a 0 = .fail .divisionByZero := by
  simp [I256.div]

theorem i256_rem_euclid_zero_fails (a : Int) :
    I256.rem_euclid a 0 = .fail .divisionByZero := by
  simp [I256.rem_euclid]

theorem i256_div_min_neg_one_fails :
    I256.div SorobanLeanAeneas.HostBridge.I256.MIN (-1) = .fail .integerOverflow := by
  rw [div_eq_bridge]
  unfold SorobanLeanAeneas.HostBridge.I256.div SorobanLeanAeneas.HostBridge.I256.checked
  simp only [SorobanLeanAeneas.HostBridge.I256.MIN, SorobanLeanAeneas.HostBridge.I256.MAX,
    SorobanLeanAeneas.I256.MIN, SorobanLeanAeneas.I256.MAX,
    Math.minI256, Math.maxI256Exclusive]
  rw [ite_eq_right (by norm_num : ¬ (-1 : Int) = 0)]
  exact ite_eq_right (by rw [Int.tdiv_neg]; norm_num)

theorem i256_mul_overflow_fails (a b : Int)
    (ho : a * b < SorobanLeanAeneas.HostBridge.I256.MIN ∨
      SorobanLeanAeneas.HostBridge.I256.MAX < a * b) :
    I256.mul a b = .fail .integerOverflow := by
  rw [mul_eq_bridge]
  simp only [SorobanLeanAeneas.HostBridge.I256.mul,
    SorobanLeanAeneas.HostBridge.I256.checked]
  split_ifs with h
  · omega
  · rfl

theorem i256_add_overflow_fails (a b : Int)
    (ho : a + b < SorobanLeanAeneas.HostBridge.I256.MIN ∨
      SorobanLeanAeneas.HostBridge.I256.MAX < a + b) :
    I256.add a b = .fail .integerOverflow := by
  rw [add_eq_bridge]
  simp only [SorobanLeanAeneas.HostBridge.I256.add,
    SorobanLeanAeneas.HostBridge.I256.checked]
  split_ifs with h
  · omega
  · rfl

theorem i256_sub_overflow_fails (a b : Int)
    (ho : a - b < SorobanLeanAeneas.HostBridge.I256.MIN ∨
      SorobanLeanAeneas.HostBridge.I256.MAX < a - b) :
    I256.sub a b = .fail .integerOverflow := by
  rw [sub_eq_bridge]
  simp only [SorobanLeanAeneas.HostBridge.I256.sub,
    SorobanLeanAeneas.HostBridge.I256.checked]
  split_ifs with h
  · omega
  · rfl

theorem i256_to_i128_out_of_range_none (v : Int) (ho : v < -2^127 ∨ 2^127 ≤ v) :
    I256.to_i128 v = ok none := by
  rw [to_i128_eq_bridge]
  simp only [SorobanLeanAeneas.HostBridge.I256.to_i128, IScalar.tryMkOpt]
  split_ifs with h
  · simp [IScalarTy.numBits] at h; omega
  · rfl

theorem i256_from_i128_min_eq_host (env : Unit) :
    I256.from_i128 env core.num.I128.MIN = ok (-2^127) := by
  rw [from_i128_eq_sdk]
  simp only [SorobanLean.SDK.Int256.I256.from_i128]
  exact congrArg ok (by decide : (BitVec.signExtend 256 core.num.I128.MIN.bv).toInt = -2^127)

/-! ## Host-Corresponding Half-Up, Scaling, and Rate-Curve Fail-Closed Checks -/

private theorem isHalfUp_of_host_rounded (x y d : Int) (hd : 0 < d) :
    IsHalfUp (x * y) d ((x * y + d / 2) / d) := by
  unfold IsHalfUp
  have hq : d * ((x * y + d / 2) / d) + (x * y + d / 2) % d = x * y + d / 2 :=
    Int.mul_ediv_add_emod (x * y + d / 2) d
  have hm0 : 0 ≤ (x * y + d / 2) % d := Int.emod_nonneg (x * y + d / 2) (by omega)
  have hmlt : (x * y + d / 2) % d < d := Int.emod_lt_of_pos (x * y + d / 2) hd
  have hd2 : 2 * (d / 2) ≤ d ∧ d ≤ 2 * (d / 2) + 1 := by omega
  constructor <;> nlinarith [hq, hm0, hmlt, hd2.1, hd2.2]

theorem host_half_up_matches_rates_mul_div (env : Unit) (x y d : Std.I128)
    (hx : 0 ≤ x.val) (hy : 0 ≤ y.val) (hd : 0 < d.val) :
    ∃ hostWord,
      SorobanLeanAeneas.HostBridge.I256.halfUpHostArithmetic x.bv y.bv d.bv = .ok hostWord ∧
      hostWord.toInt = SorobanLeanAeneas.HostBridge.I256.rounded x.bv y.bv d.bv ∧
      (hostWord.toInt < 2^127 →
        ∃ q, math.fp_core.mul_div_half_up env x y d = ok q ∧ q.val = hostWord.toInt) ∧
      (2^127 ≤ hostWord.toInt →
        ¬ (math.fp_core.mul_div_half_up env x y d ⦃ _ => True ⦄)) := by
  obtain ⟨hw, hArith, hVal⟩ :=
    SorobanLeanAeneas.HostBridge.I256.host_half_up_total x.bv y.bv d.bv hx hy hd
  have hHU : IsHalfUp (x.val * y.val) d.val hw.toInt := by
    have hRnd : SorobanLeanAeneas.HostBridge.I256.rounded x.bv y.bv d.bv =
        (x.val * y.val + d.val / 2) / d.val := rfl
    rw [hVal, hRnd]
    exact isHalfUp_of_host_rounded x.val y.val d.val hd
  refine ⟨hw, hArith, hVal, ?_, ?_⟩
  · intro hfit
    obtain ⟨q, hq, hqHU⟩ := spec_imp_eq_ok
      (mul_div_half_up_spec env x y d hx hy hd ⟨hw.toInt, hHU, hfit⟩)
    exact ⟨q, hq, IsHalfUp.unique hd hqHU hHU⟩
  · intro hover hret
    obtain ⟨_, _, _, qf, hqf, hqfLt⟩ := (mul_div_half_up_returns_iff env x y d).mp hret
    have hEq := IsHalfUp.unique hd hqf hHU
    omega

theorem try_mul_div_half_up_negative_or_nonpos_none (env : Unit) (x y d : Std.I128)
    (hbad : x.val < 0 ∨ y.val < 0 ∨ d.val ≤ 0) :
    math.fp_core.try_mul_div_half_up env x y d = ok none := by
  unfold math.fp_core.try_mul_div_half_up
  rcases hbad with hx | hy | hd
  · have hlt : x < 0#i128 := by simp [IScalar.lt_equiv]; omega
    simp [hlt]
  · by_cases hx : x < 0#i128
    · simp [hx]
    · have hlt : y < 0#i128 := by simp [IScalar.lt_equiv]; omega
      simp [hx, hlt]
  · by_cases hx : x < 0#i128
    · simp [hx]
    · by_cases hy : y < 0#i128
      · simp [hx, hy]
      · have hle : d <= 0#i128 := by simp [IScalar.le_equiv]; omega
        simp [hx, hy, hle]

theorem mul_div_half_up_negative_or_nonpos_fails (env : Unit) (x y d : Std.I128)
    (hbad : x.val < 0 ∨ y.val < 0 ∨ d.val ≤ 0) :
    math.fp_core.mul_div_half_up env x y d = .fail .assertionFailure := by
  unfold math.fp_core.mul_div_half_up math.fp_core.require_nonzero_divisor
  rcases hbad with hx | hy | hd
  · by_cases hd0 : d = 0#i128
    · simp [massert, hd0]
    · have hnotge : ¬ (x >= 0#i128) := by simp [IScalar.le_equiv]; omega
      simp [massert, hd0, hnotge]
  · by_cases hd0 : d = 0#i128
    · simp [massert, hd0]
    · by_cases hge : x >= 0#i128
      · have hnotge : ¬ (y >= 0#i128) := by simp [IScalar.le_equiv]; omega
        simp [massert, hd0, hge, hnotge]
      · simp [massert, hd0, hge]
  · by_cases hd0 : d = 0#i128
    · simp [massert, hd0]
    · by_cases hgx : x >= 0#i128
      · by_cases hgy : y >= 0#i128
        · have hnotgt : ¬ (d > 0#i128) := by simp [IScalar.lt_equiv]; omega
          simp [massert, hd0, hgx, hgy, hnotgt]
        · simp [massert, hd0, hgx, hgy]
      · simp [massert, hd0, hgx]

theorem mul_div_half_up_min_fails (env : Unit) (y d : Std.I128) :
    math.fp_core.mul_div_half_up env core.num.I128.MIN y d = .fail .assertionFailure :=
  mul_div_half_up_negative_or_nonpos_fails env core.num.I128.MIN y d
    (Or.inl (by decide))

theorem mul_div_half_up_max_sq_aborts (env : Unit) :
    ¬ (math.fp_core.mul_div_half_up env core.num.I128.MAX core.num.I128.MAX 1#i128 ⦃ _ => True ⦄) := by
  intro hret
  obtain ⟨_, _, _, q, hq, hlt⟩ := (mul_div_half_up_returns_iff env _ _ _).mp hret
  unfold IsHalfUp at hq
  have hm : (core.num.I128.MAX).val = 2^127 - 1 := by decide
  have h1 : (1#i128 : Std.I128).val = 1 := by decide
  rw [hm, h1] at hq
  omega

theorem mul_div_floor_zero_div_fails (env : Unit) (x y : Std.I128) :
    math.fp_core.mul_div_floor env x y 0#i128 = .fail .assertionFailure := by
  simp [math.fp_core.mul_div_floor, math.fp_core.require_nonzero_divisor, massert]

theorem mul_div_ceil_zero_div_fails (env : Unit) (x y : Std.I128) :
    math.fp_core.mul_div_ceil env x y 0#i128 = .fail .assertionFailure := by
  simp [math.fp_core.mul_div_ceil, math.fp_core.require_nonzero_divisor, massert]

theorem ray_from_asset_out_of_range_fails (env : Unit) (amount : Std.I128) (dec : Std.U32)
    (hdec : dec.val < 27)
    (hbad : amount.val * 10^(27 - dec.val) < -2^127 ∨
      2^127 ≤ amount.val * 10^(27 - dec.val)) :
    ∀ r, math.fp.Ray.from_asset env amount dec ≠ ok r := by
  intro r hok
  have hRD : constants.production.shared.RAY_DECIMALS = 27#u32 := by
    unfold constants.production.shared.RAY_DECIMALS; rfl
  unfold math.fp.Ray.from_asset math.fp_core.rescale_half_up math.fp_core.rescale at hok
  rw [hRD] at hok
  have hne : ¬ (dec = 27#u32) := fun h => by rw [h] at hdec; simp at hdec
  have hgt : (27#u32 > dec) := by simp only [gt_iff_lt, UScalar.lt_equiv]; simpa using hdec
  simp only [hne, hgt, ↓reduceIte, core.num.U32.abs_diff] at hok
  have h27 : (27#u32).val = 27 := by simp
  have hle : dec.val ≤ 27 := by omega
  simp only [h27, hle, ↓reduceIte] at hok
  have hk := UScalar.tryMkOpt_eq .U32 (27 - dec.val)
  simp only [UScalar.tryMk] at hok
  cases hko : UScalar.tryMkOpt .U32 (27 - dec.val) with
  | none =>
    rw [hko] at hk; apply hk; simp [UScalarTy.numBits]; omega
  | some k =>
    rw [hko] at hok hk
    obtain ⟨hkv, _⟩ := hk
    simp only [Result.ofOption, bind_ok, core.num.I128.checked_pow,
      show (10#i128 : Std.I128).val = 10 by simp] at hok
    have hxv : (10 : Int) ^ k.val = 10 ^ (27 - dec.val) := by rw [hkv]
    generalize hx : (10 : Int) ^ k.val = x at hok hxv
    have hp := IScalar.tryMkOpt_eq .I128 x
    cases hpo : IScalar.tryMkOpt .I128 x with
    | none =>
      rw [hpo] at hp; apply hp
      simp only [IScalar.inBounds, IScalarTy.numBits]; rw [hxv]
      have hlt : (10 : Int) ^ 27 < 2 ^ 127 := by norm_num
      have hpos := pow_pos (show (0 : Int) < 10 by norm_num) (27 - dec.val)
      have hpow : (10 : Int) ^ (27 - dec.val) ≤ 10 ^ 27 :=
        pow_le_pow_right₀ (by norm_num) (by omega)
      norm_num; constructor <;> linarith
    | some f =>
      rw [hpo] at hok hp
      obtain ⟨hfv, _⟩ := hp
      rw [hxv] at hfv
      simp only [bind_ok, core.option.Option.and_then,
        math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once] at hok
      rw [show I128.checked_mul amount f = core.num.checked_mul_IScalar amount f from rfl] at hok
      have hm := core.num.checked_mul_IScalar_bv_spec amount f
      cases hmo : core.num.checked_mul_IScalar amount f with
      | none =>
        rw [hmo] at hok
        simp only [core.option.Option.unwrap_or_else,
          math.fp_core.rescale.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once,
          bind_fail] at hok
        exact fail_not_ok hok
      | some prod =>
        rw [hmo] at hm
        obtain ⟨_, _, hprod, _⟩ := hm
        have hlo := prod.hmin
        have hhi := prod.hmax
        rw [hprod, hfv] at hlo hhi
        simp only [IScalarTy.numBits] at hlo hhi
        omega

theorem ray_from_asset_i128_min_fails (env : Unit) (dec : Std.U32) (hdec : dec.val < 27) :
    ∀ r, math.fp.Ray.from_asset env core.num.I128.MIN dec ≠ ok r := by
  refine ray_from_asset_out_of_range_fails env core.num.I128.MIN dec hdec (Or.inl ?_)
  have hmin : (core.num.I128.MIN).val = -2^127 := by decide
  have h10 : (10 : Int) ≤ 10 ^ (27 - dec.val) := by
    have hpow : (10 : Int) ^ 1 ≤ 10 ^ (27 - dec.val) :=
      pow_le_pow_right₀ (by norm_num) (by omega)
    simpa using hpow
  rw [hmin]
  nlinarith

theorem calculate_scaled_supply_zero_index_fails (env : Unit) (amount : Std.I128) (dec : Std.U32) :
    ∀ s, rates.scaling.calculate_scaled_supply env amount dec 0#i128 ≠ ok s := by
  intro s hok
  unfold rates.scaling.calculate_scaled_supply at hok
  obtain ⟨r, _, hdiv⟩ := bind_eq_ok_elim hok
  unfold math.fp.Ray.div_floor at hdiv
  rw [mul_div_floor_zero_div_fails env r constants.production.shared.RAY, bind_fail] at hdiv
  exact fail_not_ok hdiv

theorem calculate_scaled_supply_i128_min_fails (env : Unit) (dec : Std.U32)
    (index : math.fp.Ray) (hdec : dec.val < 27) :
    ∀ s, rates.scaling.calculate_scaled_supply env core.num.I128.MIN dec index ≠ ok s := by
  intro s hok
  unfold rates.scaling.calculate_scaled_supply at hok
  obtain ⟨r, hr, _⟩ := bind_eq_ok_elim hok
  exact ray_from_asset_i128_min_fails env dec hdec r hr

theorem calculate_scaled_borrow_zero_index_fails (env : Unit) (amount : Std.I128) (dec : Std.U32) :
    ∀ s, rates.scaling.calculate_scaled_borrow env amount dec 0#i128 ≠ ok s := by
  intro s hok
  unfold rates.scaling.calculate_scaled_borrow at hok
  obtain ⟨r, _, hdiv⟩ := bind_eq_ok_elim hok
  unfold math.fp.Ray.div_ceil at hdiv
  rw [mul_div_ceil_zero_div_fails env r constants.production.shared.RAY, bind_fail] at hdiv
  exact fail_not_ok hdiv

theorem calculate_scaled_borrow_i128_min_fails (env : Unit) (dec : Std.U32)
    (index : math.fp.Ray) (hdec : dec.val < 27) :
    ∀ s, rates.scaling.calculate_scaled_borrow env core.num.I128.MIN dec index ≠ ok s := by
  intro s hok
  unfold rates.scaling.calculate_scaled_borrow at hok
  obtain ⟨r, hr, _⟩ := bind_eq_ok_elim hok
  exact ray_from_asset_i128_min_fails env dec hdec r hr

theorem unscale_supply_negative_fails (env : Unit)
    (scaled index : math.fp.Ray) (dec : Std.U32)
    (hbad : scaled.val < 0 ∨ index.val < 0) :
    ∀ a, rates.scaling.unscale_supply env scaled index dec ≠ ok a := by
  intro a hok
  unfold rates.scaling.unscale_supply rates.scaling.scaled_to_original math.fp.Ray.mul at hok
  obtain ⟨r, hr, _⟩ := bind_eq_ok_elim hok
  obtain ⟨i, hi, _⟩ := bind_eq_ok_elim hr
  rw [mul_div_half_up_negative_or_nonpos_fails env scaled index _ (by omega)] at hi
  exact fail_not_ok hi

theorem position_value_negative_fails (env : Unit)
    (scaled index : math.fp.Ray) (price : math.fp.Wad)
    (hbad : scaled.val < 0 ∨ index.val < 0) :
    ∀ w, rates.value.position_value env scaled index price ≠ ok w := by
  intro w hok
  unfold rates.value.position_value math.fp.Ray.mul at hok
  obtain ⟨r, hr, _⟩ := bind_eq_ok_elim hok
  obtain ⟨i, hi, _⟩ := bind_eq_ok_elim hr
  rw [mul_div_half_up_negative_or_nonpos_fails env scaled index _ (by omega)] at hi
  exact fail_not_ok hi

theorem position_value_negative_price_fails (env : Unit)
    (scaled index : math.fp.Ray) (price : math.fp.Wad)
    (hs : 0 ≤ scaled.val) (hi : 0 ≤ index.val)
    (hfit : ∃ q : Int, IsHalfUp (scaled.val * index.val) (10^27) q ∧ q < 2^127)
    (hp : price.val < 0) :
    ∀ w, rates.value.position_value env scaled index price ≠ ok w := by
  intro w hok
  obtain ⟨q, hq, hlt⟩ := hfit
  unfold rates.value.position_value math.fp.Ray.mul at hok
  obtain ⟨v, hv, _⟩ := spec_imp_eq_ok (mul_div_half_up_spec env scaled index
    constants.production.shared.RAY hs hi (by rw [ray_val]; norm_num)
    ⟨q, by rw [ray_val]; exact hq, hlt⟩)
  rw [hv, bind_ok] at hok
  simp only [bind_ok] at hok
  obtain ⟨aw, haw, hwad⟩ := bind_eq_ok_elim hok
  unfold math.fp.Wad.mul at hwad
  obtain ⟨p, hmul, _⟩ := bind_eq_ok_elim hwad
  rw [mul_div_half_up_negative_or_nonpos_fails env aw price constants.production.shared.WAD
    (Or.inr (Or.inl hp))] at hmul
  exact fail_not_ok hmul

theorem utilization_negative_fails (env : Unit) (borrowed supplied : math.fp.Ray)
    (hsup : supplied.val ≠ 0) (hbad : borrowed.val < 0 ∨ supplied.val < 0) :
    rates.curve.utilization env borrowed supplied = .fail .assertionFailure := by
  unfold rates.curve.utilization
  simp only [ray_eq_eq, ray_lt_eq, ray_zero_val_hu, bind_ok]
  have hne : decide (supplied.val = 0) = false := decide_eq_false hsup
  rw [hne]
  simp only [Bool.false_eq_true, ↓reduceIte]
  rcases hbad with hb | hs
  · rw [decide_eq_true hb]
    simp [massert]
  · by_cases hb : borrowed.val < 0
    · rw [decide_eq_true hb]; simp [massert]
    · rw [decide_eq_false hb, decide_eq_true hs]
      simp [massert]

theorem utilization_host_bounds (env : Unit) (borrowed supplied : math.fp.Ray)
    (hb : 0 ≤ borrowed.val) (hs : 0 ≤ supplied.val) :
    ∃ u, rates.curve.utilization env borrowed supplied = ok u ∧ 0 ≤ u.val ∧ u.val ≤ 10^27 := by
  obtain ⟨u, hu, h0, h1, _⟩ := spec_imp_eq_ok (utilization_spec env borrowed supplied hb hs)
  exact ⟨u, hu, h0, h1⟩

theorem calculate_annual_borrow_rate_negative_u_fails (env : Unit) (u : math.fp.Ray)
    (p : types.MarketParams) (hp : ValidRateModel p) (hu : u.val < 0) :
    ∀ r, rates.curve.calculate_annual_borrow_rate env u p ≠ ok r := by
  intro r hok
  unfold rates.curve.calculate_annual_borrow_rate at hok
  have hmid := hp.mid_pos
  rw [ray_gt_eq, ray_one_val, decide_eq_false (by omega)] at hok
  simp only [bind_ok, Bool.false_eq_true, ↓reduceIte] at hok
  rw [ray_lt_eq, decide_eq_true (by omega)] at hok
  simp only [bind_ok, ↓reduceIte] at hok
  obtain ⟨ar, har, _⟩ := bind_eq_ok_elim hok
  obtain ⟨c, hc, _⟩ := bind_eq_ok_elim har
  unfold rates.curve.slope_contribution math.fp.Ray.mul_ray_ratio at hc
  obtain ⟨m, hm, _⟩ := bind_eq_ok_elim hc
  rw [mul_div_half_up_negative_or_nonpos_fails env p.slope1 u p.mid_utilization
    (Or.inr (Or.inl hu))] at hm
  exact fail_not_ok hm

theorem calculate_borrow_rate_host_bounds (env : Unit) (u : math.fp.Ray) (p : types.MarketParams)
    (hu : 0 ≤ u.val) (hp : ValidRateModel p) :
    ∃ r, rates.curve.calculate_borrow_rate env u p = ok r ∧
      0 ≤ r.val ∧ r.val ≤ p.max_borrow_rate.val := by
  obtain ⟨r, hr, a, _, hbase, hmax, hHU⟩ :=
    spec_imp_eq_ok (calculate_borrow_rate_spec env u p hu hp)
  have ha0 : 0 ≤ a := le_trans hp.base_nonneg hbase
  have hpmax0 : 0 ≤ p.max_borrow_rate.val := le_trans hp.base_nonneg (le_of_lt hp.base_lt_max)
  unfold IsHalfUp at hHU
  refine ⟨r, hr, by omega, by omega⟩

theorem update_borrow_index_negative_fails (env : Unit)
    (old_index interest_factor : math.fp.Ray)
    (hbad : old_index.val < 0 ∨ interest_factor.val < 0) :
    rates.index.update_borrow_index env old_index interest_factor = .fail .assertionFailure := by
  unfold rates.index.update_borrow_index math.fp.Ray.mul
  rw [mul_div_half_up_negative_or_nonpos_fails env old_index interest_factor _ (by omega)]
  simp only [bind_fail]

theorem update_borrow_index_extreme_overflow_aborts (env : Unit)
    (old_index interest_factor : math.fp.Ray)
    (hover : ¬ ∃ q : Int, IsHalfUp (old_index.val * interest_factor.val) (10^27) q ∧ q < 2^127) :
    ¬ (rates.index.update_borrow_index env old_index interest_factor ⦃ _ => True ⦄) := by
  intro hret
  obtain ⟨n, hn, _⟩ := spec_imp_eq_ok hret
  unfold rates.index.update_borrow_index math.fp.Ray.mul at hn
  obtain ⟨ni, hni, _⟩ := bind_eq_ok_elim hn
  obtain ⟨m, hm, _⟩ := bind_eq_ok_elim hni
  apply hover
  have hspec : math.fp_core.mul_div_half_up env old_index interest_factor
      constants.production.shared.RAY ⦃ _ => True ⦄ := by
    rw [hm]; simp
  obtain ⟨_, _, _, q, hq, hlt⟩ := (mul_div_half_up_returns_iff env _ _ _).mp hspec
  rw [ray_val] at hq
  exact ⟨q, hq, hlt⟩


end SorobanBridge.RatesHost

#assert_module_standard_axioms
