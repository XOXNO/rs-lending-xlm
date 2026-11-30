import SorobanLean.Host.LinkedArtifact
import SorobanLean.ProofAudit

namespace LendingVerification.ResolvePinnedWasm

open SorobanLean.Host SorobanLean.Wasm

/-- An artifact fetched through either supported code representation resolves
    to the same checked module and protocol witness. -/
theorem resolves_wasm_artifact
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (state : GuestLedger.State) (artifact : LinkedLedger.Artifact protocol)
    (executable : ContractTtl.Executable) (payload : ContractTtl.Payload)
    (instanceLoaded : ContractTtl.loadInstance ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) ctx.contractId = .ok executable)
    (codeLoaded : Storage.getContractData ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) .persistent (.code artifact.hash) =
      .ok payload)
    (pointsToArtifact : executable = .wasm artifact.hash ∨
      ∃ reference, executable = .externalRef reference ∧
        ContractTtl.resolveReference ctx.ttlContext
          (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) reference = .ok artifact.hash)
    (codeMatches : (payload = .wasmCode ∧ registry.find? (·.hash == artifact.hash) = some artifact) ∨
      payload = .wasmBytes artifact.bytes) :
    LinkedLedger.resolve registry ctx state = .ok (.wasm artifact) := by
  have loaded : Contract.load artifact.bytes protocol = .ok artifact.loaded := Contract.load_eq artifact.loaded
  have canonical : LinkedLedger.Artifact.ofLoaded artifact.loaded = artifact := by
    cases artifact with
    | mk bytes loaded hash hash_matches =>
      subst hash
      rfl
  rcases pointsToArtifact with direct | ⟨reference, indirect, referenceLoaded⟩ <;>
    rcases codeMatches with ⟨registered, hit⟩ | embedded <;>
    subst executable <;> subst payload <;>
    simp_all [LinkedLedger.resolve, Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError]

