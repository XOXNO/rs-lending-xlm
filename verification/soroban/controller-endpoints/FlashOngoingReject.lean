import SupplyFlashRead

namespace LendingController.FlashOngoingReject

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private def flashRejectTail : List Instr :=
  ContractError.rejectCode ContractError.controllerSite 18888 400

def guardAfterReader : List Instr :=
  [.numeric (.eqz .i32), .ite none [.ret] []] ++ flashRejectTail

private def guardBody : List Instr := .call 218 :: guardAfterReader
private def guardType : FuncType := ⟨#[], none⟩

private def exactFunction (wasm : Module) (index : Nat)
    (locals : Array (Nat × ValType)) (body : List Instr) : Bool :=
  (wasm.functions[index - wasm.imports.size]?).any fun fn =>
    decide (fn.locals = locals) && PauseSymbol.codeMatches 64 body fn.body

/-- The released post-authorization guard calls the checked temporary-storage
    reader and rejects a true result with Controller error 400. -/
def controllerFlashOngoingRejectChecked (wasm : Module) : Bool :=
  SupplyFlashRead.controllerSupplyFlashGuardChecked wasm &&
    ContractError.failWrapperChecked ContractError.controllerSite wasm &&
    decide (wasm.imports.size ≤ 227 ∧
      (VM.functionType wasm 227).toOption = some guardType) &&
    exactFunction wasm 227 #[] guardBody

private theorem checked_body {wasm : Module}
    (checked : controllerFlashOngoingRejectChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 227 ∧
      VM.functionType wasm 227 = .ok guardType ∧
      wasm.functions[227 - wasm.imports.size]? = some fn ∧
      fn.locals = #[] ∧ fn.body = guardBody := by
  simp only [controllerFlashOngoingRejectChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨_, wrapper⟩, abi⟩, body⟩ := checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  unfold exactFunction at body
  cases found : wasm.functions[227 - wasm.imports.size]? with
  | none => simp [found] at body
  | some fn =>
    rw [found, Option.any_some] at body
    obtain ⟨locals, code⟩ := Bool.and_eq_true_iff.mp body
    have functionType : VM.functionType wasm 227 = .ok guardType := by
      cases actual : VM.functionType wasm 227 <;> simp_all [Except.toOption]
    exact ⟨fn, defined, functionType, rfl, of_decide_eq_true locals,
      PauseSymbol.code_matches code⟩

/-- State immediately after the temporary-storage reader returned true to
    the released guard. The saved callers, instance, and Host state are kept
    explicit and unchanged. -/
def trueDecision (state : VM.State σ) : VM.State σ :=
  { state with
    frame := { state.frame with code := guardAfterReader, stack := [.i32 1] } }

/-- A true `FlashLoanOngoing` read takes the exact released rejection tail,
    traps with Controller error 400, and changes neither Host state nor the
    instantiated module before outer transaction rollback. -/
theorem loaded_true_rejects {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerFlashOngoingRejectChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (memory : MemoryState) (diagnostic : BitVec 32)
    (visible : state.inst.memory = some memory)
    (read : Memory.loadU 32 1 memory.bytes 18888 0 = .ok diagnostic)
    (capacity : 1 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    ∃ final, VM.Terminates (VM.step artifact.core callback limits)
        (trueDecision state) 10 (.error (.hostError 0 400)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  intro callback
  simp only [controllerFlashOngoingRejectChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨_, wrapper⟩, _⟩, _⟩ := checked
  let step := VM.step artifact.core callback limits
  let start := trueDecision state
  let tested := { start with
    frame := { start.frame with
      code := .ite none [.ret] [] :: flashRejectTail, stack := [.i32 0] } }
  let selected := { start with
    frame := { start.frame with
      code := [], stack := [], labels :=
        ⟨.block, none, [], flashRejectTail⟩ :: start.frame.labels } }
  let rejected := { start with
    frame := { start.frame with code := flashRejectTail, stack := [] } }
  have compares : step start = .next tested := rfl
  have selects : step tested = .next selected := rfl
  have exits : step selected = .next rejected := rfl
  obtain ⟨final, trapped, sameHost, sameInst⟩ :=
    ContractError.loaded_contract_error_traps artifact ContractError.controllerSite wrapper
      ctx nested limits rejected 18888 400 memory diagnostic rfl rfl visible read capacity
  exact ⟨final, .next compares (.next selects (.next exits trapped)), sameHost, sameInst⟩

/-- The exact released guard body is available to the later public-export
    composition theorem; this prevents the low-level branch proof from being
    attached to a different or stale function body. -/
theorem checked_guard_body {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerFlashOngoingRejectChecked artifact.core = true) :
    ∃ fn, artifact.core.functions[227 - artifact.core.imports.size]? = some fn ∧
      fn.locals = #[] ∧ fn.body = guardBody := by
  obtain ⟨fn, _, _, found, locals, body⟩ := checked_body checked
  exact ⟨fn, found, locals, body⟩

end LendingController.FlashOngoingReject

#audit_soroban_theorem LendingController.FlashOngoingReject.loaded_true_rejects
#audit_soroban_theorem LendingController.FlashOngoingReject.checked_guard_body
