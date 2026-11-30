import ContractError

namespace LendingVerification.CreditReceiver

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open ReceiptSubtraction (checksPrefix checked_has_prefix frame step_load_i32)

private def selfError : List Instr := ContractError.rejectCode ContractError.controllerSite 19042 133
private def spokeError : List Instr := ContractError.rejectCode ContractError.controllerSite 18776 310
private def modeError : List Instr := ContractError.rejectCode ContractError.controllerSite 19000 25

private def accountLoad : List Instr := [.localGet 0, .localGet 3, .call 156]
private def loadAt (offset : BitVec 32) : Instr := .memory (.load .i32 4 false 2 offset)
private def compareSpokes : List Instr :=
  [.localGet 0, loadAt 24, .localGet 2, .numeric (.rel .i32 .ne)]
private def checkMode : List Instr := [.localGet 0, loadAt 28, .brIf 2, .ret]
private def afterAccountLoad : List Instr := compareSpokes ++ .brIf 1 :: checkMode
private def nonSelf : List Instr := accountLoad ++ afterAccountLoad
private def helperBody : List Instr :=
  .block none
    (.block none
      ([.localGet 1, .localGet 3, .numeric (.rel .i64 .ne), .ite none nonSelf []] ++ selfError)
      :: spokeError) :: modeError

private def functionAt (wasm : Module) (index : Nat) : Option Function := do
  guard (wasm.imports.size ≤ index)
  wasm.functions[index - wasm.imports.size]?

private def helperPrefix : List Instr := accountLoad ++ compareSpokes ++ [.brIf 1, .localGet 0, loadAt 28, .brIf 2]

private def endsAtReturn (code : List Instr) : Bool :=
  match code.drop helperPrefix.length with
  | [.ret] => checksPrefix helperPrefix code
  | _ => false

private def helperChecked : List Instr → Bool
  | .block none (.block none (.localGet 1 :: .localGet 3 :: .numeric (.rel .i64 .ne) ::
        .ite none yes [] :: self) :: spoke) :: mode =>
    endsAtReturn yes && ContractError.rejectCodeChecked ContractError.controllerSite 19042 133 self &&
      ContractError.rejectCodeChecked ContractError.controllerSite 18776 310 spoke &&
      ContractError.rejectCodeChecked ContractError.controllerSite 19000 25 mode
  | _ => false

private theorem checked_helper {code : List Instr} (checked : helperChecked code = true) :
    code = helperBody := by
  unfold helperChecked at checked
  split at checked
  next yes self spoke mode =>
    obtain ⟨⟨⟨ret, selfOk⟩, spokeOk⟩, modeOk⟩ := by
      simpa only [Bool.and_eq_true] using checked
    have shape : yes = nonSelf := by
      unfold endsAtReturn at ret
      split at ret
      next exactReturn =>
        obtain ⟨rest, code⟩ := checked_has_prefix ret
        have suffix := congrArg (List.drop helperPrefix.length) code
        rw [exactReturn, List.drop_left] at suffix
        rw [code, ← suffix]
        rfl
      next => contradiction
    rw [shape, ContractError.checked_reject_code selfOk,
      ContractError.checked_reject_code spokeOk, ContractError.checked_reject_code modeOk]
    rfl
  next => contradiction

private def existingReceiverCall : List Instr :=
  [.localGet 4, .const (.i32 688), .numeric (.bin .i32 .add), .localGet 24, .localGet 4,
    loadAt 40, .localGet 15, .call 269, .localGet 15, .localGet 0, .localGet 4,
    .memory (.load .i64 8 false 3 688), .call 173]

private def blockSuffixes : Nat → List Instr → List (List Instr)
  | 0, _ => []
  | depth + 1, body => (List.range body.length).map (fun i => body.drop i) ++ body.flatMap fun
    | .block _ nested | .loop _ nested => blockSuffixes depth nested
    | .ite _ yes no => blockSuffixes depth yes ++ blockSuffixes depth no
    | _ => []

private def creditCase : List Instr → Bool
  | .localGet 28 :: .const (.i64 mode) :: .numeric (.rel .i64 .eq) ::
      .ite none (.localGet 15 :: .numeric (.eqz .i64) :: .ite none _ [] :: receiver) [] :: _ =>
    mode == 1 && checksPrefix existingReceiverCall receiver
  | _ => false

def checked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "liquidate")).any (fun entry => entry.kind == .func && entry.index == 397) &&
    (functionAt wasm 397).any (fun fn => (blockSuffixes 16 fn.body).any creditCase) &&
    (functionAt wasm 269).any (fun fn => fn.locals.isEmpty && helperChecked fn.body) &&
    ((VM.functionType wasm 269).toOption == some ⟨#[.i32, .i64, .i32, .i64], none⟩) &&
    ContractError.failWrapperChecked ContractError.controllerSite wasm

private theorem checked_body {wasm : Module} (shape : checked wasm = true) :
    ∃ helper, functionAt wasm 269 = some helper ∧ helper.body = helperBody := by
  have helperConditions := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp shape).1).1
  have matched := (Bool.and_eq_true_iff.mp helperConditions).2
  cases found : functionAt wasm 269 with
  | none => simp [found] at matched
  | some fn =>
    have detail : (fn.locals.isEmpty && helperChecked fn.body) = true := by
      simpa only [found, Option.any] using matched
    exact ⟨fn, rfl, checked_helper (Bool.and_eq_true_iff.mp detail).2⟩

