/-!
Domain-level interfaces used to join the extracted Pool proof to the linked
Wasm proof.  This file deliberately contains no Wasm program counters,
function indices, local numbers, or linear-memory offsets.
-/

namespace LendingVerification.SupplyRefinement

/-- The two share mutations performed by a successful supply leg. -/
structure SupplyShareDelta where
  positionBefore : Int
  minted : Int
  positionAfter : Int
  suppliedBefore : Int
  suppliedAfter : Int
  deriving Repr

/-- The receipt credited to Pool cash by a successful supply leg. -/
structure SupplyCashDelta where
  cashBefore : Int
  receipt : Int
  cashAfter : Int
  deriving Repr

/-- Both share writers consume the same minted value and add it exactly. -/
def ExactShareDelta (delta : SupplyShareDelta) : Prop :=
  delta.positionAfter = delta.positionBefore + delta.minted ∧
  delta.suppliedAfter = delta.suppliedBefore + delta.minted

/-- Pool cash is credited by exactly the Controller-reported receipt. -/
def ExactCashDelta (delta : SupplyCashDelta) : Prop :=
  delta.cashAfter = delta.cashBefore + delta.receipt

/-- Artifact-backed share evidence, stated only in protocol values. -/
structure WasmShareEvidence (delta : SupplyShareDelta) : Prop where
  exact : ExactShareDelta delta

/-- Artifact-backed cash evidence, stated only in protocol values. -/
structure WasmCashEvidence (delta : SupplyCashDelta) : Prop where
  exact : ExactCashDelta delta

/-- The linked Wasm accounting evidence needed by the source refinement. -/
structure WasmSupplyAccountingEvidence
    (shares : SupplyShareDelta) (cash : SupplyCashDelta) : Prop where
  shareEvidence : WasmShareEvidence shares
  cashEvidence : WasmCashEvidence cash

end LendingVerification.SupplyRefinement
