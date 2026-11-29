import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

set_option maxRecDepth 20000

namespace PoolAeneas.Proofs

private theorem decimal_upscale_power_exists (decimals : Std.U32) :
    ∃ p, UScalar.tryMkOpt .U32 (27 - decimals.val) = some p ∧ p.val = 27 - decimals.val := by
  have accepted := UScalar.tryMkOpt_eq .U32 (27 - decimals.val)
  cases result : UScalar.tryMkOpt .U32 (27 - decimals.val) with
  | none =>
    rw [result] at accepted
    exact (accepted (by simp [UScalarTy.numBits]; omega)).elim
  | some p =>
    rw [result] at accepted
    exact ⟨p, rfl, accepted.1⟩

private theorem decimal_upscale_factor_exists (power : Std.U32) (bounded : power.val ≤ 27) :
    ∃ factor, IScalar.tryMkOpt .I128 (10^power.val) = some factor ∧ factor.val = 10^power.val := by
  generalize powered : (10 : Int)^power.val = n
  have accepted := IScalar.tryMkOpt_eq .I128 n
  cases result : IScalar.tryMkOpt .I128 n with
  | none =>
    rw [result] at accepted
    have under : (10 : Int)^power.val ≤ 10^27 := pow_le_pow_right₀ (by norm_num) bounded
    have positive : 0 < (10 : Int)^power.val := by positivity
    apply (accepted ?_).elim
    simp only [IScalar.inBounds, IScalarTy.numBits]
    rw [← powered]
    have limit : (10 : Int)^27 < 2^127 := by norm_num
    norm_num
    constructor <;> linarith
  | some factor =>
    rw [result] at accepted
    exact ⟨factor, rfl, accepted.1⟩

/-- When asset decimals are below 27, successful scaling is exact. The
    extracted checked multiplication certifies the signed i128 bounds. -/
