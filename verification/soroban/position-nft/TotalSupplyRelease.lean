import TotalSupplyReturn

namespace LendingPositionNft.TotalSupplyRelease

open SorobanLean.Wasm hiding Value
open SorobanLean.Host
open LendingPositionNft

private theorem resolves_pinned (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (registry : LinkedLedger.Registry 28) (artifact : LinkedLedger.Artifact 28)
    (grants : List (Auth.Tree RuntimeVal))
    (registryHit : registry.find? (·.hash == releaseHash) = some artifact)
    (instanceAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance ctx.contractId)) .readOnly = .ok ())
    (codeAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.code releaseHash)) .readOnly = .ok ())
    (instanceDeadline codeDeadline : Option UInt32)
    (instanceStored : ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) =
      some ⟨.instance (.wasm releaseHash), instanceDeadline⟩)
    (codeStored : ledger.contractTtl (ContractTtl.slot (.code releaseHash)) = some ⟨.wasmCode, codeDeadline⟩) :
    LinkedLedger.resolve registry ctx (supplyInitial ctx ledger grants) = .ok (.wasm artifact) := by
  let initial := supplyInitial ctx ledger grants
  let references := GuestExecutableStorage.effectiveReferences initial.store initial.contractTtl
  have instanceFound : references (ContractTtl.slot (.instance ctx.contractId)) =
      some ⟨.instance (.wasm releaseHash), instanceDeadline⟩ := instanceStored
  have codeFound : references (ContractTtl.slot (.code releaseHash)) = some ⟨.wasmCode, codeDeadline⟩ :=
    codeStored
  have loadInstance := ContractTtl.load_instance_present ctx.ttlContext references ctx.contractId
    (.wasm releaseHash) instanceDeadline instanceAccess instanceFound
  have loadCode : Storage.getContractData ctx.ttlContext references .persistent (.code releaseHash) = .ok .wasmCode := by
    simp [Storage.get_contract_data_spec, codeAccess, Storage.valueAt, codeFound]
  change LinkedLedger.resolve registry ctx initial = _
  dsimp only [references] at loadInstance loadCode
  simp only [LinkedLedger.resolve, loadInstance, Except.mapError, Bind.bind, Except.bind]
  rw [loadCode]
  simp [registryHit, Pure.pure, Except.pure]

theorem pinned_total_supply
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel childDepth : Nat)
    (ledger : GuestLedger.LedgerState) (grants : List (Auth.Tree RuntimeVal))
    (artifact : LinkedLedger.Artifact 28) (accepted : artifactChecked artifact = true)
    (registryHit : registry.find? (·.hash == releaseHash) = some artifact)
    (instanceAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.instance ctx.contractId)) .readOnly = .ok ())
    (codeAccess : Storage.enforce ctx.ttlContext (ContractTtl.slot (.code releaseHash)) .readOnly = .ok ())
    (instanceDeadline codeDeadline : Option UInt32)
    (instanceStored : ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) =
      some ⟨.instance (.wasm releaseHash), instanceDeadline⟩)
    (codeStored : ledger.contractTtl (ContractTtl.slot (.code releaseHash)) = some ⟨.wasmCode, codeDeadline⟩)
    (value : Option (BitVec 32 × Option UInt32))
    (stored : ledger.store (ctx.storage.slot .instance supplyKey) =
      value.map (fun (word, deadline) => ⟨.u32 word, deadline⟩)) :
    let request : GuestLedger.Request := ⟨"total_supply", [], grants⟩
    let result : GuestLedger.Invocation := ⟨.u32 ((value.map Prod.fst).getD 0), #[]⟩
    let firstData := GuestExecutableStorage.projectStorage ledger.contractTtl (GuestLedger.startStorageFrame ledger.store)
    let firstReferences := GuestExecutableStorage.projectReferences firstData ledger.contractTtl
    let data := if value.isSome then GuestExecutableStorage.projectStorage firstReferences firstData else firstData
    let references := if value.isSome then GuestExecutableStorage.projectReferences data firstReferences else firstReferences
    let next : GuestLedger.LedgerState := ⟨GuestLedger.commitStorageFrame data, references, ledger.classic⟩
    ∃ count,
      (count ≤ fuel → LinkedLedger.runExport registry ctx fuel childDepth ledger request = .ok (result, next) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel childDepth) ledger request = (.ok result, next)) ∧
      (fuel < count → LinkedLedger.runExport registry ctx fuel childDepth ledger request = .error .outOfFuel ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel childDepth) ledger request =
          (.error .outOfFuel, ledger)) := by
  simp only [artifactChecked, Bool.and_eq_true] at accepted
  obtain ⟨⟨⟨⟨_, shape⟩, linked⟩, checked⟩, initialized⟩ := accepted
  obtain ⟨inst, instantiated, stack, memory, visible, fits⟩ := checked_initialized initialized
  exact linked_total_supply_cases registry artifact (checked_shape shape) ctx ledger grants fuel childDepth inst memory
    (resolves_pinned ctx ledger registry artifact grants registryHit instanceAccess codeAccess
      instanceDeadline codeDeadline instanceStored codeStored)
    (ok_unit_of_some linked) (ok_unit_of_some checked) instantiated stack visible fits value stored

end LendingPositionNft.TotalSupplyRelease

#audit_soroban_theorem LendingPositionNft.TotalSupplyRelease.pinned_total_supply
