import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result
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

end PoolAeneas.Proofs
