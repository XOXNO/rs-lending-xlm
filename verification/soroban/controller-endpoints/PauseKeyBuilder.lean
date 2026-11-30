import PauseReader
import PauseSymbol

namespace LendingController.PauseKeyBuilder

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PauseSymbol (takeSteps steps_advance)

private abbrev Word := BitVec 64
private abbrev Value := SorobanLean.Wasm.Value
private abbrev frame := @ReceiptSubtraction.frame
private def i32 (word : BitVec 32) : Instr := .const (.i32 word)
private def i64 (word : Word) : Instr := .const (.i64 word)
private def load64 (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)
private def store64 (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)

def alloc16 (localIndex : Nat) : List Instr :=
  [.globalGet 0, i32 16, .numeric (.bin .i32 .sub), .localTee localIndex, .globalSet 0]

def release16 (localIndex : Nat) : List Instr :=
  [.localGet localIndex, i32 16, .numeric (.bin .i32 .add), .globalSet 0]

private def getFunction (wasm : Module) (index : Nat) : Option Function :=
  wasm.functions[index - wasm.imports.size]?

def functionChecked (wasm : Module) (index : Nat) (ty : FuncType)
    (locals : Array (Nat × ValType)) (instructions : List Instr) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some ty) &&
    (getFunction wasm index).any fun fn => decide (fn.locals = locals) &&
      PauseSymbol.codeMatches 128 instructions fn.body

