import AppVersionReleaseSpec

namespace LendingController.AppVersionWrongTagSpec

open SorobanLean.Host

/-- An instance AppVersion entry that marshals successfully with a non-U32 ABI
    tag fails after the two checked instance reads. Earlier preparation,
    executable resolution and storage marshal failures have separate outcomes. -/
def populated_non_u32_rejects : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    registry.head?.any AppVersionRelease.controllerAppVersionReleaseChecked = true →
    ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat) (ledger : GuestLedger.LedgerState)
      (grants : List (Auth.Tree RuntimeVal)) (version : RuntimeVal) (deadline : Option UInt32)
      (wire : BitVec 64) (objects : GuestObjects.Table),
      AppVersionReleaseSpec.AdmittedExecutable ctx ledger →
      ledger.store (ctx.storage.slot .instance AppVersionRead.key) = some ⟨version, deadline⟩ →
      GuestInt256.encode #[.symbol "AppVersion".toUTF8,
        .vector [⟨.symbol "AppVersion".toUTF8, some (GuestObjects.reference 0 74)⟩]] version = .ok (wire, objects) →
      wire &&& 255 ≠ 4 →
      let request : GuestLedger.Request := ⟨"get_app_version", [], grants⟩
      ∃ count,
        (count ≤ fuel →
          LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 1 6) ∧
          Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
            (.error (.hostError 1 6), ledger)) ∧
        (fuel < count →
          LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error .outOfFuel ∧
          Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
            (.error .outOfFuel, ledger))

end LendingController.AppVersionWrongTagSpec
