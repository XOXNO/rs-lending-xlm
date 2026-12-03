import PoolAeneas.Proofs.BorrowVertical
import PoolAeneas.Proofs.WithdrawSourceSummary

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.BorrowWithdraw

def borrowNegativeAmount : Prop :=
  ∀ env (entry : types.pool.PoolBorrowEntry), entry.action.amount.val < 0 →
    ops.borrow.accounting env entry = fail .assertionFailure

theorem borrow_negative_amount : borrowNegativeAmount := borrow_rejects_negative_amount_first

def borrowNegativeShares : Prop :=
  ∀ env (entry : types.pool.PoolBorrowEntry), 0 ≤ entry.action.amount.val →
    entry.action.position.scaled_amount.val < 0 →
    ops.borrow.accounting env entry = fail .assertionFailure

theorem borrow_negative_shares : borrowNegativeShares := borrow_rejects_negative_position_first

def borrowZeroPrincipal : Prop :=
  ∀ env (entry : types.pool.PoolBorrowEntry) cache position,
    entry.action.amount.val = 0 →
    ops.load_leg env entry.action = ok (cache, position) →
    ops.borrow.accounting env entry = fail .assertionFailure

theorem borrow_zero_principal : borrowZeroPrincipal := borrow_rejects_zero_amount_after_load

def borrowInsufficientCash : Prop :=
  ∀ env (entry : types.pool.PoolBorrowEntry) (cache : market_cache.Cache) position,
    ops.load_leg env entry.action = ok (cache, position) →
    0 < entry.action.amount.val → cache.cash.val < entry.action.amount.val →
    ops.borrow.accounting env entry = fail .assertionFailure

theorem borrow_insufficient_cash : borrowInsufficientCash := by
  intro env entry cache position loaded positive short
  simp [ops.borrow.accounting, loaded, mint_debt_rejects_insufficient_reserves_first _ _ _ _ positive short]

def borrowBufferFailure : Prop :=
  ∀ env (entry : types.pool.PoolBorrowEntry) (cache : market_cache.Cache) position error,
    ops.load_leg env entry.action = ok (cache, position) →
    0 < entry.action.amount.val → entry.action.amount.val ≤ cache.cash.val →
    guards.require_liquidation_buffer env cache entry.action.amount = fail error →
    ops.borrow.accounting env entry = fail error

theorem borrow_buffer_failure : borrowBufferFailure := by
  intro env entry cache position error loaded positive funded denied
  simp [ops.borrow.accounting, loaded, mint_debt_propagates_liquidation_buffer_failure
    _ _ _ _ _ positive funded denied]

def borrowDraw : Prop :=
  ∀ env (entry : types.pool.PoolBorrowEntry) (cache : market_cache.Cache) (result : ops.borrow.BorrowOutcome),
    ops.synced_market env entry.action.hub_asset = ok cache → PoolInv cache →
    cache.params.asset_decimals.val ≤ 18 → ops.borrow.accounting env entry = ok result →
    ∃ minted : Int,
      IsCeil (entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) * 10^27)
        cache.borrow_index.val minted ∧ 0 < minted ∧
      result.mutation.actual_amount = entry.action.amount ∧
      result.mutation.position.scaled_amount.val = entry.action.position.scaled_amount.val + minted ∧
      result.cache.borrowed.val = cache.borrowed.val + minted ∧
      result.cache.cash.val = cache.cash.val - entry.action.amount.val

theorem borrow_draw : borrowDraw := by
  intro env entry cache result synced invariant decimals returned
  obtain ⟨_, _, _, _, minted, ceiling, positive, position, principal, _, _, _, _, debt, cash, _⟩ :=
    borrow_accounting_spec_nofit env entry cache synced invariant decimals result returned
  exact ⟨minted, ceiling, positive, principal, position, debt, cash⟩

private theorem guardNonnegative {value : I128} (accepted : 0 ≤ value.val) : value >= 0#i128 := by
  simpa [IScalar.le_equiv] using accepted

