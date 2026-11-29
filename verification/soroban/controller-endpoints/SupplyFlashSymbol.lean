import SupplyAuthorization

namespace LendingController.SupplyFlashSymbol

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PauseSymbol (steps_advance)

private abbrev Word := BitVec 64
private abbrev frame := @ReceiptSubtraction.frame

/-- Controller's temporary flash-session key variant. -/
def label : ByteArray := "FlashLoanOngoing".toUTF8

def key : RuntimeVal := .vector [.symbol label]

private def symbolImport : Import := ⟨"b", "j", 1⟩
private def symbolImportType : FuncType := ⟨#[.i64, .i64], some .i64⟩
private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0)

def controllerFlashSymbolChecked (wasm : Module) : Bool :=
  PauseSymbol.controllerPauseSymbolChecked wasm &&
  decide (memoryExported wasm = true ∧
    46 < wasm.imports.size ∧ wasm.imports[46]? = some symbolImport ∧
    (VM.functionType wasm 46).toOption = some symbolImportType)

def initializedFlashSymbolChecked (wasm : Module) : Bool :=
  match VM.instantiate wasm with
  | .ok inst => (SymbolCodec.newFromLinearMemory inst.memory 17423 16).toOption == some label
  | .error _ => false

private def flashLocals (destination : BitVec 32) (word : Word) : Array SorobanLean.Wasm.Value :=
  #[.i32 destination, .i32 17423, .i32 16, .i32 0, .i32 0, .i32 0, .i64 word]

def flashSymbolEntry (state : VM.State σ) (destination : BitVec 32) : VM.State σ :=
  {state with frame := { result := none, locals := flashLocals destination 0, code := PauseSymbol.symbolBody }}

private def writeRecord : List Instr :=
  [.localSet 6, .localGet 0, .const (.i64 0), .memory (.store .i64 8 3 0),
    .localGet 0, .localGet 6, .memory (.store .i64 8 3 8)]

private theorem linked_new_symbol (wasm : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState)
    (memExport : memoryExported wasm = true)
    (read : SymbolCodec.newFromLinearMemory memory 17423 16 = .ok label)
    (room : state.objects.size < 2^31) :
    let callback := LinkedLedger.contractFrameHost 28 wasm ctx nested
    let args := #[SorobanLean.Wasm.Value.i64 (Value.fromU32 17423), .i64 (Value.fromU32 16)]
    callback symbolImport args memory state =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 74))), memory,
        {state with objects := state.objects.push (.symbol label)}⟩ := by
  intro callback args
  have linked := LinkedLedger.contractFrameHost_ledger 28 wasm ctx nested symbolImport args memory state
    memExport rfl rfl (.inl (by decide)) rfl (by cases state.signedAuthorization <;> rfl)
  change callback symbolImport args memory state = _ at linked
  rw [linked]
  have routed : GuestLedger.route symbolImport = some .symbol := rfl
  have reply : GuestSymbol.invoke symbolImport args memory state.objects =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 74))), memory,
        state.objects.push (.symbol label)⟩ :=
    GuestSymbol.new_from_memory_wire state.objects memory 17423 16 label read room
  simp only [GuestLedger.invoke, routed, reply]

/-- The long-symbol branch in the same checked f447 encoder calls the linked
    symbol import with exactly the flash-key literal address and length.
    The returned handle decodes to FlashLoanOngoing, and only the Host
    object table grows up to the next guest instruction. -/
