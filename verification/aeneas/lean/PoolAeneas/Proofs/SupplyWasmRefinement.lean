import PoolAeneas.Proofs.Legs
import SupplyRefinement

/-!
The first source-to-artifact vertical slice for `ops::supply::apply`.

`supply_apply_spec` remains the semantic source of truth.  This module gives
that theorem a typed, reviewable result and states the exact interface which
the linked Pool Wasm evidence must satisfy.  Controller authorization, token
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

/-- Agreement between the extracted source result and artifact-backed,
domain-typed accounting evidence. -/
structure SupplyApplyCoreRefinement {env entry before result minted committed}
    (summary : SupplyApplySummary env entry before result minted committed)
    (wasm : WasmSupplyAccountingEvidence summary.shareView summary.cashView) : Prop where
  sourceShares : ExactShareDelta summary.shareView
  sourceCash : ExactCashDelta summary.cashView
  wasmShares : ExactShareDelta summary.shareView
  wasmCash : ExactCashDelta summary.cashView

/-- Compose source semantics with exact linked-Wasm evidence for the same
domain values.  The evidence cannot be discharged by an unrelated execution:
its indices are definitionally the source summary's share and cash views. -/
theorem compose_supply_apply_core_refinement {env entry before result minted committed}
    (summary : SupplyApplySummary env entry before result minted committed)
    (wasm : WasmSupplyAccountingEvidence summary.shareView summary.cashView) :
    SupplyApplyCoreRefinement summary wasm :=
  ⟨summary.exactShareDelta, summary.exactCashDelta,
    wasm.shareEvidence.exact, wasm.cashEvidence.exact⟩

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

/-- Propositions which a complete Controller-to-Pool supply proof must bind
to its concrete authorization tree, Host calls, writes, events, and errors. -/
structure ControllerBoundaryClaims where
  payerAndSourceAuthorization : Prop
  measuredTokenReceipt : Prop
  poolArgumentAndResultCodec : Prop
  accountAndMarketStorage : Prop
  eventPayloadAndOrder : Prop
  rollbackOnEveryLateFailure : Prop

/-- Fail-closed discharge: every boundary claim requires a proof field. -/
structure ControllerBoundaryEvidence (claims : ControllerBoundaryClaims) : Prop where
  payerAndSourceAuthorization : claims.payerAndSourceAuthorization
  measuredTokenReceipt : claims.measuredTokenReceipt
  poolArgumentAndResultCodec : claims.poolArgumentAndResultCodec
  accountAndMarketStorage : claims.accountAndMarketStorage
  eventPayloadAndOrder : claims.eventPayloadAndOrder
  rollbackOnEveryLateFailure : claims.rollbackOnEveryLateFailure

/-- Pool-Wasm obligations beyond the already composed share/cash writers.
These are separate so the accounting adapter cannot be mistaken for the
entire Wasm endpoint. -/
structure PoolWasmCompletionClaims where
  entryCeilingAdmission : Prop
  mutationReturnCodec : Prop
  snapshotCommitAndReturn : Prop
  firstErrorAndRollback : Prop

/-- Fail-closed discharge for the remaining Pool-Wasm endpoint surface. -/
structure PoolWasmCompletionEvidence (claims : PoolWasmCompletionClaims) : Prop where
  entryCeilingAdmission : claims.entryCeilingAdmission
  mutationReturnCodec : claims.mutationReturnCodec
  snapshotCommitAndReturn : claims.snapshotCommitAndReturn
  firstErrorAndRollback : claims.firstErrorAndRollback

/-- A full Controller-to-Pool claim is unavailable until all six boundary
proofs are supplied in addition to the Pool source/Wasm refinement. -/
structure FullControllerSupplyRefinement {env entry before result minted committed}
    (summary : SupplyApplySummary env entry before result minted committed)
    (wasm : WasmSupplyAccountingEvidence summary.shareView summary.cashView)
    (poolClaims : PoolWasmCompletionClaims)
    (claims : ControllerBoundaryClaims) : Prop where
  poolCore : SupplyApplyCoreRefinement summary wasm
  poolWasmCompletion : PoolWasmCompletionEvidence poolClaims
  controllerBoundary : ControllerBoundaryEvidence claims

end PoolAeneas.Proofs.SupplyWasmRefinement
