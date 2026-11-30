import SupplyAggregationInit
import SorobanLean.ProofAudit

namespace LendingSupply.SupplyCursor

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private def lenImport : Import := ⟨"v", "3", 0⟩
private def lenType : FuncType := ⟨#[.i64], some .i64⟩

private def cursorCode : List Instr :=
  [.localGet 0, .call 5, .localSet 4,
    .localGet 1, .const (.i32 0), .memory (.store .i32 4 2 56),
    .localGet 1, .localGet 0, .memory (.store .i64 8 3 48),
    .localGet 1, .localGet 4, .const (.i64 32), .numeric (.bin .i64 .shrU),
    .memory (.store .i64 4 2 60)]

def firstPayment : List Instr :=
  [.localGet 1, .const (.i32 (-64)), .numeric (.bin .i32 .sub), .localTee 2,
    .localGet 1, .const (.i32 48), .numeric (.bin .i32 .add), .call 182]

private def loopChecked : List Instr → Bool
  | .block none (.block none (.loop none (.block none body :: _) :: _) :: _) :: _ =>
    ReceiptSubtraction.checksPrefix firstPayment body
  | _ => false

def checked (wasm : Module) : Bool :=
  decide (5 < wasm.imports.size ∧ wasm.imports[5]? = some lenImport ∧
    (VM.functionType wasm 5).toOption = some lenType ∧
    wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0) = true) &&
  ((SupplyAggregation.nonemptyContinuation wasm).map (·.drop 4)).any
    (fun code => ReceiptSubtraction.checksPrefix cursorCode code && loopChecked (code.drop cursorCode.length))

private theorem count_high (n : Nat) :
    Value.fromU32 (BitVec.ofNat 32 n) >>> 32 = (BitVec.ofNat 32 n).setWidth 64 := by
  generalize BitVec.ofNat 32 n = count
  unfold Value.fromU32 Value.packFields Value.pack Value.Tag.u32Val
  bv_decide

private theorem stored (bytes : Memory.LinearMemory) (base offset : BitVec 32)
    (width : Nat) (word : BitVec bits)
    (fits : Memory.effectiveAddress base offset + width ≤ bytes.size) :
    ∃ after, Memory.store bytes base offset width word = .ok after := by
  simp [Memory.store, fits]

private theorem store_step (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (base offset : BitVec 32)
    (width : ValType) (word : BitVec (Operands.bits width)) (align bytesCount : Nat)
    (after : Memory.LinearMemory) (rest : List Instr)
    (valid : Operands.validAccess width bytesCount align)
    (visible : state.inst.memory = some memory)
    (written : Memory.store memory.bytes base offset bytesCount word = .ok after) :
    VM.step wasm hostFn limits
      {state with frame := {state.frame with
        code := .memory (.store width bytesCount align offset) :: rest
        stack := [Operands.pack width word, .i32 base]}} =
      .next {state with
        inst := {state.inst with memory := some {memory with bytes := after}}
        frame := {state.frame with code := rest, stack := []}} := by
  have mem := Operands.store_step memory base offset width bytesCount align word [] valid
  simp only [written, Except.mapError, Except.map] at mem
  let operation := MemoryOp.store width bytesCount align offset
  have result : Operands.evalMemory operation state.inst.memory
      [Operands.pack width word, .i32 base] = .ok (some {memory with bytes := after}, []) := by
    rw [visible]
    exact mem
  let before := {state with frame := {state.frame with
    code := .memory operation :: rest
    stack := [Operands.pack width word, .i32 base]}}
  let execution : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory operation state.inst.memory [Operands.pack width word, .i32 base]
    return .next {state with inst := {state.inst with memory}, frame := {state.frame with code := rest, stack}}
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok next => next) = _
  unfold execution
  rw [result]
  rfl

private abbrev stackAt (state : VM.State σ) (code : List Instr) (stack : List SorobanLean.Wasm.Value) :=
  {state with frame := {state.frame with code, stack}}

private abbrev localAt (state : VM.State σ) (loc : Nat) (word : SorobanLean.Wasm.Value) :=
  {state with frame := {state.frame with locals := state.frame.locals.setIfInBounds loc word}}

