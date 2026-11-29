import SupplyFlashVector

namespace LendingController.SupplyFlashRecord

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PauseSymbol (steps_advance)
open PauseKeyBuilder (alloc16 release16 atGlobal)

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame
private def i32 (word : BitVec 32) : Instr := .const (.i32 word)
private def i64 (word : Word) : Instr := .const (.i64 word)
private def store64 (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)

private def beforeVector : List Instr :=
  [.localGet 2, i32 8, .numeric (.bin .i32 .add), i32 1]

private def afterVector : List Instr :=
  [.localSet 1, .localGet 0, i64 0, store64 0, .localGet 0, .localGet 1, store64 8] ++ release16 2

private def recordBody : List Instr :=
  alloc16 2 ++ [.localGet 2, .localGet 1, store64 8] ++ beforeVector ++ [.call 95] ++ afterVector

private def recordType : FuncType := ⟨#[.i32, .i64], none⟩

def controllerFlashRecordChecked (wasm : Module) : Bool :=
  SupplyFlashVector.controllerFlashVectorChecked wasm &&
  PauseKeyBuilder.functionChecked wasm 333 recordType #[(1, .i32)] recordBody

private def recordLocals (destination : BitVec 32) (word : Word) (scratch : BitVec 32) :
    Array SorobanLean.Wasm.Value :=
  #[.i32 destination, .i64 word, .i32 scratch]

def recordEntry (state : VM.State σ) (destination : BitVec 32) (word : Word) : VM.State σ :=
  {state with frame := {result := none, locals := recordLocals destination word 0, code := recordBody}}

