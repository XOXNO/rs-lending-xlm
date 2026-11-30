import PoolAeneas.Proofs.StrategyOrigination
import PoolAeneas.Proofs.StrategySwap
import PoolAeneas.Proofs.NetSettlementReconciliation
import PoolAeneas.Proofs.RepayVertical
import PoolAeneas.Proofs.WithdrawSourceSummary
import PoolAeneas.Proofs.SupplyVertical
import PoolAeneas.Proofs.ValueCeiling

/-!
Review-facing source theorems for strategy origination and the Pool accounting
compositions used by multiply, swap debt, swap collateral, and repay debt with
collateral.

The measured balance and exact-transfer hypotheses below are intentionally not
hidden. They are Controller/router/token facts that must be discharged by the
linked pinned Wasm and Host model. This module proves only the extracted Rust
accounting layer.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas
open PoolAeneas.Reconciliation

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace PoolAeneas.Proofs

/-- Complete source-level Pool accounting contract for a fee-charging strategy
opening. The debt shares use ceiling rounding; the token fee uses half-up
rounding with the production one-unit minimum; fee shares use floor rounding
and are capped by signed supply headroom. -/
structure StrategyOriginationSummary (env : Env) (action : types.pool.PoolAction)
    (market : market_cache.Cache) (outcome : ops.strategy.StrategyOutcome)
    (debtMinted feeRounded feeShareFloor booked : Int) : Prop where
  amountPositive : 0 < action.amount.val
  positionNonnegative : 0 ≤ action.position.scaled_amount.val
  checkedRepresentability :
    action.amount.val * 10^(27 - market.params.asset_decimals.val) < 2^127
  liquidationBuffer :
    ∃ u, guards.require_liquidation_buffer env market action.amount = ok u
  feeNonnegative : 0 ≤ outcome.fee.val
  feeAtMostAmount : outcome.fee.val ≤ action.amount.val
  feeRounding :
    IsHalfUp (action.amount.val * market.params.flashloan_fee.val) 10000 feeRounded
  feeExact :
    outcome.fee.val =
      (if (0 : Int) < market.params.flashloan_fee.val ∧ feeRounded = 0
       then 1 else feeRounded)
  debtShareCeiling :
    IsCeil
      (action.amount.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.borrow_index.val debtMinted
  debtSharesPositive : 0 < debtMinted
  feeShareFloorExact :
    IsFloor
      (outcome.fee.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.supply_index.val feeShareFloor
  bookedFeeSharesExact :
    booked = min feeShareFloor (2^127 - 1 - market.supplied.val)
  bookedFeeSharesNonnegative : 0 ≤ booked
  positionExact :
    outcome.mutation.position.scaled_amount.val =
      action.position.scaled_amount.val + debtMinted
  actualAmountExact : outcome.mutation.actual_amount = action.amount
  amountReceivedExact :
    outcome.mutation.amount_received.val = action.amount.val - outcome.fee.val
  marketIndexExact : outcome.mutation.market_index = indexOf market
  assetDecimalsExact : outcome.mutation.asset_decimals = market.params.asset_decimals
  borrowedExact : outcome.cache.borrowed.val = market.borrowed.val + debtMinted
  revenueExact : outcome.cache.revenue.val = market.revenue.val + booked
  suppliedExact : outcome.cache.supplied.val = market.supplied.val + booked
  cashExact :
    outcome.cache.cash.val = market.cash.val - (action.amount.val - outcome.fee.val)
  invariantPreserved : PoolInv outcome.cache
  valueCeilingPreserved : ValueCeil outcome.cache
  frame :
    outcome.cache =
      { market with borrowed := outcome.cache.borrowed,
                    revenue := outcome.cache.revenue,
                    supplied := outcome.cache.supplied,
                    cash := outcome.cache.cash }
  entryCeiling : ∃ u, guards.require_within_entry_ceiling env outcome.cache = ok u

/-- A successful fee-charging extracted strategy opening supplies its own
checked representability witness and satisfies the complete origination
summary. This is the Pool accounting core reused by Controller multiply and
swap-debt funding paths. -/
theorem strategy_origination_vertical_spec (env : Env)
    (action : types.pool.PoolAction) (market : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok market)
    (invariant : PoolInv market) (params : ParamsOk market)
    (outcome : ops.strategy.StrategyOutcome)
    (accounted : ops.strategy.accounting env action true = ok outcome) :
    ∃ debtMinted feeRounded feeShareFloor booked : Int,
      StrategyOriginationSummary env action market outcome
        debtMinted feeRounded feeShareFloor booked := by
  have fits := strategy_success_amount_fits env action true market synced
    (by have := params.1; omega) outcome accounted
  obtain ⟨amountPositive, positionNonnegative, liquidationBuffer,
    feeNonnegative, feeAtMostAmount, _, debtMinted, debtShareCeiling,
    debtSharesPositive, positionExact, actualAmountExact, amountReceivedExact,
    marketIndexExact, assetDecimalsExact, invariantPreserved, borrowedExact,
    _, cashExact, frame, entryCeiling⟩ :=
      strategy_accounting_spec env action true market synced invariant params
        fits outcome accounted
  obtain ⟨feeRounded, feeShareFloor, booked, feeRounding, feeExact,
    feeShareFloorExact, bookedFeeSharesExact, bookedFeeSharesNonnegative,
    revenueExact, suppliedExact⟩ :=
      strategy_origination_fee_and_shares_exact env action market synced
        invariant params outcome accounted
  have valueCeilingPreserved :=
    strategy_keeps_ceiling env action true market synced invariant params
      fits outcome accounted
  exact ⟨debtMinted, feeRounded, feeShareFloor, booked, {
    amountPositive
    positionNonnegative
    checkedRepresentability := fits
    liquidationBuffer
    feeNonnegative
    feeAtMostAmount
    feeRounding
    feeExact
    debtShareCeiling
    debtSharesPositive
    feeShareFloorExact
    bookedFeeSharesExact
    bookedFeeSharesNonnegative
    positionExact
    actualAmountExact
    amountReceivedExact
    marketIndexExact
    assetDecimalsExact
    borrowedExact
    revenueExact
    suppliedExact
    cashExact
    invariantPreserved
    valueCeilingPreserved
    frame
    entryCeiling
  }⟩

/-- Exact two-asset accounting statement already established by the extracted
strategy-funding and repayment legs for the distinct-asset `swap_debt` path. -/
def SwapDebtConservation (funding repayment : types.pool.PoolAction)
    (newMarket oldMarket : market_cache.Cache)
    (borrowed : ops.strategy.StrategyOutcome) (repaid : ops.repay.RepayOutcome)
    (balances : StrategySwapBalances) : Prop :=
  let spent := balances.inputBefore - balances.inputAfterRouter
  let inputRefund := borrowed.mutation.amount_received.val - spent
  let output := balances.outputAtCheck - balances.outputBefore
  0 ≤ spent ∧ 0 ≤ inputRefund ∧ 0 < output ∧
  spent + inputRefund + borrowed.fee.val = funding.amount.val ∧
  borrowed.cache.cash.val + spent + inputRefund = newMarket.cash.val ∧
  balances.inputAfterRouter - inputRefund =
    balances.inputBefore - borrowed.mutation.amount_received.val ∧
  0 ≤ repaid.overpayment.val ∧
  repaid.mutation.actual_amount.val + repaid.overpayment.val = output ∧
  repaid.cache.cash.val = oldMarket.cash.val + repaid.mutation.actual_amount.val ∧
  (∀ debt : Int,
    IsCeil (repayment.position.scaled_amount.val * oldMarket.borrow_index.val)
      (10^27 * 10^(27 - oldMarket.params.asset_decimals.val)) debt →
    (debt ≤ output → repaid.mutation.position.scaled_amount.val = 0 ∧
      repaid.mutation.actual_amount.val = debt) ∧
    (output < debt → repaid.overpayment.val = 0 ∧
      IsFloor (output * 10^(27 - oldMarket.params.asset_decimals.val) * 10^27)
        oldMarket.borrow_index.val
        (repayment.position.scaled_amount.val -
          repaid.mutation.position.scaled_amount.val)))

structure SwapDebtVerticalSummary (env : Env)
    (funding repayment : types.pool.PoolAction)
    (newMarket oldMarket : market_cache.Cache)
    (borrowed : ops.strategy.StrategyOutcome) (repaid : ops.repay.RepayOutcome)
    (balances : StrategySwapBalances) : Prop where
  fundingAccounting :
    ∃ debtMinted feeRounded feeShareFloor booked : Int,
      StrategyOriginationSummary env funding newMarket borrowed
        debtMinted feeRounded feeShareFloor booked
  repaymentAccounting : RepayAccountingSummary repayment oldMarket repaid
  bothAssetConservation :
    SwapDebtConservation funding repayment newMarket oldMarket borrowed repaid balances

/-- Distinct-asset `swap_debt` composition without caller-supplied fit
hypotheses. Successful strategy and repay executions prove their checked
representability; measured router balances and exact receipt remain explicit. -/
theorem swap_debt_vertical_spec_nofit (env : Env)
    (funding repayment : types.pool.PoolAction)
    (newMarket oldMarket : market_cache.Cache)
    (syncedNew : ops.synced_market env funding.hub_asset = ok newMarket)
    (syncedOld : ops.synced_market env repayment.hub_asset = ok oldMarket)
    (newInv : PoolInv newMarket) (oldInv : PoolInv oldMarket)
    (newParams : ParamsOk newMarket)
    (oldDecimals : oldMarket.params.asset_decimals.val ≤ 18)
    (borrowed : ops.strategy.StrategyOutcome) (repaid : ops.repay.RepayOutcome)
    (funded : ops.strategy.accounting env funding true = ok borrowed)
    (settled : ops.repay.accounting env repayment = ok repaid)
    (balances : StrategySwapBalances)
    (admitted : balances.Admitted borrowed.mutation.amount_received.val)
    (receivedInFull :
      repayment.amount.val = balances.outputAtCheck - balances.outputBefore) :
    SwapDebtVerticalSummary env funding repayment newMarket oldMarket
      borrowed repaid balances := by
  have fundingFits := strategy_success_amount_fits env funding true newMarket
    syncedNew (by have := newParams.1; omega) borrowed funded
  have debtFits := repay_fit_of_ok env repayment oldMarket syncedOld repaid settled
  have bothAssetConservation :=
    swap_debt_accounting_conserves_both_assets env funding repayment
      newMarket oldMarket syncedNew syncedOld newInv oldInv newParams oldDecimals
      fundingFits debtFits borrowed repaid funded settled balances admitted
      receivedInFull
  exact {
    fundingAccounting :=
      strategy_origination_vertical_spec env funding newMarket syncedNew
        newInv newParams borrowed funded
    repaymentAccounting :=
      repay_accounting_summary_nofit env repayment oldMarket syncedOld oldInv
        oldDecimals repaid settled
    bothAssetConservation := bothAssetConservation
  }

/-- Exact distinct-asset `swap_collateral` accounting statement. The balance
observations and full output receipt are Controller/token premises. -/
def SwapCollateralConservation (withdrawal : types.pool.PoolWithdrawEntry)
    (supply : types.pool.PoolSupplyEntry) (oldMarket newMarket : market_cache.Cache)
    (withdrawn : ops.withdraw.WithdrawOutcome)
    (supplied : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (balances : StrategySwapBalances) : Prop :=
  let spent := balances.inputBefore - balances.inputAfterRouter
  let refund := withdrawn.net_transfer.val - spent
  let output := balances.outputAtCheck - balances.outputBefore
  0 ≤ spent ∧ 0 ≤ refund ∧ 0 < output ∧
  spent + refund = withdrawn.mutation.actual_amount.val ∧
  withdrawn.cache.cash.val + spent + refund = oldMarket.cash.val ∧
  balances.inputAfterRouter - refund =
    balances.inputBefore - withdrawn.net_transfer.val ∧
  (∀ indexed rounded floor : Int,
    IsHalfUp
      (withdrawal.action.position.scaled_amount.val * oldMarket.supply_index.val)
      (10^27) indexed →
    IsHalfUp indexed (10^(27 - oldMarket.params.asset_decimals.val)) rounded →
    IsFloor
      (withdrawal.action.position.scaled_amount.val * oldMarket.supply_index.val)
      (10^27 * 10^(27 - oldMarket.params.asset_decimals.val)) floor →
    rounded ≤ withdrawal.action.amount.val →
    withdrawn.mutation.position.scaled_amount.val = 0 ∧ spent + refund = floor) ∧
  ∃ minted : Int, ∃ next : market_cache.Cache,
    IsFloor (output * 10^(27 - newMarket.params.asset_decimals.val) * 10^27)
      newMarket.supply_index.val minted ∧
    0 < minted ∧
    supplied.1.position.scaled_amount.val =
      supply.action.position.scaled_amount.val + minted ∧
    supplied.1.actual_amount.val = output ∧ supplied.2 = snapOf next ∧
    next.supplied.val = newMarket.supplied.val + minted ∧
    next.cash.val = newMarket.cash.val + output ∧
    PoolInv withdrawn.cache ∧ PoolInv next

structure SwapCollateralVerticalSummary (env : Env)
    (withdrawal : types.pool.PoolWithdrawEntry)
    (supply : types.pool.PoolSupplyEntry) (oldMarket newMarket : market_cache.Cache)
    (withdrawn : ops.withdraw.WithdrawOutcome)
    (supplied : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (balances : StrategySwapBalances) : Prop where
  withdrawalAccounting : WithdrawSourceSpec false withdrawal oldMarket withdrawn
  supplyAccounting :
    ∃ minted next,
      SupplyAccountingSummary env supply newMarket next supplied minted
  bothAssetConservation :
    SwapCollateralConservation withdrawal supply oldMarket newMarket
      withdrawn supplied balances

/-- Distinct-asset `swap_collateral` composition with successful execution
providing the withdrawal representability witness. -/
theorem swap_collateral_vertical_spec_nofit (env : Env)
    (withdrawal : types.pool.PoolWithdrawEntry)
    (supply : types.pool.PoolSupplyEntry) (oldMarket newMarket : market_cache.Cache)
    (syncedOld : ops.synced_market env withdrawal.action.hub_asset = ok oldMarket)
    (syncedNew : ops.synced_market env supply.action.hub_asset = ok newMarket)
    (oldInv : PoolInv oldMarket) (newInv : PoolInv newMarket)
    (oldDecimals : oldMarket.params.asset_decimals.val ≤ 18)
    (newDecimals : newMarket.params.asset_decimals.val ≤ 18)
    (withdrawn : ops.withdraw.WithdrawOutcome)
    (supplied : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (withdrawalOK : ops.withdraw.accounting env false withdrawal = ok withdrawn)
    (supplyOK : ops.supply.apply env supply = ok supplied)
    (balances : StrategySwapBalances)
    (admitted : balances.Admitted withdrawn.net_transfer.val)
    (receivedInFull :
      supply.action.amount.val = balances.outputAtCheck - balances.outputBefore) :
    SwapCollateralVerticalSummary env withdrawal supply oldMarket newMarket
      withdrawn supplied balances := by
  have oldFits := withdraw_fit_of_ok env false withdrawal oldMarket syncedOld
    withdrawn withdrawalOK
  have bothAssetConservation :=
    swap_collateral_accounting_conserves_both_assets env withdrawal supply
      oldMarket newMarket syncedOld syncedNew oldInv newInv oldDecimals newDecimals
      oldFits withdrawn supplied withdrawalOK supplyOK balances admitted receivedInFull
  exact {
    withdrawalAccounting :=
      withdraw_source_spec env false withdrawal oldMarket syncedOld oldInv oldDecimals
        withdrawn withdrawalOK
    supplyAccounting :=
      supply_accounting_vertical_spec env supply newMarket syncedNew newInv newDecimals
        supplied supplyOK
    bothAssetConservation := bothAssetConservation
  }

/-- Exact distinct-asset collateral-to-debt repayment accounting statement. -/
def CollateralRepaymentConservation (withdrawal : types.pool.PoolWithdrawEntry)
    (repayment : types.pool.PoolAction)
    (collateralMarket debtMarket : market_cache.Cache)
    (withdrawn : ops.withdraw.WithdrawOutcome) (repaid : ops.repay.RepayOutcome)
    (balances : StrategySwapBalances) : Prop :=
  let spent := balances.inputBefore - balances.inputAfterRouter
  let refund := withdrawn.net_transfer.val - spent
  let output := balances.outputAtCheck - balances.outputBefore
  0 ≤ spent ∧ spent < 2^127 ∧ 0 ≤ refund ∧ refund < 2^127 ∧
  0 < output ∧ output < 2^127 ∧
  spent + refund = withdrawn.mutation.actual_amount.val ∧
  withdrawn.cache.cash.val + spent + refund = collateralMarket.cash.val ∧
  balances.inputAfterRouter - refund =
    balances.inputBefore - withdrawn.net_transfer.val ∧
  0 ≤ repaid.overpayment.val ∧
  repaid.mutation.actual_amount.val + repaid.overpayment.val = output ∧
  repaid.cache.cash.val = debtMarket.cash.val + repaid.mutation.actual_amount.val ∧
  PoolInv withdrawn.cache ∧ PoolInv repaid.cache ∧
  withdrawn.cache.supplied.val = collateralMarket.supplied.val -
    (withdrawal.action.position.scaled_amount.val -
      withdrawn.mutation.position.scaled_amount.val) ∧
  withdrawn.cache.revenue.val = collateralMarket.revenue.val ∧
  repaid.cache.borrowed.val = debtMarket.borrowed.val -
    (repayment.position.scaled_amount.val -
      repaid.mutation.position.scaled_amount.val) ∧
  (∀ indexed rounded floor : Int,
    IsHalfUp
      (withdrawal.action.position.scaled_amount.val * collateralMarket.supply_index.val)
      (10^27) indexed →
    IsHalfUp indexed (10^(27 - collateralMarket.params.asset_decimals.val)) rounded →
    IsFloor
      (withdrawal.action.position.scaled_amount.val * collateralMarket.supply_index.val)
      (10^27 * 10^(27 - collateralMarket.params.asset_decimals.val)) floor →
    (rounded ≤ withdrawal.action.amount.val →
      withdrawn.mutation.position.scaled_amount.val = 0 ∧ spent + refund = floor) ∧
    (withdrawal.action.amount.val < rounded →
      spent + refund = withdrawal.action.amount.val ∧
      IsCeil
        (withdrawal.action.amount.val *
          10^(27 - collateralMarket.params.asset_decimals.val) * 10^27)
        collateralMarket.supply_index.val
        (withdrawal.action.position.scaled_amount.val -
          withdrawn.mutation.position.scaled_amount.val))) ∧
  (∀ debt : Int,
    IsCeil (repayment.position.scaled_amount.val * debtMarket.borrow_index.val)
      (10^27 * 10^(27 - debtMarket.params.asset_decimals.val)) debt →
    (debt ≤ output → repaid.mutation.position.scaled_amount.val = 0 ∧
      repaid.mutation.actual_amount.val = debt) ∧
    (output < debt → repaid.overpayment.val = 0 ∧
      IsFloor (output * 10^(27 - debtMarket.params.asset_decimals.val) * 10^27)
        debtMarket.borrow_index.val
        (repayment.position.scaled_amount.val -
          repaid.mutation.position.scaled_amount.val)))

structure CollateralRepaymentVerticalSummary (env : Env)
    (withdrawal : types.pool.PoolWithdrawEntry) (repayment : types.pool.PoolAction)
    (collateralMarket debtMarket : market_cache.Cache)
    (withdrawn : ops.withdraw.WithdrawOutcome) (repaid : ops.repay.RepayOutcome)
    (balances : StrategySwapBalances) : Prop where
  withdrawalAccounting :
    WithdrawSourceSpec false withdrawal collateralMarket withdrawn
  repaymentAccounting : RepayAccountingSummary repayment debtMarket repaid
  bothAssetConservation :
    CollateralRepaymentConservation withdrawal repayment collateralMarket
      debtMarket withdrawn repaid balances

/-- Distinct-asset `repay_debt_with_collateral` composition without caller fit
hypotheses. It preserves exact full/partial withdrawal and repayment rounding,
both Pool frames/invariants, and both-asset conservation. -/
theorem repay_debt_with_collateral_vertical_spec_nofit (env : Env)
    (withdrawal : types.pool.PoolWithdrawEntry) (repayment : types.pool.PoolAction)
    (collateralMarket debtMarket : market_cache.Cache)
    (syncedCollateral :
      ops.synced_market env withdrawal.action.hub_asset = ok collateralMarket)
    (syncedDebt : ops.synced_market env repayment.hub_asset = ok debtMarket)
    (collateralInv : PoolInv collateralMarket) (debtInv : PoolInv debtMarket)
    (collateralDecimals : collateralMarket.params.asset_decimals.val ≤ 18)
    (debtDecimals : debtMarket.params.asset_decimals.val ≤ 18)
    (withdrawn : ops.withdraw.WithdrawOutcome) (repaid : ops.repay.RepayOutcome)
    (withdrawalOK : ops.withdraw.accounting env false withdrawal = ok withdrawn)
    (repaymentOK : ops.repay.accounting env repayment = ok repaid)
    (balances : StrategySwapBalances)
    (admitted : balances.Admitted withdrawn.net_transfer.val)
    (receivedInFull :
      repayment.amount.val = balances.outputAtCheck - balances.outputBefore) :
    CollateralRepaymentVerticalSummary env withdrawal repayment collateralMarket
      debtMarket withdrawn repaid balances := by
  have collateralFits := withdraw_fit_of_ok env false withdrawal collateralMarket
    syncedCollateral withdrawn withdrawalOK
  have debtFits := repay_fit_of_ok env repayment debtMarket syncedDebt repaid repaymentOK
  have bothAssetConservation :=
    collateral_repayment_accounting_conserves_both_assets env withdrawal repayment
      collateralMarket debtMarket syncedCollateral syncedDebt collateralInv debtInv
      collateralDecimals debtDecimals collateralFits debtFits withdrawn repaid
      withdrawalOK repaymentOK balances admitted receivedInFull
  exact {
    withdrawalAccounting :=
      withdraw_source_spec env false withdrawal collateralMarket syncedCollateral
        collateralInv collateralDecimals withdrawn withdrawalOK
    repaymentAccounting :=
      repay_accounting_summary_nofit env repayment debtMarket syncedDebt debtInv
        debtDecimals repaid repaymentOK
    bothAssetConservation := bothAssetConservation
  }

/-! Same-asset routes use Pool `net_settle` rather than a router. These public
definitions restate the reconciliation theorem without exposing its private
helper names. -/

def StrategySettlementMarket (cache : market_cache.Cache) : Market :=
  ⟨cache.supplied.val, cache.revenue.val, cache.borrowed.val⟩

def StrategySettlementBefore (spoke : Nat)
    (entry : types.pool.PoolNetSettleEntry) : Position :=
  ⟨spoke, entry.supply_position.scaled_amount.val,
    entry.debt_position.scaled_amount.val⟩

def StrategySettlementAfter (spoke : Nat)
    (result : types.pool.PoolNetSettleResult) : Position :=
  ⟨spoke, result.supply_position.scaled_amount.val,
    result.debt_position.scaled_amount.val⟩

def StrategySettlementUsage (usage : Nat → Int) (spoke : Nat)
    (delta : Int) (key : Nat) : Int :=
  if key = spoke then usage key + delta else usage key

/-- A successful same-market settlement preserves cash and revenue and
reconciles the exact returned account/share deltas at one spoke, leaving every
other row and spoke unchanged. Controller branch selection and writes remain
linked-Wasm obligations. -/
theorem same_asset_net_settlement_vertical_spec (env : Env)
    (entry : types.pool.PoolNetSettleEntry) (market : market_cache.Cache)
    (synced : ops.synced_market env entry.hub_asset = ok market)
    (invariant : PoolInv market) (decimals : market.params.asset_decimals.val ≤ 18)
    (position : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot)
    (settled : ops.net_settle.apply env entry = ok position)
    (spoke : Nat) (otherRows : List Position) (supplyUsage debtUsage : Nat → Int)
    (before : Reconciles
      (otherRows ++ [StrategySettlementBefore spoke entry])
      (StrategySettlementMarket market) supplyUsage debtUsage) :
    let old := StrategySettlementBefore spoke entry
    let new := StrategySettlementAfter spoke position.1
    ∃ next : market_cache.Cache, position.2 = snapOf next ∧ PoolInv next ∧
      next.cash = market.cash ∧ next.revenue = market.revenue ∧
      Reconciles (otherRows ++ [new]) (StrategySettlementMarket next)
        (StrategySettlementUsage supplyUsage spoke (new.supply - old.supply))
        (StrategySettlementUsage debtUsage spoke (new.debt - old.debt)) := by
  exact net_settle_reconciles_one_position env entry market synced invariant
    decimals position settled spoke otherRows supplyUsage debtUsage before

/-! Exact first source-level failures of the extracted strategy Pool leg. -/

theorem strategy_rejects_negative_amount_first (env : Env)
    (action : types.pool.PoolAction) (charge : Bool)
    (negative : action.amount.val < 0) :
    ops.strategy.accounting env action charge = fail .assertionFailure := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have rejected : ¬ (action.amount >= 0#i128) := by
    simp [IScalar.le_equiv]
    omega
  simp [rejected, massert]

theorem strategy_rejects_negative_position_first (env : Env)
    (action : types.pool.PoolAction) (charge : Bool)
    (amountNonnegative : 0 ≤ action.amount.val)
    (positionNegative : action.position.scaled_amount.val < 0) :
    ops.strategy.accounting env action charge = fail .assertionFailure := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have amountAccepted : action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionRejected : ¬ (action.position.scaled_amount >= 0#i128) := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, positionRejected, massert]

/-- After both input validations, renewal failure is propagated exactly and
precedes fee computation or financial mutation. -/
theorem strategy_propagates_renewal_failure_after_validation (env : Env)
    (action : types.pool.PoolAction) (charge : Bool) (error : Error)
    (amountNonnegative : 0 ≤ action.amount.val)
    (positionNonnegative : 0 ≤ action.position.scaled_amount.val)
    (renewed : ops.renewed_market env action.hub_asset = fail error) :
    ops.strategy.accounting env action charge = fail error := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have amountAccepted : action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionAccepted : action.position.scaled_amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, positionAccepted, massert, renewed]

/-- After validation and successful renewal, fee-computation failure is
propagated exactly before debt minting or mutation. -/
theorem strategy_propagates_fee_failure_after_renewal (env : Env)
    (action : types.pool.PoolAction) (charge : Bool)
    (cache : market_cache.Cache) (error : Error)
    (amountNonnegative : 0 ≤ action.amount.val)
    (positionNonnegative : 0 ≤ action.position.scaled_amount.val)
    (renewed : ops.renewed_market env action.hub_asset = ok cache)
    (feeFailed : ops.strategy.compute_fee env cache action.amount charge = fail error) :
    ops.strategy.accounting env action charge = fail error := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have amountAccepted : action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionAccepted : action.position.scaled_amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, positionAccepted, massert, renewed, feeFailed]

/-- Fee-free strategy funding does not consult fee parameters and returns an
exact zero fee for every cache and amount. -/
theorem strategy_compute_fee_free_exact (env : Env) (cache : market_cache.Cache)
    (amount : Std.I128) :
    ops.strategy.compute_fee env cache amount false = ok 0#i128 := by
  rfl

/-- Once validation, renewal, fee computation and position conversion succeed,
debt-mint failure is propagated unchanged before every later financial effect. -/
theorem strategy_propagates_mint_failure (env : Env)
    (action : types.pool.PoolAction) (charge : Bool)
    (cache : market_cache.Cache) (fee : Std.I128) (position : math.fp.Ray)
    (error : Error)
    (amountNonnegative : 0 ≤ action.amount.val)
    (positionNonnegative : 0 ≤ action.position.scaled_amount.val)
    (renewed : ops.renewed_market env action.hub_asset = ok cache)
    (feeComputed : ops.strategy.compute_fee env cache action.amount charge = ok fee)
    (positionConverted :
      math.fp.Ray.from (core.convert.IntoFrom (core.convert.FromSame Std.I128))
        action.position.scaled_amount = ok position)
    (mintFailed :
      ops.borrow.mint_debt env cache position action.amount = fail error) :
    ops.strategy.accounting env action charge = fail error := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have amountAccepted : action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionAccepted : action.position.scaled_amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, positionAccepted, renewed, feeComputed,
    positionConverted, mintFailed, massert]

/-- On the fee-free path, zero that has passed both nonnegative checks and
market renewal is rejected by debt minting before any later effect. -/
theorem strategy_fee_free_rejects_zero_after_sync (env : Env)
    (action : types.pool.PoolAction) (cache : market_cache.Cache)
    (zero : action.amount.val = 0)
    (positionNonnegative : 0 ≤ action.position.scaled_amount.val)
    (synced : ops.renewed_market env action.hub_asset = ok cache) :
    ops.strategy.accounting env action false = fail .assertionFailure := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have amountAccepted : action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionAccepted : action.position.scaled_amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  simp only [amountAccepted, positionAccepted, massert, bind_ok, synced,
    strategy_compute_fee_free_exact]
  unfold ops.borrow.mint_debt validation.require_positive_amount
  have positiveRejected : ¬ (action.amount > 0#i128) := by
    simp [IScalar.lt_equiv]
    omega
  simp [positiveRejected, massert, math.fp.Ray.from, core.convert.IntoFrom.into,
    core.convert.FromSame.from]

/-- Negative control: the strategy fee specification distinguishes half-up
rounding from floor rounding at an exact half. -/
theorem strategy_fee_rounding_negative_control :
    IsHalfUp 5 2 3 ∧ ¬ IsFloor 5 2 3 := by
  norm_num [IsHalfUp, IsFloor]

end PoolAeneas.Proofs
