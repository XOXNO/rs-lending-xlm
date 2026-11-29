import AppVersionRelease
import LendingRelease

namespace LendingController.AppVersionRegistry

open SorobanLean.Host

/-- The controller sits first in every registry quantified over by the release gate. -/
theorem controller_at_head (registry : LinkedLedger.Registry 28)
    (exactBytes : registry.map LinkedLedger.Artifact.bytes =
      [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft, LendingRelease.priceAggregator]) :
    ∃ artifact, registry.head? = some artifact ∧ artifact.bytes = LendingRelease.controller := by
  cases registry with
  | nil => simp at exactBytes
  | cons artifact rest =>
    simp only [List.map_cons, List.cons.injEq] at exactBytes
    exact ⟨artifact, rfl, exactBytes.1⟩

/-- The checked Controller artifact is the first matching hash in that registry. -/
theorem checked_head_resolves (registry : LinkedLedger.Registry 28) (artifact : LinkedLedger.Artifact 28)
    (head : registry.head? = some artifact) (checked : AppVersionRelease.controllerAppVersionReleaseChecked artifact = true) :
    registry.find? (·.hash == AppVersionRelease.releaseHash) = some artifact := by
  have hash : artifact.hash = AppVersionRelease.releaseHash :=
    artifact.hash_matches.trans (AppVersionRelease.checked_release_hash artifact checked)
  cases registry with
  | nil => simp at head
  | cons actual rest =>
    simp at head
    subst actual
    simp [List.find?, hash]

end LendingController.AppVersionRegistry

#audit_soroban_theorem LendingController.AppVersionRegistry.controller_at_head
#audit_soroban_theorem LendingController.AppVersionRegistry.checked_head_resolves