/-- Admission of a specific artifact through the initial ledger reference view. -/
def Admitted (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (hash : ContractTtl.Hash) (bytes : ByteArray) : Prop :=
  let references := GuestExecutableStorage.effectiveReferences
    (GuestLedger.startStorageFrame ledger.store) ledger.contractTtl
  ∃ executable payload,
    ContractTtl.loadInstance ctx.ttlContext references ctx.contractId = .ok executable ∧
    Storage.getContractData ctx.ttlContext references .persistent (.code hash) = .ok payload ∧
    (executable = .wasm hash ∨ ∃ reference, executable = .externalRef reference ∧
      ContractTtl.resolveReference ctx.ttlContext references reference = .ok hash) ∧
    (payload = .wasmCode ∨ payload = .wasmBytes bytes)

/-- Both code representations and both pointer modes yield identical VM admission. -/
theorem resolves_admitted (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (ledger : GuestLedger.LedgerState) (state : GuestLedger.State) (artifact : LinkedLedger.Artifact protocol)
    (store : state.store = GuestLedger.startStorageFrame ledger.store) (ttl : state.contractTtl = ledger.contractTtl)
    (admitted : Admitted ctx ledger artifact.hash artifact.bytes)
    (hit : registry.find? (·.hash == artifact.hash) = some artifact) :
    LinkedLedger.resolve registry ctx state = .ok (.wasm artifact) := by
  obtain ⟨executable, payload, instanceLoaded, codeLoaded, pointsToArtifact, codeMatches⟩ := admitted
  apply resolves_wasm_artifact registry ctx state artifact executable payload
  · simpa only [store, ttl] using instanceLoaded
  · simpa only [store, ttl] using codeLoaded
  · simpa only [store, ttl] using pointsToArtifact
  · exact codeMatches.elim (fun registered => .inl ⟨registered, hit⟩) Or.inr

/-- Instance load failures precede every code lookup and contract execution. -/
theorem instance_load_error (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (state : GuestLedger.State) (cause : ContractTtl.Error)
    (failed : ContractTtl.loadInstance ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) ctx.contractId = .error cause) :
    LinkedLedger.resolve registry ctx state = .error (GuestContractTtl.errorTrap cause) := by
  simp [LinkedLedger.resolve, failed, Bind.bind, Except.bind, Except.mapError]

/-- A failed code load in a direct instance resolves to the exact storage error. -/
theorem direct_code_load_error (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (state : GuestLedger.State) (hash : ContractTtl.Hash) (cause : Storage.Error)
    (instanceLoaded : ContractTtl.loadInstance ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) ctx.contractId = .ok (.wasm hash))
    (failed : Storage.getContractData ctx.ttlContext
      (GuestExecutableStorage.effectiveReferences state.store state.contractTtl) .persistent (.code hash) = .error cause) :
    LinkedLedger.resolve registry ctx state = .error (GuestStorage.errorTrap cause) := by
  simp [LinkedLedger.resolve, instanceLoaded, failed, Bind.bind, Except.bind, Except.mapError]

/-- Request encoding fails before executable resolution or guest entry. -/
theorem public_preparation_error (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request) (fuel depth : Nat)
    (symbol : ByteArray) (trap : Trap)
    (validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok symbol)
    (publicName : request.functionName.startsWith "__" = false)
    (failed : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .error trap) :
    LinkedLedger.runExport registry ctx fuel depth ledger request = .error trap ∧
      Transaction.step (LinkedLedger.runExport registry ctx fuel depth) ledger request = (.error trap, ledger) := by
  have result : LinkedLedger.runExport registry ctx fuel depth ledger request = .error trap := by
    simp only [LinkedLedger.runExport, validName, publicName, failed, Bool.false_eq_true, ↓reduceIte, Bind.bind, Except.bind]
  exact ⟨result, Transaction.step_error _ _ _ _ result⟩

/-- A failed executable resolution leaves the whole ledger untouched. -/
theorem public_resolution_error (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request) (fuel depth : Nat)
    (symbol : ByteArray) (argv : Array Value) (initial : GuestLedger.State) (trap : Trap)
    (validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok symbol)
    (publicName : request.functionName.startsWith "__" = false)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (argv, initial))
    (failed : LinkedLedger.resolve registry ctx initial = .error trap) :
    LinkedLedger.runExport registry ctx fuel depth ledger request = .error trap ∧
      Transaction.step (LinkedLedger.runExport registry ctx fuel depth) ledger request = (.error trap, ledger) := by
  suffices result : LinkedLedger.runExport registry ctx fuel depth ledger request = .error trap from
    ⟨result, Transaction.step_error _ _ _ _ result⟩
  simp only [LinkedLedger.runExport, validName, publicName, prepared, Bool.false_eq_true, ↓reduceIte, Bind.bind, Except.bind]
  let ready : Except Trap (LinkedLedger.Executable (Module × VM.Instance × UInt32)) := do
    match ← LinkedLedger.resolve registry ctx initial with
    | .stellarAsset => return .stellarAsset
    | .wasm artifact =>
      let wasm := artifact.loaded.core
      LinkedLedger.link wasm
      let inst ← (VM.instantiate wasm).mapError LinkedLedger.vmTrap
      return .wasm (wasm, inst, artifact.loaded.interfaceVersion.protocol)
  have resolution : ready = .error trap := by simp [ready, failed, Bind.bind, Except.bind]
  split
  · rename_i actual observed
    change ready = .error actual at observed
    rw [resolution] at observed
    cases observed
    rfl
  · rename_i executable observed
    change ready = .ok executable at observed
    rw [resolution] at observed
    contradiction

end LendingVerification.ResolvePinnedWasm

#audit_soroban_theorem LendingVerification.ResolvePinnedWasm.resolves_wasm_artifact

#audit_soroban_theorem LendingVerification.ResolvePinnedWasm.resolves_admitted

#audit_soroban_theorem LendingVerification.ResolvePinnedWasm.instance_load_error
#audit_soroban_theorem LendingVerification.ResolvePinnedWasm.direct_code_load_error
#audit_soroban_theorem LendingVerification.ResolvePinnedWasm.public_preparation_error
#audit_soroban_theorem LendingVerification.ResolvePinnedWasm.public_resolution_error
