import PauseSymbol
import ContractError
import SorobanLean.ProofAudit

namespace LendingWithdraw.PoolWithdrawDebit

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame
private abbrev steps := @LendingController.PauseSymbol.steps_advance

private def debitIndex : Nat := 53
private def nonnegativeIndex : Nat := 54
private def reservesIndex : Nat := 55
private def debitType : FuncType := ⟨#[.i32, .i64, .i64], none⟩
private def nonnegativeType : FuncType := ⟨#[.i64, .i64], none⟩
private def reservesType : FuncType := ⟨#[.i64, .i64, .i64, .i64], none⟩
private def poolError : ContractError.Site := ⟨45, 40, 0⟩
private def rejectNegative : List Instr := ContractError.rejectCode poolError 16880 14
private def rejectOverflow : List Instr := ContractError.rejectCode poolError 16880 33
private def rejectReserves : List Instr := ContractError.rejectCode poolError 16922 112
private def readLow : Instr := .memory (.load .i64 8 false 3 96)
private def readHigh : Instr := .memory (.load .i64 8 false 3 104)
private def writeLow : Instr := .memory (.store .i64 8 3 96)
private def writeHigh : Instr := .memory (.store .i64 8 3 104)

private def nonnegativeBody : List Instr :=
  [.localGet 1, .const (.i64 0), .numeric (.rel .i64 .ltS), .ite none rejectNegative []]

private def reservesCompare : List Instr :=
  [.localGet 0, .localGet 2, .numeric (.rel .i64 .geU), .localGet 1, .localGet 3,
    .numeric (.rel .i64 .geS), .localGet 1, .localGet 3, .numeric (.rel .i64 .eq)]

private def reservesDecision : List Instr := [.select, .numeric (.eqz .i32), .ite none rejectReserves []]

private def reservesBody : List Instr := reservesCompare ++ reservesDecision

private def arithmetic : List Instr :=
  [.localGet 2, .localGet 3, .numeric (.bin .i64 .xor), .localGet 3, .localGet 3, .localGet 2,
    .numeric (.bin .i64 .sub), .localGet 1, .localGet 4, .numeric (.rel .i64 .gtU),
    .numeric (.extendI32 false), .numeric (.bin .i64 .sub), .localTee 2, .numeric (.bin .i64 .xor),
    .numeric (.bin .i64 .and), .const (.i64 0), .numeric (.rel .i64 .ltS)]

private def writes : List Instr :=
  [.localGet 0, .localGet 4, .localGet 1, .numeric (.bin .i64 .sub), writeLow,
   .localGet 0, .localGet 2, writeHigh]

private def overflowTest : List Instr := .ite none rejectOverflow [] :: writes
private def arithmeticTail : List Instr := arithmetic ++ overflowTest
private def reservesCall : List Instr := .localGet 1 :: .localGet 2 :: .call reservesIndex :: arithmeticTail
private def afterHigh : List Instr := .localTee 3 :: reservesCall
private def afterLow : List Instr := .localTee 4 :: .localGet 0 :: readHigh :: afterHigh
private def debitTail : List Instr := .localGet 0 :: readLow :: afterLow
private def debitBody : List Instr := .localGet 1 :: .localGet 2 :: .call nonnegativeIndex :: debitTail

private def definitionChecked (wasm : Module) (index : Nat) (signature : FuncType)
    (locals : Array (Nat × ValType)) (body : List Instr) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some signature) &&
    (wasm.functions[index - wasm.imports.size]?).any (fun fn =>
      decide (fn.locals = locals) && LendingController.PauseSymbol.codeMatches 96 body fn.body)

