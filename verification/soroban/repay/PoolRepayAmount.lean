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

private def allocateScratch : List Instr :=
  [.globalGet 0, .const (.i32 16), .numeric (.bin .i32 .sub), .localTee 2, .globalSet 0]

private def encoderOperands : List Instr := [.localGet 2, .localGet 0, .localGet 1, .call 87]

private def readStatus : List Instr :=
  [.localGet 2, .memory (.load .i64 8 false 3 0), .const (.i64 1), .numeric (.rel .i64 .eq)]

private def statusGuard : Instr := .ite none [.unreachable] []

private def loadWord : List Instr := [.localGet 2, .memory (.load .i64 8 false 3 8)]

private def restoreScratch : List Instr :=
  [.localGet 2, .const (.i32 16), .numeric (.bin .i32 .add), .globalSet 0]

private def returnCode : List Instr := loadWord ++ restoreScratch

private def afterEncoder : List Instr := readStatus ++ statusGuard :: returnCode

private def wrapperCode : List Instr := allocateScratch ++ encoderOperands ++ afterEncoder

private def checkedTail : List Instr → Bool
  | .ite none [.unreachable] [] :: rest =>
      checksPrefix returnCode rest && decide (rest.length = returnCode.length)
  | _ => false

private def checkedBody (body : List Instr) : Bool :=
  let flat := allocateScratch ++ encoderOperands ++ readStatus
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
  have drop : (allocateScratch ++ encoderOperands ++ readStatus ++ suffix).drop
      (allocateScratch ++ encoderOperands ++ readStatus).length = suffix := by simp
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

private def setStackPointer (state : VM.State σ) (pointer : BitVec 32) : VM.State σ :=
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

private theorem reestablishStackPointer (state : VM.State σ) (old scratch : BitVec 32)
    (found : state.inst.globals[0]? = some (.i32 old)) :
    (setStackPointer (setStackPointer state scratch) old).inst.globals = state.inst.globals := by
  have inBounds := (Array.getElem?_eq_some_iff.mp found).1
  simp only [setStackPointer, Array.setIfInBounds_setIfInBounds]
  apply Array.ext_getElem?
  intro i
  cases i with
  | zero => rw [Array.getElem?_setIfInBounds_self_of_lt inBounds, found]
  | succ i => exact Array.getElem?_setIfInBounds_ne (by omega)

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
  let atSet := frame state (amountLocals lo hi scratch) (.globalSet 0 :: rest) [.i32 scratch]
  let placed := frame (setStackPointer state scratch) (amountLocals lo hi scratch) rest
  let afterGet := [.const (.i32 16), .numeric (.bin .i32 .sub), .localTee 2, .globalSet 0] ++ rest
  have first : step (frame state (amountLocals lo hi 0) wrapperCode) =
      .next (frame state (amountLocals lo hi 0) afterGet [.i32 old]) := by
    have read := VM.global_get_step wasm guestHost limits (frame state (amountLocals lo hi 0) [])
      afterGet 0
    simpa [step, ReceiptSubtraction.frame, wrapperCode, allocateScratch, afterGet, rest, pointer] using read
  have set : step atSet = .next placed :=
    setsStackPointer wasm guestHost checked limits (frame state (amountLocals lo hi scratch) []) rest scratch []
  exact .next first (.next rfl (.next rfl (.next rfl (.next set
    (.next rfl (.next rfl (.next rfl .refl)))))))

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
      fn.body.drop (allocateScratch.length + encoderOperands.length) = afterEncoder) ∧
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
  have restore := setsStackPointer wasm guestHost checked limits passed [] (scratch + 16) [.i64 wire]
  have continuation : VM.Advances step passed
      (frame (setStackPointer passed (scratch + 16)) passed.frame.locals [] [.i64 wire]) :=
    .next rfl (.next load (.next rfl (.next rfl (.next rfl (.next restore .refl)))))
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

end LendingRepay.Amount

#audit_soroban_theorem LendingRepay.Amount.poolRepayAmountStatusOneTraps
#audit_soroban_theorem LendingRepay.Amount.poolRepayAmountCall

open SorobanLean.Host SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [poolPath] := args | throw (IO.userError "expected Pool Wasm path")
  let bytes ← IO.FS.readBinFile poolPath
  unless LinkedLedger.codeHash bytes ==
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "Pool Wasm differs from the v2.1.0 SHA-256 pin")
  let .ok pool := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless LendingRepay.Amount.poolRepayAmountChecked pool.core do
    throw (IO.userError "Pool f133 amount wrapper or f87 encoder differs from the checked release")
  IO.println "Pool repay amount wrapper and shared signed-i128 encoder match."
