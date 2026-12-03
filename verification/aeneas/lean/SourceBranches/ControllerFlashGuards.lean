import SourceBranches.ControllerEntryGuards

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerFlashGuards

/-- The first guard in `validate_collaterals` rejects an empty typed collateral
vector before any later validation can run. -/
def emptyCollaterals : Prop :=
  ∀ env (collaterals : List (types.HubAssetKey × I128)) (continueWith : Result Unit),
    collaterals = [] →
    (do
      validation.require_non_empty_payments env collaterals
      continueWith) = fail .assertionFailure

theorem empty_collaterals : emptyCollaterals := by
  intro env collaterals continueWith empty
  subst collaterals
  simp [ControllerEntryGuards.require_non_empty_payments_exact]

end SourceBranches.ControllerFlashGuards
