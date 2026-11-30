/-!
Domain-level value equations shared by the extracted Pool proof and partial
linked-Wasm backend seams.  These records do not assert that the seams belong
to one execution and earn zero function-refinement or endpoint credit.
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

def refinementCredit : Nat := 0
def endpointCredit : Nat := 0

theorem partial_seams_have_zero_credit :
    refinementCredit = 0 ∧ endpointCredit = 0 := ⟨rfl, rfl⟩

end LendingVerification.SupplyRefinement
