import EndpointAudit
import LendingRelease
import RepayCallerRelease

namespace LendingRepay.CallerReleaseSpec

open SorobanLean.Host

def Rejects (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (fuel maxChildDepth : Nat) (call : GuestLedger.Request) : Prop :=
  let run := LinkedLedger.runExport registry ctx fuel maxChildDepth
  ∃ count,
    (count ≤ fuel → run ledger call = .error (.hostError 9 6) ∧
      Transaction.step run ledger call = (.error (.hostError 9 6), ledger)) ∧
    (fuel < count → run ledger call = .error .outOfFuel ∧
      Transaction.step run ledger call = (.error .outOfFuel, ledger))

/-- For the checked release and any admitted Controller instance, a valid
    public repay request whose payer differs from the unsigned transaction
    source fails at caller authorization. This covers every U64 account ID
    and every valid encoded payments vector. The pre-authorization failure
    commits neither ledger changes nor events. -/
def source_account_caller_mismatch : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    registry.head?.any CallerRelease.checked = true →
    ∀ (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState) (fuel maxChildDepth : Nat)
      (caller : GuestObjects.Account) (id : GuestObjects.Word) (payments : List RuntimeVal)
      (grants : List (Auth.Tree RuntimeVal)),
      LendingVerification.ResolvePinnedWasm.Admitted ctx ledger CallerRelease.releaseHash
        LendingRelease.controller →
      GuestInt256.validateDecodedValue (.vector payments) = .ok () →
      caller ≠ ctx.source →
      Rejects registry ctx ledger fuel maxChildDepth (CallerRelease.request caller id payments grants)

/-- For the checked release and any admitted Controller instance, a valid
    repay request from the stated unsigned payer fails at caller authorization
    when no grant in its source-account tree matches that exact invocation. -/
def source_account_missing_grant : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    registry.head?.any CallerRelease.checked = true →
    ∀ (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState) (fuel maxChildDepth : Nat)
      (id : GuestObjects.Word) (payments : List RuntimeVal) (grants : List (Auth.Tree RuntimeVal)),
      LendingVerification.ResolvePinnedWasm.Admitted ctx ledger CallerRelease.releaseHash
        LendingRelease.controller →
      GuestInt256.validateDecodedValue (.vector payments) = .ok () →
      let call := CallerRelease.request ctx.source id payments grants
      let auth := SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, "repay", call.args⟩ grants
      SourceAccountAuth.consumeFirst (SourceAccountAuth.allowNewRoot auth.trackers) .current auth.trackers = none →
      Rejects registry ctx ledger fuel maxChildDepth call

end LendingRepay.CallerReleaseSpec
