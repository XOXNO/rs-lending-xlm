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

private def longSymbolLocals (destination address length : BitVec 32) (word : Word) : Array SorobanLean.Wasm.Value :=
  #[.i32 destination, .i32 address, .i32 length, .i32 0, .i32 0, .i32 0, .i64 word]

def longSymbolEntry (state : VM.State σ) (destination address length : BitVec 32) : VM.State σ :=
  {state with frame := {
    result := none
    locals := longSymbolLocals destination address length 0
    code := PauseSymbol.symbolBody}}

private def flashLocals (destination : BitVec 32) (word : Word) : Array SorobanLean.Wasm.Value :=
  longSymbolLocals destination 17423 16 word

def flashSymbolEntry (state : VM.State σ) (destination : BitVec 32) : VM.State σ :=
  longSymbolEntry state destination 17423 16

private def writeRecord : List Instr :=
  [.localSet 6, .localGet 0, .const (.i64 0), .memory (.store .i64 8 3 0),
    .localGet 0, .localGet 6, .memory (.store .i64 8 3 8)]

private theorem linked_new_symbol (wasm : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (address length : BitVec 32) (bytes : ByteArray)
    (memExport : memoryExported wasm = true)
    (read : SymbolCodec.newFromLinearMemory memory address.toNat length.toNat = .ok bytes)
    (room : state.objects.size < 2^31) :
    let callback := LinkedLedger.contractFrameHost 28 wasm ctx nested
    let args := #[SorobanLean.Wasm.Value.i64 (Value.fromU32 address), .i64 (Value.fromU32 length)]
    callback symbolImport args memory state =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 74))), memory,
        {state with objects := state.objects.push (.symbol bytes)}⟩ := by
  intro callback args
  have linked := LinkedLedger.contractFrameHost_ledger 28 wasm ctx nested symbolImport args memory state
    memExport rfl rfl (.inl (by decide)) rfl (by cases state.signedAuthorization <;> rfl)
  change callback symbolImport args memory state = _ at linked
  rw [linked]
  have routed : GuestLedger.route symbolImport = some .symbol := rfl
  have reply : GuestSymbol.invoke symbolImport args memory state.objects =
      ⟨.ok (some (.i64 (GuestObjects.reference state.objects.size 74))), memory,
        state.objects.push (.symbol bytes)⟩ :=
    GuestSymbol.new_from_memory_wire state.objects memory address length bytes read room
  simp only [GuestLedger.invoke, routed, reply]

/-- The checked f447 long-symbol branch calls the linked import with the
    requested address and length. Only the object table grows and the new
    handle decodes to the exact symbol bytes. -/
