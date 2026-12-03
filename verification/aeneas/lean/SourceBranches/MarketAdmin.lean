import PoolAeneas.Proofs.RatesAdmission
import PoolAeneas.Proofs.RatesCurve
import PoolAeneas.Proofs.Wrappers

open Aeneas Aeneas.Std Result
open pool_aeneas PoolAeneas.Proofs
open pool_aeneas.types.pool (InterestRateModel MarketParamsRaw)

set_option maxRecDepth 8192
set_option maxHeartbeats 1500000

namespace SourceBranches.MarketAdmin

/-- Distinguishes the rejected source checks even where Aeneas gives them
the same abstract assertion failure. Order follows the Rust verifier. -/
inductive Rejection where
  | assetDecimalsTooHigh | invalidFlashDecimals
  | baseRateNegative | slopeOutOfRange | maxRateBelowBase | maxRateTooHigh
  | sumSlopesExcess | midUtilizationNonpositive | optimalUtilizationOrder
  | optimalUtilizationTooHigh | maxUtilizationOutOfRange | nonmonotoneKinkSteepness
  | invalidReserveFactor | invalidFlashFee
  deriving DecidableEq

def firstRateRejection (m : InterestRateModel) : Option Rejection :=
  if ¬ (0 ≤ m.base_borrow_rate.val) then some .baseRateNegative
  else if ¬ (0 ≤ m.slope1.val) then some .slopeOutOfRange
  else if ¬ (0 ≤ m.slope2.val) then some .slopeOutOfRange
  else if ¬ (0 ≤ m.slope3.val) then some .slopeOutOfRange
  else if ¬ (m.slope1.val ≤ m.max_borrow_rate.val) then some .slopeOutOfRange
  else if ¬ (m.slope2.val ≤ m.max_borrow_rate.val) then some .slopeOutOfRange
  else if ¬ (m.slope3.val ≤ m.max_borrow_rate.val) then some .slopeOutOfRange
  else if ¬ (m.base_borrow_rate.val < m.max_borrow_rate.val) then some .maxRateBelowBase
  else if ¬ (m.max_borrow_rate.val ≤ 2 * 10^27) then some .maxRateTooHigh
  else if ¬ (m.base_borrow_rate.val + m.slope1.val + m.slope2.val + m.slope3.val ≤
      m.max_borrow_rate.val) then some .sumSlopesExcess
  else if ¬ (0 < m.mid_utilization.val) then some .midUtilizationNonpositive
  else if ¬ (m.mid_utilization.val < m.optimal_utilization.val) then some .optimalUtilizationOrder
  else if ¬ (m.optimal_utilization.val < 10^27) then some .optimalUtilizationTooHigh
  else if ¬ (m.optimal_utilization.val ≤ m.max_utilization.val) then some .maxUtilizationOutOfRange
  else if ¬ (m.max_utilization.val ≤ (10^27 : Int)) then some .maxUtilizationOutOfRange
  else
    let middleWidth := m.optimal_utilization.val - m.mid_utilization.val
    let topWidth := 10^27 - m.optimal_utilization.val
    if ¬ (m.slope1.val * middleWidth ≤ m.slope2.val * m.mid_utilization.val) then
      some .nonmonotoneKinkSteepness
    else if ¬ (m.slope2.val * topWidth ≤ m.slope3.val * middleWidth) then some .nonmonotoneKinkSteepness
    else if ¬ (m.reserve_factor.val < 10000) then some .invalidReserveFactor
    else if ¬ (m.flashloan_fee.val ≤ 500) then some .invalidFlashFee
    else none

private def rateModel (p : MarketParamsRaw) : InterestRateModel :=
  { max_borrow_rate := p.max_borrow_rate, base_borrow_rate := p.base_borrow_rate,
    slope1 := p.slope1, slope2 := p.slope2, slope3 := p.slope3,
    mid_utilization := p.mid_utilization, optimal_utilization := p.optimal_utilization,
    max_utilization := p.max_utilization, reserve_factor := p.reserve_factor,
    is_flashloanable := p.is_flashloanable, flashloan_fee := p.flashloan_fee }

