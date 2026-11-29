import RepayCallerReleaseSpec

namespace LendingRepay.CallerReleaseProof

open SorobanLean.Host

private theorem rejected (registry : LinkedLedger.Registry 28)
    (exactBytes : registry.map LinkedLedger.Artifact.bytes =
      [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft, LendingRelease.priceAggregator])
    (checked : registry.head?.any CallerRelease.checked = true)
    (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState) (fuel depth : Nat)
    (caller : GuestObjects.Account) (id : GuestObjects.Word) (payments : List RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal))
    (admitted : LendingVerification.ResolvePinnedWasm.Admitted ctx ledger CallerRelease.releaseHash LendingRelease.controller)
    (valid : GuestInt256.validateDecodedValue (.vector payments) = .ok ())
    (denied : SourceAccountAuth.authorize
      (SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, "repay", (CallerRelease.request caller id payments grants).args⟩ grants)
      caller .current = .error .invalidAction) :
    CallerReleaseSpec.Rejects registry ctx ledger fuel depth (CallerRelease.request caller id payments grants) := by
  cases registry with
  | nil => simp at exactBytes
  | cons artifact rest =>
    simp only [List.head?_cons, Option.any_some] at checked
    simp only [List.map_cons, List.cons.injEq] at exactBytes
    have artifactHash : artifact.hash = CallerRelease.releaseHash := by
      have hash := checked
      simp only [CallerRelease.checked, Bool.and_eq_true, beq_iff_eq] at hash
      exact hash.1.1.1.1.1.1.1
    have hit : (artifact :: rest).find? (·.hash == artifact.hash) = some artifact := by
      simp [List.find?]
    exact CallerRelease.pinned_controller_repay_authorization_rejected (artifact :: rest) artifact checked hit
      ctx ledger fuel depth caller id payments grants
      (by simpa only [artifactHash, exactBytes.1] using admitted) valid denied

theorem source_account_caller_mismatch : CallerReleaseSpec.source_account_caller_mismatch := by
  intro registry exactBytes checked ctx ledger fuel depth caller id payments grants admitted valid wrong
  apply rejected registry exactBytes checked ctx ledger fuel depth caller id payments grants admitted valid
  apply SourceAccountAuth.authorize_wrong_source
  · simp [SourceAccountAuth.State.start, SourceAccountAuth.State.pushFrame]
  · exact wrong

theorem source_account_missing_grant : CallerReleaseSpec.source_account_missing_grant := by
  intro registry exactBytes checked ctx ledger fuel depth id payments grants admitted valid call auth missing
  apply rejected registry exactBytes checked ctx ledger fuel depth ctx.source id payments grants admitted valid
  change SourceAccountAuth.authorize auth ctx.source .current = .error .invalidAction
  have inFrame : auth.frames.isEmpty = false := rfl
  have source : auth.source = ctx.source := rfl
  simp [SourceAccountAuth.authorize, inFrame, source, missing]

end LendingRepay.CallerReleaseProof

#audit_soroban_theorem LendingRepay.CallerReleaseProof.source_account_caller_mismatch

#audit_soroban_theorem LendingRepay.CallerReleaseProof.source_account_missing_grant
