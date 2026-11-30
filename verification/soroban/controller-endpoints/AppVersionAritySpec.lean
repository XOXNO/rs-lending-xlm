import AppVersionReleaseSpec

namespace LendingController.AppVersionAritySpec

open SorobanLean.Host
open SorobanLean.Wasm (Trap)

private def rejects_arity (registry : LinkedLedger.Registry 28) (range : Nat → Prop) (code : UInt32) : Prop :=
    registry.head?.any AppVersionRelease.controllerAppVersionReleaseChecked = true →
    ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat) (ledger : GuestLedger.LedgerState)
      (args : List RuntimeVal) (grants : List (Auth.Tree RuntimeVal)),
      AppVersionReleaseSpec.AdmittedExecutable ctx ledger →
      range args.length →
      (GuestLedger.encodeArgs args).toOption.isSome = true →
      let call : GuestLedger.Request := ⟨"get_app_version", args, grants⟩
      let trap := Trap.hostError 1 code
      LinkedLedger.runExport registry ctx fuel maxChildDepth ledger call = .error trap ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger call =
          (.error trap, ledger)

/-- Admitted argument lists within the Host limit have an exact ABI size error. -/
def wrong_arity_rejects : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    rejects_arity registry (fun arity => 0 < arity ∧ arity ≤ 32) 9

/-- The argument limit takes precedence over the getter's zero-argument ABI. -/
def too_many_arguments_rejects : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    rejects_arity registry (32 < ·) 2

end LendingController.AppVersionAritySpec
