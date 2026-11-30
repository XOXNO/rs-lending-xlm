import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit

namespace LendingController.PauseStorage

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

/-- Instance data key produced by the Controller's Stellar Pausable enum. -/
def key : RuntimeVal := .vector [.symbol "Paused".toUTF8]

def hasImport : Import := ⟨"l", "0", 1⟩

def getImport : Import := ⟨"l", "1", 1⟩

private def projectedStore (state : GuestLedger.State) :=
  GuestExecutableStorage.projectStorage state.contractTtl state.store

/-- The storage dispatcher normalizes executable references on a read. -/
def afterRead (state : GuestLedger.State) : GuestLedger.State :=
  { state with
    store := projectedStore state
    contractTtl := GuestExecutableStorage.projectReferences (projectedStore state) state.contractTtl }

private theorem projected_slot (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    projectedStore state (ctx.storage.slot .instance key) = state.store (ctx.storage.slot .instance key) :=
  GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl

theorem instance_pause_has (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (keyWire : BitVec 64)
    (decoded : GuestInt256.decode state.objects keyWire = .ok key) :
    GuestLedger.invoke ctx hasImport #[.i64 keyWire, .i64 2] memory state =
      ⟨.ok (some (.i64 (Value.fromBool (state.store (ctx.storage.slot .instance key)).isSome))),
        memory, afterRead state⟩ := by
  let slot := ctx.storage.slot .instance key
  have readable : Storage.enforce ctx.storage slot .readOnly = .ok () := rfl
  have found : Storage.hasContractData ctx.storage (projectedStore state) .instance key =
      .ok (state.store slot).isSome := by
    dsimp only [slot] at readable ⊢
    rw [Storage.has_contract_data_spec, readable, Storage.valueAt, projected_slot]
    cases state.store (ctx.storage.slot .instance key) <;> rfl
  let frame : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨projectedStore state, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation hasImport
      #[.i64 keyWire, .i64 2] memory frame =
      ⟨.ok (some (.i64 (Value.fromBool (state.store slot).isSome))), memory, frame⟩ := by
    exact GuestStorage.typed_has_wire_ok ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      (fun table entry => GuestLedger.returnStoredValue table .instance entry)
      frame memory .instance decoded found
  have routed : GuestLedger.route hasImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  dsimp only [validation, frame, projectedStore, slot] at reply
  dsimp only
  rw [reply]
  rfl

/-- Native projection and previous modeled writes may differ in whether
    they retain the canonical inline representation of the Boolean. -/
def CanonicalBoolSource (value : Bool) (source : Option (BitVec 64)) : Prop :=
  source = none ∨ source = some (Value.fromBool value)

theorem instance_pause_get_bool (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (keyWire : BitVec 64) (paused : Bool) (deadline : Option UInt32)
    (source : Option (BitVec 64)) (canonical : CanonicalBoolSource paused source)
    (decoded : GuestInt256.decode state.objects keyWire = .ok key)
    (stored : state.store (ctx.storage.slot .instance key) = some ⟨⟨.bool paused, source⟩, deadline⟩) :
    GuestLedger.invoke ctx getImport #[.i64 keyWire, .i64 2] memory state =
      ⟨.ok (some (.i64 (Value.fromBool paused))), memory, afterRead state⟩ := by
  have readable : Storage.enforce ctx.storage (ctx.storage.slot .instance key) .readOnly = .ok () := rfl
  have read : Storage.getContractData ctx.storage (projectedStore state) .instance key =
      .ok ⟨.bool paused, source⟩ := by
    rw [Storage.get_contract_data_spec, readable, Storage.valueAt, projected_slot, stored]
    rfl
  have encoded : GuestLedger.returnStoredValue state.objects .instance ⟨.bool paused, source⟩ =
      .ok (Value.fromBool paused, state.objects) := by
    rcases canonical with rfl | rfl <;> cases paused <;> rfl
  let frame : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨projectedStore state, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation getImport
      #[.i64 keyWire, .i64 2] memory frame =
      ⟨.ok (some (.i64 (Value.fromBool paused))), memory, frame⟩ := by
    exact GuestStorage.typed_get_wire_ok ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      (fun table entry => GuestLedger.returnStoredValue table .instance entry) frame memory .instance decoded read encoded
  have routed : GuestLedger.route getImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  dsimp only [validation, frame, projectedStore] at reply
  dsimp only
  rw [reply]
  rfl

/-- The storage read sites and signatures used by the checked Controller. -/
private def storageType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

def controllerPauseImportsChecked (wasm : Module) : Bool :=
  decide (memoryExported wasm = true ∧
    0 < wasm.imports.size ∧ wasm.imports[0]? = some getImport ∧ (VM.functionType wasm 0).toOption = some storageType ∧
    42 < wasm.imports.size ∧ wasm.imports[42]? = some hasImport ∧ (VM.functionType wasm 42).toOption = some storageType)

private theorem type_of_option {wasm : Module} {index : Nat}
    (typed : (VM.functionType wasm index).toOption = some storageType) :
    VM.functionType wasm index = .ok storageType := by
  cases actual : VM.functionType wasm index <;> simp_all [Except.toOption]

private theorem linked_pause_storage_step (wasm : Module) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (index : Nat) (imported : Import) (keyWire value : BitVec 64)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (exported : memoryExported wasm = true) (isImport : index < wasm.imports.size)
    (foundImport : wasm.imports[index]? = some imported)
    (type : VM.functionType wasm index = .ok storageType)
    (kind : imported = getImport ∨ imported = hasImport)
    (stack : state.frame.stack = [.i64 2, .i64 keyWire] ++ tail)
    (reply : GuestLedger.invoke ctx imported #[.i64 keyWire, .i64 2] state.inst.memory state.host =
      ⟨.ok (some (.i64 value)), state.inst.memory, afterRead state.host⟩) :
    VM.step wasm (LinkedLedger.contractFrameHost 28 wasm ctx nested) limits
        { state with frame := { state.frame with code := .call index :: rest } } =
      .next { state with
        «host» := afterRead state.host
        frame := { state.frame with code := rest, stack := .i64 value :: tail } } := by
  let callback := LinkedLedger.contractFrameHost 28 wasm ctx nested
  let args : Array SorobanLean.Wasm.Value := #[.i64 keyWire, .i64 2]
  have ledger : callback imported args state.inst.memory state.host =
      GuestLedger.invoke ctx imported args state.inst.memory state.host := by
    rcases kind with rfl | rfl
    all_goals
      exact LinkedLedger.contractFrameHost_ledger 28 wasm ctx nested _ args
        state.inst.memory state.host exported rfl rfl (.inr (by decide)) rfl
        (by cases state.host.signedAuthorization <;> rfl)
  have call := VM.call_import_step wasm callback limits state rest index storageType imported
    isImport foundImport type
  change VM.step wasm callback limits _ = _
  dsimp only at call
  rw [call, stack]
  have arguments : (List.take storageType.params.size
      ([SorobanLean.Wasm.Value.i64 2, .i64 keyWire] ++ tail)).reverse.toArray = args := rfl
  rw [arguments]
  have sameSize : args.size = storageType.params.size := rfl
  have sameType : args.map SorobanLean.Wasm.Value.type = storageType.params := by
    simp [args, storageType, SorobanLean.Wasm.Value.type]
  rw [ite_eq_right (fun mismatch => mismatch sameSize), ite_eq_right (fun mismatch => mismatch sameType),
    ledger, reply]
  cases state with
  | mk frame callers inst live => cases inst; rfl

/-- At the Controller's checked instance-presence import, a decoded Pause key
    yields the exact presence Boolean and preserves the Wasm memory. -/
theorem linked_pause_has_step {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerPauseImportsChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (keyWire : BitVec 64)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (stack : state.frame.stack = [.i64 2, .i64 keyWire] ++ tail)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok key) :
    VM.step artifact.core (LinkedLedger.contractFrameHost 28 artifact.core ctx nested) limits
        { state with frame := { state.frame with code := .call 42 :: rest } } =
      .next { state with
        «host» := afterRead state.host
        frame := { state.frame with code := rest, stack := .i64 (Value.fromBool (state.host.store (ctx.storage.slot .instance key)).isSome) :: tail } } := by
  obtain ⟨exported, _, _, _, found, imported, typed⟩ := of_decide_eq_true checked
  exact linked_pause_storage_step artifact.core ctx nested limits state 42 hasImport keyWire _
    rest tail exported found imported (type_of_option typed) (.inr rfl) stack
    (instance_pause_has ctx state.host state.inst.memory keyWire decoded)

/-- At the Controller's checked instance-read import, a Boolean Pause row
    yields its canonical Boolean word and preserves the Wasm memory. -/
theorem linked_pause_get_step {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerPauseImportsChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (keyWire : BitVec 64) (paused : Bool) (deadline : Option UInt32)
    (source : Option (BitVec 64)) (canonical : CanonicalBoolSource paused source)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (stack : state.frame.stack = [.i64 2, .i64 keyWire] ++ tail)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok key)
    (stored : state.host.store (ctx.storage.slot .instance key) = some ⟨⟨.bool paused, source⟩, deadline⟩) :
    VM.step artifact.core (LinkedLedger.contractFrameHost 28 artifact.core ctx nested) limits
        { state with frame := { state.frame with code := .call 0 :: rest } } =
      .next { state with
        «host» := afterRead state.host
        frame := { state.frame with code := rest, stack := .i64 (Value.fromBool paused) :: tail } } := by
  obtain ⟨exported, found, imported, typed, _, _, _⟩ := of_decide_eq_true checked
  exact linked_pause_storage_step artifact.core ctx nested limits state 0 getImport keyWire _
    rest tail exported found imported (type_of_option typed) (.inl rfl) stack
    (instance_pause_get_bool ctx state.host state.inst.memory keyWire paused deadline source canonical decoded stored)

end LendingController.PauseStorage

#audit_soroban_theorem LendingController.PauseStorage.instance_pause_has
#audit_soroban_theorem LendingController.PauseStorage.instance_pause_get_bool
#audit_soroban_theorem LendingController.PauseStorage.linked_pause_has_step
#audit_soroban_theorem LendingController.PauseStorage.linked_pause_get_step
