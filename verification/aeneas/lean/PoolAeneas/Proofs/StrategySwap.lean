import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas

namespace PoolAeneas.Proofs

/-- Balance observations on the Controller surrounding a swap of two distinct assets.
The fourth observation is taken at the output check, after refunding unspent input. -/
structure StrategySwapBalances where
  inputBefore : Int
  inputAfterRouter : Int
  outputBefore : Int
  outputAtCheck : Int

/-- Admitted arithmetic for the measured path in Controller `swap_tokens`.
`funding` is this invocation's input budget. The conditions express the input
balance checks and the final positive token receipt. -/
def StrategySwapBalances.Admitted (balances : StrategySwapBalances) (funding : Int) : Prop :=
  0 < funding ∧
  balances.inputAfterRouter ≤ balances.inputBefore ∧
  balances.inputBefore - balances.inputAfterRouter ≤ funding ∧
  balances.outputBefore < balances.outputAtCheck

private theorem StrategySwapBalances.Admitted.conservation {balances : StrategySwapBalances}
    {funding : Int} (admitted : balances.Admitted funding) :
    let spent := balances.inputBefore - balances.inputAfterRouter
    let refund := funding - spent
    let received := balances.outputAtCheck - balances.outputBefore
    0 ≤ spent ∧ 0 ≤ refund ∧ 0 < received ∧ spent + refund = funding ∧
      balances.inputAfterRouter - refund = balances.inputBefore - funding := by
  obtain ⟨_, inputDecreased, withinFunding, outputIncreased⟩ := admitted
  dsimp only
  exact ⟨by omega, by omega, by omega, by omega, by omega⟩

/-- A successful extracted Pool strategy leg and an admitted measured swap
settle the original gross amount as fee, spend, and refund. The Pool cash
debit equals the sum of the measured spend and unused funding. The received
output is strictly positive and comes from the Controller's balance change.

