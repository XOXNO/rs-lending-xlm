import SorobanLeanAeneas.HostBridge
import SorobanLeanAeneas.Tactics
import RatesAeneas.FunsExternal
import RatesAeneas
import Audit

/-! # RatesAeneas ↔ SorobanLean Host Arithmetic Correspondence -/

namespace SorobanBridge.RatesHost

open Aeneas Aeneas.Std Result
open SorobanLean.Host
open SorobanLeanAeneas.Tactics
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

private theorem checked_overflow {v : Int}
    (ho : v < SorobanLeanAeneas.HostBridge.I256.MIN ∨ SorobanLeanAeneas.HostBridge.I256.MAX < v) :
    SorobanLeanAeneas.HostBridge.I256.checked v = .fail .integerOverflow := by
  unfold SorobanLeanAeneas.HostBridge.I256.checked; split_ifs <;> [omega; rfl]

theorem i256_div_zero_fails (a : Int) :
    I256.div a 0 = .fail .divisionByZero := by simp [I256.div, SorobanLeanAeneas.SdkModels.I256.div]

theorem i256_rem_euclid_zero_fails (a : Int) :
    I256.rem_euclid a 0 = .fail .divisionByZero := by simp [I256.rem_euclid, SorobanLeanAeneas.SdkModels.I256.rem_euclid]

theorem i256_div_min_neg_one_fails :
    I256.div SorobanLeanAeneas.HostBridge.I256.MIN (-1) = .fail .integerOverflow := by
  show (if (-1 : Int) = 0 then fail .divisionByZero
    else SorobanLeanAeneas.HostBridge.I256.checked (SorobanLeanAeneas.HostBridge.I256.MIN.tdiv (-1))) =
    .fail .integerOverflow
  rw [ite_eq_right (by decide)]
  exact checked_overflow (.inr (by
    unfold SorobanLeanAeneas.HostBridge.I256.MIN SorobanLeanAeneas.HostBridge.I256.MAX
      SorobanLeanAeneas.I256.MIN SorobanLeanAeneas.I256.MAX Math.minI256 Math.maxI256Exclusive
    norm_num))

theorem i256_mul_overflow_fails (a b : Int)
    (ho : a * b < SorobanLeanAeneas.HostBridge.I256.MIN ∨
      SorobanLeanAeneas.HostBridge.I256.MAX < a * b) :
    I256.mul a b = .fail .integerOverflow := checked_overflow ho

theorem i256_add_overflow_fails (a b : Int)
    (ho : a + b < SorobanLeanAeneas.HostBridge.I256.MIN ∨
      SorobanLeanAeneas.HostBridge.I256.MAX < a + b) :
    I256.add a b = .fail .integerOverflow := checked_overflow ho

theorem i256_sub_overflow_fails (a b : Int)
    (ho : a - b < SorobanLeanAeneas.HostBridge.I256.MIN ∨
      SorobanLeanAeneas.HostBridge.I256.MAX < a - b) :
    I256.sub a b = .fail .integerOverflow := checked_overflow ho

theorem i256_to_i128_out_of_range_none (v : Int) (ho : v < -2^127 ∨ 2^127 ≤ v) :
    I256.to_i128 v = ok none := by
  rw [to_i128_eq_bridge]
  simp only [SorobanLeanAeneas.HostBridge.I256.to_i128, IScalar.tryMkOpt]
  split_ifs with h <;> [ (simp [IScalarTy.numBits] at h; omega); rfl ]

theorem i256_from_i128_min_eq_host (env : Unit) :
    I256.from_i128 env core.num.I128.MIN = ok (-2^127) :=
  congrArg ok (by decide)

/-! ## Host-Corresponding Half-Up, Scaling, and Rate-Curve Fail-Closed Checks -/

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
    have hT := isHalfUp_tdiv (x.val * y.val) d.val (Int.mul_nonneg hx hy) hd
    have h2 : Int.tdiv d.val 2 = d.val / 2 := Int.tdiv_eq_ediv_of_nonneg (by omega)
    rw [h2, Int.tdiv_eq_ediv_of_nonneg (by have := Int.mul_nonneg hx hy; omega)] at hT
    rwa [hVal]
  refine ⟨hw, hArith, hVal, fun hfit => ?_, fun hover hret => ?_⟩
  · obtain ⟨q, hq, hqHU⟩ := spec_imp_eq_ok
      (mul_div_half_up_spec env x y d hx hy hd ⟨hw.toInt, hHU, hfit⟩)
    exact ⟨q, hq, IsHalfUp.unique hd hqHU hHU⟩
  · obtain ⟨_, _, _, qf, hqf, hqfLt⟩ := (mul_div_half_up_returns_iff env x y d).mp hret
    have := IsHalfUp.unique hd hqf hHU; omega