private theorem step_get (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (slot : Nat) (word : SorobanLean.Wasm.Value)
    (get : state.frame.locals[slot]? = some word) (rest : List Instr)
    (stack : List SorobanLean.Wasm.Value) :
    VM.step wasm hostFn limits (stackAt state (.localGet slot :: rest) stack) =
      .next (stackAt state rest (word :: stack)) := by
  simpa [get] using VM.local_get_step wasm hostFn limits (stackAt state [] stack) rest slot

private theorem step_set (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (slot : Nat) (word old : SorobanLean.Wasm.Value)
    (get : state.frame.locals[slot]? = some old) (typed : word.type = old.type)
    (rest : List Instr) :
    VM.step wasm hostFn limits (stackAt state (.localSet slot :: rest) [word]) =
      .next (stackAt (localAt state slot word) rest []) := by
  simpa [localAt, get, ← typed] using VM.local_write_step wasm hostFn limits (stackAt state [] [word]) rest slot false

private theorem stored_load (before after : Memory.LinearMemory) (base offset : BitVec 32)
    (count : Nat) (word : BitVec (8 * count))
    (fits : Memory.effectiveAddress base offset + count ≤ before.size)
    (written : Memory.store before base offset count word = .ok after) :
    Memory.load after base offset count = .ok word := by
  have roundtrip := Memory.store_load_roundtrip before base offset count word
  rw [written, ite_eq_left fits] at roundtrip
  change (Memory.load after base offset count).map BitVec.toNat = _ at roundtrip
  have fitsWord : word.toNat < 256^count := by
    have power : 2^(8 * count) = 256^count := Nat.pow_mul ..
    rw [← power]
    exact word.isLt
  rw [Nat.mod_eq_of_lt fitsWord] at roundtrip
  cases read : Memory.load after base offset count with
  | error trap => simp [read, Except.map] at roundtrip
  | ok value =>
    rw [read] at roundtrip
    exact congrArg Except.ok (BitVec.eq_of_toNat_eq (Except.ok.inj roundtrip))

private theorem load_frame (before after : Memory.LinearMemory) (base offset : BitVec 32) (count : Nat)
    (beforeFits : Memory.effectiveAddress base offset + count ≤ before.size)
    (afterFits : Memory.effectiveAddress base offset + count ≤ after.size)
    (same : ∀ i, i < count → after[Memory.effectiveAddress base offset + i]? =
      before[Memory.effectiveAddress base offset + i]?) :
    Memory.load after base offset count = Memory.load before base offset count := by
  have bytes : Memory.readBytes after (Memory.effectiveAddress base offset) count =
      Memory.readBytes before (Memory.effectiveAddress base offset) count := by
    apply List.ext_getElem?
    intro i
    by_cases inside : i < count
    · rw [Memory.readBytes_get afterFits inside, Memory.readBytes_get beforeFits inside, same i inside]
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length afterFits]; omega),
        List.getElem?_eq_none (by rw [Memory.readBytes_length beforeFits]; omega)]
  simp [Memory.load, beforeFits, afterFits, bytes]

private abbrev memoryAt (state : VM.State σ) (memory : MemoryState) (bytes : Memory.LinearMemory) :=
  {state with inst := {state.inst with memory := some {memory with bytes}}}

structure LoopPath where
  bodyTail : List Instr
  loopTail : List Instr
  overflowTail : List Instr
  outerTail : List Instr
  resultTail : List Instr

def LoopPath.body (path : LoopPath) : List Instr :=
  firstPayment ++ path.bodyTail

def LoopPath.loopBody (path : LoopPath) : List Instr :=
  .block none path.body :: path.loopTail

private def LoopPath.overflowBody (path : LoopPath) : List Instr :=
  .loop none path.loopBody :: path.overflowTail

private def LoopPath.outerBody (path : LoopPath) : List Instr :=
  .block none path.overflowBody :: path.outerTail

private def LoopPath.code (path : LoopPath) : List Instr :=
  .block none path.outerBody :: path.resultTail

