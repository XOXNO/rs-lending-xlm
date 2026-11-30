import PoolSupplyCeiling
import PoolHalfUpArithmetic

namespace LendingVerification.PoolHalfUp

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PoolSupplyShares (Word)
open LendingVerification.PoolPayout

private abbrev frame := @ReceiptSubtraction.frame
private abbrev Value := SorobanLean.Wasm.Value

private def valuationIndex : Nat := 93
private def arithmeticIndex : Nat := 181
private def valuationType : FuncType := ⟨#[.i32, .i64, .i64, .i64, .i64], none⟩

private def readWord (offset : Nat) : Instr := .memory (.load .i64 8 false 3 offset)
private def writeWord (offset : Nat) : Instr := .memory (.store .i64 8 3 offset)

private def copiesResult : List Instr :=
  [.localGet 5, readWord 24, .localSet 1, .localGet 0, .localGet 5, readWord 16, writeWord 16,
   .localGet 0, .localGet 1, writeWord 24, .const (.i64 1), .localSet 4]

private def writeTag : List Instr :=
  [.localGet 0, .const (.i64 0), writeWord 8, .localGet 0, .localGet 4, writeWord 0]

private def arithmeticResult : List Instr :=
  [.const (.i64 0), .localSet 4, .localGet 5, .memory (.load .i32 4 false 2 0),
   .const (.i32 1), .numeric (.bin .i32 .and), .ite none copiesResult []] ++
   writeTag ++ Amount.releaseScratch 32 5

private def arithmeticOperands : List Instr :=
  [.localGet 5, .localGet 1, .localGet 2, .localGet 3, .localGet 4,
   .const (.i64 rayLow), .const (.i64 rayHigh)]

private def allocateScratch : List Instr :=
  [.globalGet 0, .const (.i32 32), .numeric (.bin .i32 .sub), .localTee 5, .globalSet 0]

private def valuationBody : List Instr :=
  allocateScratch ++ arithmeticOperands ++ .call arithmeticIndex :: arithmeticResult

def valuationChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ valuationIndex ∧
    (VM.functionType wasm valuationIndex).toOption = some valuationType) &&
  (wasm.functions[valuationIndex - wasm.imports.size]?).any (fun fn =>
    decide (fn.locals = #[(1, .i32)]) && LendingController.PauseSymbol.codeMatches 128 valuationBody fn.body) &&
  (wasm.globals[0]?.any fun decl => decl.mutable && decide (decl.init.type = .i32))

private theorem checked_valuation {wasm : Module} (checked : valuationChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ valuationIndex ∧ VM.functionType wasm valuationIndex = .ok valuationType ∧
      wasm.functions[valuationIndex - wasm.imports.size]? = some fn ∧ fn.locals = #[(1, .i32)] ∧
      fn.body = valuationBody := by
  simp only [valuationChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨abi, found⟩, _⟩ := checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm valuationIndex = .ok valuationType := by
    cases result : VM.functionType wasm valuationIndex <;> simp_all [Except.toOption]
  cases function : wasm.functions[valuationIndex - wasm.imports.size]? with
  | none => simp [function] at found
  | some fn =>
    rw [function, Option.any_some, Bool.and_eq_true] at found
    exact ⟨fn, defined, signature, rfl, of_decide_eq_true found.1, LendingController.PauseSymbol.code_matches found.2⟩

private theorem writes_stack_pointer (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : valuationChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (rest : List Instr) (saved : List Value) :
    VM.step wasm guestHost limits (frame state state.frame.locals (.globalSet 0 :: rest) (.i32 ptr :: saved)) =
      .next (frame (Amount.setStackPointer state ptr) state.frame.locals rest saved) := by
  have global := (Bool.and_eq_true_iff.mp checked).2
  cases found : wasm.globals[0]? with
  | none => simp [found] at global
  | some decl =>
    simp only [found, Option.any_some, Bool.and_eq_true] at global
    have typed := of_decide_eq_true global.2
    have write := VM.global_set_step wasm guestHost limits (frame state state.frame.locals [] (.i32 ptr :: saved)) rest 0
    have ptrType : (Value.i32 ptr).type = .i32 := rfl
    simpa only [ReceiptSubtraction.frame, Amount.setStackPointer, found, global.1, ptrType, typed, ite_true] using write

private def valuationLocals (dest scratch : BitVec 32) (high low indexHigh indexLow : Word) : Array Value :=
  #[.i32 dest, .i64 low, .i64 high, .i64 indexLow, .i64 indexHigh, .i32 scratch]

def valuationCallFrame (caller : VM.State σ) (dest : BitVec 32) (high low indexHigh indexLow : Word) :
    VM.State σ :=
  let tail := caller.frame.code.drop 1
  frame caller caller.frame.locals (.call valuationIndex :: tail)
    [.i64 indexHigh, .i64 indexLow, .i64 high, .i64 low, .i32 dest]

private def valuationFrame (caller : VM.State σ) (dest : BitVec 32) (high low indexHigh indexLow : Word) :
    VM.State σ :=
  {caller with
    frame := {result := none, locals := valuationLocals dest 0 high low indexHigh indexLow, code := valuationBody}
    callers := {caller.frame with code := caller.frame.code.drop 1, stack := []} :: caller.callers}

def arithmeticCallFrame (caller : VM.State σ) (dest sp : BitVec 32) (high low indexHigh indexLow : Word) :
    VM.State σ :=
  let scratch := sp - 32
  let entered := valuationFrame caller dest high low indexHigh indexLow
  frame (Amount.setStackPointer entered scratch) (valuationLocals dest scratch high low indexHigh indexLow)
    (.call arithmeticIndex :: arithmeticResult)
    [.i64 rayHigh, .i64 rayLow, .i64 indexHigh, .i64 indexLow, .i64 high, .i64 low, .i32 scratch]

private theorem enters_valuation (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : valuationChecked wasm = true) (caller : VM.State σ) (dest : BitVec 32)
    (high low indexHigh indexLow : Word) (capacity : 6 ≤ limits.locals) :
    VM.step wasm guestHost limits (valuationCallFrame caller dest high low indexHigh indexLow) =
      .next (valuationFrame caller dest high low indexHigh indexLow) := by
  obtain ⟨fn, defined, typed, found, locals, body⟩ := checked_valuation checked
  have entered := VM.call_defined_step wasm guestHost limits (valuationCallFrame caller dest high low indexHigh indexLow)
    (caller.frame.code.drop 1) valuationIndex valuationType fn defined found typed
  simpa [valuationCallFrame, valuationFrame, valuationLocals, ReceiptSubtraction.frame, valuationType, locals, body,
    Nat.not_lt.mpr capacity, SorobanLean.Wasm.Value.type, ValType.zero] using entered

/-- The released f93 wrapper forwards the actual count and index words to the
half-up helper, with the exact RAY denominator and a 32-byte output slot. -/
theorem loaded_valuation_calls_half_up {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : valuationChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (caller : VM.State GuestLedger.State) (dest sp : BitVec 32) (high low indexHigh indexLow : Word)
    (capacity : 6 ≤ limits.locals) (stackPointer : caller.inst.globals[0]? = some (.i32 sp)) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    VM.Advances (VM.step artifact.core guestHost limits)
      (valuationCallFrame caller dest high low indexHigh indexLow)
      (arithmeticCallFrame caller dest sp high low indexHigh indexLow) := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  let entered := valuationFrame caller dest high low indexHigh indexLow
  let scratch := sp - 32
  let locals := valuationLocals dest scratch high low indexHigh indexLow
  let work := arithmeticOperands ++ .call arithmeticIndex :: arithmeticResult
  let afterGet := [.const (.i32 32), .numeric (.bin .i32 .sub), .localTee 5, .globalSet 0] ++ work
  have read : step entered = .next (frame entered entered.frame.locals afterGet [.i32 sp]) := by
    have next := VM.global_get_step artifact.core guestHost limits (frame entered entered.frame.locals [] []) afterGet 0
    simpa [step, entered, valuationFrame, valuationBody, allocateScratch, ReceiptSubtraction.frame,
      stackPointer, afterGet, work] using next
  let beforeSet := frame entered locals (.globalSet 0 :: work) [.i32 scratch]
  let afterSet := frame (Amount.setStackPointer entered scratch) locals work []
  have reserve : VM.Advances step (frame entered entered.frame.locals afterGet [.i32 sp]) beforeSet :=
    LendingController.PauseSymbol.steps_advance (count := 3) rfl
  have set : step beforeSet = .next afterSet :=
    writes_stack_pointer artifact.core guestHost limits checked (frame entered locals [] []) scratch work []
  have push : VM.Advances step afterSet (arithmeticCallFrame caller dest sp high low indexHigh indexLow) :=
    LendingController.PauseSymbol.steps_advance (count := 7) rfl
  exact .next (enters_valuation artifact.core guestHost limits checked caller dest high low indexHigh indexLow capacity)
    (.next read (reserve.trans (.next set push)))

/-- The exact f92 valuation call transitions to the same half-up helper. -/
theorem loaded_entry_guard_reaches_half_up {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : valuationChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (caller : VM.State GuestLedger.State) (sp : BitVec 32) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List Value) (capacity : 6 ≤ limits.locals)
    (stackPointer : caller.inst.globals[0]? = some (.i32 sp)) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let f93 := PoolSupplyCeiling.beforeValuation caller sp high low indexHigh indexLow rest saved
    VM.Advances (VM.step artifact.core guestHost limits) f93
      (arithmeticCallFrame f93 (sp - 32) (sp - 32) high low indexHigh indexLow) := by
  intro guestHost f93
  have inBounds := (Array.getElem?_eq_some_iff.mp stackPointer).1
  have savedPointer : f93.inst.globals[0]? = some (.i32 (sp - 32)) := by
    change (caller.inst.globals.setIfInBounds 0 (.i32 (sp - 32)))[0]? = _
    exact Array.getElem?_setIfInBounds_self_of_lt inBounds
  have actual := loaded_valuation_calls_half_up artifact checked ctx nested limits
    f93 (sp - 32) (sp - 32) high low indexHigh indexLow capacity savedPointer
  exact actual

end LendingVerification.PoolHalfUp

#audit_soroban_theorem LendingVerification.PoolHalfUp.loaded_valuation_calls_half_up
#audit_soroban_theorem LendingVerification.PoolHalfUp.loaded_entry_guard_reaches_half_up
