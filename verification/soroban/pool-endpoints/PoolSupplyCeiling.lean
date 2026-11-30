import PoolSupplyShares
import PoolPayoutAmount

namespace LendingVerification.PoolSupplyCeiling

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PoolSupplyShares (Word)
open LendingVerification.PoolPayout

private abbrev frame := @ReceiptSubtraction.frame
private def fitsIndex : Nat := 92
private def guardIndex : Nat := 95
private def fitsType : FuncType := ⟨#[.i64, .i64, .i64, .i64], some .i32⟩
private def guardType : FuncType := ⟨#[.i32], none⟩
private def ceilingLo : Word := 7783891381071642623
private def ceilingHi : Word := 1152921504600070712

def ceiling : Int := 21267647932433653966460912964485513215

theorem ceiling_words_match : (ceilingHi ++ ceilingLo).toInt = ceiling := by decide

private def wordOver (high low : Word) : BitVec 32 :=
  if high = ceilingHi then Integer.evalRel .gtU low ceilingLo else Integer.evalRel .gtS high ceilingHi

private theorem word_over_exact (high low : Word) :
    wordOver high low = (BitVec.ofBool (decide (ceiling < (high ++ low).toInt))).setWidth 32 := by
  have lowBound := low.isLt
  have ceilingLoBound := ceilingLo.isLt
  rw [← ceiling_words_match, BitVec.toInt_append, BitVec.toInt_append]
  change wordOver high low =
    (BitVec.ofBool (decide ((2^64 : Int) * ceilingHi.toInt + ceilingLo.toNat <
      (2^64 : Int) * high.toInt + low.toNat))).setWidth 32
  by_cases same : high = ceilingHi
  · rw [wordOver, ite_eq_left same, same]
    have lex : (2^64 : Int) * ceilingHi.toInt + ceilingLo.toNat <
        (2^64 : Int) * ceilingHi.toInt + low.toNat ↔ ceilingLo.toNat < low.toNat := by omega
    unfold Integer.evalRel
    change (BitVec.ofBool (ceilingLo.ult low)).setWidth 32 = _
    rw [BitVec.ult_eq_decide]
    exact congrArg (fun b : Bool => (BitVec.ofBool b).setWidth 32)
      (decide_eq_decide.mpr lex.symm)
  · have intsDiffer : high.toInt ≠ ceilingHi.toInt := BitVec.toInt_ne.mpr same
    have lex : (2^64 : Int) * ceilingHi.toInt + ceilingLo.toNat <
        (2^64 : Int) * high.toInt + low.toNat ↔ ceilingHi.toInt < high.toInt := by omega
    rw [wordOver, ite_eq_right same]
    change (BitVec.ofBool (ceilingHi.slt high)).setWidth 32 = _
    have cond : ceilingHi.slt high = decide (ceilingHi.toInt < high.toInt) := by
      by_cases positive : ceilingHi.toInt < high.toInt
      · rw [show ceilingHi.slt high = true from BitVec.slt_iff_toInt_lt.mpr positive, decide_eq_true positive]
      · rw [Bool.eq_false_iff.mpr (fun yes => positive (BitVec.slt_iff_toInt_lt.mp yes)), decide_eq_false positive]
    rw [cond]
    exact congrArg (fun b : Bool => (BitVec.ofBool b).setWidth 32) (decide_eq_decide.mpr lex.symm)

private def indexResult : List Instr :=
  [.localGet 4, .memory (.load .i32 4 false 2 0), .localGet 4, .memory (.load .i64 8 false 3 16),
   .const (.i64 (ceilingLo + 1)), .numeric (.rel .i64 .ltU), .localGet 4,
   .memory (.load .i64 8 false 3 24), .localTee 0, .const (.i64 ceilingHi), .numeric (.rel .i64 .ltS),
   .localGet 0, .const (.i64 ceilingHi), .numeric (.rel .i64 .eq), .select,
   .numeric (.bin .i32 .and), .localSet 5]

private def indexCode : List Instr :=
  [.localGet 4, .localGet 0, .localGet 1, .localGet 2, .localGet 3, .call 93] ++ indexResult

private def restore : List Instr :=
  Amount.releaseScratch 32 4 ++ [.localGet 5]

private def firstDecision : List Instr := .ite none indexCode [] :: restore

private def compare : List Instr :=
  [.localGet 0, .const (.i64 ceilingLo), .numeric (.rel .i64 .gtU),
   .localGet 1, .const (.i64 ceilingHi), .numeric (.rel .i64 .gtS),
   .localGet 1, .const (.i64 ceilingHi), .numeric (.rel .i64 .eq),
   .select, .numeric (.eqz .i32)]

private def allocate : List Instr :=
  [.globalGet 0, .const (.i32 32), .numeric (.bin .i32 .sub), .localTee 4, .globalSet 0]

private def fitsBody : List Instr := allocate ++ compare ++ firstDecision

private def definitionChecked (wasm : Module) (index : Nat) (type : FuncType)
    (locals : Array (Nat × ValType)) (instructions : List Instr) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some type) &&
    (wasm.functions[index - wasm.imports.size]?).any (fun fn =>
      decide (fn.locals = locals) && LendingController.PauseSymbol.codeMatches 96 instructions fn.body)

