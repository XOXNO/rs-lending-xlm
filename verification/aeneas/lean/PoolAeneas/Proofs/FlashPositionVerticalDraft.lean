import PoolAeneas.Proofs.StrategyOrigination
import PoolAeneas.Proofs.SupplyVertical
import PoolAeneas.Proofs.ValueCeiling

/-!
# Flash-position source accounting vertical — CHECKED POOL-LEG DRAFT

This file was initially authored under an explicit no-prover instruction. It
is now elaborated and imported by `PoolAeneas.lean`, so its declarations are
included in the standard axiom audit. It still provides no endpoint or
production-verification credit because the Controller and linked Host
composition obligations remain open.

The Controller `flash_position` flow does **not** use `ops.flash.terms` or
`ops.flash.finalize`. It calls `ops.strategy.accounting` with
`charge_fee = false`, forwards the measured debt receipt to a callback, and
then calls `ops.supply.apply` for positive callback-measured collateral
receipts. Consequently `FlashVerticalSummary` is not reused here: that theorem
describes the separate fee-charging Pool flash-loan path.

The source extraction currently proves the debt Pool leg and each collateral
Pool leg independently. It does not extract the Controller callback,
measurement loop, or sequential list of supplies. The smallest missing bridge
is documented in `verification/aeneas/docs/flash-position-vertical.md`.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace PoolAeneas.Proofs

