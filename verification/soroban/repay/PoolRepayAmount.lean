import ReceiptEncoding
import SorobanLean.ProofAudit

namespace LendingRepay.Amount

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame
private abbrev checksPrefix := ReceiptSubtraction.checksPrefix

private def wrapperType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def allocateScratch (size : BitVec 32) (localIndex : Nat) : List Instr :=
  [.globalGet 0, .const (.i32 size), .numeric (.bin .i32 .sub), .localTee localIndex, .globalSet 0]

private def encoderOperands : List Instr := [.localGet 2, .localGet 0, .localGet 1, .call 87]

private def readStatus : List Instr :=
  [.localGet 2, .memory (.load .i64 8 false 3 0), .const (.i64 1), .numeric (.rel .i64 .eq)]

private def statusGuard : Instr := .ite none [.unreachable] []

private def loadWord : List Instr := [.localGet 2, .memory (.load .i64 8 false 3 8)]

/-- Release a scratch allocation and write the previous stack pointer to global 0. -/
def releaseScratch (size : BitVec 32) (localIndex : Nat) : List Instr :=
  [.localGet localIndex, .const (.i32 size), .numeric (.bin .i32 .add), .globalSet 0]

private abbrev restoreScratch : List Instr := releaseScratch 16 2

private def returnCode : List Instr := loadWord ++ restoreScratch

private def afterEncoder : List Instr := readStatus ++ statusGuard :: returnCode

private def wrapperCode : List Instr := allocateScratch 16 2 ++ encoderOperands ++ afterEncoder

private def checkedTail : List Instr → Bool
  | .ite none [.unreachable] [] :: rest =>
      checksPrefix returnCode rest && decide (rest.length = returnCode.length)
  | _ => false

private def checkedBody (body : List Instr) : Bool :=
  let flat := allocateScratch 16 2 ++ encoderOperands ++ readStatus
  checksPrefix flat body && checkedTail (body.drop flat.length)

private theorem tail_of_checked {body : List Instr} (checked : checkedTail body = true) :
    body = statusGuard :: returnCode := by
  unfold checkedTail at checked
  split at checked
  · obtain ⟨flatChecked, count⟩ := Bool.and_eq_true_iff.mp checked
    obtain ⟨suffix, rfl⟩ := ReceiptSubtraction.checked_has_prefix flatChecked
    have length := of_decide_eq_true count
    simp only [List.length_append] at length
    have empty : suffix = [] := List.length_eq_zero_iff.mp (by omega)
    rw [empty]
    rfl
  · contradiction

private theorem body_of_checked {body : List Instr} (checked : checkedBody body = true) :
    body = wrapperCode := by
  obtain ⟨flatChecked, tail⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨suffix, rfl⟩ := ReceiptSubtraction.checked_has_prefix flatChecked
  have drop : (allocateScratch 16 2 ++ encoderOperands ++ readStatus ++ suffix).drop
      (allocateScratch 16 2 ++ encoderOperands ++ readStatus).length = suffix := by simp
  rw [drop] at tail
  rw [tail_of_checked tail]
  rfl

private def stackGlobalShape (global : Global) : Bool :=
  global.mutable && (global.init.type == .i32)

