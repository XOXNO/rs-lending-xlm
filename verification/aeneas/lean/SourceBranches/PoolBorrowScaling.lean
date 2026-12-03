import PoolAeneas.Proofs.BorrowVertical

open Aeneas Aeneas.Std Result FixedPoint.Spec pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolBorrowScaling

structure ScalingPrefix (env : Env) (entry : types.pool.PoolBorrowEntry)
    (cache : market_cache.Cache) : Prop where
  loaded : ∃ position, ops.load_leg env entry.action = ok (cache, position)
  positive : 0 < entry.action.amount.val
  reserves : entry.action.amount.val ≤ cache.cash.val
  buffer : guards.require_liquidation_buffer env cache entry.action.amount = ok ()

private theorem scaling_failure {env entry cache error}
    (reached : ScalingPrefix env entry cache)
    (failure : rates.scaling.calculate_scaled_borrow cache.env entry.action.amount
      cache.params.asset_decimals cache.borrow_index = fail error) :
    ops.borrow.accounting env entry = fail error := by
  obtain ⟨⟨position, load⟩, positive, reserves, buffer⟩ := reached
  have admitted : entry.action.amount > 0#i128 := by
    simpa [IScalar.lt_equiv] using positive
  simp [ops.borrow.accounting, load, ops.borrow.mint_debt,
    validation.require_positive_amount, market_cache.cash.Cache.require_reserves,
    admitted, reserves, massert, buffer, market_cache.scale.Cache.calculate_scaled_borrow,
    failure]

/-- In the reached debt-mint conversion, the checked asset rescale succeeds
before the zero borrow index is rejected by the generated divisor guard. -/
def zeroBorrowIndex : Prop :=
  ∀ env entry cache,
    ScalingPrefix env entry cache →
    cache.params.asset_decimals.val < 27 →
    (-2^127 ≤ entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) ∧
      entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) < 2^127) →
    cache.borrow_index = 0#i128 →
    ops.borrow.accounting env entry = fail .assertionFailure

theorem zero_borrow_index : zeroBorrowIndex := by
  intro env entry cache reached supported fits zero
  obtain ⟨_, scaled, _⟩ := spec_imp_eq_ok
    (from_asset_spec cache.env entry.action.amount cache.params.asset_decimals supported fits)
  apply scaling_failure reached
  simp [rates.scaling.calculate_scaled_borrow, scaled, zero, math.fp.Ray.div_ceil,
    math.fp_core.mul_div_ceil, math.fp_core.require_nonzero_divisor, massert]

/-- A successful load from an admitted market excludes this zero-index case. -/
theorem reached_borrow_index_positive {env entry cache initial}
    (reached : ScalingPrefix env entry cache)
    (loaded : market_cache.Cache.load env entry.action.hub_asset = ok initial)
    (invariant : PoolInv initial)
    (validRates : PoolAeneas.RatesProofs.ValidRateModel initial.params) :
    0 < cache.borrow_index.val := by
  obtain ⟨position, leg⟩ := reached.loaded
  obtain ⟨_, _, synced, _⟩ := load_leg_ok env entry.action cache position leg
  exact (spec_ok_eq (synced_market_spec env _ initial loaded invariant validRates) synced).1.bi_pos

/-- An out-of-range asset rescale rejects before debt division, including
when the borrow index would itself fail the divisor guard. -/
def borrowRescaleOverflow : Prop :=
  ∀ env entry cache,
    ScalingPrefix env entry cache →
    cache.params.asset_decimals.val < 27 →
    ¬ (-2^127 ≤ entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) ∧
      entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) < 2^127) →
    ops.borrow.accounting env entry = fail .panic

theorem borrow_rescale_overflow : borrowRescaleOverflow := by
  intro env entry cache reached supported overflow
  have digits : constants.shared.RAY_DECIMALS.val = 27 := by simp [constants.shared.RAY_DECIMALS]
  have rejected := rescale_up_overflow
    math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128
    cache.env entry.action.amount cache.params.asset_decimals constants.shared.RAY_DECIMALS
    cache.env (by simpa only [digits] using supported)
    (Or.inr (by simpa only [digits] using overflow))
  apply scaling_failure reached
  simp [rates.scaling.calculate_scaled_borrow, math.fp.Ray.from_asset, math.fp_core.rescale_half_up,
    rejected]

end SourceBranches.PoolBorrowScaling
