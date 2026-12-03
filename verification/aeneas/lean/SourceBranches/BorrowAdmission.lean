import PoolAeneas.Proofs.BorrowVertical

open Aeneas Aeneas.Std Result FixedPoint.Spec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.BorrowAdmission

private theorem mint_amount_positive (cache : market_cache.Cache) (amount : I128) (minted : math.fp.Ray)
    (positive : 0 < amount.val) (decimals : cache.params.asset_decimals.val ≤ 18)
    (index : 0 < cache.borrow_index.val)
    (scaled : market_cache.scale.Cache.calculate_scaled_borrow cache amount = ok minted) :
    0 < minted.val := by
  have rounded := (calculate_scaled_borrow_eq_ok cache.env amount cache.params.asset_decimals
    cache.borrow_index minted (by omega) index (by
      simpa [market_cache.scale.Cache.calculate_scaled_borrow] using scaled)).2
  unfold IsCeil at rounded
  rw [ite_eq_left index] at rounded
  have numeratorPositive : 0 < amount.val * 10^(27 - cache.params.asset_decimals.val) * 10^27 :=
    mul_pos (mul_pos positive (by positivity)) (by norm_num)
  by_contra nonpositive
  exact (not_lt_of_ge (mul_nonpos_of_nonpos_of_nonneg (le_of_not_gt nonpositive) index.le))
    (lt_of_lt_of_le numeratorPositive rounded.1)

private def remainingBorrow (env : Env) (after : market_cache.Cache)
    (next : math.fp.Ray) (amount : I128) : Result ops.borrow.BorrowOutcome := do
  guards.require_within_entry_ceiling env after
  guards.require_utilization_below_max env after
  guards.require_supply_for_debt env after
  let debited ← market_cache.cash.Cache.debit_cash after amount
  let snap ← market_cache.Cache.commit debited
  let mutation ← market_cache.report.Cache.position_mutation debited next amount
  ok ⟨debited, mutation, snap⟩

/-- In the supported market domain, checked ceiling scaling of a positive
principal makes accounting continue past the defensive zero-share check.
Every later checked operation still runs, including any rejection. -/
def mintRoundsToZeroUnreachable : Prop :=
  ∀ env (entry : types.pool.PoolBorrowEntry) cache position minted,
    ops.load_leg env entry.action = ok (cache, position) →
    0 < entry.action.amount.val →
    market_cache.cash.Cache.require_reserves cache entry.action.amount = ok () →
    guards.require_liquidation_buffer env cache entry.action.amount = ok () →
    cache.params.asset_decimals.val ≤ 18 → 0 < cache.borrow_index.val →
    market_cache.scale.Cache.calculate_scaled_borrow cache entry.action.amount = ok minted →
    ops.borrow.accounting env entry = (do
      let next ← math.fp.Ray.checked_add position env minted
      let after ← market_cache.shares.Cache.mint_debt cache minted
      remainingBorrow env after next entry.action.amount)

theorem mint_rounds_to_zero_unreachable : mintRoundsToZeroUnreachable := by
  intro env entry cache position minted load positive reserves buffer decimals index scaled
  have mintedPositive := mint_amount_positive cache entry.action.amount minted positive decimals index scaled
  simp [ops.borrow.accounting, ops.borrow.mint_debt, load,
    validation.require_positive_amount, positive, reserves, buffer, scaled,
    math.fp.Ray.raw, mintedPositive, massert, Std.bind_assoc, remainingBorrow]

/-- The successful prefix shared by the final three guards. These equations
fix the generated call order and the actual cache the guards inspect. -/
def MintGuardPrefix (env : Env) (entry : types.pool.PoolBorrowEntry)
    (cache after : market_cache.Cache) (position minted next : math.fp.Ray) : Prop :=
  ops.load_leg env entry.action = ok (cache, position) ∧
  validation.require_positive_amount env entry.action.amount = ok () ∧
  market_cache.cash.Cache.require_reserves cache entry.action.amount = ok () ∧
  guards.require_liquidation_buffer env cache entry.action.amount = ok () ∧
  market_cache.scale.Cache.calculate_scaled_borrow cache entry.action.amount = ok minted ∧
  0 < minted.val ∧
  math.fp.Ray.checked_add position env minted = ok next ∧
  market_cache.shares.Cache.mint_debt cache minted = ok after