def firstRejection (p : MarketParamsRaw) : Option Rejection :=
  if ¬ (p.asset_decimals.val ≤ 18) then some .assetDecimalsTooHigh
  else if ¬ (p.is_flashloanable = false ∨ 3 ≤ p.asset_decimals.val) then some .invalidFlashDecimals
  else firstRateRejection (rateModel p)

def validationResult : Option Rejection → Result Unit
  | none => ok ()
  | some _ => fail .assertionFailure

private theorem steepness_exact (env : aeneas_pool_shim.Env) (rise width nextRise nextWidth : I128)
    (nonnegative : 0 ≤ rise.val) (positive : 0 < nextWidth.val) :
    types.pool.steepness_does_not_fall env rise width nextRise nextWidth =
      ok (decide (rise.val * nextWidth.val ≤ nextRise.val * width.val)) := by
  obtain ⟨floor, computed, comparison⟩ :=
    spec_imp_eq_ok (steepness_kernel_exact env rise width nextRise nextWidth nonnegative positive)
  simp only [types.pool.steepness_does_not_fall, ray_from_same, bind_ok,
    math.fp.Ray.mul_ray_ratio_floor_saturating, computed, ray_le_eq,
    comparison]

private theorem u32_to_i128 (n : U32) :
    ∃ cast, I128.Insts.CoreConvertFromU32.from n = ok cast ∧ cast.val = n.val := by
  simp only [I128.Insts.CoreConvertFromU32.from, IScalar.tryMk]
  have bounded := U32.lt_succ_max n
  generalize castValue : (n.val : Int) = value
  have accepted := IScalar.tryMkOpt_eq IScalarTy.I128 value
  cases chosen : IScalar.tryMkOpt IScalarTy.I128 value with
  | none =>
    rw [chosen] at accepted
    exfalso
    apply accepted
    simp only [IScalar.inBounds, IScalarTy.numBits]
    omega
  | some cast =>
    rw [chosen] at accepted
    exact ⟨cast, rfl, accepted.1⟩

private theorem add_fits {a b : I128} (lo : -2^127 ≤ a.val + b.val) (hi : a.val + b.val < 2^127) :
    ∃ sum, a + b = ok sum ∧ sum.val = a.val + b.val :=
  spec_imp_eq_ok (I128.add_spec (by rw [I128.min_eq]; omega) (by rw [I128.max_eq]; omega))

private theorem sub_fits {a b : I128} (lo : -2^127 ≤ a.val - b.val) (hi : a.val - b.val < 2^127) :
    ∃ diff, a - b = ok diff ∧ diff.val = a.val - b.val :=
  spec_imp_eq_ok (I128.sub_spec (by rw [I128.min_eq]; omega) (by rw [I128.max_eq]; omega))

