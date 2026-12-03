import SourceBranches.StrategySeize

open Aeneas Aeneas.Std Result FixedPoint.Spec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.StrategyArithmetic

/-- Once a positive principal reaches a successful ceiling conversion in a
market with a positive borrow index, the zero-share guard cannot reject.
The continuation retains all subsequent checked operations and guards. -/
def mintRoundsToZeroUnreachable : Prop :=
  ∀ env (action : types.pool.PoolAction) charge cache fee minted,
    StrategySeize.StrategyMintPrefix env action charge cache fee →
    0 < action.amount.val →
    market_cache.cash.Cache.require_reserves cache action.amount = ok () →
    guards.require_liquidation_buffer env cache action.amount = ok () →
    cache.params.asset_decimals.val ≤ 18 →
    0 < cache.borrow_index.val →
    market_cache.scale.Cache.calculate_scaled_borrow cache action.amount = ok minted →
    0 < minted.val ∧
      ops.strategy.accounting env action charge = (do
        let next ← math.fp.Ray.checked_add action.position.scaled_amount env minted
        let debt ← market_cache.shares.Cache.mint_debt cache minted
        guards.require_within_entry_ceiling env debt
        guards.require_utilization_below_max env debt
        guards.require_supply_for_debt env debt
        let feeRay ← math.fp.Ray.from_asset env fee debt.params.asset_decimals
        let booked ← interest.add_protocol_revenue debt feeRay
        guards.require_within_entry_ceiling env booked
        let net ← lift (I128.checked_sub action.amount fee)
        let draw ← core.option.Option.unwrap_or_else
          ops.strategy.accounting.closure.Insts.CoreOpsFunctionFnOnceTupleI128 net env
        let after ← market_cache.cash.Cache.debit_cash booked draw
        let _ ← market_cache.Cache.commit after
        let mutation ← market_cache.report.Cache.strategy_mutation after next action.amount draw
        ok { cache := after, mutation, fee })

theorem mint_rounds_to_zero_unreachable : mintRoundsToZeroUnreachable := by
  intro env action charge cache fee minted admitted amount reserves buffer decimals index scaled
  obtain ⟨priorAmount, priorShares, renewed, computedFee⟩ := admitted
  have rounded := (calculate_scaled_borrow_eq_ok cache.env action.amount cache.params.asset_decimals
    cache.borrow_index minted (by omega) index (by
      simpa [market_cache.scale.Cache.calculate_scaled_borrow] using scaled)).2
  have positive : 0 < minted.val := by
    unfold IsCeil at rounded
    rw [ite_eq_left index] at rounded
    have numerator : 0 < action.amount.val * 10^(27 - cache.params.asset_decimals.val) * 10^27 :=
      mul_pos (mul_pos amount (by positivity)) (by norm_num)
    by_contra nonpositive
    have product := mul_nonpos_of_nonpos_of_nonneg (le_of_not_gt nonpositive) index.le
    exact (not_lt_of_ge product) (lt_of_lt_of_le numerator rounded.1)
  refine ⟨positive, ?_⟩
  simp [ops.strategy.accounting, ops.borrow.mint_debt, validation.require_nonneg_amount,
    validation.require_positive_amount, priorAmount, priorShares, renewed, computedFee,
    ray_from_same, amount, reserves, buffer, scaled, math.fp.Ray.raw, positive,
    market_cache.Cache.impl.params, massert, Std.bind_assoc]

end SourceBranches.StrategyArithmetic
