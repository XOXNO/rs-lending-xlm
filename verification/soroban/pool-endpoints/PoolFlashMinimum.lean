import ContractError
import PauseSymbol
import PoolPayoutAmount
import ReceiptSubtraction
import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit

namespace LendingVerification.PoolFlashMinimum

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private def wideCall : List Instr :=
  [.localGet 0, .localGet 2, .localGet 3, .localGet 1, .const (.i64 0),
    .const (.i64 10000), .const (.i64 0), .call 180]

private def suffix : List Instr :=
  [.localGet 0, .const (.i64 1), .localGet 0, .memory (.load .i64 8 false 3 0),
    .localTee 2, .localGet 2, .localGet 0, .memory (.load .i64 8 false 3 8),
    .localTee 3, .numeric (.bin .i64 .or), .numeric (.eqz .i64),
    .localGet 1, .const (.i64 0), .numeric (.rel .i64 .ne), .numeric (.bin .i32 .and),
    .localTee 4, .select, .memory (.store .i64 8 3 0), .localGet 0, .const (.i64 0),
    .localGet 3, .localGet 4, .select, .memory (.store .i64 8 3 8)]

private def body (wasm : Module) : Option (List Instr) := do
  guard (wasm.imports.size ≤ 132)
  let fn ← wasm.functions[132 - wasm.imports.size]?
  guard (fn.locals = #[(1, .i32)])
  return fn.body

def checked (wasm : Module) : Bool :=
  (body wasm).any (fun code =>
    LendingSupply.ReceiptSubtraction.checksPrefix (wideCall ++ suffix) code &&
    decide (code.length = (wideCall ++ suffix).length))

private theorem exact_body {wasm : Module} (shape : checked wasm = true) :
    body wasm = some (wideCall ++ suffix) := by
  unfold checked at shape
  cases found : body wasm with
  | none => simp [found] at shape
  | some code =>
    rw [found, Option.any_some] at shape
    obtain ⟨accepted, length⟩ := Bool.and_eq_true_iff.mp shape
    obtain ⟨rest, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix accepted
    have length := of_decide_eq_true length
    have noRest : rest.length = 0 := by
      simp only [List.length_append] at length
      omega
    simp [List.length_eq_zero_iff.mp noRest]

private def condition (rate low high : BitVec 64) : BitVec 32 :=
  Integer.evalEqz (low ||| high) &&& Integer.evalRel .ne rate 0

private theorem condition_is_zero_iff (rate low high : BitVec 64) :
    condition rate low high = 0 ↔ ¬ (rate ≠ 0 ∧ low = 0 ∧ high = 0) := by
  by_cases rateZero : rate = 0
  · simp [condition, Integer.evalRel, rateZero]
  · have rateFlag : (rate != (0#64)) = true := by
      exact bne_iff_ne.mpr rateZero
    by_cases roundedZero : (low ||| high) = 0
    · obtain ⟨lowZero, highZero⟩ := BitVec.or_eq_zero_iff.mp roundedZero
      have selected : condition rate low high = 1 := by
        unfold condition Integer.evalEqz Integer.evalRel
        change ((BitVec.ofBool ((low ||| high) == (0#64))).setWidth 32 &&&
          (BitVec.ofBool (rate != (0#64))).setWidth 32) = 1
        rw [lowZero, highZero, rateFlag]
        rfl
      constructor
      · intro zero
        rw [selected] at zero
        contradiction
      · intro excludes
        exact (excludes ⟨rateZero, lowZero, highZero⟩).elim
    · have zeroFlag : ((low ||| high) == (0#64)) = false :=
        Bool.eq_false_iff.mpr fun zero => roundedZero (beq_iff_eq.mp zero)
      have selected : condition rate low high = 0 := by
        unfold condition Integer.evalEqz
        change ((BitVec.ofBool ((low ||| high) == (0#64))).setWidth 32 &&& Integer.evalRel .ne rate 0) = 0
        rw [zeroFlag]
        change (0 : BitVec 32) &&& Integer.evalRel .ne rate 0 = 0
        exact BitVec.zero_and
      exact ⟨fun _ minimum => roundedZero (BitVec.or_eq_zero_iff.mpr minimum.2), fun _ => selected⟩

private abbrev frame := @LendingSupply.ReceiptSubtraction.frame

private theorem store_exists (before : Memory.LinearMemory) (ptr offset : BitVec 32)
    (word : BitVec 64) (fits : Memory.effectiveAddress ptr offset + 8 ≤ before.size) :
    ∃ after, Memory.store before ptr offset 8 word = .ok after := by
  simp [Memory.store, fits]

set_option maxHeartbeats 500000 in
/-- After Pool f132's wide rounding call, the checked release Wasm preserves
    the rounded limbs unless the rate is nonzero and the rounded value is
    zero. In that case, it writes exactly one across both limbs. The proof
    starts with the returned rounded words and preserves the complete Host
    state. It does not prove the f180 wide rounding call. -/
theorem loaded_pool_flash_minimum_after_rounding {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (accepted : checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (ptr : BitVec 32) (rate amountLow amountHigh low high : BitVec 64)
    (initialCondition : BitVec 32)
    (visible : state.inst.memory = some memory)
    (bounds : ptr.toNat + 16 ≤ memory.bytes.size)
    (lowRead : Memory.loadU 64 8 memory.bytes ptr 0 = .ok low)
    (highRead : Memory.loadU 64 8 memory.bytes ptr 8 = .ok high) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let chooseMinimum := rate ≠ 0 ∧ low = 0 ∧ high = 0
    let finalLow : BitVec 64 := if chooseMinimum then 1 else low
    let finalHigh : BitVec 64 := if chooseMinimum then 0 else high
    let locals : Array SorobanLean.Wasm.Value := #[.i32 ptr, .i64 rate, .i64 amountLow, .i64 amountHigh, .i32 initialCondition]
    body artifact.core = some (wideCall ++ suffix) ∧
    ∃ final contents,
      VM.Advances (VM.step artifact.core callback limits) (frame state locals suffix []) final ∧
      final.frame.code = [] ∧ final.frame.stack = [] ∧ final.callers = state.callers ∧
      final.host = state.host ∧ final.inst = {state.inst with memory := some {memory with bytes := contents}} ∧
      final.frame.result = state.frame.result ∧ final.frame.labels = state.frame.labels ∧
      contents.size = memory.bytes.size ∧
      Memory.loadU 64 8 contents ptr 0 = .ok finalLow ∧
      Memory.loadU 64 8 contents ptr 8 = .ok finalHigh ∧
      (∀ index, index < ptr.toNat ∨ ptr.toNat + 16 ≤ index → contents[index]? = memory.bytes[index]?) := by
  intro callback chooseMinimum finalLow finalHigh locals
  refine ⟨exact_body accepted, ?_⟩
  let step := VM.step artifact.core callback limits
  let atCode (s : VM.State GuestLedger.State) (loc : Array SorobanLean.Wasm.Value) (offset : Nat) (stack : List SorobanLean.Wasm.Value) :=
    frame s loc (suffix.drop offset) stack
  let haveLow := locals.setIfInBounds 2 (.i64 low)
  let haveHigh := haveLow.setIfInBounds 3 (.i64 high)
  let hasCond := haveHigh.setIfInBounds 4 (.i32 (condition rate low high))
  have lowBound : Memory.effectiveAddress ptr 0 + 8 ≤ memory.bytes.size := by
    simp [Memory.effectiveAddress] <;> omega
  obtain ⟨afterLow, storeLow⟩ := store_exists memory.bytes ptr 0 finalLow lowBound
  obtain ⟨sizeLow, _, untouchedLow⟩ := Memory.store_spec storeLow
  have highBound : Memory.effectiveAddress ptr 8 + 8 ≤ afterLow.size := by
    simp [Memory.effectiveAddress, sizeLow] <;> omega
  obtain ⟨afterHigh, storeHigh⟩ := store_exists afterLow ptr 8 finalHigh highBound
  obtain ⟨sizeHigh, _, untouchedHigh⟩ := Memory.store_spec storeHigh
  let wroteLow := {state with inst := {state.inst with memory := some {memory with bytes := afterLow}}}
  let wroteBoth := {state with inst := {state.inst with memory := some {memory with bytes := afterHigh}}}
  let final := atCode wroteBoth hasCond 24 []
  have loadLow := LendingSupply.ReceiptSubtraction.step_load_i64 artifact.core callback limits
    (atCode state locals 0 []) memory ptr 0 low [.i64 1, .i32 ptr] (suffix.drop 4) visible lowRead
  have loadHigh := LendingSupply.ReceiptSubtraction.step_load_i64 artifact.core callback limits
    (atCode state haveLow 0 []) memory ptr 8 high [.i64 low, .i64 low, .i64 1, .i32 ptr]
    (suffix.drop 8) visible highRead
  have selectLow :
      step (atCode state hasCond 16 [.i32 (condition rate low high), .i64 low, .i64 1, .i32 ptr]) =
        .next (atCode state hasCond 17 [.i64 finalLow, .i32 ptr]) := by
    have selected := VM.select_step artifact.core callback limits (atCode state hasCond 0 [.i32 ptr])
      (suffix.drop 17) (condition rate low high) (.i64 1) (.i64 low) (by rfl)
    have choice : (if condition rate low high = 0 then SorobanLean.Wasm.Value.i64 low
        else .i64 1) = .i64 finalLow := by
      by_cases minimum : chooseMinimum
      · have notZero : condition rate low high ≠ 0 := by
          exact fun zero => (condition_is_zero_iff rate low high).mp zero minimum
        simp only [finalLow, minimum, ite_true, notZero, ite_false]
      · have zero := (condition_is_zero_iff rate low high).mpr minimum
        simp only [finalLow, minimum, ite_false, zero, ite_true]
    rw [choice] at selected
    exact selected
  have writeLow := LendingSupply.ReceiptSubtraction.step_store_i64 artifact.core callback limits
    (atCode state hasCond 0 []) memory ptr 0 finalLow afterLow (suffix.drop 18) visible storeLow
  have selectHigh :
      step (atCode wroteLow hasCond 22 [.i32 (condition rate low high), .i64 high, .i64 0, .i32 ptr]) =
        .next (atCode wroteLow hasCond 23 [.i64 finalHigh, .i32 ptr]) := by
    have selected := VM.select_step artifact.core callback limits (atCode wroteLow hasCond 0 [.i32 ptr])
      (suffix.drop 23) (condition rate low high) (.i64 0) (.i64 high) (by rfl)
    have choice : (if condition rate low high = 0 then SorobanLean.Wasm.Value.i64 high
        else .i64 0) = .i64 finalHigh := by
      by_cases minimum : chooseMinimum
      · have notZero : condition rate low high ≠ 0 := by
          exact fun zero => (condition_is_zero_iff rate low high).mp zero minimum
        simp only [finalHigh, minimum, ite_true, notZero, ite_false]
      · have zero := (condition_is_zero_iff rate low high).mpr minimum
        simp only [finalHigh, minimum, ite_false, zero, ite_true]
    rw [choice] at selected
    exact selected
  have writeHigh := LendingSupply.ReceiptSubtraction.step_store_i64 artifact.core callback limits
    (atCode wroteLow hasCond 0 []) {memory with bytes := afterLow} ptr 8 finalHigh afterHigh [] rfl storeHigh
  have readBack : Memory.loadU 64 8 afterHigh ptr 0 = .ok finalLow ∧
      Memory.loadU 64 8 afterHigh ptr 8 = .ok finalHigh := by
    have lowLimb : (finalHigh ++ finalLow).extractLsb' 0 64 = finalLow :=
      BitVec.extractLsb'_append_eq_right
    have highLimb : (finalHigh ++ finalLow).extractLsb' 64 64 = finalHigh :=
      BitVec.extractLsb'_append_eq_left
    have writes := LendingSupply.ReceiptSubtraction.reads_written_receipt memory.bytes afterLow afterHigh ptr
      (finalHigh ++ finalLow) bounds (by rw [lowLimb]; exact storeLow) (by rw [highLimb]; exact storeHigh)
    rwa [lowLimb, highLimb] at writes
  refine ⟨final, afterHigh, ?_, rfl, rfl, rfl, rfl, rfl, rfl, rfl, sizeHigh.trans sizeLow,
    readBack.1, readBack.2, ?_⟩
  · have initialSteps : VM.Advances step (atCode state locals 0 [])
        (atCode state locals 3 [.i32 ptr, .i64 1, .i32 ptr]) :=
      .next rfl (.next rfl (.next rfl .refl))
    have betweenLoads : VM.Advances step (atCode state locals 4 [.i64 low, .i64 1, .i32 ptr])
        (atCode state haveLow 7 [.i32 ptr, .i64 low, .i64 low, .i64 1, .i32 ptr]) :=
      .next rfl (.next rfl (.next rfl .refl))
    have computeZero : VM.Advances step (atCode state haveLow 8 [.i64 high, .i64 low, .i64 low, .i64 1, .i32 ptr])
        (atCode state haveHigh 11 [.i32 (Integer.evalEqz (low ||| high)), .i64 low, .i64 1, .i32 ptr]) :=
      .next rfl (.next rfl (.next rfl .refl))
    have computeRate : VM.Advances step
        (atCode state haveHigh 11 [.i32 (Integer.evalEqz (low ||| high)), .i64 low, .i64 1, .i32 ptr])
        (atCode state haveHigh 15 [.i32 (condition rate low high), .i64 low, .i64 1, .i32 ptr]) :=
      .next rfl (.next rfl (.next rfl (.next rfl .refl)))
    have lowSteps : VM.Advances step
        (atCode state haveHigh 15 [.i32 (condition rate low high), .i64 low, .i64 1, .i32 ptr])
        (atCode wroteLow hasCond 18 []) :=
      .next rfl (.next selectLow (.next writeLow .refl))
    have highSteps : VM.Advances step (atCode wroteLow hasCond 18 []) final :=
      .next rfl (.next rfl (.next rfl (.next rfl (.next selectHigh (.next writeHigh .refl)))))
    exact initialSteps.trans (.next loadLow (betweenLoads.trans
      (.next loadHigh (computeZero.trans (computeRate.trans (lowSteps.trans highSteps))))))
  · intro index outside
    have lowSide : index < Memory.effectiveAddress ptr 0 ∨ Memory.effectiveAddress ptr 0 + 8 ≤ index := by
      simp [Memory.effectiveAddress] <;> omega
    have highSide : index < Memory.effectiveAddress ptr 8 ∨ Memory.effectiveAddress ptr 8 + 8 ≤ index := by
      simp [Memory.effectiveAddress] <;> omega
    rw [untouchedHigh _ highSide, untouchedLow _ lowSide]

/-- The released flash-loan branch supplies the fee helper with the output
    address, the U32 rate in an I64 local, and the principal limbs. -/
private def publicFeeOperands : List Instr :=
  [.localGet 6, .localGet 10, .localGet 3, .localGet 0, .call 132]

def publicFeeSite (wasm : Module) : Option (List Instr) := do
  guard (wasm.exports.any fun entry =>
    entry.name == "flash_loan" && entry.kind == .func && entry.index == 134)
  guard (wasm.imports.size ≤ 134)
  let fn ← wasm.functions[134 - wasm.imports.size]?
  let .block none outer ← fn.body[16]? | none
  let .block none guarded ← outer[0]? | none
  let .ite none enabled _ ← guarded[53]? | none
  return enabled.drop 28

private def poolFailure : LendingSupply.ContractError.Site := ⟨45, 40, 0⟩

private def wideOverflow : List Instr :=
  LendingSupply.ContractError.rejectCode poolFailure 16880 33

private def wideAccept : List Instr :=
  [.localGet 7, .memory (.load .i64 8 false 3 24), .localSet 1, .localGet 0,
    .localGet 7, .memory (.load .i64 8 false 3 16), .memory (.store .i64 8 3 0),
    .localGet 0, .localGet 1, .memory (.store .i64 8 3 8)] ++
    LendingVerification.PoolPayout.Amount.releaseScratch 32 7

private def wideResult : List Instr :=
  [.localGet 7, .memory (.load .i32 4 false 2 0), .const (.i32 1),
    .numeric (.bin .i32 .and), .numeric (.eqz .i32), .ite none wideOverflow []] ++ wideAccept

private def widePrefix : List Instr :=
  [.globalGet 0, .const (.i32 32), .numeric (.bin .i32 .sub), .localTee 7, .globalSet 0,
    .localGet 5, .localGet 6, .call 177, .localGet 7, .localGet 1, .localGet 2,
    .localGet 3, .localGet 4, .localGet 5, .localGet 6, .call 181]

private def wideCode : List Instr := widePrefix ++ wideResult

private def denominatorCode : List Instr :=
  [.localGet 0, .localGet 1, .numeric (.bin .i64 .or), .numeric (.eqz .i64),
    .ite none (LendingSupply.ContractError.rejectCode poolFailure 16880 55) []]

private def publicFeeType : FuncType := ⟨#[.i32, .i64, .i64, .i64], none⟩
private def wideType : FuncType := ⟨#[.i32, .i64, .i64, .i64, .i64, .i64, .i64], none⟩
private def denominatorType : FuncType := ⟨#[.i64, .i64], none⟩

private def definitionChecked (wasm : Module) (index : Nat) (type : FuncType)
    (locals : Array (Nat × ValType)) (body : List Instr) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some type) &&
  (wasm.functions[index - wasm.imports.size]?).any (fun fn =>
    decide (fn.locals = locals) && LendingController.PauseSymbol.codeMatches 64 body fn.body)

/-- Bind the exact public call site and the f132, f180 and f177 bodies. -/
def roundingHandoffChecked (wasm : Module) : Bool :=
  (publicFeeSite wasm).any (LendingSupply.ReceiptSubtraction.checksPrefix publicFeeOperands) &&
  definitionChecked wasm 132 publicFeeType #[(1, .i32)] (wideCall ++ suffix) &&
  definitionChecked wasm 180 wideType #[(1, .i32)] wideCode &&
  definitionChecked wasm 177 denominatorType #[] denominatorCode &&
  (wasm.globals[0]?.any fun decl => decl.mutable && decide (decl.init.type = .i32)) &&
  LendingSupply.ContractError.failWrapperChecked poolFailure wasm

private theorem checked_definition {wasm : Module} {index : Nat} {type : FuncType}
    {locals : Array (Nat × ValType)} {body : List Instr}
    (checked : definitionChecked wasm index type locals body = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ VM.functionType wasm index = .ok type ∧
      wasm.functions[index - wasm.imports.size]? = some fn ∧ fn.locals = locals ∧ fn.body = body := by
  obtain ⟨abi, found⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm index = .ok type := by
    cases result : VM.functionType wasm index <;> simp_all [Except.toOption]
  cases atIndex : wasm.functions[index - wasm.imports.size]? with
  | none => simp [atIndex] at found
  | some fn =>
    have accepted : (decide (fn.locals = locals) &&
        LendingController.PauseSymbol.codeMatches 64 body fn.body) = true := by
      simpa only [atIndex, Option.any_some] using found
    obtain ⟨declarations, program⟩ := Bool.and_eq_true_iff.mp accepted
    exact ⟨fn, defined, signature, rfl, of_decide_eq_true declarations,
      LendingController.PauseSymbol.code_matches program⟩

private theorem handoff_global (wasm : Module) (checked : roundingHandoffChecked wasm = true) :
    ∃ decl, wasm.globals[0]? = some decl ∧ decl.mutable = true ∧ decl.init.type = .i32 := by
  have verified := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
  cases found : wasm.globals[0]? with
  | none => simp [found] at verified
  | some decl =>
    simp only [found, Option.any_some, Bool.and_eq_true] at verified
    exact ⟨decl, rfl, verified.1, of_decide_eq_true verified.2⟩

private abbrev WasmValue := SorobanLean.Wasm.Value
private abbrev setStackPointer := @LendingVerification.PoolPayout.Amount.setStackPointer

private theorem writeHandoffPointer (wasm : Module) (dispatch : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : roundingHandoffChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (rest : List Instr) :
    VM.step wasm dispatch limits (frame state state.frame.locals (.globalSet 0 :: rest) [.i32 ptr]) =
      .next (frame (setStackPointer state ptr) state.frame.locals rest []) := by
  obtain ⟨decl, found, mutable, typed⟩ := handoff_global wasm checked
  have wrote := VM.global_set_step wasm dispatch limits (frame state state.frame.locals [] [.i32 ptr]) rest 0
  have compatible : decl.init.type = (SorobanLean.Wasm.Value.i32 ptr).type := typed
  simpa only [LendingSupply.ReceiptSubtraction.frame, LendingVerification.PoolPayout.Amount.setStackPointer,
    found, mutable, compatible, ite_true] using wrote

/-- Operands in the reached f134 loan frame. `stackPointer` is the allocated
    caller stack pointer before f180 temporarily reserves its own 32 bytes. -/
structure FlashFeeOperands where
  resultPointer : BitVec 32
  rate : BitVec 64
  amountLow : BitVec 64
  amountHigh : BitVec 64
  stackPointer : BitVec 32

def FlashFeeOperands.scratch (args : FlashFeeOperands) : BitVec 32 :=
  args.stackPointer - 32

private def FlashFeeOperands.minimumLocals (args : FlashFeeOperands) : Array WasmValue :=
  #[.i32 args.resultPointer, .i64 args.rate, .i64 args.amountLow, .i64 args.amountHigh, .i32 0]

private def FlashFeeOperands.wideLocals (args : FlashFeeOperands) (scratch : BitVec 32) : Array WasmValue :=
  #[.i32 args.resultPointer, .i64 args.amountLow, .i64 args.amountHigh, .i64 args.rate,
    .i64 0, .i64 10000, .i64 0, .i32 scratch]

private def minimumReturnFrame (args : FlashFeeOperands) : VM.Frame :=
  {result := none, locals := args.minimumLocals, code := suffix}

private def wideFrame (args : FlashFeeOperands) (scratch : BitVec 32) (code : List Instr) : VM.Frame :=
  {result := none, locals := args.wideLocals scratch, code}

private def savedPublic (caller : VM.State σ) (publicRest : List Instr) : VM.Frame :=
  {caller.frame with code := publicRest, stack := []}

/-- The actual f180 call of f181, with the f132 and f134 continuations already
    on the caller stack. -/
def wideArithmeticCall (caller : VM.State σ) (args : FlashFeeOperands) (publicRest : List Instr) : VM.State σ :=
  let reserved := setStackPointer caller args.scratch
  {reserved with
    frame := {(wideFrame args args.scratch (.call 181 :: wideResult)) with
      stack := [.i64 0, .i64 10000, .i64 0, .i64 args.rate, .i64 args.amountHigh,
        .i64 args.amountLow, .i32 args.scratch]}
    callers := minimumReturnFrame args :: savedPublic caller publicRest :: caller.callers}

/-- The continuation after exact wide arithmetic returns to f180. The
    arithmetic execution supplies the live instance and Host state. -/
def wideArithmeticReturn (caller : VM.State σ) (args : FlashFeeOperands) (publicRest : List Instr)
    (roundInst : VM.Instance) (roundHost : σ) : VM.State σ :=
  {frame := wideFrame args args.scratch wideResult,
    callers := minimumReturnFrame args :: savedPublic caller publicRest :: caller.callers,
    inst := roundInst, «host» := roundHost}

private theorem read_local_operand (wasm : Module) (dispatch : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (word : WasmValue) (rest : List Instr) (stack : List WasmValue)
    (located : state.frame.locals[index]? = some word) :
    VM.step wasm dispatch limits (frame state state.frame.locals (.localGet index :: rest) stack) =
      .next (frame state state.frame.locals rest (word :: stack)) := by
  have read := VM.local_get_step wasm dispatch limits (frame state state.frame.locals [] stack) rest index
  simp only [LendingSupply.ReceiptSubtraction.frame, located] at read
  exact read

set_option maxHeartbeats 1200000 in
/-- From the reached fee site of the public `flash_loan` wrapper, the exact
    four operands flow through f132 to f180. The caller passes a literal
    10,000 denominator. f177 accepts it and f180 invokes the shared f181
    arithmetic with a 32-byte scratch record and all original limbs. This
    segment starts after the prior public validation and token balance read. -/
theorem loaded_public_flash_fee_reaches_wide_arithmetic {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : roundingHandoffChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (caller : VM.State GuestLedger.State) (args : FlashFeeOperands)
    (located : publicFeeSite artifact.core = some caller.frame.code)
    (empty : caller.frame.stack = [])
    (outputAt : caller.frame.locals[6]? = some (.i32 args.resultPointer))
    (rateAt : caller.frame.locals[10]? = some (.i64 args.rate))
    (lowAt : caller.frame.locals[3]? = some (.i64 args.amountLow))
    (highAt : caller.frame.locals[0]? = some (.i64 args.amountHigh))
    (stackPointer : caller.inst.globals[0]? = some (.i32 args.stackPointer))
    (room : 8 ≤ limits.locals) :
    let dispatch := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ publicRest,
      caller.frame.code = publicFeeOperands ++ publicRest ∧
      VM.Advances (VM.step artifact.core dispatch limits) caller
        (wideArithmeticCall caller args publicRest) := by
  intro dispatch
  have shape := checked
  simp only [roundingHandoffChecked, Bool.and_eq_true] at shape
  obtain ⟨⟨⟨⟨⟨site, feeDefinition⟩, wideDefinition⟩, denominatorDefinition⟩, _⟩, _⟩ := shape
  have selected : LendingSupply.ReceiptSubtraction.checksPrefix publicFeeOperands caller.frame.code = true := by
    simpa only [located, Option.any_some] using site
  obtain ⟨publicRest, startingCode⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix selected
  refine ⟨publicRest, startingCode, ?_⟩
  let step := VM.step artifact.core dispatch limits
  let initial := frame caller caller.frame.locals (publicFeeOperands ++ publicRest) []
  have sameInitial : initial = caller := by
    cases caller with
    | mk publicFrame publicCallers inst hostState =>
      cases publicFrame with
      | mk result stack localDecls code labels =>
        change stack = [] at empty
        change code = publicFeeOperands ++ publicRest at startingCode
        subst stack
        subst code
        rfl
  let feeStack : List WasmValue := [.i64 args.amountHigh, .i64 args.amountLow, .i64 args.rate, .i32 args.resultPointer]
  let callFee := frame caller caller.frame.locals (.call 132 :: publicRest) feeStack
  have pushesPublic : VM.Advances step initial callFee := by
    have output := read_local_operand artifact.core dispatch limits caller 6 (.i32 args.resultPointer)
      (publicFeeOperands.drop 1 ++ publicRest) [] outputAt
    have rate := read_local_operand artifact.core dispatch limits caller 10 (.i64 args.rate)
      (publicFeeOperands.drop 2 ++ publicRest) [.i32 args.resultPointer] rateAt
    have low := read_local_operand artifact.core dispatch limits caller 3 (.i64 args.amountLow)
      (publicFeeOperands.drop 3 ++ publicRest) [.i64 args.rate, .i32 args.resultPointer] lowAt
    have high := read_local_operand artifact.core dispatch limits caller 0 (.i64 args.amountHigh)
      (.call 132 :: publicRest) [.i64 args.amountLow, .i64 args.rate, .i32 args.resultPointer] highAt
    exact .next output (.next rate (.next low (.next high .refl)))
  let enteredFee := {caller with
    frame := {result := none, locals := args.minimumLocals, code := wideCall ++ suffix}
    callers := savedPublic caller publicRest :: caller.callers}
  have entersFee : step callFee = .next enteredFee := by
    obtain ⟨fn, defined, typed, found, locals, body⟩ := checked_definition feeDefinition
    have call := VM.call_defined_step artifact.core dispatch limits callFee publicRest 132
      publicFeeType fn defined found typed
    have enough : ¬ limits.locals < 5 := by omega
    rw [locals, body] at call
    simpa [step, callFee, feeStack, enteredFee, FlashFeeOperands.minimumLocals, savedPublic,
      LendingSupply.ReceiptSubtraction.frame, publicFeeType, SorobanLean.Wasm.Value.type,
      ValType.zero, enough] using call
  let wideStack : List WasmValue := [.i64 0, .i64 10000, .i64 0, .i64 args.rate, .i64 args.amountHigh,
    .i64 args.amountLow, .i32 args.resultPointer]
  let callWide := frame enteredFee args.minimumLocals (.call 180 :: suffix) wideStack
  have pushesWide : VM.Advances step enteredFee callWide :=
    LendingController.PauseSymbol.steps_advance (count := 7) rfl
  let enteredWide := {caller with
    frame := wideFrame args 0 wideCode
    callers := minimumReturnFrame args :: savedPublic caller publicRest :: caller.callers}
  have entersWide : step callWide = .next enteredWide := by
    obtain ⟨fn, defined, typed, found, locals, body⟩ := checked_definition wideDefinition
    have call := VM.call_defined_step artifact.core dispatch limits callWide suffix 180
      wideType fn defined found typed
    have enough : ¬ limits.locals < 8 := by omega
    rw [locals, body] at call
    simpa [step, callWide, wideStack, enteredWide, enteredFee, wideFrame, savedPublic,
      minimumReturnFrame, FlashFeeOperands.wideLocals, LendingSupply.ReceiptSubtraction.frame,
      wideType, SorobanLean.Wasm.Value.type, ValType.zero, enough] using call
  let readStack := frame enteredWide (args.wideLocals 0) (wideCode.drop 1) [.i32 args.stackPointer]
  have readsStack : step enteredWide = .next readStack := by
    have read := VM.global_get_step artifact.core dispatch limits
      (frame enteredWide (args.wideLocals 0) [] []) (wideCode.drop 1) 0
    simpa only [step, enteredWide, readStack, LendingSupply.ReceiptSubtraction.frame, wideFrame,
      stackPointer, show .globalGet 0 :: wideCode.drop 1 = wideCode from rfl] using read
  let beforeWrite := frame enteredWide (args.wideLocals args.scratch) (wideCode.drop 4) [.i32 args.scratch]
  let afterWrite := frame (setStackPointer enteredWide args.scratch) (args.wideLocals args.scratch)
    (wideCode.drop 5) []
  have reserve : VM.Advances step readStack beforeWrite :=
    LendingController.PauseSymbol.steps_advance (count := 3) rfl
  have writesStack : step beforeWrite = .next afterWrite :=
    writeHandoffPointer artifact.core dispatch limits checked
      (frame enteredWide (args.wideLocals args.scratch) [] []) args.scratch (wideCode.drop 5)
  let callDenominator := frame afterWrite (args.wideLocals args.scratch) (wideCode.drop 7) [.i64 0, .i64 10000]
  let afterDenominator := frame afterWrite (args.wideLocals args.scratch) (wideCode.drop 8) []
  have pushesDenominator : VM.Advances step afterWrite callDenominator :=
    LendingController.PauseSymbol.steps_advance (count := 2) rfl
  let enteredDenominator := {afterWrite with
    frame := {result := none, locals := #[.i64 10000, .i64 0], code := denominatorCode}
    callers := afterDenominator.frame :: afterWrite.callers}
  have entersDenominator : step callDenominator = .next enteredDenominator := by
    obtain ⟨fn, defined, typed, found, locals, body⟩ := checked_definition denominatorDefinition
    have call := VM.call_defined_step artifact.core dispatch limits callDenominator
      (wideCode.drop 8) 177 denominatorType fn defined found typed
    have enough : ¬ limits.locals < 2 := by omega
    rw [locals, body] at call
    simpa [step, callDenominator, afterDenominator, enteredDenominator, denominatorType,
      LendingSupply.ReceiptSubtraction.frame, SorobanLean.Wasm.Value.type, enough,
      show wideCode.drop 7 = .call 177 :: wideCode.drop 8 from rfl] using call
  have denominatorReturns : VM.Advances step enteredDenominator afterDenominator :=
    LendingController.PauseSymbol.steps_advance (count := 7) rfl
  have pushesArithmetic : VM.Advances step afterDenominator (wideArithmeticCall caller args publicRest) :=
    LendingController.PauseSymbol.steps_advance (count := 7) rfl
  have execution := pushesPublic.trans (.next entersFee (pushesWide.trans (.next entersWide (.next readsStack
    (reserve.trans (.next writesStack (pushesDenominator.trans (.next entersDenominator
      (denominatorReturns.trans pushesArithmetic)))))))))
  exact Eq.mp (congrArg (fun start =>
    VM.Advances step start (wideArithmeticCall caller args publicRest)) sameInitial) execution

private theorem reads_result_tag (wasm : Module) (dispatch : VM.Host σ) (limits : VM.LimitsConfig)
    (caller : VM.State σ) (args : FlashFeeOperands) (publicRest : List Instr)
    (roundInst : VM.Instance) (roundHost : σ) (memory : MemoryState) (tag : BitVec 32)
    (visible : roundInst.memory = some memory) (tagRead : Memory.loadU 32 4 memory.bytes args.scratch 0 = .ok tag) :
    let initial := wideArithmeticReturn caller args publicRest roundInst roundHost
    let ready := frame initial initial.frame.locals (.ite none wideOverflow [] :: wideAccept)
      [.i32 (Integer.evalEqz (tag &&& 1))]
    VM.Advances (VM.step wasm dispatch limits) initial ready := by
  intro initial ready
  let rest := [.const (.i32 1), .numeric (.bin .i32 .and), .numeric (.eqz .i32),
    .ite none wideOverflow []] ++ wideAccept
  have tagStep := LendingSupply.ReceiptSubtraction.step_load_i32 wasm dispatch limits
    initial memory args.scratch 0 4 2 tag [] rest (by decide) visible tagRead
  exact .next rfl (.next tagStep (.next rfl (.next rfl (.next rfl .refl))))

set_option maxHeartbeats 1200000 in
/-- A returned, present f181 result reaches f132's actual minimum suffix. f180
    copies the exact I128 limbs from the checked record, restores the caller
    stack pointer, and returns with the post-arithmetic Host state intact. -/
theorem loaded_wide_result_returns_to_fee_minimum {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : roundingHandoffChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (caller : VM.State GuestLedger.State) (args : FlashFeeOperands) (publicRest : List Instr)
    (roundInst : VM.Instance) (roundHost : GuestLedger.State) (memory : MemoryState)
    (tag : BitVec 32) (roundedLow roundedHigh : BitVec 64)
    (visible : roundInst.memory = some memory)
    (tagRead : Memory.loadU 32 4 memory.bytes args.scratch 0 = .ok tag)
    (present : tag &&& 1 ≠ 0)
    (lowRead : Memory.loadU 64 8 memory.bytes args.scratch 16 = .ok roundedLow)
    (highRead : Memory.loadU 64 8 memory.bytes args.scratch 24 = .ok roundedHigh)
    (room : args.resultPointer.toNat + 16 ≤ memory.bytes.size) :
    let dispatch := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let initial := wideArithmeticReturn caller args publicRest roundInst roundHost
    ∃ bytesOut restored,
      VM.Advances (VM.step artifact.core dispatch limits) initial restored ∧
      restored.frame = minimumReturnFrame args ∧
      restored.callers = savedPublic caller publicRest :: caller.callers ∧
      restored.host = roundHost ∧
      restored.inst = {roundInst with
        globals := roundInst.globals.setIfInBounds 0 (.i32 (args.scratch + 32))
        memory := some {memory with bytes := bytesOut}} ∧
      bytesOut.size = memory.bytes.size ∧
      Memory.loadU 64 8 bytesOut args.resultPointer 0 = .ok roundedLow ∧
      Memory.loadU 64 8 bytesOut args.resultPointer 8 = .ok roundedHigh ∧
      (∀ i, i < args.resultPointer.toNat ∨ args.resultPointer.toNat + 16 ≤ i →
        bytesOut[i]? = memory.bytes[i]?) := by
  intro dispatch initial
  let step := VM.step artifact.core dispatch limits
  let loc := args.wideLocals args.scratch
  let updated := loc.setIfInBounds 1 (.i64 roundedHigh)
  let point (s : VM.State GuestLedger.State) (locals : Array WasmValue)
      (offset : Nat) (stack : List WasmValue) := frame s locals (wideAccept.drop offset) stack
  have condition : Integer.evalEqz (tag &&& 1) = 0 := by
    have nonzero : ((tag &&& 1) == (0#32)) = false :=
      Bool.eq_false_iff.mpr fun zero => present (beq_iff_eq.mp zero)
    unfold Integer.evalEqz
    change (BitVec.ofBool ((tag &&& 1) == (0#32))).setWidth 32 = 0
    rw [nonzero]
    rfl
  have readTag := reads_result_tag artifact.core dispatch limits caller args publicRest
    roundInst roundHost memory tag visible tagRead
  let branch : VM.Label := ⟨.block, none, [], wideAccept⟩
  let skipped := {initial with frame := {initial.frame with code := [], labels := [branch]}}
  have pass : step (frame initial loc (.ite none wideOverflow [] :: wideAccept) [.i32 0]) =
      .next skipped := rfl
  have close : step skipped = .next (point initial loc 0 []) := rfl
  have firstBound : Memory.effectiveAddress args.resultPointer 0 + 8 ≤ memory.bytes.size := by
    simp [Memory.effectiveAddress] <;> omega
  obtain ⟨lowBytes, lowWrite⟩ := store_exists memory.bytes args.resultPointer 0 roundedLow firstBound
  obtain ⟨lowSize, _, lowFrame⟩ := Memory.store_spec lowWrite
  have secondBound : Memory.effectiveAddress args.resultPointer 8 + 8 ≤ lowBytes.size := by
    simp [Memory.effectiveAddress, lowSize] <;> omega
  obtain ⟨bothBytes, highWrite⟩ := store_exists lowBytes args.resultPointer 8 roundedHigh secondBound
  obtain ⟨bothSize, _, highFrame⟩ := Memory.store_spec highWrite
  let lowStored := {initial with inst := {initial.inst with memory := some {memory with bytes := lowBytes}}}
  let bothStored := {initial with inst := {initial.inst with memory := some {memory with bytes := bothBytes}}}
  have readHigh := LendingSupply.ReceiptSubtraction.step_load_i64 artifact.core dispatch limits initial
    memory args.scratch 24 roundedHigh [] (wideAccept.drop 2) visible highRead
  have readLow := LendingSupply.ReceiptSubtraction.step_load_i64 artifact.core dispatch limits
    (point initial updated 0 []) memory args.scratch 16 roundedLow [.i32 args.resultPointer]
      (wideAccept.drop 6) visible lowRead
  have wroteLow := LendingSupply.ReceiptSubtraction.step_store_i64 artifact.core dispatch limits
    (point initial updated 0 []) memory args.resultPointer 0 roundedLow lowBytes
      (wideAccept.drop 7) visible lowWrite
  have wroteHigh := LendingSupply.ReceiptSubtraction.step_store_i64 artifact.core dispatch limits
    (point lowStored updated 0 []) {memory with bytes := lowBytes} args.resultPointer 8 roundedHigh bothBytes
      (wideAccept.drop 10) rfl highWrite
  let allocated := point bothStored updated 13 [.i32 (args.scratch + 32)]
  let released := point (setStackPointer bothStored (args.scratch + 32)) updated 14 []
  have copyHigh : VM.Advances step (point initial loc 0 [])
      (point initial updated 3 []) :=
    .next rfl (.next readHigh (.next rfl .refl))
  have copyLow : VM.Advances step (point initial updated 3 []) (point lowStored updated 7 []) :=
    .next rfl (.next rfl (.next readLow (.next wroteLow .refl)))
  have secondStore : VM.Advances step (point lowStored updated 7 []) (point bothStored updated 10 []) :=
    .next rfl (.next rfl (.next wroteHigh .refl))
  have releaseOperands : VM.Advances step (point bothStored updated 10 []) allocated :=
    .next rfl (.next rfl (.next rfl .refl))
  have releaseNow : step allocated = .next released :=
    writeHandoffPointer artifact.core dispatch limits checked (point bothStored updated 14 []) _ []
  let returned := {released with
    frame := minimumReturnFrame args, callers := savedPublic caller publicRest :: caller.callers}
  have resume : step released = .next returned := rfl
  have lowPart : (roundedHigh ++ roundedLow).extractLsb' 0 64 = roundedLow := BitVec.extractLsb'_append_eq_right
  have highPart : (roundedHigh ++ roundedLow).extractLsb' 64 64 = roundedHigh := BitVec.extractLsb'_append_eq_left
  have bothReads := LendingSupply.ReceiptSubtraction.reads_written_receipt memory.bytes lowBytes bothBytes
    args.resultPointer (roundedHigh ++ roundedLow) room
      (by rw [lowPart]; exact lowWrite) (by rw [highPart]; exact highWrite)
  rw [lowPart, highPart] at bothReads
  refine ⟨bothBytes, returned, ?_, rfl, rfl, rfl, rfl, bothSize.trans lowSize, bothReads.1, bothReads.2, ?_⟩
  · rw [condition] at readTag
    exact readTag.trans (.next pass (.next close
      (copyHigh.trans (copyLow.trans (secondStore.trans
        (releaseOperands.trans (.next releaseNow (.next resume .refl))))))))
  · intro i outside
    have followsLow : i < Memory.effectiveAddress args.resultPointer 0 ∨
        Memory.effectiveAddress args.resultPointer 0 + 8 ≤ i := by
      simp [Memory.effectiveAddress] <;> omega
    have followsHigh : i < Memory.effectiveAddress args.resultPointer 8 ∨
        Memory.effectiveAddress args.resultPointer 8 + 8 ≤ i := by
      simp [Memory.effectiveAddress] <;> omega
    rw [highFrame _ followsHigh, lowFrame _ followsLow]

/-- The absent wide-arithmetic result takes the exact MathOverflow branch
    before f180 copies result data or resumes f132. -/
theorem loaded_wide_result_absent_rejects {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : roundingHandoffChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (caller : VM.State GuestLedger.State) (args : FlashFeeOperands) (publicRest : List Instr)
    (roundInst : VM.Instance) (roundHost : GuestLedger.State) (memory : MemoryState)
    (tag diagnostic : BitVec 32)
    (visible : roundInst.memory = some memory)
    (tagRead : Memory.loadU 32 4 memory.bytes args.scratch 0 = .ok tag)
    (absent : tag &&& 1 = 0)
    (readDiagnostic : Memory.loadU 32 1 memory.bytes 16880 0 = .ok diagnostic)
    (room : 1 ≤ limits.locals) :
    let dispatch := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let initial := wideArithmeticReturn caller args publicRest roundInst roundHost
    ∃ steps final,
      VM.Terminates (VM.step artifact.core dispatch limits) initial steps
        (.error (.hostError 0 33)) final ∧
      final.inst = roundInst ∧ final.host = roundHost := by
  intro dispatch initial
  let step := VM.step artifact.core dispatch limits
  let loc := args.wideLocals args.scratch
  let ready := frame initial loc (.ite none wideOverflow [] :: wideAccept) [.i32 1]
  let failed := {initial with frame := {initial.frame with
    code := wideOverflow
    labels := [⟨.block, none, [], wideAccept⟩]}}
  have condition : Integer.evalEqz (tag &&& 1) = 1 := by
    rw [absent] <;> rfl
  have tagSteps := reads_result_tag artifact.core dispatch limits caller args publicRest
    roundInst roundHost memory tag visible tagRead
  have marked : VM.Advances step initial ready := by rw [condition] at tagSteps; exact tagSteps
  have enter : step ready = .next failed := rfl
  obtain ⟨final, trapped, hostEq, instEq⟩ :=
    LendingSupply.ContractError.loaded_contract_error_traps artifact poolFailure
      (Bool.and_eq_true_iff.mp checked).2 ctx nested limits failed 16880 33 memory diagnostic
      rfl rfl visible readDiagnostic room
  obtain ⟨steps, execution⟩ := (marked.trans (.next enter .refl)).thenTerminates trapped
  exact ⟨steps, final, execution, instEq, hostEq⟩

set_option maxHeartbeats 1000000 in
/-- Compose the present f181 result with the exact f180 write and the checked
    f132 fee minimum, then return into the saved f134 continuation. The
    modeled arithmetic must supply the reached option tag and rounded words. -/
theorem loaded_wide_result_returns_flash_fee_to_public {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : roundingHandoffChecked artifact.core = true)
    (minimumChecked : PoolFlashMinimum.checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (caller : VM.State GuestLedger.State) (args : FlashFeeOperands) (publicRest : List Instr)
    (roundInst : VM.Instance) (roundHost : GuestLedger.State) (memory : MemoryState)
    (tag : BitVec 32) (roundedLow roundedHigh : BitVec 64)
    (visible : roundInst.memory = some memory)
    (tagRead : Memory.loadU 32 4 memory.bytes args.scratch 0 = .ok tag)
    (present : tag &&& 1 ≠ 0)
    (lowRead : Memory.loadU 64 8 memory.bytes args.scratch 16 = .ok roundedLow)
    (highRead : Memory.loadU 64 8 memory.bytes args.scratch 24 = .ok roundedHigh)
    (room : args.resultPointer.toNat + 16 ≤ memory.bytes.size) :
    let dispatch := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let initial := wideArithmeticReturn caller args publicRest roundInst roundHost
    let minimum := args.rate ≠ 0 ∧ roundedLow = 0 ∧ roundedHigh = 0
    ∃ contents final,
      VM.Advances (VM.step artifact.core dispatch limits) initial final ∧
      final.frame = savedPublic caller publicRest ∧ final.callers = caller.callers ∧
      final.host = roundHost ∧ final.inst = {roundInst with
        globals := roundInst.globals.setIfInBounds 0 (.i32 args.stackPointer)
        memory := some {memory with bytes := contents}} ∧
      contents.size = memory.bytes.size ∧
      Memory.loadU 64 8 contents args.resultPointer 0 = .ok (if minimum then 1 else roundedLow) ∧
      Memory.loadU 64 8 contents args.resultPointer 8 = .ok (if minimum then 0 else roundedHigh) ∧
      (∀ i, i < args.resultPointer.toNat ∨ args.resultPointer.toNat + 16 ≤ i →
        contents[i]? = memory.bytes[i]?) := by
  intro dispatch initial minimum
  let step := VM.step artifact.core dispatch limits
  obtain ⟨copiedBytes, restored, throughWide, frameIs, callersAre, hostIs, instanceIs,
    byteSize, copyLow, copyHigh, copyFrame⟩ := loaded_wide_result_returns_to_fee_minimum
      artifact checked ctx nested limits caller args publicRest roundInst roundHost memory tag roundedLow
      roundedHigh visible tagRead present lowRead highRead room
  let copy : MemoryState := {memory with bytes := copiedBytes}
  have copyVisible : restored.inst.memory = some copy := congrArg VM.Instance.memory instanceIs
  have copyRoom : args.resultPointer.toNat + 16 ≤ copy.bytes.size := by
    change args.resultPointer.toNat + 16 ≤ copiedBytes.size
    rwa [byteSize]
  obtain ⟨_, completeFee, contents, throughFee, endCode, endStack, endCallers, endHost,
    endInstance, endResult, endLabels, feeSize, feeLow, feeHigh, feeFrame⟩ :=
    loaded_pool_flash_minimum_after_rounding artifact minimumChecked ctx nested limits restored copy
      args.resultPointer args.rate args.amountLow args.amountHigh roundedLow roundedHigh 0
      copyVisible copyRoom copyLow copyHigh
  have atMinimum : frame restored args.minimumLocals suffix [] = restored := by
    cases restored with
    | mk current callers inst hostState =>
      change current = minimumReturnFrame args at frameIs
      subst current
      rfl
  have feeTrace : VM.Advances step restored completeFee := by
    change VM.Advances step (frame restored args.minimumLocals suffix []) completeFee at throughFee
    rwa [atMinimum] at throughFee
  have zeroLabels : completeFee.frame.labels = [] := by
    rw [endLabels, frameIs]; rfl
  have voidResult : completeFee.frame.result = none := by
    rw [endResult, frameIs]; rfl
  have callerStack : completeFee.callers = savedPublic caller publicRest :: caller.callers :=
    endCallers.trans callersAre
  let final := {completeFee with frame := savedPublic caller publicRest, callers := caller.callers}
  have exactCode : {completeFee with frame := {completeFee.frame with code := []}} = completeFee := by
    cases completeFee with
    | mk finalFrame callStack inst hostState =>
      cases finalFrame with
      | mk result stack localDecls code labels =>
        change code = [] at endCode
        subst code
        rfl
  have returns : step completeFee = .next final := by
    have resumed := VM.end_function_step artifact.core dispatch limits completeFee zeroLabels
    calc step completeFee = step {completeFee with frame := {completeFee.frame with code := []}} :=
           congrArg step exactCode.symm
         _ = .next final := by
           simpa only [step, final, voidResult, endStack, callerStack, Option.toList_none,
             List.nil_append, ite_true] using resumed
  have restoredPointer : args.scratch + 32 = args.stackPointer := by
    exact BitVec.sub_add_cancel _ _
  have finalInstance : final.inst = {roundInst with
      globals := roundInst.globals.setIfInBounds 0 (.i32 args.stackPointer)
      memory := some {memory with bytes := contents}} := by
    change completeFee.inst = _
    rw [endInstance, instanceIs, restoredPointer]
  exact ⟨contents, final, throughWide.trans (feeTrace.trans (.next returns .refl)),
    rfl, rfl, endHost.trans hostIs, finalInstance, feeSize.trans byteSize, feeLow, feeHigh,
    fun i outside => (feeFrame i outside).trans (copyFrame i outside)⟩

/-- A public fee leg from the checked f134 call site back to its actual
    continuation. The shared f181 proof must supply the intervening execution
    and the present result record. The path ends before the additive term checks, callback, repayment and
    storage finalization. -/
theorem loaded_public_flash_fee_rounding_handoff {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : roundingHandoffChecked artifact.core = true)
    (minimumChecked : LendingVerification.PoolFlashMinimum.checked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (caller : VM.State GuestLedger.State) (args : FlashFeeOperands)
    (located : publicFeeSite artifact.core = some caller.frame.code)
    (empty : caller.frame.stack = [])
    (outputAt : caller.frame.locals[6]? = some (.i32 args.resultPointer))
    (rateAt : caller.frame.locals[10]? = some (.i64 args.rate))
    (lowAt : caller.frame.locals[3]? = some (.i64 args.amountLow))
    (highAt : caller.frame.locals[0]? = some (.i64 args.amountHigh))
    (stackPointer : caller.inst.globals[0]? = some (.i32 args.stackPointer))
    (capacity : 8 ≤ limits.locals)
    (roundInst : VM.Instance) (roundHost : GuestLedger.State) (memory : MemoryState)
    (tag : BitVec 32) (roundedLow roundedHigh : BitVec 64)
    (rounded : VM.Advances
      (VM.step artifact.core (LinkedLedger.contractFrameHost 28 artifact.core ctx nested) limits)
      (wideArithmeticCall caller args (caller.frame.code.drop publicFeeOperands.length))
      (wideArithmeticReturn caller args (caller.frame.code.drop publicFeeOperands.length) roundInst roundHost))
    (visible : roundInst.memory = some memory)
    (tagRead : Memory.loadU 32 4 memory.bytes args.scratch 0 = .ok tag)
    (present : tag &&& 1 ≠ 0)
    (lowRead : Memory.loadU 64 8 memory.bytes args.scratch 16 = .ok roundedLow)
    (highRead : Memory.loadU 64 8 memory.bytes args.scratch 24 = .ok roundedHigh)
    (room : args.resultPointer.toNat + 16 ≤ memory.bytes.size) :
    let dispatch := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let publicRest := caller.frame.code.drop publicFeeOperands.length
    let minimum := args.rate ≠ 0 ∧ roundedLow = 0 ∧ roundedHigh = 0
    ∃ contents final,
      VM.Advances (VM.step artifact.core dispatch limits) caller final ∧
      final.frame = savedPublic caller publicRest ∧ final.callers = caller.callers ∧
      final.host = roundHost ∧ final.inst = {roundInst with
        globals := roundInst.globals.setIfInBounds 0 (.i32 args.stackPointer)
        memory := some {memory with bytes := contents}} ∧
      contents.size = memory.bytes.size ∧
      Memory.loadU 64 8 contents args.resultPointer 0 = .ok (if minimum then 1 else roundedLow) ∧
      Memory.loadU 64 8 contents args.resultPointer 8 = .ok (if minimum then 0 else roundedHigh) ∧
      (∀ i, i < args.resultPointer.toNat ∨ args.resultPointer.toNat + 16 ≤ i →
        contents[i]? = memory.bytes[i]?) := by
  intro dispatch publicRest minimum
  obtain ⟨rest, code, entryTrace⟩ := loaded_public_flash_fee_reaches_wide_arithmetic
    artifact checked ctx nested limits caller args located empty outputAt rateAt lowAt highAt stackPointer capacity
  have sameRest : publicRest = rest := by
    change caller.frame.code.drop publicFeeOperands.length = rest
    rw [code, List.drop_left]
  have arithmeticEntered : VM.Advances (VM.step artifact.core dispatch limits) caller
      (wideArithmeticCall caller args publicRest) := by
    rwa [sameRest]
  obtain ⟨contents, final, toPublic, frameIs, callers, hostEq, inst, size, low, high, memoryFrame⟩ :=
    loaded_wide_result_returns_flash_fee_to_public artifact checked minimumChecked ctx nested limits
      caller args publicRest roundInst roundHost memory tag roundedLow roundedHigh visible tagRead present lowRead highRead room
  exact ⟨contents, final, arithmeticEntered.trans (rounded.trans toPublic), frameIs, callers,
    hostEq, inst, size, low, high, memoryFrame⟩

end LendingVerification.PoolFlashMinimum

#audit_soroban_theorem LendingVerification.PoolFlashMinimum.loaded_pool_flash_minimum_after_rounding

#audit_soroban_theorem LendingVerification.PoolFlashMinimum.loaded_wide_result_returns_to_fee_minimum
#audit_soroban_theorem LendingVerification.PoolFlashMinimum.loaded_wide_result_absent_rejects

#audit_soroban_theorem LendingVerification.PoolFlashMinimum.loaded_wide_result_returns_flash_fee_to_public

#audit_soroban_theorem LendingVerification.PoolFlashMinimum.loaded_public_flash_fee_reaches_wide_arithmetic

#audit_soroban_theorem LendingVerification.PoolFlashMinimum.loaded_public_flash_fee_rounding_handoff
