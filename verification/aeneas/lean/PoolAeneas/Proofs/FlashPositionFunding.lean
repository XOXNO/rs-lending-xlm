import PoolAeneas.Proofs.StrategyOrigination
import PoolAeneas.Proofs.ValueCeiling

/-!
Source-level financial summary for the fee-free Pool funding leg used by the
Controller `flash_position` flow.

This theorem starts at extracted `ops.strategy.accounting`. It does not claim
that the public Pool Wasm selected `charge_fee = false`, transferred the
returned amount, or that the Controller callback supplied collateral. Those
remain linked Soroban obligations.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

namespace PoolAeneas.Proofs

/-- The exact cache write footprint returned by extracted strategy accounting. -/
def flashPositionFundingFrame (market : market_cache.Cache)
    (outcome : ops.strategy.StrategyOutcome) : market_cache.Cache :=
  { market with borrowed := outcome.cache.borrowed, revenue := outcome.cache.revenue, supplied := outcome.cache.supplied, cash := outcome.cache.cash }

/-- Exact Pool-side result of successful fee-free strategy funding. -/
structure FlashPositionFundingSummary
    (env : Env) (action : types.pool.PoolAction) (market : market_cache.Cache)
    (outcome : ops.strategy.StrategyOutcome) (mintedDebtShares : Int) : Prop where
  amountPositive : 0 < action.amount.val
  positionNonnegative : 0 ≤ action.position.scaled_amount.val
  representable :
    action.amount.val * 10^(27 - market.params.asset_decimals.val) < 2^127
  liquidationBufferPassed :
    ∃ u, guards.require_liquidation_buffer env market action.amount = ok u
  feeZero : outcome.fee.val = 0
  debtSharesCeilRounded :
    IsCeil (action.amount.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.borrow_index.val mintedDebtShares
  mintedPositive : 0 < mintedDebtShares
  positionDelta : outcome.mutation.position.scaled_amount.val =
    action.position.scaled_amount.val + mintedDebtShares
  actualGross : outcome.mutation.actual_amount = action.amount
  fundedGross : outcome.mutation.amount_received = action.amount
  marketIndex : outcome.mutation.market_index = indexOf market
  assetDecimals : outcome.mutation.asset_decimals = market.params.asset_decimals
  cacheInvariant : PoolInv outcome.cache
  debtDelta : outcome.cache.borrowed.val = market.borrowed.val + mintedDebtShares
  revenueUnchanged : outcome.cache.revenue = market.revenue
  suppliedUnchanged : outcome.cache.supplied = market.supplied
  cashDelta : outcome.cache.cash.val = market.cash.val - action.amount.val
  cacheFrame : outcome.cache = flashPositionFundingFrame market outcome
  custodyConserved : outcome.cache.cash.val + outcome.mutation.amount_received.val =
    market.cash.val
  debtReconciled : outcome.cache.borrowed.val -
      outcome.mutation.position.scaled_amount.val =
    market.borrowed.val - action.position.scaled_amount.val
  entryCeilingPassed :
    ∃ u, guards.require_within_entry_ceiling env outcome.cache = ok u
  valueCeiling : ValueCeil outcome.cache

/-- A successful extracted fee-free strategy call proves its own conversion
bound, mints exact ceiling-rounded debt, returns the gross amount in
`amount_received`, and books no protocol fee shares. -/
theorem flash_position_funding_summary
    (env : Env) (action : types.pool.PoolAction) (market : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok market)
    (invariant : PoolInv market) (params : ParamsOk market)
    (outcome : ops.strategy.StrategyOutcome)
    (accounted : ops.strategy.accounting env action false = ok outcome) :
    ∃ mintedDebtShares,
      FlashPositionFundingSummary env action market outcome mintedDebtShares := by
  have scaledFits := strategy_success_amount_fits env action false market synced
    (by have := params.1; omega) outcome accounted
  obtain ⟨amountPositive, positionNonnegative, liquidationBufferPassed, _, _,
    feeFree, minted, debtRounded, mintedPositive, positionDelta, actualGross,
    fundedAmount, marketIndex, assetDecimals, cacheInvariant, debtDelta, booking,
    cashDelta, cacheFrame, entryCeilingPassed⟩ :=
    strategy_accounting_spec env action false market synced invariant params scaledFits
      outcome accounted
  have feeZero : outcome.fee.val = 0 := feeFree rfl
  obtain ⟨booked, _, zeroBooking, revenueDelta, supplyDelta⟩ := booking
  have bookedZero : booked = 0 := zeroBooking feeZero
  have fundedGross : outcome.mutation.amount_received = action.amount := by
    apply IScalar.eq_of_val_eq
    rw [fundedAmount, feeZero, sub_zero]
  have revenueUnchanged : outcome.cache.revenue = market.revenue := by
    apply IScalar.eq_of_val_eq
    rw [revenueDelta, bookedZero, add_zero]
  have suppliedUnchanged : outcome.cache.supplied = market.supplied := by
    apply IScalar.eq_of_val_eq
    rw [supplyDelta, bookedZero, add_zero]
  have exactCash : outcome.cache.cash.val = market.cash.val - action.amount.val := by
    rw [cashDelta, feeZero, sub_zero]
  refine ⟨minted, {
    amountPositive := amountPositive
    positionNonnegative := positionNonnegative
    representable := scaledFits
    liquidationBufferPassed := by simpa using liquidationBufferPassed
    feeZero := feeZero
    debtSharesCeilRounded := debtRounded
    mintedPositive := mintedPositive
    positionDelta := positionDelta
    actualGross := actualGross
    fundedGross := fundedGross
    marketIndex := marketIndex
    assetDecimals := assetDecimals
    cacheInvariant := cacheInvariant
    debtDelta := debtDelta
    revenueUnchanged := revenueUnchanged
    suppliedUnchanged := suppliedUnchanged
    cashDelta := exactCash
    cacheFrame := by simpa [flashPositionFundingFrame] using cacheFrame
    custodyConserved := by rw [exactCash, fundedGross]; ring
    debtReconciled := by rw [debtDelta, positionDelta]; ring
    entryCeilingPassed := by simpa using entryCeilingPassed
    valueCeiling := ValueCeil.of_entry_guard env outcome.cache cacheInvariant
      entryCeilingPassed
  }⟩

end PoolAeneas.Proofs
