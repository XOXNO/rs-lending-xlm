import BalanceRequest
import PauseStorage

namespace LendingController.PauseKeyVector

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

def pausedSymbolWire : BitVec 64 :=
  (SymbolCodec.encodeSmall "Paused".toUTF8).toOption.getD 0

private def pausedEntries : List GuestObjects.VectorEntry :=
  [⟨.symbol "Paused".toUTF8, some pausedSymbolWire⟩]

private def pausedObject : GuestObjects.Object := .vector pausedEntries

private def vectorWire (table : GuestObjects.Table) : BitVec 64 :=
  GuestObjects.reference table.size 75

def vectorImport (typeIndex : Nat) : Import := ⟨"v", "g", typeIndex⟩

theorem paused_symbol_wire_value : pausedSymbolWire = 0x6e6eb8aa90e := by decide

/-- The single inline Paused symbol in Wasm memory produces the canonical
    instance key. Only the invocation-local vector handle table grows. -/
theorem pause_key_vector_from_memory (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (start : BitVec 32) (typeIndex : Nat)
    (room : state.objects.size < 2^31)
    (words : GuestValueMemory.readWords memory start.toNat 1 = .ok [pausedSymbolWire]) :
    let args := #[SorobanLean.Wasm.Value.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)]
    let handle := vectorWire state.objects
    let objects := state.objects.push pausedObject
    GuestLedger.invoke ctx (vectorImport typeIndex) args memory state =
      ⟨.ok (some (.i64 handle)), memory, { state with objects }⟩ ∧
    GuestInt256.decode objects handle = .ok PauseStorage.key := by
  intro args handle objects
  have symbol : GuestInt256.decode state.objects pausedSymbolWire = .ok (.symbol "Paused".toUTF8) := rfl
  have entries : GuestVector.readFromMemory state.objects memory start.toNat (1#32).toNat =
      .ok pausedEntries := by
    simp [GuestVector.readFromMemory, words, GuestVector.readEntry, pausedEntries, symbol,
      Bind.bind, Except.bind, Except.mapError, Pure.pure]
    rfl
  have reply : GuestVector.invoke (vectorImport typeIndex) args memory state.objects =
      ⟨.ok (some (.i64 handle)), memory, objects⟩ :=
    GuestVector.new_from_memory_wire _ _ _ _ _ entries room
  have routed : GuestLedger.route (vectorImport typeIndex) = some .vector := rfl
  constructor
  · simp only [GuestLedger.invoke, routed, reply]
  · have lookup : GuestObjects.lookup objects handle = .ok pausedObject := by
      unfold handle vectorWire
      rw [GuestObjects.lookup_reference _ _ _ room]
      simp [objects, pausedObject, GuestObjects.Object.tag]
    unfold GuestInt256.decode
    have tag : Value.rawTag handle = 75 := GuestObjects.rawTag_reference _ _
    rw [tag]
    change (GuestObjects.readVector objects handle).map RuntimeVal.vector = .ok PauseStorage.key
    unfold GuestObjects.readVector GuestObjects.vectorEntries
    rw [lookup]
    rfl

/-- From the checked Controller vector helper, the linked Wasm path calls
    v/g on the one word of guest memory and produces a decoded Paused key. -/
theorem loaded_pause_key_vector {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : LendingSupply.BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (importChecked : LendingSupply.BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryExported : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (start : BitVec 32)
    (room : state.host.objects.size < 2^31)
    (words : GuestValueMemory.readWords state.inst.memory start.toNat 1 = .ok [pausedSymbolWire]) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ fn rest handle objects,
      artifact.core.functions[95 - artifact.core.imports.size]? = some fn ∧
      VM.Advances (VM.step artifact.core callback limits)
        (LendingSupply.ReceiptSubtraction.frame state #[.i32 start, .i32 1] fn.body)
        (LendingSupply.ReceiptSubtraction.frame {state with «host» := {state.host with objects}}
          #[.i32 start, .i32 1] rest [.i64 handle]) ∧
      GuestInt256.decode objects handle = .ok PauseStorage.key := by
  intro callback
  let args : Array SorobanLean.Wasm.Value := #[.i64 (Value.fromU32 start), .i64 (Value.fromU32 1)]
  have routed : callback (vectorImport 1) args state.inst.memory state.host =
      GuestLedger.invoke ctx (vectorImport 1) args state.inst.memory state.host :=
    LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested (vectorImport 1) args
      state.inst.memory state.host memoryExported rfl rfl (.inl (by decide)) rfl
      (by cases state.host.signedAuthorization <;> rfl)
  obtain ⟨reply, decoded⟩ := pause_key_vector_from_memory ctx state.host state.inst.memory start 1 room words
  have advanced := LendingSupply.BalanceRequest.loaded_vector_reply artifact checked importChecked callback
    limits state {state.host with objects := state.host.objects.push pausedObject} start 1
      (vectorWire state.host.objects) (routed.trans reply)
  obtain ⟨rest, shape, passed⟩ := advanced
  change (if 95 < artifact.core.imports.size then none else
      (artifact.core.functions[95 - artifact.core.imports.size]?).map (·.body)) =
        some _ at shape
  split at shape
  · contradiction
  · cases found : artifact.core.functions[95 - artifact.core.imports.size]? with
    | none => simp [found] at shape
    | some fn =>
      simp only [found, Option.map_some, Option.some.injEq] at shape
      rw [← shape] at passed
      exact ⟨fn, rest, _, _, rfl, passed, decoded⟩

/-- f448 supplies this data address and character count to f332. The six
    bytes form one little-endian read, which is equivalent to their ordered
    ASCII values. -/
def pauseLiteralChecked (wasm : Module) : Bool :=
  match VM.instantiate wasm with
  | .error _ => false
  | .ok inst => inst.memory.any fun memory =>
      (Memory.loadU 64 6 memory.bytes 22016 0).toOption == some 0x646573756150

theorem checked_pause_literal {wasm : Module} {inst : VM.Instance}
    (checked : pauseLiteralChecked wasm = true)
    (instantiated : VM.instantiate wasm = .ok inst) :
    ∃ memory, inst.memory = some memory ∧
      Memory.loadU 64 6 memory.bytes 22016 0 = .ok 0x646573756150 := by
  rw [pauseLiteralChecked, instantiated] at checked
  cases available : inst.memory with
  | none => simp [available] at checked
  | some memory =>
    simp only [available, Option.any_some] at checked
    have read := beq_iff_eq.mp checked
    refine ⟨memory, rfl, ?_⟩
    cases actual : Memory.loadU 64 6 memory.bytes 22016 0 <;> simp_all [Except.toOption]

end LendingController.PauseKeyVector

#audit_soroban_theorem LendingController.PauseKeyVector.pause_key_vector_from_memory
#audit_soroban_theorem LendingController.PauseKeyVector.loaded_pause_key_vector
#audit_soroban_theorem LendingController.PauseKeyVector.checked_pause_literal