private def creditLocals (output : BitVec 32) (liquidated : BitVec 64)
    (sourceSpoke : BitVec 32) (requested : BitVec 64) : Array SorobanLean.Wasm.Value :=
  #[.i32 output, .i64 liquidated, .i32 sourceSpoke, .i64 requested]

private def activeLabels : List VM.Label :=
  [⟨.block, none, [], selfError⟩, ⟨.block, none, [], spokeError⟩, ⟨.block, none, [], modeError⟩]

private def inHelper (state : VM.State σ) (locals : Array SorobanLean.Wasm.Value)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State σ :=
  {state with frame := {result := none, locals, code, stack, labels := activeLabels}}

private theorem ne_word (a b : BitVec w) :
    Integer.evalRel .ne a b = if a = b then 0 else 1 := by
  by_cases same : a = b
  · subst b
    simp [Integer.evalRel]
  · have unequal : (a == b) = false := beq_eq_false_iff_ne.mpr same
    simp [Integer.evalRel, bne, unequal, same]

/-- From f269 entry with distinct account IDs, reach the real account loader,
    carrying its output pointer and the requested existing account ID. -/
theorem loaded_credit_receiver_enters_load {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true) (dispatch : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (output sourceSpoke : BitVec 32) (liquidated requested : BitVec 64)
    (distinct : liquidated ≠ requested) :
    let locals := creditLocals output liquidated sourceSpoke requested
    ∃ helper, functionAt controller.core 269 = some helper ∧ helper.body = helperBody ∧
      VM.Advances (VM.step controller.core dispatch limits)
        {state with frame := {result := none, locals, code := helper.body}}
        (inHelper state locals (.call 156 :: afterAccountLoad) [.i64 requested, .i32 output]) := by
  dsimp only
  obtain ⟨helper, found, body⟩ := checked_body shape
  refine ⟨helper, found, body, ?_⟩
  rw [body]
  have compared : Integer.evalRel .ne liquidated requested = 1 := by
    rw [ne_word, ite_eq_right distinct]
  let step := VM.step controller.core dispatch limits
  let locals := creditLocals output liquidated sourceSpoke requested
  let branch : List Instr := .ite none nonSelf [] :: selfError
  let atCompare : VM.State σ := {state with frame :=
    {result := none, locals, stack := [.i64 requested, .i64 liquidated],
     code := .numeric (.rel .i64 .ne) :: branch, labels := activeLabels.drop 1}}
  let atBranch := {atCompare with frame := {atCompare.frame with code := branch, stack := [.i32 1]}}
  have test : step atCompare = .next atBranch := by
    have numeric := VM.numeric_step controller.core dispatch limits atCompare
      (.rel .i64 .ne) [.i64 requested, .i64 liquidated] [.i32 1] branch
    have evaluated : Operands.evalNumeric (.rel .i64 .ne) [.i64 requested, .i64 liquidated] =
      .ok [.i32 1] := by change Except.ok [SorobanLean.Wasm.Value.i32 (Integer.evalRel .ne liquidated requested)] = _; rw [compared]
    exact numeric evaluated
  exact .next rfl (.next rfl (.next rfl (.next rfl
    (.next test (.next rfl (.next rfl (.next rfl .refl)))))))

private theorem compares_spokes (wasm : Module) (dispatch : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (output sourceSpoke receiverSpoke : BitVec 32)
    (liquidated requested : BitVec 64) (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 32 4 memory.bytes output 24 = .ok receiverSpoke) :
    let locals := creditLocals output liquidated sourceSpoke requested
    VM.Advances (VM.step wasm dispatch limits)
      (inHelper state locals afterAccountLoad)
      (inHelper state locals (.brIf 1 :: checkMode) [.i32 (Integer.evalRel .ne receiverSpoke sourceSpoke)]) := by
  dsimp only
  let locals := creditLocals output liquidated sourceSpoke requested
  let step := VM.step wasm dispatch limits
  let rest := [.localGet 2, .numeric (.rel .i32 .ne), .brIf 1] ++ checkMode
  have read := step_load_i32 wasm dispatch limits (inHelper state locals []) memory output
    24 4 2 receiverSpoke [] rest (by decide) visible loaded
  exact .next rfl (.next read (.next rfl (.next rfl .refl)))

/-- Same-spoke and Normal-mode fields allow f269 to return the loaded account
    to its caller, whose next released operation checks owner/delegate rights. -/
theorem loaded_credit_receiver_accepts {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true) (dispatch : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (output sourceSpoke : BitVec 32)
    (liquidated requested : BitVec 64) (caller : VM.Frame) (parents : List VM.Frame)
    (saved : state.callers = caller :: parents)
    (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 32 4 memory.bytes output 24 = .ok sourceSpoke)
    (normal : Memory.loadU 32 4 memory.bytes output 28 = .ok 0) :
    let locals := creditLocals output liquidated sourceSpoke requested
    ∃ helper, functionAt controller.core 269 = some helper ∧ helper.body = helperBody ∧
      VM.Advances (VM.step controller.core dispatch limits) (inHelper state locals afterAccountLoad)
        {state with frame := caller, callers := parents} := by
  dsimp only
  obtain ⟨helper, found, body⟩ := checked_body shape
  let locals := creditLocals output liquidated sourceSpoke requested
  let step := VM.step controller.core dispatch limits
  have guard := compares_spokes controller.core dispatch limits state memory output sourceSpoke sourceSpoke
    liquidated requested visible loaded
  rw [ne_word, ite_eq_left rfl] at guard
  have read := step_load_i32 controller.core dispatch limits (inHelper state locals []) memory output
    28 4 2 0 [] [.brIf 2, .ret] (by decide) visible normal
  let returning := inHelper state locals [.ret]
  have returned : step returning = .next {state with frame := caller, callers := parents} := by
    have branch := VM.branch_to_function controller.core dispatch limits returning []
    have done := VM.return_step controller.core dispatch limits returning []
    dsimp only [returning, inHelper] at branch done
    rw [branch] at done
    simpa [step, returning, inHelper, saved] using done
  exact ⟨helper, found, body, guard.trans
    (.next rfl (.next rfl (.next read (.next rfl (.next returned .refl)))))⟩

/-- A different spoke takes the inner failure continuation. The diagnostic
    load and SDK wrapper trap with Contract/310 before the mode/auth checks. -/
theorem loaded_credit_receiver_rejects_other_spoke {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true) (ctx : GuestLedger.Context) (child : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (memory : MemoryState)
    (output sourceSpoke receiverSpoke : BitVec 32) (liquidated requested : BitVec 64)
    (different : receiverSpoke ≠ sourceSpoke)
    (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 32 4 memory.bytes output 24 = .ok receiverSpoke)
    (diagnostic : BitVec 32) (readDiagnostic : Memory.loadU 32 1 memory.bytes 18776 0 = .ok diagnostic)
    (capacity : 1 ≤ limits.locals) :
    let locals := creditLocals output liquidated sourceSpoke requested
    let dispatch := LinkedLedger.contractFrameHost protocol controller.core ctx child
    ∃ helper count final, functionAt controller.core 269 = some helper ∧ helper.body = helperBody ∧
      VM.Terminates (VM.step controller.core dispatch limits)
        (inHelper state locals afterAccountLoad) count (.error (.hostError 0 310)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  obtain ⟨helper, found, body⟩ := checked_body shape
  let locals := creditLocals output liquidated sourceSpoke requested
  let dispatch := LinkedLedger.contractFrameHost protocol controller.core ctx child
  let step := VM.step controller.core dispatch limits
  have compared := compares_spokes controller.core dispatch limits state memory output sourceSpoke receiverSpoke
    liquidated requested visible loaded
  rw [ne_word, ite_eq_right different] at compared
  let atError := {inHelper state locals spokeError with frame :=
    {(inHelper state locals spokeError).frame with labels := activeLabels.drop 2}}
  have jumped : step (inHelper state locals (.brIf 1 :: checkMode) [.i32 1]) = .next atError := rfl
  obtain ⟨final, trapped, sameHost, sameInst⟩ := ContractError.loaded_contract_error_traps controller
    ContractError.controllerSite (Bool.and_eq_true_iff.mp shape).2 ctx child limits atError
    18776 310 memory diagnostic rfl rfl visible readDiagnostic capacity
  obtain ⟨count, complete⟩ := (compared.trans (.next jumped .refl)).thenTerminates trapped
  exact ⟨helper, count, final, found, body, complete, sameHost, sameInst⟩

end LendingVerification.CreditReceiver

#audit_soroban_theorem LendingVerification.CreditReceiver.loaded_credit_receiver_enters_load
#audit_soroban_theorem LendingVerification.CreditReceiver.loaded_credit_receiver_accepts
#audit_soroban_theorem LendingVerification.CreditReceiver.loaded_credit_receiver_rejects_other_spoke

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let input ← IO.FS.readBinFile path
  let .ok controller := Contract.load input 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingVerification.CreditReceiver.checked controller.core do
    throw (IO.userError "Controller existing Credit receiver guard differs")
  IO.println "Controller existing Credit receiver helper and SpokeMismatch rejection match."