private theorem checked_definition {wasm : Module} {index : Nat} {type : FuncType}
    {locals : Array (Nat × ValType)} {instructions : List Instr}
    (checked : definitionChecked wasm index type locals instructions = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ VM.functionType wasm index = .ok type ∧
      wasm.functions[index - wasm.imports.size]? = some fn ∧ fn.locals = locals ∧ fn.body = instructions := by
  simp only [definitionChecked, Bool.and_eq_true] at checked
  obtain ⟨abi, found⟩ := checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm index = .ok type := by
    cases result : VM.functionType wasm index <;> simp_all [Except.toOption]
  cases function : wasm.functions[index - wasm.imports.size]? with
  | none => simp [function] at found
  | some fn =>
    rw [function, Option.any_some, Bool.and_eq_true] at found
    exact ⟨fn, defined, signature, rfl, of_decide_eq_true found.1,
      LendingController.PauseSymbol.code_matches found.2⟩

private def stackChecked (wasm : Module) : Bool :=
  wasm.globals[0]?.any fun decl => decl.mutable && decide (decl.init.type = .i32)

def fitsChecked (wasm : Module) : Bool :=
  definitionChecked wasm fitsIndex fitsType #[(2, .i32)] fitsBody && stackChecked wasm

private def compareCallFrame (state : VM.State σ) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  frame state state.frame.locals (.call fitsIndex :: rest)
    (.i64 indexHigh :: .i64 indexLow :: .i64 high :: .i64 low :: saved)

private def fitsFrame (state : VM.State σ) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  {state with
    frame := {
      result := some .i32
      locals := #[.i64 low, .i64 high, .i64 indexLow, .i64 indexHigh, .i32 0, .i32 0]
      code := fitsBody}
    callers := {state.frame with code := rest, stack := saved} :: state.callers}

private theorem enters_fits (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : fitsChecked wasm = true) (state : VM.State σ) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 6 ≤ limits.locals) :
    VM.step wasm guestHost limits (compareCallFrame state high low indexHigh indexLow rest saved) =
      .next (fitsFrame state high low indexHigh indexLow rest saved) := by
  obtain ⟨fn, defined, signature, found, locals, code⟩ :=
    checked_definition (Bool.and_eq_true_iff.mp checked).1
  have call := VM.call_defined_step wasm guestHost limits (compareCallFrame state high low indexHigh indexLow rest saved)
    rest fitsIndex fitsType fn defined found signature
  have localArray : (#[.i64 low, .i64 high, .i64 indexLow, .i64 indexHigh] : Array SorobanLean.Wasm.Value) ++
      Array.replicate 2 (.i32 0#32) = #[.i64 low, .i64 high, .i64 indexLow, .i64 indexHigh, .i32 0#32, .i32 0#32] := rfl
  simp [compareCallFrame, fitsFrame, ReceiptSubtraction.frame, fitsType, locals, code, Nat.not_lt.mpr capacity,
    SorobanLean.Wasm.Value.type, ValType.zero] at call ⊢
  rw [localArray] at call
  exact call

private theorem stack_declaration {wasm : Module} (checked : stackChecked wasm = true) :
    ∃ decl, wasm.globals[0]? = some decl ∧ decl.mutable = true ∧ decl.init.type = .i32 := by
  cases found : wasm.globals[0]? with
  | none => simp [stackChecked, found] at checked
  | some decl =>
    simp only [stackChecked, found, Option.any_some, Bool.and_eq_true] at checked
    exact ⟨decl, rfl, checked.1, of_decide_eq_true checked.2⟩

private theorem set_pointer (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (allowed : stackChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) :
    VM.step wasm guestHost limits (frame state state.frame.locals (.globalSet 0 :: rest) (.i32 ptr :: saved)) =
      .next (frame (Amount.setStackPointer state ptr) state.frame.locals rest saved) := by
  obtain ⟨decl, found, mutable, type⟩ := stack_declaration allowed
  have write := VM.global_set_step wasm guestHost limits
    (frame state state.frame.locals [] (.i32 ptr :: saved)) rest 0
  simpa only [ReceiptSubtraction.frame, Amount.setStackPointer, found, mutable, type,
    show (SorobanLean.Wasm.Value.i32 ptr).type = .i32 from rfl, ite_true] using write


private def countDecision (state : VM.State σ) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (sp : BitVec 32) : VM.State σ :=
  let entered := fitsFrame state high low indexHigh indexLow rest saved
  frame (Amount.setStackPointer entered (sp - 32))
    #[.i64 low, .i64 high, .i64 indexLow, .i64 indexHigh, .i32 (sp - 32), .i32 0]
    (.numeric (.eqz .i32) :: firstDecision) [.i32 (wordOver high low)]

private theorem advances_to_count_decision (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : fitsChecked wasm = true)
    (state : VM.State σ) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 6 ≤ limits.locals) (sp : BitVec 32)
    (stackPointer : state.inst.globals[0]? = some (.i32 sp)) :
    VM.Advances (VM.step wasm guestHost limits)
      (compareCallFrame state high low indexHigh indexLow rest saved)
      (countDecision state high low indexHigh indexLow rest saved sp) := by
  let step := VM.step wasm guestHost limits
  let entered := fitsFrame state high low indexHigh indexLow rest saved
  let newSP := sp - 32
  let allocatedLocals : Array SorobanLean.Wasm.Value :=
    #[.i64 low, .i64 high, .i64 indexLow, .i64 indexHigh, .i32 newSP, .i32 0]
  let allocationTail := [.const (.i32 32), .numeric (.bin .i32 .sub), .localTee 4, .globalSet 0]
    ++ compare ++ firstDecision
  have readsPointer : step entered = .next (frame entered entered.frame.locals allocationTail [.i32 sp]) := by
    have read := VM.global_get_step wasm guestHost limits
      (frame entered entered.frame.locals [] []) allocationTail 0
    simpa [step, entered, fitsFrame, ReceiptSubtraction.frame, fitsBody, allocate, allocationTail, stackPointer] using read
  let beforeWrite := frame entered allocatedLocals (.globalSet 0 :: compare ++ firstDecision) [.i32 newSP]
  have subtract : VM.Advances step (frame entered entered.frame.locals allocationTail [.i32 sp]) beforeWrite :=
    LendingController.PauseSymbol.steps_advance (count := 3) rfl
  let allocated := frame (Amount.setStackPointer entered newSP) allocatedLocals (compare ++ firstDecision) []
  have stackW : stackChecked wasm = true := (Bool.and_eq_true_iff.mp checked).2
  have writesPointer : step beforeWrite = .next allocated :=
    set_pointer wasm guestHost limits stackW (frame entered allocatedLocals [] []) newSP (compare ++ firstDecision) []
  let lhs := Integer.evalRel .gtU low ceilingLo
  let rhs := Integer.evalRel .gtS high ceilingHi
  let same := Integer.evalRel .eq high ceilingHi
  let atSelect := frame allocated allocatedLocals (.select :: .numeric (.eqz .i32) :: firstDecision)
    [.i32 same, .i32 rhs, .i32 lhs]
  have compareWords : VM.Advances step allocated atSelect :=
    LendingController.PauseSymbol.steps_advance (count := 9) rfl
  have cmp : (if same = 0 then SorobanLean.Wasm.Value.i32 rhs else .i32 lhs) =
      .i32 (wordOver high low) := by
    by_cases equal : high = ceilingHi
    · have yes : same = 1 := by simp [same, Integer.evalRel, equal] <;> rfl
      rw [wordOver, ite_eq_left equal, yes, ite_eq_right (by decide : (1 : BitVec 32) ≠ 0)]
    · have falseTag : (high == ceilingHi) = false := beq_eq_false_iff_ne.mpr equal
      have no : same = 0 := by simp only [same, Integer.evalRel, falseTag]; rfl
      rw [wordOver, ite_eq_right equal, no, ite_eq_left rfl]

  have selects : step atSelect = .next (countDecision state high low indexHigh indexLow rest saved sp) := by
    have chosen := VM.select_step wasm guestHost limits
      (frame allocated allocatedLocals [] []) (.numeric (.eqz .i32) :: firstDecision)
      same (.i32 lhs) (.i32 rhs) rfl
    rw [cmp] at chosen
    exact chosen
  exact .next (enters_fits wasm guestHost limits checked state high low indexHigh indexLow
    rest saved capacity) (.next readsPointer (subtract.trans (.next writesPointer
      (compareWords.trans (.next selects .refl)))))

/-- The f92 ceiling comparator short-circuits on the exact signed count
limit. It skips the indexed half-up calculation, returns false and restores
the original Wasm instance and linked Host state. -/
theorem loaded_pool_share_count_exceeds_ceiling {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : fitsChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 6 ≤ limits.locals) (sp : BitVec 32)
    (stackPointer : state.inst.globals[0]? = some (.i32 sp))
    (exceeds : ceiling < (high ++ low).toInt) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    VM.Advances (VM.step artifact.core guestHost limits)
      (compareCallFrame state high low indexHigh indexLow rest saved)
      (frame state state.frame.locals rest (.i32 0 :: saved)) := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  let entered := fitsFrame state high low indexHigh indexLow rest saved
  let newSP := sp - 32
  let allocatedLocals : Array SorobanLean.Wasm.Value :=
    #[.i64 low, .i64 high, .i64 indexLow, .i64 indexHigh, .i32 newSP, .i32 0]

  let allocated := Amount.setStackPointer entered newSP
  let afterSelect := frame allocated allocatedLocals (.numeric (.eqz .i32) :: firstDecision) [.i32 1]
  have reached : VM.Advances step (compareCallFrame state high low indexHigh indexLow rest saved) afterSelect := by
    have trace := advances_to_count_decision artifact.core guestHost limits checked state high low indexHigh indexLow
      rest saved capacity sp stackPointer
    have count : wordOver high low = 1 := by
      rw [word_over_exact, decide_eq_true exceeds]
      rfl
    simpa only [countDecision, count, afterSelect, allocated, entered, allocatedLocals, newSP] using trace
  have stackW : stackChecked artifact.core = true := (Bool.and_eq_true_iff.mp checked).2
  let beforeRestore := frame allocated allocatedLocals (.globalSet 0 :: [.localGet 5]) [.i32 (newSP + 32)]
  have avoidsIndex : VM.Advances step afterSelect beforeRestore :=
    LendingController.PauseSymbol.steps_advance (count := 6) rfl
  let restored := frame (Amount.setStackPointer (Amount.setStackPointer entered newSP) (newSP + 32))
    allocatedLocals [.localGet 5] []
  have restoreStep : step beforeRestore = .next restored :=
    set_pointer artifact.core guestHost limits stackW (frame allocated allocatedLocals [] [])
      (newSP + 32) [.localGet 5] []
  have ptr : newSP + 32 = sp := by
    change sp - 32 + 32 = sp
    exact BitVec.sub_add_cancel sp 32
  have globals := Amount.reestablishStackPointer entered sp newSP stackPointer
  let resumed := frame (Amount.setStackPointer (Amount.setStackPointer entered newSP) (newSP + 32))
    allocatedLocals [] [.i32 0]
  have output : step restored = .next resumed := rfl
  have returns : step resumed = .next (frame state state.frame.locals rest (.i32 0 :: saved)) := by
    rw [show resumed = frame entered allocatedLocals [] [.i32 0] by
      simp only [resumed, ptr]
      simp only [Amount.setStackPointer, ReceiptSubtraction.frame] at globals ⊢
      rw [globals]]
    rfl
  exact reached.trans (avoidsIndex.trans (.next restoreStep (.next output (.next returns .refl))))




def beforeValuation (state : VM.State σ) (sp : BitVec 32)
    (high low indexHigh indexLow : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  let entered := Amount.setStackPointer (fitsFrame state high low indexHigh indexLow rest saved) (sp - 32)
  {entered with frame := {entered.frame with
    locals := #[.i64 low, .i64 high, .i64 indexLow, .i64 indexHigh, .i32 (sp - 32), .i32 0]
    code := .call 93 :: indexResult
    stack := [.i64 indexHigh, .i64 indexLow, .i64 high, .i64 low, .i32 (sp - 32)]
    labels := [⟨.block, none, [], restore⟩] } }

/-- For a raw share count within the exact ceiling, f92 calls f93 with
that count and its supplied index, with a 32-byte stack output area. -/
theorem loaded_pool_count_within_ceiling_calls_valuation {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : fitsChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 6 ≤ limits.locals) (sp : BitVec 32)
    (stackPointer : state.inst.globals[0]? = some (.i32 sp))
    (fits : (high ++ low).toInt ≤ ceiling) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    VM.Advances (VM.step artifact.core guestHost limits)
      (compareCallFrame state high low indexHigh indexLow rest saved)
      (beforeValuation state sp high low indexHigh indexLow rest saved) := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  have trace := advances_to_count_decision artifact.core guestHost limits checked state high low indexHigh indexLow
    rest saved capacity sp stackPointer
  have count : wordOver high low = 0 := by
    rw [word_over_exact, decide_eq_false (Int.not_lt.mpr fits)]
    rfl
  apply trace.trans
  simp only [countDecision, count]
  exact LendingController.PauseSymbol.steps_advance (count := 7) rfl

private def wordAtMost (high low : Word) : BitVec 32 :=
  if high = ceilingHi then Integer.evalRel .ltU low (ceilingLo + 1) else Integer.evalRel .ltS high ceilingHi

private theorem word_at_most_exact (high low : Word) :
    wordAtMost high low = (BitVec.ofBool (decide ((high ++ low).toInt ≤ ceiling))).setWidth 32 := by
  have lowBound := low.isLt
  have ceilingLoBound := ceilingLo.isLt
  have plusOne : (ceilingLo + 1).toNat = ceilingLo.toNat + 1 := by decide
  rw [← ceiling_words_match, BitVec.toInt_append, BitVec.toInt_append]
  change wordAtMost high low =
    (BitVec.ofBool (decide ((2^64 : Int) * high.toInt + low.toNat ≤
      (2^64 : Int) * ceilingHi.toInt + ceilingLo.toNat))).setWidth 32
  by_cases same : high = ceilingHi
  · rw [wordAtMost, ite_eq_left same, same]
    have lex : low.toNat < (ceilingLo + 1).toNat ↔
        (2^64 : Int) * ceilingHi.toInt + low.toNat ≤ (2^64 : Int) * ceilingHi.toInt + ceilingLo.toNat := by
      omega
    change (BitVec.ofBool (low.ult (ceilingLo + 1))).setWidth 32 = _
    rw [BitVec.ult_eq_decide]
    exact congrArg (fun b : Bool => (BitVec.ofBool b).setWidth 32) (decide_eq_decide.mpr lex)
  · have intsDiffer : high.toInt ≠ ceilingHi.toInt := BitVec.toInt_ne.mpr same
    have lex : high.toInt < ceilingHi.toInt ↔
        (2^64 : Int) * high.toInt + low.toNat ≤ (2^64 : Int) * ceilingHi.toInt + ceilingLo.toNat := by omega
    rw [wordAtMost, ite_eq_right same]
    change (BitVec.ofBool (high.slt ceilingHi)).setWidth 32 = _
    have cond : high.slt ceilingHi = decide (high.toInt < ceilingHi.toInt) := by
      by_cases positive : high.toInt < ceilingHi.toInt
      · rw [show high.slt ceilingHi = true from BitVec.slt_iff_toInt_lt.mpr positive, decide_eq_true positive]
      · rw [Bool.eq_false_iff.mpr (fun yes => positive (BitVec.slt_iff_toInt_lt.mp yes)), decide_eq_false positive]
    rw [cond]
    exact congrArg (fun b : Bool => (BitVec.ofBool b).setWidth 32) (decide_eq_decide.mpr lex)

def indexAccepted (valid : Bool) (high low : Word) : BitVec 32 :=
  (BitVec.ofBool (valid && decide ((high ++ low).toInt ≤ ceiling))).setWidth 32

private theorem masked_acceptance (valid : Bool) (high low : Word) :
    (BitVec.ofBool valid).setWidth 32 &&& wordAtMost high low = indexAccepted valid high low := by
  rw [word_at_most_exact]
  unfold indexAccepted
  generalize decide ((high ++ low).toInt ≤ ceiling) = fits
  cases valid <;> cases fits <;> rfl


private def indexLowLoad : Instr := .memory (.load .i64 8 false 3 16)
private def indexHighLoad : Instr := .memory (.load .i64 8 false 3 24)

private def afterHighLoad : List Instr :=
  [.localTee 0, .const (.i64 ceilingHi), .numeric (.rel .i64 .ltS), .localGet 0,
   .const (.i64 ceilingHi), .numeric (.rel .i64 .eq), .select,
   .numeric (.bin .i32 .and), .localSet 5]

def valuationResultFrame (state : VM.State σ) (sp : BitVec 32)
    (countHigh countLow indexHigh indexLow : Word) : VM.State σ :=
  { state with
    frame := { state.frame with
      locals := #[.i64 countLow, .i64 countHigh, .i64 indexLow, .i64 indexHigh, .i32 sp, .i32 0]
      code := indexResult
      stack := []
      labels := [⟨.block, none, [], restore⟩] } }

def valuationReturnFrame (state : VM.State σ) (sp : BitVec 32)
    (countHigh indexHigh indexLow : Word) (valid : Bool) (high resultLow : Word) : VM.State σ :=
  let answer := indexAccepted valid high resultLow
  let withPointer := Amount.setStackPointer state (sp + 32)
  { withPointer with
    frame := { state.frame with
      locals := #[.i64 high, .i64 countHigh, .i64 indexLow, .i64 indexHigh, .i32 sp, .i32 answer]
      code := []
      stack := [.i32 answer]
      labels := [] } }

/-- Given f93's materialized optional valuation, f92 accepts precisely a
present result whose signed I128 value is at most the exact ceiling. The
continuation changes only local registers and the restored stack pointer. -/
theorem loaded_pool_ceiling_consumes_valuation {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : fitsChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (sp : BitVec 32) (countHigh countLow indexHigh indexLow : Word)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (valid : Bool) (high low : Word)
    (tag : Memory.loadU 32 4 memory.bytes sp 0 = .ok ((BitVec.ofBool valid).setWidth 32))
    (readLow : Memory.loadU 64 8 memory.bytes sp 16 = .ok low)
    (readHigh : Memory.loadU 64 8 memory.bytes sp 24 = .ok high) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    VM.Advances (VM.step artifact.core guestHost limits)
      (valuationResultFrame state sp countHigh countLow indexHigh indexLow)
      (valuationReturnFrame state sp countHigh indexHigh indexLow valid high low) := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  let start := valuationResultFrame state sp countHigh countLow indexHigh indexLow
  let locals := start.frame.locals
  let loadedTag := (BitVec.ofBool valid).setWidth 32
  let tailTag := [.localGet 4, indexLowLoad, .const (.i64 (ceilingLo + 1)),
    .numeric (.rel .i64 .ltU), .localGet 4, indexHighLoad] ++ afterHighLoad
  have tagStep : step (frame start locals (.memory (.load .i32 4 false 2 0) :: tailTag) [.i32 sp]) =
      .next (frame start locals tailTag [.i32 loadedTag]) :=
    ReceiptSubtraction.step_load_i32 _ _ _ (frame start locals [] []) memory sp 0 4 2 loadedTag [] tailTag
      (by decide) visible tag
  let tailLow := [.const (.i64 (ceilingLo + 1)), .numeric (.rel .i64 .ltU), .localGet 4, indexHighLoad] ++
    afterHighLoad
  have lowStep : step (frame start locals (indexLowLoad :: tailLow) [.i32 sp, .i32 loadedTag]) =
      .next (frame start locals tailLow [.i64 low, .i32 loadedTag]) :=
    ReceiptSubtraction.step_load_i64 _ _ _ (frame start locals [] []) memory sp 16 low [.i32 loadedTag] tailLow
      visible readLow
  let lhs := Integer.evalRel .ltU low (ceilingLo + 1)
  let rhs := Integer.evalRel .ltS high ceilingHi
  let same := Integer.evalRel .eq high ceilingHi
  have prepareHigh : VM.Advances step (frame start locals tailLow [.i64 low, .i32 loadedTag])
      (frame start locals (indexHighLoad :: afterHighLoad) [.i32 sp, .i32 lhs, .i32 loadedTag]) :=
    LendingController.PauseSymbol.steps_advance (count := 3) rfl
  have highStep : step (frame start locals (indexHighLoad :: afterHighLoad) [.i32 sp, .i32 lhs, .i32 loadedTag]) =
      .next (frame start locals afterHighLoad [.i64 high, .i32 lhs, .i32 loadedTag]) :=
    ReceiptSubtraction.step_load_i64 _ _ _ (frame start locals [] []) memory sp 24 high [.i32 lhs, .i32 loadedTag]
      afterHighLoad visible readHigh
  let changed := #[SorobanLean.Wasm.Value.i64 high, .i64 countHigh, .i64 indexLow, .i64 indexHigh, .i32 sp, .i32 0]
  let afterSelect : List Instr := [.numeric (.bin .i32 .and), .localSet 5]
  let selectFrame := frame start changed (.select :: afterSelect) [.i32 same, .i32 rhs, .i32 lhs, .i32 loadedTag]
  have compareWords : VM.Advances step (frame start locals afterHighLoad [.i64 high, .i32 lhs, .i32 loadedTag])
      selectFrame := LendingController.PauseSymbol.steps_advance (count := 6) rfl
  have cmp : (if same = 0 then SorobanLean.Wasm.Value.i32 rhs else .i32 lhs) =
      .i32 (wordAtMost high low) := by
    by_cases equal : high = ceilingHi
    · have yes : same = 1 := by simp [same, Integer.evalRel, equal] <;> rfl
      rw [wordAtMost, ite_eq_left equal, yes, ite_eq_right (by decide : (1 : BitVec 32) ≠ 0)]
    · have falseTag : (high == ceilingHi) = false := beq_eq_false_iff_ne.mpr equal
      have no : same = 0 := by simp only [same, Integer.evalRel, falseTag]; rfl
      rw [wordAtMost, ite_eq_right equal, no, ite_eq_left rfl]
  let selected := frame start changed afterSelect [.i32 (wordAtMost high low), .i32 loadedTag]
  have chooses : step selectFrame = .next selected := by
    have chosen := VM.select_step artifact.core guestHost limits
      (frame start changed [] [.i32 loadedTag]) afterSelect same (.i32 lhs) (.i32 rhs) rfl
    rw [cmp] at chosen
    exact chosen
  let answer := indexAccepted valid high low
  let finalLocals :=
    #[SorobanLean.Wasm.Value.i64 high, .i64 countHigh, .i64 indexLow, .i64 indexHigh, .i32 sp, .i32 answer]
  let atGlobal := { start with frame := { start.frame with
    locals := finalLocals
    code := [.globalSet 0, .localGet 5]
    stack := [.i32 (sp + 32)]
    labels := [] } }
  have getsAnswer : VM.Advances step selected atGlobal := by
    have mask : loadedTag &&& wordAtMost high low = answer := masked_acceptance valid high low
    have masks : step selected = .next
        (frame start changed [.localSet 5] [.i32 (loadedTag &&& wordAtMost high low)]) := rfl
    rw [mask] at masks
    exact .next masks (LendingController.PauseSymbol.steps_advance (count := 5) rfl)
  let afterGlobal := frame (Amount.setStackPointer atGlobal (sp + 32)) finalLocals [.localGet 5] []
  have restores : step atGlobal = .next afterGlobal := set_pointer artifact.core guestHost limits
    (Bool.and_eq_true_iff.mp checked).2 (frame atGlobal finalLocals [] []) (sp + 32) [.localGet 5] []
  exact .next rfl (.next tagStep (.next rfl (.next lowStep (prepareHigh.trans (.next highStep
    (compareWords.trans (.next chooses (getsAnswer.trans (.next restores (.next rfl .refl))))))))))

private def poolError : ContractError.Site := ⟨45, 40, 0⟩

private def rejection : List Instr := ContractError.rejectCode poolError 16922 136

private def loadWord (offset : Nat) : Instr := .memory (.load .i64 8 false 3 offset)

private def loadOperands (lo hi indexLo indexHi : Nat) : List Instr :=
  [.localGet 0, loadWord lo, .localGet 0, loadWord hi,
    .localGet 0, loadWord indexLo, .localGet 0, loadWord indexHi]

private def debtBody : List Instr := loadOperands 32 40 64 72 ++ [.call fitsIndex, .brIf 1]

private def compareBody : List Instr :=
  loadOperands 16 24 80 88 ++ [.call fitsIndex, .ite none debtBody []] ++ rejection

private def guardBody : List Instr := [.block none compareBody]

def guardChecked (wasm : Module) : Bool :=
  fitsChecked wasm && definitionChecked wasm guardIndex guardType #[] guardBody &&
    ContractError.failWrapperChecked poolError wasm

private def guardCallFrame (state : VM.State σ) (market : BitVec 32)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  frame state state.frame.locals (.call guardIndex :: rest) (.i32 market :: saved)

private def guardFrame (state : VM.State σ) (market : BitVec 32)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  {state with
    frame := {result := none, locals := #[.i32 market], code := guardBody}
    callers := {state.frame with code := rest, stack := saved} :: state.callers}

private theorem enters_guard (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : guardChecked wasm = true) (state : VM.State σ) (market : BitVec 32)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 6 ≤ limits.locals) :
    VM.step wasm guestHost limits (guardCallFrame state market rest saved) =
      .next (guardFrame state market rest saved) := by
  obtain ⟨fn, defined, signature, found, locals, code⟩ :=
    checked_definition (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
  have call := VM.call_defined_step wasm guestHost limits (guardCallFrame state market rest saved)
    rest guardIndex guardType fn defined found signature
  have room : 1 ≤ limits.locals := by omega
  simpa [guardCallFrame, guardFrame, ReceiptSubtraction.frame, guardType, locals, code, Nat.not_lt.mpr room,
    SorobanLean.Wasm.Value.type] using call

private theorem loads_operands (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (market : BitVec 32) (memory : MemoryState)
    (lo hi indexLo indexHi : Nat) (high low indexHigh indexLow : Word)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (countLow : Memory.loadU 64 8 memory.bytes market lo = .ok low)
    (countHigh : Memory.loadU 64 8 memory.bytes market hi = .ok high)
    (valueLow : Memory.loadU 64 8 memory.bytes market indexLo = .ok indexLow)
    (valueHigh : Memory.loadU 64 8 memory.bytes market indexHi = .ok indexHigh) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state #[.i32 market] (loadOperands lo hi indexLo indexHi ++ .call fitsIndex :: rest) [])
      (compareCallFrame (frame state #[.i32 market] [] []) high low indexHigh indexLow rest []) := by
  let base := frame state #[.i32 market] [] []
  let tail4 := .call fitsIndex :: rest
  let tail3 := [.localGet 0, loadWord indexHi] ++ tail4
  let tail2 := [.localGet 0, loadWord indexLo] ++ tail3
  let tail1 := [.localGet 0, loadWord hi] ++ tail2
  exact .next rfl (.next (ReceiptSubtraction.step_load_i64 _ _ _ base memory market lo low [] tail1 visible countLow)
    (.next rfl (.next (ReceiptSubtraction.step_load_i64 _ _ _ base memory market hi high [.i64 low] tail2 visible countHigh)
      (.next rfl (.next (ReceiptSubtraction.step_load_i64 _ _ _ base memory market indexLo indexLow
        [.i64 high, .i64 low] tail3 visible valueLow) (.next rfl
          (.next (ReceiptSubtraction.step_load_i64 _ _ _ base memory market indexHi indexHigh
            [.i64 indexLow, .i64 high, .i64 low] tail4 visible valueHigh) .refl)))))))

/-- The linked f95 market-entry guard rejects the first (supply) count
above the exact ceiling, without running either half-up valuation or
reading the debt inputs. The error wrapper leaves the instance and Host
state as they were on entry to this guard. -/
theorem loaded_pool_supply_count_ceiling_rejects {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : guardChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (market sp : BitVec 32) (high low indexHigh indexLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 6 ≤ limits.locals)
    (stackPointer : state.inst.globals[0]? = some (.i32 sp))
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (countLow : Memory.loadU 64 8 memory.bytes market 16 = .ok low)
    (countHigh : Memory.loadU 64 8 memory.bytes market 24 = .ok high)
    (valueLow : Memory.loadU 64 8 memory.bytes market 80 = .ok indexLow)
    (valueHigh : Memory.loadU 64 8 memory.bytes market 88 = .ok indexHigh)
    (diagnosticByte : BitVec 32) (diagnostic : Memory.loadU 32 1 memory.bytes 16922 0 = .ok diagnosticByte)
    (exceeds : ceiling < (high ++ low).toInt) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ fuel final, VM.Terminates (VM.step artifact.core guestHost limits)
        (guardCallFrame state market rest saved) fuel (.error (.hostError 0 136)) final ∧
      final.inst = state.inst ∧ final.host = state.host := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  let entered := guardFrame state market rest saved
  let body := {entered with frame := {entered.frame with
    code := compareBody
    labels := [⟨.block, none, [], []⟩]}}
  let compareTail := .ite none debtBody [] :: rejection
  let beforeCompare := compareCallFrame body high low indexHigh indexLow compareTail []
  let afterCompare := frame body body.frame.locals compareTail [.i32 0]
  let reject := frame body body.frame.locals rejection []
  have start : VM.Advances step (guardCallFrame state market rest saved) body :=
    .next (enters_guard artifact.core guestHost limits checked state market rest saved capacity) (.next rfl .refl)
  have operands : VM.Advances step body beforeCompare :=
    loads_operands artifact.core guestHost limits body market memory 16 24 80 88
      high low indexHigh indexLow compareTail visible countLow countHigh valueLow valueHigh
  have fits := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  have compareCounts : VM.Advances step beforeCompare afterCompare :=
    loaded_pool_share_count_exceeds_ceiling artifact fits ctx nested limits body high low indexHigh indexLow
      compareTail [] capacity sp stackPointer exceeds
  have rejects : VM.Advances step afterCompare reject :=
    LendingController.PauseSymbol.steps_advance (count := 2) rfl
  obtain ⟨final, trapped, sameHost, sameInst⟩ := ContractError.loaded_contract_error_traps
    artifact poolError (Bool.and_eq_true_iff.mp checked).2 ctx nested limits reject 16922 136 memory diagnosticByte
    rfl rfl visible diagnostic (by omega)
  obtain ⟨fuel, trace⟩ := (start.trans (operands.trans (compareCounts.trans rejects))).thenTerminates trapped
  exact ⟨fuel, final, trace, sameInst, sameHost⟩


def supplySiteChecked (wasm : Module) : Bool :=
  (PoolSupplyShares.supplyLoop wasm).any fun loop =>
    ReceiptSubtraction.checksPrefix [.localGet 3, .call guardIndex] (loop.drop 132)

theorem supply_site_exact {wasm : Module} (checked : supplySiteChecked wasm = true) :
    ∃ loop rest, PoolSupplyShares.supplyLoop wasm = some loop ∧
      loop.drop 132 = .localGet 3 :: .call guardIndex :: rest := by
  cases found : PoolSupplyShares.supplyLoop wasm with
  | none => simp [supplySiteChecked, found] at checked
  | some loop =>
    simp only [supplySiteChecked, found, Option.any_some] at checked
    obtain ⟨rest, tail⟩ := ReceiptSubtraction.checked_has_prefix checked
    exact ⟨loop, rest, rfl, tail⟩

/-- Join the market entry guard to its exact Pool Supply call site between
share updates and the cash credit. A rejected supply count reaches the exact
error before the cash helper. No write or Host effect occurs in this segment. -/
theorem loaded_supply_loop_count_ceiling_rejects {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : guardChecked artifact.core = true) (site : supplySiteChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (market sp : BitVec 32) (high low indexHigh indexLow : Word)
    (marketLocal : state.frame.locals[3]? = some (.i32 market))
    (saved : List SorobanLean.Wasm.Value) (capacity : 6 ≤ limits.locals)
    (stackPointer : state.inst.globals[0]? = some (.i32 sp))
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (countLow : Memory.loadU 64 8 memory.bytes market 16 = .ok low)
    (countHigh : Memory.loadU 64 8 memory.bytes market 24 = .ok high)
    (valueLow : Memory.loadU 64 8 memory.bytes market 80 = .ok indexLow)
    (valueHigh : Memory.loadU 64 8 memory.bytes market 88 = .ok indexHigh)
    (diagnosticByte : BitVec 32) (diagnostic : Memory.loadU 32 1 memory.bytes 16922 0 = .ok diagnosticByte)
    (exceeds : ceiling < (high ++ low).toInt) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ loop fuel final, PoolSupplyShares.supplyLoop artifact.core = some loop ∧
      VM.Terminates (VM.step artifact.core guestHost limits) (frame state state.frame.locals (loop.drop 132) saved)
        fuel (.error (.hostError 0 136)) final ∧
      final.inst = state.inst ∧ final.host = state.host := by
  intro guestHost
  obtain ⟨loop, rest, found, code⟩ := supply_site_exact site
  obtain ⟨fuel, final, trace, sameInst, sameHost⟩ := loaded_pool_supply_count_ceiling_rejects
    artifact checked ctx nested limits state market sp high low indexHigh indexLow rest saved capacity stackPointer
    memory visible countLow countHigh valueLow valueHigh diagnosticByte diagnostic exceeds
  have loads : VM.step artifact.core guestHost limits (frame state state.frame.locals (loop.drop 132) saved) =
      .next (guardCallFrame state market rest saved) := by
    rw [code]
    simpa [guardCallFrame, ReceiptSubtraction.frame, marketLocal] using
      VM.local_get_step artifact.core guestHost limits (frame state state.frame.locals [] saved)
        (.call guardIndex :: rest) 3
  exact ⟨loop, fuel + 1, final, found, .next loads trace, sameInst, sameHost⟩


private theorem preserves_diagnostic (before after : Memory.LinearMemory)
    (bounds : 16923 ≤ before.size) (same : after[16922]? = before[16922]?) :
    Memory.loadU 32 1 after 16922 0 = Memory.loadU 32 1 before 16922 0 := by
  have afterBounds : 16923 ≤ after.size := by
    have inside : 16922 < before.size := by omega
    have existsByte : after[16922]? = some before[16922] := same.trans (Array.getElem?_eq_getElem inside)
    exact Nat.succ_le_of_lt (Array.getElem?_eq_some_iff.mp existsByte).1
  have bytes : Memory.readBytes after 16922 1 = Memory.readBytes before 16922 1 := by
    apply List.ext_getElem?
    intro index
    by_cases inside : index < 1
    · rw [Memory.readBytes_get afterBounds inside, Memory.readBytes_get bounds inside]
      obtain rfl : index = 0 := by omega
      exact same
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length afterBounds]; omega),
        List.getElem?_eq_none (by rw [Memory.readBytes_length bounds]; omega)]
  have address : Memory.effectiveAddress 16922 0 = 16922 := by decide
  simp only [Memory.loadU, Memory.load, address, Nat.reduceAdd, bounds, afterBounds, ite_true, bytes]

/-- Compose the released share writes with the first guard branch. If the
actual updated total exceeds the ceiling, the linked Pool Supply segment
traps with error 136 after the two share scratch writes and before cash
credit. The Host state is preserved through the entire segment. -/
theorem loaded_supply_share_updates_reach_count_ceiling {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (adder : PoolSupplyShares.adderChecked artifact.core = true)
    (shares : PoolSupplyShares.shareSitesChecked artifact.core = true)
    (checked : guardChecked artifact.core = true) (site : supplySiteChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base sp : BitVec 32)
    (positionHigh positionLow totalHigh totalLow mintedHigh mintedLow indexHigh indexLow : Word)
    (inputs : PoolSupplyShares.ShareOperands state.frame.locals base positionHigh positionLow mintedHigh mintedLow)
    (marketLocal : state.frame.locals[3]? = some (.i32 (base + 336)))
    (capacity : 6 ≤ limits.locals) (stackPointer : state.inst.globals[0]? = some (.i32 sp))
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (bounds : base.toNat + 432 ≤ memory.bytes.size) (pointerBounds : base.toNat + 432 < 2^32)
    (countLow : Memory.loadU 64 8 memory.bytes base 352 = .ok totalLow)
    (countHigh : Memory.loadU 64 8 memory.bytes base 360 = .ok totalHigh)
    (valueLow : Memory.loadU 64 8 memory.bytes (base + 336) 80 = .ok indexLow)
    (valueHigh : Memory.loadU 64 8 memory.bytes (base + 336) 88 = .ok indexHigh)
    (diagnosticByte : BitVec 32) (diagnostic : Memory.loadU 32 1 memory.bytes 16922 0 = .ok diagnosticByte)
    (diagBounds : 16923 ≤ memory.bytes.size) (separate : 16922 < base.toNat + 160)
    (positionFits : (positionHigh ++ positionLow).saddOverflow (mintedHigh ++ mintedLow) = false)
    (totalFits : (totalHigh ++ totalLow).saddOverflow (mintedHigh ++ mintedLow) = false)
    (exceeds : ceiling < (totalHigh ++ totalLow).toInt + (mintedHigh ++ mintedLow).toInt)
    (saved : List SorobanLean.Wasm.Value) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ loop fuel final, PoolSupplyShares.supplyLoop artifact.core = some loop ∧
      VM.Terminates (VM.step artifact.core guestHost limits) (frame state state.frame.locals (loop.drop 118) saved)
        fuel (.error (.hostError 0 136)) final ∧ final.host = state.host := by
  intro guestHost
  let market := base + 336
  let updated := (totalHigh ++ totalLow) + (mintedHigh ++ mintedLow)
  obtain ⟨shareRest, written, fetch, shareTrace, _, _, low, high, _, exactTotal, unchanged⟩ :=
    PoolSupplyShares.loaded_supply_writes_exact_share_deltas artifact adder shares ctx nested limits
      state base positionHigh positionLow totalHigh totalLow mintedHigh mintedLow inputs memory visible
      (by omega) (by omega) countLow countHigh (by omega) positionFits totalFits saved
  obtain ⟨loop, rest, found, code⟩ := supply_site_exact site
  have startAt := Option.some.inj (by simpa only [found, Option.map_some] using fetch)
  have nextAt : loop.drop 132 = shareRest := by
    rw [show 132 = 118 + 14 by decide, ← List.drop_drop, startAt]
    rfl
  have marketNat : market.toNat = base.toNat + 336 := by
    change (base + (336 : BitVec 32)).toNat = _
    rw [BitVec.toNat_add]
    change (base.toNat + 336) % 2^32 = _
    exact Nat.mod_eq_of_lt (by omega)
  have totalNat : (base + (352 : BitVec 32)).toNat = base.toNat + 352 := by
    rw [BitVec.toNat_add]
    change (base.toNat + 352) % 2^32 = _
    exact Nat.mod_eq_of_lt (by omega)
  have lowAddress : Memory.effectiveAddress market 16 = Memory.effectiveAddress (base + 352) 0 := by
    unfold Memory.effectiveAddress
    rw [marketNat, totalNat]
    change base.toNat + 336 + 16 = base.toNat + 352 + 0
    omega
  have highAddress : Memory.effectiveAddress market 24 = Memory.effectiveAddress (base + 352) 8 := by
    unfold Memory.effectiveAddress
    rw [marketNat, totalNat]
    change base.toNat + 336 + 24 = base.toNat + 352 + 8
    omega
  have updatedLow : Memory.loadU 64 8 written market 16 = .ok (updated.extractLsb' 0 64) := by
    simpa only [Memory.loadU, Memory.load, lowAddress] using low
  have updatedHigh : Memory.loadU 64 8 written market 24 = .ok (updated.extractLsb' 64 64) := by
    simpa only [Memory.loadU, Memory.load, highAddress] using high
  have indexLoads (offset : BitVec 32) (isIndex : offset = 80 ∨ offset = 88) :
      Memory.loadU 64 8 written market offset = Memory.loadU 64 8 memory.bytes market offset := by
    have atNat : Memory.effectiveAddress market offset = base.toNat + 336 + offset.toNat := by
      unfold Memory.effectiveAddress
      rw [marketNat]
    have beforeFits : Memory.effectiveAddress market offset + 8 ≤ memory.bytes.size := by
      rw [atNat]
      rcases isIndex with rfl | rfl <;> simp <;> omega
    have pastTotal : base.toNat + 368 ≤ Memory.effectiveAddress market offset := by
      rw [atNat]
      rcases isIndex with rfl | rfl <;> simp <;> omega
    have lastInside : Memory.effectiveAddress market offset + 7 < memory.bytes.size := by omega
    have preserves (j : Nat) : written[Memory.effectiveAddress market offset + j]? =
        memory.bytes[Memory.effectiveAddress market offset + j]? :=
      unchanged _ (by omega) (by omega)
    have lastPresent : written[Memory.effectiveAddress market offset + 7]? =
        some memory.bytes[Memory.effectiveAddress market offset + 7] :=
      (preserves 7).trans (Array.getElem?_eq_getElem lastInside)
    have lastWritten := (Array.getElem?_eq_some_iff.mp lastPresent).1
    exact ReceiptSubtraction.load_of_equal_bytes memory.bytes written market offset beforeFits (by omega)
      (fun j _ => preserves j)
  let finalMemory := {memory with bytes := written}
  let afterShares := {state with inst := {state.inst with memory := some finalMemory}}
  have concat : updated.extractLsb' 64 64 ++ updated.extractLsb' 0 64 = updated :=
    BitVec.extractLsb'_append_extractLsb'
  have over : ceiling < (updated.extractLsb' 64 64 ++ updated.extractLsb' 0 64).toInt := by
    rw [concat, exactTotal]
    exact exceeds
  have diag := (preserves_diagnostic memory.bytes written diagBounds
    (unchanged 16922 (.inl separate) (.inl (by omega)))).trans diagnostic
  obtain ⟨guardLoop, guardFuel, final, guardFound, guardTrace, _, sameHost⟩ :=
    loaded_supply_loop_count_ceiling_rejects artifact checked site ctx nested limits afterShares market sp
      (updated.extractLsb' 64 64) (updated.extractLsb' 0 64) indexHigh indexLow marketLocal saved capacity stackPointer
      finalMemory rfl updatedLow updatedHigh ((indexLoads 80 (.inl rfl)).trans valueLow)
      ((indexLoads 88 (.inr rfl)).trans valueHigh) diagnosticByte diag over
  have sameLoop : guardLoop = loop := Option.some.inj (guardFound.symm.trans found)
  subst guardLoop
  rw [nextAt] at guardTrace
  rw [← startAt] at shareTrace
  obtain ⟨fuel, trace⟩ := shareTrace.thenTerminates guardTrace
  exact ⟨loop, fuel, final, found, trace, sameHost⟩

end LendingVerification.PoolSupplyCeiling

#audit_soroban_theorem LendingVerification.PoolSupplyCeiling.ceiling_words_match
#audit_soroban_theorem LendingVerification.PoolSupplyCeiling.loaded_pool_share_count_exceeds_ceiling

#audit_soroban_theorem LendingVerification.PoolSupplyCeiling.loaded_pool_supply_count_ceiling_rejects

#audit_soroban_theorem LendingVerification.PoolSupplyCeiling.loaded_pool_ceiling_consumes_valuation

#audit_soroban_theorem LendingVerification.PoolSupplyCeiling.loaded_supply_loop_count_ceiling_rejects

#audit_soroban_theorem LendingVerification.PoolSupplyCeiling.loaded_pool_count_within_ceiling_calls_valuation

#audit_soroban_theorem LendingVerification.PoolSupplyCeiling.loaded_supply_share_updates_reach_count_ceiling