def LoopPath.labels (path : LoopPath) (outer : List VM.Label) : List VM.Label :=
  ⟨.block, none, [], path.loopTail⟩ ::
    ⟨.loop path.loopBody, none, [], path.overflowTail⟩ ::
    ⟨.block, none, [], path.outerTail⟩ ::
    ⟨.block, none, [], path.resultTail⟩ :: outer

private def LoopPath.enter (path : LoopPath) (state : VM.State σ) : VM.State σ :=
  {state with frame := {state.frame with code := path.body, labels := path.labels state.frame.labels}}

private theorem checked_loop (code : List Instr) (accepts : loopChecked code = true) :
    ∃ path : LoopPath, code = path.code := by
  unfold loopChecked at accepts
  split at accepts
  · rename_i body loopTail overflowTail outerTail resultTail
    obtain ⟨bodyTail, rfl⟩ := ReceiptSubtraction.checked_has_prefix accepts
    exact ⟨⟨bodyTail, loopTail, overflowTail, outerTail, resultTail⟩, rfl⟩
  · contradiction

private theorem enter_loop (wasm : Module) (hostFn : VM.Host σ) (limits : VM.LimitsConfig)
    (path : LoopPath) (state : VM.State σ) :
    VM.Advances (VM.step wasm hostFn limits) (stackAt state path.code []) (path.enter (stackAt state [] [])) :=
  .next rfl (.next rfl (.next rfl (.next rfl .refl)))

set_option maxHeartbeats 1300000 in
/-- The loaded Controller initializes the iterator over the admitted payments, then
    enters the inner block for the first payment. The linked length query preserves
    the entire Host state. The Wasm writes exactly the three cursor fields. -/
