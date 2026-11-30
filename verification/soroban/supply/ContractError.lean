import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingSupply.ContractError

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

/-- The defined SDK failure wrapper and its host import in a compiled module. -/
structure Site where
  wrapperIndex : Nat
  importIndex : Nat
  importTypeIndex : Nat

def controllerSite : Site := ⟨78, 58, 0⟩

private def failImport (site : Site) : Import := ⟨"x", "5", site.importTypeIndex⟩
private def failType : FuncType := ⟨#[.i64], some .i64⟩
private def wrapperType : FuncType := ⟨#[.i64], none⟩
private def diagnosticRead : Instr := .memory (.load .i32 1 false 0 0)

/-- Read the diagnostic byte, pass a canonical contract error to the wrapper,
then leave `unreachable` as the continuation if the wrapper ever returns. -/
def rejectCode (site : Site) (marker : BitVec 32) (errorCode : UInt32) : List Instr :=
  [.const (.i32 marker), diagnosticRead, .drop, .const (.i64 (GuestError.word ⟨0, errorCode⟩)),
    .call site.wrapperIndex, .unreachable]

def rejectCodeChecked (site : Site) (marker : BitVec 32) (errorCode : UInt32) : List Instr → Bool
  | [.const (.i32 address), .memory (.load .i32 1 false 0 0), .drop, .const (.i64 wire),
      .call wrapper, .unreachable] =>
    decide (address = marker ∧ wire = GuestError.word ⟨0, errorCode⟩ ∧ wrapper = site.wrapperIndex)
  | _ => false

theorem checked_reject_code {site : Site} {marker : BitVec 32} {errorCode : UInt32} {code : List Instr}
    (checked : rejectCodeChecked site marker errorCode code = true) : code = rejectCode site marker errorCode := by
  unfold rejectCodeChecked at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

private def wrapperBody (site : Site) : List Instr := [.localGet 0, .call site.importIndex, .drop]

private def wrapperBodyChecked (site : Site) : List Instr → Bool
  | [.localGet 0, .call imported, .drop] => decide (imported = site.importIndex)
  | _ => false

private theorem checked_wrapper_body {site : Site} {code : List Instr}
    (checked : wrapperBodyChecked site code = true) : code = wrapperBody site := by
  unfold wrapperBodyChecked at checked
  split at checked
  · have same := of_decide_eq_true checked
    rw [same]
    rfl
  · contradiction

/-- Check the whole defined wrapper, both Wasm function types, and the exact
`x/5` import. The linked host makes memory available through export zero. -/
def failWrapperChecked (site : Site) (wasm : Module) : Bool :=
  decide (wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true ∧
    site.importIndex < wasm.imports.size ∧ wasm.imports.size ≤ site.wrapperIndex ∧
    wasm.imports[site.importIndex]? = some (failImport site) ∧
    (VM.functionType wasm site.importIndex).toOption = some failType ∧
    (VM.functionType wasm site.wrapperIndex).toOption = some wrapperType) &&
    (wasm.functions[site.wrapperIndex - wasm.imports.size]?).any fun fn =>
      fn.locals.isEmpty && wrapperBodyChecked site fn.body

private theorem type_of_option {wasm : Module} {index : Nat} {ty : FuncType}
    (found : (VM.functionType wasm index).toOption = some ty) :
    VM.functionType wasm index = .ok ty := by
  cases actual : VM.functionType wasm index <;> simp_all [Except.toOption]

