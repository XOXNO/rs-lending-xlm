import PoolAeneas.Proofs.Legs
import SupplyRefinement

/-!
The extracted source summary and the value interface used by partial backend
seams for `ops::supply::apply`.

`supply_apply_spec` remains the semantic source of truth.  This module gives
that theorem a typed, reviewable result.  The linked Pool Wasm facts currently
cover independent internal continuations only; they do not constitute a
whole-function execution and earn zero refinement or endpoint credit.
Controller authorization, token
receipt measurement, ABI handoff, durable storage, events, and transaction
rollback are intentionally not smuggled into this Pool-local theorem; they
are enumerated as mandatory boundary obligations below.
-/

namespace PoolAeneas.Proofs.SupplyWasmRefinement

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas
open LendingVerification.SupplyRefinement

/-- Full successful-source summary for the extracted supply leg. -/
structure SupplyApplySummary (env : Env) (entry : types.pool.PoolSupplyEntry)
    (before : market_cache.Cache)
    (result : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (minted : Int) (committed : market_cache.Cache) : Prop where
  amountNonnegative : 0 ≤ entry.action.amount.val
  positionNonnegative : 0 ≤ entry.action.position.scaled_amount.val
  mintedFloor : IsFloor
    (entry.action.amount.val * 10^(27 - before.params.asset_decimals.val) * 10^27)
    before.supply_index.val minted
  mintedNonnegative : 0 ≤ minted
  positiveAmountMints : 0 < entry.action.amount.val → 0 < minted
  zeroAmountMintsZero : entry.action.amount.val = 0 → minted = 0
  positionDelta :
    result.1.position.scaled_amount.val = entry.action.position.scaled_amount.val + minted
  actualAmount : result.1.actual_amount = entry.action.amount
  marketIndex : result.1.market_index = indexOf before
  assetDecimals : result.1.asset_decimals = before.params.asset_decimals
  snapshot : result.2 = snapOf committed
  invariant : PoolInv committed
  suppliedDelta : committed.supplied.val = before.supplied.val + minted
  cashDelta : committed.cash.val = before.cash.val + entry.action.amount.val
  onlySupplyAndCashChanged :
    committed = { before with supplied := committed.supplied, cash := committed.cash }
  entryCeilingAccepted : ∃ u, guards.require_within_entry_ceiling env committed = ok u

/-- The domain share view consumed by the linked Wasm refinement. -/
def SupplyApplySummary.shareView {env entry before result minted committed}
    (_summary : SupplyApplySummary env entry before result minted committed) : SupplyShareDelta :=
  { positionBefore := entry.action.position.scaled_amount.val
    minted := minted
    positionAfter := result.1.position.scaled_amount.val
    suppliedBefore := before.supplied.val
    suppliedAfter := committed.supplied.val }

/-- The domain cash view consumed by the linked Wasm refinement. -/
def SupplyApplySummary.cashView {env entry before result minted committed}
    (_summary : SupplyApplySummary env entry before result minted committed) : SupplyCashDelta :=
  { cashBefore := before.cash.val
    receipt := entry.action.amount.val
    cashAfter := committed.cash.val }

theorem SupplyApplySummary.exactShareDelta {env entry before result minted committed}
    (summary : SupplyApplySummary env entry before result minted committed) :
    ExactShareDelta summary.shareView := by
  exact ⟨summary.positionDelta, summary.suppliedDelta⟩

theorem SupplyApplySummary.exactCashDelta {env entry before result minted committed}
    (summary : SupplyApplySummary env entry before result minted committed) :
    ExactCashDelta summary.cashView := by
  exact summary.cashDelta

/-- `ops::supply::apply` refines the full typed summary on every success. -/
theorem supply_apply_refines_typed_summary
    (env : Env) (entry : types.pool.PoolSupplyEntry)
    (before : market_cache.Cache)
    (synced : ops.synced_market env entry.action.hub_asset = ok before)
    (poolInvariant : PoolInv before)
    (decimalsBound : before.params.asset_decimals.val ≤ 18)
    (result : types.pool.PoolPositionMutation × types.pool.MarketStateSnapshot)
    (applied : ops.supply.apply env entry = ok result) :
    ∃ minted committed, SupplyApplySummary env entry before result minted committed := by
  obtain ⟨amountNonnegative, positionNonnegative, minted, committed, mintedFloor,
    mintedNonnegative, positiveAmountMints, zeroAmountMintsZero, positionDelta,
    actualAmount, marketIndex, assetDecimals, snapshot, invariant, suppliedDelta,
    cashDelta, onlySupplyAndCashChanged, entryCeilingAccepted⟩ :=
      supply_apply_spec env entry before synced poolInvariant decimalsBound result applied
  exact ⟨minted, committed, {
    amountNonnegative
    positionNonnegative
    mintedFloor
    mintedNonnegative
    positiveAmountMints
    zeroAmountMintsZero
    positionDelta
    actualAmount
    marketIndex
    assetDecimals
    snapshot
    invariant
    suppliedDelta
    cashDelta
    onlySupplyAndCashChanged
    entryCeilingAccepted }⟩

/-- Equation-level agreement between the source result and independently
witnessed partial backend seams.  This is deliberately not named or usable as
function-refinement evidence. -/
structure SupplyApplyPartialBackendAgreement {env entry before result minted committed}
    (summary : SupplyApplySummary env entry before result minted committed)
    (seams : PartialAccountingSeams summary.shareView summary.cashView) : Prop where
  sourceShares : ExactShareDelta summary.shareView
  sourceCash : ExactCashDelta summary.cashView
  partialShareSeam : ExactShareDelta summary.shareView
  partialCashSeam : ExactCashDelta summary.cashView

/-- Compare source equations with the two partial backend seams at the same
domain values.  The seams remain independent; this theorem proves no common
VM execution, Host effects, return projection, resource bound, or rollback. -/
theorem source_summary_agrees_with_partial_backend_seams
    {env entry before result minted committed}
    (summary : SupplyApplySummary env entry before result minted committed)
    (seams : PartialAccountingSeams summary.shareView summary.cashView) :
    SupplyApplyPartialBackendAgreement summary seams :=
  ⟨summary.exactShareDelta, summary.exactCashDelta,
    seams.shareSeam.exact, seams.cashSeam.exact⟩

/-- Controller-to-Pool obligations not discharged by the Pool-local slice. -/
inductive ControllerBoundaryObligation where
  | payerAndSourceAuthorization
  | measuredTokenReceipt
  | poolArgumentAndResultCodec
  | accountAndMarketStorage
  | eventPayloadAndOrder
  | rollbackOnEveryLateFailure
  deriving DecidableEq, Repr

def remainingControllerBoundaryObligations : List ControllerBoundaryObligation :=
  [ .payerAndSourceAuthorization
  , .measuredTokenReceipt
  , .poolArgumentAndResultCodec
  , .accountAndMarketStorage
  , .eventPayloadAndOrder
  , .rollbackOnEveryLateFailure ]

theorem remaining_controller_boundary_obligation_count :
    remainingControllerBoundaryObligations.length = 6 := rfl

/-!
No caller-selected `Prop` bundle represents completion.  Future credit must be
earned by a direct `WasmFunction.RefinesWithoutResource` theorem for an exact
defined function and a direct linked `EndpointSpec.Satisfies` theorem.
-/

end PoolAeneas.Proofs.SupplyWasmRefinement
