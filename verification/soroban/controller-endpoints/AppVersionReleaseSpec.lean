import EndpointAudit
import LendingRelease
import AppVersionRelease

namespace LendingController.AppVersionReleaseSpec

open SorobanLean.Host
open LendingController.AppVersionRelease (controllerAppVersionReleaseChecked releaseHash)

/-- The Controller artifact may be loaded from a registered code marker or exact embedded
    Wasm bytes, through a direct instance pointer or a reference resolving to its hash. -/
def AdmittedExecutable (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState) : Prop :=
  LendingVerification.ResolvePinnedWasm.Admitted ctx ledger releaseHash LendingRelease.controller

/-- With no AppVersion entry, the exact linked public call returns u32 1,
    emits no events, and commits the single read's executable-reference view. -/
def absent_returns_initial_version : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    registry.head?.any controllerAppVersionReleaseChecked = true →
    ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat) (ledger : GuestLedger.LedgerState)
      (grants : List (Auth.Tree RuntimeVal)),
      AdmittedExecutable ctx ledger →
      ledger.store (ctx.storage.slot .instance AppVersionRead.key) = none →
      let request : GuestLedger.Request := ⟨"get_app_version", [], grants⟩
      let result : GuestLedger.Invocation := ⟨.u32 1, #[]⟩
      let data := GuestExecutableStorage.projectStorage ledger.contractTtl (GuestLedger.startStorageFrame ledger.store)
      let references := GuestExecutableStorage.projectReferences data ledger.contractTtl
      let next : GuestLedger.LedgerState := ⟨GuestLedger.commitStorageFrame data, references, ledger.classic⟩
      ∃ count,
        (count ≤ fuel →
          LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .ok (result, next) ∧
          Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request = (.ok result, next)) ∧
        (fuel < count →
          LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error .outOfFuel ∧
          Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
            (.error .outOfFuel, ledger))

/-- With a typed AppVersion entry, the exact linked public call returns its
    u32 unchanged, emits no events, and commits both reads' executable-reference view. -/
def present_returns_stored_version : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    registry.head?.any controllerAppVersionReleaseChecked = true →
    ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat) (ledger : GuestLedger.LedgerState)
      (grants : List (Auth.Tree RuntimeVal)) (version : BitVec 32) (deadline : Option UInt32),
      AdmittedExecutable ctx ledger →
      ledger.store (ctx.storage.slot .instance AppVersionRead.key) = some ⟨.u32 version, deadline⟩ →
      let request : GuestLedger.Request := ⟨"get_app_version", [], grants⟩
      let result : GuestLedger.Invocation := ⟨.u32 version, #[]⟩
      let firstData := GuestExecutableStorage.projectStorage ledger.contractTtl (GuestLedger.startStorageFrame ledger.store)
      let firstReferences := GuestExecutableStorage.projectReferences firstData ledger.contractTtl
      let data := GuestExecutableStorage.projectStorage firstReferences firstData
      let references := GuestExecutableStorage.projectReferences data firstReferences
      let next : GuestLedger.LedgerState := ⟨GuestLedger.commitStorageFrame data, references, ledger.classic⟩
      ∃ count,
        (count ≤ fuel →
          LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .ok (result, next) ∧
          Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request = (.ok result, next)) ∧
        (fuel < count →
          LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error .outOfFuel ∧
          Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
            (.error .outOfFuel, ledger))

end LendingController.AppVersionReleaseSpec
