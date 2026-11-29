import PoolAeneas.Proofs.Legs2
import PoolAeneas.Proofs.Reconciliation

open Aeneas Aeneas.Std Result
open pool_aeneas
open PoolAeneas.Reconciliation

namespace PoolAeneas.Proofs

private def marketShares (cache : market_cache.Cache) : Market :=
  ⟨cache.supplied.val, cache.revenue.val, cache.borrowed.val⟩

private def beforeRow (spoke : Nat) (entry : types.pool.PoolNetSettleEntry) : Position :=
  ⟨spoke, entry.supply_position.scaled_amount.val, entry.debt_position.scaled_amount.val⟩

private def afterRow (spoke : Nat) (result : types.pool.PoolNetSettleResult) : Position :=
  ⟨spoke, result.supply_position.scaled_amount.val, result.debt_position.scaled_amount.val⟩

private def adjustUsage (usage : Nat → Int) (spoke : Nat) (delta : Int) (key : Nat) : Int :=
  if key = spoke then usage key + delta else usage key

/-- Extracted same-market settlement preserves cash and revenue and restores
    account, market and spoke share reconciliation when the Controller commits
    the two returned position balances and their exact deltas at its spoke.
    Every other account row and spoke is unchanged. The compiled Controller
    writes and their link to the returned Pool values are separate premises. -/
theorem net_settle_reconciles_one_position
    (env : Env) (entry : types.pool.PoolNetSettleEntry)
    (market : market_cache.Cache) (synced : ops.synced_market env entry.hub_asset = ok market)
    (invariant : PoolInv market) (decimals : market.params.asset_decimals.val ≤ 18)
    (position : types.pool.PoolNetSettleResult × types.pool.MarketStateSnapshot)
    (settled : ops.net_settle.apply env entry = ok position)
    (spoke : Nat) (otherRows : List Position) (supplyUsage debtUsage : Nat → Int)
    (before : Reconciles (otherRows ++ [beforeRow spoke entry]) (marketShares market)
      supplyUsage debtUsage) :
    let old := beforeRow spoke entry
    let new := afterRow spoke position.1
    ∃ next : market_cache.Cache, position.2 = snapOf next ∧ PoolInv next ∧
      next.cash = market.cash ∧ next.revenue = market.revenue ∧
      Reconciles (otherRows ++ [new]) (marketShares next)
        (adjustUsage supplyUsage spoke (new.supply - old.supply))
        (adjustUsage debtUsage spoke (new.debt - old.debt)) := by
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, next, snapshot, nextInvariant, _,
    supplied, borrowed, shape⟩ :=
    net_settle_apply_spec env entry market synced invariant decimals position settled
  have cash : next.cash = market.cash := by rw [shape]
  have revenue : next.revenue = market.revenue := by rw [shape]
  dsimp only
  refine ⟨next, snapshot, nextInvariant, cash, revenue, ?_⟩
  apply replacement_preserves_reconciliation (marketShares market) (marketShares next)
    _ _ otherRows [beforeRow spoke entry] [afterRow spoke position.1] supplyUsage debtUsage
  · exact List.Perm.refl _
  · exact List.Perm.refl _
  · exact before
  · simp only [marketShares, accountSupply, beforeRow, afterRow, List.map_cons,
      List.map_nil, List.sum_cons, List.sum_nil, add_zero, revenue]
    omega
  · simp only [marketShares, accountDebt, beforeRow, afterRow, List.map_cons,
      List.map_nil, List.sum_cons, List.sum_nil, add_zero]
    omega
  · intro key
    by_cases assigned : key = spoke
    · subst key
      simp [adjustUsage, accountSupply, forSpoke, beforeRow, afterRow]
    · have different := Ne.symm assigned
      simp [adjustUsage, accountSupply, forSpoke, beforeRow, afterRow, assigned, different]
  · intro key
    by_cases assigned : key = spoke
    · subst key
      simp [adjustUsage, accountDebt, forSpoke, beforeRow, afterRow]
    · have different := Ne.symm assigned
      simp [adjustUsage, accountDebt, forSpoke, beforeRow, afterRow, assigned, different]

end PoolAeneas.Proofs
