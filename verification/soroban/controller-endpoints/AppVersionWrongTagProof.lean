import AppVersionRegistry
import AppVersionWrongTagSpec

namespace LendingController.AppVersionWrongTagProof

open SorobanLean.Host

theorem populated_non_u32_rejects : AppVersionWrongTagSpec.populated_non_u32_rejects := by
  intro registry exactBytes checked ctx fuel maxChildDepth ledger grants version deadline wire objects admitted stored marshal wrongTag
  obtain ⟨artifact, head, bytes⟩ := AppVersionRegistry.controller_at_head registry exactBytes
  rw [head, Option.any_some] at checked
  have hit := AppVersionRegistry.checked_head_resolves registry artifact head checked
  have admittedArtifact : LendingVerification.ResolvePinnedWasm.Admitted ctx ledger
      AppVersionRelease.releaseHash artifact.bytes := by
    rw [bytes]
    exact admitted
  exact AppVersionRelease.pinned_controller_app_version_wrong_tag registry ctx fuel maxChildDepth ledger grants
    artifact checked hit admittedArtifact
    version deadline stored wire objects marshal wrongTag

end LendingController.AppVersionWrongTagProof

#audit_soroban_theorem LendingController.AppVersionWrongTagProof.populated_non_u32_rejects