private theorem guardNegative {value : I128} (rejected : value.val < 0) : ¬ (value >= 0#i128) := by
  simpa [IScalar.le_equiv] using rejected

def withdrawNegativeFee : Prop :=
  ∀ env liquidation (entry : types.pool.PoolWithdrawEntry), entry.protocol_fee.val < 0 →
    ops.withdraw.accounting env liquidation entry = fail .assertionFailure

theorem withdraw_negative_fee : withdrawNegativeFee := by
  intro env liquidation entry negative
  simp [ops.withdraw.accounting, validation.require_nonneg_amount, guardNegative negative, massert]

def withdrawNegativeAmount : Prop :=
  ∀ env liquidation (entry : types.pool.PoolWithdrawEntry), 0 ≤ entry.protocol_fee.val →
    entry.action.amount.val < 0 → ops.withdraw.accounting env liquidation entry = fail .assertionFailure

theorem withdraw_negative_amount : withdrawNegativeAmount := by
  intro env liquidation entry fee negative
  simp [ops.withdraw.accounting, ops.load_leg, validation.require_nonneg_amount,
    guardNonnegative fee, guardNegative negative, massert]

def withdrawNegativeShares : Prop :=
  ∀ env liquidation (entry : types.pool.PoolWithdrawEntry), 0 ≤ entry.protocol_fee.val →
    0 ≤ entry.action.amount.val → entry.action.position.scaled_amount.val < 0 →
    ops.withdraw.accounting env liquidation entry = fail .assertionFailure

theorem withdraw_negative_shares : withdrawNegativeShares := by
  intro env liquidation entry fee amount negative
  simp [ops.withdraw.accounting, ops.load_leg, validation.require_nonneg_amount,
    guardNonnegative fee, guardNonnegative amount, guardNegative negative, massert]

def withdrawPartial : Prop :=
  ∀ env liquidation (entry : types.pool.PoolWithdrawEntry)
    (cache : market_cache.Cache) (result : ops.withdraw.WithdrawOutcome) ray value floorValue,
    ops.synced_market env entry.action.hub_asset = ok cache → PoolInv cache →
    cache.params.asset_decimals.val ≤ 18 → ops.withdraw.accounting env liquidation entry = ok result →
    IsHalfUp (entry.action.position.scaled_amount.val * cache.supply_index.val) (10^27) ray →
    IsHalfUp ray (10^(27 - cache.params.asset_decimals.val)) value →
    IsFloor (entry.action.position.scaled_amount.val * cache.supply_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) floorValue →
    entry.action.amount.val < value →
    result.mutation.actual_amount.val = entry.action.amount.val ∧
    IsCeil (entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) * 10^27)
      cache.supply_index.val (entry.action.position.scaled_amount.val - result.mutation.position.scaled_amount.val)

theorem withdraw_partial : withdrawPartial := by
  intro env liquidation entry cache result ray value floorValue synced invariant decimals returned first second floor below
  have spec := withdraw_source_spec env liquidation entry cache synced invariant decimals result returned
  change WithdrawSourceSpec liquidation entry cache result at spec
  obtain ⟨_, _, _, _, _, _, _, rounding, _⟩ := spec
  exact (rounding ray value floorValue first second floor).2.2.1 below

def withdrawFullClose : Prop :=
  ∀ env liquidation (entry : types.pool.PoolWithdrawEntry)
    (cache : market_cache.Cache) (result : ops.withdraw.WithdrawOutcome) ray value floorValue,
    ops.synced_market env entry.action.hub_asset = ok cache → PoolInv cache →
    cache.params.asset_decimals.val ≤ 18 → ops.withdraw.accounting env liquidation entry = ok result →
    IsHalfUp (entry.action.position.scaled_amount.val * cache.supply_index.val) (10^27) ray →
    IsHalfUp ray (10^(27 - cache.params.asset_decimals.val)) value →
    IsFloor (entry.action.position.scaled_amount.val * cache.supply_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) floorValue →
    value ≤ entry.action.amount.val →
    result.mutation.position.scaled_amount.val = 0 ∧ result.mutation.actual_amount.val = floorValue

theorem withdraw_full_close : withdrawFullClose := by
  intro env liquidation entry cache result ray value floorValue synced invariant decimals returned first second floor closes
  have spec := withdraw_source_spec env liquidation entry cache synced invariant decimals result returned
  obtain ⟨_, _, _, _, _, _, _, rounding, _⟩ := spec
  exact (rounding ray value floorValue first second floor).2.1 closes

def withdrawLiquidationNoFee : Prop :=
  ∀ env (entry : types.pool.PoolWithdrawEntry) (cache : market_cache.Cache)
    (result : ops.withdraw.WithdrawOutcome),
    ops.synced_market env entry.action.hub_asset = ok cache → PoolInv cache →
    cache.params.asset_decimals.val ≤ 18 → ops.withdraw.accounting env true entry = ok result →
    entry.protocol_fee.val = 0 → result.net_transfer.val = result.mutation.actual_amount.val

theorem withdraw_liquidation_no_fee : withdrawLiquidationNoFee := by
  intro env entry cache result synced invariant decimals returned noFee
  have spec := withdraw_source_spec env true entry cache synced invariant decimals result returned
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, net, _⟩ := spec
  exact net (fun fee => fee.2 noFee)

def withdrawGrossBelowFee : Prop :=
  ∀ env (cache : market_cache.Cache) (gross fee : I128),
    0 < fee.val → gross.val < fee.val →
    ops.withdraw.withhold_liquidation_fee env cache gross true fee = fail .assertionFailure

theorem withdraw_gross_below_fee : withdrawGrossBelowFee := by
  intro env cache gross fee positive tooLarge
  have nonzero : fee ≠ 0#i128 := by
    intro zero
    simp [zero] at positive
  have rejected : ¬ (fee ≤ gross) := by simpa [IScalar.le_equiv] using tooLarge
  simp [ops.withdraw.withhold_liquidation_fee, nonzero, rejected, massert]

end SourceBranches.BorrowWithdraw