private theorem rate_verify_eq (env : aeneas_pool_shim.Env) (m : InterestRateModel) :
    m.verify env = validationResult (firstRateRejection m) := by
  have ray : constants.shared.RAY.val = (10^27 : Int) := by unfold constants.shared.RAY; rfl
  have two : (2#i128).val = (2 : Int) := rfl
  have capSpec : constants.pool.MAX_BORROW_RATE_RAY ⦃ r => r.val = 2 * 10^27 ⦄ := by
    unfold constants.pool.MAX_BORROW_RATE_RAY
    have result := I128.mul_spec (x := 2#i128) (y := constants.shared.RAY)
      (by rw [I128.min_eq, ray, two]; norm_num) (by rw [I128.max_eq, ray, two]; norm_num)
    simpa only [ray, two] using result
  obtain ⟨cap, computedCap, capValue⟩ := spec_imp_eq_ok capSpec
  unfold InterestRateModel.verify firstRateRejection
  simp only [computedCap, bind_ok, IScalar.le_equiv, IScalar.lt_equiv, gt_iff_lt, ge_iff_le, not_lt,
    show (0#i128).val = (0 : Int) from rfl]
  by_cases base : 0 ≤ m.base_borrow_rate.val
  swap
  · simp [massert, base, validationResult]
  simp only [base, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases slope1Nonnegative : 0 ≤ m.slope1.val
  swap
  · simp [massert, slope1Nonnegative, validationResult]
  simp only [slope1Nonnegative, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases slope2Nonnegative : 0 ≤ m.slope2.val
  swap
  · simp [massert, slope2Nonnegative, validationResult]
  simp only [slope2Nonnegative, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases slope3Nonnegative : 0 ≤ m.slope3.val
  swap
  · simp [massert, slope3Nonnegative, validationResult]
  simp only [slope3Nonnegative, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases slope1Capped : m.slope1.val ≤ m.max_borrow_rate.val
  swap
  · simp [massert, slope1Capped, validationResult]
  simp only [slope1Capped, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases slope2Capped : m.slope2.val ≤ m.max_borrow_rate.val
  swap
  · simp [massert, slope2Capped, validationResult]
  simp only [slope2Capped, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases slope3Capped : m.slope3.val ≤ m.max_borrow_rate.val
  swap
  · simp [massert, slope3Capped, validationResult]
  simp only [slope3Capped, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases aboveBase : m.base_borrow_rate.val < m.max_borrow_rate.val
  swap
  · simp [massert, aboveBase, le_of_not_gt aboveBase, validationResult]
  simp only [aboveBase, not_le_of_gt aboveBase, massert_True, bind_ok, ↓reduceIte]
  rw [capValue]
  by_cases capped : m.max_borrow_rate.val ≤ 2 * 10^27
  swap
  · simp only [massert, capped, not_false_eq_true, ↓reduceIte, bind_fail, validationResult]
  simp only [capped, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  obtain ⟨s1, add1, value1⟩ := add_fits (a := m.base_borrow_rate) (b := m.slope1)
    (by omega) (by omega)
  obtain ⟨s2, add2, value2⟩ := add_fits (a := s1) (b := m.slope2) (by omega) (by omega)
  obtain ⟨sum, add3, value3⟩ := add_fits (a := s2) (b := m.slope3) (by omega) (by omega)
  simp only [add1, add2, add3, bind_ok, value3, value2, value1]
  by_cases sumBound : m.base_borrow_rate.val + m.slope1.val + m.slope2.val + m.slope3.val ≤
      m.max_borrow_rate.val
  swap
  · simp [massert, sumBound, validationResult]
  simp only [sumBound, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases mid : 0 < m.mid_utilization.val
  swap
  · simp [massert, mid, le_of_not_gt mid, validationResult]
  simp only [mid, not_le_of_gt mid, massert_True, bind_ok, ↓reduceIte]
  by_cases optimal : m.mid_utilization.val < m.optimal_utilization.val
  swap
  · simp [massert, optimal, le_of_not_gt optimal, validationResult]
  simp only [optimal, not_le_of_gt optimal, massert_True, bind_ok, ↓reduceIte]
  rw [ray]
  by_cases belowRay : m.optimal_utilization.val < (10^27 : Int)
  swap
  · simp only [massert, belowRay, le_of_not_gt belowRay, ↓reduceIte, bind_fail, validationResult]
  simp only [belowRay, not_le_of_gt belowRay, massert_True, bind_ok, ↓reduceIte]
  by_cases maxUtilAboveOptimal : m.optimal_utilization.val ≤ m.max_utilization.val
  swap
  · simp [massert, maxUtilAboveOptimal, validationResult]
  simp only [maxUtilAboveOptimal, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases maxUtilCapped : m.max_utilization.val ≤ (10^27 : Int)
  swap
  · simp only [massert, maxUtilCapped, not_false_eq_true, ↓reduceIte, bind_fail, validationResult]
  simp only [maxUtilCapped, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  obtain ⟨middleWidth, subMiddle, middle⟩ :=
    sub_fits (a := m.optimal_utilization) (b := m.mid_utilization) (by omega) (by omega)
  obtain ⟨topWidth, subTop, top⟩ :=
    sub_fits (a := constants.shared.RAY) (b := m.optimal_utilization) (by omega) (by omega)
  rw [ray] at top
  simp only [subMiddle, subTop, bind_ok,
    steepness_exact env m.slope1 m.mid_utilization m.slope2 middleWidth slope1Nonnegative (by omega),
    steepness_exact env m.slope2 middleWidth m.slope3 topWidth slope2Nonnegative (by omega),
    decide_eq_true_eq, middle, top]
  by_cases middleKink : m.slope1.val * (m.optimal_utilization.val - m.mid_utilization.val) ≤
      m.slope2.val * m.mid_utilization.val
  swap
  · simp [massert, middleKink, validationResult]
  simp only [middleKink, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  by_cases topKink : m.slope2.val * (10^27 - m.optimal_utilization.val) ≤
      m.slope3.val * (m.optimal_utilization.val - m.mid_utilization.val)
  swap
  · simp only [massert, topKink, not_false_eq_true, ↓reduceIte, bind_fail, validationResult]
  simp only [topKink, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  obtain ⟨reserve, reserveCast, reserveValue⟩ := u32_to_i128 m.reserve_factor
  obtain ⟨fee, feeCast, feeValue⟩ := u32_to_i128 m.flashloan_fee
  simp only [reserveCast, feeCast, bind_ok, reserveValue, feeValue,
    show constants.shared.BPS.val = (10000 : Int) by unfold constants.shared.BPS; rfl,
    show constants.shared.MAX_FLASHLOAN_FEE_BPS.val = (500 : Int) by
      unfold constants.shared.MAX_FLASHLOAN_FEE_BPS; rfl]
  by_cases reserveBound : m.reserve_factor.val < 10000
  · by_cases feeBound : m.flashloan_fee.val ≤ 500 <;>
      simp [massert, reserveBound, not_le_of_gt reserveBound, feeBound, validationResult]
  · simp [massert, reserveBound, le_of_not_gt reserveBound, validationResult]

/-- Every generated parameter validation returns the outcome of the ordered
checks. Numeric bounds and kink steepness refer to mathematical integers. -/
def verifyParams : Prop :=
  ∀ env (params : MarketParamsRaw), params.verify env = validationResult (firstRejection params)

theorem verify_params : verifyParams := by
  intro env params
  unfold MarketParamsRaw.verify firstRejection
  have wad : constants.shared.WAD_DECIMALS.val = 18 := by unfold constants.shared.WAD_DECIMALS; rfl
  have minFlash : constants.shared.MIN_BORROWABLE_ASSET_DECIMALS.val = 3 := by
    unfold constants.shared.MIN_BORROWABLE_ASSET_DECIMALS
    rfl
  simp only [UScalar.le_equiv, wad]
  by_cases decimals : params.asset_decimals.val ≤ 18
  swap
  · simp [massert, decimals, validationResult]
  simp only [decimals, massert_True, bind_ok, not_true_eq_false, ↓reduceIte]
  have view : params.rate_model_view = ok (rateModel params) := rfl
  cases params.is_flashloanable with
  | false => simp [massert, view, rate_verify_eq]
  | true =>
    by_cases enough : 3 ≤ params.asset_decimals.val <;>
      simp [massert, minFlash, enough, view, rate_verify_eq, validationResult]

private theorem accepted_guard {guard : Prop} [Decidable guard]
    {reason : Rejection} {remaining : Option Rejection} :
    ((if ¬ guard then some reason else remaining) = none) ↔
      guard ∧ remaining = none := by
  by_cases valid : guard <;> simp [valid]

/-- Connect successful production parameter validation to the typed
input invariant required by the Pool's interest accrual theorems. -/
theorem verified_params_admit_accrual {env : aeneas_pool_shim.Env} {raw : MarketParamsRaw}
    (verified : raw.verify env = ok ()) :
    ∃ params, types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from raw = ok params ∧
      PoolAeneas.RatesProofs.ValidRateModel params ∧
      params.asset_decimals.val ≤ 18 ∧ params.flashloan_fee.val ≤ 500 := by
  have accepted : firstRejection raw = none := by
    rw [verify_params env raw] at verified
    cases outcome : firstRejection raw with
    | none => rfl
    | some rejection => simp [outcome, validationResult] at verified
  obtain ⟨reserve, reserveCast, reserveValue⟩ := u32_to_i128 raw.reserve_factor
  simp only [types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from,
    ray_from_same, bind_ok, reserveCast, bps_from_same,
    aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, ok.injEq]
  refine ⟨_, rfl, ?_⟩
  simp only [firstRejection, accepted_guard] at accepted
  obtain ⟨decimals, _, rates⟩ := accepted
  simp only [firstRateRejection, accepted_guard] at rates
  simp only [rateModel] at rates
  refine ⟨⟨?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_, ?_⟩, ?_, ?_⟩ <;>
    (try simp only [reserveValue]) <;> omega

private def validExample : MarketParamsRaw :=
  { asset_id := 0, asset_decimals := 18#u32, max_borrow_rate := 6#i128,
    base_borrow_rate := 0#i128, slope1 := 0#i128, slope2 := 0#i128, slope3 := 0#i128,
    mid_utilization := 1#i128, optimal_utilization := 2#i128, max_utilization := 3#i128,
    reserve_factor := 0#u32, is_flashloanable := true, flashloan_fee := 500#u32 }

/-- The admitted fixture and each first rejection are realizable at this
parameter boundary. Both kink comparisons have a rejecting example. -/
example :
    [
      (validExample, none),
      ({ validExample with asset_decimals := 19#u32 }, some Rejection.assetDecimalsTooHigh),
      ({ validExample with asset_decimals := 2#u32 }, some Rejection.invalidFlashDecimals),
      ({ validExample with base_borrow_rate := (-1)#i128 }, some Rejection.baseRateNegative),
      ({ validExample with slope1 := 7#i128 }, some Rejection.slopeOutOfRange),
      ({ validExample with base_borrow_rate := 6#i128 }, some Rejection.maxRateBelowBase),
      ({ validExample with max_borrow_rate := 2000000000000000000000000001#i128 }, some Rejection.maxRateTooHigh),
      ({ validExample with slope1 := 6#i128, slope2 := 1#i128 }, some Rejection.sumSlopesExcess),
      ({ validExample with mid_utilization := 0#i128 }, some Rejection.midUtilizationNonpositive),
      ({ validExample with optimal_utilization := 1#i128 }, some Rejection.optimalUtilizationOrder),
      ({ validExample with optimal_utilization := 1000000000000000000000000000#i128 },
        some Rejection.optimalUtilizationTooHigh),
      ({ validExample with max_utilization := 1#i128 }, some Rejection.maxUtilizationOutOfRange),
      ({ validExample with slope1 := 1#i128 }, some Rejection.nonmonotoneKinkSteepness),
      ({ validExample with slope2 := 1#i128 }, some Rejection.nonmonotoneKinkSteepness),
      ({ validExample with reserve_factor := 10000#u32 }, some Rejection.invalidReserveFactor),
      ({ validExample with flashloan_fee := 501#u32 }, some Rejection.invalidFlashFee)
    ].all (fun (params, expected) => decide (firstRejection params = expected)) = true := by decide

end SourceBranches.MarketAdmin