/-- Bind Pool f133, its scratch stack global, and the shared f87 encoder. -/
def poolRepayAmountChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 133 ∧ (VM.functionType wasm 133).toOption = some wrapperType) &&
  (wasm.functions[133 - wasm.imports.size]?).any (fun fn =>
    fn.locals == #[(1, .i32)] && checkedBody fn.body) &&
  (wasm.globals[0]?).any stackGlobalShape &&
  ReceiptEncoding.poolSignedI128EncoderChecked wasm

private theorem checked_wrapper {wasm : Module} (checked : poolRepayAmountChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 133 ∧ wasm.functions[133 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 133 = .ok wrapperType ∧ fn.locals = #[(1, .i32)] ∧
      fn.body = wrapperCode := by
  simp only [poolRepayAmountChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨abi, function⟩, _⟩, _⟩ := checked
  obtain ⟨isDefined, accepted⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm 133 = .ok wrapperType := by
    cases type : VM.functionType wasm 133 <;> simp_all [Except.toOption]
  cases found : wasm.functions[133 - wasm.imports.size]? with
  | none => simp [found] at function
  | some fn =>
    have ⟨locals, body⟩ : (fn.locals == #[(1, .i32)]) = true ∧ checkedBody fn.body = true := by
      simpa [found, Bool.and_eq_true] using function
    exact ⟨fn, isDefined, rfl, signature, beq_iff_eq.mp locals, body_of_checked body⟩

private theorem checked_global {wasm : Module} (checked : poolRepayAmountChecked wasm = true) :
    ∃ global, wasm.globals[0]? = some global ∧ global.mutable = true ∧ global.init.type = .i32 := by
  have accepted := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
  cases found : wasm.globals[0]? with
  | none => simp [found] at accepted
  | some global =>
    have ⟨mutable, valueType⟩ : global.mutable = true ∧ global.init.type = .i32 := by
      simpa [found, stackGlobalShape, Bool.and_eq_true] using accepted
    exact ⟨global, rfl, mutable, valueType⟩

private def amountLocals (lo hi : Word) (scratch : BitVec 32) : Array SorobanLean.Wasm.Value :=
  #[.i64 lo, .i64 hi, .i32 scratch]

/-- Write the stack pointer in the Wasm instance. -/
def setStackPointer (state : VM.State σ) (pointer : BitVec 32) : VM.State σ :=
  { state with inst := { state.inst with globals := state.inst.globals.setIfInBounds 0 (.i32 pointer) } }

private theorem setsStackPointer (wasm : Module) (guestHost : VM.Host σ)
    (checked : poolRepayAmountChecked wasm = true) (limits : VM.LimitsConfig)
    (state : VM.State σ) (rest : List Instr) (pointer : BitVec 32)
    (stack : List SorobanLean.Wasm.Value) :
    VM.step wasm guestHost limits
        (frame state state.frame.locals (.globalSet 0 :: rest) (.i32 pointer :: stack)) =
      .next (frame (setStackPointer state pointer) state.frame.locals rest stack) := by
  obtain ⟨global, found, mutable, type⟩ := checked_global checked
  have write := VM.global_set_step wasm guestHost limits
    (frame state state.frame.locals [] (.i32 pointer :: stack)) rest 0
  have pointerType : (SorobanLean.Wasm.Value.i32 pointer).type = .i32 := rfl
  simpa [ReceiptSubtraction.frame, setStackPointer, found, mutable, type, pointerType] using write

/-- Restoring an allocated stack pointer recovers the exact original globals array. -/
theorem reestablishStackPointer (state : VM.State σ) (old scratch : BitVec 32)
    (found : state.inst.globals[0]? = some (.i32 old)) :
    (setStackPointer (setStackPointer state scratch) old).inst.globals = state.inst.globals := by
  have inBounds := (Array.getElem?_eq_some_iff.mp found).1
  simp only [setStackPointer, Array.setIfInBounds_setIfInBounds]
  apply Array.ext_getElem?
  intro i
  cases i with
  | zero => rw [Array.getElem?_setIfInBounds_self_of_lt inBounds, found]
  | succ i => exact Array.getElem?_setIfInBounds_ne (by omega)

/-- Execute a stack release with the scratch address loaded from a checked local. -/
theorem releasesScratch (wasm : Module) (guestHost : VM.Host σ)
    (checked : poolRepayAmountChecked wasm = true) (limits : VM.LimitsConfig)
    (state : VM.State σ) (scratch size : BitVec 32) (localIndex : Nat)
    (rest : List Instr) (stack : List SorobanLean.Wasm.Value)
    (scratchLocal : state.frame.locals[localIndex]? = some (.i32 scratch)) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state state.frame.locals (releaseScratch size localIndex ++ rest) stack)
      (frame (setStackPointer state (scratch + size)) state.frame.locals rest stack) := by
  let step := VM.step wasm guestHost limits
  let afterGet := [.const (.i32 size), .numeric (.bin .i32 .add), .globalSet 0] ++ rest
  have loaded : step (frame state state.frame.locals (releaseScratch size localIndex ++ rest) stack) =
      .next (frame state state.frame.locals afterGet (.i32 scratch :: stack)) := by
    have read := VM.local_get_step wasm guestHost limits (frame state state.frame.locals [] stack)
      afterGet localIndex
    simpa [step, ReceiptSubtraction.frame, releaseScratch, afterGet, scratchLocal] using read
  have restored := setsStackPointer wasm guestHost checked limits state rest (scratch + size) stack
  exact .next loaded (.next rfl (.next rfl (.next restored .refl)))

private theorem allocatesScratch (wasm : Module) (guestHost : VM.Host σ)
    (checked : poolRepayAmountChecked wasm = true) (limits : VM.LimitsConfig)
    (state : VM.State σ) (old size : BitVec 32) (localIndex : Nat) (rest : List Instr)
    (previous : BitVec 32)
    (pointer : state.inst.globals[0]? = some (.i32 old))
    (scratchLocal : state.frame.locals[localIndex]? = some (.i32 previous)) :
    let locals := state.frame.locals.setIfInBounds localIndex (.i32 (old - size))
    VM.Advances (VM.step wasm guestHost limits)
      (frame state state.frame.locals (allocateScratch size localIndex ++ rest))
      (frame (setStackPointer state (old - size)) locals rest) := by
  dsimp only
  let step := VM.step wasm guestHost limits
  let scratch := old - size
  let locals := state.frame.locals.setIfInBounds localIndex (.i32 scratch)
  let atTee := frame state state.frame.locals (.localTee localIndex :: .globalSet 0 :: rest) [.i32 scratch]
  let beforeSet := frame state locals (.globalSet 0 :: rest) [.i32 scratch]
  let afterGet := [.const (.i32 size), .numeric (.bin .i32 .sub), .localTee localIndex, .globalSet 0] ++ rest
  have first : step (frame state state.frame.locals (allocateScratch size localIndex ++ rest)) =
      .next (frame state state.frame.locals afterGet [.i32 old]) := by
    have read := VM.global_get_step wasm guestHost limits (frame state state.frame.locals []) afterGet 0
    simpa [step, ReceiptSubtraction.frame, allocateScratch, afterGet, pointer] using read
  have tee : step atTee = .next beforeSet := by
    have write := VM.local_write_step wasm guestHost limits (frame state state.frame.locals [] [.i32 scratch])
      (.globalSet 0 :: rest) localIndex true
    simpa [step, atTee, beforeSet, locals, ReceiptSubtraction.frame, scratchLocal,
      SorobanLean.Wasm.Value.type] using write
  have set : step beforeSet = .next (frame (setStackPointer state scratch) locals rest) :=
    setsStackPointer wasm guestHost checked limits (frame state locals []) rest scratch []
  exact .next first (.next rfl (.next rfl (.next tee (.next set .refl))))

private theorem preparesEncoderCall (wasm : Module) (guestHost : VM.Host σ)
    (checked : poolRepayAmountChecked wasm = true) (limits : VM.LimitsConfig)
    (state : VM.State σ) (old : BitVec 32) (lo hi : Word)
    (pointer : state.inst.globals[0]? = some (.i32 old)) :
    let scratch := old - 16
    let ready := frame (setStackPointer state scratch) (amountLocals lo hi scratch)
      (.call 87 :: afterEncoder) [.i64 hi, .i64 lo, .i32 scratch]
    VM.Advances (VM.step wasm guestHost limits)
      (frame state (amountLocals lo hi 0) wrapperCode) ready := by
  dsimp only
  let step := VM.step wasm guestHost limits
  let scratch := old - 16
  let rest := encoderOperands ++ afterEncoder
  let placed := frame (setStackPointer state scratch) (amountLocals lo hi scratch) rest
  have placedScratch : VM.Advances step (frame state (amountLocals lo hi 0) wrapperCode) placed :=
    allocatesScratch wasm guestHost checked limits (frame state (amountLocals lo hi 0) [])
      old 16 2 rest 0 pointer rfl
  exact placedScratch.trans (.next rfl (.next rfl (.next rfl .refl)))

private def statusBranch (state : VM.State σ) (flag : BitVec 32) : VM.State σ :=
  frame state state.frame.locals (statusGuard :: returnCode) [.i32 flag]

private def statusArm (state : VM.State σ) (code : List Instr) : VM.State σ :=
  let active := frame state state.frame.locals code
  { active with frame := {active.frame with
      labels := ⟨.block, none, [], returnCode⟩ :: state.frame.labels} }

private theorem readsStatus (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (lo hi : Word) (scratch : BitVec 32)
    (status : Word) (checkedStatus : status = 0 ∨ status = 1)
    (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 64 8 memory.bytes scratch 0 = .ok status) :
    let initial := frame state (amountLocals lo hi scratch) afterEncoder
    let flag := if status = 1 then 1#32 else 0#32
    VM.Advances (VM.step wasm guestHost limits) initial (statusBranch initial flag) := by
  let state := frame state (amountLocals lo hi scratch) afterEncoder
  let rest := [.const (.i64 1), .numeric (.rel .i64 .eq), statusGuard] ++ returnCode
  have read := ReceiptSubtraction.step_load_i64 wasm guestHost limits state memory scratch 0
    status [] rest visible loaded
  have compare : VM.step wasm guestHost limits
      (frame state state.frame.locals (.numeric (.rel .i64 .eq) :: statusGuard :: returnCode)
        [.i64 1, .i64 status]) =
      .next (statusBranch state (if status = 1 then 1#32 else 0#32)) := by
    rcases checkedStatus with rfl | rfl <;> rfl
  exact .next rfl (.next read (.next rfl (.next compare .refl)))

/-- If the actual f133 continuation reads status one, the checked guard traps
before the result word is read. The successful f87 path writes status zero. -/
theorem poolRepayAmountStatusOneTraps (wasm : Module) (guestHost : VM.Host σ)
    (checked : poolRepayAmountChecked wasm = true) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (lo hi : Word) (scratch : BitVec 32)
    (visible : state.inst.memory = some memory)
    (statusOne : Memory.loadU 64 8 memory.bytes scratch 0 = .ok 1) :
    (∃ fn, wasm.functions[133 - wasm.imports.size]? = some fn ∧
      fn.body.drop ((allocateScratch 16 2).length + encoderOperands.length) = afterEncoder) ∧
    ∃ count final, VM.Terminates (VM.step wasm guestHost limits)
      (frame state (amountLocals lo hi scratch) afterEncoder) count (.error .unreachable) final := by
  obtain ⟨fn, _, found, _, _, body⟩ := checked_wrapper checked
  refine ⟨⟨fn, found, by rw [body]; rfl⟩, ?_⟩
  let initial := frame state (amountLocals lo hi scratch) afterEncoder
  let trap := statusArm initial [.unreachable]
  have read : VM.Advances (VM.step wasm guestHost limits) initial (statusBranch initial 1) :=
    readsStatus wasm guestHost limits state memory lo hi scratch 1 (Or.inr rfl) visible statusOne
  have enters : VM.step wasm guestHost limits (statusBranch initial 1) = .next trap := rfl
  have rejected : VM.step wasm guestHost limits trap = .done (.error .unreachable) trap := rfl
  obtain ⟨count, trace⟩ := read.thenTerminates (.next enters (.done rejected))
  exact ⟨count, trap, trace⟩

private theorem finishesAmount (wasm : Module) (guestHost : VM.Host σ)
    (checked : poolRepayAmountChecked wasm = true) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (lo hi wire : Word) (old : BitVec 32)
    (visible : state.inst.memory = some memory)
    (statusZero : Memory.loadU 64 8 memory.bytes (old - 16) 0 = .ok 0)
    (valueLoaded : Memory.loadU 64 8 memory.bytes (old - 16) 8 = .ok wire) :
    let scratch := old - 16
    VM.Advances (VM.step wasm guestHost limits)
      (frame state (amountLocals lo hi scratch) afterEncoder)
      (frame (setStackPointer state old) (amountLocals lo hi scratch) [] [.i64 wire]) := by
  let scratch := old - 16
  let step := VM.step wasm guestHost limits
  let initial := frame state (amountLocals lo hi scratch) afterEncoder
  let passed := frame initial initial.frame.locals returnCode
  have read : VM.Advances step initial (statusBranch initial 0) :=
    readsStatus wasm guestHost limits state memory lo hi scratch 0 (Or.inl rfl) visible statusZero
  have enters : step (statusBranch initial 0) = .next (statusArm initial []) := rfl
  have leaves : step (statusArm initial []) = .next passed := rfl
  have load := ReceiptSubtraction.step_load_i64 wasm guestHost limits passed memory scratch 8
    wire [] restoreScratch visible valueLoaded
  have putBack : scratch + 16 = old := BitVec.sub_add_cancel _ _
  have restore := releasesScratch wasm guestHost checked limits passed scratch 16 2 [] [.i64 wire] rfl
  have continuation : VM.Advances step passed
      (frame (setStackPointer passed (scratch + 16)) passed.frame.locals [] [.i64 wire]) :=
    .next rfl (.next load restore)
  rw [putBack] at continuation
  exact read.trans (.next enters (.next leaves continuation))

/-- The checked Pool f133 call forwards the original low and high limbs to
f87. It returns the signed i128 Val to the original caller and restores the
stack global, retaining exactly the encoder's two scratch writes and object
effect. This theorem covers both the inline and allocating Val forms. -/
theorem poolRepayAmountCall {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (checked : poolRepayAmountChecked pool.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState) (old : BitVec 32)
    (lo hi : Word) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (code : state.frame.code = .call 133 :: rest)
    (stack : state.frame.stack = .i64 hi :: .i64 lo :: tail)
    (pointer : state.inst.globals[0]? = some (.i32 old))
    (visible : state.inst.memory = some memory)
    (bounds : (old - 16).toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 3 ≤ limits.locals)
    (objectRoom : ReceiptEncoding.needsObject hi lo ≠ 0#32 → state.host.objects.size < 2^31) :
    let step := VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx runChild) limits
    let scratch := old - 16
    ∃ wire objects written,
      GuestInt256.decode objects wire = .ok (.int128 .signed (hi ++ lo)) ∧
      (objects = if ReceiptEncoding.needsObject hi lo = 0#32 then state.host.objects
        else state.host.objects.push (.int128 .signed (hi ++ lo))) ∧
      VM.Advances step state
        (frame { state with
          «host» := {state.host with objects}
          inst := {state.inst with memory := some {memory with bytes := written}} }
          state.frame.locals rest (.i64 wire :: tail)) ∧
      ∃ middle, Memory.store memory.bytes scratch 0 8 (0#64) = .ok middle ∧
        Memory.store middle scratch 8 8 wire = .ok written := by
  dsimp only
  let wasm := pool.core
  let guestHost := LinkedLedger.contractFrameHost 28 wasm ctx runChild
  let step := VM.step wasm guestHost limits
  let scratch := old - 16
  let before := frame state state.frame.locals (.call 133 :: rest) (.i64 hi :: .i64 lo :: tail)
  let caller := (frame state state.frame.locals rest tail).frame
  let entered : VM.State GuestLedger.State := {state with
    frame := {result := some .i64, locals := amountLocals lo hi 0, code := wrapperCode}
    callers := caller :: state.callers }
  obtain ⟨fn, defined, found, signature, locals, body⟩ := checked_wrapper checked
  have enter : step before = .next entered := by
    have call := VM.call_defined_step wasm guestHost limits before rest 133 wrapperType fn defined found signature
    have room : ¬ 3 > limits.locals := Nat.not_lt.mpr localsRoom
    simpa [step, before, entered, caller, wrapperType, ReceiptSubtraction.frame, amountLocals,
      locals, body, SorobanLean.Wasm.Value.type, ValType.zero, room] using call
  let atEncoder := frame (setStackPointer entered scratch) (amountLocals lo hi scratch)
    (.call 87 :: afterEncoder) [.i64 hi, .i64 lo, .i32 scratch]
  have prepared : VM.Advances step entered atEncoder :=
    preparesEncoderCall wasm guestHost checked limits entered old lo hi pointer
  have encoderChecked := (Bool.and_eq_true_iff.mp checked).2
  obtain ⟨wire, objects, written, decoded, header, result, encoded, allocated, stores⟩ :=
    ReceiptEncoding.loaded_signed_i128_call ReceiptEncoding.poolSignedI128EncoderSite pool
      encoderChecked ctx runChild limits atEncoder memory scratch hi lo [] afterEncoder rfl rfl
      visible bounds localsRoom objectRoom
  let updated := {entered with
    «host» := {state.host with objects}
    inst := {entered.inst with memory := some {memory with bytes := written}} }
  let completed := frame (setStackPointer (setStackPointer updated scratch) old)
    (amountLocals lo hi scratch) [] [.i64 wire]
  have finished : VM.Advances step
      (frame (setStackPointer updated scratch) (amountLocals lo hi scratch) afterEncoder) completed :=
    finishesAmount wasm guestHost checked limits (setStackPointer updated scratch)
      {memory with bytes := written} lo hi wire old rfl header result
  let resumed := frame {state with
    «host» := {state.host with objects}
    inst := {state.inst with memory := some {memory with bytes := written}} }
    state.frame.locals rest (.i64 wire :: tail)
  have restore := reestablishStackPointer updated old scratch pointer
  have globalsRestored : state.inst.globals.setIfInBounds 0 (.i32 old) = state.inst.globals := by
    simpa [setStackPointer, updated, entered] using restore
  have leave : step completed = .next resumed := by
    have ended := VM.end_function_step wasm guestHost limits completed rfl
    simpa [step, completed, resumed, updated, entered, caller, ReceiptSubtraction.frame,
      setStackPointer, globalsRestored, SorobanLean.Wasm.Value.type] using ended
  have actual : before = state := by simp only [before, ReceiptSubtraction.frame, ← code, ← stack]
  exact ⟨wire, objects, written, decoded, allocated,
    actual ▸ .next enter (prepared.trans (encoded.trans (finished.trans (.next leave .refl)))), stores⟩

private def refundSourceType : FuncType := ⟨#[.i64, .i64, .i64, .i64, .i64], none⟩

private def storeWord (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)

private def prepareRefundAmount : List Instr := [.localGet 6, .localGet 3, .localGet 4]

private def storeRefundAddress (index : Nat) (offset : BitVec 32) : List Instr :=
  [.localGet 6, .localGet index, storeWord offset]

private def refundSources : List Instr :=
  storeWord 16 :: (storeRefundAddress 2 8 ++ storeRefundAddress 1 0)

/-- The f58 instructions through the final source-word store. -/
def refundSourceCode : List Instr :=
  allocateScratch 48 6 ++ prepareRefundAmount ++ .call 133 :: refundSources

/-- Check the Pool f58 type, locals, and straight-line prefix before the vector copy. -/
def poolRepaySourcesChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 58 ∧ (VM.functionType wasm 58).toOption = some refundSourceType) &&
  (wasm.functions[58 - wasm.imports.size]?).any (fun fn =>
    fn.locals == #[(2, .i32)] && checksPrefix refundSourceCode fn.body)

private theorem checked_sources {wasm : Module} (checked : poolRepaySourcesChecked wasm = true) :
    ∃ fn rest, wasm.imports.size ≤ 58 ∧ wasm.functions[58 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 58 = .ok refundSourceType ∧ fn.locals = #[(2, .i32)] ∧
      fn.body = refundSourceCode ++ rest := by
  obtain ⟨abi, function⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨isDefined, accepted⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm 58 = .ok refundSourceType := by
    cases type : VM.functionType wasm 58 <;> simp_all [Except.toOption]
  cases found : wasm.functions[58 - wasm.imports.size]? with
  | none => simp [found] at function
  | some fn =>
    have ⟨locals, body⟩ : (fn.locals == #[(2, .i32)]) = true ∧
        checksPrefix refundSourceCode fn.body = true := by
      simpa [found, Bool.and_eq_true] using function
    obtain ⟨rest, code⟩ := ReceiptSubtraction.checked_has_prefix body
    exact ⟨fn, rest, isDefined, rfl, signature, beq_iff_eq.mp locals, code⟩

/-- The five arguments forwarded by Pool f57 to the positive-refund helper. -/
structure RefundSourceArgs where
  asset : Word
  sender : Word
  payer : Word
  low : Word
  high : Word

/-- The f58 parameter locals and its two scratch locals. -/
def RefundSourceArgs.locals (args : RefundSourceArgs) (base : BitVec 32) :
    Array SorobanLean.Wasm.Value :=
  #[.i64 args.asset, .i64 args.sender, .i64 args.payer, .i64 args.low, .i64 args.high, .i32 0, .i32 base]

/-- The f58 operands in Wasm stack order. -/
def RefundSourceArgs.operands (args : RefundSourceArgs) (tail : List SorobanLean.Wasm.Value) :
    List SorobanLean.Wasm.Value :=
  .i64 args.high :: .i64 args.low :: .i64 args.payer :: .i64 args.sender :: .i64 args.asset :: tail

/-- The live f58 frame after populating its source slots. -/
def RefundSourceArgs.afterStores (args : RefundSourceArgs) (state : VM.State GuestLedger.State)
    (base : BitVec 32) (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (continuation : List Instr) (objects : GuestObjects.Table) (memory : MemoryState) : VM.State GuestLedger.State :=
  let allocated := setStackPointer state base
  { allocated with
    frame := {result := none, locals := args.locals base, code := continuation}
    callers := (frame state state.frame.locals rest tail).frame :: state.callers
    «host» := {state.host with objects}
    inst := {allocated.inst with memory := some memory} }

private theorem storeExists (memory : MemoryState) (base : BitVec 32) (offset : Nat) (word : Word)
    (narrow : offset < 2^32) (bounds : base.toNat + offset + 8 ≤ memory.bytes.size) :
    ∃ bytes, Memory.store memory.bytes base (BitVec.ofNat 32 offset) 8 word = .ok bytes := by
  have index : (BitVec.ofNat 32 offset).toNat = offset := by simp [Nat.mod_eq_of_lt narrow]
  refine ⟨Memory.writeBytes memory.bytes (base.toNat + offset) (Memory.disassembleLE word.toNat 8), ?_⟩
  simp [Memory.store, Memory.effectiveAddress, index, bounds]

private theorem storesRefundSources (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (args : RefundSourceArgs) (base : BitVec 32) (wire : Word)
    (memory : MemoryState) (rest : List Instr) (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 24 ≤ memory.bytes.size) :
    ∃ amountBytes payerBytes finalBytes,
      Memory.store memory.bytes base 16 8 wire = .ok amountBytes ∧
      Memory.store amountBytes base 8 8 args.payer = .ok payerBytes ∧
      Memory.store payerBytes base 0 8 args.sender = .ok finalBytes ∧
      VM.Advances (VM.step wasm guestHost limits)
        (frame state (args.locals base) (refundSources ++ rest) [.i64 wire, .i32 base])
        (frame {state with inst := {state.inst with memory := some {memory with bytes := finalBytes}}}
          (args.locals base) rest) := by
  let step := VM.step wasm guestHost limits
  obtain ⟨amountBytes, amountWritten⟩ := storeExists memory base 16 wire (by decide) (by omega)
  let amountMemory := {memory with bytes := amountBytes}
  have amountSize : amountBytes.size = memory.bytes.size := (Memory.store_spec amountWritten).1
  obtain ⟨payerBytes, payerWritten⟩ :=
    storeExists amountMemory base 8 args.payer (by decide) (by change _ ≤ amountBytes.size; omega)
  let payerMemory := {memory with bytes := payerBytes}
  have payerSize : payerBytes.size = memory.bytes.size := (Memory.store_spec payerWritten).1.trans amountSize
  obtain ⟨finalBytes, senderWritten⟩ :=
    storeExists payerMemory base 0 args.sender (by decide) (by change _ ≤ payerBytes.size; omega)
  let afterWord (bytes : Memory.LinearMemory) :=
    {state with inst := {state.inst with memory := some {memory with bytes}}}
  let locals := args.locals base
  let payerCode := storeRefundAddress 2 8 ++ storeRefundAddress 1 0 ++ rest
  let senderCode := storeRefundAddress 1 0 ++ rest
  let atAmount := frame state locals (storeWord 16 :: payerCode) [.i64 wire, .i32 base]
  let atPayer := frame (afterWord amountBytes) locals (storeWord 8 :: senderCode) [.i64 args.payer, .i32 base]
  let atSender := frame (afterWord payerBytes) locals (storeWord 0 :: rest) [.i64 args.sender, .i32 base]
  have amountStore : step atAmount = .next (frame (afterWord amountBytes) locals payerCode) :=
    ReceiptSubtraction.step_store_i64 wasm guestHost limits
      (frame state locals []) memory base 16 wire amountBytes payerCode visible amountWritten
  have payerReady : VM.Advances step (frame (afterWord amountBytes) locals payerCode) atPayer :=
    .next rfl (.next rfl .refl)
  have payerStore : step atPayer = .next (frame (afterWord payerBytes) locals senderCode) :=
    ReceiptSubtraction.step_store_i64 wasm guestHost limits
      (frame (afterWord amountBytes) locals []) amountMemory base 8 args.payer payerBytes
      senderCode rfl payerWritten
  have senderReady : VM.Advances step (frame (afterWord payerBytes) locals senderCode) atSender :=
    .next rfl (.next rfl .refl)
  have senderStore : step atSender = .next (frame (afterWord finalBytes) locals rest) :=
    ReceiptSubtraction.step_store_i64 wasm guestHost limits
      (frame (afterWord payerBytes) locals []) payerMemory base 0 args.sender finalBytes rest rfl senderWritten
  exact ⟨amountBytes, payerBytes, finalBytes, amountWritten, payerWritten, senderWritten,
    .next amountStore (payerReady.trans (.next payerStore (senderReady.trans (.next senderStore .refl))))⟩

set_option maxHeartbeats 1200000 in
/-- Starting at the actual f58 call, execute its scratch allocation, the
f133 amount wrapper, and the three source writes. The trace resumes inside
f58 at its next instruction with the caller frame below it. -/
theorem poolRepayWritesRefundSources {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (amountChecked : poolRepayAmountChecked pool.core = true)
    (sourcesChecked : poolRepaySourcesChecked pool.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (args : RefundSourceArgs) (memory : MemoryState)
    (old : BitVec 32) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (code : state.frame.code = .call 58 :: rest) (stack : state.frame.stack = args.operands tail)
    (pointer : state.inst.globals[0]? = some (.i32 old)) (visible : state.inst.memory = some memory)
    (sourceBounds : (old - 48).toNat + 24 ≤ memory.bytes.size)
    (amountBounds : (old - 48 - 16).toNat + 16 ≤ memory.bytes.size)
    (localsRoom : 7 ≤ limits.locals)
    (objectRoom : ReceiptEncoding.needsObject args.high args.low ≠ 0#32 → state.host.objects.size < 2^31) :
    let step := VM.step pool.core (LinkedLedger.contractFrameHost 28 pool.core ctx runChild) limits
    let base := old - 48
    ∃ fn continuation wire objects headerBytes encodedBytes amountBytes payerBytes finalBytes,
      pool.core.imports.size ≤ 58 ∧ pool.core.functions[58 - pool.core.imports.size]? = some fn ∧
      fn.body = refundSourceCode ++ continuation ∧
      GuestInt256.decode objects wire = .ok (.int128 .signed (args.high ++ args.low)) ∧
      (objects = if ReceiptEncoding.needsObject args.high args.low = 0#32 then state.host.objects
        else state.host.objects.push (.int128 .signed (args.high ++ args.low))) ∧
      Memory.store memory.bytes (base - 16) 0 8 (0#64) = .ok headerBytes ∧
      Memory.store headerBytes (base - 16) 8 8 wire = .ok encodedBytes ∧
      Memory.store encodedBytes base 16 8 wire = .ok amountBytes ∧
      Memory.store amountBytes base 8 8 args.payer = .ok payerBytes ∧
      Memory.store payerBytes base 0 8 args.sender = .ok finalBytes ∧
      VM.Advances step state
        (args.afterStores state base rest tail continuation objects {memory with bytes := finalBytes}) := by
  dsimp only
  let wasm := pool.core
  let guestHost := LinkedLedger.contractFrameHost 28 wasm ctx runChild
  let step := VM.step wasm guestHost limits
  let base := old - 48
  obtain ⟨fn, continuation, defined, found, signature, locals, body⟩ := checked_sources sourcesChecked
  let before := frame state state.frame.locals (.call 58 :: rest) (args.operands tail)
  let caller := (frame state state.frame.locals rest tail).frame
  let entered : VM.State GuestLedger.State := {state with
    frame := {result := none, locals := args.locals 0, code := fn.body}
    callers := caller :: state.callers }
  have enters : step before = .next entered := by
    have call := VM.call_defined_step wasm guestHost limits before rest 58 refundSourceType fn defined found signature
    have room : ¬ 7 > limits.locals := Nat.not_lt.mpr localsRoom
    simpa [step, before, entered, caller, refundSourceType, ReceiptSubtraction.frame,
      RefundSourceArgs.locals, RefundSourceArgs.operands, locals, SorobanLean.Wasm.Value.type,
      ValType.zero, room, Array.replicate_succ] using call
  let afterCall := refundSources ++ continuation
  let callCode := .call 133 :: afterCall
  let allocRest := prepareRefundAmount ++ callCode
  let allocated := frame (setStackPointer entered base) (args.locals base) allocRest
  have allocatedScratch : VM.Advances step entered allocated := by
    have allocation := allocatesScratch wasm guestHost amountChecked limits entered old 48 6 allocRest 0 pointer rfl
    have flow : fn.body = allocateScratch 48 6 ++ allocRest := by
      rw [body]
      rfl
    have updatedLocals : (args.locals 0).setIfInBounds 6 (.i32 (old - 48)) = args.locals base := by
      rfl
    simpa only [entered, allocated, ReceiptSubtraction.frame, flow, updatedLocals] using allocation
  let atAmount := frame allocated allocated.frame.locals callCode
    [.i64 args.high, .i64 args.low, .i32 base]
  have prepared : VM.Advances step allocated atAmount := .next rfl (.next rfl (.next rfl .refl))
  have basePointer : atAmount.inst.globals[0]? = some (.i32 base) :=
    Array.getElem?_setIfInBounds_self_of_lt (Array.getElem?_eq_some_iff.mp pointer).1
  obtain ⟨wire, objects, bytes, decoded, objectEffect, amountDone, ⟨middle, firstStore, stored⟩⟩ :=
    poolRepayAmountCall pool amountChecked ctx runChild limits atAmount memory base args.low args.high
      [.i32 base] afterCall rfl rfl basePointer visible amountBounds (by omega) objectRoom
  let encoded : MemoryState := {memory with bytes}
  let afterAmount : VM.State GuestLedger.State := {allocated with
    «host» := {state.host with objects}
    inst := {allocated.inst with memory := some encoded} }
  have midSize : middle.size = memory.bytes.size := (Memory.store_spec firstStore).1
  have finalSize : bytes.size = memory.bytes.size := (Memory.store_spec stored).1.trans midSize
  obtain ⟨amountBytes, payerBytes, finalBytes, amountWritten, payerWritten, senderWritten, writes⟩ :=
    storesRefundSources wasm guestHost limits afterAmount args base wire encoded
    continuation rfl (by change base.toNat + 24 ≤ bytes.size; rw [finalSize]; exact sourceBounds)
  have actual : before = state := by simp only [before, ReceiptSubtraction.frame, ← code, ← stack]
  exact ⟨fn, continuation, wire, objects, middle, bytes, amountBytes, payerBytes, finalBytes,
    defined, found, body, decoded, objectEffect, firstStore, stored, amountWritten, payerWritten, senderWritten,
    actual ▸ .next enters (allocatedScratch.trans (prepared.trans (amountDone.trans writes)))⟩

end LendingRepay.Amount

#audit_soroban_theorem LendingRepay.Amount.poolRepayAmountStatusOneTraps
#audit_soroban_theorem LendingRepay.Amount.poolRepayAmountCall
#audit_soroban_theorem LendingRepay.Amount.poolRepayWritesRefundSources