theorem from_asset_returned_exact_within_i128 (env : Env) (amount : Std.I128) (decimals : Std.U32)
    (decimalsBelowRay : decimals.val < 27) (ray : math.fp.Ray)
    (converted : math.fp.Ray.from_asset env amount decimals = ok ray) :
    ray.val = amount.val * 10^(27 - decimals.val) ∧
      -2^127 ≤ amount.val * 10^(27 - decimals.val) ∧ amount.val * 10^(27 - decimals.val) < 2^127 := by
  have asRay : constants.shared.RAY_DECIMALS = 27#u32 := by
    unfold constants.shared.RAY_DECIMALS
    rfl
  have neq : ¬ decimals = 27#u32 := by
    intro h
    rw [h] at decimalsBelowRay
    simp at decimalsBelowRay
  have increase : 27#u32 > decimals := by
    simp only [gt_iff_lt, UScalar.lt_equiv]
    simpa using decimalsBelowRay
  have rayDecimals : (27#u32).val = 27 := by simp
  have ten : (10#i128).val = 10 := by simp
  have decimalsAtMostRay : decimals.val ≤ 27 := by omega
  obtain ⟨power, selectedPower, powerValue⟩ := decimal_upscale_power_exists decimals
  obtain ⟨factor, selectedFactor, factorValue⟩ := decimal_upscale_factor_exists power (by omega)
  unfold math.fp.Ray.from_asset math.fp_core.rescale_half_up math.fp_core.rescale at converted
  rw [asRay] at converted
  simp only [neq, increase, ↓reduceIte, core.num.U32.abs_diff, rayDecimals, decimalsAtMostRay,
    UScalar.tryMk, selectedPower, Result.ofOption, bind_ok, core.num.I128.checked_pow, ten, selectedFactor,
    core.option.Option.and_then,
    math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once] at converted
  rw [show I128.checked_mul amount factor = core.num.checked_mul_IScalar amount factor from rfl] at converted
  have multiplication := core.num.checked_mul_IScalar_bv_spec amount factor
  cases product : core.num.checked_mul_IScalar amount factor with
  | none =>
    simp only [product, core.option.Option.unwrap_or_else,
      math.fp_core.rescale.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once, bind_fail] at converted
    exact (fail_not_ok converted).elim
  | some value =>
    rw [product] at multiplication
    simp only [product, core.option.Option.unwrap_or_else, bind_ok, ok.injEq] at converted
    have exactProduct := multiplication.2.2.1
    rw [factorValue, powerValue, converted] at exactProduct
    refine ⟨exactProduct, ?_⟩
    rw [← exactProduct]
    exact i128_bounds ray

/-- A successful extracted debt mint establishes the representability of the
    original token amount in RAY before computing the ceiling division. -/
theorem mint_debt_success_amount_fits
    (env : Env) (market : market_cache.Cache) (position : math.fp.Ray) (amount : Std.I128)
    (decimalsBelowRay : market.params.asset_decimals.val < 27)
    (next : market_cache.Cache) (nextPosition : math.fp.Ray)
    (minted : ops.borrow.mint_debt env market position amount = ok (next, nextPosition)) :
    amount.val * 10^(27 - market.params.asset_decimals.val) < 2^127 := by
  unfold ops.borrow.mint_debt at minted
  obtain ⟨_, _, minted⟩ := bind_eq_ok minted
  obtain ⟨_, _, minted⟩ := bind_eq_ok minted
  obtain ⟨_, _, minted⟩ := bind_eq_ok minted
  obtain ⟨_, scaled, _⟩ := bind_eq_ok minted
  unfold market_cache.scale.Cache.calculate_scaled_borrow rates.scaling.calculate_scaled_borrow at scaled
  obtain ⟨ray, converted, _⟩ := bind_eq_ok scaled
  exact (from_asset_returned_exact_within_i128 market.env amount market.params.asset_decimals
    decimalsBelowRay ray converted).2.2

/-- The extracted fee-charging Pool leg used by Controller multiply first
    rounds the token fee half-up, with a one-unit minimum at a positive rate.
    It then floors the fee to supply shares and caps the booking at the
    signed share headroom. The same booked shares enter revenue and supply.
    Successful minting establishes that the gross amount fits the asset-to-RAY
    conversion. The market must be synced with admitted decimals and indices. -/
theorem strategy_origination_fee_and_shares_exact
    (env : Env) (action : types.pool.PoolAction) (market : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok market)
    (invariant : PoolInv market) (params : ParamsOk market)
    (outcome : ops.strategy.StrategyOutcome)
    (accounted : ops.strategy.accounting env action true = ok outcome) :
    ∃ feeRounded shareFloor booked : Int,
      IsHalfUp (action.amount.val * market.params.flashloan_fee.val) 10000 feeRounded ∧
      outcome.fee.val = (if (0 : Int) < market.params.flashloan_fee.val ∧ feeRounded = 0 then 1 else feeRounded) ∧
      IsFloor (outcome.fee.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
        market.supply_index.val shareFloor ∧
      booked = min shareFloor (2^127 - 1 - market.supplied.val) ∧
      0 ≤ booked ∧
      outcome.cache.revenue.val = market.revenue.val + booked ∧
      outcome.cache.supplied.val = market.supplied.val + booked := by
  obtain ⟨decimals, rateBound⟩ := params
  unfold ops.strategy.accounting at accounted
  obtain ⟨_, validatedAmount, accounted⟩ := bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := bind_eq_ok accounted
  have nonneg := nonneg_of_ok _ _ _ validatedAmount
  obtain ⟨cache, renewed, accounted⟩ := bind_eq_ok accounted
  have loaded := renewed_market_ok env _ cache renewed
  rw [synced] at loaded
  simp only [ok.injEq] at loaded
  subst loaded
  obtain ⟨fee, feeChecked, accounted⟩ := bind_eq_ok accounted
  rw [ray_from_same, bind_ok] at accounted
  obtain ⟨⟨debtCache, position⟩, minted, accounted⟩ := bind_eq_ok accounted
  have scaledFits := mint_debt_success_amount_fits env market _ action.amount (by omega) debtCache position minted
  simp only [market_cache.Cache.impl.params, bind_ok] at accounted
  obtain ⟨feeRay, converted, accounted⟩ := bind_eq_ok accounted
  obtain ⟨feeCache, bookedFee, accounted⟩ := bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := bind_eq_ok accounted
  obtain ⟨sent, _, accounted⟩ := bind_eq_ok accounted
  obtain ⟨finalCache, debited, accounted⟩ := bind_eq_ok accounted
  rw [commit_eq, bind_ok, strategy_mutation_eq, bind_ok, ok.injEq] at accounted
  subst accounted
  dsimp only
  obtain ⟨feeNonneg, feeBound, _, feeShape⟩ :=
    compute_fee_ok env market _ true nonneg (by omega) fee feeChecked
  obtain ⟨feeRounded, roundedFee, exactFee⟩ := feeShape rfl
  obtain ⟨_, _, _, _, _, _, _, _, debtShares, _, debtShape, _⟩ :=
    mint_debt_ok env market _ _ invariant decimals scaledFits debtCache position minted
  have sameParams : debtCache.params = market.params := by rw [debtShape]
  have sameIndex : debtCache.supply_index = market.supply_index := by rw [debtShape]
  have sameSupply : debtCache.supplied = market.supplied := by rw [debtShape]
  have sameRevenue : debtCache.revenue = market.revenue := by rw [debtShape]
  rw [sameParams] at converted
  have scaleNonneg : (0 : Int) ≤ 10^(27 - market.params.asset_decimals.val) := by positivity
  have scaledFeeBound := mul_le_mul_of_nonneg_right feeBound scaleNonneg
  have scaledFeeNonneg := mul_nonneg feeNonneg scaleNonneg
  have exactRay := spec_ok_eq (from_asset_spec env fee market.params.asset_decimals (by omega)
    ⟨by omega, by omega⟩) converted
  have indexPositive : 0 < debtCache.supply_index.val := by rw [sameIndex]; exact invariant.si_pos
  obtain ⟨_, zeroBooking, positiveBooking⟩ := spec_ok_eq (add_protocol_revenue_spec debtCache feeRay
    debtShares indexPositive (by rw [exactRay]; positivity)) bookedFee
  let shareFloor := (feeRay.val * 10^27) / debtCache.supply_index.val
  have floorSpec : IsFloor (feeRay.val * 10^27) debtCache.supply_index.val shareFloor :=
    isFloor_ediv _ _ indexPositive
  have shareSpec : IsFloor (fee.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.supply_index.val shareFloor := by
    rw [← exactRay, ← sameIndex]
    exact floorSpec
  obtain ⟨_, _, debitShape⟩ := (debit_cash_spec feeCache sent).2 finalCache debited
  have supplyNonneg : 0 ≤ market.supplied.val := by
    obtain ⟨nonnegRevenue, revenueBound, _⟩ := invariant.shares
    omega
  have headroomNonneg : 0 ≤ 2^127 - 1 - market.supplied.val := by
    have bounds := i128_bounds market.supplied
    omega
  by_cases zeroFee : feeRay.val = 0
  · have floorZero : shareFloor = 0 := by simp [shareFloor, zeroFee]
    have feeCacheEq := zeroBooking zeroFee
    refine ⟨feeRounded, shareFloor, 0, roundedFee, exactFee, shareSpec, ?_, by omega, ?_, ?_⟩
    · rw [floorZero, min_eq_left headroomNonneg]
    · rw [debitShape, feeCacheEq, sameRevenue]
      omega
    · rw [debitShape, feeCacheEq, sameSupply]
      omega
  · obtain ⟨booked, nonnegative, bookingRule, revenue, supply, _⟩ := positiveBooking zeroFee
    have booking := bookingRule shareFloor floorSpec
    rw [sameSupply] at booking
    have clamp : min (2^127 - 1) (2^127 - 1 - market.supplied.val) =
        2^127 - 1 - market.supplied.val := min_eq_right (by omega)
    rw [min_comm (2^127 - 1) shareFloor, min_assoc, clamp] at booking
    refine ⟨feeRounded, shareFloor, booked, roundedFee, exactFee, shareSpec, booking, nonnegative, ?_, ?_⟩
    · rw [debitShape, revenue, sameRevenue]
    · rw [debitShape, supply, sameSupply]

/-- Successful extracted strategy accounting admits the gross amount in
    the checked asset-to-RAY conversion used by the debt mint. -/
theorem strategy_success_amount_fits
    (env : Env) (action : types.pool.PoolAction) (charge : Bool) (market : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok market)
    (decimalsBelowRay : market.params.asset_decimals.val < 27)
    (outcome : ops.strategy.StrategyOutcome)
    (accounted : ops.strategy.accounting env action charge = ok outcome) :
    action.amount.val * 10^(27 - market.params.asset_decimals.val) < 2^127 := by
  unfold ops.strategy.accounting at accounted
  obtain ⟨_, _, accounted⟩ := bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := bind_eq_ok accounted
  obtain ⟨cache, renewed, accounted⟩ := bind_eq_ok accounted
  have loaded := renewed_market_ok env _ cache renewed
  rw [synced] at loaded
  simp only [ok.injEq] at loaded
  subst loaded
  obtain ⟨_, _, accounted⟩ := bind_eq_ok accounted
  rw [ray_from_same, bind_ok] at accounted
  obtain ⟨⟨next, nextPosition⟩, minted, _⟩ := bind_eq_ok accounted
  exact mint_debt_success_amount_fits env market _ action.amount decimalsBelowRay next nextPosition minted

/-- The fee-charging strategy sends the gross amount at a zero rate.
    Revenue and supplied shares stay fixed, and the gross payout is exactly
    the synced Pool cash debit. The successful source call supplies all
    representability conditions on the gross amount. -/
theorem strategy_zero_origination_rate_preserves_fee_fields
    (env : Env) (action : types.pool.PoolAction) (market : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok market)
    (invariant : PoolInv market) (params : ParamsOk market)
    (zeroRate : market.params.flashloan_fee.val = 0)
    (outcome : ops.strategy.StrategyOutcome)
    (accounted : ops.strategy.accounting env action true = ok outcome) :
    outcome.fee.val = 0 ∧
      outcome.mutation.amount_received.val = action.amount.val ∧
      outcome.cache.revenue.val = market.revenue.val ∧ outcome.cache.supplied.val = market.supplied.val ∧
      outcome.cache.cash.val = market.cash.val - action.amount.val := by
  have fits := strategy_success_amount_fits env action true market synced
    (by have := params.1; omega) outcome accounted
  obtain ⟨feeRounded, _, _, rounding, exactFee, _, _, _, _, _⟩ :=
    strategy_origination_fee_and_shares_exact env action market synced invariant params outcome accounted
  have roundsToZero : IsHalfUp (action.amount.val * market.params.flashloan_fee.val) 10000 0 := by
    rw [zeroRate]
    norm_num [IsHalfUp]
  have roundedZero := IsHalfUp.unique (by norm_num) rounding roundsToZero
  have feeZero : outcome.fee.val = 0 := by simp [exactFee, zeroRate, roundedZero]
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, payout, _, _, _, _, booking, cash, _⟩ :=
    strategy_accounting_spec env action true market synced invariant params fits outcome accounted
  obtain ⟨booked, _, zeroBooking, revenue, supply⟩ := booking
  have noBooking := zeroBooking feeZero
  exact ⟨feeZero, by omega, by omega, by omega, by omega⟩

end PoolAeneas.Proofs
