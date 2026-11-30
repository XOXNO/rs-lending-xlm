import PauseStorage
import ReceiptSubtraction

namespace LendingController.PauseReader

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev frame := @ReceiptSubtraction.frame

private def presentPrefix : List Instr :=
  [.localGet 0, .const (.i64 2)]

private def inspectWord : List Instr :=
  [.localTee 0, .const (.i64 254), .numeric (.bin .i64 .and), .numeric (.eqz .i64),
    .numeric (.eqz .i32), .brIf 1, .localGet 0, .numeric .wrapI64]

private def readPresent : List Instr :=
  presentPrefix ++ .call 0 :: inspectWord

private def returnBool : List Instr :=
  [.const (.i32 1), .numeric (.bin .i32 .and), .ret]

private def chooseRead : Instr := .ite (some .i32) readPresent [.const (.i32 0)]

private def presenceRequest : List Instr :=
  [.localTee 0, .const (.i64 2), .call 69]

def readerAfterKey : List Instr :=
  presenceRequest ++ chooseRead :: returnBool

private def presenceType : FuncType := ⟨#[.i64, .i64], some .i32⟩

private def presenceHelper : List Instr :=
  [.localGet 0, .localGet 1, .call 42, .const (.i64 1), .numeric (.rel .i64 .eq)]

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  wasm.functions[index - wasm.imports.size]?

