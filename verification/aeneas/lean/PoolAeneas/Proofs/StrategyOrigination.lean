import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

namespace PoolAeneas.Proofs

/-- The extracted fee-charging Pool leg used by Controller multiply first
    rounds the token fee half-up, with a one-unit minimum at a positive rate.
    It then floors the fee to supply shares and caps the booking at the
    signed share headroom. The same booked shares enter revenue and supply.
    This theorem describes successful accounting against a synced market. -/
theorem strategy_origination_fee_and_shares_exact
    (env : Env) (action : types.pool.PoolAction) (market : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok market)
    (invariant : PoolInv market) (params : ParamsOk market)
    (scaledFits : action.amount.val * 10^(27 - market.params.asset_decimals.val) < 2^127)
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

end PoolAeneas.Proofs
