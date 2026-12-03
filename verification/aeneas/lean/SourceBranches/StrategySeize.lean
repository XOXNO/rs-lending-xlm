import PoolAeneas.Proofs.StrategyVertical
import PoolAeneas.Proofs.BorrowVertical

open Aeneas Aeneas.Std Result
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.StrategySeize

def strategyNegativeAmount : Prop :=
  ∀ env (action : types.pool.PoolAction) charge, action.amount.val < 0 →
    ops.strategy.accounting env action charge = fail .assertionFailure

theorem strategy_negative_amount : strategyNegativeAmount := strategy_rejects_negative_amount_first

def strategyNegativeShares : Prop :=
  ∀ env (action : types.pool.PoolAction) charge, 0 ≤ action.amount.val →
    action.position.scaled_amount.val < 0 →
    ops.strategy.accounting env action charge = fail .assertionFailure

theorem strategy_negative_shares : strategyNegativeShares := strategy_rejects_negative_position_first

/-- The accounting inputs have passed validation, market renewal, and fee admission. -/
def StrategyMintPrefix (env : Env) (action : types.pool.PoolAction) (charge : Bool)
    (cache : market_cache.Cache) (fee : I128) : Prop :=
  0 ≤ action.amount.val ∧ 0 ≤ action.position.scaled_amount.val ∧
  ops.renewed_market env action.hub_asset = ok cache ∧
  ops.strategy.compute_fee env cache action.amount charge = ok fee

private theorem strategy_mint_failure {env action charge cache fee error}
    (admitted : StrategyMintPrefix env action charge cache fee)
    (failure : ops.borrow.mint_debt env cache action.position.scaled_amount action.amount = fail error) :
    ops.strategy.accounting env action charge = fail error := by
  obtain ⟨amount, position, renewed, feeComputed⟩ := admitted
  exact strategy_propagates_mint_failure env action charge cache fee _ error amount position
    renewed feeComputed (by simp [ray_from_same]) failure

/-- Zero reaches the mint's strict positivity check once fee admission succeeds.
A positive minimum fee can reject zero earlier in the charged path. -/
def strategyZeroPrincipal : Prop :=
  ∀ env (action : types.pool.PoolAction) charge cache fee,
    action.amount.val = 0 → StrategyMintPrefix env action charge cache fee →
    ops.strategy.accounting env action charge = fail .assertionFailure

theorem strategy_zero_principal : strategyZeroPrincipal := by
  intro env action charge cache fee zero admitted
  apply strategy_mint_failure admitted
  simp [ops.borrow.mint_debt, validation.require_positive_amount, zero, massert]

def strategyInsufficientReserves : Prop :=
  ∀ env (action : types.pool.PoolAction) charge cache fee,
    StrategyMintPrefix env action charge cache fee → 0 < action.amount.val →
    cache.cash.val < action.amount.val →
    ops.strategy.accounting env action charge = fail .assertionFailure

theorem strategy_insufficient_reserves : strategyInsufficientReserves := by
  intro env action charge cache fee admitted positive short
  exact strategy_mint_failure admitted (mint_debt_rejects_insufficient_reserves_first
    env cache action.position.scaled_amount action.amount positive short)

/-- The actual reserve computation supplies the exact values tested by the
buffer guard. Its arithmetic and the preceding cash reserve check both pass. -/
def strategyLiquidationBuffer : Prop :=
  ∀ env (action : types.pool.PoolAction) charge cache fee supplied reserve,
    StrategyMintPrefix env action charge cache fee → 0 < action.amount.val →
    action.amount.val ≤ cache.cash.val →
    market_cache.scale.Cache.unscale_supply_floor cache cache.supplied = ok supplied →
    math.fp.Bps.apply_to_ceil constants.pool.LIQUIDATION_BUFFER_BPS env supplied = ok reserve →
    cache.cash.val - action.amount.val < reserve.val →
    ops.strategy.accounting env action charge = fail .assertionFailure

theorem strategy_liquidation_buffer : strategyLiquidationBuffer := by
  intro env action charge cache fee supplied reserve admitted positive reserved assets buffer short
  apply strategy_mint_failure admitted
  apply mint_debt_propagates_liquidation_buffer_failure _ _ _ _ _ positive reserved
  have cashBound := i128_bounds cache.cash
  have amountBound := i128_bounds action.amount
  simp only [guards.require_liquidation_buffer, market_cache.Cache.impl.supplied,
    market_cache.Cache.impl.cash, assets, bps_from_same, buffer, lift, bind_ok,
    IScalar.le_equiv, ge_iff_le]
  rw [sat_sub_val cache.cash action.amount (by omega) (by omega)]
  simp [massert, not_le_of_gt short]

