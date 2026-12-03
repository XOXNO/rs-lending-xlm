import PoolAeneas.Proofs.FlashPositionFunding

/-!
Per-collateral Aeneas composition for `flash_position`.

The Controller may accept several callback collateral assets. This theorem
composes the fee-free debt funding theorem with one positive measured
collateral deposit. A later Controller/Soroban theorem must fold this result
over the decoded collateral vector and prove the balance measurement, minimum,
authorization, ownership, persistence, final risk checks, and outer rollback.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

namespace PoolAeneas.Proofs

/-- Exact destination-cache footprint of one successful collateral supply. -/
def flashPositionCollateralFrame (market destination : market_cache.Cache) :
    market_cache.Cache :=
  { market with supplied := destination.supplied, cash := destination.cash }

/-- Financial result for fee-free funding plus one measured collateral leg. -/
structure FlashPositionSingleCollateralSummary
    (fundingEnv depositEnv : Env) (funding : types.pool.PoolAction)
    (fundingMarket : market_cache.Cache) (funded : ops.strategy.StrategyOutcome)
    (mintedDebtShares : Int) (measuredCollateral : Int)
    (deposit : types.pool.PoolSupplyEntry) (depositMarket : market_cache.Cache)
    (deposited : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (mintedSupplyShares : Int) (destinationCache : market_cache.Cache) : Prop where
  fundingOpened :
    FlashPositionFundingSummary fundingEnv funding fundingMarket funded mintedDebtShares
  sameMarketHandoff :
    deposit.action.hub_asset = funding.hub_asset → depositMarket = funded.cache
  measuredCollateralPositive : 0 < measuredCollateral
  depositAmountMatchesMeasured : deposit.action.amount.val = measuredCollateral
  depositPositionNonnegative : 0 ≤ deposit.action.position.scaled_amount.val
  supplySharesFloorRounded :
    IsFloor (measuredCollateral *
        10^(27 - depositMarket.params.asset_decimals.val) * 10^27)
      depositMarket.supply_index.val mintedSupplyShares
  mintedSupplyPositive : 0 < mintedSupplyShares
  destinationPositionDelta : deposited.1.position.scaled_amount.val =
    deposit.action.position.scaled_amount.val + mintedSupplyShares
  destinationActualAmount : deposited.1.actual_amount = deposit.action.amount
  destinationMarketIndex : deposited.1.market_index = indexOf depositMarket
  destinationAssetDecimals :
    deposited.1.asset_decimals = depositMarket.params.asset_decimals
  destinationSnapshot : deposited.2 = snapOf destinationCache
  destinationInvariant : PoolInv destinationCache
  destinationSupplyDelta : destinationCache.supplied.val =
    depositMarket.supplied.val + mintedSupplyShares
  destinationCashDelta : destinationCache.cash.val =
    depositMarket.cash.val + measuredCollateral
  destinationCacheFrame :
    destinationCache = flashPositionCollateralFrame depositMarket destinationCache
  supplyReconciled : destinationCache.supplied.val -
      deposited.1.position.scaled_amount.val =
    depositMarket.supplied.val - deposit.action.position.scaled_amount.val
  destinationEntryCeilingPassed :
    ∃ u, guards.require_within_entry_ceiling depositEnv destinationCache = ok u
  destinationValueCeiling : ValueCeil destinationCache
  sameMarketCashDelta : deposit.action.hub_asset = funding.hub_asset →
    destinationCache.cash.val =
      fundingMarket.cash.val - funding.amount.val + measuredCollateral
  sameMarketDebtDelta : deposit.action.hub_asset = funding.hub_asset →
    destinationCache.borrowed.val =
      fundingMarket.borrowed.val + mintedDebtShares
  sameMarketSupplyDelta : deposit.action.hub_asset = funding.hub_asset →
    destinationCache.supplied.val =
      fundingMarket.supplied.val + mintedSupplyShares
  sameMarketRevenueUnchanged : deposit.action.hub_asset = funding.hub_asset →
    destinationCache.revenue = fundingMarket.revenue

/-- Compose a successful fee-free funding leg with one positive callback
receipt that the Controller supplies in full. The callback receipt equality is
explicit because it is external to Pool arithmetic. -/
theorem flash_position_single_collateral_summary
    (fundingEnv depositEnv : Env) (funding : types.pool.PoolAction)
    (fundingMarket : market_cache.Cache)
    (fundingSynced : ops.synced_market fundingEnv funding.hub_asset = ok fundingMarket)
    (fundingInvariant : PoolInv fundingMarket) (fundingParams : ParamsOk fundingMarket)
    (funded : ops.strategy.StrategyOutcome)
    (fundingOK : ops.strategy.accounting fundingEnv funding false = ok funded)
    (measuredCollateral : Int) (measuredPositive : 0 < measuredCollateral)
    (deposit : types.pool.PoolSupplyEntry) (depositMarket : market_cache.Cache)
    (depositSynced :
      ops.synced_market depositEnv deposit.action.hub_asset = ok depositMarket)
    (sameMarketHandoff :
      deposit.action.hub_asset = funding.hub_asset → depositMarket = funded.cache)
    (depositInvariant : PoolInv depositMarket)
    (depositDecimals : depositMarket.params.asset_decimals.val ≤ 18)
    (deposited : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (depositOK : ops.supply.apply depositEnv deposit = ok deposited)
    (receivedInFull : deposit.action.amount.val = measuredCollateral) :
    ∃ mintedDebtShares mintedSupplyShares destinationCache,
      FlashPositionSingleCollateralSummary fundingEnv depositEnv funding fundingMarket funded
        mintedDebtShares measuredCollateral deposit depositMarket deposited mintedSupplyShares
        destinationCache := by
  obtain ⟨mintedDebt, fundingOpened⟩ := flash_position_funding_summary fundingEnv funding
    fundingMarket fundingSynced fundingInvariant fundingParams funded fundingOK
  obtain ⟨_, depositPositionNonnegative, mintedSupply, destinationCache,
    floorRounded, _, mintedPositive, _, positionDelta, actualAmount, marketIndex,
    assetDecimals, snapshot, destinationInvariantAfter, supplyDelta, cashDelta,
    cacheFrame, entryCeilingPassed⟩ :=
    supply_apply_spec depositEnv deposit depositMarket depositSynced depositInvariant depositDecimals
      deposited depositOK
  have depositPositive : 0 < deposit.action.amount.val := by
    rw [receivedInFull]
    exact measuredPositive
  refine ⟨mintedDebt, mintedSupply, destinationCache, {
    fundingOpened := fundingOpened
    sameMarketHandoff := sameMarketHandoff
    measuredCollateralPositive := measuredPositive
    depositAmountMatchesMeasured := receivedInFull
    depositPositionNonnegative := depositPositionNonnegative
    supplySharesFloorRounded := by simpa [receivedInFull] using floorRounded
    mintedSupplyPositive := mintedPositive depositPositive
    destinationPositionDelta := positionDelta
    destinationActualAmount := actualAmount
    destinationMarketIndex := marketIndex
    destinationAssetDecimals := assetDecimals
    destinationSnapshot := snapshot
    destinationInvariant := destinationInvariantAfter
    destinationSupplyDelta := supplyDelta
    destinationCashDelta := by rw [cashDelta, receivedInFull]
    destinationCacheFrame := by
      simpa [flashPositionCollateralFrame] using cacheFrame
    supplyReconciled := by rw [supplyDelta, positionDelta]; ring
    destinationEntryCeilingPassed := entryCeilingPassed.1
    destinationValueCeiling := ValueCeil.of_entry_guard depositEnv destinationCache
      destinationInvariantAfter entryCeilingPassed.1
    sameMarketCashDelta := by
      intro sameMarket
      rw [cashDelta, receivedInFull, sameMarketHandoff sameMarket,
        fundingOpened.cashDelta]
    sameMarketDebtDelta := by
      intro sameMarket
      have frameDebt := congrArg (fun c : market_cache.Cache => c.borrowed)
        cacheFrame
      rw [sameMarketHandoff sameMarket] at frameDebt
      have frameDebtVal := congrArg (fun debt : math.fp.Ray => debt.val) frameDebt
      rw [fundingOpened.debtDelta] at frameDebtVal
      simpa [flashPositionCollateralFrame] using frameDebtVal
    sameMarketSupplyDelta := by
      intro sameMarket
      rw [supplyDelta, sameMarketHandoff sameMarket,
        fundingOpened.suppliedUnchanged]
    sameMarketRevenueUnchanged := by
      intro sameMarket
      have frameRevenue := congrArg (fun c : market_cache.Cache => c.revenue)
        cacheFrame
      rw [sameMarketHandoff sameMarket] at frameRevenue
      simpa [flashPositionCollateralFrame, fundingOpened.revenueUnchanged] using frameRevenue
  }⟩

end PoolAeneas.Proofs