theorem try_mul_div_half_up_negative_or_nonpos_none (env : Unit) (x y d : Std.I128)
    (hbad : x.val < 0 ∨ y.val < 0 ∨ d.val ≤ 0) :
    math.fp_core.try_mul_div_half_up env x y d = ok none := by
  unfold math.fp_core.try_mul_div_half_up
  split_ifs <;> (simp_all [IScalar.lt_equiv, IScalar.le_equiv]; try omega)

theorem mul_div_half_up_negative_or_nonpos_fails (env : Unit) (x y d : Std.I128)
    (hbad : x.val < 0 ∨ y.val < 0 ∨ d.val ≤ 0) :
    math.fp_core.mul_div_half_up env x y d = .fail .assertionFailure := by
  unfold math.fp_core.mul_div_half_up math.fp_core.require_nonzero_divisor
  by_cases hd0 : d = 0#i128
  · simp [massert, hd0]
  · simp only [massert, hd0, not_false_eq_true, ↓reduceIte, bind_ok]
    split_ifs <;> (simp_all [IScalar.lt_equiv, IScalar.le_equiv]; try omega)

theorem mul_div_half_up_min_fails (env : Unit) (y d : Std.I128) :
    math.fp_core.mul_div_half_up env core.num.I128.MIN y d = .fail .assertionFailure :=
  mul_div_half_up_negative_or_nonpos_fails env core.num.I128.MIN y d (.inl (by decide))