/-- At the fee comparison, the generated fee already exceeds principal. -/
def strategyFeeAbovePrincipal : Prop :=
  ∀ env (action : types.pool.PoolAction) cache rate fee,
    0 ≤ action.amount.val → 0 ≤ action.position.scaled_amount.val →
    ops.renewed_market env action.hub_asset = ok cache →
    I128.Insts.CoreConvertFromU32.from cache.params.flashloan_fee = ok rate →
    math.fp.Bps.flash_loan_fee_on rate env action.amount = ok fee →
    action.amount.val < fee.val → ops.strategy.accounting env action true = fail .assertionFailure

theorem strategy_fee_above_principal : strategyFeeAbovePrincipal := by
  intro env action cache rate fee amount position renewed rateDecoded computed above
  apply strategy_propagates_fee_failure_after_renewal env action true cache _ amount position renewed
  simp [ops.strategy.compute_fee, market_cache.Cache.impl.params, rateDecoded, bps_from_same,
    computed, massert, not_le_of_gt above]

/-- The debt mint has reached its market-level guards, with its checked
position and debt-share updates both complete. -/
def MarketGuardInputs (env : Env) (action : types.pool.PoolAction)
    (cache after : market_cache.Cache) (minted position : math.fp.Ray) : Prop :=
  0 < action.amount.val ∧
  market_cache.cash.Cache.require_reserves cache action.amount = ok () ∧
  guards.require_liquidation_buffer env cache action.amount = ok () ∧
  market_cache.scale.Cache.calculate_scaled_borrow cache action.amount = ok minted ∧
  0 < minted.val ∧
  math.fp.Ray.checked_add action.position.scaled_amount env minted = ok position ∧
  market_cache.shares.Cache.mint_debt cache minted = ok after

private theorem mint_reaches_market_guards {env action cache after minted position}
    (admitted : MarketGuardInputs env action cache after minted position) :
    ops.borrow.mint_debt env cache action.position.scaled_amount action.amount = (do
      guards.require_within_entry_ceiling env after
      guards.require_utilization_below_max env after
      guards.require_supply_for_debt env after
      ok (after, position)) := by
  obtain ⟨positive, reserves, buffer, scaling, nonzero, added, shares⟩ := admitted
  simp [ops.borrow.mint_debt, validation.require_positive_amount, positive, reserves, buffer,
    scaling, math.fp.Ray.raw, nonzero, added, shares, massert]

private theorem rejected_ceiling (env : Env) (cache : market_cache.Cache)
    (supply : 0 ≤ cache.supplied.val) (supplyIndex : 0 ≤ cache.supply_index.val)
    (debt : 0 ≤ cache.borrowed.val) (debtIndex : 0 ≤ cache.borrow_index.val)
    (above : ¬ (EntryFits cache.supplied.val cache.supply_index.val ∧
      EntryFits cache.borrowed.val cache.borrow_index.val)) :
    guards.require_within_entry_ceiling env cache = fail .assertionFailure := by
  rw [require_within_entry_ceiling_outcome env cache supply supplyIndex debt debtIndex]
  simp [massert, above]

/-- The generated strategy checks the same ceiling after the debt update and
again after booking fee shares. The first reached ceiling rejection wins. -/
def strategyMarketCeiling : Prop :=
  ∀ env (action : types.pool.PoolAction) charge cache fee,
    StrategyMintPrefix env action charge cache fee →
    (∃ after minted position,
      MarketGuardInputs env action cache after minted position ∧
      0 ≤ after.supplied.val ∧ 0 ≤ after.supply_index.val ∧
      0 ≤ after.borrowed.val ∧ 0 ≤ after.borrow_index.val ∧
      ¬ (EntryFits after.supplied.val after.supply_index.val ∧
        EntryFits after.borrowed.val after.borrow_index.val)) ∨
    (∃ after position feeRay booked,
      ops.borrow.mint_debt env cache action.position.scaled_amount action.amount = ok (after, position) ∧
      math.fp.Ray.from_asset env fee after.params.asset_decimals = ok feeRay ∧
      interest.add_protocol_revenue after feeRay = ok booked ∧
      0 ≤ booked.supplied.val ∧ 0 ≤ booked.supply_index.val ∧
      0 ≤ booked.borrowed.val ∧ 0 ≤ booked.borrow_index.val ∧
      ¬ (EntryFits booked.supplied.val booked.supply_index.val ∧
        EntryFits booked.borrowed.val booked.borrow_index.val)) →
    ops.strategy.accounting env action charge = fail .assertionFailure

theorem strategy_market_ceiling : strategyMarketCeiling := by
  intro env action charge cache fee admitted rejected
  rcases rejected with ⟨after, minted, position, inputs, supply, si, debt, bi, above⟩ |
    ⟨after, position, feeRay, booked, mint, feeScaled, feeBooked, supply, si, debt, bi, above⟩
  · apply strategy_mint_failure admitted
    simp [mint_reaches_market_guards inputs, rejected_ceiling env after supply si debt bi above]
  · obtain ⟨amount, prior, renewed, feeComputed⟩ := admitted
    simp [ops.strategy.accounting, validation.require_nonneg_amount, massert, amount, prior,
      renewed, feeComputed, ray_from_same, mint, market_cache.Cache.impl.params,
      feeScaled, feeBooked, rejected_ceiling env booked supply si debt bi above]

