import AppVersionRegistry
import AppVersionReleaseSpec

namespace LendingController.AppVersionReleaseProof

open SorobanLean.Host

private theorem exact_checked_registry (registry : LinkedLedger.Registry 28)
    (exactBytes : registry.map LinkedLedger.Artifact.bytes =
      [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft, LendingRelease.priceAggregator])
    (checked : registry.head?.any AppVersionRelease.controllerAppVersionReleaseChecked = true) :
    ∃ artifact, artifact.bytes = LendingRelease.controller ∧ AppVersionRelease.controllerAppVersionReleaseChecked artifact = true ∧
      registry.find? (·.hash == AppVersionRelease.releaseHash) = some artifact := by
  obtain ⟨artifact, head, bytes⟩ := AppVersionRegistry.controller_at_head registry exactBytes
  rw [head, Option.any_some] at checked
  exact ⟨artifact, bytes, checked, AppVersionRegistry.checked_head_resolves registry artifact head checked⟩

theorem absent_returns_initial_version : AppVersionReleaseSpec.absent_returns_initial_version := by
  intro registry exactBytes checked ctx fuel maxChildDepth ledger grants admitted stored
  obtain ⟨artifact, bytes, accepted, hit⟩ := exact_checked_registry registry exactBytes checked
  have admittedArtifact : LendingVerification.ResolvePinnedWasm.Admitted ctx ledger
      AppVersionRelease.releaseHash artifact.bytes := by
    rw [bytes]
    exact admitted
  have proof := AppVersionRelease.pinned_controller_app_version registry ctx fuel maxChildDepth ledger grants
    artifact accepted hit admittedArtifact none none stored
  exact proof

theorem present_returns_stored_version : AppVersionReleaseSpec.present_returns_stored_version := by
  intro registry exactBytes checked ctx fuel maxChildDepth ledger grants version deadline admitted stored
  obtain ⟨artifact, bytes, accepted, hit⟩ := exact_checked_registry registry exactBytes checked
  have admittedArtifact : LendingVerification.ResolvePinnedWasm.Admitted ctx ledger
      AppVersionRelease.releaseHash artifact.bytes := by
    rw [bytes]
    exact admitted
  have proof := AppVersionRelease.pinned_controller_app_version registry ctx fuel maxChildDepth ledger grants
    artifact accepted hit admittedArtifact (some version) deadline stored
  exact proof

end LendingController.AppVersionReleaseProof

#audit_soroban_theorem LendingController.AppVersionReleaseProof.absent_returns_initial_version
#audit_soroban_theorem LendingController.AppVersionReleaseProof.present_returns_stored_version
