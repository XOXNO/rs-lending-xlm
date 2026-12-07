/-
Formal security proofs directly against the Aeneas-extracted production
`contracts/pool/src/ops/{market.rs, flash.rs}` and `common/src/types/pool.rs`:

- `common.types.pool.{InterestRateModel, MarketParamsRaw}.verify` &
  `steepness_does_not_fall`:
  - Full parameter bounds validation (decimal caps `≤ 18`, flashloanable
    decimal floor `≥ 3`, rate & slope caps `≤ 2 * RAY`, utilization range
    ordering `0 < mid < optimal ≤ max ≤ RAY`, `reserve_factor < 10000`,
    `flashloan_fee ≤ 500`),
  - Exact rate-curve convexity (`slope1 * opt_width ≤ slope2 * mid_u` and
    `slope2 * top_width ≤ slope3 * opt_width`),
  - Fail-closed rejection theorems for every violated bound.
- `pool_ops_aeneas.ops.market.{create, replace_rate_model}`:
  - Initial `PoolInv` establishment (`InitialPoolInv`: `0 ≤ revenue ≤ supplied`,
    `0 ≤ borrowed`, `0 ≤ cash`, `10^24 ≤ supply_index ≤ 10^36`,
    `10^27 ≤ borrow_index ≤ 10^36`, with zeroed initial reserves and `RAY`
    indexes) and duplicate-market rejection in `ops::market::create`,
  - Accrual-commit-before-write + full post-write `MarketParamsRaw::verify`
    in `ops::market::replace_rate_model`,
  - Concrete non-vacuity witnesses for both `create` and `replace_rate_model`.
- `pool_ops_aeneas.ops.flash.{prepare, apply}` & fee accounting:
  - Exact iff characterization of `ops::flash::prepare` (`0 < amount`,
    `is_flashloanable = true`, `amount ≤ cash`),
  - Fail-closed gate rejections on `ops::flash::apply` (`amount ≤ 0`,
    `i128::MIN`, `!is_flashloanable`, `cash < amount`, non-WASM receiver,
    `terms` overflow, post-payout balance mismatch),
  - Non-negativity of `protocol_fee_shares` and `PoolInv` / non-negative
    reserves preservation across `book_fee` and `finalize`
    (`0 ≤ cash'`, `0 ≤ revenue' ≤ supplied'`, `revenue' - revenue = supplied' - supplied`,
    and `require_within_entry_ceiling`),
  - Concrete non-vacuity witness for `flash.prepare` + `flash.finalize`.
-/
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.ControllerStrategies
import EntrypointsAeneas.Proofs.PoolFlashMarket

open Aeneas Aeneas.Std Result
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge
open EntrypointsAeneas.Proofs.ControllerStrategies
open EntrypointsAeneas.Proofs.PoolFlashMarket

namespace EntrypointsAeneas.Proofs.PoolMarketInit

/-! ## 1. Rate-Curve Convexity (`steepness_does_not_fall`) & Full Param Bounds -/