/-- Exact fee-free Pool debt-origination accounting used by
`flash_position::mint_and_forward`, before Controller token measurement and
forwarding. -/
structure FlashPositionDebtLegSummary (env : Env)
    (action : types.pool.PoolAction) (market : market_cache.Cache)
    (outcome : ops.strategy.StrategyOutcome) (minted : Int) : Prop where
  amountPositive : 0 < action.amount.val
  positionNonnegative : 0 ≤ action.position.scaled_amount.val
  checkedRepresentability :
    action.amount.val * 10^(27 - market.params.asset_decimals.val) < 2^127
  liquidationBuffer :
    ∃ u, guards.require_liquidation_buffer env market action.amount = ok u
  feeExact : outcome.fee.val = 0
  debtShareCeiling :
    IsCeil
      (action.amount.val * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.borrow_index.val minted
  mintedPositive : 0 < minted
  positionExact :
    outcome.mutation.position.scaled_amount.val =
      action.position.scaled_amount.val + minted
  actualAmountExact : outcome.mutation.actual_amount = action.amount
  amountReceivedExact : outcome.mutation.amount_received.val = action.amount.val
  marketIndexExact : outcome.mutation.market_index = indexOf market
  assetDecimalsExact : outcome.mutation.asset_decimals = market.params.asset_decimals
  borrowedExact : outcome.cache.borrowed.val = market.borrowed.val + minted
  debtPositionPoolConservation :
    outcome.mutation.position.scaled_amount.val -
        action.position.scaled_amount.val =
      outcome.cache.borrowed.val - market.borrowed.val
  revenueUnchanged : outcome.cache.revenue = market.revenue
  suppliedUnchanged : outcome.cache.supplied = market.supplied
  cashExact : outcome.cache.cash.val = market.cash.val - action.amount.val
  invariantPreserved : PoolInv outcome.cache
  valueCeilingPreserved : ValueCeil outcome.cache
  frame :
    outcome.cache =
      { market with borrowed := outcome.cache.borrowed,
                    revenue := outcome.cache.revenue,
                    supplied := outcome.cache.supplied,
                    cash := outcome.cache.cash }
  entryCeiling : ∃ u, guards.require_within_entry_ceiling env outcome.cache = ok u

/-- Draft composition of the existing generic strategy proof at
`charge_fee = false`. Successful checked execution supplies the asset-to-Ray
representability fact; callers do not assume it. -/
theorem flash_position_debt_leg_draft_spec (env : Env)
    (action : types.pool.PoolAction) (market : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok market)
    (invariant : PoolInv market) (params : ParamsOk market)
    (outcome : ops.strategy.StrategyOutcome)
    (accounted : ops.strategy.accounting env action false = ok outcome) :
    ∃ minted : Int,
      FlashPositionDebtLegSummary env action market outcome minted := by
  have fits := strategy_success_amount_fits env action false market synced
    (by have := params.1; omega) outcome accounted
  obtain ⟨amountPositive, positionNonnegative, liquidationBuffer,
    _, _, feeWhenDisabled, minted, debtShareCeiling, mintedPositive,
    positionExact, actualAmountExact, amountReceivedLessFee, marketIndexExact,
    assetDecimalsExact, invariantPreserved, borrowedExact, feeBooking,
    cashLessFee, frame, entryCeiling⟩ :=
      strategy_accounting_spec env action false market synced invariant params
        fits outcome accounted
  have feeExact : outcome.fee.val = 0 := feeWhenDisabled rfl
  obtain ⟨booked, _, bookedZeroWhenFeeZero, revenueBooked, suppliedBooked⟩ :=
    feeBooking
  have bookedZero : booked = 0 := bookedZeroWhenFeeZero feeExact
  have valueCeilingPreserved :=
    strategy_keeps_ceiling env action false market synced invariant params
      fits outcome accounted
  refine ⟨minted, {
    amountPositive
    positionNonnegative
    checkedRepresentability := fits
    liquidationBuffer
    feeExact
    debtShareCeiling
    mintedPositive
    positionExact
    actualAmountExact
    amountReceivedExact := by omega
    marketIndexExact
    assetDecimalsExact
    borrowedExact
    debtPositionPoolConservation := by omega
    revenueUnchanged := by
      apply ray_val_inj.mpr
      rw [revenueBooked, bookedZero, add_zero]
    suppliedUnchanged := by
      apply ray_val_inj.mpr
      rw [suppliedBooked, bookedZero, add_zero]
    cashExact := by omega
    invariantPreserved
    valueCeilingPreserved
    frame
    entryCeiling
  }⟩

/-- One independently successful Pool Supply receipt satisfies the complete
Supply vertical. The extracted Supply leg also proves positive shares when its
amount is positive, but this theorem does not prove callback measurement,
positivity, or the measurement-to-call bridge. -/
theorem flash_position_collateral_leg_draft_spec (env : Env)
    (entry : types.pool.PoolSupplyEntry) (market : market_cache.Cache)
    (synced : ops.synced_market env entry.action.hub_asset = ok market)
    (invariant : PoolInv market)
    (decimals : market.params.asset_decimals.val ≤ 18)
    (result : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (supplied : ops.supply.apply env entry = ok result) :
    ∃ minted next,
      SupplyAccountingSummary env entry market next result minted :=
  supply_accounting_vertical_spec env entry market synced invariant decimals
    result supplied

/-- The strongest truthful source composition currently available: one
fee-free debt leg and one independently successful collateral Supply leg. This
statement intentionally has no callback/token relation between their amounts.
That relation is the missing Controller measurement bridge. -/
structure FlashPositionOneCollateralSourceSummary (env : Env)
    (debt : types.pool.PoolAction) (debtMarket : market_cache.Cache)
    (debtOutcome : ops.strategy.StrategyOutcome) (debtMinted : Int)
    (collateral : types.pool.PoolSupplyEntry)
    (collateralMarket collateralNext : market_cache.Cache)
    (collateralResult :
      types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (collateralMinted : Int) : Prop where
  debtAccounting :
    FlashPositionDebtLegSummary env debt debtMarket debtOutcome debtMinted
  collateralAccounting :
    SupplyAccountingSummary env collateral collateralMarket collateralNext
      collateralResult collateralMinted
  debtCashConservation :
    debtMarket.cash.val - debtOutcome.cache.cash.val = debt.amount.val
  collateralCashConservation :
    collateralNext.cash.val - collateralMarket.cash.val =
      collateral.action.amount.val

/-- Draft packaging theorem for one debt leg and one collateral leg. It can be
applied separately to every supplied collateral after the missing Controller
batch/measurement refinement is proved. -/
theorem flash_position_one_collateral_source_draft_spec (env : Env)
    (debt : types.pool.PoolAction) (debtMarket : market_cache.Cache)
    (debtSynced : ops.synced_market env debt.hub_asset = ok debtMarket)
    (debtInvariant : PoolInv debtMarket) (debtParams : ParamsOk debtMarket)
    (debtOutcome : ops.strategy.StrategyOutcome)
    (debtAccounted : ops.strategy.accounting env debt false = ok debtOutcome)
    (collateral : types.pool.PoolSupplyEntry)
    (collateralMarket : market_cache.Cache)
    (collateralSynced :
      ops.synced_market env collateral.action.hub_asset = ok collateralMarket)
    (collateralInvariant : PoolInv collateralMarket)
    (collateralDecimals : collateralMarket.params.asset_decimals.val ≤ 18)
    (collateralResult :
      types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (collateralSupplied :
      ops.supply.apply env collateral = ok collateralResult) :
    ∃ debtMinted collateralMinted collateralNext,
      FlashPositionOneCollateralSourceSummary env debt debtMarket debtOutcome
        debtMinted collateral collateralMarket collateralNext collateralResult
        collateralMinted := by
  obtain ⟨debtMinted, debtAccounting⟩ :=
    flash_position_debt_leg_draft_spec env debt debtMarket debtSynced
      debtInvariant debtParams debtOutcome debtAccounted
  obtain ⟨collateralMinted, collateralNext, collateralAccounting⟩ :=
    flash_position_collateral_leg_draft_spec env collateral collateralMarket
      collateralSynced collateralInvariant collateralDecimals collateralResult
      collateralSupplied
  exact ⟨debtMinted, collateralMinted, collateralNext, {
    debtAccounting
    collateralAccounting
    debtCashConservation := by
      rw [debtAccounting.cashExact]
      omega
    collateralCashConservation := by
      rw [collateralAccounting.cashExact]
      omega
  }⟩

/-! Exact first source-level results of the extracted fee-free strategy Pool
leg. They are not Controller endpoint error claims. -/

theorem flash_position_pool_rejects_negative_amount_first (env : Env)
    (action : types.pool.PoolAction) (negative : action.amount.val < 0) :
    ops.strategy.accounting env action false = fail .assertionFailure := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have rejected : ¬ (action.amount >= 0#i128) := by
    simp [IScalar.le_equiv]
    omega
  simp [rejected, massert]

theorem flash_position_pool_rejects_negative_position_first (env : Env)
    (action : types.pool.PoolAction)
    (amountNonnegative : 0 ≤ action.amount.val)
    (positionNegative : action.position.scaled_amount.val < 0) :
    ops.strategy.accounting env action false = fail .assertionFailure := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have amountAccepted : action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionRejected : ¬ (action.position.scaled_amount >= 0#i128) := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, positionRejected, massert]

/-- After both extracted Pool input validations, renewal failure propagates
exactly before fee selection or any financial mutation. -/
theorem flash_position_pool_propagates_renewal_failure_after_validation
    (env : Env) (action : types.pool.PoolAction) (error : Error)
    (amountNonnegative : 0 ≤ action.amount.val)
    (positionNonnegative : 0 ≤ action.position.scaled_amount.val)
    (renewed : ops.renewed_market env action.hub_asset = fail error) :
    ops.strategy.accounting env action false = fail error := by
  unfold ops.strategy.accounting validation.require_nonneg_amount
  have amountAccepted : action.amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  have positionAccepted : action.position.scaled_amount >= 0#i128 := by
    simp [IScalar.le_equiv]
    omega
  simp [amountAccepted, positionAccepted, massert, renewed]

/-- Negative control: the debt-share specification distinguishes ceiling from
floor rounding on a concrete non-divisible numerator. -/
theorem flash_position_debt_rounding_negative_control :
    IsCeil 5 2 3 ∧ ¬ IsFloor 5 2 3 := by
  norm_num [IsCeil, IsFloor]

end PoolAeneas.Proofs
