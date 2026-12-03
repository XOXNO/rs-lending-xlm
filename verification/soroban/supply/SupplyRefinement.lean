/-!
Domain-level value equations for the linked-Wasm Pool accounting segments.
Each equation records the guarantee of its own execution segment.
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

/-- One partial backend seam for the two share writes. -/
structure PartialShareSeam (delta : SupplyShareDelta) : Prop where
  exact : ExactShareDelta delta

/-- One independent partial backend seam for the cash write. -/
structure PartialCashSeam (delta : SupplyCashDelta) : Prop where
  exact : ExactCashDelta delta

/-- A pair of independently witnessed backend seams.  This is not a Wasm
function execution, a `RefinesWithoutResource` proof, or linked endpoint
evidence. -/
structure PartialAccountingSeams
    (shares : SupplyShareDelta) (cash : SupplyCashDelta) : Prop where
  shareSeam : PartialShareSeam shares
  cashSeam : PartialCashSeam cash

end LendingVerification.SupplyRefinement