theorem mul_div_half_up_max_sq_aborts (env : Unit) :
    ¬ (math.fp_core.mul_div_half_up env core.num.I128.MAX core.num.I128.MAX 1#i128 ⦃ _ => True ⦄) := by
  intro hret
  obtain ⟨_, _, _, q, hq, _⟩ := (mul_div_half_up_returns_iff env _ _ _).mp hret
  unfold IsHalfUp at hq
  rw [(by decide : (core.num.I128.MAX).val = 2^127 - 1), (by decide : (1#i128 : Std.I128).val = 1)] at hq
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
  unfold math.fp.Ray.from_asset math.fp_core.rescale_half_up at hok
  have h27 : constants.production.shared.RAY_DECIMALS.val = 27 := by
    unfold constants.production.shared.RAY_DECIMALS; simp
  rw [rescale_up_overflow _ env amount dec _ () (by omega) (.inr (by rw [h27]; omega)), bind_fail] at hok
  exact fail_not_ok hok

theorem ray_from_asset_i128_min_fails (env : Unit) (dec : Std.U32) (hdec : dec.val < 27) :
    ∀ r, math.fp.Ray.from_asset env core.num.I128.MIN dec ≠ ok r := by
  refine ray_from_asset_out_of_range_fails env core.num.I128.MIN dec hdec (.inl ?_)
  have h10 : (10 : Int) ^ 1 ≤ 10 ^ (27 - dec.val) := pow_le_pow_right₀ (by norm_num) (by omega)
  rw [(by decide : (core.num.I128.MIN).val = -2^127)]; nlinarith

theorem calculate_scaled_supply_zero_index_fails (env : Unit) (amount : Std.I128) (dec : Std.U32) :
    ∀ s, rates.scaling.calculate_scaled_supply env amount dec 0#i128 ≠ ok s := by
  intro s hok
  unfold rates.scaling.calculate_scaled_supply math.fp.Ray.div_floor at hok
  aeneas_unwrap
  simp_all [mul_div_floor_zero_div_fails]

theorem calculate_scaled_supply_i128_min_fails (env : Unit) (dec : Std.U32)
    (index : math.fp.Ray) (hdec : dec.val < 27) :
    ∀ s, rates.scaling.calculate_scaled_supply env core.num.I128.MIN dec index ≠ ok s := by
  intro s hok
  unfold rates.scaling.calculate_scaled_supply at hok
  aeneas_unwrap
  exact ray_from_asset_i128_min_fails env dec hdec _ ‹_›

theorem calculate_scaled_borrow_zero_index_fails (env : Unit) (amount : Std.I128) (dec : Std.U32) :
    ∀ s, rates.scaling.calculate_scaled_borrow env amount dec 0#i128 ≠ ok s := by
  intro s hok
  unfold rates.scaling.calculate_scaled_borrow math.fp.Ray.div_ceil at hok
  aeneas_unwrap
  simp_all [mul_div_ceil_zero_div_fails]

theorem calculate_scaled_borrow_i128_min_fails (env : Unit) (dec : Std.U32)
    (index : math.fp.Ray) (hdec : dec.val < 27) :
    ∀ s, rates.scaling.calculate_scaled_borrow env core.num.I128.MIN dec index ≠ ok s := by
  intro s hok
  unfold rates.scaling.calculate_scaled_borrow at hok
  aeneas_unwrap
  exact ray_from_asset_i128_min_fails env dec hdec _ ‹_›

theorem unscale_supply_negative_fails (env : Unit)
    (scaled index : math.fp.Ray) (dec : Std.U32)
    (hbad : scaled.val < 0 ∨ index.val < 0) :
    ∀ a, rates.scaling.unscale_supply env scaled index dec ≠ ok a := by
  intro a
  unfold rates.scaling.unscale_supply rates.scaling.scaled_to_original math.fp.Ray.mul
  rw [mul_div_half_up_negative_or_nonpos_fails env scaled index _ (by omega)]
  simp

theorem position_value_negative_fails (env : Unit)
    (scaled index : math.fp.Ray) (price : math.fp.Wad)
    (hbad : scaled.val < 0 ∨ index.val < 0) :
    ∀ w, rates.value.position_value env scaled index price ≠ ok w := by
  intro w
  unfold rates.value.position_value math.fp.Ray.mul
  rw [mul_div_half_up_negative_or_nonpos_fails env scaled index _ (by omega)]
  simp

theorem position_value_negative_price_fails (env : Unit)
    (scaled index : math.fp.Ray) (price : math.fp.Wad)
    (hs : 0 ≤ scaled.val) (hi : 0 ≤ index.val)
    (hfit : ∃ q : Int, IsHalfUp (scaled.val * index.val) (10^27) q ∧ q < 2^127)
    (hp : price.val < 0) :
    ∀ w, rates.value.position_value env scaled index price ≠ ok w := by
  intro w hok
  obtain ⟨q, hq, hlt⟩ := hfit
  unfold rates.value.position_value math.fp.Ray.mul math.fp.Wad.mul at hok
  obtain ⟨v, hv, _⟩ := spec_imp_eq_ok (mul_div_half_up_spec env scaled index
    constants.production.shared.RAY hs hi (by rw [ray_val]; norm_num)
    ⟨q, by rw [ray_val]; exact hq, hlt⟩)
  rw [hv, bind_ok] at hok; simp only [bind_ok] at hok
  aeneas_unwrap
  simp_all [mul_div_half_up_negative_or_nonpos_fails env _ price _ (.inr (.inl hp))]

theorem utilization_negative_fails (env : Unit) (borrowed supplied : math.fp.Ray)
    (hsup : supplied.val ≠ 0) (hbad : borrowed.val < 0 ∨ supplied.val < 0) :
    rates.curve.utilization env borrowed supplied = .fail .assertionFailure := by
  unfold rates.curve.utilization
  simp only [ray_eq_eq, ray_lt_eq, ray_zero_val_hu, bind_ok, decide_eq_false hsup,
    Bool.false_eq_true, ↓reduceIte, massert]
  split_ifs <;> (simp_all; try omega)

theorem utilization_host_bounds (env : Unit) (borrowed supplied : math.fp.Ray)
    (hb : 0 ≤ borrowed.val) (hs : 0 ≤ supplied.val) :
    ∃ u, rates.curve.utilization env borrowed supplied = ok u ∧ 0 ≤ u.val ∧ u.val ≤ 10^27 := by
  obtain ⟨u, hu, h0, h1, _⟩ := spec_imp_eq_ok (utilization_spec env borrowed supplied hb hs)
  exact ⟨u, hu, h0, h1⟩

theorem calculate_annual_borrow_rate_negative_u_fails (env : Unit) (u : math.fp.Ray)
    (p : types.MarketParams) (hp : ValidRateModel p) (hu : u.val < 0) :
    ∀ r, rates.curve.calculate_annual_borrow_rate env u p ≠ ok r := by
  intro r
  unfold rates.curve.calculate_annual_borrow_rate rates.curve.slope_contribution
    math.fp.Ray.mul_ray_ratio
  have := hp.mid_pos
  rw [ray_gt_eq, ray_one_val, decide_eq_false (by omega)]
  simp only [bind_ok, Bool.false_eq_true, ↓reduceIte]
  rw [ray_lt_eq, decide_eq_true (by omega)]
  simp [mul_div_half_up_negative_or_nonpos_fails env p.slope1 u p.mid_utilization (.inr (.inl hu))]

theorem calculate_borrow_rate_host_bounds (env : Unit) (u : math.fp.Ray) (p : types.MarketParams)
    (hu : 0 ≤ u.val) (hp : ValidRateModel p) :
    ∃ r, rates.curve.calculate_borrow_rate env u p = ok r ∧
      0 ≤ r.val ∧ r.val ≤ p.max_borrow_rate.val := by
  obtain ⟨r, hr, a, _, hbase, hmax, hHU⟩ :=
    spec_imp_eq_ok (calculate_borrow_rate_spec env u p hu hp)
  have := le_trans hp.base_nonneg hbase
  have := le_trans hp.base_nonneg (le_of_lt hp.base_lt_max)
  unfold IsHalfUp at hHU
  exact ⟨r, hr, by omega, by omega⟩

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
  aeneas_unwrap
  obtain ⟨_, _, _, q, hq, hlt⟩ := (mul_div_half_up_returns_iff env old_index interest_factor
    constants.production.shared.RAY).mp (by simp_all)
  exact hover ⟨q, by rwa [ray_val] at hq, hlt⟩

end SorobanBridge.RatesHost

#assert_module_standard_axioms