theorem checked_flash_record {wasm : Module} (checked : controllerFlashRecordChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 333 ∧ VM.functionType wasm 333 = .ok recordType ∧
      wasm.functions[333 - wasm.imports.size]? = some fn ∧ fn.locals = #[(1, .i32)] ∧ fn.body = recordBody :=
  PauseKeyBuilder.checked_function (Bool.and_eq_true_iff.mp checked).2

/-- The released f333 wrapper stores the symbol word, builds the linked
    singleton vector, and returns the successful status and key handle in
    the output record. The original guest stack pointer is restored. -/
theorem loaded_singleton_symbol_vector_writes_record {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashRecordChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer destination : BitVec 32) (word : Word) (symbolBytes : ByteArray) (memory : MemoryState)
    (decl : Global) (globalFound : artifact.core.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (stackValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory)
    (scratchFits : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (address : (pointer - 16 + 8).toNat = (pointer - 16).toNat + 8)
    (wireFits : (pointer - 16 + 8).toNat + 8 < 2^32)
    (outputFits : destination.toNat + 16 ≤ memory.bytes.size)
    (symbol : GuestInt256.decode state.host.objects word = .ok (.symbol symbolBytes))
    (capacity : 2 ≤ limits.locals) (room : state.host.objects.size < 2^31)
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let handle := GuestObjects.reference state.host.objects.size 75
    let objects := state.host.objects.push (.vector [⟨.symbol symbolBytes, some word⟩])
    ∃ contents,
      contents.size = memory.bytes.size ∧
      GuestInt256.decode objects handle = .ok (.vector [.symbol symbolBytes]) ∧
      Memory.loadU 64 8 contents destination 0 = .ok 0 ∧
      Memory.loadU 64 8 contents destination 8 = .ok handle ∧
      (∀ boundary, (pointer - 16).toNat + 16 ≤ boundary → destination.toNat + 16 ≤ boundary →
        PauseKeyBuilder.agreesFrom memory.bytes contents boundary) ∧
      VM.Advances (VM.step artifact.core callback limits) (recordEntry state destination word)
        {state with
          «host» := {state.host with objects}
          frame := caller
          callers
          inst := {state.inst with memory := some {memory with bytes := contents}}} := by
  intro callback handle objects
  let step := VM.step artifact.core callback limits
  let scratch := pointer - 16
  let start := scratch + 8
  let entry := recordEntry state destination word
  let allocated := atGlobal entry scratch
  let loc := recordLocals destination word scratch
  let prep := beforeVector ++ [.call 95] ++ afterVector
  let writeCode := [.localGet 2, .localGet 1, store64 8] ++ prep
  let first := frame allocated loc writeCode
  have alloc : VM.Advances step entry first :=
    PauseKeyBuilder.alloc_stack artifact.core callback limits entry 2 pointer 0 writeCode decl globalFound mutable
      typed stackValue rfl
  let atWrite := frame allocated loc (store64 8 :: prep) [.i64 word, .i32 scratch]
  have args : VM.Advances step first atWrite := steps_advance (count := 2) rfl
  have scratchBounds : Memory.effectiveAddress scratch 8 + 8 ≤ memory.bytes.size := scratchFits
  obtain ⟨argBytes, argStored⟩ := PauseSymbol.store_word_fits memory.bytes scratch 8 word scratchBounds
  let argMemory := {memory with bytes := argBytes}
  let stored := frame {allocated with inst := {allocated.inst with memory := some argMemory}} loc prep
  have writes : step atWrite = .next stored :=
    ReceiptSubtraction.step_store_i64 artifact.core callback limits (frame allocated loc []) memory
      scratch 8 word argBytes prep visible argStored
  have argSize : argBytes.size = memory.bytes.size := (Memory.store_spec argStored).1
  have argRead := ReceiptSubtraction.load_matches_store scratch 8 word scratchBounds argStored
  have fromStart : Memory.loadU 64 8 argBytes start 0 = .ok word := by
    simp only [Memory.loadU, Memory.load] at argRead ⊢
    have same : Memory.effectiveAddress start 0 = Memory.effectiveAddress scratch 8 := by
      change (pointer - 16 + 8).toNat + 0 = (pointer - 16).toNat + 8
      rw [Nat.add_zero, address]
    rw [same]
    exact argRead
  have visibleWord : GuestValueMemory.readWords (some argMemory) start.toNat 1 = .ok [word] :=
    PauseKeyBuilder.reads_single_word argMemory start word wireFits
      (by change (pointer - 16 + 8).toNat + 8 ≤ argBytes.size; rw [argSize, address]; exact scratchFits) fromStart
  let atVector := frame stored loc (.call 95 :: afterVector) [.i32 1, .i32 start]
  have toVector : VM.Advances step stored atVector := steps_advance (count := 4) rfl
  let savedVector := (frame stored loc afterVector).frame
  let vectorBase := {stored with callers := savedVector :: state.callers}
  let vector := SupplyFlashVector.vectorEntryState vectorBase start
  have vectorChecked := (Bool.and_eq_true_iff.mp checked).1
  obtain ⟨fn, defined, signature, found, layout, code⟩ := SupplyFlashVector.checked_vector_helper vectorChecked
  have enters : step atVector = .next vector := by
    have called := VM.call_defined_step artifact.core callback limits atVector afterVector
      95 ⟨#[.i32, .i32], some .i64⟩ fn defined found signature
    simpa [step, atVector, vector, vectorBase, SupplyFlashVector.vectorEntryState, savedVector, stored, loc,
      ReceiptSubtraction.frame, SorobanLean.Wasm.Value.type, Nat.not_lt.mpr capacity, layout, code,
      allocated, atGlobal, entry, recordEntry] using called
  obtain ⟨decoded, madeVector⟩ := SupplyFlashVector.loaded_singleton_symbol_vector_returns artifact vectorChecked balance
    imported memoryVisible ctx nested limits vectorBase start word symbolBytes room visibleWord symbol savedVector state.callers rfl
  let withObjects := {stored with «host» := {state.host with objects}}
  let after := frame withObjects loc afterVector [.i64 handle]
  have atResult : VM.Advances step atVector after := .next enters madeVector
  let newLoc := recordLocals destination handle scratch
  let highCode := [.localGet 0, .localGet 1, store64 8] ++ release16 2
  let atLow := frame withObjects newLoc (store64 0 :: highCode) [.i64 0, .i32 destination]
  have lowReady : VM.Advances step after atLow := steps_advance (count := 3) rfl
  have outputLow : Memory.effectiveAddress destination 0 + 8 ≤ argBytes.size := by
    simp [Memory.effectiveAddress]
    omega
  obtain ⟨lowBytes, lowStored⟩ := PauseSymbol.store_word_fits argBytes destination 0 0 outputLow
  let lowMemory := {memory with bytes := lowBytes}
  let lowDone := frame {withObjects with inst := {withObjects.inst with memory := some lowMemory}} newLoc highCode
  have lowStep : step atLow = .next lowDone :=
    ReceiptSubtraction.step_store_i64 artifact.core callback limits (frame withObjects newLoc []) argMemory
      destination 0 0 lowBytes highCode rfl lowStored
  have lowSize : lowBytes.size = memory.bytes.size := (Memory.store_spec lowStored).1.trans argSize
  have outputHigh : Memory.effectiveAddress destination 8 + 8 ≤ lowBytes.size := by
    change destination.toNat + 16 ≤ lowBytes.size
    omega
  obtain ⟨contents, highStored⟩ := PauseSymbol.store_word_fits lowBytes destination 8 handle outputHigh
  let finalMemory := {memory with bytes := contents}
  let atHigh := frame lowDone newLoc (store64 8 :: release16 2) [.i64 handle, .i32 destination]
  have highReady : VM.Advances step lowDone atHigh := steps_advance (count := 2) rfl
  let finishBase := frame {lowDone with inst := {lowDone.inst with memory := some finalMemory}} newLoc (release16 2)
  have highStep : step atHigh = .next finishBase :=
    ReceiptSubtraction.step_store_i64 artifact.core callback limits lowDone lowMemory
      destination 8 handle contents (release16 2) rfl highStored
  have sameSize : contents.size = memory.bytes.size := (Memory.store_spec highStored).1.trans lowSize
  have readHigh := ReceiptSubtraction.load_matches_store destination 8 handle outputHigh highStored
  have readLow := ReceiptSubtraction.load_matches_store destination 0 (0#64) outputLow lowStored
  have outputHead : Memory.loadU 64 8 contents destination 0 = .ok 0 := by
    have lowEnough : Memory.effectiveAddress destination 0 + 8 ≤ lowBytes.size := by
      simp [Memory.effectiveAddress]
      omega
    have finalEnough : Memory.effectiveAddress destination 0 + 8 ≤ contents.size := by
      simp [Memory.effectiveAddress]
      omega
    have unchanged : ∀ index, index < 8 →
        contents[Memory.effectiveAddress destination 0 + index]? =
          lowBytes[Memory.effectiveAddress destination 0 + index]? := by
      intro index inside
      apply (Memory.store_spec highStored).2.2
      left
      simp [Memory.effectiveAddress] at inside ⊢
      omega
    rw [ReceiptSubtraction.load_of_equal_bytes lowBytes contents destination 0 lowEnough finalEnough unchanged,
      readLow]
    rfl
  let restore := frame finishBase newLoc [.globalSet 0] [.i32 (scratch + 16)]
  have toRestore : VM.Advances step finishBase restore := steps_advance (count := 3) rfl
  have restoredPointer : scratch + 16 = pointer := by dsimp only [scratch]; bv_decide
  let endState := frame (atGlobal finishBase pointer) newLoc []
  have restoreStep : step restore = .next endState := by
    have written := PauseKeyBuilder.stackPointerWrite artifact.core callback limits finishBase pointer [] []
      decl globalFound mutable typed
    change step (frame finishBase newLoc [.globalSet 0] [.i32 pointer]) = .next endState at written
    simpa only [restore, restoredPointer] using written
  let final := {state with
    «host» := {state.host with objects}
    frame := caller
    callers
    inst := {state.inst with memory := some finalMemory}}
  have returns : step endState = .next final := by
    have ended := VM.end_function_step artifact.core callback limits endState rfl
    simpa [endState, finishBase, lowDone, withObjects, stored, ReceiptSubtraction.frame, allocated, atGlobal,
      entry, recordEntry, saved, step, final, PauseKeyBuilder.restore_globals stackValue] using ended
  have record := lowReady.trans (.next lowStep (highReady.trans (.next highStep .refl)))
  have done := toRestore.trans (.next restoreStep (.next returns .refl))
  have vectorResult := alloc.trans (args.trans (.next writes (toVector.trans atResult)))
  have preserves : ∀ boundary, (pointer - 16).toNat + 16 ≤ boundary → destination.toNat + 16 ≤ boundary →
      PauseKeyBuilder.agreesFrom memory.bytes contents boundary := by
    intro boundary inner outer
    have lowWithin : Memory.effectiveAddress destination 0 + 8 ≤ boundary := by
      change destination.toNat + 0 + 8 ≤ boundary
      omega
    exact PauseKeyBuilder.agreesFrom_trans (PauseKeyBuilder.store_agreesFrom argStored inner)
      (PauseKeyBuilder.agreesFrom_trans (PauseKeyBuilder.store_agreesFrom lowStored lowWithin)
        (PauseKeyBuilder.store_agreesFrom highStored outer))
  exact ⟨contents, sameSize, decoded, outputHead, readHigh, preserves, vectorResult.trans (record.trans done)⟩

theorem loaded_flash_vector_writes_record {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashRecordChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer destination : BitVec 32) (word : Word) (memory : MemoryState)
    (decl : Global) (globalFound : artifact.core.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (stackValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory)
    (scratchFits : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (address : (pointer - 16 + 8).toNat = (pointer - 16).toNat + 8)
    (wireFits : (pointer - 16 + 8).toNat + 8 < 2^32)
    (outputFits : destination.toNat + 16 ≤ memory.bytes.size)
    (symbol : GuestInt256.decode state.host.objects word = .ok (.symbol SupplyFlashSymbol.label))
    (capacity : 2 ≤ limits.locals) (room : state.host.objects.size < 2^31)
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let handle := GuestObjects.reference state.host.objects.size 75
    let objects := state.host.objects.push (.vector [⟨.symbol SupplyFlashSymbol.label, some word⟩])
    ∃ contents,
      contents.size = memory.bytes.size ∧
      GuestInt256.decode objects handle = .ok SupplyFlashSymbol.key ∧
      Memory.loadU 64 8 contents destination 0 = .ok 0 ∧
      Memory.loadU 64 8 contents destination 8 = .ok handle ∧
      (∀ boundary, (pointer - 16).toNat + 16 ≤ boundary → destination.toNat + 16 ≤ boundary →
        PauseKeyBuilder.agreesFrom memory.bytes contents boundary) ∧
      VM.Advances (VM.step artifact.core callback limits) (recordEntry state destination word)
        {state with
          «host» := {state.host with objects}
          frame := caller
          callers
          inst := {state.inst with memory := some {memory with bytes := contents}}} :=
  loaded_singleton_symbol_vector_writes_record artifact checked balance imported memoryVisible ctx nested limits
    state pointer destination word SupplyFlashSymbol.label memory decl globalFound mutable typed stackValue visible
    scratchFits address wireFits outputFits symbol capacity room caller callers saved

end LendingController.SupplyFlashRecord

#audit_soroban_theorem LendingController.SupplyFlashRecord.loaded_flash_vector_writes_record

#audit_soroban_theorem LendingController.SupplyFlashRecord.loaded_singleton_symbol_vector_writes_record
