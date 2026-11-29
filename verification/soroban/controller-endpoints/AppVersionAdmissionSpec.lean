import AppVersionReleaseSpec

namespace LendingController.AppVersionAdmissionSpec

open SorobanLean.Host

private def RejectsMissing (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context)
    (ledger : GuestLedger.LedgerState) (fuel maxChildDepth : Nat) (grants : List (Auth.Tree RuntimeVal)) : Prop :=
  let call : GuestLedger.Request := ⟨"get_app_version", [], grants⟩
  let runner := LinkedLedger.runExport registry ctx fuel maxChildDepth
  runner ledger call = .error (.hostError 3 3) ∧
    Transaction.step runner ledger call = (.error (.hostError 3 3), ledger)

/-- A missing readable instance is the first failure before code resolution. -/
def missing_instance_rejects : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    ∀ (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState) (fuel maxChildDepth : Nat)
      (grants : List (Auth.Tree RuntimeVal)),
      Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance ctx.contractId)) .readOnly = .ok () →
      ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) = none →
      RejectsMissing registry ctx ledger fuel maxChildDepth grants

/-- A readable instance with absent pinned code fails before instantiation or entry. -/
def missing_code_rejects : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    ∀ (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState) (fuel maxChildDepth : Nat)
      (grants : List (Auth.Tree RuntimeVal)) (deadline : Option UInt32),
      Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance ctx.contractId)) .readOnly = .ok () →
      ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) =
        some ⟨.instance (.wasm AppVersionRelease.releaseHash), deadline⟩ →
      Storage.enforce ctx.ttlContext (ContractTtl.slot (.code AppVersionRelease.releaseHash)) .readOnly = .ok () →
      ledger.contractTtl (ContractTtl.slot (.code AppVersionRelease.releaseHash)) = none →
      RejectsMissing registry ctx ledger fuel maxChildDepth grants

end LendingController.AppVersionAdmissionSpec
