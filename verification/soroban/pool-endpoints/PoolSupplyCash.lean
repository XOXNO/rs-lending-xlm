import PoolSupplyShares

namespace LendingVerification.PoolSupplyCash

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PoolSupplyShares (Word carryWord highWord signMask addition_matches_i128)

private abbrev frame := @ReceiptSubtraction.frame
private def cashIndex : Nat := 56
private def nonnegativeIndex : Nat := 54
private def cashType : FuncType := ⟨#[.i32, .i64, .i64], none⟩
private def nonnegativeType : FuncType := ⟨#[.i64, .i64], none⟩
private def poolError : ContractError.Site := ⟨45, 40, 0⟩
private def rejectNegative : List Instr := ContractError.rejectCode poolError 16880 14
private def rejectOverflow : List Instr := ContractError.rejectCode poolError 16880 33
private def readHigh : Instr := .memory (.load .i64 8 false 3 104)
private def readLow : Instr := .memory (.load .i64 8 false 3 96)

private def nonnegativeBody : List Instr :=
  [.localGet 1, .const (.i64 0), .numeric (.rel .i64 .ltS), .ite none rejectNegative []]

private def beforeLow : List Instr :=
  [.localTee 3, .localGet 2, .numeric (.bin .i64 .xor), .const (.i64 (-1)),
   .numeric (.bin .i64 .xor), .localGet 3, .localGet 1, .localGet 0]

private def arithmetic : List Instr :=
  [.localTee 4, .numeric (.bin .i64 .add), .localTee 1, .localGet 4,
   .numeric (.rel .i64 .ltU), .numeric (.extendI32 false), .localGet 2, .localGet 3,
   .numeric (.bin .i64 .add), .numeric (.bin .i64 .add), .localTee 2,
   .numeric (.bin .i64 .xor), .numeric (.bin .i64 .and), .const (.i64 0), .numeric (.rel .i64 .ltS)]

private def writes : List Instr :=
  [.localGet 0, .localGet 1, .memory (.store .i64 8 3 96),
   .localGet 0, .localGet 2, .memory (.store .i64 8 3 104)]

private def arithmeticTail : List Instr := arithmetic ++ .ite none rejectOverflow [] :: writes

private def cashTail : List Instr := .localGet 0 :: readHigh :: beforeLow ++ readLow :: arithmeticTail

private def cashBody : List Instr := .localGet 1 :: .localGet 2 :: .call nonnegativeIndex :: cashTail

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
  definitionChecked wasm cashIndex cashType #[(2, .i64)] cashBody &&
    definitionChecked wasm nonnegativeIndex nonnegativeType #[] nonnegativeBody