private theorem checked_fail_wrapper {site : Site} {wasm : Module}
    (checked : failWrapperChecked site wasm = true) :
    ∃ fn, wasm.exports.any (fun entry => entry.name == "memory" &&
        entry.kind == .memory && entry.index == 0) = true ∧
      site.importIndex < wasm.imports.size ∧ wasm.imports.size ≤ site.wrapperIndex ∧
      wasm.imports[site.importIndex]? = some (failImport site) ∧
      VM.functionType wasm site.importIndex = .ok failType ∧
      VM.functionType wasm site.wrapperIndex = .ok wrapperType ∧
      wasm.functions[site.wrapperIndex - wasm.imports.size]? = some fn ∧
      fn.locals = #[] ∧ fn.body = wrapperBody site := by
  obtain ⟨abi, defined⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨exported, isImport, isDefined, foundImport, importType, fnType⟩ := of_decide_eq_true abi
  cases found : wasm.functions[site.wrapperIndex - wasm.imports.size]? with
  | none => simp [found] at defined
  | some fn =>
    have accepted : fn.locals.isEmpty && wrapperBodyChecked site fn.body = true := by
      simpa [found] using defined
    have ⟨empty, body⟩ := Bool.and_eq_true_iff.mp accepted
    exact ⟨fn, exported, isImport, isDefined, foundImport, type_of_option importType,
      type_of_option fnType, rfl, Array.isEmpty_iff.mp empty, checked_wrapper_body body⟩