def strategyUtilizationAboveMax : Prop :=
  ∀ env (action : types.pool.PoolAction) charge cache fee after minted position
      (borrowed supplied allowed : math.fp.Ray),
    StrategyMintPrefix env action charge cache fee →
    MarketGuardInputs env action cache after minted position →
    guards.require_within_entry_ceiling env after = ok () →
    after.supplied.val ≠ 0 →
    math.fp.Ray.mul_ceil after.borrowed env after.borrow_index = ok borrowed →
    borrowed.val ≠ 0 →
    math.fp.Ray.mul_floor after.supplied env after.supply_index = ok supplied →
    math.fp.Ray.mul_floor supplied env after.params.max_utilization = ok allowed →
    allowed.val < borrowed.val →
    ops.strategy.accounting env action charge = fail .assertionFailure

theorem strategy_utilization_above_max : strategyUtilizationAboveMax := by
  intro env action charge cache fee after minted position borrowed supplied allowed admitted inputs
    ceiling supplyNonzero computeBorrow debtNonzero computeSupply computeAllowed above
  apply strategy_mint_failure admitted
  rw [mint_reaches_market_guards inputs]
  simp [ceiling, guards.require_utilization_below_max, market_cache.Cache.impl.supplied,
    market_cache.Cache.impl.borrowed, market_cache.Cache.impl.borrow_index,
    market_cache.Cache.impl.supply_index, market_cache.Cache.impl.params, ray_eq_eq,
    zero_val, supplyNonzero, computeBorrow, debtNonzero, computeSupply, computeAllowed,
    ray_le_eq, not_le_of_gt above, massert]

def strategyDebtWithoutSupply : Prop :=
  ∀ env (action : types.pool.PoolAction) charge cache fee after minted position,
    StrategyMintPrefix env action charge cache fee →
    MarketGuardInputs env action cache after minted position →
    guards.require_within_entry_ceiling env after = ok () →
    after.supplied.val = 0 → after.borrowed.val ≠ 0 →
    ops.strategy.accounting env action charge = fail .assertionFailure

theorem strategy_debt_without_supply : strategyDebtWithoutSupply := by
  intro env action charge cache fee after minted position admitted inputs ceiling noSupply hasDebt
  apply strategy_mint_failure admitted
  simp [mint_reaches_market_guards inputs, ceiling, guards.require_utilization_below_max,
    guards.require_supply_for_debt, market_cache.Cache.impl.supplied,
    market_cache.Cache.impl.borrowed, ray_eq_eq, ray_ne_eq, zero_val, noSupply, hasDebt, massert]

def seizeNegativeShares : Prop :=
  ∀ env (entry : types.pool.PoolSeizeEntry), entry.position.scaled_amount.val < 0 →
    ops.seize.apply env entry = fail .assertionFailure

theorem seize_negative_shares : seizeNegativeShares := by
  intro env entry negative
  simp [ops.seize.apply, validation.require_nonneg_amount, massert, not_le_of_gt negative]

/-- A representable Deposit reclassification above supplied shares fails at
its backing check, before committing the new market snapshot. -/
def seizeRevenueExceedsSupply : Prop :=
  ∀ env (entry : types.pool.PoolSeizeEntry) cache,
    entry.side = .Deposit → 0 ≤ entry.position.scaled_amount.val →
    ops.synced_market env entry.hub_asset = ok cache →
    I128.min ≤ cache.revenue.val + entry.position.scaled_amount.val →
    cache.revenue.val + entry.position.scaled_amount.val ≤ I128.max →
    cache.supplied.val < cache.revenue.val + entry.position.scaled_amount.val →
    ops.seize.apply env entry = fail .assertionFailure

theorem seize_revenue_exceeds_supply : seizeRevenueExceedsSupply := by
  intro env entry cache deposit amount synced lower upper above
  simp only [I128.min_eq, I128.max_eq] at lower upper
  obtain ⟨revenue, computed, exactValue⟩ := spec_imp_eq_ok
    (checked_add_raw_spec cache.env cache.revenue entry.position.scaled_amount lower (by omega))
  have denied : ¬ (revenue.val ≤ cache.supplied.val) := by omega
  simp [ops.seize.apply, validation.require_nonneg_amount, massert, amount, synced,
    ray_from_same, deposit, market_cache.shares.Cache.absorb_supply_as_revenue,
    math.fp.Ray.checked_add, computed, market_cache.shares.Cache.require_revenue_backed,
    ray_le_eq, denied]

end SourceBranches.StrategySeize
