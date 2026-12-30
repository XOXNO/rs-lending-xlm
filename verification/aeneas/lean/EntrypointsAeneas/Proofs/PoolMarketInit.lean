/- Formal security proofs against Aeneas-extracted `contracts/pool/src/ops/{market.rs, flash.rs}`
   and `common/src/types/pool.rs`. -/
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.ControllerStrategies
import EntrypointsAeneas.Proofs.PoolFlashMarket

open Aeneas Aeneas.Std Result
open SorobanLeanAeneas SorobanLeanAeneas.Tactics
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge EntrypointsAeneas.Proofs.ControllerStrategies
open EntrypointsAeneas.Proofs.PoolFlashMarket

namespace EntrypointsAeneas.Proofs.PoolMarketInit

/-! ## 1. Rate-Curve Convexity (`steepness_does_not_fall`) & Full Param Bounds -/

private theorem quotient_nonneg_of_nonneg (x y d : Std.I128)
    (hx : 0 ≤ x.val) (hy : 0 ≤ y.val) (hd : 0 < d.val) :
    common.math.fp_core.quotient_is_nonnegative x y d = ok true ∧
    common.math.fp_core.quotient_is_negative x y d = ok false := by
  have hneg : common.math.fp_core.quotient_is_negative x y d = ok false := by
    unfold common.math.fp_core.quotient_is_negative
    by_cases hx0 : x = 0#i128
    · simp [hx0]
    · by_cases hy0 : y = 0#i128
      · simp [hx0, hy0]
      · have hnx : ¬ (x < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
        have hny : ¬ (y < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
        have hnd : ¬ (d < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
        simp [hx0, hy0, hnx, hny, hnd]
  exact ⟨by simp [common.math.fp_core.quotient_is_nonnegative, hneg], hneg⟩

private theorem ray_le_true_iff (a b : Std.I128) :
    core.cmp.PartialOrd.le.trait_default common.math.fp.Ray.Insts.CoreCmpPartialOrdRay a b = ok true ↔
      a.val ≤ b.val := by
  unfold core.cmp.PartialOrd.le.trait_default common.math.fp.Ray.Insts.CoreCmpPartialOrdRay
    core.cmp.PartialOrd.le.default core.cmp.PartialOrd.le_body
    common.math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp
    common.math.fp.Ray.Insts.CoreCmpOrd.cmp core.cmp.impls.OrdI128.cmp
  simp only [bind_ok]
  cases hcmp : compare a.val b.val <;> simp
  · exact le_of_lt ((compare_lt_iff_lt ..).mp hcmp)
  · exact le_of_eq ((compare_eq_iff_eq ..).mp hcmp)
  · have := (compare_gt_iff_gt ..).mp hcmp; omega

private theorem mul_div_floor_saturating_nonneg (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (x y d res : Std.I128) (hx : 0 ≤ x.val) (hy : 0 ≤ y.val) (hd : 0 < d.val)
    (h : common.math.fp_core.mul_div_floor_saturating env x y d = ok res) :
    0 ≤ res.val ∧ res.val = min ((x.val * y.val) / d.val) core.num.I128.MAX.val := by
  have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
  unfold common.math.fp_core.mul_div_floor_saturating at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  simp only [lift, bind_ok] at h
  rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl] at h
  cases hc : core.num.checked_mul_IScalar x y with
  | some prod =>
    have hmulSpec := I128.checked_mul_bv_spec x y; rw [hc] at hmulSpec
    have hprodVal : prod.val = x.val * y.val := hmulSpec.2.2.1
    have hprodNN : 0 ≤ prod.val := by rw [hprodVal]; exact mul_nonneg hx hy
    have hqRes : ∃ q : Std.I128,
        common.math.fp_core.div_floor_i128 prod d = ok (some q) ∧ q.val = prod.val / d.val := by
      unfold common.math.fp_core.div_floor_i128
      have hdivSpec := I128.checked_div_bv_spec prod d
      have hdne : d.val ≠ 0 := by omega
      have hminI := I128.min_eq; have hprodBd := i128_bounds prod
      rw [show I128.checked_div prod d = core.num.checked_div_IScalar prod d from rfl]
      cases hcd : core.num.checked_div_IScalar prod d with
      | none => rw [hcd] at hdivSpec; rcases hdivSpec with h0 | ⟨_, _⟩ <;> omega
      | some q =>
        rw [hcd] at hdivSpec
        have hqEq : q.val = prod.val / d.val := by
          rw [hdivSpec.2.2.1, Int.tdiv_eq_ediv_of_nonneg hprodNN]
        have hp : ¬ (prod < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
        have hdn : ¬ (d < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
        obtain ⟨rem, hremEq, _⟩ := spec_imp_eq_ok (I128.rem_bv_spec prod hdne)
        simp only [core.option.Option.Insts.CoreOpsTry_traitTry.branch, lift, hremEq, bind_ok]
        exact ⟨q, by by_cases hrz : rem != 0#i128 <;> simp [hrz, hp, hdn], hqEq⟩
    obtain ⟨q, hqEq, hqVal⟩ := hqRes
    rw [hc] at h
    simp only [core.option.Option.and_then,
      common.math.fp_core.mul_div_floor_saturating.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once,
      hqEq, bind_ok, ok.injEq] at h
    subst h
    have hqbd := i128_bounds q
    have hqnn : 0 ≤ q.val := by rw [hqVal, hprodVal]; exact Int.ediv_nonneg (mul_nonneg hx hy) (by omega)
    exact ⟨hqnn, by rw [min_eq_left (by rw [← hprodVal, ← hqVal]; omega), hqVal, hprodVal]⟩
  | none =>
    obtain ⟨hnonneg, hneg⟩ := quotient_nonneg_of_nonneg x y d hx hy hd
    rw [hc] at h
    simp only [core.option.Option.and_then, common.math.fp_core.to_i256_operands,
      SdkModels.I256.from_i128, hnonneg, bind_ok] at h
    obtain ⟨p256, hp256, h⟩ := bind_eq_ok h
    obtain ⟨q256, hq256, h⟩ := bind_eq_ok h
    have hpv := ((SdkModels.I256.mul_ok_iff _ _ p256).mp hp256).2
    unfold common.math.fp_core.div_floor_i256 at hq256
    simp only [↓reduceIte] at hq256
    have hqv := ((SdkModels.I256.div_ok_iff _ _ q256).mp hq256).2.2
    simp only [SdkModels.I256.to_i128, hneg, Bool.false_eq_true, ↓reduceIte, bind_ok, ok.injEq] at h
    subst h
    have hnumNN : 0 ≤ x.val * y.val := mul_nonneg hx hy
    have hqEq : (q256 : Int) = (x.val * y.val) / d.val := by rw [hqv, hpv, Int.tdiv_eq_ediv_of_nonneg hnumNN]
    have hqNN : (0 : Int) ≤ (q256 : Int) := by rw [hqEq]; exact Int.ediv_nonneg hnumNN (by omega)
    have hspec := IScalar.tryMkOpt_eq IScalarTy.I128 q256
    cases hopt : IScalar.tryMkOpt IScalarTy.I128 q256 with
    | some z =>
      rw [hopt] at hspec; simp only [core.option.Option.unwrap_or]
      have hzv : z.val = (q256 : Int) := hspec.1
      have := i128_bounds z
      exact ⟨by omega, by rw [hzv, ← hqEq, min_eq_left (by omega)]⟩
    | none =>
      rw [hopt] at hspec; simp only [IScalar.inBounds] at hspec
      rw [show IScalarTy.I128.numBits = 128 from rfl] at hspec
      simp only [core.option.Option.unwrap_or, hmax, ← hqEq]
      exact ⟨by decide, (min_eq_right (by omega)).symm⟩

theorem steepness_does_not_fall_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (rise width next_rise next_width : Std.I128)
    (_hr : 0 ≤ rise.val) (hnr : 0 ≤ next_rise.val)
    (hw : 0 < width.val) (hnw : 0 < next_width.val)
    (_hrmax : rise.val < core.num.I128.MAX.val)
    (h : common.types.pool.steepness_does_not_fall env rise width next_rise next_width = ok true) :
    rise.val * next_width.val ≤ next_rise.val * width.val := by
  unfold common.types.pool.steepness_does_not_fall common.math.fp.Ray.from
    common.math.fp.Ray.mul_ray_ratio_floor_saturating at h
  simp only [core.convert.IntoFrom.into, core.convert.FromSame.from, bind_ok] at h
  obtain ⟨q, hq, hle⟩ := bind_eq_ok h
  obtain ⟨q0, hq0, hq1⟩ := bind_eq_ok hq; cases unwrap_ok_inj hq1
  have ⟨_, hqVal⟩ := mul_div_floor_saturating_nonneg env next_rise width next_width q hnr (by omega) hnw hq0
  have hle' : rise.val ≤ q.val := (ray_le_true_iff rise q).mp hle
  exact (Int.le_ediv_iff_mul_le hnw).mp (le_trans (by rw [← hqVal]; exact hle') (min_le_left _ _))

theorem interest_rate_model_verify_full_bounds
    (m : common.types.pool.InterestRateModel) (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (h : common.types.pool.InterestRateModel.verify m env = ok ()) :
    0 ≤ m.base_borrow_rate.val ∧
    0 ≤ m.slope1.val ∧ 0 ≤ m.slope2.val ∧ 0 ≤ m.slope3.val ∧
    m.slope1.val ≤ m.max_borrow_rate.val ∧
    m.slope2.val ≤ m.max_borrow_rate.val ∧
    m.slope3.val ≤ m.max_borrow_rate.val ∧
    m.base_borrow_rate.val < m.max_borrow_rate.val ∧
    m.max_borrow_rate.val ≤ 2 * (10 : Int) ^ 27 ∧
    m.base_borrow_rate.val + m.slope1.val + m.slope2.val + m.slope3.val ≤ m.max_borrow_rate.val ∧
    0 < m.mid_utilization.val ∧
    m.mid_utilization.val < m.optimal_utilization.val ∧
    m.optimal_utilization.val < (10 : Int) ^ 27 ∧
    m.optimal_utilization.val ≤ m.max_utilization.val ∧
    m.max_utilization.val ≤ (10 : Int) ^ 27 ∧
    m.slope1.val * (m.optimal_utilization.val - m.mid_utilization.val) ≤
      m.slope2.val * m.mid_utilization.val ∧
    m.slope2.val * ((10 : Int) ^ 27 - m.optimal_utilization.val) ≤
      m.slope3.val * (m.optimal_utilization.val - m.mid_utilization.val) ∧
    m.reserve_factor.val < 10000 ∧
    m.flashloan_fee.val ≤ 500 := by
  have hb := interest_rate_model_verify_bounds m env h
  unfold common.types.pool.InterestRateModel.verify common.constants.pool.MAX_BORROW_RATE_RAY
    common.constants.shared.RAY at h
  iterate 4 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, h5, h⟩ := bind_eq_ok h; obtain ⟨_, h6, h⟩ := bind_eq_ok h; obtain ⟨_, h7, h⟩ := bind_eq_ok h
  iterate 12 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨optW, hoptW, h⟩ := bind_eq_ok h; obtain ⟨topW, htopW, h⟩ := bind_eq_ok h
  obtain ⟨b1, hb1, h⟩ := bind_eq_ok h; obtain ⟨_, hm1, h⟩ := bind_eq_ok h
  obtain ⟨b2, hb2, h⟩ := bind_eq_ok h; obtain ⟨_, hm2, _⟩ := bind_eq_ok h
  have h5' : m.slope1.val ≤ m.max_borrow_rate.val := by
    have := massert_eq_ok h5; change ¬ (m.max_borrow_rate < m.slope1) at this; rw [IScalar.lt_equiv] at this; omega
  have h6' : m.slope2.val ≤ m.max_borrow_rate.val := by
    have := massert_eq_ok h6; change ¬ (m.max_borrow_rate < m.slope2) at this; rw [IScalar.lt_equiv] at this; omega
  have h7' : m.slope3.val ≤ m.max_borrow_rate.val := by
    have := massert_eq_ok h7; change ¬ (m.max_borrow_rate < m.slope3) at this; rw [IScalar.lt_equiv] at this; omega
  have hoptWVal := i128_sub_eq_ok hoptW; have htopWVal := i128_sub_eq_ok htopW
  have hrayVal : (1000000000000000000000000000#i128 : Std.I128).val = (10 : Int) ^ 27 := by decide
  have hmaxI128 : core.num.I128.MAX.val = 2^127 - 1 := by decide
  cases massert_eq_ok hm1; cases massert_eq_ok hm2
  have hconv1 := steepness_does_not_fall_spec env m.slope1 m.mid_utilization m.slope2 optW
    hb.2.1 hb.2.2.1 hb.2.2.2.2.2.2.2.1 (by omega) (by omega) hb1
  have hconv2 := steepness_does_not_fall_spec env m.slope2 optW m.slope3 topW
    hb.2.2.1 hb.2.2.2.1 (by omega) (by omega) (by omega) hb2
  rw [hoptWVal] at hconv1 hconv2; rw [htopWVal, hrayVal] at hconv2
  exact ⟨hb.1, hb.2.1, hb.2.2.1, hb.2.2.2.1, h5', h6', h7',
    hb.2.2.2.2.1, hb.2.2.2.2.2.1, hb.2.2.2.2.2.2.1, hb.2.2.2.2.2.2.2.1,
    hb.2.2.2.2.2.2.2.2.1, hb.2.2.2.2.2.2.2.2.2.1, hb.2.2.2.2.2.2.2.2.2.2.1,
    hb.2.2.2.2.2.2.2.2.2.2.2.1, hconv1, hconv2,
    hb.2.2.2.2.2.2.2.2.2.2.2.2.1, hb.2.2.2.2.2.2.2.2.2.2.2.2.2⟩

theorem market_params_verify_full_bounds
    (p : common.types.pool.MarketParamsRaw) (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (h : common.types.pool.MarketParamsRaw.verify p env = ok ()) :
    p.asset_decimals.val ≤ 18 ∧
    (p.is_flashloanable = true → 3 ≤ p.asset_decimals.val) ∧
    0 ≤ p.base_borrow_rate.val ∧
    0 ≤ p.slope1.val ∧ 0 ≤ p.slope2.val ∧ 0 ≤ p.slope3.val ∧
    p.base_borrow_rate.val < p.max_borrow_rate.val ∧
    p.max_borrow_rate.val ≤ 2 * (10 : Int) ^ 27 ∧
    p.base_borrow_rate.val + p.slope1.val + p.slope2.val + p.slope3.val ≤ p.max_borrow_rate.val ∧
    0 < p.mid_utilization.val ∧
    p.mid_utilization.val < p.optimal_utilization.val ∧
    p.optimal_utilization.val < (10 : Int) ^ 27 ∧
    p.optimal_utilization.val ≤ p.max_utilization.val ∧
    p.max_utilization.val ≤ (10 : Int) ^ 27 ∧
    p.slope1.val * (p.optimal_utilization.val - p.mid_utilization.val) ≤
      p.slope2.val * p.mid_utilization.val ∧
    p.slope2.val * ((10 : Int) ^ 27 - p.optimal_utilization.val) ≤
      p.slope3.val * (p.optimal_utilization.val - p.mid_utilization.val) ∧
    p.reserve_factor.val < 10000 ∧
    p.flashloan_fee.val ≤ 500 := by
  have hb := market_params_verify_bounds p env h
  unfold common.types.pool.MarketParamsRaw.verify common.types.pool.MarketParamsRaw.rate_model_view at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, h⟩ := bind_eq_ok h; simp only [bind_ok] at h
  obtain ⟨hbase, hs1nn, hs2nn, hs3nn, _, _, _, hbm, hmaxR, hsum, hmid, hopt, hoptR, hmaxU, hmaxUR, hc1, hc2, hrf, hff⟩ :=
    interest_rate_model_verify_full_bounds _ env h
  exact ⟨hb.1, hb.2.1, hbase, hs1nn, hs2nn, hs3nn, hbm, hmaxR, hsum, hmid, hopt, hoptR, hmaxU, hmaxUR,
    hc1, hc2, hrf, hff⟩

theorem market_params_verify_rejects_excess_decimals
    (p : common.types.pool.MarketParamsRaw) (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hgt : 18 < p.asset_decimals.val) :
    common.types.pool.MarketParamsRaw.verify p env = fail .assertionFailure := by
  unfold common.types.pool.MarketParamsRaw.verify common.constants.shared.WAD_DECIMALS
  have hnot : ¬ (p.asset_decimals ≤ 18#u32) := by rw [UScalar.le_equiv]; simpa using hgt
  simp [massert, hnot]

theorem market_params_verify_rejects_low_flashloan_decimals
    (p : common.types.pool.MarketParamsRaw) (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hdec : p.asset_decimals.val ≤ 18) (hfl : p.is_flashloanable = true)
    (hlt : p.asset_decimals.val < 3) :
    common.types.pool.MarketParamsRaw.verify p env = fail .assertionFailure := by
  unfold common.types.pool.MarketParamsRaw.verify common.constants.shared.WAD_DECIMALS
    common.constants.shared.MIN_BORROWABLE_ASSET_DECIMALS
  have hle : p.asset_decimals ≤ 18#u32 := by rw [UScalar.le_equiv]; simpa using hdec
  have hnot : ¬ (3#u32 ≤ p.asset_decimals) := by rw [UScalar.le_equiv]; simpa using hlt
  simp [massert, hle, hfl, hnot]

/-! ## 2. `ops::market::create` & `ops::market::replace_rate_model` -/

structure InitialPoolInv (s : common.types.pool.PoolStateRaw) : Prop where
  nonneg_revenue : 0 ≤ s.revenue.val
  revenue_le_supplied : s.revenue.val ≤ s.supplied.val
  nonneg_borrowed : 0 ≤ s.borrowed.val
  nonneg_cash : 0 ≤ s.cash.val
  si_lo : (10 : Int) ^ 24 ≤ s.supply_index.val
  si_hi : s.supply_index.val ≤ (10 : Int) ^ 36
  bi_lo : (10 : Int) ^ 27 ≤ s.borrow_index.val
  bi_hi : s.borrow_index.val ≤ (10 : Int) ^ 36

def initialPoolState (now : Std.U64) : common.types.pool.PoolStateRaw :=
  { supplied := 0#i128, borrowed := 0#i128, revenue := 0#i128,
    borrow_index := common.constants.shared.RAY, supply_index := common.constants.shared.RAY,
    last_timestamp := now, cash := 0#i128 }

theorem initialPoolState_satisfies_PoolInv (now : Std.U64) :
    InitialPoolInv (initialPoolState now) ∧
    (initialPoolState now).supplied.val = 0 ∧
    (initialPoolState now).borrowed.val = 0 ∧
    (initialPoolState now).revenue.val = 0 ∧
    (initialPoolState now).cash.val = 0 ∧
    (initialPoolState now).supply_index.val = (10 : Int) ^ 27 ∧
    (initialPoolState now).borrow_index.val = (10 : Int) ^ 27 := by
  have hray : (common.constants.shared.RAY : Std.I128).val = (10 : Int) ^ 27 := by
    unfold common.constants.shared.RAY; decide
  refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, rfl, rfl, rfl, rfl, hray, hray⟩ <;>
    simp [initialPoolState, hray]

theorem market_create_establishes_PoolInv_and_bounds
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (hub_id : Std.U32)
    (params : common.types.pool.MarketParamsRaw)
    (h : pool_ops_aeneas.ops.market.create env hub_id params = ok ()) :
    common.types.pool.MarketParamsRaw.verify params env = ok () ∧
    pool_ops_aeneas.storage.market_exists env { hub_id, asset := params.asset_id } = ok false ∧
    (∃ ts, pool_ops_aeneas.time.now_ms env = ok ts ∧ InitialPoolInv (initialPoolState ts)) ∧
    params.asset_decimals.val ≤ 18 ∧
    (params.is_flashloanable = true → 3 ≤ params.asset_decimals.val) ∧
    params.max_borrow_rate.val ≤ 2 * (10 : Int) ^ 27 ∧
    params.reserve_factor.val < 10000 ∧
    params.flashloan_fee.val ≤ 500 := by
  have ⟨hver, huniq⟩ := market_create_enforces_verify_and_uniqueness env hub_id params h
  obtain ⟨hdec, hflDec, _, _, _, _, _, hmaxR, _, _, _, _, _, _, _, _, hrf, hff⟩ :=
    market_params_verify_full_bounds params env hver
  unfold pool_ops_aeneas.ops.market.create at h
  iterate 6 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨ts, hts, _⟩ := bind_eq_ok h
  exact ⟨hver, huniq, ⟨ts, hts, (initialPoolState_satisfies_PoolInv ts).1⟩, hdec, hflDec, hmaxR, hrf, hff⟩

theorem market_create_rejects_invalid_params
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (hub_id : Std.U32)
    (params : common.types.pool.MarketParamsRaw) (e : Error)
    (hfail : common.types.pool.MarketParamsRaw.verify params env = fail e) :
    pool_ops_aeneas.ops.market.create env hub_id params = fail e := by
  unfold pool_ops_aeneas.ops.market.create; simp [renew_instance_ok, hfail]

theorem market_replace_rate_model_spec
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (hub_asset : common.types.pool.HubAssetKey)
    (model : common.types.pool.InterestRateModel)
    (h : pool_ops_aeneas.ops.market.replace_rate_model env hub_asset model = ok ()) :
    ∃ oldCache snap params,
      pool_ops_aeneas.ops.renewed_market env hub_asset = ok oldCache ∧
      pool_ops_aeneas.market_cache.Cache.commit oldCache = ok snap ∧
      pool_ops_aeneas.storage.write_rate_model env hub_asset model = ok params ∧
      common.types.pool.MarketParamsRaw.verify params env = ok () ∧
      params.asset_decimals.val ≤ 18 ∧
      (params.is_flashloanable = true → 3 ≤ params.asset_decimals.val) ∧
      params.max_borrow_rate.val ≤ 2 * (10 : Int) ^ 27 ∧
      params.reserve_factor.val < 10000 ∧
      params.flashloan_fee.val ≤ 500 ∧
      params.slope1.val * (params.optimal_utilization.val - params.mid_utilization.val) ≤
        params.slope2.val * params.mid_utilization.val ∧
      params.slope2.val * ((10 : Int) ^ 27 - params.optimal_utilization.val) ≤
        params.slope3.val * (params.optimal_utilization.val - params.mid_utilization.val) := by
  unfold pool_ops_aeneas.ops.market.replace_rate_model at h
  obtain ⟨oldCache, hren, h⟩ := bind_eq_ok h; obtain ⟨snap, hcomm, h⟩ := bind_eq_ok h
  obtain ⟨params, hwrite, h⟩ := bind_eq_ok h; obtain ⟨_, hver, _⟩ := bind_eq_ok h
  obtain ⟨hdec, hflDec, _, _, _, _, _, hmaxR, _, _, _, _, _, _, hc1, hc2, hrf, hff⟩ :=
    market_params_verify_full_bounds params env hver
  exact ⟨oldCache, snap, params, hren, hcomm, hwrite, hver, hdec, hflDec, hmaxR, hrf, hff, hc1, hc2⟩

theorem market_replace_rate_model_rejects_invalid_model
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (hub_asset : common.types.pool.HubAssetKey)
    (model : common.types.pool.InterestRateModel)
    (oldCache : pool_ops_aeneas.market_cache.Cache)
    (snap : common.types.pool.MarketStateSnapshot)
    (params : common.types.pool.MarketParamsRaw) (e : Error)
    (hren : pool_ops_aeneas.ops.renewed_market env hub_asset = ok oldCache)
    (hcomm : pool_ops_aeneas.market_cache.Cache.commit oldCache = ok snap)
    (hwrite : pool_ops_aeneas.storage.write_rate_model env hub_asset model = ok params)
    (hfail : common.types.pool.MarketParamsRaw.verify params env = fail e) :
    pool_ops_aeneas.ops.market.replace_rate_model env hub_asset model = fail e := by
  unfold pool_ops_aeneas.ops.market.replace_rate_model; simp [hren, hcomm, hwrite, hfail]

/-! ## 3. `ops::flash::{prepare, apply}` & Fee Accounting -/

theorem flash_prepare_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (cache : pool_ops_aeneas.market_cache.Cache) :
    pool_ops_aeneas.ops.flash.prepare env hub_asset amount = ok cache ↔
      0 < amount.val ∧
      pool_ops_aeneas.ops.renewed_market env hub_asset = ok cache ∧
      cache.params.is_flashloanable = true ∧
      amount.val ≤ cache.cash.val := by
  constructor
  · intro h
    have hg := flash_prepare_enforces_gates env hub_asset amount cache h
    unfold pool_ops_aeneas.ops.flash.prepare pool_ops_aeneas.market_cache.Cache.impl.params
      pool_ops_aeneas.market_cache.cash.Cache.require_reserves at h
    simp only [bind_ok] at h
    obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨c, hc, h⟩ := bind_eq_ok h
    obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, hret⟩ := bind_eq_ok h
    cases unwrap_ok_inj hret; exact ⟨hg.1, hc, hg.2.1, hg.2.2⟩
  · rintro ⟨hpos, hmkt, hfl, hres⟩
    unfold pool_ops_aeneas.ops.flash.prepare pool_ops_aeneas.market_cache.Cache.impl.params
      pool_ops_aeneas.market_cache.cash.Cache.require_reserves
    simp [(require_positive_amount_iff env amount).mpr hpos, hmkt, hfl, massert, ge_iff_le,
      IScalar.le_equiv, hres]

theorem flash_prepare_rejects_nonpos (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128) (hle : amount.val ≤ 0) :
    pool_ops_aeneas.ops.flash.prepare env hub_asset amount = fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.flash.prepare common.validation.require_positive_amount
  have hnot : ¬ (0 < amount.val) := by omega
  simp [massert, gt_iff_lt, IScalar.lt_equiv, hnot]

theorem flash_apply_rejects_i128_min (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver : entrypoints_soroban_sdk_aeneas_shim.Address)
    (data : entrypoints_soroban_sdk_aeneas_shim.Bytes) :
    pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver core.num.I128.MIN data =
      fail .assertionFailure :=
  flash_apply_rejects_nonpos_amount env hub_asset initiator receiver core.num.I128.MIN data (by decide)

theorem flash_apply_rejects_stateless_balance_mismatch
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver pool : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount pre_balance : Std.I128) (data : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (cache : pool_ops_aeneas.market_cache.Cache) (t : pool_ops_aeneas.ops.flash.FlashTerms)
    (hprep : pool_ops_aeneas.ops.flash.prepare env hub_asset amount = ok cache)
    (hwasm : common.validation.require_wasm_receiver env receiver = ok ())
    (hpool : hostCurrentContractAddress = ok pool)
    (hbalPre : hostTokenBalance cache.params.asset_id pool = ok pre_balance)
    (hterms : pool_ops_aeneas.ops.flash.terms env amount cache.params.flashloan_fee pre_balance = ok t)
    (htx : hostTokenTransfer cache.params.asset_id pool receiver amount = ok ())
    (hmis : pre_balance ≠ t.balance_after_payout) :
    pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver amount data =
      fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.flash.apply pool_ops_aeneas.ops.flash.require_balance
  simp [hprep, hwasm, entrypoints_soroban_sdk_aeneas_shim.Env.current_contract_address, hpool,
    pool_ops_aeneas.market_cache.Cache.impl.params, entrypoints_soroban_sdk_aeneas_shim.token.Client.new,
    entrypoints_soroban_sdk_aeneas_shim.token.Client.balance, hbalPre, hterms, htx, hmis, massert]

theorem ray_from_asset_nonneg (env : entrypoints_soroban_sdk_aeneas_shim.Env) (a r : Std.I128) (d : Std.U32)
    (ha : 0 ≤ a.val) (h : common.math.fp.Ray.from_asset env a d = ok r) : 0 ≤ r.val := by
  unfold common.math.fp.Ray.from_asset common.math.fp_core.rescale_half_up
    common.math.fp_core.rescale common.constants.shared.RAY_DECIMALS at h
  obtain ⟨r0, h, hret⟩ := bind_eq_ok h; cases unwrap_ok_inj hret
  by_cases heq : d = 27#u32
  · subst heq; simp at h; subst h; exact ha
  · simp only [heq, ↓reduceIte] at h
    obtain ⟨diff, _, h⟩ := bind_eq_ok h; obtain ⟨facOpt, hfac, h⟩ := bind_eq_ok h
    simp only [core.num.I128.checked_pow, ok.injEq] at hfac
    have hfacNN : ∀ f : Std.I128, facOpt = some f → 0 < f.val := fun f hf => by
      rw [hf, show (10#i128 : Std.I128).val = 10 by decide] at hfac
      have hpow_spec : ∀ x : Int, IScalar.tryMkOpt IScalarTy.I128 x = some f → f.val = x := fun x hx => by
        have hs := IScalar.tryMkOpt_eq IScalarTy.I128 x; rw [hx] at hs; exact hs.1
      rw [hpow_spec _ hfac]; exact pow_pos (by decide) _
    by_cases hgt : 27#u32 > d
    · simp only [hgt, ↓reduceIte] at h
      obtain ⟨prodOpt, hprod, hunwrap⟩ := bind_eq_ok h
      have hopt : prodOpt = some r := unwrap_or_else_eq_ok (fun _ => rfl)
        (fun _ hc => by simp [core.option.Option.unwrap_or_else,
          common.math.fp_core.rescale.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) hunwrap
      subst hopt
      cases facOpt with
      | none => simp [core.option.Option.and_then] at hprod
      | some f =>
        simp only [core.option.Option.and_then,
          common.math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once,
          ok.injEq] at hprod
        have hmulSpec := I128.checked_mul_bv_spec a f
        rw [show I128.checked_mul a f = core.num.checked_mul_IScalar a f from rfl] at hprod
        rw [hprod] at hmulSpec; rw [hmulSpec.2.2.1]; exact mul_nonneg ha (le_of_lt (hfacNN f rfl))
    · simp only [hgt, ↓reduceIte,
        common.math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128.call] at h
      cases facOpt with
      | none => simp at h; subst h; decide
      | some f =>
        have hfpos := hfacNN f rfl
        unfold common.math.fp_core.div_by_int_half_up at h
        obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, h⟩ := bind_eq_ok h
        obtain ⟨q, hq, h⟩ := bind_eq_ok h; obtain ⟨rem, hrem, h⟩ := bind_eq_ok h
        obtain ⟨h1, hh1, h⟩ := bind_eq_ok h; obtain ⟨h2, hh2, h⟩ := bind_eq_ok h
        obtain ⟨half, hhalf, h⟩ := bind_eq_ok h
        have hqNN : 0 ≤ q.val := by
          rw [i128_div_eq_ok_of_nonneg_pos ha hfpos hq]; exact Int.ediv_nonneg ha (by omega)
        obtain ⟨rRem, hr0, hremVal⟩ := spec_imp_eq_ok (I128.rem_bv_spec a (y := f) (by omega))
        rw [hrem] at hr0; cases unwrap_ok_inj hr0
        have hremNN : 0 ≤ rem.val := by
          rw [hremVal.1, Int.tmod_eq_emod_of_nonneg ha]; exact Int.emod_nonneg a.val (by omega)
        have h1V : h1.val = f.val / 2 := i128_div_eq_ok_of_nonneg_pos (by omega) (by decide) hh1
        obtain ⟨r2, hr2, h2Val⟩ := spec_imp_eq_ok (I128.rem_bv_spec f (y := 2#i128) (by decide))
        rw [hh2] at hr2; cases unwrap_ok_inj hr2
        have h2V : h2.val = f.val % 2 := by
          rw [h2Val.1, show (2#i128 : Std.I128).val = 2 by decide, Int.tmod_eq_emod_of_nonneg (by omega)]
        have hhalfV : half.val = h1.val + h2.val := i128_add_eq_ok hhalf
        have h1d : (1#i128 : Std.I128).val = 1 := by decide
        by_cases hge : rem ≥ half
        · simp only [hge, ↓reduceIte] at h; have := i128_add_eq_ok h; omega
        · simp only [hge, ↓reduceIte] at h
          obtain ⟨nh, hnh, h⟩ := bind_eq_ok h
          have hnhV : nh.val = -half.val := ResultLemmas.tryMk_i128_eq_ok hnh
          have hnle : ¬ (rem ≤ nh) := by rw [IScalar.le_equiv]; omega
          simp only [hnle, ↓reduceIte, ok.injEq] at h; subst h; exact hqNN

theorem protocol_fee_shares_nonneg_and_bounded (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (fee supply_index supplied fee_scaled : common.math.fp.Ray)
    (hfee : 0 ≤ fee.val) (hsi : 0 < supply_index.val) (hsup : 0 ≤ supplied.val)
    (h : common.rates.index.protocol_fee_shares env fee supply_index supplied = ok fee_scaled) :
    0 ≤ fee_scaled.val ∧ fee_scaled.val ≤ core.num.I128.MAX.val - supplied.val := by
  unfold common.rates.index.protocol_fee_shares common.math.fp.Ray.raw
    common.math.fp.Ray.div_floor_saturating common.math.fp.Ray.from at h
  simp only [core.convert.IntoFrom.into, core.convert.FromSame.from, lift, bind_ok] at h
  obtain ⟨r, hr, hret⟩ := bind_eq_ok h; cases unwrap_ok_inj hret
  obtain ⟨r0, hr0, hr1⟩ := bind_eq_ok hr; cases unwrap_ok_inj hr1
  have hrNN := (mul_div_floor_saturating_nonneg env fee common.constants.shared.RAY supply_index r
    hfee (by unfold common.constants.shared.RAY; decide) hsi hr0).1
  have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
  have hsupBd := i128_bounds supplied
  have hheadVal : (core.num.I128.saturating_sub core.num.I128.MAX supplied).val =
      core.num.I128.MAX.val - supplied.val := by
    change (BitVec.ofInt 128 (max (IScalar.min .I128) (min (IScalar.max .I128)
      (core.num.I128.MAX.val - supplied.val)))).toInt = _
    rw [BitVec.toInt_ofInt, show max (IScalar.min .I128) (min (IScalar.max .I128)
      (core.num.I128.MAX.val - supplied.val)) = core.num.I128.MAX.val - supplied.val by
        simp only [IScalar.min, IScalar.max, IScalarTy.numBits]; omega,
      Int.bmod_def, Int.emod_eq_of_lt (by omega) (by omega)]
    split_ifs <;> omega
  have hminVal : (core.cmp.impls.OrdI128.min r (core.num.I128.saturating_sub core.num.I128.MAX supplied)).val =
      min r.val (core.num.I128.saturating_sub core.num.I128.MAX supplied).val := by
    simp [core.cmp.impls.OrdI128.min]; split <;> omega
  rw [hminVal, hheadVal]
  exact ⟨le_min hrNN (by omega), min_le_right _ _⟩

theorem flash_book_fee_preserves_reserves_inv
    (cache cache' : pool_ops_aeneas.market_cache.Cache) (fee : Std.I128)
    (hcashNN : 0 ≤ cache.cash.val) (hrevNN : 0 ≤ cache.revenue.val)
    (hrevLe : cache.revenue.val ≤ cache.supplied.val) (hsiPos : 0 < cache.supply_index.val)
    (h : pool_ops_aeneas.ops.flash.book_fee cache fee = ok cache') :
    0 ≤ fee.val ∧
    cache'.cash.val = cache.cash.val + fee.val ∧
    0 ≤ cache'.cash.val ∧
    0 ≤ cache'.revenue.val - cache.revenue.val ∧
    cache'.revenue.val - cache.revenue.val = cache'.supplied.val - cache.supplied.val ∧
    0 ≤ cache'.revenue.val ∧
    cache'.revenue.val ≤ cache'.supplied.val ∧
    cache'.borrowed = cache.borrowed ∧
    cache'.supply_index = cache.supply_index ∧
    cache'.borrow_index = cache.borrow_index ∧
    cache'.params = cache.params := by
  have hspec := flash_book_fee_spec cache cache' fee h
  unfold pool_ops_aeneas.ops.flash.book_fee pool_ops_aeneas.market_cache.Cache.impl.env
    pool_ops_aeneas.market_cache.Cache.impl.params at h
  simp only [bind_ok] at h
  obtain ⟨pfee, hpfee, h⟩ := bind_eq_ok h; obtain ⟨c1, hrev, hcred⟩ := bind_eq_ok h
  have hpfeeNN := ray_from_asset_nonneg cache.env fee pfee cache.params.asset_decimals hspec.1 hpfee
  have hc1_eq : cache'.revenue = c1.revenue := by
    unfold pool_ops_aeneas.market_cache.cash.Cache.credit_cash at hcred
    obtain ⟨_, _, hcred⟩ := bind_eq_ok hcred; simp only [lift, bind_ok] at hcred
    obtain ⟨_, _, hret⟩ := bind_eq_ok hcred; cases unwrap_ok_inj hret; rfl
  have hrev_inc : 0 ≤ cache'.revenue.val - cache.revenue.val := by
    rw [hc1_eq]; unfold pool_ops_aeneas.interest.add_protocol_revenue at hrev
    obtain ⟨bz, _, hrev⟩ := bind_eq_ok hrev
    cases bz with
    | true => simp only [↓reduceIte, ok.injEq] at hrev; subst hrev; omega
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte, pool_ops_aeneas.market_cache.Cache.impl.env,
        pool_ops_aeneas.market_cache.Cache.impl.supply_index,
        pool_ops_aeneas.market_cache.Cache.impl.supplied, bind_ok] at hrev
      obtain ⟨fscaled, hfsc, hacc⟩ := bind_eq_ok hrev
      unfold pool_ops_aeneas.market_cache.shares.Cache.accrue_revenue at hacc
      obtain ⟨rNew, hrNew, hacc⟩ := bind_eq_ok hacc; obtain ⟨_, _, hret⟩ := bind_eq_ok hacc
      cases unwrap_ok_inj hret
      have ⟨hfNN, _⟩ := protocol_fee_shares_nonneg_and_bounded cache.env pfee
        cache.supply_index cache.supplied fscaled hpfeeNN hsiPos (by omega) hfsc
      unfold common.math.fp.Ray.checked_add common.math.fp.checked_add_raw at hrNew
      simp only [lift, bind_ok] at hrNew; obtain ⟨r, hr, hret'⟩ := bind_eq_ok hrNew
      cases unwrap_ok_inj hret'
      have := unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
        (fun _ hc' => by simp [core.option.Option.unwrap_or_else,
          common.math.fp.checked_add_raw.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc') hr
      dsimp; omega
  exact ⟨hspec.1, hspec.2.1, by omega, hrev_inc, hspec.2.2.1, by omega, by omega,
    hspec.2.2.2.1, hspec.2.2.2.2.1, hspec.2.2.2.2.2.1, hspec.2.2.2.2.2.2⟩

theorem flash_finalize_preserves_reserves_inv (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (cache cache' : pool_ops_aeneas.market_cache.Cache) (fee : Std.I128)
    (hcashNN : 0 ≤ cache.cash.val) (hrevNN : 0 ≤ cache.revenue.val)
    (hrevLe : cache.revenue.val ≤ cache.supplied.val) (hsiPos : 0 < cache.supply_index.val)
    (h : pool_ops_aeneas.ops.flash.finalize env cache fee = ok cache') :
    0 ≤ fee.val ∧
    cache'.cash.val = cache.cash.val + fee.val ∧
    0 ≤ cache'.cash.val ∧
    0 ≤ cache'.revenue.val - cache.revenue.val ∧
    cache'.revenue.val - cache.revenue.val = cache'.supplied.val - cache.supplied.val ∧
    0 ≤ cache'.revenue.val ∧
    cache'.revenue.val ≤ cache'.supplied.val ∧
    pool_ops_aeneas.guards.require_within_entry_ceiling env cache' = ok () := by
  unfold pool_ops_aeneas.ops.flash.finalize at h
  obtain ⟨c1, hbook, h⟩ := bind_eq_ok h; obtain ⟨_, hceil, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, hret⟩ := bind_eq_ok h
  cases unwrap_ok_inj hret
  have hb := flash_book_fee_preserves_reserves_inv cache cache' fee hcashNN hrevNN hrevLe hsiPos hbook
  exact ⟨hb.1, hb.2.1, hb.2.2.1, hb.2.2.2.1, hb.2.2.2.2.1, hb.2.2.2.2.2.1, hb.2.2.2.2.2.2.1, hceil⟩

/-! ## 4. Concrete Non-Vacuity Witnesses -/

private def sampleValidMarketParams : common.types.pool.MarketParamsRaw :=
  { max_borrow_rate := 1000000000000000000000000000#i128,
    base_borrow_rate := 10000000000000000000000000#i128,
    slope1 := 40000000000000000000000000#i128,
    slope2 := 200000000000000000000000000#i128,
    slope3 := 500000000000000000000000000#i128,
    mid_utilization := 400000000000000000000000000#i128,
    optimal_utilization := 800000000000000000000000000#i128,
    max_utilization := 950000000000000000000000000#i128,
    reserve_factor := 1000#u32, is_flashloanable := true, flashloan_fee := 9#u32,
    asset_id := 10, asset_decimals := 7#u32 }

private theorem steepness_does_not_fall_of_large (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (rise width next_rise next_width : Std.I128)
    (hw : 0 ≤ width.val) (hnr : 0 ≤ next_rise.val) (hnw : 0 < next_width.val)
    (hov : core.num.I128.MAX.val < next_rise.val * width.val)
    (hq : (next_rise.val * width.val) / next_width.val ≤ core.num.I128.MAX.val)
    (hle : rise.val ≤ (next_rise.val * width.val) / next_width.val) :
    common.types.pool.steepness_does_not_fall env rise width next_rise next_width = ok true := by
  have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
  unfold common.types.pool.steepness_does_not_fall common.math.fp.Ray.mul_ray_ratio_floor_saturating
    common.math.fp_core.mul_div_floor_saturating common.math.fp_core.require_nonzero_divisor
    common.math.fp.Ray.from
  have hnw0 : next_width.val ≠ 0 := by omega
  have hcNone : I128.checked_mul next_rise width = none := by
    rw [show I128.checked_mul next_rise width = core.num.checked_mul_IScalar next_rise width from rfl]
    cases hc : core.num.checked_mul_IScalar next_rise width with
    | none => rfl
    | some p =>
      have hs := I128.checked_mul_bv_spec next_rise width; rw [hc] at hs
      have := i128_bounds p; omega
  have h256mul : SdkModels.I256.mul next_rise.val width.val = ok (next_rise.val * width.val) :=
    (SdkModels.I256.mul_ok_iff _ _ _).mpr ⟨SdkModels.I256.i128_mul_fits_i256 next_rise width, rfl⟩
  have ⟨hnonneg, hneg⟩ := quotient_nonneg_of_nonneg next_rise width next_width hnr hw hnw
  have h256div : common.math.fp_core.div_floor_i256 env (next_rise.val * width.val) next_width.val true =
      ok ((next_rise.val * width.val) / next_width.val) := by
    unfold common.math.fp_core.div_floor_i256
    simp [SdkModels.I256.div_ok_of_nonneg_pos (mul_nonneg hnr hw)
      (SdkModels.I256.i128_mul_fits_i256 next_rise width).2 hnw]
  have hqNN : 0 ≤ (next_rise.val * width.val) / next_width.val :=
    Int.ediv_nonneg (mul_nonneg hnr hw) (by omega)
  obtain ⟨q, hmk, hqv⟩ := ResultLemmas.tryMkOpt_i128_of_bounds (by omega) (by omega : (next_rise.val * width.val) / next_width.val < 2^127)
  simp [core.convert.IntoFrom.into, core.convert.FromSame.from, massert, hnw0, lift, hcNone,
    core.option.Option.and_then, common.math.fp_core.to_i256_operands, SdkModels.I256.from_i128,
    h256mul, hnonneg, h256div, SdkModels.I256.to_i128, hmk, hneg, core.option.Option.unwrap_or]
  exact (ray_le_true_iff rise q).mpr (by omega)

theorem market_create_nonvacuous (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (huniq : pool_ops_aeneas.storage.market_exists env { hub_id := 1#u32, asset := 10 } = ok false)
    (hts : pool_ops_aeneas.time.now_ms env = ok 1000#u64) :
    pool_ops_aeneas.ops.market.create env 1#u32 sampleValidMarketParams = ok () ∧
    InitialPoolInv (initialPoolState 1000#u64) := by
  have hsteep1 := steepness_does_not_fall_of_large env
    40000000000000000000000000#i128 400000000000000000000000000#i128
    200000000000000000000000000#i128 400000000000000000000000000#i128
    (by decide) (by decide) (by decide) (by decide) (by decide) (by decide)
  have hsteep2 := steepness_does_not_fall_of_large env
    200000000000000000000000000#i128 400000000000000000000000000#i128
    500000000000000000000000000#i128 200000000000000000000000000#i128
    (by decide) (by decide) (by decide) (by decide) (by decide) (by decide)
  have hadd : ∀ (a b c : Std.I128), a.val + b.val = c.val → a + b = ok c := fun a b c hv => by
    have hc := i128_bounds c
    obtain ⟨z, hz, hzv, _⟩ := spec_imp_eq_ok (IScalar.add_bv_spec (x := a) (y := b)
      (by simp only [IScalar.min, IScalarTy.numBits]; omega)
      (by simp only [IScalar.max, IScalarTy.numBits]; omega))
    exact (IScalar.eq_of_val_eq (by omega) : z = c) ▸ hz
  have hmul : ∀ (a b c : Std.I128), a.val * b.val = c.val → a * b = ok c := fun a b c hv => by
    have hc := i128_bounds c
    obtain ⟨z, hz, hzv, _⟩ := spec_imp_eq_ok (IScalar.mul_bv_spec (x := a) (y := b)
      (by simp only [IScalar.min, IScalarTy.numBits]; omega)
      (by simp only [IScalar.max, IScalarTy.numBits]; omega))
    exact (IScalar.eq_of_val_eq (by omega) : z = c) ▸ hz
  have hver : common.types.pool.MarketParamsRaw.verify sampleValidMarketParams env = ok () := by
    unfold common.types.pool.MarketParamsRaw.verify common.types.pool.MarketParamsRaw.rate_model_view
      common.types.pool.InterestRateModel.verify common.constants.shared.WAD_DECIMALS
      common.constants.shared.MIN_BORROWABLE_ASSET_DECIMALS common.constants.pool.MAX_BORROW_RATE_RAY
      common.constants.shared.RAY common.constants.shared.BPS
      common.constants.shared.MAX_FLASHLOAN_FEE_BPS sampleValidMarketParams
    simp [massert,
      hmul 2#i128 1000000000000000000000000000#i128 2000000000000000000000000000#i128 (by decide),
      hadd 10000000000000000000000000#i128 40000000000000000000000000#i128 50000000000000000000000000#i128 (by decide),
      hadd 50000000000000000000000000#i128 200000000000000000000000000#i128 250000000000000000000000000#i128 (by decide),
      hadd 250000000000000000000000000#i128 500000000000000000000000000#i128 750000000000000000000000000#i128 (by decide),
      i128_sub_ok 800000000000000000000000000#i128 400000000000000000000000000#i128 400000000000000000000000000#i128 (by decide),
      i128_sub_ok 1000000000000000000000000000#i128 800000000000000000000000000#i128 200000000000000000000000000#i128 (by decide),
      hsteep1, hsteep2]
    unfold I128.Insts.CoreConvertFromU32.from
    rw [i128_from_u32_ok 1000#u32 1000#i128 (by decide), bind_ok,
      i128_from_u32_ok 9#u32 9#i128 (by decide), bind_ok]
    simp
  refine ⟨?_, (initialPoolState_satisfies_PoolInv 1000#u64).1⟩
  unfold pool_ops_aeneas.ops.market.create
  rw [renew_instance_ok, bind_ok, hver, bind_ok]
  simp [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    sampleValidMarketParams, huniq, pool_ops_aeneas.storage.write_params, hts,
    pool_ops_aeneas.storage.write_state, pool_ops_aeneas.storage.renew_market,
    pool_ops_aeneas.events.emit_market_params,
    entrypoints_soroban_sdk_aeneas_shim.Env.storage,
    entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set,
    common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    core.clone.impls.CloneU32.clone, lift]

end EntrypointsAeneas.Proofs.PoolMarketInit
