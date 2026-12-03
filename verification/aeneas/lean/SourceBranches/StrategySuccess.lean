import PoolAeneas.Proofs.StrategyVertical

open Aeneas Aeneas.Std Result pool_aeneas PoolAeneas.Proofs
open FixedPoint.Spec

namespace SourceBranches.StrategySuccess

/-- A successful fee-free strategy computes the full principal as the payout
and debits exactly that amount. No protocol revenue or supply shares change. -/
def noFee : Prop :=
  ∀ env (action : types.pool.PoolAction) (market : market_cache.Cache) outcome,
    ops.synced_market env action.hub_asset = ok market → PoolInv market → ParamsOk market →
    ops.strategy.accounting env action false = ok outcome →
    0 < action.amount.val ∧ outcome.fee.val = 0 ∧
    outcome.mutation.actual_amount = action.amount ∧
    outcome.mutation.amount_received.val = action.amount.val ∧
    outcome.cache.cash.val = market.cash.val - action.amount.val ∧
    outcome.cache.revenue = market.revenue ∧ outcome.cache.supplied = market.supplied ∧
    outcome.mutation.market_index = indexOf market ∧
    outcome.mutation.asset_decimals = market.params.asset_decimals ∧
    PoolInv outcome.cache ∧ ValueCeil outcome.cache ∧
    (∃ u, guards.require_within_entry_ceiling env outcome.cache = ok u) ∧
    ∃ minted : Int,
      IsCeil (action.amount.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
        market.borrow_index.val minted ∧ 0 < minted ∧
      outcome.mutation.position.scaled_amount.val = action.position.scaled_amount.val + minted ∧
      outcome.cache.borrowed.val = market.borrowed.val + minted ∧
      outcome.cache = { market with borrowed := outcome.cache.borrowed, cash := outcome.cache.cash }

theorem no_fee : noFee := by
  intro env action market outcome synced invariant params accounted
  have fits := strategy_success_amount_fits env action false market synced
    (by have := params.1; omega) outcome accounted
  obtain ⟨positive, _, _, _, _, free, minted, rounded, mintedPositive, position, principal, payout,
    index, decimals, afterInvariant, borrowed, booking, cash, frame, entryCeiling⟩ :=
      strategy_accounting_spec env action false market synced invariant params fits outcome accounted
  have fee := free rfl
  obtain ⟨booked, _, noBooked, revenue, supply⟩ := booking
  rw [noBooked fee, add_zero] at revenue supply
  have revenueEq := ray_val_inj.mpr revenue
  have supplyEq := ray_val_inj.mpr supply
  have ceiling := strategy_keeps_ceiling env action false market synced invariant params fits outcome accounted
  refine ⟨positive, fee, principal, by omega, by omega, revenueEq, supplyEq, index, decimals,
    afterInvariant, ceiling, entryCeiling, minted, rounded, mintedPositive, position, borrowed, ?_⟩
  rw [frame, revenueEq, supplyEq]

/-- The fee-mode result provides the exact half-up fee with the positive-rate
minimum, floor-rounded fee shares capped by headroom, and the net payout. -/
def withFee : Prop :=
  ∀ env (action : types.pool.PoolAction) (market : market_cache.Cache) outcome,
    ops.synced_market env action.hub_asset = ok market → PoolInv market → ParamsOk market →
    ops.strategy.accounting env action true = ok outcome →
    ∃ minted rounded feeShareFloor booked : Int,
      StrategyOriginationSummary env action market outcome minted rounded feeShareFloor booked

theorem with_fee : withFee := by
  intro env action market outcome synced invariant params accounted
  exact strategy_origination_vertical_spec env action market synced invariant params outcome accounted

end SourceBranches.StrategySuccess
