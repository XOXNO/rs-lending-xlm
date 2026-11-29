import AppVersionRegistry
import AppVersionAritySpec

namespace LendingController.AppVersionArityProof

open SorobanLean.Host

private theorem positive_arity_rejects (registry : LinkedLedger.Registry 28)
    (exactBytes : registry.map LinkedLedger.Artifact.bytes =
      [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft, LendingRelease.priceAggregator])
    (checked : registry.head?.any AppVersionRelease.controllerAppVersionReleaseChecked = true)
    (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat) (ledger : GuestLedger.LedgerState)
    (args : List RuntimeVal) (grants : List (Auth.Tree RuntimeVal))
    (admitted : AppVersionReleaseSpec.AdmittedExecutable ctx ledger)
    (positive : 0 < args.length) (encodable : (GuestLedger.encodeArgs args).toOption.isSome = true) :
    let call : GuestLedger.Request := ⟨"get_app_version", args, grants⟩
    let trap := SorobanLean.Wasm.Trap.hostError 1 (if 32 < args.length then 2 else 9)
    LinkedLedger.runExport registry ctx fuel maxChildDepth ledger call = .error trap ∧
      Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger call = (.error trap, ledger) := by
  obtain ⟨artifact, head, bytes⟩ := AppVersionRegistry.controller_at_head registry exactBytes
  rw [head, Option.any_some] at checked
  have hit := AppVersionRegistry.checked_head_resolves registry artifact head checked
  have admittedArtifact : LendingVerification.ResolvePinnedWasm.Admitted ctx ledger
      AppVersionRelease.releaseHash artifact.bytes := by
    rw [bytes]
    exact admitted
  cases encoded : GuestLedger.encodeArgs args with
  | error err => simp [encoded, Except.toOption] at encodable
  | ok output =>
    obtain ⟨argv, objects⟩ := output
    exact AppVersionRelease.pinned_controller_app_version_wrong_arity registry ctx fuel maxChildDepth ledger grants
      artifact checked hit admittedArtifact
      args argv objects encoded positive

theorem wrong_arity_rejects : AppVersionAritySpec.wrong_arity_rejects := by
  intro registry exactBytes checked ctx fuel depth ledger args grants admitted range encodable
  simpa only [ite_eq_right (Nat.not_lt.mpr range.2)] using
    positive_arity_rejects registry exactBytes checked ctx fuel depth ledger args grants admitted range.1 encodable

theorem too_many_arguments_rejects : AppVersionAritySpec.too_many_arguments_rejects := by
  intro registry exactBytes checked ctx fuel depth ledger args grants admitted range encodable
  simpa only [ite_eq_left range] using
    positive_arity_rejects registry exactBytes checked ctx fuel depth ledger args grants admitted (by omega) encodable

end LendingController.AppVersionArityProof

#audit_soroban_theorem LendingController.AppVersionArityProof.wrong_arity_rejects
#audit_soroban_theorem LendingController.AppVersionArityProof.too_many_arguments_rejects