private theorem checked_definition {wasm : Module} {index : Nat} {signature : FuncType}
    {locals : Array (Nat × ValType)} {body : List Instr}
    (checked : definitionChecked wasm index signature locals body = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ VM.functionType wasm index = .ok signature ∧
      wasm.functions[index - wasm.imports.size]? = some fn ∧ fn.locals = locals ∧ fn.body = body := by
  simp only [definitionChecked, Bool.and_eq_true] at checked
  obtain ⟨abi, found⟩ := checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm index = .ok signature := by
    cases result : VM.functionType wasm index <;> simp_all [Except.toOption]
  cases function : wasm.functions[index - wasm.imports.size]? with
  | none => simp [function] at found
  | some fn =>
    rw [function, Option.any_some, Bool.and_eq_true] at found
    exact ⟨fn, defined, signature, rfl, of_decide_eq_true found.1,
      LendingController.PauseSymbol.code_matches found.2⟩

def helpersChecked (wasm : Module) : Bool :=
  definitionChecked wasm debitIndex debitType #[(2, .i64)] debitBody &&
    definitionChecked wasm nonnegativeIndex nonnegativeType #[] nonnegativeBody &&
    definitionChecked wasm reservesIndex reservesType #[] reservesBody

private def beforeDebit (state : VM.State σ) (ptr : BitVec 32) (amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  frame state state.frame.locals (.call debitIndex :: rest)
    (.i64 amountHigh :: .i64 amountLow :: .i32 ptr :: saved)

private def debitFrame (state : VM.State σ) (ptr : BitVec 32) (amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  {state with
    frame := {
      result := none
      locals := #[.i32 ptr, .i64 amountLow, .i64 amountHigh, .i64 0, .i64 0]
      code := debitBody}
    callers := {state.frame with code := rest, stack := saved} :: state.callers}

private theorem enters_debit (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : helpersChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (amountHigh amountLow : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 5 ≤ limits.locals) :
    VM.step wasm guestHost limits (beforeDebit state ptr amountHigh amountLow rest saved) =
      .next (debitFrame state ptr amountHigh amountLow rest saved) := by
  obtain ⟨fn, defined, signature, found, locals, code⟩ :=
    checked_definition (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  have call := VM.call_defined_step wasm guestHost limits (beforeDebit state ptr amountHigh amountLow rest saved)
    rest debitIndex debitType fn defined found signature
  have localArray : (#[.i32 ptr, .i64 amountLow, .i64 amountHigh] : Array SorobanLean.Wasm.Value) ++
      Array.replicate 2 (.i64 0#64) = #[.i32 ptr, .i64 amountLow, .i64 amountHigh, .i64 0#64, .i64 0#64] := rfl
  simp [beforeDebit, debitFrame, ReceiptSubtraction.frame, debitType, locals, code, Nat.not_lt.mpr capacity,
    SorobanLean.Wasm.Value.type, ValType.zero] at call ⊢
  rw [localArray] at call
  exact call

private def nonnegativeFrame (body : VM.State σ) (amountHigh amountLow : Word) : VM.State σ :=
  {body with
    frame := {result := none, locals := #[.i64 amountLow, .i64 amountHigh], code := nonnegativeBody}
    callers := {body.frame with code := debitTail, stack := []} :: body.callers}

private def nonnegativeTest (body : VM.State σ) (amountHigh amountLow : Word) : VM.State σ :=
  let check := nonnegativeFrame body amountHigh amountLow
  frame check check.frame.locals [.ite none rejectNegative []] [.i32 (Integer.evalRel .ltS amountHigh 0)]

private theorem computes_sign (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : helpersChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (amountHigh amountLow : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 5 ≤ limits.locals) :
    let body := debitFrame state ptr amountHigh amountLow rest saved
    VM.Advances (VM.step wasm guestHost limits) body (nonnegativeTest body amountHigh amountLow) := by
  intro body
  let step := VM.step wasm guestHost limits
  let guardArgs := frame body body.frame.locals (.call nonnegativeIndex :: debitTail) [.i64 amountHigh, .i64 amountLow]
  obtain ⟨fn, defined, signature, found, locals, code⟩ :=
    checked_definition (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
  have room : 2 ≤ limits.locals := by omega
  have enters : step guardArgs = .next (nonnegativeFrame body amountHigh amountLow) := by
    have call := VM.call_defined_step wasm guestHost limits guardArgs debitTail nonnegativeIndex nonnegativeType
      fn defined found signature
    simpa [step, guardArgs, nonnegativeFrame, ReceiptSubtraction.frame, nonnegativeType, locals, code,
      Nat.not_lt.mpr room, SorobanLean.Wasm.Value.type] using call
  exact .next rfl (.next rfl (.next enters (steps (count := 3) rfl)))

private theorem debit_sign_is_exact (high low : Word) :
    Integer.evalRel .ltS high 0 = (BitVec.ofBool (decide ((high ++ low).toInt < 0))).setWidth 32 := by
  have lowBound : low.toNat < 2^64 := low.isLt
  have same : high.toInt < 0 ↔ (high ++ low).toInt < 0 := by
    rw [BitVec.toInt_append]
    change high.toInt < 0 ↔ (2^64 : Int) * high.toInt + low.toNat < 0
    omega
  have bit : high.slt 0 = decide (high.toInt < 0) := by
    apply Bool.eq_iff_iff.mpr
    simp [BitVec.slt_iff_toInt_lt]
  simp only [Integer.evalRel, bit, decide_eq_decide.mpr same]

private theorem nonnegative_passes (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : helpersChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (amountHigh amountLow : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 5 ≤ limits.locals) (nonnegative : 0 ≤ (amountHigh ++ amountLow).toInt) :
    let body := debitFrame state ptr amountHigh amountLow rest saved
    VM.Advances (VM.step wasm guestHost limits) body (frame body body.frame.locals debitTail []) := by
  intro body
  have comparison : Integer.evalRel .ltS amountHigh 0 = 0 := by
    rw [debit_sign_is_exact, decide_eq_false (Int.not_lt.mpr nonnegative)]
    rfl
  have finishes : VM.Advances (VM.step wasm guestHost limits) (nonnegativeTest body amountHigh amountLow)
      (frame body body.frame.locals debitTail []) := by
    simp only [nonnegativeTest, comparison]
    exact steps (count := 3) rfl
  exact (computes_sign wasm guestHost limits checked state ptr amountHigh amountLow rest saved capacity).trans finishes

private def loadedLocals (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word) :
    Array SorobanLean.Wasm.Value :=
  #[.i32 ptr, .i64 amountLow, .i64 amountHigh, .i64 cashHigh, .i64 cashLow]

private theorem loads_reserves (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (readLo : Memory.loadU 64 8 memory.bytes ptr 96 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes ptr 104 = .ok cashHigh) :
    let body := debitFrame state ptr amountHigh amountLow rest saved
    VM.Advances (VM.step wasm guestHost limits) (frame body body.frame.locals debitTail [])
      (frame body (loadedLocals ptr cashHigh cashLow amountHigh amountLow) (.call reservesIndex :: arithmeticTail)
        [.i64 amountHigh, .i64 amountLow, .i64 cashHigh, .i64 cashLow]) := by
  intro body
  let step := VM.step wasm guestHost limits
  let orig := body.frame.locals
  let withLow : Array SorobanLean.Wasm.Value := #[.i32 ptr, .i64 amountLow, .i64 amountHigh, .i64 0, .i64 cashLow]
  have low : step (frame body orig (readLow :: afterLow) [.i32 ptr]) =
      .next (frame body orig afterLow [.i64 cashLow]) :=
    ReceiptSubtraction.step_load_i64 _ _ _ (frame body orig [] []) memory ptr 96 cashLow [] afterLow visible readLo
  have high : step (frame body withLow (readHigh :: afterHigh) [.i32 ptr, .i64 cashLow]) =
      .next (frame body withLow afterHigh [.i64 cashHigh, .i64 cashLow]) :=
    ReceiptSubtraction.step_load_i64 _ _ _ (frame body withLow [] []) memory ptr 104 cashHigh
      [.i64 cashLow] afterHigh visible readHi
  exact .next rfl (.next low (.next rfl (.next rfl (.next high
    (.next rfl (.next rfl (.next rfl .refl)))))))

private def reserveCallFrame (state : VM.State σ) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  frame state state.frame.locals (.call reservesIndex :: rest)
    (.i64 amountHigh :: .i64 amountLow :: .i64 cashHigh :: .i64 cashLow :: saved)

private def reserveFrame (state : VM.State σ) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  {state with
    frame := {
      result := none
      locals := #[.i64 cashLow, .i64 cashHigh, .i64 amountLow, .i64 amountHigh]
      code := reservesBody}
    callers := {state.frame with code := rest, stack := saved} :: state.callers}

private def reserveTest (state : VM.State σ) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  let inner := reserveFrame state cashHigh cashLow amountHigh amountLow rest saved
  frame inner inner.frame.locals [.ite none rejectReserves []]
    [.i32 ((BitVec.ofBool (decide ((cashHigh ++ cashLow).toInt < (amountHigh ++ amountLow).toInt))).setWidth 32)]

private theorem computes_reserve_test (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : helpersChecked wasm = true) (state : VM.State σ)
    (cashHigh cashLow amountHigh amountLow : Word) (rest : List Instr)
    (saved : List SorobanLean.Wasm.Value) (capacity : 4 ≤ limits.locals) :
    VM.Advances (VM.step wasm guestHost limits)
      (reserveCallFrame state cashHigh cashLow amountHigh amountLow rest saved)
      (reserveTest state cashHigh cashLow amountHigh amountLow rest saved) := by
  let step := VM.step wasm guestHost limits
  let before := reserveCallFrame state cashHigh cashLow amountHigh amountLow rest saved
  let inner := reserveFrame state cashHigh cashLow amountHigh amountLow rest saved
  obtain ⟨fn, defined, signature, found, locals, code⟩ :=
    checked_definition (Bool.and_eq_true_iff.mp checked).2
  have enters : step before = .next inner := by
    have call := VM.call_defined_step wasm guestHost limits before rest reservesIndex reservesType
      fn defined found signature
    simpa [step, before, inner, reserveCallFrame, reserveFrame, ReceiptSubtraction.frame, reservesType, locals,
      code, Nat.not_lt.mpr capacity, SorobanLean.Wasm.Value.type] using call
  let unsigned := Integer.evalRel .geU cashLow amountLow
  let signed := Integer.evalRel .geS cashHigh amountHigh
  let equal := Integer.evalRel .eq cashHigh amountHigh
  let decision := frame inner inner.frame.locals reservesDecision [.i32 equal, .i32 signed, .i32 unsigned]
  have compared : VM.Advances step inner decision := steps (count := 9) rfl
  have amountBound : amountLow.toNat < 2^64 := amountLow.isLt
  have cashBound : cashLow.toNat < 2^64 := cashLow.isLt
  have exactTest : VM.Advances step decision (reserveTest state cashHigh cashLow amountHigh amountLow rest saved) := by
    by_cases same : cashHigh = amountHigh
    · have lowOrder : cashLow.toNat < amountLow.toNat ↔
          (cashHigh ++ cashLow).toInt < (amountHigh ++ amountLow).toInt := by
        rw [BitVec.toInt_append, BitVec.toInt_append, same]
        change cashLow.toNat < amountLow.toNat ↔
          (2^64 : Int) * amountHigh.toInt + cashLow.toNat < (2^64 : Int) * amountHigh.toInt + amountLow.toNat
        omega
      have e : equal = 1 := by simp [equal, Integer.evalRel, same]
      have cmp : amountLow.ule cashLow = decide (amountLow.toNat ≤ cashLow.toNat) := rfl
      simp only [decision, e, unsigned, Integer.evalRel, cmp, reserveTest, ← decide_eq_decide.mpr lowOrder]
      by_cases sufficient : amountLow.toNat ≤ cashLow.toNat
      · have rejected : ¬ cashLow.toNat < amountLow.toNat := by omega
        simp only [decide_eq_true sufficient, decide_eq_false rejected]
        exact steps (count := 2) rfl
      · have rejected : cashLow.toNat < amountLow.toNat := by omega
        simp only [decide_eq_false sufficient, decide_eq_true rejected]
        exact steps (count := 2) rfl
    · have different : cashHigh.toInt ≠ amountHigh.toInt := BitVec.toInt_ne.mpr same
      have highOrder : cashHigh.toInt < amountHigh.toInt ↔
          (cashHigh ++ cashLow).toInt < (amountHigh ++ amountLow).toInt := by
        rw [BitVec.toInt_append, BitVec.toInt_append]
        change cashHigh.toInt < amountHigh.toInt ↔
          (2^64 : Int) * cashHigh.toInt + cashLow.toNat < (2^64 : Int) * amountHigh.toInt + amountLow.toNat
        omega
      have less : (cashHigh == amountHigh) = false := beq_eq_false_iff_ne.mpr same
      have e : equal = 0 := by unfold equal; simp only [Integer.evalRel, less]; rfl
      have cmp : amountHigh.sle cashHigh = decide (amountHigh.toInt ≤ cashHigh.toInt) := rfl
      simp only [decision, e, signed, Integer.evalRel, cmp, reserveTest, ← decide_eq_decide.mpr highOrder]
      by_cases sufficient : amountHigh.toInt ≤ cashHigh.toInt
      · have rejected : ¬ cashHigh.toInt < amountHigh.toInt := by omega
        simp only [decide_eq_true sufficient, decide_eq_false rejected]
        exact steps (count := 2) rfl
      · have rejected : cashHigh.toInt < amountHigh.toInt := by omega
        simp only [decide_eq_false sufficient, decide_eq_true rejected]
        exact steps (count := 2) rfl
  exact .next enters (compared.trans exactTest)

private theorem reserves_pass (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : helpersChecked wasm = true) (state : VM.State σ)
    (cashHigh cashLow amountHigh amountLow : Word) (capacity : 5 ≤ limits.locals)
    (sufficient : (amountHigh ++ amountLow).toInt ≤ (cashHigh ++ cashLow).toInt) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state state.frame.locals (.call reservesIndex :: arithmeticTail)
        [.i64 amountHigh, .i64 amountLow, .i64 cashHigh, .i64 cashLow])
      (frame state state.frame.locals arithmeticTail []) := by
  have hasReserves : ¬ (cashHigh ++ cashLow).toInt < (amountHigh ++ amountLow).toInt :=
    Int.not_lt.mpr sufficient
  have returns : VM.Advances (VM.step wasm guestHost limits)
      (reserveTest state cashHigh cashLow amountHigh amountLow arithmeticTail [])
      (frame state state.frame.locals arithmeticTail []) := by
    simp only [reserveTest, decide_eq_false hasReserves]
    exact steps (count := 3) rfl
  exact (computes_reserve_test wasm guestHost limits checked state cashHigh cashLow amountHigh amountLow
    arithmeticTail [] (by omega)).trans returns

/-- From a checked f53 call, a negative net amount traps with error 14 before
the loaded debit reads either cash word or changes ledger or instance state. -/
theorem loaded_pool_debit_rejects_negative {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : helpersChecked artifact.core = true)
    (wrapper : ContractError.failWrapperChecked poolError artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (ptr : BitVec 32) (high low : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 5 ≤ limits.locals)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (diagnostic : BitVec 32) (read : Memory.loadU 32 1 memory.bytes 16880 0 = .ok diagnostic)
    (negative : (high ++ low).toInt < 0) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ steps final, VM.Terminates (VM.step artifact.core guestHost limits)
        (beforeDebit state ptr high low rest saved) steps (.error (.hostError 0 14)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  let body := debitFrame state ptr high low rest saved
  let test := nonnegativeTest body high low
  let failed := {test with frame := {test.frame with
    code := rejectNegative
    stack := []
    labels := [⟨.block, none, [], []⟩]}}
  have sign : Integer.evalRel .ltS high 0 = 1 := by
    rw [debit_sign_is_exact, decide_eq_true negative]
    rfl
  have enters : step test = .next failed := by
    simp only [test, failed, nonnegativeTest, sign]
    rfl
  obtain ⟨final, stopped, sameHost, sameInstance⟩ := ContractError.loaded_contract_error_traps
    artifact poolError wrapper ctx nested limits failed 16880 14 memory diagnostic rfl rfl visible read (by omega)
  have guardTrace : VM.Advances step (beforeDebit state ptr high low rest saved) test :=
    .next (enters_debit artifact.core guestHost limits checked state ptr high low rest saved capacity)
      (computes_sign artifact.core guestHost limits checked state ptr high low rest saved capacity)
  obtain ⟨fuel, trace⟩ := guardTrace.thenTerminates (.next enters stopped)
  exact ⟨fuel, final, trace, sameHost, sameInstance⟩

/-- The exact f55 ABI rejects signed net amounts larger than the signed cash
operand with error 112. The check does not write guest memory or Host state. -/
theorem loaded_pool_reserves_rejects {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : helpersChecked artifact.core = true)
    (wrapper : ContractError.failWrapperChecked poolError artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 4 ≤ limits.locals)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (diagnostic : BitVec 32) (read : Memory.loadU 32 1 memory.bytes 16922 0 = .ok diagnostic)
    (insufficient : (cashHigh ++ cashLow).toInt < (amountHigh ++ amountLow).toInt) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ steps final, VM.Terminates (VM.step artifact.core guestHost limits)
        (reserveCallFrame state cashHigh cashLow amountHigh amountLow rest saved)
        steps (.error (.hostError 0 112)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  let test := reserveTest state cashHigh cashLow amountHigh amountLow rest saved
  let failed := {test with frame := {test.frame with
    code := rejectReserves
    stack := []
    labels := [⟨.block, none, [], []⟩]}}
  have enters : step test = .next failed := by
    simp only [test, failed, reserveTest, decide_eq_true insufficient]
    rfl
  obtain ⟨final, stopped, sameHost, sameInstance⟩ := ContractError.loaded_contract_error_traps
    artifact poolError wrapper ctx nested limits failed 16922 112 memory diagnostic rfl rfl visible read (by omega)
  obtain ⟨fuel, trace⟩ := (computes_reserve_test artifact.core guestHost limits checked state cashHigh cashLow
    amountHigh amountLow rest saved capacity).thenTerminates (.next enters stopped)
  exact ⟨fuel, final, trace, sameHost, sameInstance⟩

private theorem debit_reaches_reserve_check (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : helpersChecked wasm = true) (state : VM.State σ)
    (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 5 ≤ limits.locals)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (readLo : Memory.loadU 64 8 memory.bytes ptr 96 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes ptr 104 = .ok cashHigh)
    (nonnegative : 0 ≤ (amountHigh ++ amountLow).toInt) :
    let body := debitFrame state ptr amountHigh amountLow rest saved
    let loaded := frame body (loadedLocals ptr cashHigh cashLow amountHigh amountLow) [] []
    VM.Advances (VM.step wasm guestHost limits)
      (beforeDebit state ptr amountHigh amountLow rest saved)
      (reserveCallFrame loaded cashHigh cashLow amountHigh amountLow arithmeticTail []) := by
  intro body loaded
  exact .next (enters_debit wasm guestHost limits checked state ptr amountHigh amountLow rest saved capacity)
    ((nonnegative_passes wasm guestHost limits checked state ptr amountHigh amountLow rest saved capacity
      nonnegative).trans (loads_reserves wasm guestHost limits state ptr cashHigh cashLow amountHigh
        amountLow rest saved memory visible readLo readHi))

/-- A nonnegative f53 debit above the available signed cash reaches the
exact f55 error before arithmetic, writes or return to its caller. -/
theorem loaded_pool_debit_rejects_insufficient_reserves {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : helpersChecked artifact.core = true)
    (wrapper : ContractError.failWrapperChecked poolError artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 5 ≤ limits.locals)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (readLo : Memory.loadU 64 8 memory.bytes ptr 96 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes ptr 104 = .ok cashHigh)
    (diagnostic : BitVec 32) (read : Memory.loadU 32 1 memory.bytes 16922 0 = .ok diagnostic)
    (nonnegative : 0 ≤ (amountHigh ++ amountLow).toInt)
    (insufficient : (cashHigh ++ cashLow).toInt < (amountHigh ++ amountLow).toInt) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ steps final, VM.Terminates (VM.step artifact.core guestHost limits)
        (beforeDebit state ptr amountHigh amountLow rest saved) steps (.error (.hostError 0 112)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  intro guestHost
  let body := debitFrame state ptr amountHigh amountLow rest saved
  let loaded := frame body (loadedLocals ptr cashHigh cashLow amountHigh amountLow) [] []
  obtain ⟨_, final, fails, sameHost, sameInstance⟩ :=
    loaded_pool_reserves_rejects artifact checked wrapper ctx nested limits loaded cashHigh cashLow
      amountHigh amountLow arithmeticTail [] (by omega) memory visible diagnostic read insufficient
  obtain ⟨fuel, trace⟩ := (debit_reaches_reserve_check artifact.core guestHost limits checked state ptr
    cashHigh cashLow amountHigh amountLow rest saved capacity memory visible readLo readHi nonnegative).thenTerminates fails
  exact ⟨fuel, final, trace, sameHost, sameInstance⟩

private def computedLocals (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word) :
    Array SorobanLean.Wasm.Value :=
  #[.i32 ptr, .i64 amountLow, .i64 (ReceiptSubtraction.highWord cashHigh cashLow amountHigh amountLow),
    .i64 cashHigh, .i64 cashLow]

private def signMask (cashHigh cashLow amountHigh amountLow : Word) : Word :=
  (amountHigh ^^^ cashHigh) &&&
    (cashHigh ^^^ ReceiptSubtraction.highWord cashHigh cashLow amountHigh amountLow)

private theorem fit_sub (cash amount : BitVec 128)
    (nonnegative : 0 ≤ amount.toInt) (sufficient : amount.toInt ≤ cash.toInt) :
    cash.ssubOverflow amount = false := by
  have upper := BitVec.toInt_lt (x := cash)
  have lower := BitVec.le_toInt (x := cash)
  simp only [BitVec.ssubOverflow, Bool.or_eq_false_iff, decide_eq_false_iff_not]
  change (¬ (2^127 : Int) ≤ cash.toInt - amount.toInt) ∧ (¬ cash.toInt - amount.toInt < -(2^127 : Int))
  omega

private theorem stores_fit (memory : Memory.LinearMemory) (ptr : BitVec 32) (lo hi : Word)
    (bounds : ptr.toNat + 112 ≤ memory.size) :
    ∃ middle written, Memory.store memory ptr 96 8 lo = .ok middle ∧
      Memory.store middle ptr 104 8 hi = .ok written := by
  have lowFit : Memory.effectiveAddress ptr 96 + 8 ≤ memory.size := by
    simp [Memory.effectiveAddress]
    omega
  let middle := Memory.writeBytes memory (Memory.effectiveAddress ptr 96) (Memory.disassembleLE lo.toNat 8)
  have low : Memory.store memory ptr 96 8 lo = .ok middle := by rw [Memory.store, ite_eq_left lowFit]
  have highFit : Memory.effectiveAddress ptr 104 + 8 ≤ middle.size := by
    have size := (Memory.store_spec low).1
    simp [Memory.effectiveAddress]
    omega
  let written := Memory.writeBytes middle (Memory.effectiveAddress ptr 104) (Memory.disassembleLE hi.toNat 8)
  exact ⟨middle, written, low, by rw [Memory.store, ite_eq_left highFit]⟩

set_option maxHeartbeats 1400000 in
/-- Execute the pinned f53 debit, including its nonnegative, reserve, and
signed-subtraction guards. Sufficient reserves and a nonnegative amount imply
the subtraction is representable. Only the two cash words change. -/
theorem loaded_pool_debits_exact_cash {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : helpersChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 5 ≤ limits.locals)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (bounds : ptr.toNat + 112 ≤ memory.bytes.size)
    (readLo : Memory.loadU 64 8 memory.bytes ptr 96 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes ptr 104 = .ok cashHigh)
    (nonnegative : 0 ≤ (amountHigh ++ amountLow).toInt)
    (sufficient : (amountHigh ++ amountLow).toInt ≤ (cashHigh ++ cashLow).toInt) :
    let total := (cashHigh ++ cashLow) - (amountHigh ++ amountLow)
    ∃ written,
      VM.Advances (VM.step artifact.core guestHost limits) (beforeDebit state ptr amountHigh amountLow rest saved)
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          state.frame.locals rest saved) ∧
      Memory.loadU 64 8 written ptr 96 = .ok (total.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written ptr 104 = .ok (total.extractLsb' 64 64) ∧
      total.toInt = (cashHigh ++ cashLow).toInt - (amountHigh ++ amountLow).toInt ∧
      written.size = memory.bytes.size ∧
      ∀ index, index < ptr.toNat + 96 ∨ ptr.toNat + 112 ≤ index → written[index]? = memory.bytes[index]? := by
  intro total
  let step := VM.step artifact.core guestHost limits
  let body := debitFrame state ptr amountHigh amountLow rest saved
  let loaded := loadedLocals ptr cashHigh cashLow amountHigh amountLow
  let locals := computedLocals ptr cashHigh cashLow amountHigh amountLow
  let beforeTest := frame body locals overflowTest
    [.i32 (Integer.evalRel .ltS (signMask cashHigh cashLow amountHigh amountLow) 0)]
  have reachesArithmetic : VM.Advances step (beforeDebit state ptr amountHigh amountLow rest saved)
      (frame body loaded arithmeticTail []) :=
    (debit_reaches_reserve_check artifact.core guestHost limits checked state ptr cashHigh cashLow amountHigh
      amountLow rest saved capacity memory visible readLo readHi nonnegative).trans
        (reserves_pass artifact.core guestHost limits checked (frame body loaded [] [])
          cashHigh cashLow amountHigh amountLow capacity sufficient)
  have reachesOverflow : VM.Advances step (frame body loaded arithmeticTail []) beforeTest :=
    steps (count := 17) rfl
  have exactFormula := ReceiptSubtraction.subtraction_matches_i128 cashHigh cashLow amountHigh amountLow
  have fits := fit_sub (cashHigh ++ cashLow) (amountHigh ++ amountLow) nonnegative sufficient
  have guardIsZero : Integer.evalRel .ltS (signMask cashHigh cashLow amountHigh amountLow) 0 = 0 := by
    have compare : Integer.evalRel .ltS (signMask cashHigh cashLow amountHigh amountLow) 0 =
        (BitVec.ofBool ((cashHigh ++ cashLow).ssubOverflow (amountHigh ++ amountLow))).setWidth 32 :=
      exactFormula.2
    rw [compare, fits]
    rfl
  have passed : VM.Advances step beforeTest (frame body locals writes []) := by
    simp only [beforeTest, guardIsZero]
    exact steps (count := 2) rfl
  let lo := cashLow - amountLow
  let hi := ReceiptSubtraction.highWord cashHigh cashLow amountHigh amountLow
  obtain ⟨mid, written, lowStore, highStore⟩ := stores_fit memory.bytes ptr lo hi bounds
  let afterLowBytes := {memory with bytes := mid}
  let afterBoth := {memory with bytes := written}
  let afterLow := {body with inst := {body.inst with memory := some afterLowBytes}}
  let afterStore := {body with inst := {body.inst with memory := some afterBoth}}
  let highInstructions : List Instr := [.localGet 0, .localGet 2, writeHigh]
  have low : step (frame body locals (writeLow :: highInstructions) [.i64 lo, .i32 ptr]) =
      .next (frame afterLow locals highInstructions []) :=
    ReceiptSubtraction.step_store_i64 _ _ _ (frame body locals [] []) memory ptr 96 lo mid
      highInstructions visible lowStore
  have high : step (frame afterLow locals [writeHigh] [.i64 hi, .i32 ptr]) =
      .next (frame afterStore locals [] []) :=
    ReceiptSubtraction.step_store_i64 _ _ _ (frame afterLow locals [] []) afterLowBytes ptr 104 hi written [] rfl highStore
  have writesAdvance : VM.Advances step (frame body locals writes []) (frame afterStore locals [] []) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next low (.next rfl (.next rfl (.next high .refl)))))))
  have returns : VM.Advances step (frame afterStore locals [] [])
      (frame {state with inst := {state.inst with memory := some afterBoth}} state.frame.locals rest saved) :=
    .next rfl .refl
  have subResult : hi ++ lo = total := exactFormula.1
  have lowWord : total.extractLsb' 0 64 = lo := by rw [← subResult, BitVec.extractLsb'_append_eq_right]
  have upperWord : total.extractLsb' 64 64 = hi := by rw [← subResult, BitVec.extractLsb'_append_eq_left]
  obtain ⟨midSize, _, lowUnchanged⟩ := Memory.store_spec lowStore
  obtain ⟨writtenSize, _, highUnchanged⟩ := Memory.store_spec highStore
  have highFit : Memory.effectiveAddress ptr 104 + 8 ≤ mid.size := by
    simp [Memory.effectiveAddress]
    omega
  have lowFit : Memory.effectiveAddress ptr 96 + 8 ≤ memory.bytes.size := by
    simp [Memory.effectiveAddress]
    omega
  have lowRead : Memory.loadU 64 8 written ptr 96 = .ok lo := by
    rw [ReceiptSubtraction.load_of_equal_bytes mid written ptr 96 (by omega) (by omega)]
    · exact ReceiptSubtraction.load_matches_store ptr 96 lo lowFit lowStore
    · intro index inside
      apply highUnchanged
      simp [Memory.effectiveAddress]
      omega
  have highRead := ReceiptSubtraction.load_matches_store ptr 104 hi highFit highStore
  exact ⟨written, reachesArithmetic.trans (reachesOverflow.trans (passed.trans (writesAdvance.trans returns))),
    lowWord.symm ▸ lowRead, upperWord.symm ▸ highRead, BitVec.toInt_sub_of_not_ssubOverflow (by simp [fits]),
    writtenSize.trans midSize, fun index outside => by
      rw [highUnchanged index (by simp [Memory.effectiveAddress]; omega),
        lowUnchanged index (by simp [Memory.effectiveAddress]; omega)]⟩

private def debitOperands : List Instr :=
  [.localGet 3, .const (.i32 592), .numeric (.bin .i32 .add), .localTee 4, .localGet 13, .localGet 1]

private def commitOperands : List Instr :=
  [.localGet 3, .const (.i32 (-64)), .numeric (.bin .i32 .sub), .localGet 4]

private def debitAndCommit : List Instr :=
  debitOperands ++ .call debitIndex :: commitOperands ++ [.call 51]

private def settledBlock (wasm : Module) : Option (List Instr) := do
  let exported ← wasm.exports.find? fun item => item.name = "withdraw" && item.kind = .func
  guard (exported.index = 168 ∧ wasm.imports.size ≤ 168)
  let fn ← wasm.functions[168 - wasm.imports.size]?
  let .block _ main ← fn.body[5]? | none
  let .loop _ marketLoop ← main[66]? | none
  let .block none market :: _ := marketLoop | none
  let .ite _ active _ ← market[3]? | none
  let .block _ prepare ← active[11]? | none
  let .ite _ requested _ ← prepare[126]? | none
  let .block _ resolve ← requested[26]? | none
  let .block _ settled ← resolve[0]? | none
  return settled

/-- The released f168 market continuation begins the debit after the solvency
guard returns. The next call below the debit is the cache commit. -/
def withdrawDebitSite (wasm : Module) : Option (List Instr) := do
  let settled ← settledBlock wasm
  let .call 94 ← settled[45]? | none
  return settled.drop 46

def siteChecked (wasm : Module) : Bool :=
  (withdrawDebitSite wasm).any (ReceiptSubtraction.checksPrefix debitAndCommit)

private theorem checked_site {wasm : Module} {code : List Instr}
    (checked : siteChecked wasm = true) (located : withdrawDebitSite wasm = some code) :
    ∃ rest, code = debitOperands ++ .call debitIndex :: commitOperands ++ .call 51 :: rest := by
  have matched : ReceiptSubtraction.checksPrefix debitAndCommit code = true := by
    simpa [siteChecked, located] using checked
  obtain ⟨rest, shape⟩ := ReceiptSubtraction.checked_has_prefix matched
  exact ⟨rest, by rw [shape]; rfl⟩

private theorem get_local (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : SorobanLean.Wasm.Value) (rest : List Instr)
    (stack : List SorobanLean.Wasm.Value) (stored : state.frame.locals[index]? = some value) :
    VM.step wasm guestHost limits (frame state state.frame.locals (.localGet index :: rest) stack) =
      .next (frame state state.frame.locals rest (value :: stack)) := by
  have next := VM.local_get_step wasm guestHost limits (frame state state.frame.locals [] stack) rest index
  simpa only [ReceiptSubtraction.frame, stored] using next

private def readMarketCashLow : Instr := .memory (.load .i64 8 false 3 688)
private def readMarketCashHigh : Instr := .memory (.load .i64 8 false 3 696)

private def reserveOperands : List Instr :=
  [.localGet 3, readMarketCashLow, .localGet 3, readMarketCashHigh, .localGet 13, .localGet 1]

/-- The first reserve check in the f168 settlement block. It precedes
utilization, solvency, the cash debit and the cache commit. -/
def withdrawReserveSite (wasm : Module) : Option (List Instr) := do
  let settled ← settledBlock wasm
  let .ite none _ _ ← settled[10]? | none
  return settled.drop 11

def reserveSiteChecked (wasm : Module) : Bool :=
  (withdrawReserveSite wasm).any (ReceiptSubtraction.checksPrefix (reserveOperands ++ [.call reservesIndex]))

set_option maxHeartbeats 1100000 in
/-- An insufficient signed cash reserve at the actual f168 first reserve
check traps with Pool error 112 before the later risk checks, debit or
commit. Any already completed effects remain arguments of this local trace. -/
theorem loaded_withdraw_rejects_insufficient_reserves_before_debit {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : helpersChecked artifact.core = true)
    (site : reserveSiteChecked artifact.core = true)
    (wrapper : ContractError.failWrapperChecked poolError artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base : BitVec 32) (cashHigh cashLow netHigh netLow : Word)
    (memory : MemoryState) (located : withdrawReserveSite artifact.core = some state.frame.code)
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (lowLocal : state.frame.locals[13]? = some (.i64 netLow))
    (highLocal : state.frame.locals[1]? = some (.i64 netHigh))
    (visible : state.inst.memory = some memory)
    (readLo : Memory.loadU 64 8 memory.bytes base 688 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes base 696 = .ok cashHigh)
    (diagnostic : BitVec 32) (read : Memory.loadU 32 1 memory.bytes 16922 0 = .ok diagnostic)
    (capacity : 4 ≤ limits.locals)
    (insufficient : (cashHigh ++ cashLow).toInt < (netHigh ++ netLow).toInt) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ steps final,
      VM.Terminates (VM.step artifact.core guestHost limits) state steps (.error (.hostError 0 112)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  have matched : ReceiptSubtraction.checksPrefix (reserveOperands ++ [.call reservesIndex]) state.frame.code = true := by
    simpa [reserveSiteChecked, located] using site
  obtain ⟨rest, shape⟩ := ReceiptSubtraction.checked_has_prefix matched
  let stack := state.frame.stack
  let tail := .call reservesIndex :: rest
  let pushAmounts := .localGet 13 :: .localGet 1 :: tail
  let getHighCash := .localGet 3 :: readMarketCashHigh :: pushAmounts
  have code : reserveOperands ++ tail = state.frame.code := by
    rw [shape]
    rfl
  have initial : frame state state.frame.locals (reserveOperands ++ tail) stack = state := by
    simp only [ReceiptSubtraction.frame, stack, code]
  have getBase := get_local artifact.core guestHost limits state 3 (.i32 base)
    (readMarketCashLow :: getHighCash) stack baseLocal
  have loadLow := ReceiptSubtraction.step_load_i64 artifact.core guestHost limits state memory base 688 cashLow
    stack getHighCash visible readLo
  have getAgain := get_local artifact.core guestHost limits state 3 (.i32 base)
    (readMarketCashHigh :: pushAmounts) (.i64 cashLow :: stack) baseLocal
  have loadHigh := ReceiptSubtraction.step_load_i64 artifact.core guestHost limits state memory base 696 cashHigh
    (.i64 cashLow :: stack) pushAmounts visible readHi
  have getLow := get_local artifact.core guestHost limits state 13 (.i64 netLow)
    (.localGet 1 :: tail) (.i64 cashHigh :: .i64 cashLow :: stack) lowLocal
  have getHigh := get_local artifact.core guestHost limits state 1 (.i64 netHigh) tail
    (.i64 netLow :: .i64 cashHigh :: .i64 cashLow :: stack) highLocal
  have guardTrace : VM.Advances step (frame state state.frame.locals (reserveOperands ++ tail) stack)
      (reserveCallFrame state cashHigh cashLow netHigh netLow rest stack) :=
    .next getBase (.next loadLow (.next getAgain (.next loadHigh (.next getLow (.next getHigh .refl)))))
  rw [initial] at guardTrace
  obtain ⟨_, final, fails, sameHost, sameInstance⟩ :=
    loaded_pool_reserves_rejects artifact checked wrapper ctx nested limits state cashHigh cashLow
      netHigh netLow rest stack capacity memory visible diagnostic read insufficient
  obtain ⟨fuel, trace⟩ := guardTrace.thenTerminates fails
  exact ⟨fuel, final, trace, sameHost, sameInstance⟩

set_option maxHeartbeats 1800000 in
/-- From the exact f168 post-solvency continuation, the loaded Wasm subtracts
its live net withdrawal amount from cache cash and reaches f51 with the cache
and snapshot pointers. Host state, labels, caller frames, globals, and every
byte outside cash are preserved up to this call. -/
theorem loaded_withdraw_debits_cash_before_cache_commit {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (checked : helpersChecked artifact.core = true) (site : siteChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base oldCache : BitVec 32)
    (cashHigh cashLow netHigh netLow : Word) (memory : MemoryState)
    (located : withdrawDebitSite artifact.core = some state.frame.code)
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (oldLocal : state.frame.locals[4]? = some (.i32 oldCache))
    (lowLocal : state.frame.locals[13]? = some (.i64 netLow))
    (highLocal : state.frame.locals[1]? = some (.i64 netHigh))
    (visible : state.inst.memory = some memory)
    (bounds : (base + 592).toNat + 112 ≤ memory.bytes.size)
    (readLo : Memory.loadU 64 8 memory.bytes (base + 592) 96 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes (base + 592) 104 = .ok cashHigh)
    (capacity : 5 ≤ limits.locals)
    (nonnegative : 0 ≤ (netHigh ++ netLow).toInt)
    (sufficient : (netHigh ++ netLow).toInt ≤ (cashHigh ++ cashLow).toInt) :
    let cache := base + 592
    let snapshot := base - (-64 : BitVec 32)
    let amount := (cashHigh ++ cashLow) - (netHigh ++ netLow)
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ rest written, withdrawDebitSite artifact.core =
        some (debitOperands ++ .call debitIndex :: commitOperands ++ .call 51 :: rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits) state
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          (state.frame.locals.setIfInBounds 4 (.i32 cache)) (.call 51 :: rest)
          (.i32 cache :: .i32 snapshot :: state.frame.stack)) ∧
      Memory.loadU 64 8 written cache 96 = .ok (amount.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written cache 104 = .ok (amount.extractLsb' 64 64) ∧
      amount.toInt = (cashHigh ++ cashLow).toInt - (netHigh ++ netLow).toInt ∧
      written.size = memory.bytes.size ∧
      ∀ index, index < cache.toNat + 96 ∨ cache.toNat + 112 ≤ index →
        written[index]? = memory.bytes[index]? := by
  intro cache snapshot amount guestHost
  let step := VM.step artifact.core guestHost limits
  obtain ⟨rest, code⟩ := checked_site site located
  let commit := .call 51 :: rest
  let commitTail := commitOperands ++ commit
  let tail := .call debitIndex :: commitTail
  let stack := state.frame.stack
  let adjusted := frame state (state.frame.locals.setIfInBounds 4 (.i32 cache)) [] stack
  let beforeTee := .localTee 4 :: .localGet 13 :: .localGet 1 :: tail
  let afterTee := .localGet 13 :: .localGet 1 :: tail
  have initialCode : debitOperands ++ tail = state.frame.code := by
    rw [code]
    rfl
  have initial : frame state state.frame.locals (debitOperands ++ tail) stack = state := by
    simp only [ReceiptSubtraction.frame, stack, initialCode]
  have baseStep := get_local artifact.core guestHost limits state 3 (.i32 base)
    (.const (.i32 592) :: .numeric (.bin .i32 .add) :: beforeTee) stack baseLocal
  have teeStep : step (frame state state.frame.locals beforeTee (.i32 cache :: stack)) =
      .next (frame adjusted adjusted.frame.locals afterTee (.i32 cache :: stack)) := by
    have next := VM.local_write_step artifact.core guestHost limits
      (frame state state.frame.locals [] (.i32 cache :: stack)) afterTee 4 true
    simpa [step, beforeTee, afterTee, adjusted, ReceiptSubtraction.frame, oldLocal, SorobanLean.Wasm.Value.type] using next
  have retainedLow : adjusted.frame.locals[13]? = some (.i64 netLow) := by
    simpa only [adjusted, ReceiptSubtraction.frame, Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 13)] using lowLocal
  have retainedHigh : adjusted.frame.locals[1]? = some (.i64 netHigh) := by
    simpa only [adjusted, ReceiptSubtraction.frame, Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 1)] using highLocal
  have getLow := get_local artifact.core guestHost limits adjusted 13 (.i64 netLow)
    (.localGet 1 :: tail) (.i32 cache :: stack) retainedLow
  have getHigh := get_local artifact.core guestHost limits adjusted 1 (.i64 netHigh)
    tail (.i64 netLow :: .i32 cache :: stack) retainedHigh
  have reachesDebit : VM.Advances step (frame state state.frame.locals (debitOperands ++ tail) stack)
      (beforeDebit adjusted cache netHigh netLow commitTail stack) :=
    .next baseStep (.next rfl (.next rfl (.next teeStep (.next getLow (.next getHigh .refl)))))
  obtain ⟨written, debit, low, high, exactCash, size, untouched⟩ :=
    loaded_pool_debits_exact_cash artifact checked guestHost limits adjusted cache cashHigh cashLow netHigh netLow
      commitTail stack capacity memory visible bounds readLo readHi nonnegative sufficient
  let debited := {adjusted with inst := {adjusted.inst with memory := some {memory with bytes := written}}}
  have retainedBase : debited.frame.locals[3]? = some (.i32 base) := by
    simpa only [debited, adjusted, ReceiptSubtraction.frame, Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 3)] using baseLocal
  have cacheLocal : debited.frame.locals[4]? = some (.i32 cache) := by
    have inBounds : 4 < state.frame.locals.size := (Array.getElem?_eq_some_iff.mp oldLocal).1
    simp only [debited, adjusted, ReceiptSubtraction.frame, Array.getElem?_setIfInBounds_self_of_lt inBounds]
  have getBase := get_local artifact.core guestHost limits debited 3 (.i32 base)
    (.const (.i32 (-64)) :: .numeric (.bin .i32 .sub) :: .localGet 4 :: commit) stack retainedBase
  have getCache := get_local artifact.core guestHost limits debited 4 (.i32 cache)
    commit (.i32 snapshot :: stack) cacheLocal
  have reachesCommit : VM.Advances step (frame debited debited.frame.locals commitTail stack)
      (frame debited debited.frame.locals commit (.i32 cache :: .i32 snapshot :: stack)) :=
    .next getBase (.next rfl (.next rfl (.next getCache .refl)))
  rw [initial] at reachesDebit
  exact ⟨rest, written, located.trans (congrArg some code), reachesDebit.trans (debit.trans reachesCommit),
    low, high, exactCash, size, untouched⟩

def checkRelease (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  unless LinkedLedger.codeHash bytes =
      0x808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928 do
    throw (IO.userError "withdraw debit release artifact hash mismatch")
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless artifact.interfaceVersion.protocol == 28 && helpersChecked artifact.core && siteChecked artifact.core &&
      reserveSiteChecked artifact.core && ContractError.failWrapperChecked poolError artifact.core do
    throw (IO.userError "released Pool withdraw debit or cache-commit handoff differs from the checked shape")
  IO.println "Pool withdraw exact debit, reserve guards and cache-commit handoff match."

end LendingWithdraw.PoolWithdrawDebit

#audit_soroban_theorem LendingWithdraw.PoolWithdrawDebit.loaded_pool_debits_exact_cash
#audit_soroban_theorem LendingWithdraw.PoolWithdrawDebit.loaded_withdraw_debits_cash_before_cache_commit
#audit_soroban_theorem LendingWithdraw.PoolWithdrawDebit.loaded_pool_debit_rejects_negative
#audit_soroban_theorem LendingWithdraw.PoolWithdrawDebit.loaded_pool_reserves_rejects
#audit_soroban_theorem LendingWithdraw.PoolWithdrawDebit.loaded_pool_debit_rejects_insufficient_reserves
#audit_soroban_theorem LendingWithdraw.PoolWithdrawDebit.loaded_withdraw_rejects_insufficient_reserves_before_debit