private def exactCode (expected actual : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix expected actual && decide (actual.length = expected.length)

private theorem exact_code {expected actual : List Instr} (checked : exactCode expected actual = true) :
    actual = expected := by
  obtain ⟨starts, length⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix starts
  have empty : rest.length = 0 := by
    have equality := of_decide_eq_true length
    rw [List.length_append] at equality
    omega
  simp [List.length_eq_zero_iff.mp empty]

private def readerBodyChecked : List Instr → Bool
  | [.block none (.call 448 :: .localTee 0 :: .const (.i64 durability) :: .call 69 ::
      .ite (some .i32) present [.const (.i32 fallback)] :: [.const (.i32 mask),
        .numeric (.bin .i32 .and), .ret]), .unreachable] =>
    decide (durability = 2 ∧ fallback = 0 ∧ mask = 1) && exactCode readPresent present
  | _ => false

def controllerPauseReaderChecked (wasm : Module) : Bool :=
  PauseStorage.controllerPauseImportsChecked wasm &&
  decide (wasm.imports.size ≤ 69 ∧ wasm.imports.size ≤ 427 ∧
    (VM.functionType wasm 69).toOption = some presenceType ∧
    (VM.functionType wasm 427).toOption = some ⟨#[], some .i32⟩) &&
  (functionAt wasm 69).any (fun fn => fn.locals.isEmpty && exactCode presenceHelper fn.body) &&
  (functionAt wasm 427).any (fun fn => fn.locals == #[(1, .i64)] && readerBodyChecked fn.body)

theorem checked_reader_code {wasm : Module} (checked : controllerPauseReaderChecked wasm = true) :
    ∃ fn, functionAt wasm 427 = some fn ∧ fn.locals = #[(1, .i64)] ∧
      fn.body = [.block none (.call 448 :: readerAfterKey), .unreachable] := by
  have accepted := (Bool.and_eq_true_iff.mp checked).2
  cases found : functionAt wasm 427 with
  | none => simp [found] at accepted
  | some fn =>
    have yes : (fn.locals == #[(1, .i64)] && readerBodyChecked fn.body) = true := by
      simpa [found] using accepted
    obtain ⟨locals, body⟩ := Bool.and_eq_true_iff.mp yes
    refine ⟨fn, rfl, beq_iff_eq.mp locals, ?_⟩
    unfold readerBodyChecked at body
    split at body
    next present fallback mask durability matched =>
      obtain ⟨constants, code⟩ := Bool.and_eq_true_iff.mp body
      obtain ⟨rfl, rfl, rfl⟩ := of_decide_eq_true constants
      rw [matched, exact_code code]
      rfl
    next => contradiction

/-- The state immediately before the released Boolean-selection instruction.
    The first outer label is f427's guard block. -/
def decodeState (state : VM.State σ) (keyWire : BitVec 64) (present : Bool) : VM.State σ :=
  { state with frame := {
      result := some .i32
      locals := #[.i64 keyWire]
      stack := [.i32 (if present then 1 else 0)]
      code := chooseRead :: returnBool
      labels := [⟨.block, none, [], [.unreachable]⟩] } }

private def resumed (state : VM.State σ) (caller : VM.Frame) (callers : List VM.Frame)
    (paused : Bool) : VM.State σ :=
  { state with frame := { caller with stack := .i32 (if paused then 1 else 0) :: caller.stack }, callers }

private theorem returns_boolean (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (caller : VM.Frame) (callers : List VM.Frame) (paused : Bool)
    (hasCaller : state.callers = caller :: callers) (result : state.frame.result = some .i32) :
    VM.step wasm callback limits { state with frame := { state.frame with
      code := [.ret], stack := [.i32 (if paused then 1 else 0)] } } =
      .next (resumed state caller callers paused) := by
  let ready := { state with frame := { state.frame with stack := [.i32 (if paused then 1 else 0)] } }
  have retry := VM.return_step wasm callback limits ready []
  have branch := VM.branch_to_function wasm callback limits ready []
  dsimp only [ready] at retry branch
  rw [branch, result, hasCaller] at retry
  simpa [resumed, result, hasCaller, SorobanLean.Wasm.Value.type] using retry

private theorem missing_chooses_default (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (keyWire : BitVec 64) (caller : VM.Frame) (callers : List VM.Frame)
    (hasCaller : state.callers = caller :: callers) :
    VM.Advances (VM.step wasm callback limits) (decodeState state keyWire false)
      (resumed state caller callers false) := by
  let before := decodeState state keyWire false
  let atDefault := { before with frame := { before.frame with
    labels := ⟨.block, some .i32, [], returnBool⟩ :: before.frame.labels
    code := [.const (.i32 0)]
    stack := [] } }
  let ready := frame before before.frame.locals [.ret] [.i32 0]
  have advances : VM.Advances (VM.step wasm callback limits) before ready :=
    .next (show VM.step wasm callback limits before = .next atDefault from rfl)
      (.next rfl (.next rfl (.next rfl (.next rfl .refl))))
  have finish : VM.step wasm callback limits ready = .next (resumed state caller callers false) :=
    returns_boolean wasm callback limits ready caller callers false hasCaller rfl
  exact advances.trans (.next finish .refl)

/-- In the released f427 body, an absent pause key takes the no-read branch
    and returns a false Boolean to the saved caller. -/
theorem loaded_pause_reader_defaults_false {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerPauseReaderChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (keyWire : BitVec 64) (caller : VM.Frame)
    (callers : List VM.Frame) (hasCaller : state.callers = caller :: callers) :
    (∃ fn, functionAt artifact.core 427 = some fn ∧
      fn.body = [.block none (.call 448 :: readerAfterKey), .unreachable]) ∧
    VM.Advances (VM.step artifact.core (LinkedLedger.contractFrameHost 28 artifact.core ctx nested) limits)
      (decodeState state keyWire false) (resumed state caller callers false) := by
  obtain ⟨fn, found, _, body⟩ := checked_reader_code checked
  exact ⟨⟨fn, found, body⟩, missing_chooses_default _ _ _ _ _ _ _ hasCaller⟩

private theorem checked_imports {wasm : Module} (checked : controllerPauseReaderChecked wasm = true) :
    PauseStorage.controllerPauseImportsChecked wasm = true := by
  simp only [controllerPauseReaderChecked, Bool.and_eq_true] at checked
  exact checked.1.1.1

/-- From the present branch, the checked Wasm reads the exact Paused instance
    entry and converts either canonical Boolean word to the same i32 value.
    The saved caller receives only that value and the storage read's state. -/
theorem loaded_pause_reader_returns_stored_bool {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerPauseReaderChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (keyWire : BitVec 64)
    (caller : VM.Frame) (callers : List VM.Frame) (paused : Bool) (deadline : Option UInt32)
    (wireSource : Option (BitVec 64)) (canonical : PauseStorage.CanonicalBoolSource paused wireSource)
    (hasCaller : state.callers = caller :: callers)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok PauseStorage.key)
    (stored : state.host.store (ctx.storage.slot .instance PauseStorage.key) =
      some ⟨⟨.bool paused, wireSource⟩, deadline⟩) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    VM.Advances (VM.step artifact.core callback limits) (decodeState state keyWire true)
      (resumed { state with «host» := PauseStorage.afterRead state.host } caller callers paused) := by
  intro callback
  let step := VM.step artifact.core callback limits
  let before := decodeState state keyWire true
  let selected := { before with frame := { before.frame with
    labels := ⟨.block, some .i32, [], returnBool⟩ :: before.frame.labels
    code := readPresent
    stack := [] } }
  let atImport := frame selected before.frame.locals [.call 0] [.i64 2, .i64 keyWire]
  let afterImport := { selected with «host» := PauseStorage.afterRead state.host }
  let inspected := frame afterImport before.frame.locals inspectWord [.i64 (Value.fromBool paused)]
  have start : VM.Advances step before
      (frame atImport before.frame.locals (.call 0 :: inspectWord) [.i64 2, .i64 keyWire]) :=
    .next (show step before = .next selected from rfl) (.next rfl (.next rfl .refl))
  have reads : step (frame atImport before.frame.locals (.call 0 :: inspectWord) [.i64 2, .i64 keyWire]) =
      .next inspected :=
    PauseStorage.linked_pause_get_step artifact (checked_imports checked) ctx nested limits
      atImport keyWire paused deadline wireSource canonical inspectWord [] rfl decoded stored
  let readyBase := { before with «host» := PauseStorage.afterRead state.host }
  let ready := frame readyBase #[.i64 (Value.fromBool paused)] [.ret] [.i32 (if paused then 1 else 0)]
  have compares : VM.Advances step inspected ready := by
    cases paused <;>
      exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
        (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl))))))))))
  have finish : step ready = .next
      (resumed { state with «host» := PauseStorage.afterRead state.host } caller callers paused) :=
    returns_boolean artifact.core callback limits ready caller callers paused hasCaller rfl
  exact start.trans (.next reads (compares.trans (.next finish .refl)))