private theorem fail_reply (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context)
    (child : LinkedLedger.Nested) (site : Site) (errorCode : UInt32)
    (memory : Option MemoryState) (state : GuestLedger.State)
    (exported : wasm.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true) :
    LinkedLedger.contractFrameHost protocol wasm ctx child (failImport site)
      #[.i64 (GuestError.word ⟨0, errorCode⟩)] memory state =
      ⟨.error (.hostError 0 errorCode), memory, state⟩ := by
  let wire := GuestError.word ⟨0, errorCode⟩
  have signedRequest : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects (failImport site) #[.i64 wire]) = none := by
    cases state.signedAuthorization <;> rfl
  have differentModule : (failImport site).moduleName ≠ "l" := by
    change "x" ≠ "l"
    decide
  rw [LinkedLedger.contractFrameHost_ledger protocol wasm ctx child (failImport site)
    #[.i64 wire] memory state exported rfl rfl (.inl differentModule) rfl signedRequest]
  have decoded : GuestError.decode wire = .ok ⟨0, errorCode⟩ :=
    GuestError.decode_word _ (by simp [GuestError.IsValid])
  change GuestError.invoke (failImport site) #[.i64 wire] memory state = _
  simp [GuestError.invoke, GuestError.supports, failImport, decoded]

/-- Call the checked defined wrapper with an already encoded contract error.
The `x/5` call traps with that exact error and preserves the host and instance. -/
theorem loaded_error_call_traps {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (site : Site) (checked : failWrapperChecked site artifact.core = true)
    (ctx : GuestLedger.Context) (child : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (errorCode : UInt32) (rest : List Instr)
    (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call site.wrapperIndex :: rest)
    (stack : state.frame.stack = .i64 (GuestError.word ⟨0, errorCode⟩) :: tail)
    (capacity : 1 ≤ limits.locals) :
    let dispatch := LinkedLedger.contractFrameHost protocol artifact.core ctx child
    ∃ final, VM.Terminates (VM.step artifact.core dispatch limits) state
        3 (.error (.hostError 0 errorCode)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  obtain ⟨fn, exported, isImport, isDefined, foundImport, importType, fnType,
    foundFunction, empty, body⟩ := checked_fail_wrapper checked
  let dispatch := LinkedLedger.contractFrameHost protocol artifact.core ctx child
  let step := VM.step artifact.core dispatch limits
  let wire := GuestError.word ⟨0, errorCode⟩
  let callState := ReceiptSubtraction.frame state state.frame.locals (.call site.wrapperIndex :: rest)
    (.i64 wire :: tail)
  let startWrapper : VM.State GuestLedger.State := { callState with
    frame := { result := none, locals := #[.i64 wire], code := wrapperBody site }
    callers := {callState.frame with code := rest, stack := tail} :: callState.callers }
  have entered : step callState = .next startWrapper := by
    have enter := VM.call_defined_step artifact.core dispatch limits callState rest
      site.wrapperIndex wrapperType fn isDefined foundFunction fnType
    simpa [step, callState, startWrapper, ReceiptSubtraction.frame, wrapperType, empty, body,
      SorobanLean.Wasm.Value.type, Nat.not_lt.mpr capacity] using enter
  let atError := ReceiptSubtraction.frame startWrapper startWrapper.frame.locals
    [.call site.importIndex, .drop] [.i64 wire]
  let final := ReceiptSubtraction.frame startWrapper startWrapper.frame.locals [.drop] [.i64 wire]
  have reply := fail_reply protocol artifact.core ctx child site errorCode state.inst.memory state.host exported
  have trapped : step atError = .done (.error (.hostError 0 errorCode)) final := by
    have call := VM.call_import_step artifact.core dispatch limits atError [.drop]
      site.importIndex failType (failImport site) isImport foundImport importType
    simpa [step, dispatch, atError, final, startWrapper, callState, ReceiptSubtraction.frame,
      failType, SorobanLean.Wasm.Value.type, wire, reply] using call
  have trace : VM.Terminates step callState 3 (.error (.hostError 0 errorCode)) final :=
    .next entered (.next rfl (.done trapped))
  have actual : callState = state := by
    simp only [callState, wire, ReceiptSubtraction.frame, ← code, ← stack]
  exact ⟨final, actual ▸ trace, rfl, rfl⟩

/-- Execute the ordinary rejection tail and its defined wrapper. The diagnostic
byte must be readable. The precise contract error comes from `x/5`, and the
current host state and Wasm instance are unchanged up to the trap. -/
theorem loaded_contract_error_traps {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (site : Site) (checked : failWrapperChecked site artifact.core = true)
    (ctx : GuestLedger.Context) (child : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (marker : BitVec 32) (errorCode : UInt32)
    (memory : MemoryState) (byte : BitVec 32)
    (code : state.frame.code = rejectCode site marker errorCode) (emptyStack : state.frame.stack = [])
    (visible : state.inst.memory = some memory) (read : Memory.loadU 32 1 memory.bytes marker 0 = .ok byte)
    (capacity : 1 ≤ limits.locals) :
    let dispatch := LinkedLedger.contractFrameHost protocol artifact.core ctx child
    ∃ final, VM.Terminates (VM.step artifact.core dispatch limits) state
        7 (.error (.hostError 0 errorCode)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  let dispatch := LinkedLedger.contractFrameHost protocol artifact.core ctx child
  let step := VM.step artifact.core dispatch limits
  let tail := ReceiptSubtraction.frame state state.frame.locals (rejectCode site marker errorCode)
  let callState := ReceiptSubtraction.frame state state.frame.locals [.call site.wrapperIndex, .unreachable]
    [.i64 (GuestError.word ⟨0, errorCode⟩)]
  obtain ⟨final, trapped, sameHost, sameInstance⟩ := loaded_error_call_traps artifact site checked
    ctx child limits callState errorCode [.unreachable] [] rfl rfl capacity
  have trace : VM.Terminates step tail 7 (.error (.hostError 0 errorCode)) final :=
    .next rfl
      (.next (ReceiptSubtraction.step_load_i32 _ _ _ state memory marker 0 1 0 byte [] _ (by decide) visible read)
        (.next rfl (.next rfl trapped)))
  have actual : tail = state := by
    simp only [tail, ReceiptSubtraction.frame, ← code, ← emptyStack]
  exact ⟨final, actual ▸ trace, sameHost, sameInstance⟩

end LendingSupply.ContractError

#audit_soroban_theorem LendingSupply.ContractError.checked_reject_code
#audit_soroban_theorem LendingSupply.ContractError.loaded_error_call_traps
#audit_soroban_theorem LendingSupply.ContractError.loaded_contract_error_traps