theorem loaded_supply_initializes_payment_cursor {release : ByteArray}
    (artifact : Contract.Loaded release 28) (accepted : checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base : BitVec 32) (wire oldCount : BitVec 64)
    (entries : List GuestObjects.VectorEntry) (memory : MemoryState)
    (atCursor : (SupplyAggregation.nonemptyContinuation artifact.core).map (·.drop 4) = some state.frame.code)
    (empty : state.frame.stack = []) (assetLocal : state.frame.locals[0]? = some (.i64 wire))
    (baseLocal : state.frame.locals[1]? = some (.i32 base))
    (countLocal : state.frame.locals[4]? = some (.i64 oldCount))
    (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 64 ≤ memory.bytes.size)
    (decoded : GuestObjects.vectorEntries state.host.objects wire = .ok entries)
    (fits : entries.length < 2^32) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let count := BitVec.ofNat 32 entries.length
    ∃ final memoryAfter, ∃ path : LoopPath,
      VM.Advances (VM.step artifact.core callback limits) state final ∧
      final.frame.code = path.body ∧ final.frame.stack = [] ∧
      final.frame.labels = path.labels state.frame.labels ∧
      final.frame.locals = state.frame.locals.setIfInBounds 4 (.i64 (Value.fromU32 count)) ∧
      final.callers = state.callers ∧ final.host = state.host ∧
      final.inst = {state.inst with memory := some {memory with bytes := memoryAfter}} ∧
      Memory.load memoryAfter base 48 8 = .ok wire ∧
      Memory.load memoryAfter base 56 4 = .ok (0 : BitVec 32) ∧
      Memory.load memoryAfter base 60 4 = .ok count ∧
      memoryAfter.size = memory.bytes.size ∧
      (∀ i, i < base.toNat + 48 ∨ base.toNat + 64 ≤ i → memoryAfter[i]? = memory.bytes[i]?) := by
  intro callback count
  obtain ⟨abi, codeChecked⟩ := Bool.and_eq_true_iff.mp accepted
  obtain ⟨imported, found, matchingType, exported⟩ := of_decide_eq_true abi
  have typed : VM.functionType artifact.core 5 = .ok lenType := by
    cases inspected : VM.functionType artifact.core 5 <;> simp_all [Except.toOption]
  rw [atCursor, Option.any_some] at codeChecked
  obtain ⟨front, loop⟩ := Bool.and_eq_true_iff.mp codeChecked
  obtain ⟨rest, code⟩ := ReceiptSubtraction.checked_has_prefix front
  rw [code, List.drop_left] at loop
  obtain ⟨path, rfl⟩ := checked_loop rest loop
  let step := VM.step artifact.core callback limits
  let word := Value.fromU32 count
  let initialized := localAt state 4 (.i64 word)
  have stillBase : initialized.frame.locals[1]? = some (.i32 base) := by
    simpa only [initialized, Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 1)] using baseLocal
  have stillAsset : initialized.frame.locals[0]? = some (.i64 wire) := by
    simpa only [initialized, Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 0)] using assetLocal
  have savedCount : initialized.frame.locals[4]? = some (.i64 word) := by
    exact Array.getElem?_setIfInBounds_self_of_lt (Array.getElem?_eq_some_iff.mp countLocal).1
  have fitIndex : Memory.effectiveAddress base 56 + 4 ≤ memory.bytes.size := by
    simp [Memory.effectiveAddress] <;> omega
  obtain ⟨indexBytes, indexWrite⟩ := stored memory.bytes base 56 4 (0 : BitVec 32) fitIndex
  obtain ⟨indexSize, _, indexFrame⟩ := Memory.store_spec indexWrite
  have fitVector : Memory.effectiveAddress base 48 + 8 ≤ indexBytes.size := by
    simp [Memory.effectiveAddress, indexSize]; omega
  obtain ⟨vectorBytes, vectorWrite⟩ := stored indexBytes base 48 8 wire fitVector
  obtain ⟨vectorSize, _, vectorFrame⟩ := Memory.store_spec vectorWrite
  have fitLength : Memory.effectiveAddress base 60 + 4 ≤ vectorBytes.size := by
    simp [Memory.effectiveAddress, vectorSize, indexSize]; omega
  let extended := count.setWidth 64
  have truncation : Memory.store vectorBytes base 60 4 extended = Memory.store vectorBytes base 60 4 count := by
    have same : extended.toNat = count.toNat := by
      simp only [extended, BitVec.toNat_setWidth, Nat.mod_eq_of_lt (by have := count.isLt; omega : count.toNat < 2^64)]
    simp only [Memory.store, same]
  obtain ⟨finalBytes, lengthWrite⟩ := stored vectorBytes base 60 4 count fitLength
  obtain ⟨lengthSize, _, lengthFrame⟩ := Memory.store_spec lengthWrite
  let withIndex := memoryAt initialized memory indexBytes
  let withVector := memoryAt initialized memory vectorBytes
  let withCursor := memoryAt initialized memory finalBytes
  let finish := path.enter (stackAt withCursor [] [])
  have start : state = stackAt state (cursorCode ++ path.code) [] := by
    cases state with
    | mk frame callers inst hostState =>
      cases frame
      simp_all
  have getAssets := step_get artifact.core callback limits state 0 _ assetLocal
    (cursorCode.drop 1 ++ path.code) []
  have readLength :
      step (stackAt state (cursorCode.drop 1 ++ path.code) [.i64 wire]) =
        .next (stackAt state (cursorCode.drop 2 ++ path.code) [.i64 word]) := by
    have reply := SupplyAggregation.length_reply 28 artifact.core ctx nested state.host state.inst.memory wire
      entries exported decoded fits
    have called := VM.call_import_step artifact.core callback limits (stackAt state [] [.i64 wire])
      (cursorCode.drop 2 ++ path.code) 5 lenType lenImport imported found typed
    have exactReply : callback lenImport #[.i64 wire] state.inst.memory state.host =
        ⟨.ok (some (.i64 word)), state.inst.memory, state.host⟩ := reply
    simp [lenType, exactReply, SorobanLean.Wasm.Value.type] at called
    exact called
  have saveLength := step_set artifact.core callback limits state 4 (.i64 word) (.i64 oldCount) countLocal
    (by rfl) (cursorCode.drop 3 ++ path.code)
  have indexBase := step_get artifact.core callback limits initialized 1 _ stillBase
    (cursorCode.drop 4 ++ path.code) []
  have writeIndex := store_step artifact.core callback limits initialized memory base 56 .i32 0 2 4
    indexBytes (cursorCode.drop 6 ++ path.code) (by decide) visible indexWrite
  have vectorBase := step_get artifact.core callback limits withIndex 1 _ stillBase
    (cursorCode.drop 7 ++ path.code) []
  have vectorWord := step_get artifact.core callback limits withIndex 0 _ stillAsset
    (cursorCode.drop 8 ++ path.code) [.i32 base]
  have writeVector := ReceiptSubtraction.step_store_i64 artifact.core callback limits withIndex
    {memory with bytes := indexBytes} base 48 wire vectorBytes (cursorCode.drop 9 ++ path.code) rfl vectorWrite
  have lengthBase := step_get artifact.core callback limits withVector 1 _ stillBase
    (cursorCode.drop 10 ++ path.code) []
  have lengthWord := step_get artifact.core callback limits withVector 4 _ savedCount
    (cursorCode.drop 11 ++ path.code) [.i32 base]
  have shiftLength :
      step (stackAt withVector (cursorCode.drop 12 ++ path.code) [.i64 32, .i64 word, .i32 base]) =
        .next (stackAt withVector (cursorCode.drop 13 ++ path.code) [.i64 extended, .i32 base]) := by
    have highWord : word >>> 32 = extended := count_high entries.length
    change step (stackAt withVector (cursorCode.drop 12 ++ path.code) [.i64 32, .i64 word, .i32 base]) =
      .next (stackAt withVector (cursorCode.drop 13 ++ path.code) [.i64 extended, .i32 base])
    rw [← highWord]
    rfl
  have writeLength := store_step artifact.core callback limits withVector {memory with bytes := vectorBytes}
    base 60 .i64 extended 2 4 finalBytes path.code (by decide) rfl (truncation.trans lengthWrite)
  refine ⟨finish, finalBytes, path, ?_, rfl, rfl, rfl, rfl, rfl, rfl, rfl, ?_, ?_,
    stored_load _ _ _ _ _ _ fitLength lengthWrite, lengthSize.trans (vectorSize.trans indexSize), ?_⟩
  · have getAssetsFromStart : step state = .next (stackAt state (cursorCode.drop 1 ++ path.code) [.i64 wire]) :=
      (congrArg step start).trans getAssets
    refine .next getAssetsFromStart (.next readLength (.next saveLength (.next indexBase ?_)))
    refine .next rfl (.next writeIndex (.next vectorBase (.next vectorWord (.next writeVector ?_))))
    refine .next lengthBase (.next lengthWord (.next rfl (.next shiftLength (.next writeLength ?_))))
    exact enter_loop artifact.core callback limits path withCursor
  · rw [load_frame vectorBytes finalBytes base 48 8 (by omega) (by omega)]
    · exact stored_load _ _ _ _ _ _ fitVector vectorWrite
    · intro i inside
      apply lengthFrame
      left
      simp [Memory.effectiveAddress] <;> omega
  · rw [load_frame indexBytes finalBytes base 56 4 (by omega) (by omega)]
    · exact stored_load _ _ _ _ _ _ fitIndex indexWrite
    · intro i inside
      have afterLength : Memory.effectiveAddress base 56 + i < Memory.effectiveAddress base 60 := by
        simp [Memory.effectiveAddress] <;> omega
      have afterVector : Memory.effectiveAddress base 48 + 8 ≤ Memory.effectiveAddress base 56 + i := by
        simp [Memory.effectiveAddress]
      rw [lengthFrame _ (.inl afterLength), vectorFrame _ (.inr afterVector)]
  · intro i outside
    simp only [Memory.effectiveAddress] at lengthFrame vectorFrame indexFrame
    have frame (start bytes : Nat) (lo : 48 ≤ start) (hi : start + bytes ≤ 64) :
        i < base.toNat + start ∨ base.toNat + start + bytes ≤ i := by omega
    rw [lengthFrame _ (frame 60 4 (by decide) (by decide)),
      vectorFrame _ (frame 48 8 (by decide) (by decide)),
      indexFrame _ (frame 56 4 (by decide) (by decide))]

end LendingSupply.SupplyCursor

#audit_soroban_theorem LendingSupply.SupplyCursor.loaded_supply_initializes_payment_cursor