theorem loaded_long_symbol_allocates {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashSymbolChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (destination address length : BitVec 32)
    (symbol : ByteArray) (long : 9 < length.toNat)
    (read : SymbolCodec.newFromLinearMemory state.inst.memory address.toNat length.toNat = .ok symbol)
    (room : state.host.objects.size < 2^31) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let handle := GuestObjects.reference state.host.objects.size 74
    let objects := state.host.objects.push (.symbol symbol)
    GuestInt256.decode objects handle = .ok (.symbol symbol) ∧
    VM.Advances (VM.step artifact.core callback limits) (longSymbolEntry state destination address length)
      {state with
        «host» := {state.host with objects}
        frame := {result := none, locals := longSymbolLocals destination address length 0, code := writeRecord, stack := [.i64 handle]}} := by
  intro callback handle objects
  let step := VM.step artifact.core callback limits
  obtain ⟨memExport, available, imported, typed⟩ :=
    of_decide_eq_true (Bool.and_eq_true_iff.mp checked).2
  have signature : VM.functionType artifact.core 46 = .ok symbolImportType := by
    cases actual : VM.functionType artifact.core 46 <;> simp_all [Except.toOption]
  let loc := longSymbolLocals destination address length 0
  let atImport := {state with frame := {
    result := none
    locals := loc
    code := [.call 46]
    stack := [.i64 (Value.fromU32 length), .i64 (Value.fromU32 address)]
    labels := [⟨.block, some .i64, [], writeRecord⟩]}}
  let cmp := Integer.evalRel .gtU length (9#32)
  let branch := match PauseSymbol.symbolBody with
    | .block outerTy (.block innerTy inner :: outer) :: rest =>
      {state with frame := {
        result := none
        locals := loc
        code := inner.drop 3
        stack := [.i32 cmp]
        labels := [⟨.block, innerTy, [], outer⟩, ⟨.block, outerTy, [], rest⟩]}}
    | _ => state
  have compares : VM.Advances step (longSymbolEntry state destination address length) branch :=
    steps_advance (count := 5) rfl
  have taken : cmp = 1 := by
    have compareTrue : (9#32).ult length = true := BitVec.ult_iff_toNat_lt.mpr long
    change (BitVec.ofBool ((9#32).ult length)).setWidth 32 = 1
    rw [compareTrue]
    rfl
  let forced := {branch with frame := {branch.frame with stack := [.i32 1]}}
  have takenBranch : branch = forced := by
    simp only [forced, branch, PauseSymbol.symbolBody, taken]
  have encode (x : BitVec 32) : x.setWidth 64 <<< 32 ||| 4 = Value.fromU32 x := by
    unfold Value.fromU32
    rw [Value.packFields_shift_or]
    change (x.setWidth 64 <<< 32) ||| (4#64) =
      ((x.setWidth 64 <<< 32) ||| (0#64)) ||| (4#64)
    rw [BitVec.or_zero]
  let rawImport := {atImport with frame := {atImport.frame with
    stack := [.i64 (length.setWidth 64 <<< 32 ||| 4), .i64 (address.setWidth 64 <<< 32 ||| 4)]}}
  have follows : VM.Advances step forced rawImport := steps_advance (count := 13) rfl
  have equal : rawImport = atImport := by simp only [rawImport, encode]; rfl
  have arrives : VM.Advances step (longSymbolEntry state destination address length) atImport :=
    compares.trans (by rwa [takenBranch, ← equal])
  let afterImport := frame {atImport with «host» := {state.host with objects}} loc [] [.i64 handle]
  have callStep : step atImport = .next afterImport := by
    have called := VM.call_import_step artifact.core callback limits atImport [] 46
      symbolImportType symbolImport available imported signature
    have reply : callback symbolImport
          #[.i64 (Value.fromU32 address), .i64 (Value.fromU32 length)] state.inst.memory state.host =
        ⟨.ok (some (.i64 handle)), state.inst.memory, {state.host with objects}⟩ :=
      linked_new_symbol artifact.core ctx nested state.host state.inst.memory address length symbol memExport read room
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
  have found := GuestObjects.alloc_lookup state.host.objects (.symbol symbol) room
  change GuestObjects.lookup objects handle = .ok (.symbol symbol) at found
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (GuestObjects.readSymbolObject objects handle).map RuntimeVal.symbol = _
  unfold GuestObjects.readSymbolObject
  rw [found]
  rfl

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
        frame := {result := none, locals := flashLocals destination 0, code := writeRecord, stack := [.i64 handle]}} :=
  loaded_long_symbol_allocates artifact checked ctx nested limits state destination 17423 16 label
    (by decide) read room

/-- The long-symbol path writes a zero status and the exact fresh symbol
    handle in the output record before restoring its caller. This gives the
    record fields consumed by the compiled f332 wrapper. -/
theorem loaded_long_symbol_writes_record {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashSymbolChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (destination address length : BitVec 32) (symbol : ByteArray) (memory : MemoryState)
    (long : 9 < length.toNat)
    (visible : state.inst.memory = some memory)
    (read : SymbolCodec.newFromLinearMemory state.inst.memory address.toNat length.toNat = .ok symbol)
    (room : state.host.objects.size < 2^31) (capacity : destination.toNat + 16 ≤ memory.bytes.size)
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let handle := GuestObjects.reference state.host.objects.size 74
    let objects := state.host.objects.push (.symbol symbol)
    ∃ lowBytes allBytes,
      GuestInt256.decode objects handle = .ok (.symbol symbol) ∧
      Memory.store memory.bytes destination 0 8 (0#64) = .ok lowBytes ∧
      Memory.store lowBytes destination 8 8 handle = .ok allBytes ∧
      VM.Advances (VM.step artifact.core callback limits) (longSymbolEntry state destination address length)
        {state with
          frame := caller
          callers
          «host» := {state.host with objects}
          inst := {state.inst with memory := some {memory with bytes := allBytes}}} := by
  intro callback handle objects
  let step := VM.step artifact.core callback limits
  obtain ⟨decoded, reaches⟩ := loaded_long_symbol_allocates artifact checked ctx nested limits
    state destination address length symbol long read room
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
    frame := {result := none, locals := longSymbolLocals destination address length 0, code := writeRecord, stack := [.i64 handle]}}
  let loc := longSymbolLocals destination address length handle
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
          inst := {state.inst with memory := some {memory with bytes := allBytes}}} :=
  loaded_long_symbol_writes_record artifact checked ctx nested limits state destination 17423 16 label memory
    (by decide) visible read room capacity caller callers saved

end LendingController.SupplyFlashSymbol

#audit_soroban_theorem LendingController.SupplyFlashSymbol.loaded_flash_symbol_allocates
#audit_soroban_theorem LendingController.SupplyFlashSymbol.loaded_flash_symbol_writes_record

#audit_soroban_theorem LendingController.SupplyFlashSymbol.loaded_long_symbol_allocates
#audit_soroban_theorem LendingController.SupplyFlashSymbol.loaded_long_symbol_writes_record