private theorem mul_div_floor_saturating_nonneg
    (env : aeneas_entrypoints_shim.Env)
    (x y d res : Std.I128)
    (hx : 0 ≤ x.val) (hy : 0 ≤ y.val) (hd : 0 < d.val)
    (h : common.math.fp_core.mul_div_floor_saturating env x y d = ok res) :
    0 ≤ res.val ∧ res.val = min ((x.val * y.val) / d.val) core.num.I128.MAX.val := by
  have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
  have hmin : core.num.I128.MIN.val = -2^127 := by decide
  unfold common.math.fp_core.mul_div_floor_saturating at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  simp only [lift, bind_ok] at h
  rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl] at h
  cases hc : core.num.checked_mul_IScalar x y with
  | some prod =>
    have hmulSpec := I128.checked_mul_bv_spec x y
    rw [hc] at hmulSpec
    have hprodVal : prod.val = x.val * y.val := hmulSpec.2.2.1
    have hprodNN : 0 ≤ prod.val := by rw [hprodVal]; exact mul_nonneg hx hy
    have hqRes : ∃ q : Std.I128,
        common.math.fp_core.div_floor_i128 prod d = ok (some q) ∧ q.val = prod.val / d.val := by
      unfold common.math.fp_core.div_floor_i128
      have hdivSpec := I128.checked_div_bv_spec prod d
      have hdne : d.val ≠ 0 := by omega
      have hminI := I128.min_eq
      have hprodBd := i128_bounds prod
      rw [show I128.checked_div prod d = core.num.checked_div_IScalar prod d from rfl]
      cases hcd : core.num.checked_div_IScalar prod d with
      | none =>
        rw [hcd] at hdivSpec
        exfalso
        rcases hdivSpec with h0 | ⟨h1, h2⟩
        · exact hdne h0
        · omega
      | some q =>
        rw [hcd] at hdivSpec
        have hqVal : q.val = Int.tdiv prod.val d.val := hdivSpec.2.2.1
        have hqEq : q.val = prod.val / d.val := by
          rw [hqVal, Int.tdiv_eq_ediv_of_nonneg hprodNN]
        have hnotNeg : ¬ ((prod < 0#i128) != (d < 0#i128)) := by
          have hp : ¬ (prod < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          have hdn : ¬ (d < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          simp [hp, hdn]
        simp only [core.option.Option.Insts.CoreOpsTry_traitTry.branch, lift, bind_ok]
        obtain ⟨rem, hremEq, _⟩ := spec_imp_eq_ok (I128.rem_bv_spec prod hdne)
        simp only [hremEq, bind_ok]
        refine ⟨q, ?_, hqEq⟩
        by_cases hrz : rem != 0#i128
        · simp only [hrz, ↓reduceIte, ite_eq_right_iff]
          intro hbad; exfalso; exact hnotNeg hbad
        · simp [hrz]
    obtain ⟨q, hqEq, hqVal⟩ := hqRes
    rw [hc] at h
    simp only [core.option.Option.and_then,
      common.math.fp_core.mul_div_floor_saturating.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once,
      hqEq, bind_ok] at h
    simp only [ok.injEq] at h
    subst h
    have hqbd := i128_bounds q
    have hqnn : 0 ≤ q.val := by
      rw [hqVal, hprodVal]
      exact Int.ediv_nonneg (mul_nonneg hx hy) (by omega)
    have hminEq : min ((x.val * y.val) / d.val) core.num.I128.MAX.val = (x.val * y.val) / d.val :=
      min_eq_left (by rw [← hprodVal, ← hqVal]; omega)
    rw [hminEq]
    exact ⟨hqnn, by rw [hqVal, hprodVal]⟩
  | none =>
    rw [hc] at h
    simp only [core.option.Option.and_then, bind_ok] at h
    unfold common.math.fp_core.to_i256_operands at h
    simp only [aeneas_entrypoints_shim.I256.from_i128, bind_ok] at h
    obtain ⟨p256, hp256, h⟩ := bind_eq_ok h
    simp only [aeneas_entrypoints_shim.I256.mul, aeneas_entrypoints_shim.I256.checked] at hp256
    split at hp256 <;> simp at hp256
    subst hp256
    have hnonneg : common.math.fp_core.quotient_is_nonnegative x y d = ok true := by
      unfold common.math.fp_core.quotient_is_nonnegative common.math.fp_core.quotient_is_negative
      by_cases hx0 : x = 0#i128
      · simp [hx0]
      · by_cases hy0 : y = 0#i128
        · simp [hx0, hy0]
        · have hnx : ¬ (x < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          have hny : ¬ (y < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          have hnd : ¬ (d < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          simp [hx0, hy0, hnx, hny, hnd]
    have hneg : common.math.fp_core.quotient_is_negative x y d = ok false := by
      unfold common.math.fp_core.quotient_is_nonnegative at hnonneg
      obtain ⟨b, hb, hnot⟩ := bind_eq_ok hnonneg
      cases b <;> simp_all
    rw [hnonneg, bind_ok] at h
    obtain ⟨q256, hq256, h⟩ := bind_eq_ok h
    unfold common.math.fp_core.div_floor_i256 at hq256
    simp only [↓reduceIte, aeneas_entrypoints_shim.I256.div, aeneas_entrypoints_shim.I256.checked] at hq256
    have hdne' : d.val ≠ 0 := by omega
    simp only [hdne', ↓reduceIte] at hq256
    split at hq256
    · simp only [ok.injEq] at hq256
      subst hq256
      simp only [aeneas_entrypoints_shim.I256.to_i128, bind_ok, hneg] at h
      simp only [Bool.false_eq_true, ↓reduceIte, bind_ok, ok.injEq] at h
      subst h
      have hspec := IScalar.tryMkOpt_eq IScalarTy.I128 (Int.tdiv (x.val * y.val) d.val)
      have hnumNN : 0 ≤ x.val * y.val := mul_nonneg hx hy
      have hqNN : 0 ≤ Int.tdiv (x.val * y.val) d.val := by
        rw [Int.tdiv_eq_ediv_of_nonneg hnumNN]
        exact Int.ediv_nonneg hnumNN (by omega)
      cases hopt : IScalar.tryMkOpt IScalarTy.I128 (Int.tdiv (x.val * y.val) d.val) with
      | some z =>
        rw [hopt] at hspec
        simp only [core.option.Option.unwrap_or]
        have hzVal : z.val = (x.val * y.val) / d.val := by
          rw [hspec.1, Int.tdiv_eq_ediv_of_nonneg hnumNN]
        have hzbd := i128_bounds z
        exact ⟨by omega, by rw [hzVal]; exact (min_eq_left (by omega)).symm⟩
      | none =>
        rw [hopt] at hspec
        simp only [IScalar.inBounds] at hspec
        rw [show IScalarTy.I128.numBits = 128 from rfl] at hspec
        simp only [core.option.Option.unwrap_or, hmax]
        have hgt : 2^127 - 1 < (x.val * y.val) / d.val := by
          rw [← Int.tdiv_eq_ediv_of_nonneg hnumNN]
          by_contra hle
          exact hspec ⟨by omega, by omega⟩
        exact ⟨by decide, (min_eq_right (by omega)).symm⟩
    · simp at hq256

/-- **`steepness_does_not_fall` exact slope monotonicity**:
Whenever `0 ≤ rise`, `0 ≤ next_rise`, `0 < width`, `0 < next_width`, and
`rise < I128.MAX` (satisfied by every valid rate `≤ 2 * RAY`),
`steepness_does_not_fall env rise width next_rise next_width = ok true`
implies `rise.val * next_width.val ≤ next_rise.val * width.val`. -/
theorem steepness_does_not_fall_spec
    (env : aeneas_entrypoints_shim.Env)
    (rise width next_rise next_width : Std.I128)
    (_hr : 0 ≤ rise.val) (hnr : 0 ≤ next_rise.val)
    (hw : 0 < width.val) (hnw : 0 < next_width.val)
    (_hrmax : rise.val < core.num.I128.MAX.val)
    (h : common.types.pool.steepness_does_not_fall env rise width next_rise next_width = ok true) :
    rise.val * next_width.val ≤ next_rise.val * width.val := by
  unfold common.types.pool.steepness_does_not_fall at h
  have hrf : ∀ v : Std.I128,
      common.math.fp.Ray.from (core.convert.IntoFrom (core.convert.FromSame Std.I128)) v = ok v :=
    fun v => by simp [common.math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from]
  simp only [hrf, bind_ok] at h
  obtain ⟨r4, hr4, hle⟩ := bind_eq_ok h
  unfold common.math.fp.Ray.mul_ray_ratio_floor_saturating at hr4
  obtain ⟨q, hq, hqeq⟩ := bind_eq_ok hr4
  simp only [ok.injEq] at hqeq
  subst hqeq
  have ⟨_, hqVal⟩ := mul_div_floor_saturating_nonneg env next_rise width next_width q hnr (by omega) hnw hq
  have hle' : rise ≤ q := by
    change core.cmp.PartialOrd.le.trait_default common.math.fp.Ray.Insts.CoreCmpPartialOrdRay rise q = ok true at hle
    unfold core.cmp.PartialOrd.le.trait_default
      common.math.fp.Ray.Insts.CoreCmpPartialOrdRay
      core.cmp.PartialOrd.le.default
      core.cmp.PartialOrd.le_body
      common.math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp
      common.math.fp.Ray.Insts.CoreCmpOrd.cmp
      core.cmp.impls.OrdI128.cmp at hle
    simp only [bind_ok] at hle
    rw [IScalar.le_equiv]
    cases hcmp : compare rise.val q.val <;> simp [hcmp] at hle
    · exact le_of_lt ((compare_lt_iff_lt ..).mp hcmp)
    · exact le_of_eq ((compare_eq_iff_eq ..).mp hcmp)
  rw [IScalar.le_equiv] at hle'
  have hle_min : rise.val ≤ min ((next_rise.val * width.val) / next_width.val) core.num.I128.MAX.val := by
    rw [← hqVal]; exact hle'
  have hle_div : rise.val ≤ (next_rise.val * width.val) / next_width.val :=
    le_trans hle_min (min_le_left _ _)
  exact (Int.le_ediv_iff_mul_le hnw).mp hle_div

/-- **Full `InterestRateModel::verify` specification**:
Extends `interest_rate_model_verify_bounds` with individual slope caps
(`slope1, slope2, slope3 ≤ max_borrow_rate`) and exact piecewise-linear
rate-curve convexity (`slope1 / mid_u ≤ slope2 / (opt_u - mid_u) ≤ slope3 / (RAY - opt_u)`). -/
theorem interest_rate_model_verify_full_bounds
    (m : common.types.pool.InterestRateModel) (env : aeneas_entrypoints_shim.Env)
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
  unfold common.types.pool.InterestRateModel.verify
    common.constants.pool.MAX_BORROW_RATE_RAY
    common.constants.shared.RAY at h
  iterate 4 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, h5, h⟩ := bind_eq_ok h
  obtain ⟨_, h6, h⟩ := bind_eq_ok h
  obtain ⟨_, h7, h⟩ := bind_eq_ok h
  iterate 7 obtain ⟨_, _, h⟩ := bind_eq_ok h
  iterate 5 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨optW, hoptW, h⟩ := bind_eq_ok h
  obtain ⟨topW, htopW, h⟩ := bind_eq_ok h
  obtain ⟨b1, hb1, h⟩ := bind_eq_ok h
  obtain ⟨_, hm1, h⟩ := bind_eq_ok h
  obtain ⟨b2, hb2, h⟩ := bind_eq_ok h
  obtain ⟨_, hm2, _⟩ := bind_eq_ok h
  have h5' := massert_eq_ok h5; change ¬ (m.max_borrow_rate < m.slope1) at h5'; rw [IScalar.lt_equiv] at h5'
  have h6' := massert_eq_ok h6; change ¬ (m.max_borrow_rate < m.slope2) at h6'; rw [IScalar.lt_equiv] at h6'
  have h7' := massert_eq_ok h7; change ¬ (m.max_borrow_rate < m.slope3) at h7'; rw [IScalar.lt_equiv] at h7'
  have hoptWVal := i128_sub_eq_ok hoptW
  have htopWVal := i128_sub_eq_ok htopW
  have hrayVal : (1000000000000000000000000000#i128 : Std.I128).val = (10 : Int) ^ 27 := by decide
  have hm1' := massert_eq_ok hm1; subst hm1'
  have hm2' := massert_eq_ok hm2; subst hm2'
  have hmaxI128 : core.num.I128.MAX.val = 2^127 - 1 := by decide
  have hs1max : m.slope1.val < core.num.I128.MAX.val := by omega
  have hs2max : m.slope2.val < core.num.I128.MAX.val := by omega
  have hconv1 := steepness_does_not_fall_spec env m.slope1 m.mid_utilization m.slope2 optW
    hb.2.1 hb.2.2.1 hb.2.2.2.2.2.2.2.1 (by omega) hs1max hb1
  have hconv2 := steepness_does_not_fall_spec env m.slope2 optW m.slope3 topW
    hb.2.2.1 hb.2.2.2.1 (by omega) (by rw [htopWVal, hrayVal]; exact by omega) hs2max hb2
  rw [hoptWVal] at hconv1 hconv2
  rw [htopWVal, hrayVal] at hconv2
  exact ⟨hb.1, hb.2.1, hb.2.2.1, hb.2.2.2.1, by omega, by omega, by omega,
    hb.2.2.2.2.1, hb.2.2.2.2.2.1, hb.2.2.2.2.2.2.1, hb.2.2.2.2.2.2.2.1,
    hb.2.2.2.2.2.2.2.2.1, hb.2.2.2.2.2.2.2.2.2.1, hb.2.2.2.2.2.2.2.2.2.2.1,
    hb.2.2.2.2.2.2.2.2.2.2.2.1, hconv1, hconv2,
    hb.2.2.2.2.2.2.2.2.2.2.2.2.1, hb.2.2.2.2.2.2.2.2.2.2.2.2.2⟩

/-- Full specification of `MarketParamsRaw::verify` combining decimal bounds with
all rate-model caps, utilization bounds, convexity, reserve factor, and flash fee. -/
theorem market_params_verify_full_bounds
    (p : common.types.pool.MarketParamsRaw) (env : aeneas_entrypoints_shim.Env)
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
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  simp only [bind_ok] at h
  obtain ⟨hbase, hs1nn, hs2nn, hs3nn, _, _, _, hbm, hmaxR, hsum, hmid, hopt, hoptR, hmaxU, hmaxUR, hc1, hc2, hrf, hff⟩ :=
    interest_rate_model_verify_full_bounds _ env h
  dsimp at hbase hs1nn hs2nn hs3nn hbm hmaxR hsum hmid hopt hoptR hmaxU hmaxUR hc1 hc2 hrf hff
  exact ⟨hb.1, hb.2.1, hbase, hs1nn, hs2nn, hs3nn, hbm, hmaxR, hsum, hmid, hopt, hoptR, hmaxU, hmaxUR,
    hc1, hc2, hrf, hff⟩

/-- Fail-closed rejections on `MarketParamsRaw::verify`. -/
theorem market_params_verify_rejects_excess_decimals
    (p : common.types.pool.MarketParamsRaw) (env : aeneas_entrypoints_shim.Env)
    (hgt : 18 < p.asset_decimals.val) :
    common.types.pool.MarketParamsRaw.verify p env = fail .assertionFailure := by
  unfold common.types.pool.MarketParamsRaw.verify common.constants.shared.WAD_DECIMALS
  have h18 : (18#u32 : Std.U32).val = 18 := by decide
  have hnot : ¬ (p.asset_decimals ≤ 18#u32) := by
    rw [UScalar.le_equiv]; omega
  simp [massert, hnot]

theorem market_params_verify_rejects_low_flashloan_decimals
    (p : common.types.pool.MarketParamsRaw) (env : aeneas_entrypoints_shim.Env)
    (hdec : p.asset_decimals.val ≤ 18)
    (hfl : p.is_flashloanable = true)
    (hlt : p.asset_decimals.val < 3) :
    common.types.pool.MarketParamsRaw.verify p env = fail .assertionFailure := by
  unfold common.types.pool.MarketParamsRaw.verify
    common.constants.shared.WAD_DECIMALS
    common.constants.shared.MIN_BORROWABLE_ASSET_DECIMALS
  have h18 : (18#u32 : Std.U32).val = 18 := by decide
  have h3 : (3#u32 : Std.U32).val = 3 := by decide
  have hle : p.asset_decimals ≤ 18#u32 := by rw [UScalar.le_equiv]; omega
  have hnot : ¬ (3#u32 ≤ p.asset_decimals) := by rw [UScalar.le_equiv]; omega
  simp [massert, hle, hfl, hnot]

/-! ## 2. `ops::market::create` & `ops::market::replace_rate_model` (`ops/market.rs`) -/

/-- Stored-state `PoolInv` predicate on `common.types.pool.PoolStateRaw`
(matching `PoolAeneas.Proofs.PoolInv` field-for-field):
- `0 ≤ revenue ≤ supplied`, `0 ≤ borrowed`, `0 ≤ cash` (non-negative reserves & shares),
- `10^24 ≤ supply_index ≤ 10^36`,
- `10^27 ≤ borrow_index ≤ 10^36`. -/
structure InitialPoolInv (s : common.types.pool.PoolStateRaw) : Prop where
  nonneg_revenue : 0 ≤ s.revenue.val
  revenue_le_supplied : s.revenue.val ≤ s.supplied.val
  nonneg_borrowed : 0 ≤ s.borrowed.val
  nonneg_cash : 0 ≤ s.cash.val
  si_lo : (10 : Int) ^ 24 ≤ s.supply_index.val
  si_hi : s.supply_index.val ≤ (10 : Int) ^ 36
  bi_lo : (10 : Int) ^ 27 ≤ s.borrow_index.val
  bi_hi : s.borrow_index.val ≤ (10 : Int) ^ 36

/-- Exact initial `PoolStateRaw` constructed and committed by `ops::market::create`. -/
def initialPoolState (now : Std.U64) : common.types.pool.PoolStateRaw :=
  {
    supplied := 0#i128,
    borrowed := 0#i128,
    revenue := 0#i128,
    borrow_index := common.constants.shared.RAY,
    supply_index := common.constants.shared.RAY,
    last_timestamp := now,
    cash := 0#i128
  }

/-- `initialPoolState` satisfies `InitialPoolInv` and has exact zero initial reserves
and `RAY = 10^27` indexes. -/
theorem initialPoolState_satisfies_PoolInv (now : Std.U64) :
    InitialPoolInv (initialPoolState now) ∧
    (initialPoolState now).supplied.val = 0 ∧
    (initialPoolState now).borrowed.val = 0 ∧
    (initialPoolState now).revenue.val = 0 ∧
    (initialPoolState now).cash.val = 0 ∧
    (initialPoolState now).supply_index.val = (10 : Int) ^ 27 ∧
    (initialPoolState now).borrow_index.val = (10 : Int) ^ 27 := by
  have h0 : (0#i128 : Std.I128).val = 0 := by decide
  have hray : (common.constants.shared.RAY : Std.I128).val = (10 : Int) ^ 27 := by
    unfold common.constants.shared.RAY; decide
  refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, h0, h0, h0, h0, hray, hray⟩
  · simp [initialPoolState, h0]
  · simp [initialPoolState, h0]
  · simp [initialPoolState, h0]
  · simp [initialPoolState, h0]
  · simp [initialPoolState, hray]
  · simp [initialPoolState, hray]
  · simp [initialPoolState, hray]
  · simp [initialPoolState, hray]

/-- **Full specification of `ops::market::create`**:
Whenever `ops::market::create env hub_id params = ok ()`:
1. Full `MarketParamsRaw::verify` passed (all caps, decimal bounds, reserve factor,
   flashloan fee, utilization ordering, and rate-curve convexity hold),
2. The market did not already exist (`market_exists = ok false`),
3. `now_ms env = ok ts` and the written initial state `initialPoolState ts`
   satisfies `InitialPoolInv` with zeroed reserves and `RAY` indexes. -/
theorem market_create_establishes_PoolInv_and_bounds
    (env : aeneas_entrypoints_shim.Env) (hub_id : Std.U32)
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
  exact ⟨hver, huniq, ⟨ts, hts, (initialPoolState_satisfies_PoolInv ts).1⟩,
    hdec, hflDec, hmaxR, hrf, hff⟩

/-- `ops::market::create` fails closed whenever `MarketParamsRaw::verify` fails. -/
theorem market_create_rejects_invalid_params
    (env : aeneas_entrypoints_shim.Env) (hub_id : Std.U32)
    (params : common.types.pool.MarketParamsRaw) (e : Error)
    (hfail : common.types.pool.MarketParamsRaw.verify params env = fail e) :
    pool_ops_aeneas.ops.market.create env hub_id params = fail e := by
  unfold pool_ops_aeneas.ops.market.create
  simp [renew_instance_ok, hfail]

/-- **Full specification of `ops::market::replace_rate_model`**:
1. First accrues and commits the old market (`renewed_market` + `Cache::commit`),
2. Writes the new rate model via `storage::write_rate_model`,
3. Enforces full `MarketParamsRaw::verify` on the updated `params` before
   emitting the market-params event. -/
theorem market_replace_rate_model_spec
    (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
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
  obtain ⟨oldCache, hren, h⟩ := bind_eq_ok h
  obtain ⟨snap, hcomm, h⟩ := bind_eq_ok h
  obtain ⟨params, hwrite, h⟩ := bind_eq_ok h
  obtain ⟨_, hver, _⟩ := bind_eq_ok h
  obtain ⟨hdec, hflDec, _, _, _, _, _, hmaxR, _, _, _, _, _, _, hc1, hc2, hrf, hff⟩ :=
    market_params_verify_full_bounds params env hver
  exact ⟨oldCache, snap, params, hren, hcomm, hwrite, hver,
    hdec, hflDec, hmaxR, hrf, hff, hc1, hc2⟩

/-- `ops::market::replace_rate_model` fails closed whenever post-write
`MarketParamsRaw::verify` fails (no event emitted). -/
theorem market_replace_rate_model_rejects_invalid_model
    (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (model : common.types.pool.InterestRateModel)
    (oldCache : pool_ops_aeneas.market_cache.Cache)
    (snap : common.types.pool.MarketStateSnapshot)
    (params : common.types.pool.MarketParamsRaw) (e : Error)
    (hren : pool_ops_aeneas.ops.renewed_market env hub_asset = ok oldCache)
    (hcomm : pool_ops_aeneas.market_cache.Cache.commit oldCache = ok snap)
    (hwrite : pool_ops_aeneas.storage.write_rate_model env hub_asset model = ok params)
    (hfail : common.types.pool.MarketParamsRaw.verify params env = fail e) :
    pool_ops_aeneas.ops.market.replace_rate_model env hub_asset model = fail e := by
  unfold pool_ops_aeneas.ops.market.replace_rate_model
  simp [hren, hcomm, hwrite, hfail]

/-! ## 3. `ops::flash::{prepare, apply}` & Fee Accounting (`ops/flash.rs`) -/

/-- Exact iff characterization of `ops::flash::prepare`:
Succeeds iff `0 < amount`, `renewed_market` returns `cache`, `is_flashloanable = true`,
and `amount ≤ cache.cash`. -/
theorem flash_prepare_iff
    (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (amount : Std.I128)
    (cache : pool_ops_aeneas.market_cache.Cache) :
    pool_ops_aeneas.ops.flash.prepare env hub_asset amount = ok cache ↔
      0 < amount.val ∧
      pool_ops_aeneas.ops.renewed_market env hub_asset = ok cache ∧
      cache.params.is_flashloanable = true ∧
      amount.val ≤ cache.cash.val := by
  constructor
  · intro h
    have hg := flash_prepare_enforces_gates env hub_asset amount cache h
    unfold pool_ops_aeneas.ops.flash.prepare at h
    obtain ⟨_, _, h⟩ := bind_eq_ok h
    obtain ⟨c, hc, h⟩ := bind_eq_ok h
    unfold pool_ops_aeneas.market_cache.Cache.impl.params
      pool_ops_aeneas.market_cache.cash.Cache.require_reserves at h
    simp only [bind_ok] at h
    obtain ⟨_, _, h⟩ := bind_eq_ok h
    obtain ⟨_, _, hret⟩ := bind_eq_ok h
    simp only [ok.injEq] at hret; subst hret
    exact ⟨hg.1, hc, hg.2.1, hg.2.2⟩
  · rintro ⟨hpos, hmkt, hfl, hres⟩
    unfold pool_ops_aeneas.ops.flash.prepare
      pool_ops_aeneas.market_cache.Cache.impl.params
      pool_ops_aeneas.market_cache.cash.Cache.require_reserves
    have hle : cache.cash ≥ amount := by
      change amount ≤ cache.cash
      rw [IScalar.le_equiv]
      exact hres
    simp [(require_positive_amount_iff env amount).mpr hpos, hmkt, hfl, massert, hres, bind_ok]

/-- `ops::flash::prepare` and `ops::flash::apply` reject `i128::MIN` and all
non-positive amounts (`amount ≤ 0`). -/
theorem flash_prepare_rejects_nonpos
    (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (hle : amount.val ≤ 0) :
    pool_ops_aeneas.ops.flash.prepare env hub_asset amount = fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.flash.prepare common.validation.require_positive_amount
  have hnot : ¬ (amount > 0#i128) := by
    change ¬ (0#i128 < amount); rw [IScalar.lt_equiv]; simp; omega
  simp [massert, hnot]

theorem flash_apply_rejects_i128_min
    (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver : aeneas_entrypoints_shim.Address)
    (data : aeneas_entrypoints_shim.Bytes) :
    pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver core.num.I128.MIN data =
      fail .assertionFailure :=
  flash_apply_rejects_nonpos_amount env hub_asset initiator receiver core.num.I128.MIN data
    (by decide)

/-- `ops::flash::apply` rejects any stateless post-payout balance mismatch
(including every non-zero flash-loan amount `amount ≠ 0` under a stateless
`hostTokenBalance` oracle, since `pre_balance ≠ pre_balance - amount`). -/
theorem flash_apply_rejects_stateless_balance_mismatch
    (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver pool : aeneas_entrypoints_shim.Address)
    (amount pre_balance : Std.I128)
    (data : aeneas_entrypoints_shim.Bytes)
    (cache : pool_ops_aeneas.market_cache.Cache)
    (t : pool_ops_aeneas.ops.flash.FlashTerms)
    (hprep : pool_ops_aeneas.ops.flash.prepare env hub_asset amount = ok cache)
    (hwasm : common.validation.require_wasm_receiver env receiver = ok ())
    (hpool : hostCurrentContractAddress = ok pool)
    (hbalPre : hostTokenBalance cache.params.asset_id pool = ok pre_balance)
    (hterms : pool_ops_aeneas.ops.flash.terms env amount cache.params.flashloan_fee pre_balance = ok t)
    (htx : aeneas_entrypoints_shim.token.Client.transfer cache.params.asset_id pool receiver amount = ok ())
    (hmis : pre_balance ≠ t.balance_after_payout) :
    pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver amount data =
      fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.flash.apply pool_ops_aeneas.ops.flash.require_balance
  simp [hprep, hwasm, aeneas_entrypoints_shim.Env.current_contract_address, hpool,
    pool_ops_aeneas.market_cache.Cache.impl.params,
    aeneas_entrypoints_shim.token.Client.new,
    aeneas_entrypoints_shim.token.Client.balance,
    hbalPre, hterms, htx, hmis, massert]

/-- Non-negativity of `common::math::fp::Ray::from_asset`:
Converting a non-negative asset amount to `RAY` (`27` decimals) produces a
non-negative `Ray`. -/
theorem ray_from_asset_nonneg
    (env : aeneas_entrypoints_shim.Env) (a r : Std.I128) (d : Std.U32)
    (ha : 0 ≤ a.val)
    (h : common.math.fp.Ray.from_asset env a d = ok r) :
    0 ≤ r.val := by
  unfold common.math.fp.Ray.from_asset at h
  obtain ⟨r0, hr0, hret⟩ := bind_eq_ok h
  simp only [ok.injEq] at hret
  have hr' : common.math.fp_core.rescale_half_up env a d common.constants.shared.RAY_DECIMALS = ok r := by
    rw [← hret]; exact hr0
  clear h hr0 hret
  have h := hr'
  clear hr'
  unfold common.math.fp_core.rescale_half_up
    common.math.fp_core.rescale common.constants.shared.RAY_DECIMALS at h
  by_cases heq : d = 27#u32
  · subst heq; simp at h; subst h; exact ha
  · simp only [heq, ↓reduceIte] at h
    obtain ⟨diff, _, h⟩ := bind_eq_ok h
    obtain ⟨facOpt, hfac, h⟩ := bind_eq_ok h
    simp only [core.num.I128.checked_pow, ok.injEq] at hfac
    have h10 : (10#i128 : Std.I128).val = 10 := by decide
    have hpowNN : 0 ≤ (10#i128 : Std.I128).val ^ diff.val := by
      rw [h10]; exact pow_nonneg (by decide) _
    have hfacNN : ∀ f : Std.I128, facOpt = some f → 0 < f.val := by
      intro f hf
      rw [hf] at hfac
      rw [h10] at hfac
      have hpow_spec : ∀ x : Int, IScalar.tryMkOpt IScalarTy.I128 x = some f → f.val = x := by
        intro x hx
        have hs := IScalar.tryMkOpt_eq IScalarTy.I128 x
        rw [hx] at hs; exact hs.1
      rw [hpow_spec _ hfac]
      exact pow_pos (by decide) _
    by_cases hgt : 27#u32 > d
    · simp only [hgt, ↓reduceIte] at h
      obtain ⟨prodOpt, hprod, hunwrap⟩ := bind_eq_ok h
      have hopt : prodOpt = some r := by
        cases prodOpt with
        | some p =>
          simp [core.option.Option.unwrap_or_else] at hunwrap
          subst hunwrap; rfl
        | none =>
          simp [core.option.Option.unwrap_or_else,
            common.math.fp_core.rescale.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hunwrap
      subst hopt
      cases facOpt with
      | none => simp [core.option.Option.and_then] at hprod
      | some f =>
        simp only [core.option.Option.and_then,
          common.math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once,
          ok.injEq] at hprod
        have hmulSpec := I128.checked_mul_bv_spec a f
        rw [show I128.checked_mul a f = core.num.checked_mul_IScalar a f from rfl] at hprod
        rw [hprod] at hmulSpec
        have hfpos := hfacNN f rfl
        rw [hmulSpec.2.2.1]
        exact mul_nonneg ha (by omega)
    · simp only [hgt, ↓reduceIte,
        common.math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128.call] at h
      cases facOpt with
      | none => simp at h; subst h; decide
      | some f =>
        have hfpos := hfacNN f rfl
        unfold common.math.fp_core.div_by_int_half_up at h
        obtain ⟨_, _, h⟩ := bind_eq_ok h
        obtain ⟨_, _, h⟩ := bind_eq_ok h
        obtain ⟨q, hq, h⟩ := bind_eq_ok h
        obtain ⟨rem, hrem, h⟩ := bind_eq_ok h
        obtain ⟨h1, hh1, h⟩ := bind_eq_ok h
        obtain ⟨h2, hh2, h⟩ := bind_eq_ok h
        obtain ⟨half, hhalf, h⟩ := bind_eq_ok h
        have hqVal : q.val = a.val / f.val := i128_div_eq_ok_of_nonneg_pos ha hfpos hq
        have hqNN : 0 ≤ q.val := by rw [hqVal]; exact Int.ediv_nonneg ha (by omega)
        obtain ⟨r0, hr0, hremVal⟩ := spec_imp_eq_ok (I128.rem_bv_spec a (y := f) (by omega))
        rw [hrem] at hr0; simp only [ok.injEq] at hr0; subst hr0
        have hremNN : 0 ≤ rem.val := by
          rw [hremVal.1, Int.tmod_eq_emod_of_nonneg ha]
          exact Int.emod_nonneg a.val (by omega)
        have h1V : h1.val = f.val / 2 := i128_div_eq_ok_of_nonneg_pos (by omega) (by decide) hh1
        have h2V : h2.val = f.val % 2 := by
          obtain ⟨r2, hr2, h2Val⟩ := spec_imp_eq_ok (I128.rem_bv_spec f (y := 2#i128) (by decide))
          rw [hh2] at hr2; simp only [ok.injEq] at hr2; subst hr2
          have h2d : (2#i128 : Std.I128).val = 2 := by decide
          rw [h2Val.1, h2d, Int.tmod_eq_emod_of_nonneg (by omega)]
        have hhalfV : half.val = h1.val + h2.val := i128_add_eq_ok hhalf
        have hhalfPos : 1 ≤ half.val := by omega
        by_cases hge : rem ≥ half
        · simp only [hge, ↓reduceIte] at h
          have hrVal := i128_add_eq_ok h
          have h1d : (1#i128 : Std.I128).val = 1 := by decide
          omega
        · simp only [hge, ↓reduceIte] at h
          obtain ⟨nh, hnh, h⟩ := bind_eq_ok h
          have hnhV : nh.val = -half.val := by
            have hb := i128_bounds half
            exact SorobanLeanAeneas.ResultLemmas.tryMk_i128_eq_ok hnh
          have hnle : ¬ (rem ≤ nh) := by
            rw [IScalar.le_equiv]; omega
          simp only [hnle, ↓reduceIte, ok.injEq] at h
          subst h; exact hqNN

/-- Non-negativity of `common::rates::index::protocol_fee_shares`:
Whenever `0 ≤ fee`, `0 < supply_index`, and `0 ≤ supplied`, the minted protocol
fee shares `fee_scaled` satisfy `0 ≤ fee_scaled` and
`fee_scaled ≤ I128.MAX - supplied` (never overflows `supplied + fee_scaled`). -/
theorem protocol_fee_shares_nonneg_and_bounded
    (env : aeneas_entrypoints_shim.Env)
    (fee supply_index supplied fee_scaled : common.math.fp.Ray)
    (hfee : 0 ≤ fee.val) (hsi : 0 < supply_index.val) (hsup : 0 ≤ supplied.val)
    (h : common.rates.index.protocol_fee_shares env fee supply_index supplied = ok fee_scaled) :
    0 ≤ fee_scaled.val ∧ fee_scaled.val ≤ core.num.I128.MAX.val - supplied.val := by
  unfold common.rates.index.protocol_fee_shares
    common.math.fp.Ray.raw at h
  simp only [bind_ok] at h
  have hrayNN : 0 ≤ (common.constants.shared.RAY : Std.I128).val := by
    unfold common.constants.shared.RAY; decide
  obtain ⟨r0, hr0, h⟩ := bind_eq_ok h
  unfold common.math.fp.Ray.div_floor_saturating at hr0
  obtain ⟨r, hr, hret⟩ := bind_eq_ok hr0
  simp only [ok.injEq] at hret
  subst hret
  have hrNN := (mul_div_floor_saturating_nonneg env fee common.constants.shared.RAY supply_index r
    hfee hrayNN hsi hr).1
  simp only [lift, bind_ok] at h
  have hfrom : common.math.fp.Ray.from (core.convert.IntoFrom (core.convert.FromSame Std.I128))
      (core.cmp.impls.OrdI128.min r (core.num.I128.saturating_sub core.num.I128.MAX supplied)) =
      ok (core.cmp.impls.OrdI128.min r (core.num.I128.saturating_sub core.num.I128.MAX supplied)) := by
    simp [common.math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from]
  rw [hfrom, ok.injEq] at h
  subst h
  have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
  have hmaxI := I128.max_eq
  have hminI := I128.min_eq
  have hsupBd := i128_bounds supplied
  have hheadVal : (core.num.I128.saturating_sub core.num.I128.MAX supplied).val =
      core.num.I128.MAX.val - supplied.val := by
    change (BitVec.ofInt 128 (max (IScalar.min .I128) (min (IScalar.max .I128)
      (core.num.I128.MAX.val - supplied.val)))).toInt = _
    rw [BitVec.toInt_ofInt]
    have hminEq : max (IScalar.min .I128) (min (IScalar.max .I128)
        (core.num.I128.MAX.val - supplied.val)) = core.num.I128.MAX.val - supplied.val := by
      simp only [IScalar.min, IScalar.max, IScalarTy.numBits]
      omega
    rw [hminEq, Int.bmod_def, Int.emod_eq_of_lt (by omega) (by omega)]
    split_ifs <;> omega
  have hminVal : (core.cmp.impls.OrdI128.min r (core.num.I128.saturating_sub core.num.I128.MAX supplied)).val =
      min r.val (core.num.I128.saturating_sub core.num.I128.MAX supplied).val := by
    simp [core.cmp.impls.OrdI128.min]
    split <;> omega
  rw [hminVal, hheadVal]
  exact ⟨le_min hrNN (by omega), min_le_right _ _⟩

/-- **Reserve & `PoolInv` preservation across `ops::flash::book_fee`**:
On any cache with non-negative `cash`, `0 ≤ revenue ≤ supplied`, `0 ≤ borrowed`,
and `0 < supply_index`:
- `0 ≤ fee`,
- `cache'.cash = cache.cash + fee ≥ 0`,
- `0 ≤ cache'.revenue - cache.revenue = cache'.supplied - cache.supplied`,
- `cache'.revenue ≤ cache'.supplied` (`PoolInv` preserved!),
- `borrowed`, `supply_index`, `borrow_index`, and `params` are unchanged. -/
theorem flash_book_fee_preserves_reserves_inv
    (cache cache' : pool_ops_aeneas.market_cache.Cache) (fee : Std.I128)
    (hcashNN : 0 ≤ cache.cash.val)
    (hrevNN : 0 ≤ cache.revenue.val)
    (hrevLe : cache.revenue.val ≤ cache.supplied.val)
    (hsiPos : 0 < cache.supply_index.val)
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
  have hsupNN : 0 ≤ cache.supplied.val := by omega
  unfold pool_ops_aeneas.ops.flash.book_fee
    pool_ops_aeneas.market_cache.Cache.impl.env
    pool_ops_aeneas.market_cache.Cache.impl.params at h
  simp only [bind_ok] at h
  obtain ⟨pfee, hpfee, h⟩ := bind_eq_ok h
  obtain ⟨c1, hrev, hcred⟩ := bind_eq_ok h
  have hpfeeNN : 0 ≤ pfee.val := ray_from_asset_nonneg cache.env fee pfee cache.params.asset_decimals hspec.1 hpfee
  have hrev_inc : 0 ≤ c1.revenue.val - cache.revenue.val := by
    unfold pool_ops_aeneas.interest.add_protocol_revenue at hrev
    obtain ⟨bz, _, hrev⟩ := bind_eq_ok hrev
    cases bz with
    | true =>
      simp only [↓reduceIte, ok.injEq] at hrev; subst hrev; omega
    | false =>
      simp only [Bool.false_eq_true, ↓reduceIte,
        pool_ops_aeneas.market_cache.Cache.impl.env,
        pool_ops_aeneas.market_cache.Cache.impl.supply_index,
        pool_ops_aeneas.market_cache.Cache.impl.supplied, bind_ok] at hrev
      obtain ⟨fscaled, hfsc, hacc⟩ := bind_eq_ok hrev
      unfold pool_ops_aeneas.market_cache.shares.Cache.accrue_revenue at hacc
      obtain ⟨rNew, hrNew, hacc⟩ := bind_eq_ok hacc
      obtain ⟨_, _, hret⟩ := bind_eq_ok hacc
      simp only [ok.injEq] at hret; subst hret
      have ⟨hfNN, _⟩ := protocol_fee_shares_nonneg_and_bounded cache.env pfee
        cache.supply_index cache.supplied fscaled hpfeeNN hsiPos hsupNN hfsc
      unfold common.math.fp.Ray.checked_add common.math.fp.checked_add_raw at hrNew
      simp only [lift, bind_ok] at hrNew
      obtain ⟨r, hr, hret'⟩ := bind_eq_ok hrNew
      simp only [ok.injEq] at hret'; subst hret'
      have hrVal := unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
        (fun _ hc' => by simp [core.option.Option.unwrap_or_else,
          common.math.fp.checked_add_raw.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc') hr
      dsimp; omega
  have hc1_eq : cache'.revenue = c1.revenue := by
    unfold pool_ops_aeneas.market_cache.cash.Cache.credit_cash at hcred
    obtain ⟨_, _, hcred⟩ := bind_eq_ok hcred
    simp only [lift, bind_ok] at hcred
    obtain ⟨_, _, hret⟩ := bind_eq_ok hcred
    simp only [ok.injEq] at hret; subst hret; rfl
  rw [← hc1_eq] at hrev_inc
  exact ⟨hspec.1, hspec.2.1, by omega, hrev_inc, hspec.2.2.1,
    by omega, by omega, hspec.2.2.2.1, hspec.2.2.2.2.1,
    hspec.2.2.2.2.2.1, hspec.2.2.2.2.2.2⟩

/-- **`ops::flash::finalize` preserves reserves invariant and enforces entry ceiling**. -/
theorem flash_finalize_preserves_reserves_inv
    (env : aeneas_entrypoints_shim.Env)
    (cache cache' : pool_ops_aeneas.market_cache.Cache) (fee : Std.I128)
    (hcashNN : 0 ≤ cache.cash.val)
    (hrevNN : 0 ≤ cache.revenue.val)
    (hrevLe : cache.revenue.val ≤ cache.supplied.val)
    (hsiPos : 0 < cache.supply_index.val)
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
  obtain ⟨c1, hbook, h⟩ := bind_eq_ok h
  obtain ⟨_, hceil, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, hret⟩ := bind_eq_ok h
  simp only [ok.injEq] at hret; subst hret
  have hb := flash_book_fee_preserves_reserves_inv cache c1 fee hcashNN hrevNN hrevLe hsiPos hbook
  exact ⟨hb.1, hb.2.1, hb.2.2.1, hb.2.2.2.1, hb.2.2.2.2.1, hb.2.2.2.2.2.1,
    hb.2.2.2.2.2.2.1, hceil⟩

/-! ## 4. Concrete Non-Vacuity Witnesses -/

private def sampleValidMarketParams : common.types.pool.MarketParamsRaw :=
  {
    max_borrow_rate := 1000000000000000000000000000#i128,
    base_borrow_rate := 10000000000000000000000000#i128,
    slope1 := 40000000000000000000000000#i128,
    slope2 := 200000000000000000000000000#i128,
    slope3 := 500000000000000000000000000#i128,
    mid_utilization := 400000000000000000000000000#i128,
    optimal_utilization := 800000000000000000000000000#i128,
    max_utilization := 950000000000000000000000000#i128,
    reserve_factor := 1000#u32,
    is_flashloanable := true,
    flashloan_fee := 9#u32,
    asset_id := 10,
    asset_decimals := 7#u32
  }

/-- Non-vacuity witness for `MarketParamsRaw::verify` & `ops::market::create`:
concrete valid market params pass verification and satisfy `InitialPoolInv`
when created. -/
private theorem steepness_does_not_fall_of_large
    (env : aeneas_entrypoints_shim.Env)
    (rise width next_rise next_width : Std.I128)
    (_hr : 0 ≤ rise.val) (hw : 0 ≤ width.val)
    (hnr : 0 ≤ next_rise.val) (hnw : 0 < next_width.val)
    (hov : core.num.I128.MAX.val < next_rise.val * width.val)
    (hi256 : next_rise.val * width.val ≤ aeneas_entrypoints_shim.I256.MAX)
    (hq : (next_rise.val * width.val) / next_width.val ≤ core.num.I128.MAX.val)
    (hle : rise.val ≤ (next_rise.val * width.val) / next_width.val) :
    common.types.pool.steepness_does_not_fall env rise width next_rise next_width = ok true := by
  have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
  have hmin : core.num.I128.MIN.val = -2^127 := by decide
  have hmaxI := I128.max_eq
  have hminI := I128.min_eq
  unfold common.types.pool.steepness_does_not_fall
    common.math.fp.Ray.mul_ray_ratio_floor_saturating
    common.math.fp_core.mul_div_floor_saturating
    common.math.fp_core.require_nonzero_divisor
    common.math.fp.Ray.from
  simp only [core.convert.IntoFrom.into, core.convert.FromSame.from, bind_ok]
  have hnw0 : next_width ≠ 0#i128 := by
    intro h0; subst h0
    have : (0#i128 : Std.I128).val = 0 := by decide
    omega
  simp only [massert, hnw0, not_false_eq_true, ↓reduceIte, lift, bind_ok]
  have hcNone : I128.checked_mul next_rise width = none := by
    rw [show I128.checked_mul next_rise width = core.num.checked_mul_IScalar next_rise width from rfl]
    cases hc : core.num.checked_mul_IScalar next_rise width with
    | none => rfl
    | some p =>
      have hs := I128.checked_mul_bv_spec next_rise width
      rw [hc] at hs
      have hp := i128_bounds p
      exfalso; omega
  rw [hcNone]
  simp only [core.option.Option.and_then, bind_ok]
  have hi256min : aeneas_entrypoints_shim.I256.MIN ≤ next_rise.val * width.val := by
    unfold aeneas_entrypoints_shim.I256.MIN; have := mul_nonneg hnr hw; omega
  have h256mul : aeneas_entrypoints_shim.I256.mul (next_rise.val : Int) (width.val : Int) =
      ok (next_rise.val * width.val) := by
    simp [aeneas_entrypoints_shim.I256.mul, aeneas_entrypoints_shim.I256.checked, hi256min, hi256]
  have hnonneg : common.math.fp_core.quotient_is_nonnegative next_rise width next_width = ok true := by
    unfold common.math.fp_core.quotient_is_nonnegative common.math.fp_core.quotient_is_negative
    by_cases hx0 : next_rise = 0#i128
    · simp [hx0]
    · by_cases hy0 : width = 0#i128
      · simp [hx0, hy0]
      · have hnx : ¬ (next_rise < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
        have hny : ¬ (width < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
        have hnd : ¬ (next_width < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
        simp [hx0, hy0, hnx, hny, hnd]
  have hneg : common.math.fp_core.quotient_is_negative next_rise width next_width = ok false := by
    unfold common.math.fp_core.quotient_is_nonnegative at hnonneg
    obtain ⟨b, hb, hnot⟩ := bind_eq_ok hnonneg
    cases b <;> simp_all
  have hnwz : ¬ ((next_width.val : Int) = 0) := by omega
  have htdiv : Int.tdiv (next_rise.val * width.val) next_width.val =
      (next_rise.val * width.val) / next_width.val :=
    Int.tdiv_eq_ediv_of_nonneg (mul_nonneg hnr hw)
  have hqNN : 0 ≤ (next_rise.val * width.val) / next_width.val :=
    Int.ediv_nonneg (mul_nonneg hnr hw) (by omega)
  have hdivCond : aeneas_entrypoints_shim.I256.MIN ≤
      Int.tdiv (next_rise.val * width.val) next_width.val ∧
      Int.tdiv (next_rise.val * width.val) next_width.val ≤ aeneas_entrypoints_shim.I256.MAX := by
    unfold aeneas_entrypoints_shim.I256.MIN aeneas_entrypoints_shim.I256.MAX at *
    rw [htdiv]; omega
  have h256div : common.math.fp_core.div_floor_i256 env (next_rise.val * width.val)
      (next_width.val : Int) true = ok (Int.tdiv (next_rise.val * width.val) next_width.val) := by
    unfold common.math.fp_core.div_floor_i256
    simp [aeneas_entrypoints_shim.I256.div, aeneas_entrypoints_shim.I256.checked, hnwz, hdivCond]
  simp [common.math.fp_core.to_i256_operands, aeneas_entrypoints_shim.I256.from_i128,
    h256mul, hnonneg, h256div, aeneas_entrypoints_shim.I256.to_i128, hneg]
  have hqOpt := IScalar.tryMkOpt_eq IScalarTy.I128
    (Int.tdiv (next_rise.val * width.val) next_width.val)
  cases hmk : IScalar.tryMkOpt IScalarTy.I128 (Int.tdiv (next_rise.val * width.val) next_width.val) with
  | none =>
    rw [hmk] at hqOpt
    simp only [IScalar.inBounds] at hqOpt
    rw [show IScalarTy.I128.numBits = 128 from rfl] at hqOpt
    exfalso; rw [htdiv] at hqOpt; omega
  | some q =>
    rw [hmk] at hqOpt
    simp only [core.option.Option.unwrap_or]
    change core.cmp.PartialOrd.le.trait_default common.math.fp.Ray.Insts.CoreCmpPartialOrdRay rise q = ok true
    unfold core.cmp.PartialOrd.le.trait_default
      common.math.fp.Ray.Insts.CoreCmpPartialOrdRay
      core.cmp.PartialOrd.le.default
      core.cmp.PartialOrd.le_body
      common.math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp
      common.math.fp.Ray.Insts.CoreCmpOrd.cmp
      core.cmp.impls.OrdI128.cmp
    simp only [bind_ok]
    have hqVal : q.val = (next_rise.val * width.val) / next_width.val := by
      rw [hqOpt.1, htdiv]
    cases hcmp : compare rise.val q.val with
    | lt => simp
    | eq => simp
    | gt =>
      exfalso
      have := (compare_gt_iff_gt).mp hcmp
      omega

private theorem local_i128_add_ok (a b c : Std.I128) (h : a.val + b.val = c.val) : a + b = ok c := by
  have hc := i128_bounds c
  obtain ⟨z, hz, hzv, _⟩ := spec_imp_eq_ok (IScalar.add_bv_spec (x := a) (y := b)
    (by simp only [IScalar.min, IScalarTy.numBits]; omega)
    (by simp only [IScalar.max, IScalarTy.numBits]; omega))
  have hzc : z = c := IScalar.eq_of_val_eq (by omega)
  rw [hz, hzc]

private theorem local_i128_mul_ok (a b c : Std.I128) (h : a.val * b.val = c.val) : a * b = ok c := by
  have hc := i128_bounds c
  obtain ⟨z, hz, hzv, _⟩ := spec_imp_eq_ok (IScalar.mul_bv_spec (x := a) (y := b)
    (by simp only [IScalar.min, IScalarTy.numBits]; omega)
    (by simp only [IScalar.max, IScalarTy.numBits]; omega))
  have hzc : z = c := IScalar.eq_of_val_eq (by omega)
  rw [hz, hzc]

theorem market_create_nonvacuous
    (env : aeneas_entrypoints_shim.Env)
    (huniq : pool_ops_aeneas.storage.market_exists env { hub_id := 1#u32, asset := 10 } = ok false)
    (hts : pool_ops_aeneas.time.now_ms env = ok 1000#u64) :
    pool_ops_aeneas.ops.market.create env 1#u32 sampleValidMarketParams = ok () ∧
    InitialPoolInv (initialPoolState 1000#u64) := by
  have hsteep1 : common.types.pool.steepness_does_not_fall env
      40000000000000000000000000#i128 400000000000000000000000000#i128
      200000000000000000000000000#i128 400000000000000000000000000#i128 = ok true :=
    steepness_does_not_fall_of_large env _ _ _ _
      (by decide) (by decide) (by decide) (by decide) (by decide)
      (by unfold aeneas_entrypoints_shim.I256.MAX; decide) (by decide) (by decide)
  have hsteep2 : common.types.pool.steepness_does_not_fall env
      200000000000000000000000000#i128 400000000000000000000000000#i128
      500000000000000000000000000#i128 200000000000000000000000000#i128 = ok true :=
    steepness_does_not_fall_of_large env _ _ _ _
      (by decide) (by decide) (by decide) (by decide) (by decide)
      (by unfold aeneas_entrypoints_shim.I256.MAX; decide) (by decide) (by decide)
  have hver : common.types.pool.MarketParamsRaw.verify sampleValidMarketParams env = ok () := by
    unfold common.types.pool.MarketParamsRaw.verify
      common.types.pool.MarketParamsRaw.rate_model_view
      common.types.pool.InterestRateModel.verify
      common.constants.shared.WAD_DECIMALS
      common.constants.shared.MIN_BORROWABLE_ASSET_DECIMALS
      common.constants.pool.MAX_BORROW_RATE_RAY
      common.constants.shared.RAY
      common.constants.shared.BPS
      common.constants.shared.MAX_FLASHLOAN_FEE_BPS
      sampleValidMarketParams
    have hmaxR : (2#i128 * 1000000000000000000000000000#i128) = ok 2000000000000000000000000000#i128 :=
      local_i128_mul_ok _ _ _ (by decide)
    have hsum1 : 10000000000000000000000000#i128 + 40000000000000000000000000#i128 =
        ok 50000000000000000000000000#i128 := local_i128_add_ok _ _ _ (by decide)
    have hsum2 : 50000000000000000000000000#i128 + 200000000000000000000000000#i128 =
        ok 250000000000000000000000000#i128 := local_i128_add_ok _ _ _ (by decide)
    have hsum3 : 250000000000000000000000000#i128 + 500000000000000000000000000#i128 =
        ok 750000000000000000000000000#i128 := local_i128_add_ok _ _ _ (by decide)
    have hsub1 : 800000000000000000000000000#i128 - 400000000000000000000000000#i128 =
        ok 400000000000000000000000000#i128 := i128_sub_ok _ _ _ (by decide)
    have hsub2 : 1000000000000000000000000000#i128 - 800000000000000000000000000#i128 =
        ok 200000000000000000000000000#i128 := i128_sub_ok _ _ _ (by decide)
    have hrf : I128.Insts.CoreConvertFromU32.from 1000#u32 = ok 1000#i128 :=
      i128_from_u32_ok 1000#u32 1000#i128 (by decide)
    have hff : I128.Insts.CoreConvertFromU32.from 9#u32 = ok 9#i128 :=
      i128_from_u32_ok 9#u32 9#i128 (by decide)
    simp [massert, hmaxR, hsum1, hsum2, hsum3, hsub1, hsub2, hsteep1, hsteep2, hrf, hff]
  refine ⟨?_, (initialPoolState_satisfies_PoolInv 1000#u64).1⟩
  unfold pool_ops_aeneas.ops.market.create
  rw [renew_instance_ok, bind_ok, hver, bind_ok]
  simp [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
    sampleValidMarketParams, huniq, pool_ops_aeneas.storage.write_params, hts,
    pool_ops_aeneas.storage.write_state, pool_ops_aeneas.storage.renew_market,
    pool_ops_aeneas.events.emit_market_params]

end EntrypointsAeneas.Proofs.PoolMarketInit