private def beforeCall (state : VM.State σ) (ptr : BitVec 32) (amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  frame state state.frame.locals (.call cashIndex :: rest)
    (.i64 amountHigh :: .i64 amountLow :: .i32 ptr :: saved)

private def cashFrame (state : VM.State σ) (ptr : BitVec 32) (amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  {state with
    frame := {result := none, locals := #[.i32 ptr, .i64 amountLow, .i64 amountHigh, .i64 0, .i64 0], code := cashBody}
    callers := {state.frame with code := rest, stack := saved} :: state.callers}

private theorem enters_cash (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : helpersChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (amountHigh amountLow : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 5 ≤ limits.locals) :
    VM.step wasm guestHost limits (beforeCall state ptr amountHigh amountLow rest saved) =
      .next (cashFrame state ptr amountHigh amountLow rest saved) := by
  obtain ⟨fn, defined, signature, found, locals, code⟩ :=
    checked_definition (Bool.and_eq_true_iff.mp checked).1
  have call := VM.call_defined_step wasm guestHost limits (beforeCall state ptr amountHigh amountLow rest saved)
    rest cashIndex cashType fn defined found signature
  have localArray : (#[.i32 ptr, .i64 amountLow, .i64 amountHigh] : Array SorobanLean.Wasm.Value) ++
      Array.replicate 2 (.i64 0#64) = #[.i32 ptr, .i64 amountLow, .i64 amountHigh, .i64 0#64, .i64 0#64] := rfl
  simp [beforeCall, cashFrame, ReceiptSubtraction.frame, cashType, locals, code, Nat.not_lt.mpr capacity,
    SorobanLean.Wasm.Value.type, ValType.zero] at call ⊢
  rw [localArray] at call
  exact call

private theorem first_guard_passes (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : helpersChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (amountHigh amountLow : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 5 ≤ limits.locals) (nonnegative : 0 ≤ (amountHigh ++ amountLow).toInt) :
    let body := cashFrame state ptr amountHigh amountLow rest saved
    VM.Advances (VM.step wasm guestHost limits) body (frame body body.frame.locals cashTail []) := by
  intro body
  let step := VM.step wasm guestHost limits
  let guardArgs := frame body body.frame.locals (.call nonnegativeIndex :: cashTail) [.i64 amountHigh, .i64 amountLow]
  let guardFrame := {body with
    frame := {result := none, locals := #[.i64 amountLow, .i64 amountHigh], code := nonnegativeBody}
    callers := {body.frame with code := cashTail, stack := []} :: body.callers}
  obtain ⟨fn, defined, signature, found, locals, code⟩ :=
    checked_definition (Bool.and_eq_true_iff.mp checked).2
  have room : 2 ≤ limits.locals := by omega
  have enters : step guardArgs = .next guardFrame := by
    have call := VM.call_defined_step wasm guestHost limits guardArgs cashTail nonnegativeIndex nonnegativeType
      fn defined found signature
    simpa [step, guardArgs, guardFrame, ReceiptSubtraction.frame, nonnegativeType, locals, code,
      Nat.not_lt.mpr room, SorobanLean.Wasm.Value.type] using call
  let sign := frame guardFrame guardFrame.frame.locals [.ite none rejectNegative []]
    [.i32 (Integer.evalRel .ltS amountHigh 0)]
  have beforeSign : VM.Advances step guardFrame sign :=
    LendingController.PauseSymbol.steps_advance (count := 3) rfl
  have noSign : amountHigh.msb = false := by
    cases bit : amountHigh.msb with
    | false => rfl
    | true =>
      have negative := BitVec.toInt_neg_of_msb_true (x := amountHigh ++ amountLow)
        (by rw [BitVec.msb_append]; exact bit)
      omega
  have highNonneg : 0 ≤ amountHigh.toInt := BitVec.toInt_nonneg_of_msb_false noSign
  have notLess : amountHigh.slt 0 = false := by
    apply Bool.eq_false_iff.mpr
    intro yes
    exact Int.not_lt.mpr highNonneg (by simpa [BitVec.slt_iff_toInt_lt] using yes)
  have comparison : Integer.evalRel .ltS amountHigh 0 = 0 := by
    simp only [Integer.evalRel, notLess]
    rfl
  have finishes : VM.Advances step sign (frame body body.frame.locals cashTail []) := by
    simp only [sign, comparison]
    exact LendingController.PauseSymbol.steps_advance (count := 3) rfl
  exact .next rfl (.next rfl (.next enters (beforeSign.trans finishes)))

private def checkedLocals (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word) :
    Array SorobanLean.Wasm.Value :=
  #[.i32 ptr, .i64 (cashLow + amountLow), .i64 (highWord cashHigh cashLow amountHigh amountLow),
    .i64 cashHigh, .i64 cashLow]

private theorem reaches_overflow_test (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (readLo : Memory.loadU 64 8 memory.bytes ptr 96 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes ptr 104 = .ok cashHigh) :
    let body := cashFrame state ptr amountHigh amountLow rest saved
    VM.Advances (VM.step wasm guestHost limits) (frame body body.frame.locals cashTail [])
      (frame body (checkedLocals ptr cashHigh cashLow amountHigh amountLow)
        (.ite none rejectOverflow [] :: writes)
        [.i32 (Integer.evalRel .ltS (signMask cashHigh cashLow amountHigh amountLow) 0)]) := by
  intro body
  let step := VM.step wasm guestHost limits
  let originalLocals := body.frame.locals
  let preLowLocals : Array SorobanLean.Wasm.Value :=
    #[.i32 ptr, .i64 amountLow, .i64 amountHigh, .i64 cashHigh, .i64 0]
  let preLowStack : List SorobanLean.Wasm.Value :=
    [.i64 amountLow, .i64 cashHigh, .i64 ((cashHigh ^^^ amountHigh) ^^^ (-1 : Word))]
  have high : step (frame body originalLocals (readHigh :: beforeLow ++ readLow :: arithmeticTail) [.i32 ptr]) =
    .next (frame body originalLocals (beforeLow ++ readLow :: arithmeticTail) [.i64 cashHigh]) :=
    ReceiptSubtraction.step_load_i64 _ _ _ (frame body originalLocals [] []) memory ptr 104 cashHigh []
      (beforeLow ++ readLow :: arithmeticTail) visible readHi
  have middle : VM.Advances step (frame body originalLocals (beforeLow ++ readLow :: arithmeticTail) [.i64 cashHigh])
    (frame body preLowLocals (readLow :: arithmeticTail) (.i32 ptr :: preLowStack)) :=
    LendingController.PauseSymbol.steps_advance (count := 8) rfl
  have low : step (frame body preLowLocals (readLow :: arithmeticTail) (.i32 ptr :: preLowStack)) =
    .next (frame body preLowLocals arithmeticTail (.i64 cashLow :: preLowStack)) :=
    ReceiptSubtraction.step_load_i64 _ _ _ (frame body preLowLocals [] []) memory ptr 96 cashLow preLowStack
      arithmeticTail visible readLo
  have calculation : VM.Advances step (frame body preLowLocals arithmeticTail (.i64 cashLow :: preLowStack))
    (frame body (checkedLocals ptr cashHigh cashLow amountHigh amountLow)
      (.ite none rejectOverflow [] :: writes)
      [.i32 (Integer.evalRel .ltS (signMask cashHigh cashLow amountHigh amountLow) 0)]) := by
    -- The compiler commutes the two high-limb operands in this variant.
    have highWords : carryWord cashLow amountLow + (amountHigh + cashHigh) =
        highWord cashHigh cashLow amountHigh amountLow := by
      unfold highWord
      rw [BitVec.add_comm amountHigh cashHigh]
    simp only [checkedLocals, signMask, ← highWords, carryWord, BitVec.add_comm cashLow amountLow]
    exact LendingController.PauseSymbol.steps_advance (count := 15) rfl
  exact .next rfl (.next high (middle.trans (.next low calculation)))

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

/-- Execute the release's f56 cash credit on the signed receipt. Its
nonnegative guard and signed-add guard are actually run. It reads the two
cash words and changes only those words, leaving the rest of the instance,
the saved caller frame, and linked Host state unchanged. -/
theorem loaded_pool_credits_exact_cash {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : helpersChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 5 ≤ limits.locals)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (bounds : ptr.toNat + 112 ≤ memory.bytes.size)
    (readLo : Memory.loadU 64 8 memory.bytes ptr 96 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes ptr 104 = .ok cashHigh)
    (nonnegative : 0 ≤ (amountHigh ++ amountLow).toInt)
    (fits : (cashHigh ++ cashLow).saddOverflow (amountHigh ++ amountLow) = false) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let total := (cashHigh ++ cashLow) + (amountHigh ++ amountLow)
    ∃ written,
      VM.Advances (VM.step artifact.core guestHost limits) (beforeCall state ptr amountHigh amountLow rest saved)
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          state.frame.locals rest saved) ∧
      Memory.loadU 64 8 written ptr 96 = .ok (total.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written ptr 104 = .ok (total.extractLsb' 64 64) ∧
      total.toInt = (cashHigh ++ cashLow).toInt + (amountHigh ++ amountLow).toInt ∧
      written.size = memory.bytes.size ∧
      ∀ index, index < ptr.toNat + 96 ∨ ptr.toNat + 112 ≤ index → written[index]? = memory.bytes[index]? := by
  intro guestHost total
  let step := VM.step artifact.core guestHost limits
  let body := cashFrame state ptr amountHigh amountLow rest saved
  let locals := checkedLocals ptr cashHigh cashLow amountHigh amountLow
  let beforeTest := frame body locals (.ite none rejectOverflow [] :: writes)
    [.i32 (Integer.evalRel .ltS (signMask cashHigh cashLow amountHigh amountLow) 0)]
  have reached : VM.Advances step (beforeCall state ptr amountHigh amountLow rest saved) beforeTest :=
    .next (enters_cash artifact.core guestHost limits checked state ptr amountHigh amountLow rest saved capacity)
      ((first_guard_passes artifact.core guestHost limits checked state ptr amountHigh amountLow rest saved
        capacity nonnegative).trans (reaches_overflow_test artifact.core guestHost limits
          state ptr cashHigh cashLow amountHigh amountLow rest saved memory visible readLo readHi))
  have guardIsZero : Integer.evalRel .ltS (signMask cashHigh cashLow amountHigh amountLow) 0 = 0 := by
    rw [(addition_matches_i128 cashHigh cashLow amountHigh amountLow).2, fits]
    rfl
  have passed : VM.Advances step beforeTest (frame body locals writes []) := by
    simp only [beforeTest, guardIsZero]
    exact LendingController.PauseSymbol.steps_advance (count := 2) rfl
  let lo := cashLow + amountLow
  let hi := highWord cashHigh cashLow amountHigh amountLow
  obtain ⟨mid, written, lowStore, highStore⟩ := stores_fit memory.bytes ptr lo hi bounds
  let afterLowBytes := {memory with bytes := mid}
  let afterBoth := {memory with bytes := written}
  let afterLow := {body with inst := {body.inst with memory := some afterLowBytes}}
  let afterStore := {body with inst := {body.inst with memory := some afterBoth}}
  let highInstructions : List Instr := [.localGet 0, .localGet 2, .memory (.store .i64 8 3 104)]
  have low : step (frame body locals (.memory (.store .i64 8 3 96) :: highInstructions) [.i64 lo, .i32 ptr]) =
      .next (frame afterLow locals highInstructions []) :=
    ReceiptSubtraction.step_store_i64 _ _ _ (frame body locals [] []) memory ptr 96 lo mid
      highInstructions visible lowStore
  have high : step (frame afterLow locals [.memory (.store .i64 8 3 104)] [.i64 hi, .i32 ptr]) =
      .next (frame afterStore locals [] []) :=
    ReceiptSubtraction.step_store_i64 _ _ _ (frame afterLow locals [] []) afterLowBytes ptr 104 hi written [] rfl highStore
  have writesAdvance : VM.Advances step (frame body locals writes []) (frame afterStore locals [] []) :=
    .next rfl (.next rfl (.next low (.next rfl (.next rfl (.next high .refl)))))
  have returns : VM.Advances step (frame afterStore locals [] [])
      (frame {state with inst := {state.inst with memory := some afterBoth}} state.frame.locals rest saved) :=
    .next rfl .refl
  have addResult : hi ++ lo = total := (addition_matches_i128 cashHigh cashLow amountHigh amountLow).1
  have lowWord : total.extractLsb' 0 64 = lo := by rw [← addResult, BitVec.extractLsb'_append_eq_right]
  have upperWord : total.extractLsb' 64 64 = hi := by rw [← addResult, BitVec.extractLsb'_append_eq_left]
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
  exact ⟨written, reached.trans (passed.trans (writesAdvance.trans returns)), lowWord.symm ▸ lowRead,
    upperWord.symm ▸ highRead, BitVec.toInt_add_of_not_saddOverflow (by rw [fits]; decide),
    writtenSize.trans midSize, fun index outside => by
      rw [highUnchanged index (by simp [Memory.effectiveAddress]; omega),
        lowUnchanged index (by simp [Memory.effectiveAddress]; omega)]⟩


private def cashOperands : List Instr := [.localGet 3, .localGet 15, .localGet 13]

private def receiptLoads : List Instr :=
  [.localGet 1, .memory (.load .i64 8 false 3 24), .localSet 13,
   .localGet 1, .memory (.load .i64 8 false 3 16), .localSet 15]

private def scaledReceipt : List Instr :=
  [.localGet 4, .localGet 15, .localGet 13, .localGet 1, .memory (.load .i32 4 false 2 604), .call 113]

/-- Identify the exact release's receipt spill, scaling operands and cash
credit operands. The offset 132 starts at the preceding entry-ceiling call. -/
def cashSiteChecked (wasm : Module) : Bool :=
  (PoolSupplyShares.supplyLoop wasm).any fun loop =>
    ReceiptSubtraction.checksPrefix receiptLoads (loop.drop 61) &&
    ReceiptSubtraction.checksPrefix scaledReceipt (loop.drop 84) &&
    ReceiptSubtraction.checksPrefix
      (.localGet 3 :: .call 95 :: cashOperands ++ [.call cashIndex, .localGet 9, .localGet 3, .call 51])
      (loop.drop 132)

theorem cash_site_exact {wasm : Module} (checked : cashSiteChecked wasm = true) :
    ∃ loop rest, PoolSupplyShares.supplyLoop wasm = some loop ∧
      loop.drop 134 = cashOperands ++ .call cashIndex :: rest := by
  cases found : PoolSupplyShares.supplyLoop wasm with
  | none => simp [cashSiteChecked, found] at checked
  | some loop =>
    simp only [cashSiteChecked, found, Option.any_some, Bool.and_eq_true] at checked
    obtain ⟨rest, tail⟩ := ReceiptSubtraction.checked_has_prefix checked.2
    refine ⟨loop, [.localGet 9, .localGet 3, .call 51] ++ rest, rfl, ?_⟩
    rw [show 134 = 132 + 2 by decide, ← List.drop_drop, tail]
    simp [cashOperands]

private theorem local_get (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : SorobanLean.Wasm.Value)
    (rest : List Instr) (stack : List SorobanLean.Wasm.Value)
    (found : state.frame.locals[index]? = some value) :
    VM.step wasm guestHost limits (frame state state.frame.locals (.localGet index :: rest) stack) =
      .next (frame state state.frame.locals rest (value :: stack)) := by
  simpa [ReceiptSubtraction.frame, found] using
    VM.local_get_step wasm guestHost limits (frame state state.frame.locals [] stack) rest index

/-- Execute the exact Pool Supply cash-credit operands and helper from the
loop continuation immediately after the entry-ceiling check. The debit or
credit of actual token custody occurred outside this bookkeeping segment. -/
theorem loaded_supply_loop_credits_exact_cash {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : helpersChecked artifact.core = true) (site : cashSiteChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (ptr : BitVec 32) (cashHigh cashLow amountHigh amountLow : Word)
    (cashPointer : state.frame.locals[3]? = some (.i32 ptr))
    (receiptLow : state.frame.locals[15]? = some (.i64 amountLow))
    (receiptHigh : state.frame.locals[13]? = some (.i64 amountHigh))
    (saved : List SorobanLean.Wasm.Value) (capacity : 5 ≤ limits.locals)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (bounds : ptr.toNat + 112 ≤ memory.bytes.size)
    (readLo : Memory.loadU 64 8 memory.bytes ptr 96 = .ok cashLow)
    (readHi : Memory.loadU 64 8 memory.bytes ptr 104 = .ok cashHigh)
    (nonnegative : 0 ≤ (amountHigh ++ amountLow).toInt)
    (fits : (cashHigh ++ cashLow).saddOverflow (amountHigh ++ amountLow) = false) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let total := (cashHigh ++ cashLow) + (amountHigh ++ amountLow)
    ∃ loop rest written,
      PoolSupplyShares.supplyLoop artifact.core = some loop ∧
      loop.drop 134 = cashOperands ++ .call cashIndex :: rest ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state state.frame.locals (loop.drop 134) saved)
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          state.frame.locals rest saved) ∧
      Memory.loadU 64 8 written ptr 96 = .ok (total.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written ptr 104 = .ok (total.extractLsb' 64 64) ∧
      total.toInt = (cashHigh ++ cashLow).toInt + (amountHigh ++ amountLow).toInt ∧
      written.size = memory.bytes.size ∧
      ∀ index, index < ptr.toNat + 96 ∨ ptr.toNat + 112 ≤ index → written[index]? = memory.bytes[index]? := by
  intro guestHost total
  obtain ⟨loop, rest, found, instructions⟩ := cash_site_exact site
  obtain ⟨written, credit, low, high, delta, sameSize, untouched⟩ := loaded_pool_credits_exact_cash artifact
    checked ctx nested limits state ptr cashHigh cashLow amountHigh amountLow
    rest saved capacity memory visible bounds readLo readHi nonnegative fits
  refine ⟨loop, rest, written, found, instructions, ?_, low, high, delta, sameSize, untouched⟩
  let get := local_get artifact.core guestHost limits state
  rw [instructions]
  exact (VM.Advances.next (get _ _ _ _ cashPointer) (.next (get _ _ _ _ receiptLow)
    (.next (get _ _ _ _ receiptHigh) .refl))).trans credit


end LendingVerification.PoolSupplyCash

#audit_soroban_theorem LendingVerification.PoolSupplyCash.loaded_pool_credits_exact_cash

#audit_soroban_theorem LendingVerification.PoolSupplyCash.cash_site_exact
#audit_soroban_theorem LendingVerification.PoolSupplyCash.loaded_supply_loop_credits_exact_cash