private theorem after_share_updates
    {env entry cache after position minted next}
    (reached : MintGuardPrefix env entry cache after position minted next) :
    ops.borrow.accounting env entry = remainingBorrow env after next entry.action.amount := by
  obtain ⟨load, positive, reserves, buffer, scaling, nonzero, checked, shares⟩ := reached
  simp [ops.borrow.accounting, ops.borrow.mint_debt, load, positive, reserves, buffer,
    scaling, math.fp.Ray.raw, nonzero, checked, shares, massert, Std.bind_assoc, remainingBorrow]

/-- A representable mint that exceeds either post-mint entry ceiling
rejects before the utilization check, cash debit, or commit. -/
def borrowMarketCeiling : Prop :=
  ∀ env entry cache after position minted next,
    MintGuardPrefix env entry cache after position minted next →
    0 ≤ after.supplied.val → 0 ≤ after.supply_index.val →
    0 ≤ after.borrowed.val → 0 ≤ after.borrow_index.val →
    ¬ (EntryFits after.supplied.val after.supply_index.val ∧
      EntryFits after.borrowed.val after.borrow_index.val) →
    ops.borrow.accounting env entry = fail .assertionFailure

theorem borrow_market_ceiling : borrowMarketCeiling := by
  intro env entry cache after position minted next reached supply supplyIndex debt debtIndex tooHigh
  rw [after_share_updates reached, remainingBorrow,
    require_within_entry_ceiling_outcome env after supply supplyIndex debt debtIndex]
  simp [massert, tooHigh]

/-- For a solvent entry-ceiling check followed by successful checked
valuation, exceeding allowed utilization is the first failing guard. -/
def borrowUtilizationAboveMax : Prop :=
  ∀ env entry cache after position minted next (borrowed supplied allowed : math.fp.Ray),
    MintGuardPrefix env entry cache after position minted next →
    guards.require_within_entry_ceiling env after = ok () →
    after.supplied.val ≠ 0 →
    math.fp.Ray.mul_ceil after.borrowed env after.borrow_index = ok borrowed →
    borrowed.val ≠ 0 →
    math.fp.Ray.mul_floor after.supplied env after.supply_index = ok supplied →
    math.fp.Ray.mul_floor supplied env after.params.max_utilization = ok allowed →
    allowed.val < borrowed.val →
    ops.borrow.accounting env entry = fail .assertionFailure

theorem borrow_utilization_above_max : borrowUtilizationAboveMax := by
  intro env entry cache after position minted next borrowed supplied allowed reached ceiling
    supplyNonzero computeBorrow debtNonzero computeSupply computeAllowed above
  have denied : guards.require_utilization_below_max env after = fail .assertionFailure := by
    unfold guards.require_utilization_below_max
    simp [market_cache.Cache.impl.supplied, market_cache.Cache.impl.borrowed,
      market_cache.Cache.impl.borrow_index, market_cache.Cache.impl.supply_index,
      market_cache.Cache.impl.params, ray_eq_eq, zero_val, supplyNonzero,
      computeBorrow, debtNonzero, computeSupply, computeAllowed, ray_le_eq, above, massert]
  rw [after_share_updates reached]
  simp [remainingBorrow, ceiling, denied]

/-- Zero supply bypasses utilization, then nonzero debt rejects at the
generated supply-for-debt guard before any cash debit or commit. -/
def borrowDebtWithoutSupply : Prop :=
  ∀ env entry cache after position minted next,
    MintGuardPrefix env entry cache after position minted next →
    guards.require_within_entry_ceiling env after = ok () →
    after.supplied.val = 0 → after.borrowed.val ≠ 0 →
    ops.borrow.accounting env entry = fail .assertionFailure

theorem borrow_debt_without_supply : borrowDebtWithoutSupply := by
  intro env entry cache after position minted next reached ceiling noSupply hasDebt
  have skipped : guards.require_utilization_below_max env after = ok () := by
    simp [guards.require_utilization_below_max, market_cache.Cache.impl.supplied,
      ray_eq_eq, zero_val, noSupply]
  have denied : guards.require_supply_for_debt env after = fail .assertionFailure := by
    simp [guards.require_supply_for_debt, market_cache.Cache.impl.supplied,
      market_cache.Cache.impl.borrowed, ray_eq_eq, ray_ne_eq, zero_val, noSupply, hasDebt, massert]
  rw [after_share_updates reached]
  simp [remainingBorrow, ceiling, skipped, denied]

end SourceBranches.BorrowAdmission