theorem loaded_flash_symbol_allocates {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashSymbolChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (destination : BitVec 32)
    (read : SymbolCodec.newFromLinearMemory state.inst.memory 17423 16 = .ok label)
    (room : state.host.objects.size < 2^31) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let handle := GuestObjects.reference state.host.objects.size 74
    let objects := state.host.objects.push (.symbol label)
    GuestInt256.decode objects handle = .ok (.symbol label) ∧
    VM.Advances (VM.step artifact.core callback limits) (flashSymbolEntry state destination)
      {state with
        «host» := {state.host with objects}
        frame := {result := none, locals := flashLocals destination 0, code := writeRecord, stack := [.i64 handle]}} := by
  intro callback handle objects
  let step := VM.step artifact.core callback limits
  obtain ⟨memExport, available, imported, typed⟩ :=
    of_decide_eq_true (Bool.and_eq_true_iff.mp checked).2
  have signature : VM.functionType artifact.core 46 = .ok symbolImportType := by
    cases actual : VM.functionType artifact.core 46 <;> simp_all [Except.toOption]
  let loc := flashLocals destination 0
  let atImport := {state with frame := {
    result := none
    locals := loc
    code := [.call 46]
    stack := [.i64 (Value.fromU32 16), .i64 (Value.fromU32 17423)]
    labels := [⟨.block, some .i64, [], writeRecord⟩]}}
  have arrives : VM.Advances step (flashSymbolEntry state destination) atImport :=
    steps_advance (count := 18) rfl
  let afterImport := frame {atImport with «host» := {state.host with objects}} loc [] [.i64 handle]
  have callStep : step atImport = .next afterImport := by
    have called := VM.call_import_step artifact.core callback limits atImport [] 46
      symbolImportType symbolImport available imported signature
    have reply : callback symbolImport
          #[.i64 (Value.fromU32 (17423#32)), .i64 (Value.fromU32 (16#32))] state.inst.memory state.host =
        ⟨.ok (some (.i64 handle)), state.inst.memory, {state.host with objects}⟩ :=
      linked_new_symbol artifact.core ctx nested state.host state.inst.memory memExport read room
    simp [step, atImport, afterImport, ReceiptSubtraction.frame, symbolImportType,
      SorobanLean.Wasm.Value.type, reply] at called ⊢
    exact called
  let atWrite := {state with
    «host» := {state.host with objects}
    frame := {result := none, locals := loc, code := writeRecord, stack := [.i64 handle]}}
  have returns : step afterImport = .next atWrite := by
    have closing := VM.end_label_step artifact.core callback limits afterImport
      ⟨.block, some .i64, [], writeRecord⟩ [] rfl
    simp [step, atImport, afterImport, atWrite, ReceiptSubtraction.frame, SorobanLean.Wasm.Value.type] at closing ⊢
    exact closing
  refine ⟨?_, arrives.trans (.next callStep (.next returns .refl))⟩
  have found := GuestObjects.alloc_lookup state.host.objects (.symbol label) room
  change GuestObjects.lookup objects handle = .ok (.symbol label) at found
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (GuestObjects.readSymbolObject objects handle).map RuntimeVal.symbol = _
  unfold GuestObjects.readSymbolObject
  rw [found]
  rfl

/-- The long-symbol path writes a zero status and the exact fresh symbol
    handle in the output record before restoring its caller. This gives the
    record fields consumed by the compiled f332 wrapper. -/
theorem loaded_flash_symbol_writes_record {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashSymbolChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (destination : BitVec 32) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (read : SymbolCodec.newFromLinearMemory state.inst.memory 17423 16 = .ok label)
    (room : state.host.objects.size < 2^31) (capacity : destination.toNat + 16 ≤ memory.bytes.size)
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let handle := GuestObjects.reference state.host.objects.size 74
    let objects := state.host.objects.push (.symbol label)
    ∃ lowBytes allBytes,
      GuestInt256.decode objects handle = .ok (.symbol label) ∧
      Memory.store memory.bytes destination 0 8 (0#64) = .ok lowBytes ∧
      Memory.store lowBytes destination 8 8 handle = .ok allBytes ∧
      VM.Advances (VM.step artifact.core callback limits) (flashSymbolEntry state destination)
        {state with
          frame := caller
          callers
          «host» := {state.host with objects}
          inst := {state.inst with memory := some {memory with bytes := allBytes}}} := by
  intro callback handle objects
  let step := VM.step artifact.core callback limits
  obtain ⟨decoded, reaches⟩ := loaded_flash_symbol_allocates artifact checked ctx nested limits
    state destination read room
  have lowFits : Memory.effectiveAddress destination 0 + 8 ≤ memory.bytes.size := by
    change destination.toNat + 8 ≤ memory.bytes.size
    omega
  obtain ⟨lowBytes, writeLow⟩ := PauseSymbol.store_word_fits memory.bytes destination 0 0 lowFits
  have lowSize : lowBytes.size = memory.bytes.size := (Memory.store_spec writeLow).1
  have highFits : Memory.effectiveAddress destination 8 + 8 ≤ lowBytes.size := by
    change destination.toNat + 16 ≤ lowBytes.size
    omega
  obtain ⟨allBytes, writeHigh⟩ := PauseSymbol.store_word_fits lowBytes destination 8 handle highFits
  let before := {state with
    «host» := {state.host with objects}
    frame := {result := none, locals := flashLocals destination 0, code := writeRecord, stack := [.i64 handle]}}
  let loc := flashLocals destination handle
  let highCode := writeRecord.drop 4
  let atLow := frame before loc (.memory (.store .i64 8 3 0) :: highCode) [.i64 0, .i32 destination]
  let lowDone := frame {before with inst := {before.inst with memory := some {memory with bytes := lowBytes}}}
    loc highCode
  have reachesLow : VM.Advances step before atLow := steps_advance (count := 3) rfl
  have lowStep : step atLow = .next lowDone :=
    ReceiptSubtraction.step_store_i64 artifact.core callback limits (frame before loc []) memory destination 0
      0 lowBytes highCode visible writeLow
  let atHigh := frame lowDone loc [.memory (.store .i64 8 3 8)] [.i64 handle, .i32 destination]
  have reachesHigh : VM.Advances step lowDone atHigh := steps_advance (count := 2) rfl
  let highDone := {lowDone with
    inst := {lowDone.inst with memory := some {memory with bytes := allBytes}}
    frame := {lowDone.frame with code := [], stack := []}}
  have highStep : step atHigh = .next highDone :=
    ReceiptSubtraction.step_store_i64 artifact.core callback limits lowDone {memory with bytes := lowBytes}
      destination 8 handle allBytes [] rfl writeHigh
  let returned := {state with
    frame := caller
    callers
    «host» := {state.host with objects}
    inst := {state.inst with memory := some {memory with bytes := allBytes}}}
  have restores : step highDone = .next returned := by
    simp only [highDone, lowDone, before, returned, ReceiptSubtraction.frame, saved]
    rfl
  exact ⟨lowBytes, allBytes, decoded, writeLow, writeHigh,
    reaches.trans (reachesLow.trans (.next lowStep (reachesHigh.trans (.next highStep (.next restores .refl)))))⟩

end LendingController.SupplyFlashSymbol

#audit_soroban_theorem LendingController.SupplyFlashSymbol.loaded_flash_symbol_allocates
#audit_soroban_theorem LendingController.SupplyFlashSymbol.loaded_flash_symbol_writes_record