private theorem checked_presence_helper {wasm : Module} (checked : controllerPauseReaderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 69 ∧ VM.functionType wasm 69 = .ok presenceType ∧
      functionAt wasm 69 = some fn ∧ fn.locals = #[] ∧ fn.body = presenceHelper := by
  simp only [controllerPauseReaderChecked, Bool.and_eq_true] at checked
  obtain ⟨defined, _, signature, _⟩ := of_decide_eq_true checked.1.1.2
  have typed : VM.functionType wasm 69 = .ok presenceType := by
    cases actual : VM.functionType wasm 69 <;> simp_all [Except.toOption]
  have code := checked.1.2
  cases found : functionAt wasm 69 with
  | none => simp [found] at code
  | some fn =>
    have accepted : (fn.locals.isEmpty && exactCode presenceHelper fn.body) = true := by
      simpa [found] using code
    obtain ⟨locals, body⟩ := Bool.and_eq_true_iff.mp accepted
    exact ⟨fn, defined, typed, rfl, Array.isEmpty_iff.mp locals, exact_code body⟩

/-- State inside f427 when its Paused-key builder returns an i64 handle. -/
def afterKeyState (state : VM.State σ) (keyWire : BitVec 64) : VM.State σ :=
  { state with frame := {
      result := some .i32
      locals := #[.i64 0]
      stack := [.i64 keyWire]
      code := readerAfterKey
      labels := [⟨.block, none, [], [.unreachable]⟩] } }

/-- The released reader performs the storage presence check with instance
    durability. It branches only on whether the decoded Pause slot exists. -/
theorem loaded_pause_reader_selects_presence {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerPauseReaderChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (keyWire : BitVec 64)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok PauseStorage.key)
    (capacity : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let present := (state.host.store (ctx.storage.slot .instance PauseStorage.key)).isSome
    VM.Advances (VM.step artifact.core callback limits) (afterKeyState state keyWire)
      (decodeState { state with «host» := PauseStorage.afterRead state.host } keyWire present) := by
  intro callback present
  obtain ⟨fn, defined, typed, found, locals, code⟩ := checked_presence_helper checked
  let step := VM.step artifact.core callback limits
  let before := afterKeyState state keyWire
  let tail := chooseRead :: returnBool
  let ready := frame before #[.i64 keyWire] (.call 69 :: tail) [.i64 2, .i64 keyWire]
  let saved := (frame before #[.i64 keyWire] tail []).frame
  let helper := { before with
    frame := { result := some .i32, locals := #[.i64 keyWire, .i64 2], code := presenceHelper }
    callers := saved :: before.callers }
  have enter : step ready = .next helper := by
    have invoke := VM.call_defined_step artifact.core callback limits ready tail
      69 presenceType fn defined found typed
    dsimp only [ready, frame] at invoke
    simpa [step, ready, ReceiptSubtraction.frame, helper, presenceType, SorobanLean.Wasm.Value.type, locals, code,
      Nat.not_lt.mpr capacity, saved] using invoke
  let compare : List Instr := [.const (.i64 1), .numeric (.rel .i64 .eq)]
  let atImport := frame helper helper.frame.locals (.call 42 :: compare) [.i64 2, .i64 keyWire]
  let afterImport := { helper with «host» := PauseStorage.afterRead state.host }
  have callStep : step atImport =
      .next (frame afterImport helper.frame.locals compare [.i64 (Value.fromBool present)]) :=
    PauseStorage.linked_pause_has_step artifact (checked_imports checked) ctx nested limits atImport keyWire
      compare [] rfl decoded
  let compared := frame afterImport helper.frame.locals [] [.i32 (if present then 1 else 0)]
  have stepsToCompared : VM.Advances step
      (frame afterImport helper.frame.locals compare [.i64 (Value.fromBool present)]) compared := by
    dsimp only [compared]
    generalize present = flag
    cases flag <;> exact .next rfl (.next rfl .refl)
  have returnStep : step compared =
      .next (decodeState { state with «host» := PauseStorage.afterRead state.host } keyWire present) := by
    dsimp only [compared, decodeState]
    generalize present = flag
    cases flag <;> rfl
  exact .next rfl (.next rfl (.next enter (.next rfl (.next rfl
    (.next callStep (stepsToCompared.trans (.next returnStep .refl)))))))

/-- With a decoded pause key, the checked reader returns the Boolean stored
    in that slot, or false when it is absent, through the actual linked Host
    imports. The result specifies both executable-reference projections. -/
theorem loaded_pause_reader_returns_effective_flag {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (checked : controllerPauseReaderChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (keyWire : BitVec 64)
    (caller : VM.Frame) (callers : List VM.Frame) (paused : Option Bool) (deadline : Option UInt32)
    (wireSource : Option (BitVec 64))
    (canonical : ∀ flag, paused = some flag → PauseStorage.CanonicalBoolSource flag wireSource)
    (hasCaller : state.callers = caller :: callers)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok PauseStorage.key)
    (stored : state.host.store (ctx.storage.slot .instance PauseStorage.key) =
      paused.map (fun flag => ⟨⟨.bool flag, wireSource⟩, deadline⟩))
    (capacity : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let afterHas := PauseStorage.afterRead state.host
    let final := if paused.isSome then PauseStorage.afterRead afterHas else afterHas
    VM.Advances (VM.step artifact.core callback limits) (afterKeyState state keyWire)
      (resumed { state with «host» := final } caller callers (paused.getD false)) := by
  dsimp only
  let afterHas := { state with «host» := PauseStorage.afterRead state.host }
  have presence := loaded_pause_reader_selects_presence artifact checked ctx nested limits state keyWire decoded capacity
  dsimp only at presence
  rw [stored] at presence
  cases paused with
  | none =>
    have absent := loaded_pause_reader_defaults_false artifact checked ctx nested limits
      afterHas keyWire caller callers hasCaller
    exact presence.trans absent.2
  | some flag =>
    have unchanged : afterHas.host.store (ctx.storage.slot .instance PauseStorage.key) =
        state.host.store (ctx.storage.slot .instance PauseStorage.key) :=
      GuestExecutableStorage.storage_projection_ordinary state.host.contractTtl state.host.store
        (ctx.storage.slot .instance PauseStorage.key) rfl
    have saved := unchanged.trans stored
    exact presence.trans (loaded_pause_reader_returns_stored_bool artifact checked ctx nested limits
      afterHas keyWire caller callers flag deadline wireSource (canonical flag rfl) hasCaller decoded saved)

end LendingController.PauseReader

#audit_soroban_theorem LendingController.PauseReader.checked_reader_code
#audit_soroban_theorem LendingController.PauseReader.loaded_pause_reader_defaults_false
#audit_soroban_theorem LendingController.PauseReader.loaded_pause_reader_returns_stored_bool
#audit_soroban_theorem LendingController.PauseReader.loaded_pause_reader_selects_presence
#audit_soroban_theorem LendingController.PauseReader.loaded_pause_reader_returns_effective_flag
