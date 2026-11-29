import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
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
  obtain ⟨_, inputDecreased, withinFunding, outputIncreased⟩ := admitted
  dsimp only
  refine ⟨by omega, by omega, by omega, ?_, ?_, by omega⟩
  · omega
  · omega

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

end PoolAeneas.Proofs
