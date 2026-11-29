import PoolAeneas.Proofs.StrategyOrigination
import PoolAeneas.Proofs.StrategySwap
import PoolAeneas.Proofs.NetSettlementReconciliation
import PoolAeneas.Proofs.BorrowVertical

/-!
Typed financial summaries for user-facing strategy flows.

This module is intentionally Aeneas-only.  It composes the extracted Rust
operation theorems and does not mention Wasm memory layouts, function indices,
or SDK object encodings.  Soroban Lean separately proves that the pinned Wasm
reaches these typed operations with the same inputs and consumes their outputs
in the specified order.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

namespace PoolAeneas.Proofs

set_option linter.defProp false

/-- Exact ordinary borrow accounting used by the public Controller borrow
flow and by strategy debt origination. -/
structure BorrowConservation
    (entry : types.pool.PoolBorrowEntry) (market : market_cache.Cache)
    (outcome : ops.borrow.BorrowOutcome) (mintedDebtShares : Int) : Prop where
  amountPositive : 0 < entry.action.amount.val
  positionNonnegative : 0 ≤ entry.action.position.scaled_amount.val
  reservesSufficient : entry.action.amount.val ≤ market.cash.val
  representable : entry.action.amount.val *
    10^(27 - market.params.asset_decimals.val) < 2^127
  debtSharesCeilRounded :
    IsCeil (entry.action.amount.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.borrow_index.val mintedDebtShares
  mintedPositive : 0 < mintedDebtShares
  positionDelta : outcome.mutation.position.scaled_amount.val =
    entry.action.position.scaled_amount.val + mintedDebtShares
  actualAmount : outcome.mutation.actual_amount = entry.action.amount
  snapshot : outcome.snapshot = snapOf outcome.cache
  cacheInvariant : PoolInv outcome.cache
  debtDelta : outcome.cache.borrowed.val = market.borrowed.val + mintedDebtShares
  cashDelta : outcome.cache.cash.val = market.cash.val - entry.action.amount.val
  custodyConserved : outcome.cache.cash.val + entry.action.amount.val = market.cash.val
  debtReconciled : outcome.cache.borrowed.val - outcome.mutation.position.scaled_amount.val =
    market.borrowed.val - entry.action.position.scaled_amount.val

theorem borrow_conservation
    (env : Env) (entry : types.pool.PoolBorrowEntry) (market : market_cache.Cache)
    (synced : ops.synced_market env entry.action.hub_asset = ok market)
    (invariant : PoolInv market) (decimals : market.params.asset_decimals.val ≤ 18)
    (outcome : ops.borrow.BorrowOutcome)
    (accounted : ops.borrow.accounting env entry = ok outcome) :
    ∃ mintedDebtShares, BorrowConservation entry market outcome mintedDebtShares := by
  have scaledFits := borrow_rescale_fits_of_ok env entry market synced invariant decimals
    outcome accounted
  obtain ⟨amountPositive, positionNonnegative, reservesSufficient, _, minted,
    debtRounded, mintedPositive, positionDelta, actualAmount, _, _, snapshot,
    cacheInvariant, debtDelta, cashDelta, _, _, _⟩ :=
    borrow_accounting_spec env entry market synced invariant decimals scaledFits outcome accounted
  refine ⟨minted, {
    amountPositive := amountPositive
    positionNonnegative := positionNonnegative
    reservesSufficient := reservesSufficient
    representable := scaledFits
    debtSharesCeilRounded := debtRounded
    mintedPositive := mintedPositive
    positionDelta := positionDelta
    actualAmount := actualAmount
    snapshot := snapshot
    cacheInvariant := cacheInvariant
    debtDelta := debtDelta
    cashDelta := cashDelta
    custodyConserved := by rw [cashDelta]; omega
    debtReconciled := by rw [debtDelta, positionDelta]; ring }⟩

/-- Exact Pool-side result of the fee-charging strategy-open leg used by
`multiply` and debt-refinancing strategies. -/
structure StrategyOpenConservation
    (action : types.pool.PoolAction) (market : market_cache.Cache)
    (outcome : ops.strategy.StrategyOutcome)
    (feeRounded feeShareFloor bookedFeeShares mintedDebtShares : Int) : Prop where
  amountPositive : 0 < action.amount.val
  positionNonnegative : 0 ≤ action.position.scaled_amount.val
  representable : action.amount.val * 10^(27 - market.params.asset_decimals.val) < 2^127
  feeNonnegative : 0 ≤ outcome.fee.val
  feeAtMostGross : outcome.fee.val ≤ action.amount.val
  feeHalfUp : IsHalfUp (action.amount.val * market.params.flashloan_fee.val) 10000 feeRounded
  minimumFee : outcome.fee.val =
    (if (0 : Int) < market.params.flashloan_fee.val ∧ feeRounded = 0 then 1 else feeRounded)
  feeSharesFloorRounded :
    IsFloor (outcome.fee.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.supply_index.val feeShareFloor
  bookedClamp : bookedFeeShares = min feeShareFloor (2^127 - 1 - market.supplied.val)
  bookedNonnegative : 0 ≤ bookedFeeShares
  debtSharesCeilRounded :
    IsCeil (action.amount.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.borrow_index.val mintedDebtShares
  mintedPositive : 0 < mintedDebtShares
  positionDelta : outcome.mutation.position.scaled_amount.val =
    action.position.scaled_amount.val + mintedDebtShares
  actualGross : outcome.mutation.actual_amount = action.amount
  fundedAmount : outcome.mutation.amount_received.val = action.amount.val - outcome.fee.val
  cacheInvariant : PoolInv outcome.cache
  debtDelta : outcome.cache.borrowed.val = market.borrowed.val + mintedDebtShares
  revenueDelta : outcome.cache.revenue.val = market.revenue.val + bookedFeeShares
  supplyDelta : outcome.cache.supplied.val = market.supplied.val + bookedFeeShares
  cashDelta : outcome.cache.cash.val = market.cash.val -
    (action.amount.val - outcome.fee.val)
  custodyConserved : outcome.cache.cash.val + outcome.mutation.amount_received.val =
    market.cash.val
  userSupplyClaimPreserved : outcome.cache.supplied.val - outcome.cache.revenue.val =
    market.supplied.val - market.revenue.val

theorem strategy_open_conservation
    (env : Env) (action : types.pool.PoolAction) (market : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok market)
    (invariant : PoolInv market) (params : ParamsOk market)
    (outcome : ops.strategy.StrategyOutcome)
    (accounted : ops.strategy.accounting env action true = ok outcome) :
    ∃ feeRounded feeShareFloor bookedFeeShares mintedDebtShares,
      StrategyOpenConservation action market outcome
        feeRounded feeShareFloor bookedFeeShares mintedDebtShares := by
  have scaledFits := strategy_success_amount_fits env action true market synced
    (by have := params.1; omega) outcome accounted
  obtain ⟨positive, positionNonnegative, _, feeNonnegative, feeAtMostGross, _,
    minted, debtRounded, mintedPositive, positionDelta, actualGross, fundedAmount,
    _, _, cacheInvariant, debtDelta, _, cashDelta, _, _⟩ :=
    strategy_accounting_spec env action true market synced invariant params scaledFits
      outcome accounted
  obtain ⟨feeRounded, feeShareFloor, booked, feeHalfUp, minimumFee,
    feeSharesFloorRounded, bookedClamp, bookedNonnegative, revenueDelta, supplyDelta⟩ :=
    strategy_origination_fee_and_shares_exact env action market synced invariant params
      outcome accounted
  refine ⟨feeRounded, feeShareFloor, booked, minted, {
    amountPositive := positive
    positionNonnegative := positionNonnegative
    representable := scaledFits
    feeNonnegative := feeNonnegative
    feeAtMostGross := feeAtMostGross
    feeHalfUp := feeHalfUp
    minimumFee := minimumFee
    feeSharesFloorRounded := feeSharesFloorRounded
    bookedClamp := bookedClamp
    bookedNonnegative := bookedNonnegative
    debtSharesCeilRounded := debtRounded
    mintedPositive := mintedPositive
    positionDelta := positionDelta
    actualGross := actualGross
    fundedAmount := fundedAmount
    cacheInvariant := cacheInvariant
    debtDelta := debtDelta
    revenueDelta := revenueDelta
    supplyDelta := supplyDelta
    cashDelta := cashDelta
    custodyConserved := by rw [cashDelta, fundedAmount]; ring
    userSupplyClaimPreserved := by rw [supplyDelta, revenueDelta]; ring }⟩

/-- Financial composition for `multiply`: fee-charging strategy funding,
measured router conservation, and exact floor-rounded destination supply. -/
structure MultiplyConservation
    (funding : types.pool.PoolAction) (fundingMarket : market_cache.Cache)
    (funded : ops.strategy.StrategyOutcome)
    (balances : StrategySwapBalances)
    (deposit : types.pool.PoolSupplyEntry) (depositMarket : market_cache.Cache)
    (deposited : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (spent refund output mintedSupplyShares : Int)
    (destinationCache : market_cache.Cache) : Prop where
  opened : ∃ feeRounded feeShareFloor bookedFeeShares mintedDebtShares,
    StrategyOpenConservation funding fundingMarket funded
      feeRounded feeShareFloor bookedFeeShares mintedDebtShares
  spentNonnegative : 0 ≤ spent
  refundNonnegative : 0 ≤ refund
  outputPositive : 0 < output
  sourceGrossSplit : spent + refund + funded.fee.val = funding.amount.val
  sourceCashConserved : funded.cache.cash.val + spent + refund = fundingMarket.cash.val
  controllerInputAfterRefund : balances.inputAfterRouter - refund =
    balances.inputBefore - funded.mutation.amount_received.val
  measuredOutput : output = balances.outputAtCheck - balances.outputBefore
  destinationAmount : deposit.action.amount.val = output
  supplySharesFloorRounded :
    IsFloor (output * 10^(27 - depositMarket.params.asset_decimals.val) * 10^27)
      depositMarket.supply_index.val mintedSupplyShares
  mintedSupplyPositive : 0 < mintedSupplyShares
  destinationPositionDelta : deposited.1.position.scaled_amount.val =
    deposit.action.position.scaled_amount.val + mintedSupplyShares
  destinationSnapshot : deposited.2 = snapOf destinationCache
  destinationInvariant : PoolInv destinationCache
  destinationSupplyDelta : destinationCache.supplied.val =
    depositMarket.supplied.val + mintedSupplyShares
  destinationCashDelta : destinationCache.cash.val = depositMarket.cash.val + output

theorem multiply_conservation
    (env : Env) (funding : types.pool.PoolAction)
    (fundingMarket : market_cache.Cache)
    (fundingSynced : ops.synced_market env funding.hub_asset = ok fundingMarket)
    (fundingInvariant : PoolInv fundingMarket) (fundingParams : ParamsOk fundingMarket)
    (funded : ops.strategy.StrategyOutcome)
    (fundingOK : ops.strategy.accounting env funding true = ok funded)
    (balances : StrategySwapBalances)
    (admitted : balances.Admitted funded.mutation.amount_received.val)
    (deposit : types.pool.PoolSupplyEntry) (depositMarket : market_cache.Cache)
    (depositSynced : ops.synced_market env deposit.action.hub_asset = ok depositMarket)
    (depositInvariant : PoolInv depositMarket)
    (depositDecimals : depositMarket.params.asset_decimals.val ≤ 18)
    (deposited : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (depositOK : ops.supply.apply env deposit = ok deposited)
    (receivedInFull : deposit.action.amount.val =
      balances.outputAtCheck - balances.outputBefore) :
    ∃ spent refund output mintedSupplyShares destinationCache,
      MultiplyConservation funding fundingMarket funded balances deposit depositMarket deposited
        spent refund output mintedSupplyShares destinationCache := by
  have fundingFits := strategy_success_amount_fits env funding true fundingMarket fundingSynced
    (by have := fundingParams.1; omega) funded fundingOK
  have opened := strategy_open_conservation env funding fundingMarket fundingSynced
    fundingInvariant fundingParams funded fundingOK
  obtain ⟨spentNonnegative, refundNonnegative, outputPositive, sourceGrossSplit,
    sourceCashConserved, controllerInputAfterRefund⟩ :=
    funded_strategy_swap_conserves_input env funding true fundingMarket fundingSynced
      fundingInvariant fundingParams fundingFits funded fundingOK balances admitted
  obtain ⟨_, _, minted, destinationCache, floorRounded, _, mintedPositive, _,
    destinationPositionDelta, _, _, _, destinationSnapshot, destinationInvariantAfter,
    destinationSupplyDelta, destinationCashDelta, _, _⟩ :=
    supply_apply_spec env deposit depositMarket depositSynced depositInvariant depositDecimals
      deposited depositOK
  let spent := balances.inputBefore - balances.inputAfterRouter
  let refund := funded.mutation.amount_received.val - spent
  let output := balances.outputAtCheck - balances.outputBefore
  have depositPositive : 0 < deposit.action.amount.val := by
    rw [receivedInFull]
    exact outputPositive
  refine ⟨spent, refund, output, minted, destinationCache, {
    opened := opened
    spentNonnegative := spentNonnegative
    refundNonnegative := refundNonnegative
    outputPositive := outputPositive
    sourceGrossSplit := sourceGrossSplit
    sourceCashConserved := sourceCashConserved
    controllerInputAfterRefund := controllerInputAfterRefund
    measuredOutput := rfl
    destinationAmount := receivedInFull
    supplySharesFloorRounded := by simpa [output, receivedInFull] using floorRounded
    mintedSupplyPositive := mintedPositive depositPositive
    destinationPositionDelta := destinationPositionDelta
    destinationSnapshot := destinationSnapshot
    destinationInvariant := destinationInvariantAfter
    destinationSupplyDelta := destinationSupplyDelta
    destinationCashDelta := by rw [destinationCashDelta, receivedInFull] }⟩

/-- Existing extracted two-Pool refinance theorem, exposed under a user-flow
name for the Soroban composition layer. -/
def swap_debt_conservation := @swap_debt_accounting_conserves_both_assets

/-- Existing extracted collateral-withdrawal and destination-supply theorem. -/
def swap_collateral_conservation := @swap_collateral_accounting_conserves_both_assets

/-- Existing extracted distinct-market collateral repayment theorem. -/
def collateral_repayment_conservation :=
  @collateral_repayment_accounting_conserves_both_assets

/-- Existing extracted same-market no-token settlement reconciliation theorem. -/
def collateral_net_settlement_conservation := @net_settle_reconciles_one_position

end PoolAeneas.Proofs