The router and refund executions must establish the balance observations.
The theorem operates on their exact integer deltas, corresponding to
representable signed token amounts. -/
theorem funded_strategy_swap_conserves_input
    (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (cache : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok cache)
    (invariant : PoolInv cache) (params : ParamsOk cache)
    (scaledFits : action.amount.val * 10^(27 - cache.params.asset_decimals.val) < 2^127)
    (outcome : ops.strategy.StrategyOutcome)
    (accounted : ops.strategy.accounting env action charge = ok outcome)
    (balances : StrategySwapBalances)
    (admitted : balances.Admitted outcome.mutation.amount_received.val) :
    let spent := balances.inputBefore - balances.inputAfterRouter
    let refund := outcome.mutation.amount_received.val - spent
    let received := balances.outputAtCheck - balances.outputBefore
    0 ≤ spent ∧ 0 ≤ refund ∧ 0 < received ∧
    spent + refund + outcome.fee.val = action.amount.val ∧
    outcome.cache.cash.val + spent + refund = cache.cash.val ∧
    balances.inputAfterRouter - refund =
      balances.inputBefore - outcome.mutation.amount_received.val := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, funded, _, _, _, _, _, cash, _⟩ :=
    strategy_accounting_spec env action charge cache synced invariant params scaledFits outcome accounted
  obtain ⟨spent, refund, output, sum, reserve⟩ := admitted.conservation
  dsimp only at spent refund output sum reserve ⊢
  exact ⟨spent, refund, output, by omega, by omega, reserve⟩

/-- On the distinct-token `swap_debt` path, the swap's measured output funds
the old market's repayment. The exact-transfer premise is for token paths
where the Pool receives the entire output. Router execution, the two token
transfers, and the Controller's final risk checks are separate obligations. -/
theorem swap_debt_accounting_conserves_both_assets
    (env : Env) (funding repayment : types.pool.PoolAction)
    (newMarket oldMarket : market_cache.Cache)
    (syncedNew : ops.synced_market env funding.hub_asset = ok newMarket)
    (syncedOld : ops.synced_market env repayment.hub_asset = ok oldMarket)
    (newInv : PoolInv newMarket) (oldInv : PoolInv oldMarket)
    (newParams : ParamsOk newMarket) (oldDecimals : oldMarket.params.asset_decimals.val ≤ 18)
    (fundingFits : funding.amount.val * 10^(27 - newMarket.params.asset_decimals.val) < 2^127)
    (debtFits : ∃ q : Int, IsCeil (repayment.position.scaled_amount.val * oldMarket.borrow_index.val)
      (10^27) q ∧ q < 2^127)
    (borrowed : ops.strategy.StrategyOutcome) (repaid : ops.repay.RepayOutcome)
    (funded : ops.strategy.accounting env funding true = ok borrowed)
    (settled : ops.repay.accounting env repayment = ok repaid)
    (balances : StrategySwapBalances)
    (admitted : balances.Admitted borrowed.mutation.amount_received.val)
    (receivedInFull : repayment.amount.val = balances.outputAtCheck - balances.outputBefore) :
    let spent := balances.inputBefore - balances.inputAfterRouter
    let inputRefund := borrowed.mutation.amount_received.val - spent
    let output := balances.outputAtCheck - balances.outputBefore
    0 ≤ spent ∧ 0 ≤ inputRefund ∧ 0 < output ∧
    spent + inputRefund + borrowed.fee.val = funding.amount.val ∧
    borrowed.cache.cash.val + spent + inputRefund = newMarket.cash.val ∧
    balances.inputAfterRouter - inputRefund =
      balances.inputBefore - borrowed.mutation.amount_received.val ∧
    0 ≤ repaid.overpayment.val ∧ repaid.mutation.actual_amount.val + repaid.overpayment.val = output ∧
    repaid.cache.cash.val = oldMarket.cash.val + repaid.mutation.actual_amount.val ∧
    (∀ debt : Int, IsCeil (repayment.position.scaled_amount.val * oldMarket.borrow_index.val)
        (10^27 * 10^(27 - oldMarket.params.asset_decimals.val)) debt →
      (debt ≤ output → repaid.mutation.position.scaled_amount.val = 0 ∧
        repaid.mutation.actual_amount.val = debt) ∧
      (output < debt → repaid.overpayment.val = 0 ∧
        IsFloor (output * 10^(27 - oldMarket.params.asset_decimals.val) * 10^27)
          oldMarket.borrow_index.val
          (repayment.position.scaled_amount.val - repaid.mutation.position.scaled_amount.val))) := by
  obtain ⟨spent, inputRefund, output, gross, newCash, inputBalance⟩ :=
    funded_strategy_swap_conserves_input env funding true newMarket syncedNew newInv newParams
      fundingFits borrowed funded balances admitted
  obtain ⟨_, _, _, keptWithinBudget, overpayment, _, _, repayCases, _, _, _, _, _, _, _, oldCash, _⟩ :=
    repay_accounting_spec env repayment oldMarket syncedOld oldInv oldDecimals debtFits repaid settled
  dsimp only at spent inputRefund output gross newCash inputBalance ⊢
  refine ⟨spent, inputRefund, output, gross, newCash, inputBalance, by omega, by omega, oldCash, ?_⟩
  intro debt rounded
  obtain ⟨full, partialRepay⟩ := repayCases debt rounded
  rw [receivedInFull] at full
  refine ⟨full, fun short => ?_⟩
  obtain ⟨allKept, burned⟩ := partialRepay (by omega)
  have kept := congrArg (fun n : Std.I128 => n.val) allKept
  exact ⟨by omega, by rwa [receivedInFull] at burned⟩

/-- For the distinct-token collateral swap, a normal Pool withdrawal funds
the router spend and caller refund. When the destination Pool receives the
measured output in full, its cash increases by that amount and the position
gains positive, floor-rounded supply shares. The balance premises require
the Controller to receive the withdrawal's net transfer in full and supply
the entire output. The compiled transfers and final risk checks are
separate obligations. -/
theorem swap_collateral_accounting_conserves_both_assets
    (env : Env) (withdrawal : types.pool.PoolWithdrawEntry) (supply : types.pool.PoolSupplyEntry)
    (oldMarket newMarket : market_cache.Cache)
    (syncedOld : ops.synced_market env withdrawal.action.hub_asset = ok oldMarket)
    (syncedNew : ops.synced_market env supply.action.hub_asset = ok newMarket)
    (oldInv : PoolInv oldMarket) (newInv : PoolInv newMarket)
    (oldDecimals : oldMarket.params.asset_decimals.val ≤ 18)
    (newDecimals : newMarket.params.asset_decimals.val ≤ 18)
    (oldFits : ∃ q : Int,
      IsHalfUp (withdrawal.action.position.scaled_amount.val * oldMarket.supply_index.val) (10^27) q ∧
      q < 2^127)
    (withdrawn : ops.withdraw.WithdrawOutcome)
    (supplied : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (withdrawalOK : ops.withdraw.accounting env false withdrawal = ok withdrawn)
    (supplyOK : ops.supply.apply env supply = ok supplied)
    (balances : StrategySwapBalances) (admitted : balances.Admitted withdrawn.net_transfer.val)
    (receivedInFull : supply.action.amount.val = balances.outputAtCheck - balances.outputBefore) :
    let spent := balances.inputBefore - balances.inputAfterRouter
    let refund := withdrawn.net_transfer.val - spent
    let output := balances.outputAtCheck - balances.outputBefore
    0 ≤ spent ∧ 0 ≤ refund ∧ 0 < output ∧
    spent + refund = withdrawn.mutation.actual_amount.val ∧
    withdrawn.cache.cash.val + spent + refund = oldMarket.cash.val ∧
    balances.inputAfterRouter - refund = balances.inputBefore - withdrawn.net_transfer.val ∧
    (∀ indexed rounded floor : Int,
      IsHalfUp (withdrawal.action.position.scaled_amount.val * oldMarket.supply_index.val)
        (10^27) indexed →
      IsHalfUp indexed (10^(27 - oldMarket.params.asset_decimals.val)) rounded →
      IsFloor (withdrawal.action.position.scaled_amount.val * oldMarket.supply_index.val)
        (10^27 * 10^(27 - oldMarket.params.asset_decimals.val)) floor →
      rounded ≤ withdrawal.action.amount.val →
      withdrawn.mutation.position.scaled_amount.val = 0 ∧ spent + refund = floor) ∧
    ∃ minted : Int, ∃ next : market_cache.Cache,
      IsFloor (output * 10^(27 - newMarket.params.asset_decimals.val) * 10^27)
        newMarket.supply_index.val minted ∧
      0 < minted ∧ supplied.1.position.scaled_amount.val = supply.action.position.scaled_amount.val + minted ∧
      supplied.1.actual_amount.val = output ∧ supplied.2 = snapOf next ∧
      next.supplied.val = newMarket.supplied.val + minted ∧
      next.cash.val = newMarket.cash.val + output ∧ PoolInv withdrawn.cache ∧ PoolInv next := by
  obtain ⟨spent, refund, output, sum, reserve⟩ := admitted.conservation
  obtain ⟨_, _, _, _, _, _, _, withdrawalCases, _, _, _, net, _, _, _, _, _, _, oldInvAfter, _, _, oldCash, _⟩ :=
    withdraw_accounting_spec env false withdrawal oldMarket syncedOld oldInv oldDecimals
      oldFits withdrawn withdrawalOK
  obtain ⟨_, _, minted, next, floor, _, positiveShares, _, newPosition, deposited, _, _, snapshot,
    newInvAfter, suppliedShares, newCash, _, _⟩ :=
    supply_apply_spec env supply newMarket syncedNew newInv newDecimals supplied supplyOK
  have netEqualsGross := net (by simp)
  have amount := congrArg (fun n : Std.I128 => n.val) deposited
  dsimp only at spent refund output sum reserve ⊢
  have inputGross : balances.inputBefore - balances.inputAfterRouter +
      (withdrawn.net_transfer.val - (balances.inputBefore - balances.inputAfterRouter)) =
      withdrawn.mutation.actual_amount.val := sum.trans netEqualsGross
  have fullClose := fun indexed rounded floor hi hr hf enough =>
    (withdrawalCases indexed rounded floor hi hr hf).2.1 enough
  rw [receivedInFull] at floor
  refine ⟨spent, refund, output, inputGross, by omega, reserve, ?_,
    minted, next, floor, positiveShares (by omega), newPosition, by omega, snapshot,
    suppliedShares, by omega, oldInvAfter, newInvAfter⟩
  intro indexed rounded payout indexedRound amountRound payoutRound sufficient
  obtain ⟨cleared, paid⟩ :=
    fullClose indexed rounded payout indexedRound amountRound payoutRound sufficient
  exact ⟨cleared, inputGross.trans paid⟩

/-- On the distinct-token collateral repayment path, the extracted withdrawal
and repayment legs preserve both Pool invariants. The input leg settles the
withdrawal as spend and refund. The output leg settles the observed receipt
as net repayment and overpayment. Each partial leg uses its own exact
rounding, and a full close returns the floor-valued collateral.

The balance premises require exact token transfers and measured router
output. This theorem ends before optional closing withdrawals and the
Controller's final risk checks. -/
theorem collateral_repayment_accounting_conserves_both_assets
    (env : Env) (withdrawal : types.pool.PoolWithdrawEntry) (repayment : types.pool.PoolAction)
    (collateralMarket debtMarket : market_cache.Cache)
    (syncedCollateral : ops.synced_market env withdrawal.action.hub_asset = ok collateralMarket)
    (syncedDebt : ops.synced_market env repayment.hub_asset = ok debtMarket)
    (collateralInv : PoolInv collateralMarket) (debtInv : PoolInv debtMarket)
    (collateralDecimals : collateralMarket.params.asset_decimals.val ≤ 18)
    (debtDecimals : debtMarket.params.asset_decimals.val ≤ 18)
    (collateralFits : ∃ q : Int,
      IsHalfUp (withdrawal.action.position.scaled_amount.val * collateralMarket.supply_index.val)
        (10^27) q ∧ q < 2^127)
    (debtFits : ∃ q : Int, IsCeil (repayment.position.scaled_amount.val * debtMarket.borrow_index.val)
      (10^27) q ∧ q < 2^127)
    (withdrawn : ops.withdraw.WithdrawOutcome) (repaid : ops.repay.RepayOutcome)
    (withdrawalOK : ops.withdraw.accounting env false withdrawal = ok withdrawn)
    (repaymentOK : ops.repay.accounting env repayment = ok repaid)
    (balances : StrategySwapBalances) (admitted : balances.Admitted withdrawn.net_transfer.val)
    (receivedInFull : repayment.amount.val = balances.outputAtCheck - balances.outputBefore) :
    let spent := balances.inputBefore - balances.inputAfterRouter
    let refund := withdrawn.net_transfer.val - spent
    let output := balances.outputAtCheck - balances.outputBefore
    0 ≤ spent ∧ spent < 2^127 ∧ 0 ≤ refund ∧ refund < 2^127 ∧
    0 < output ∧ output < 2^127 ∧
    spent + refund = withdrawn.mutation.actual_amount.val ∧
    withdrawn.cache.cash.val + spent + refund = collateralMarket.cash.val ∧
    balances.inputAfterRouter - refund = balances.inputBefore - withdrawn.net_transfer.val ∧
    0 ≤ repaid.overpayment.val ∧ repaid.mutation.actual_amount.val + repaid.overpayment.val = output ∧
    repaid.cache.cash.val = debtMarket.cash.val + repaid.mutation.actual_amount.val ∧
    PoolInv withdrawn.cache ∧ PoolInv repaid.cache ∧
    withdrawn.cache.supplied.val = collateralMarket.supplied.val -
      (withdrawal.action.position.scaled_amount.val - withdrawn.mutation.position.scaled_amount.val) ∧
    withdrawn.cache.revenue.val = collateralMarket.revenue.val ∧
    repaid.cache.borrowed.val = debtMarket.borrowed.val -
      (repayment.position.scaled_amount.val - repaid.mutation.position.scaled_amount.val) ∧
    (∀ indexed rounded floor : Int,
      IsHalfUp (withdrawal.action.position.scaled_amount.val * collateralMarket.supply_index.val)
        (10^27) indexed →
      IsHalfUp indexed (10^(27 - collateralMarket.params.asset_decimals.val)) rounded →
      IsFloor (withdrawal.action.position.scaled_amount.val * collateralMarket.supply_index.val)
        (10^27 * 10^(27 - collateralMarket.params.asset_decimals.val)) floor →
      (rounded ≤ withdrawal.action.amount.val →
        withdrawn.mutation.position.scaled_amount.val = 0 ∧ spent + refund = floor) ∧
      (withdrawal.action.amount.val < rounded →
        spent + refund = withdrawal.action.amount.val ∧
        IsCeil (withdrawal.action.amount.val * 10^(27 - collateralMarket.params.asset_decimals.val) * 10^27)
          collateralMarket.supply_index.val
          (withdrawal.action.position.scaled_amount.val -
            withdrawn.mutation.position.scaled_amount.val))) ∧
    (∀ debt : Int, IsCeil (repayment.position.scaled_amount.val * debtMarket.borrow_index.val)
        (10^27 * 10^(27 - debtMarket.params.asset_decimals.val)) debt →
      (debt ≤ output → repaid.mutation.position.scaled_amount.val = 0 ∧
        repaid.mutation.actual_amount.val = debt) ∧
      (output < debt → repaid.overpayment.val = 0 ∧
        IsFloor (output * 10^(27 - debtMarket.params.asset_decimals.val) * 10^27)
          debtMarket.borrow_index.val
          (repayment.position.scaled_amount.val - repaid.mutation.position.scaled_amount.val))) := by
  obtain ⟨spent, refund, output, noMissingInput, reserve⟩ := admitted.conservation
  obtain ⟨_, _, _, _, _, _, _, withdrawalCases, _, _, _, net, _, _, _, _, _, _, collateralAfter,
      _, reservedShares, collateralCash, _⟩ :=
    withdraw_accounting_spec env false withdrawal collateralMarket syncedCollateral collateralInv
      collateralDecimals collateralFits withdrawn withdrawalOK
  obtain ⟨_, _, _, keptWithinBudget, overpayment, _, _, repaymentCases, _, _, _, _, _, debtAfter,
      debtShares, debtCash, _⟩ :=
    repay_accounting_spec env repayment debtMarket syncedDebt debtInv debtDecimals debtFits repaid repaymentOK
  have netEqualsGross := net (by simp)
  obtain ⟨feeShares, _, noFee, _, collateralShares, collateralRevenue⟩ := reservedShares
  have noFeeShares : feeShares = 0 := noFee (by simp)
  rw [noFeeShares, add_zero] at collateralShares collateralRevenue
  have fundedRange := (i128_bounds withdrawn.net_transfer).2
  have repaymentRange := (i128_bounds repayment.amount).2
  dsimp only at spent refund output noMissingInput reserve ⊢
  have gross := noMissingInput.trans netEqualsGross
  refine ⟨spent, by omega, refund, by omega, output, by omega, gross, by omega, reserve,
    by omega, by omega, debtCash, collateralAfter, debtAfter, collateralShares, collateralRevenue,
    debtShares, ?_, ?_⟩
  · intro indexed rounded floor hi hr hf
    obtain ⟨_, fullClose, partialClose, _⟩ := withdrawalCases indexed rounded floor hi hr hf
    exact ⟨fun enough => ⟨(fullClose enough).1, gross.trans (fullClose enough).2⟩,
      fun short => ⟨gross.trans (partialClose short).1, (partialClose short).2⟩⟩
  · intro debt rounded
    obtain ⟨full, partialRepay⟩ := repaymentCases debt rounded
    rw [receivedInFull] at full
    refine ⟨full, fun short => ?_⟩
    obtain ⟨allKept, burned⟩ := partialRepay (by omega)
    have kept := congrArg (fun n : Std.I128 => n.val) allKept
    exact ⟨by omega, by rwa [receivedInFull] at burned⟩

end PoolAeneas.Proofs
