import AppVersionAdmissionSpec

namespace LendingController.AppVersionAdmissionProof

open SorobanLean.Host
open LendingVerification.ResolvePinnedWasm

private def references (ledger : GuestLedger.LedgerState) : ContractTtl.State :=
  GuestExecutableStorage.effectiveReferences (GuestLedger.startStorageFrame ledger.store) ledger.contractTtl

private theorem missing_resolution_result (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context)
    (ledger : GuestLedger.LedgerState) (fuel maxChildDepth : Nat) (grants : List (Auth.Tree RuntimeVal))
    (missing : ∀ initial : GuestLedger.State,
      initial.store = GuestLedger.startStorageFrame ledger.store → initial.contractTtl = ledger.contractTtl →
      LinkedLedger.resolve registry ctx initial = .error (.hostError 3 3)) :
    let call := AppVersionRelease.request grants
    let runner := LinkedLedger.runExport registry ctx fuel maxChildDepth
    runner ledger call = .error (.hostError 3 3) ∧
      Transaction.step runner ledger call = (.error (.hostError 3 3), ledger) := by
  intro call runner
  let initial : GuestLedger.State :=
    ⟨GuestLedger.startStorageFrame ledger.store,
      SourceAccountAuth.State.start ctx.source ⟨ctx.contractId, "get_app_version", []⟩ grants,
      #[], ledger.contractTtl, #[], ctx.initialPrng, none, [], ledger.classic, [], none⟩
  apply public_resolution_error registry ctx ledger call fuel maxChildDepth "get_app_version".toUTF8
    #[] initial (.hostError 3 3)
  · rfl
  · change "get_app_version".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  · rfl
  · exact missing initial rfl rfl

theorem missing_instance_rejects : AppVersionAdmissionSpec.missing_instance_rejects := by
  intro registry _ ctx ledger fuel depth grants access absent
  apply missing_resolution_result registry ctx ledger fuel depth grants
  intro initial data ttl
  apply instance_load_error registry ctx initial (.storage .missingValue)
  rw [data, ttl]
  exact ContractTtl.load_instance_missing ctx.ttlContext (references ledger) ctx.contractId access absent

theorem missing_code_rejects : AppVersionAdmissionSpec.missing_code_rejects := by
  intro registry _ ctx ledger fuel depth grants deadline access found codeAccess absent
  apply missing_resolution_result registry ctx ledger fuel depth grants
  intro initial data ttl
  apply direct_code_load_error registry ctx initial AppVersionRelease.releaseHash .missingValue
  · rw [data, ttl]
    exact ContractTtl.load_instance_present ctx.ttlContext (references ledger) ctx.contractId
      (.wasm AppVersionRelease.releaseHash) deadline access found
  · rw [data, ttl]
    have missing : references ledger (ContractTtl.slot (.code AppVersionRelease.releaseHash)) = none := absent
    change Storage.getContractData ctx.ttlContext (references ledger) .persistent
      (.code AppVersionRelease.releaseHash) = .error .missingValue
    have sameSlot : ctx.ttlContext.slot .persistent (.code AppVersionRelease.releaseHash) =
        ContractTtl.slot (.code AppVersionRelease.releaseHash) := rfl
    rw [Storage.get_contract_data_spec, sameSlot, codeAccess, Storage.valueAt, missing]
    rfl

end LendingController.AppVersionAdmissionProof

#audit_soroban_theorem LendingController.AppVersionAdmissionProof.missing_instance_rejects
#audit_soroban_theorem LendingController.AppVersionAdmissionProof.missing_code_rejects