theorem checked_function {wasm : Module} {index : Nat} {ty : FuncType}
    {locals : Array (Nat × ValType)} {instructions : List Instr}
    (checked : functionChecked wasm index ty locals instructions = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ VM.functionType wasm index = .ok ty ∧
      getFunction wasm index = some fn ∧ fn.locals = locals ∧ fn.body = instructions := by
  obtain ⟨abi, code⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm index = .ok ty := by
    cases actual : VM.functionType wasm index <;> simp_all [Except.toOption]
  cases found : getFunction wasm index with
  | none => simp [found] at code
  | some fn =>
    have accepted : (decide (fn.locals = locals) &&
        PauseSymbol.codeMatches 128 instructions fn.body) = true := by simpa [found] using code
    obtain ⟨loc, body⟩ := Bool.and_eq_true_iff.mp accepted
    exact ⟨fn, defined, signature, rfl, of_decide_eq_true loc, PauseSymbol.code_matches body⟩

private def forwardSymbol : List Instr :=
  [.localGet 0, .localGet 3, load64 8, store64 8, i64 0]

private def consumeRecord : List Instr :=
  [.localGet 0, .localGet 3, .memory (.load .i32 4 false 2 0),
    .ite (some .i64) [i64 1] forwardSymbol, store64 0] ++ release16 3

private def copyBody : List Instr :=
  alloc16 3 ++ [.localGet 3, .localGet 1, .localGet 2, .call 447] ++ consumeRecord

def copyType : FuncType := ⟨#[.i32, .i32, .i32], none⟩

private def moveToVector : List Instr :=
  [.localGet 0, .localGet 0, load64 8, store64 0, .localGet 0, i32 1, .call 95]

private def setupCopy : List Instr := [.localGet 0, i32 22016, i32 6, .call 332]

private def checkFlag : List Instr :=
  [.localGet 0, load64 0, i64 1, .numeric (.rel .i64 .eq), .ite none [.unreachable] []]

private def afterCopy : List Instr := checkFlag ++ moveToVector ++ release16 0

private def builderBody : List Instr := alloc16 0 ++ setupCopy ++ afterCopy

private def builderType : FuncType := ⟨#[], some .i64⟩

private def pushU32 (localIndex : Nat) : List Instr :=
  [.localGet localIndex, .numeric (.extendI32 false), i64 32, .numeric (.bin .i64 .shl),
    i64 4, .numeric (.bin .i64 .or)]

private def vectorBody : List Instr := pushU32 0 ++ pushU32 1 ++ [.call 39]
private def vectorType : FuncType := ⟨#[.i32, .i32], some .i64⟩

def controllerPauseKeyBuilderChecked (wasm : Module) : Bool :=
  PauseSymbol.controllerPauseSymbolChecked wasm &&
  functionChecked wasm 332 copyType #[(1, .i32)] copyBody &&
  functionChecked wasm 448 builderType #[(1, .i32), (1, .i64)] builderBody &&
  functionChecked wasm 95 vectorType #[] vectorBody

theorem checked_copy {wasm : Module}
    (checked : controllerPauseKeyBuilderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 332 ∧ VM.functionType wasm 332 = .ok copyType ∧
      getFunction wasm 332 = some fn ∧ fn.locals = #[(1, .i32)] ∧ fn.body = copyBody := by
  simp only [controllerPauseKeyBuilderChecked, Bool.and_eq_true] at checked
  exact checked_function checked.1.1.2

private theorem checked_encoder {wasm : Module}
    (checked : controllerPauseKeyBuilderChecked wasm = true) :
    PauseSymbol.controllerPauseSymbolChecked wasm = true := by
  simp only [controllerPauseKeyBuilderChecked, Bool.and_eq_true] at checked
  exact checked.1.1.1

def atGlobal (state : VM.State σ) (pointer : BitVec 32) : VM.State σ :=
  {state with inst := {state.inst with globals := state.inst.globals.setIfInBounds 0 (.i32 pointer)}}

theorem stackPointerWrite (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (pointer : BitVec 32) (rest : List Instr) (tail : List Value)
    (decl : Global) (found : wasm.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) :
    VM.step wasm callback limits (frame state state.frame.locals (.globalSet 0 :: rest) (.i32 pointer :: tail)) =
      .next (frame (atGlobal state pointer) state.frame.locals rest tail) := by
  have written := VM.global_set_step wasm callback limits
    (frame state state.frame.locals [] (.i32 pointer :: tail)) rest 0
  have compatible : decl.init.type = (SorobanLean.Wasm.Value.i32 pointer).type := typed
  simpa only [ReceiptSubtraction.frame, atGlobal, found, mutable, ite_true,
    ite_eq_left compatible] using written

theorem alloc_stack (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (localIndex : Nat) (pointer oldLocal : BitVec 32) (rest : List Instr)
    (decl : Global) (found : wasm.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (read : state.inst.globals[0]? = some (.i32 pointer))
    (slot : state.frame.locals[localIndex]? = some (.i32 oldLocal)) :
    VM.Advances (VM.step wasm callback limits)
      (frame state state.frame.locals (alloc16 localIndex ++ rest))
      (frame (atGlobal state (pointer - 16))
        (state.frame.locals.setIfInBounds localIndex (.i32 (pointer - 16))) rest) := by
  let step := VM.step wasm callback limits
  let code := (alloc16 localIndex ++ rest).drop 1
  let before := frame state state.frame.locals (alloc16 localIndex ++ rest) []
  let readGlobal := frame state state.frame.locals code [.i32 pointer]
  let tee := frame state state.frame.locals (.localTee localIndex :: .globalSet 0 :: rest) [.i32 (pointer - 16)]
  let updated := state.frame.locals.setIfInBounds localIndex (.i32 (pointer - 16))
  let writeGlobal := frame state updated (.globalSet 0 :: rest) [.i32 (pointer - 16)]
  have readStep : step before = .next readGlobal := by
    have readNow := VM.global_get_step wasm callback limits (frame state state.frame.locals [] []) code 0
    simpa [before, readGlobal, step, ReceiptSubtraction.frame, read, code, alloc16] using readNow
  have subtract : VM.Advances step readGlobal tee := steps_advance (count := 2) rfl
  have teeStep : step tee = .next writeGlobal := by
    have teeNow := VM.local_write_step wasm callback limits
      (frame state state.frame.locals [] [.i32 (pointer - 16)]) (.globalSet 0 :: rest) localIndex true
    simpa [tee, writeGlobal, step, updated, ReceiptSubtraction.frame, slot,
      SorobanLean.Wasm.Value.type] using teeNow
  have writeStep := stackPointerWrite wasm callback limits
    (frame state updated [] []) (pointer - 16) rest [] decl found mutable typed
  exact .next readStep (subtract.trans (.next teeStep (.next writeStep .refl)))

private theorem flag32_after_writes (before middle after : Memory.LinearMemory) (pointer : BitVec 32) {symbol : Word}
    (bounds : pointer.toNat + 16 ≤ before.size)
    (low : Memory.store before pointer 0 8 (0#64) = .ok middle)
    (high : Memory.store middle pointer 8 8 symbol = .ok after) :
    Memory.loadU 32 4 after pointer 0 = .ok 0 := by
  obtain ⟨midSize, zeros, _⟩ := Memory.store_spec low
  obtain ⟨afterSize, _, unchanged⟩ := Memory.store_spec high
  let start := Memory.effectiveAddress pointer 0
  have startValue : start = pointer.toNat := by simp [start, Memory.effectiveAddress]
  have safe : start + 4 ≤ after.size := by omega
  have sub : Memory.readBytes after start 4 = List.replicate 4 0 := by
    apply List.ext_getElem?
    intro i
    by_cases inSlice : i < 4
    · rw [Memory.readBytes_get safe inSlice]
      have outside : start + i < Memory.effectiveAddress pointer 8 := by
        dsimp [Memory.effectiveAddress] at *
        omega
      rw [unchanged _ (.inl outside), zeros _ (by omega)]
      rw [List.getElem?_replicate, ite_eq_left inSlice]
      simp only [BitVec.toNat_zero, Nat.zero_div]
      rfl
    · have leftLength : (Memory.readBytes after start 4).length ≤ i := by
        rw [Memory.readBytes_length safe]
        omega
      have rightLength : (List.replicate 4 (0 : Memory.Byte)).length ≤ i := by
        simp
        omega
      rw [List.getElem?_eq_none leftLength, List.getElem?_eq_none rightLength]
  change (Memory.load after pointer 0 4).map (BitVec.setWidth 32) = .ok 0
  unfold Memory.load
  rw [ite_eq_left safe, sub]
  rfl

theorem restore_globals {globals : Array Value} {pointer scratch : BitVec 32}
    (old : globals[0]? = some (.i32 pointer)) :
    (globals.setIfInBounds 0 (.i32 scratch)).setIfInBounds 0 (.i32 pointer) = globals := by
  rw [Array.setIfInBounds_setIfInBounds]
  apply Array.ext_getElem?
  intro index
  by_cases equal : 0 = index
  · subst index
    rw [old, Array.getElem?_setIfInBounds_self_of_lt]
    exact Array.getElem?_eq_some_iff.mp old |>.1
  · rw [Array.getElem?_setIfInBounds_ne equal]

/-- Bytes at or beyond the boundary agree with the original Wasm memory. -/
def agreesFrom (before after : Memory.LinearMemory) (boundary : Nat) : Prop :=
  ∀ index, boundary ≤ index → after[index]? = before[index]?

theorem store_agreesFrom {before after : Memory.LinearMemory} {pointer offset : BitVec 32}
    {width : Nat} {value : BitVec bits} {boundary : Nat}
    (store : Memory.store before pointer offset width value = .ok after)
    (below : Memory.effectiveAddress pointer offset + width ≤ boundary) :
    agreesFrom before after boundary := by
  intro index beyond
  exact (Memory.store_spec store).2.2 index (.inr (Nat.le_trans below beyond))

theorem agreesFrom_trans {a b c : Memory.LinearMemory} {boundary : Nat}
    (ab : agreesFrom a b boundary) (bc : agreesFrom b c boundary) :
    agreesFrom a c boundary :=
  fun index beyond => (bc index beyond).trans (ab index beyond)

private def copyAfterChoice : List Instr := store64 0 :: release16 3

private def copyLocals (destination address length scratch : BitVec 32) : Array Value :=
  #[.i32 destination, .i32 address, .i32 length, .i32 scratch]

def symbolCopyEntry (state : VM.State σ) (destination address length : BitVec 32) : VM.State σ :=
  {state with frame := {result := none, locals := copyLocals destination address length 0, code := copyBody}}

def encoderEntry (state : VM.State σ) (destination address length : BitVec 32) : VM.State σ :=
  {state with frame := {
    result := none
    locals := #[.i32 destination, .i32 address, .i32 length, .i32 0, .i32 0, .i32 0, .i64 0]
    code := PauseSymbol.symbolBody}}

/-- The checked forwarding wrapper invokes f447, copies its successful
    result record, restores the guest stack pointer and returns. The f447
    execution and object allocation are supplied by the caller. -/
theorem loaded_symbol_copies_record {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol) (checked : controllerPauseKeyBuilderChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (pointer destination address length : BitVec 32) (symbol : Word) (updated : σ) (memory : MemoryState)
    (decl : Global) (globalFound : artifact.core.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (stackValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory)
    (innerFits : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (outputFits : destination.toNat + 16 ≤ memory.bytes.size)
    (capacity : 7 ≤ limits.locals) (caller : VM.Frame) (callers : List VM.Frame)
    (saved : state.callers = caller :: callers)
    (encode :
      ∀ base : VM.State σ, ∀ savedFrame : VM.Frame,
      base.callers = savedFrame :: state.callers →
      base.inst.memory = some memory →
      base.host = state.host →
      ∃ low scratchBytes,
        Memory.store memory.bytes (pointer - 16) 0 8 (0#64) = .ok low ∧
        Memory.store low (pointer - 16) 8 8 symbol = .ok scratchBytes ∧
        VM.Advances (VM.step artifact.core callback limits)
          (encoderEntry base (pointer - 16) address length)
          {base with
            frame := savedFrame
            callers := state.callers
            «host» := updated
            inst := {base.inst with memory := some {memory with bytes := scratchBytes}}}) :
    ∃ scratchBytes copiedBytes finalBytes,
      Memory.store scratchBytes destination 8 8 symbol = .ok copiedBytes ∧
      Memory.store copiedBytes destination 0 8 (0#64) = .ok finalBytes ∧
      finalBytes.size = memory.bytes.size ∧
      (∀ boundary, (pointer - 16).toNat + 16 ≤ boundary → destination.toNat + 16 ≤ boundary →
        agreesFrom memory.bytes finalBytes boundary) ∧
      VM.Advances (VM.step artifact.core callback limits) (symbolCopyEntry state destination address length)
        {state with frame := caller, callers, «host» := updated, inst := {state.inst with memory := some {memory with bytes := finalBytes}}} := by
  let step := VM.step artifact.core callback limits
  let scratch := pointer - 16
  let entry := symbolCopyEntry state destination address length
  let afterAlloc := atGlobal entry scratch
  let setup := [.localGet 3, .localGet 1, .localGet 2, .call 447] ++ consumeRecord
  let loc := copyLocals destination address length scratch
  let atSetUp := frame afterAlloc loc setup []
  have allocate : VM.Advances step entry atSetUp :=
    alloc_stack artifact.core callback limits entry 3 pointer 0 setup decl globalFound mutable typed stackValue rfl
  let atCall := frame afterAlloc loc (.call 447 :: consumeRecord) [.i32 length, .i32 address, .i32 scratch]
  have advancesToCall : VM.Advances step atSetUp atCall := steps_advance (count := 3) rfl
  let returnedTo : VM.Frame := (frame afterAlloc loc consumeRecord []).frame
  let enteredBase := {afterAlloc with callers := returnedTo :: state.callers}
  let entered := encoderEntry enteredBase scratch address length
  obtain ⟨encoder, defined, hasType, existsEncoder, encoderLocals, encoderBody⟩ :=
    PauseSymbol.checked_symbol_body (checked_encoder checked)
  have enters : step atCall = .next entered := by
    have call := VM.call_defined_step artifact.core callback limits atCall consumeRecord
      447 copyType encoder defined existsEncoder hasType
    have room : ¬ limits.locals < 7 := Nat.not_lt.mpr capacity
    simp [atCall, afterAlloc, loc, returnedTo, enteredBase, entered, step, copyType,
      copyLocals, encoderEntry, ReceiptSubtraction.frame, encoderLocals, encoderBody,
      SorobanLean.Wasm.Value.type, room, atGlobal, entry, symbolCopyEntry, ValType.zero] at call ⊢
    exact call
  obtain ⟨low, scratchBytes, lowWrite, highWrite, encoded⟩ :=
    encode enteredBase returnedTo rfl visible rfl
  have scratchSize : scratchBytes.size = memory.bytes.size :=
    (Memory.store_spec highWrite).1.trans (Memory.store_spec lowWrite).1
  let scratchMemory := {memory with bytes := scratchBytes}
  let atConsume := {afterAlloc with frame := returnedTo, «host» := updated, inst := {afterAlloc.inst with memory := some scratchMemory}}
  have atRecord : VM.Advances step atCall atConsume := .next enters encoded
  have flag32 := flag32_after_writes memory.bytes low scratchBytes scratch innerFits lowWrite highWrite
  have copiedFits : Memory.effectiveAddress destination 8 + 8 ≤ scratchBytes.size := by
    change destination.toNat + 16 ≤ scratchBytes.size
    omega
  have symbolFits : Memory.effectiveAddress scratch 8 + 8 ≤ low.size := by
    have lowSize : low.size = memory.bytes.size := (Memory.store_spec lowWrite).1
    have enough : scratch.toNat + 16 ≤ memory.bytes.size := innerFits
    change scratch.toNat + 16 ≤ low.size
    omega
  have symbolRead := ReceiptSubtraction.load_matches_store scratch 8
    symbol symbolFits highWrite
  let branch := .ite (some .i64) [i64 1] forwardSymbol :: copyAfterChoice
  let atFlag := frame atConsume loc (.memory (.load .i32 4 false 2 0) :: branch) [.i32 scratch, .i32 destination]
  let atBranch := frame atConsume loc branch [.i32 0, .i32 destination]
  have pushFlags : VM.Advances step atConsume atFlag := steps_advance (count := 2) rfl
  have loadedFlag : step atFlag = .next atBranch :=
    ReceiptSubtraction.step_load_i32 artifact.core callback limits (frame atConsume loc []) scratchMemory
      scratch 0 4 2 0 [.i32 destination] branch (by decide) rfl flag32
  let chosen := {atConsume with frame := {atConsume.frame with
    code := forwardSymbol
    stack := [.i32 destination]
    labels := [⟨.block, some .i64, [.i32 destination], copyAfterChoice⟩]}}
  let readSymbol := frame chosen loc [load64 8, store64 8, i64 0]
    [.i32 scratch, .i32 destination, .i32 destination]
  have select : VM.Advances step atBranch readSymbol := steps_advance (count := 3) rfl
  let atStore := frame chosen loc [store64 8, i64 0]
    [.i64 symbol, .i32 destination, .i32 destination]
  have loadedSymbol : step readSymbol = .next atStore :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame chosen loc []) scratchMemory
      scratch 8 symbol [.i32 destination, .i32 destination] [store64 8, i64 0] rfl symbolRead
  obtain ⟨copiedBytes, copied⟩ := PauseSymbol.store_word_fits scratchBytes destination 8
    symbol copiedFits
  have copySize : copiedBytes.size = memory.bytes.size := (Memory.store_spec copied).1.trans scratchSize
  let copiedMemory := {memory with bytes := copiedBytes}
  let atSuccess := frame {chosen with inst := {chosen.inst with memory := some copiedMemory}}
    loc [i64 0] [.i32 destination]
  have forwarded : step atStore = .next atSuccess :=
    ReceiptSubtraction.step_store_i64_with_tail artifact.core callback limits (frame chosen loc [])
      scratchMemory destination 8 symbol copiedBytes [.i32 destination] [i64 0] rfl copied
  let storeFlag := frame {atConsume with inst := {atConsume.inst with memory := some copiedMemory}}
    loc copyAfterChoice [.i64 0, .i32 destination]
  have reachesStoreFlag : VM.Advances step atSuccess storeFlag := by
    have exactEnd : step (frame atSuccess loc [] [.i64 0, .i32 destination]) = .next storeFlag := by
      have ending := VM.end_label_step artifact.core callback limits
        (frame atSuccess loc [] [.i64 0, .i32 destination])
        ⟨.block, some .i64, [.i32 destination], copyAfterChoice⟩ [] rfl
      simpa [step, storeFlag, atSuccess, ReceiptSubtraction.frame, chosen, SorobanLean.Wasm.Value.type,
        atConsume, returnedTo, afterAlloc, atGlobal, entry, symbolCopyEntry] using ending
    exact .next rfl (.next exactEnd .refl)
  have flagFits : Memory.effectiveAddress destination 0 + 8 ≤ copiedBytes.size := by
    change destination.toNat + 8 ≤ copiedBytes.size
    omega
  obtain ⟨finalBytes, storedFlag⟩ := PauseSymbol.store_word_fits copiedBytes destination 0 0 flagFits
  let finalMemory := {memory with bytes := finalBytes}
  let atRelease := frame {storeFlag with inst := {storeFlag.inst with memory := some finalMemory}}
    loc (release16 3) []
  have storesFlag : step storeFlag = .next atRelease :=
    ReceiptSubtraction.step_store_i64 artifact.core callback limits storeFlag copiedMemory
      destination 0 0 finalBytes (release16 3) rfl storedFlag
  let atRestore := frame atRelease loc [.globalSet 0] [.i32 (scratch + 16)]
  have compute : VM.Advances step atRelease atRestore := steps_advance (count := 3) rfl
  have restoredPointer : scratch + 16 = pointer := by dsimp only [scratch]; bv_decide
  have writeStack : step atRestore = .next (frame (atGlobal atRelease pointer) loc []) := by
    have writes := stackPointerWrite artifact.core callback limits atRelease pointer [] [] decl globalFound mutable typed
    change step (frame atRelease loc [.globalSet 0] [.i32 pointer]) =
      .next (frame (atGlobal atRelease pointer) loc []) at writes
    simpa only [atRestore, restoredPointer] using writes
  let final := {state with frame := caller, callers, «host» := updated, inst := {state.inst with memory := some finalMemory}}
  have returns : step (frame (atGlobal atRelease pointer) loc []) = .next final := by
    have ending := VM.end_function_step artifact.core callback limits
      (frame (atGlobal atRelease pointer) loc []) rfl
    simpa [ReceiptSubtraction.frame, atGlobal, atRelease, storeFlag, atConsume, afterAlloc, entry,
      symbolCopyEntry, returnedTo, saved, step, final, restore_globals stackValue] using ending
  have preserves : ∀ boundary, (pointer - 16).toNat + 16 ≤ boundary →
      destination.toNat + 16 ≤ boundary → agreesFrom memory.bytes finalBytes boundary := by
    intro boundary inner outer
    have innerLow : Memory.effectiveAddress scratch 0 + 8 ≤ boundary := by
      change (pointer - 16).toNat + 0 + 8 ≤ boundary
      omega
    have outputLow : Memory.effectiveAddress destination 0 + 8 ≤ boundary := by
      change destination.toNat + 0 + 8 ≤ boundary
      omega
    exact agreesFrom_trans (store_agreesFrom lowWrite innerLow)
      (agreesFrom_trans (store_agreesFrom highWrite inner)
        (agreesFrom_trans (store_agreesFrom copied outer) (store_agreesFrom storedFlag outputLow)))
  refine ⟨scratchBytes, copiedBytes, finalBytes, copied, storedFlag,
    (Memory.store_spec storedFlag).1.trans copySize, preserves, ?_⟩
  exact ((allocate.trans advancesToCall).trans atRecord).trans
    (pushFlags.trans (.next loadedFlag (select.trans (.next loadedSymbol
      (.next forwarded (reachesStoreFlag.trans (.next storesFlag
        (compute.trans (.next writeStack (.next returns .refl))))))))))


/-- Instantiated function 332 entry for the pause literal and output record. -/
def copyEntryState (state : VM.State σ) (destination : BitVec 32) : VM.State σ :=
  symbolCopyEntry state destination 22016 6

/-- The checked forwarding wrapper copies the canonical Paused symbol. -/
theorem loaded_pause_symbol_copies_record {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol) (checked : controllerPauseKeyBuilderChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (pointer destination : BitVec 32) (memory : MemoryState)
    (decl : Global) (globalFound : artifact.core.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (stackValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory) (read : PauseSymbol.PauseBytes memory)
    (innerFits : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (outputFits : destination.toNat + 16 ≤ memory.bytes.size)
    (capacity : 7 ≤ limits.locals) (caller : VM.Frame) (callers : List VM.Frame)
    (saved : state.callers = caller :: callers) :
    ∃ scratchBytes copiedBytes finalBytes,
      Memory.store scratchBytes destination 8 8 PauseKeyVector.pausedSymbolWire = .ok copiedBytes ∧
      Memory.store copiedBytes destination 0 8 (0#64) = .ok finalBytes ∧
      finalBytes.size = memory.bytes.size ∧
      (∀ boundary, (pointer - 16).toNat + 16 ≤ boundary → destination.toNat + 16 ≤ boundary →
        agreesFrom memory.bytes finalBytes boundary) ∧
      VM.Advances (VM.step artifact.core callback limits) (copyEntryState state destination)
        {state with frame := caller, callers, inst := {state.inst with memory := some {memory with bytes := finalBytes}}} := by
  apply loaded_symbol_copies_record artifact checked callback limits state pointer destination 22016 6
    PauseKeyVector.pausedSymbolWire state.host memory decl globalFound mutable typed stackValue visible
    innerFits outputFits capacity caller callers saved
  intro base savedFrame savedEncoder memoryAt hostAt
  have encoded := PauseSymbol.loaded_pause_symbol_writes_record artifact (checked_encoder checked) callback limits
      base (pointer - 16) memory savedFrame state.callers savedEncoder memoryAt read innerFits
  rw [← hostAt]
  exact encoded

theorem copied_record_reads (scratch written finished : Memory.LinearMemory) {symbol : Word}
    (pointer : BitVec 32) (bounds : pointer.toNat + 16 ≤ scratch.size)
    (high : Memory.store scratch pointer 8 8 symbol = .ok written)
    (low : Memory.store written pointer 0 8 (0#64) = .ok finished) :
    Memory.loadU 64 8 finished pointer 0 = .ok 0 ∧
      Memory.loadU 64 8 finished pointer 8 = .ok symbol := by
  obtain ⟨writtenSize, _, _⟩ := Memory.store_spec high
  obtain ⟨finishedSize, _, outside⟩ := Memory.store_spec low
  have enoughLow : Memory.effectiveAddress pointer 0 + 8 ≤ written.size := by
    simp [Memory.effectiveAddress]
    omega
  have enoughHigh : Memory.effectiveAddress pointer 8 + 8 ≤ scratch.size := by
    change pointer.toNat + 16 ≤ scratch.size
    exact bounds
  constructor
  · exact ReceiptSubtraction.load_matches_store pointer 0 0 enoughLow low
  · have writeRead := ReceiptSubtraction.load_matches_store pointer 8 _ enoughHigh high
    have start : Memory.effectiveAddress pointer 8 = pointer.toNat + 8 := rfl
    have front : Memory.effectiveAddress pointer 8 + 8 ≤ written.size := by omega
    have rear : Memory.effectiveAddress pointer 8 + 8 ≤ finished.size := by omega
    rw [ReceiptSubtraction.load_of_equal_bytes written finished pointer 8 front rear, writeRead]
    intro index inside
    apply outside
    right
    have zero : Memory.effectiveAddress pointer 0 = pointer.toNat := by simp [Memory.effectiveAddress]
    omega

theorem reads_single_word (memory : MemoryState) (pointer : BitVec 32) (word : Word)
    (underflow : pointer.toNat + 8 < 2^32) (bounds : pointer.toNat + 8 ≤ memory.bytes.size)
    (read : Memory.loadU 64 8 memory.bytes pointer 0 = .ok word) :
    GuestValueMemory.readWords (some memory) pointer.toNat 1 = .ok [word] := by
  have address : Memory.effectiveAddress pointer 0 = pointer.toNat := by simp [Memory.effectiveAddress]
  simp only [Memory.loadU, Memory.load, address, ite_eq_left bounds, Except.map] at read
  unfold GuestValueMemory.readWords GuestValueMemory.checkRange
  have roof : ¬ 2^32 ≤ pointer.toNat + 8 * 1 := by omega
  have storage : ¬ memory.bytes.size < pointer.toNat + 8 * 1 := by omega
  simp only [roof, storage, ite_false]
  change Except.ok [BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes memory.bytes pointer.toNat 8))] = _
  congr 1
  simpa using congrArg (fun value : Word => [value]) (Except.ok.inj read)

theorem checked_builder {wasm : Module}
    (checked : controllerPauseKeyBuilderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 448 ∧ VM.functionType wasm 448 = .ok builderType ∧
      getFunction wasm 448 = some fn ∧ fn.locals = #[(1, .i32), (1, .i64)] ∧ fn.body = builderBody := by
  simp only [controllerPauseKeyBuilderChecked, Bool.and_eq_true] at checked
  exact checked_function checked.1.2

private theorem checked_vector {wasm : Module}
    (checked : controllerPauseKeyBuilderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 95 ∧ VM.functionType wasm 95 = .ok vectorType ∧
      getFunction wasm 95 = some fn ∧ fn.locals = #[] ∧ fn.body = vectorBody := by
  exact checked_function (Bool.and_eq_true_iff.mp checked).2

private theorem vector_helper_returns_key {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerPauseKeyBuilderChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (start : BitVec 32)
    (room : state.host.objects.size < 2^31)
    (words : GuestValueMemory.readWords state.inst.memory start.toNat 1 = .ok [PauseKeyVector.pausedSymbolWire])
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ handle objects,
      objects = state.host.objects.push (.vector [⟨.symbol "Paused".toUTF8, some PauseKeyVector.pausedSymbolWire⟩]) ∧
      GuestInt256.decode objects handle = .ok PauseStorage.key ∧
      VM.Advances (VM.step artifact.core callback limits)
        {state with frame := {result := some .i64, locals := #[.i32 start, .i32 1], code := vectorBody}}
        {state with
          «host» := {state.host with objects}
          frame := {caller with stack := .i64 handle :: caller.stack}
          callers} := by
  intro callback
  let root := {state with frame := {result := some .i64, locals := #[.i32 start, .i32 1], code := vectorBody}}
  let args : Array Value := #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 1)]
  let vectorImport := PauseKeyVector.vectorImport 1
  have routed : callback vectorImport args state.inst.memory state.host =
      GuestLedger.invoke ctx vectorImport args state.inst.memory state.host :=
    LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested vectorImport args
      state.inst.memory state.host memoryVisible rfl rfl (.inl (by decide)) rfl
      (by cases state.host.signedAuthorization <;> rfl)
  obtain ⟨reply, decoded⟩ := PauseKeyVector.pause_key_vector_from_memory ctx state.host
    state.inst.memory start 1 room words
  let handle := GuestObjects.reference state.host.objects.size 75
  let objects := state.host.objects.push (.vector [⟨.symbol "Paused".toUTF8, some PauseKeyVector.pausedSymbolWire⟩])
  let next := {state.host with objects}
  let before := root
  have observed : callback vectorImport args state.inst.memory state.host =
      ⟨.ok (some (.i64 handle)), state.inst.memory, next⟩ :=
    routed.trans reply
  obtain ⟨rest, shape, advanced⟩ :=
    BalanceRequest.loaded_vector_reply artifact balance imported callback limits before next start 1 handle observed
  obtain ⟨fn, defined, _, found, _, body⟩ := checked_vector checked
  change (if 95 < artifact.core.imports.size then none else
      (getFunction artifact.core 95).map (·.body)) = some (vectorBody ++ rest) at shape
  have actual : fn.body = vectorBody ++ rest := by
    rw [ite_eq_right (Nat.not_lt.mpr defined), found, Option.map_some] at shape
    exact Option.some.inj shape
  rw [body] at actual
  have restEmpty : rest = [] := by
    have length := congrArg List.length actual
    simp only [List.length_append] at length
    exact List.length_eq_zero_iff.mp (by omega)
  subst rest
  refine ⟨handle, objects, rfl, decoded, ?_⟩
  let after := frame {before with «host» := next} #[.i32 start, .i32 1] [] [.i64 handle]
  have prepared : VM.Advances (VM.step artifact.core callback limits) before after := advanced
  refine prepared.trans (.next ?_ .refl)
  have ended := VM.end_function_step artifact.core callback limits after rfl
  simp [after, ReceiptSubtraction.frame, before, root, saved, SorobanLean.Wasm.Value.type] at ended ⊢
  exact ended


/-- Instantiated f448 entry. It returns the i64 handle that f427 reads. -/
def builderEntryState (state : VM.State σ) : VM.State σ :=
  {state with frame := {result := some .i64, locals := #[.i32 0, .i64 0], code := builderBody}}

/-- Starting at the actual f448 builder, compute the canonical Paused key
    from the literal through f332, f447, and f95. The linked Host changes
    only the object table. The guest stack global is restored on return. -/
theorem loaded_pause_key_builder_returns {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerPauseKeyBuilderChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (memory : MemoryState)
    (decl : Global) (globalFound : artifact.core.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (stackValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory) (read : PauseSymbol.PauseBytes memory)
    (scratchFits : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (innerFits : (pointer - 16 - 16).toNat + 16 ≤ memory.bytes.size)
    (wireFits : (pointer - 16).toNat + 8 < 2^32)
    (capacity : 7 ≤ limits.locals) (room : state.host.objects.size < 2^31)
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ handle objects contents,
      objects = state.host.objects.push (.vector [⟨.symbol "Paused".toUTF8, some PauseKeyVector.pausedSymbolWire⟩]) ∧
      GuestInt256.decode objects handle = .ok PauseStorage.key ∧ contents.size = memory.bytes.size ∧
      (∀ boundary, (pointer - 16 - 16).toNat + 16 ≤ boundary → (pointer - 16).toNat + 16 ≤ boundary →
        agreesFrom memory.bytes contents boundary) ∧
      VM.Advances (VM.step artifact.core callback limits) (builderEntryState state)
        {state with
          «host» := {state.host with objects}
          frame := {caller with stack := .i64 handle :: caller.stack}
          callers
          inst := {state.inst with memory := some {memory with bytes := contents}}} := by
  intro callback
  let step := VM.step artifact.core callback limits
  let scratch := pointer - 16
  let entry := builderEntryState state
  let loc : Array Value := #[.i32 scratch, .i64 0]
  let allocated := atGlobal entry scratch
  let setup := frame allocated loc (setupCopy ++ afterCopy)
  have alloc : VM.Advances step entry setup :=
    alloc_stack artifact.core callback limits entry 0 pointer 0 (setupCopy ++ afterCopy)
      decl globalFound mutable typed stackValue rfl
  let prepare := frame allocated loc (.call 332 :: afterCopy) [.i32 6, .i32 22016, .i32 scratch]
  have toCopy : VM.Advances step setup prepare := steps_advance (count := 3) rfl
  let savedCopy := (frame allocated loc afterCopy).frame
  let copyBase := {allocated with callers := savedCopy :: state.callers}
  let copy := copyEntryState copyBase scratch
  obtain ⟨copier, defined, sig, found, layout, code⟩ := checked_copy checked
  have entersCopy : step prepare = .next copy := by
    have calls := VM.call_defined_step artifact.core callback limits prepare afterCopy
      332 copyType copier defined found sig
    have enough : ¬ limits.locals < 4 := by omega
    simp [step, prepare, copy, copyBase, savedCopy, ReceiptSubtraction.frame, copyType, layout, code,
      copyEntryState, symbolCopyEntry, copyLocals, ValType.zero, SorobanLean.Wasm.Value.type, enough, allocated, atGlobal,
      entry, builderEntryState] at calls ⊢
    exact calls
  have globalExists : 0 < state.inst.globals.size := (Array.getElem?_eq_some_iff.mp stackValue).1
  have scratchPointer : copyBase.inst.globals[0]? = some (.i32 scratch) :=
    Array.getElem?_setIfInBounds_self_of_lt globalExists
  obtain ⟨beforeRecord, highWritten, recordBytes, highWrite, lowWrite, recordSize, copyPreserves, copiedTrace⟩ :=
    loaded_pause_symbol_copies_record artifact checked callback limits copyBase scratch scratch memory
      decl globalFound mutable typed scratchPointer visible read innerFits scratchFits capacity savedCopy state.callers rfl
  have beforeSize : beforeRecord.size = memory.bytes.size := by
    have highSize := (Memory.store_spec highWrite).1
    have lowSize := (Memory.store_spec lowWrite).1
    omega
  have recordFits : scratch.toNat + 16 ≤ beforeRecord.size := by
    have enough : scratch.toNat + 16 ≤ memory.bytes.size := scratchFits
    omega
  obtain ⟨flagRead, symbolRead⟩ := copied_record_reads beforeRecord highWritten recordBytes scratch
    recordFits highWrite lowWrite
  let recordMemory := {memory with bytes := recordBytes}
  let returned := {allocated with frame := savedCopy, inst := {allocated.inst with memory := some recordMemory}}
  have completesCopy : VM.Advances step prepare returned := .next entersCopy copiedTrace
  let afterFlagRead := [i64 1, .numeric (.rel .i64 .eq), .ite none [.unreachable] []] ++
    moveToVector ++ release16 0
  let beforeFlag := frame returned loc (load64 0 :: afterFlagRead) [.i32 scratch]
  have toFlag : VM.Advances step returned beforeFlag := .next rfl .refl
  let afterFlag := frame returned loc afterFlagRead [.i64 0]
  have readsFlag : step beforeFlag = .next afterFlag :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame returned loc []) recordMemory
      scratch 0 0 [] afterFlagRead rfl flagRead
  let vectorOperands := [.localGet 0, i32 1, .call 95] ++ release16 0
  let afterSymbolRead := store64 0 :: vectorOperands
  let beforeSymbol := frame returned loc (load64 8 :: afterSymbolRead) [.i32 scratch, .i32 scratch]
  have goodFlag : VM.Advances step afterFlag beforeSymbol := steps_advance (count := 6) rfl
  let afterSymbol := frame returned loc afterSymbolRead [.i64 PauseKeyVector.pausedSymbolWire, .i32 scratch]
  have readsSymbol : step beforeSymbol = .next afterSymbol :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame returned loc []) recordMemory
      scratch 8 PauseKeyVector.pausedSymbolWire [.i32 scratch] afterSymbolRead rfl symbolRead
  have readArgFits : Memory.effectiveAddress scratch 0 + 8 ≤ recordBytes.size := by
    have enough : scratch.toNat + 16 ≤ memory.bytes.size := scratchFits
    simp [Memory.effectiveAddress]
    omega
  obtain ⟨contents, written⟩ := PauseSymbol.store_word_fits recordBytes scratch 0
    PauseKeyVector.pausedSymbolWire readArgFits
  let storedMemory := {memory with bytes := contents}
  let prepared := frame {returned with inst := {returned.inst with memory := some storedMemory}} loc vectorOperands
  have stores : step afterSymbol = .next prepared :=
    ReceiptSubtraction.step_store_i64 artifact.core callback limits (frame returned loc []) recordMemory
      scratch 0 PauseKeyVector.pausedSymbolWire contents vectorOperands rfl written
  have contentsSize : contents.size = memory.bytes.size := (Memory.store_spec written).1.trans recordSize
  have inMemory : scratch.toNat + 8 ≤ storedMemory.bytes.size := by
    have enough : scratch.toNat + 16 ≤ memory.bytes.size := scratchFits
    change scratch.toNat + 8 ≤ contents.size
    omega
  have wordRead := ReceiptSubtraction.load_matches_store scratch 0 _ readArgFits written
  have argsRead := reads_single_word storedMemory scratch PauseKeyVector.pausedSymbolWire wireFits inMemory wordRead
  let atVector := frame prepared loc (.call 95 :: release16 0) [.i32 1, .i32 scratch]
  have toVector : VM.Advances step prepared atVector := steps_advance (count := 2) rfl
  let savedVector := (frame prepared loc (release16 0)).frame
  let vectorBase := {prepared with callers := savedVector :: state.callers}
  let vector := {vectorBase with frame := {result := some .i64, locals := #[.i32 scratch, .i32 1], code := vectorBody}}
  obtain ⟨builder, available, vectorSig, vectorFound, vectorLocals, vectorCode⟩ := checked_vector checked
  have entersVector : step atVector = .next vector := by
    have calls := VM.call_defined_step artifact.core callback limits atVector (release16 0)
      95 vectorType builder available vectorFound vectorSig
    have enough : ¬ limits.locals < 2 := by omega
    simp [step, atVector, vector, vectorBase, prepared, savedVector, ReceiptSubtraction.frame, vectorType,
      vectorLocals, vectorCode, SorobanLean.Wasm.Value.type, enough, returned, allocated, atGlobal,
      entry, builderEntryState] at calls ⊢
    exact calls
  obtain ⟨handle, objects, appended, key, exited⟩ :=
    vector_helper_returns_key artifact checked balance imported memoryVisible ctx nested limits
      vectorBase scratch room argsRead savedVector state.callers rfl
  let restoreBase := {prepared with «host» := {state.host with objects}}
  let restore := frame restoreBase loc (release16 0) [.i64 handle]
  have madeKey : VM.Advances step atVector restore := .next entersVector exited
  let atRestore := frame restoreBase loc [.globalSet 0] [.i32 (scratch + 16), .i64 handle]
  have compute : VM.Advances step restore atRestore := steps_advance (count := 3) rfl
  have restoredPointer : scratch + 16 = pointer := by dsimp only [scratch]; bv_decide
  have writeStack : step atRestore = .next (frame (atGlobal restoreBase pointer) loc [] [.i64 handle]) := by
    have writes := stackPointerWrite artifact.core callback limits restoreBase pointer [] [.i64 handle]
      decl globalFound mutable typed
    change step (frame restoreBase loc [.globalSet 0] [.i32 pointer, .i64 handle]) =
      .next (frame (atGlobal restoreBase pointer) loc [] [.i64 handle]) at writes
    simpa only [atRestore, restoredPointer] using writes
  let final := {state with
    «host» := {state.host with objects}
    frame := {caller with stack := .i64 handle :: caller.stack}
    callers
    inst := {state.inst with memory := some storedMemory}}
  have returns : step (frame (atGlobal restoreBase pointer) loc [] [.i64 handle]) = .next final := by
    have ending := VM.end_function_step artifact.core callback limits
      (frame (atGlobal restoreBase pointer) loc [] [.i64 handle]) rfl
    simpa [ReceiptSubtraction.frame, atGlobal, restoreBase, prepared, returned, allocated, entry, savedCopy,
      builderEntryState, saved, step, final, restore_globals stackValue, SorobanLean.Wasm.Value.type] using ending
  have preserves : ∀ boundary, (pointer - 16 - 16).toNat + 16 ≤ boundary →
      (pointer - 16).toNat + 16 ≤ boundary → agreesFrom memory.bytes contents boundary := by
    intro boundary inner outer
    have outputLow : Memory.effectiveAddress scratch 0 + 8 ≤ boundary := by
      change (pointer - 16).toNat + 0 + 8 ≤ boundary
      omega
    exact agreesFrom_trans (copyPreserves boundary inner outer) (store_agreesFrom written outputLow)
  refine ⟨handle, objects, contents, appended, key, contentsSize, preserves, ?_⟩
  have recordArrived := (alloc.trans toCopy).trans completesCopy
  have symbolArrived := (toFlag.trans (.next readsFlag (goodFlag.trans (.next readsSymbol .refl))))
  exact recordArrived.trans (symbolArrived.trans (.next stores
    (toVector.trans (madeKey.trans (compute.trans (.next writeStack (.next returns .refl)))))))

end LendingController.PauseKeyBuilder
#audit_soroban_theorem LendingController.PauseKeyBuilder.loaded_symbol_copies_record
#audit_soroban_theorem LendingController.PauseKeyBuilder.loaded_pause_symbol_copies_record
#audit_soroban_theorem LendingController.PauseKeyBuilder.loaded_pause_key_builder_returns
