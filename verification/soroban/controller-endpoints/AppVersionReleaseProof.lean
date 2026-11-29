import AppVersionRegistry
import AppVersionReleaseSpec

namespace LendingController.AppVersionReleaseProof

open SorobanLean.Host

private theorem exact_checked_registry (registry : LinkedLedger.Registry 28)
    (exactBytes : registry.map LinkedLedger.Artifact.bytes =
      [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft, LendingRelease.priceAggregator])
    (checked : registry.head?.any AppVersionRelease.controllerAppVersionReleaseChecked = true) :
    ∃ artifact, AppVersionRelease.controllerAppVersionReleaseChecked artifact = true ∧
      registry.find? (·.hash == AppVersionRelease.releaseHash) = some artifact := by
  obtain ⟨artifact, head, _⟩ := AppVersionRegistry.controller_at_head registry exactBytes
  rw [head, Option.any_some] at checked
  exact ⟨artifact, checked, AppVersionRegistry.checked_head_resolves registry artifact head checked⟩

theorem absent_returns_initial_version : AppVersionReleaseSpec.absent_returns_initial_version := by
  intro registry exactBytes checked ctx fuel maxChildDepth ledger grants admitted stored
  obtain ⟨artifact, accepted, hit⟩ := exact_checked_registry registry exactBytes checked
  obtain ⟨instanceAccess, codeAccess, instanceDeadline, codeDeadline, instanceStored, codeStored⟩ := admitted
  have proof := AppVersionRelease.pinned_controller_app_version registry ctx fuel maxChildDepth ledger grants
    artifact accepted hit instanceAccess codeAccess instanceDeadline codeDeadline instanceStored codeStored none none stored
  exact proof

theorem present_returns_stored_version : AppVersionReleaseSpec.present_returns_stored_version := by
  intro registry exactBytes checked ctx fuel maxChildDepth ledger grants version deadline admitted stored
  obtain ⟨artifact, accepted, hit⟩ := exact_checked_registry registry exactBytes checked
  obtain ⟨instanceAccess, codeAccess, instanceDeadline, codeDeadline, instanceStored, codeStored⟩ := admitted
  have proof := AppVersionRelease.pinned_controller_app_version registry ctx fuel maxChildDepth ledger grants
    artifact accepted hit instanceAccess codeAccess instanceDeadline codeDeadline instanceStored codeStored (some version) deadline stored
  exact proof

end LendingController.AppVersionReleaseProof

#audit_soroban_theorem LendingController.AppVersionReleaseProof.absent_returns_initial_version
#audit_soroban_theorem LendingController.AppVersionReleaseProof.present_returns_stored_version
