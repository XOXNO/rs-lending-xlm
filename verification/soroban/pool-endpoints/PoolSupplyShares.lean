import PauseSymbol
import ContractError

namespace LendingVerification.PoolSupplyShares

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

abbrev Word := BitVec 64

def carryWord (x y : Word) : Word :=
  (Integer.evalRel .gtU x (x + y)).setWidth 64

def highWord (xh xl yh yl : Word) : Word :=
  carryWord xl yl + (xh + yh)

def signMask (xh xl yh yl : Word) : Word :=
  ((xh ^^^ yh) ^^^ (-1 : Word)) &&& (xh ^^^ highWord xh xl yh yl)

private theorem limbs_add (xh xl yh yl : Word) :
    highWord xh xl yh yl ++ (xl + yl) = (xh ++ xl) + (yh ++ yl) := by
  apply BitVec.eq_of_toNat_eq
  have xhBound := xh.isLt
  have xlBound := xl.isLt
  have yhBound := yh.isLt
  have ylBound := yl.isLt
  by_cases carry : 2^64 ≤ xl.toNat + yl.toNat
  · have compare : (xl + yl).ult xl = true := by
      apply BitVec.ult_iff_toNat_lt.mpr
      rw [BitVec.toNat_add]
      omega
    simp only [highWord, carryWord, Integer.evalRel, compare, BitVec.toNat_append_eq_mul_add, BitVec.toNat_add,
      show (((BitVec.ofBool true).setWidth 32).setWidth 64).toNat = 1 from rfl]
    omega
  · have compare : (xl + yl).ult xl = false := by
      apply Bool.eq_false_iff.mpr
      intro less
      rw [BitVec.ult_iff_toNat_lt, BitVec.toNat_add, Nat.mod_eq_of_lt (by omega)] at less
      omega
    simp only [highWord, carryWord, Integer.evalRel, compare, BitVec.toNat_append_eq_mul_add, BitVec.toNat_add,
      show (((BitVec.ofBool false).setWidth 32).setWidth 64).toNat = 0 from rfl]
    omega

private theorem msb_negative (x : BitVec w) : x.msb = decide (x.toInt < 0) := by
  cases h : x.msb with
  | false => simp [Int.not_lt_of_ge (BitVec.toInt_nonneg_of_msb_false h)]
  | true => simp [BitVec.toInt_neg_of_msb_true h]

private theorem overflow_sign_check (left right : BitVec 128) :
    (!(left.msb ^^ right.msb) && (left.msb ^^ (left + right).msb)) = left.saddOverflow right := by
  rw [msb_negative left, msb_negative right, msb_negative (left + right), BitVec.toInt_add]
  let total := left.toInt + right.toInt
  have xlo := BitVec.le_toInt left
  have xhi := BitVec.toInt_lt (x := left)
  have ylo := BitVec.le_toInt right
  have yhi := BitVec.toInt_lt (x := right)
  change (!(decide (left.toInt < 0) ^^ decide (right.toInt < 0)) &&
    (decide (left.toInt < 0) ^^ decide (total.bmod (2^128) < 0))) =
      (decide ((2^127 : Int) ≤ total) || decide (total < -(2^127 : Int)))
  by_cases low : total < -(2^127 : Int)
  · have xneg : left.toInt < 0 := by dsimp [total] at low; omega
    have yneg : right.toInt < 0 := by dsimp [total] at low; omega
    have wrap : total.bmod (2^128) = total + ((2^128 : Nat) : Int) := by
      rw [← Int.add_bmod_right total (2^128)]
      apply Int.bmod_eq_of_le <;> dsimp [total] <;> omega
    have nonneg : ¬ total.bmod (2^128) < 0 := by rw [wrap]; dsimp [total]; omega
    simp [xneg, yneg, nonneg] <;> omega
  · by_cases high : (2^127 : Int) ≤ total
    · have xnonneg : ¬left.toInt < 0 := by dsimp [total] at high; omega
      have ynonneg : ¬right.toInt < 0 := by dsimp [total] at high; omega
      have wrap : total.bmod (2^128) = total - ((2^128 : Nat) : Int) := by
        rw [← Int.sub_bmod_right total (2^128)]
        apply Int.bmod_eq_of_le <;> dsimp [total] <;> omega
      have neg : total.bmod (2^128) < 0 := by rw [wrap]; dsimp [total]; omega
      simp [xnonneg, ynonneg, neg] <;> omega
    · have exactTotal : total.bmod (2^128) = total :=
        Int.bmod_eq_of_le (by omega) (by omega)
      rw [exactTotal]
      by_cases xneg : left.toInt < 0 <;> by_cases yneg : right.toInt < 0
      · have neg : total < 0 := by dsimp [total]; omega
        simp [xneg, yneg, neg] <;> omega
      · simp [xneg, yneg] <;> omega
      · simp [xneg, yneg] <;> omega
      · have nonneg : ¬total < 0 := by dsimp [total]; omega
        simp [xneg, yneg, nonneg] <;> omega

private theorem high_word_sign (high low : Word) : (high ++ low).msb = high.msb :=
  BitVec.msb_append

theorem addition_matches_i128 (xh xl yh yl : Word) :
    highWord xh xl yh yl ++ (xl + yl) = (xh ++ xl) + (yh ++ yl) ∧
    Integer.evalRel .ltS (signMask xh xl yh yl) 0 =
      (BitVec.ofBool ((xh ++ xl).saddOverflow (yh ++ yl))).setWidth 32 := by
  have highSign := congrArg BitVec.msb (limbs_add xh xl yh yl)
  change (highWord xh xl yh yl ++ (xl + yl)).msb = _ at highSign
  rw [high_word_sign] at highSign
  have mask : (signMask xh xl yh yl).msb = (xh ++ xl).saddOverflow (yh ++ yl) := by
    simp only [signMask, BitVec.msb_and, BitVec.msb_xor, show ((-1 : Word).msb) = true from rfl,
      Bool.xor_true, highSign]
    simpa only [high_word_sign] using overflow_sign_check (xh ++ xl) (yh ++ yl)
  refine ⟨limbs_add xh xl yh yl, ?_⟩
  rw [← mask, msb_negative]
  have comparison : (signMask xh xl yh yl).slt 0 =
      decide ((signMask xh xl yh yl).toInt < 0) := by
    by_cases negative : (signMask xh xl yh yl).toInt < 0
    · have yes : (signMask xh xl yh yl).slt 0 :=
        BitVec.slt_iff_toInt_lt.mpr (by simpa using negative)
      rw [yes, decide_eq_true negative]
    · have no : ¬ (signMask xh xl yh yl).slt 0 := by
        simpa [BitVec.slt_iff_toInt_lt] using negative
      rw [Bool.not_eq_true] at no
      rw [no, decide_eq_false negative]
  simp only [Integer.evalRel, comparison]

private def addIndex : Nat := 66
private def addType : FuncType := ⟨#[.i32, .i64, .i64, .i64, .i64], none⟩
private def poolError : ContractError.Site := ⟨45, 40, 0⟩
private def rejectOverflow : List Instr := ContractError.rejectCode poolError 16880 33

private def arithmetic : List Instr :=
  [.localGet 2, .localGet 4, .numeric (.bin .i64 .xor), .const (.i64 (-1)),
   .numeric (.bin .i64 .xor), .localGet 2, .localGet 1, .localGet 1,
   .localGet 3, .numeric (.bin .i64 .add), .localTee 3, .numeric (.rel .i64 .gtU),
   .numeric (.extendI32 false), .localGet 2, .localGet 4, .numeric (.bin .i64 .add),
   .numeric (.bin .i64 .add), .localTee 1, .numeric (.bin .i64 .xor),
   .numeric (.bin .i64 .and), .const (.i64 0), .numeric (.rel .i64 .ltS)]

private def writeWords : List Instr :=
  [.localGet 0, .localGet 3, .memory (.store .i64 8 3 0),
   .localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]

private def adderBody : List Instr := arithmetic ++ .ite none rejectOverflow [] :: writeWords

def adderChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ addIndex ∧ (VM.functionType wasm addIndex).toOption = some addType) &&
    (wasm.functions[addIndex - wasm.imports.size]?).any (fun fn =>
      fn.locals.isEmpty && LendingController.PauseSymbol.codeMatches 64 adderBody fn.body)

private theorem checked_adder {wasm : Module} (checked : adderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ addIndex ∧ VM.functionType wasm addIndex = .ok addType ∧
      wasm.functions[addIndex - wasm.imports.size]? = some fn ∧ fn.locals = #[] ∧ fn.body = adderBody := by
  simp only [adderChecked, Bool.and_eq_true] at checked
  obtain ⟨abi, found⟩ := checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm addIndex = .ok addType := by
    cases result : VM.functionType wasm addIndex <;> simp_all [Except.toOption]
  cases function : wasm.functions[addIndex - wasm.imports.size]? with
  | none => simp [function] at found
  | some fn =>
    rw [function, Option.any_some, Bool.and_eq_true] at found
    exact ⟨fn, defined, signature, rfl, Array.isEmpty_iff.mp found.1,
      LendingController.PauseSymbol.code_matches found.2⟩

private abbrev frame := @ReceiptSubtraction.frame
private def atCall (state : VM.State σ) (ptr : BitVec 32) (xh xl yh yl : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  frame state state.frame.locals (.call addIndex :: rest)
    (.i64 yh :: .i64 yl :: .i64 xh :: .i64 xl :: .i32 ptr :: saved)

private def insideCall (state : VM.State σ) (ptr : BitVec 32) (xh xl yh yl : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  {state with
    frame := {result := none, locals := #[.i32 ptr, .i64 xl, .i64 xh, .i64 yl, .i64 yh], code := adderBody}
    callers := {state.frame with code := rest, stack := saved} :: state.callers}

private def computedLocals (ptr : BitVec 32) (xh xl yh yl : Word) : Array SorobanLean.Wasm.Value :=
  #[.i32 ptr, .i64 (highWord xh xl yh yl), .i64 xh, .i64 (xl + yl), .i64 yh]

private def atOverflowTest (state : VM.State σ) (ptr : BitVec 32) (xh xl yh yl : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) : VM.State σ :=
  frame (insideCall state ptr xh xl yh yl rest saved) (computedLocals ptr xh xl yh yl)
    (.ite none rejectOverflow [] :: writeWords)
    [.i32 (Integer.evalRel .ltS (signMask xh xl yh yl) 0)]

private theorem enters_adder (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : adderChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (xh xl yh yl : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 5 ≤ limits.locals) :
    VM.step wasm guestHost limits (atCall state ptr xh xl yh yl rest saved) =
      .next (insideCall state ptr xh xl yh yl rest saved) := by
  obtain ⟨fn, defined, signature, found, locals, code⟩ := checked_adder checked
  have call := VM.call_defined_step wasm guestHost limits (atCall state ptr xh xl yh yl rest saved)
    rest addIndex addType fn defined found signature
  simpa [atCall, insideCall, ReceiptSubtraction.frame, addType, locals, code, Nat.not_lt.mpr capacity,
    SorobanLean.Wasm.Value.type] using call

private theorem advances_to_overflow_test (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (checked : adderChecked wasm = true) (state : VM.State σ) (ptr : BitVec 32)
    (xh xl yh yl : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 5 ≤ limits.locals) :
    VM.Advances (VM.step wasm guestHost limits) (atCall state ptr xh xl yh yl rest saved)
      (atOverflowTest state ptr xh xl yh yl rest saved) := by
  exact .next (enters_adder wasm guestHost limits checked state ptr xh xl yh yl rest saved capacity)
    (LendingController.PauseSymbol.steps_advance (count := 22) rfl)

private theorem stores_fit (memory : Memory.LinearMemory) (ptr : BitVec 32) (lo hi : Word)
    (bounds : ptr.toNat + 16 ≤ memory.size) :
    ∃ middle written, Memory.store memory ptr 0 8 lo = .ok middle ∧
      Memory.store middle ptr 8 8 hi = .ok written := by
  have lowFit : Memory.effectiveAddress ptr 0 + 8 ≤ memory.size := by
    simp [Memory.effectiveAddress]
    omega
  let middle := Memory.writeBytes memory (Memory.effectiveAddress ptr 0) (Memory.disassembleLE lo.toNat 8)
  have low : Memory.store memory ptr 0 8 lo = .ok middle := by rw [Memory.store, ite_eq_left lowFit]
  have highFit : Memory.effectiveAddress ptr 8 + 8 ≤ middle.size := by
    have size := (Memory.store_spec low).1
    simp [Memory.effectiveAddress]
    omega
  let written := Memory.writeBytes middle (Memory.effectiveAddress ptr 8) (Memory.disassembleLE hi.toNat 8)
  exact ⟨middle, written, low, by rw [Memory.store, ite_eq_left highFit]⟩

/-- Execute the checked release's signed i128 addition from the guest call to
its return. The stores contain the exact signed mathematical sum. The only
instance mutation is linear memory, and bytes outside the 16-byte result
remain unchanged. -/
theorem loaded_pool_checked_add_returns {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : adderChecked artifact.core = true) (ctx : GuestLedger.Context)
    (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (ptr : BitVec 32) (xh xl yh yl : Word) (rest : List Instr) (saved : List SorobanLean.Wasm.Value)
    (capacity : 5 ≤ limits.locals) (memory : MemoryState) (visible : state.inst.memory = some memory)
    (bounds : ptr.toNat + 16 ≤ memory.bytes.size) (noOverflow : (xh ++ xl).saddOverflow (yh ++ yl) = false) :
    let hostCallback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let sum := (xh ++ xl) + (yh ++ yl)
    ∃ written,
      VM.Advances (VM.step artifact.core hostCallback limits) (atCall state ptr xh xl yh yl rest saved)
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          state.frame.locals rest saved) ∧
      Memory.loadU 64 8 written ptr 0 = .ok (sum.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written ptr 8 = .ok (sum.extractLsb' 64 64) ∧
      sum.toInt = (xh ++ xl).toInt + (yh ++ yl).toInt ∧
      written.size = memory.bytes.size ∧
      ∀ index, index < ptr.toNat ∨ ptr.toNat + 16 ≤ index → written[index]? = memory.bytes[index]? := by
  intro hostCallback sum
  let step := VM.step artifact.core hostCallback limits
  let before := atOverflowTest state ptr xh xl yh yl rest saved
  let locals := computedLocals ptr xh xl yh yl
  let enter := insideCall state ptr xh xl yh yl rest saved
  let writes := frame enter locals writeWords []
  have guardIsZero : Integer.evalRel .ltS (signMask xh xl yh yl) 0 = 0 := by
    rw [(addition_matches_i128 xh xl yh yl).2, noOverflow]
    rfl
  have passed : VM.Advances step before writes := by
    simp only [before, atOverflowTest, guardIsZero]
    exact LendingController.PauseSymbol.steps_advance (count := 2) rfl
  let lo := xl + yl
  let hi := highWord xh xl yh yl
  obtain ⟨mid, written, lowStore, highStore⟩ := stores_fit memory.bytes ptr lo hi bounds
  let afterLowBytes := {memory with bytes := mid}
  let afterBoth := {memory with bytes := written}
  let afterLow := {enter with inst := {enter.inst with memory := some afterLowBytes}}
  let afterStore := {enter with inst := {enter.inst with memory := some afterBoth}}
  let highInstructions : List Instr := [.localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]
  have low : step (frame enter locals (.memory (.store .i64 8 3 0) :: highInstructions) [.i64 lo, .i32 ptr]) =
      .next (frame afterLow locals highInstructions []) :=
    ReceiptSubtraction.step_store_i64 _ _ _ (frame enter locals [] []) memory ptr 0 lo mid
      highInstructions visible lowStore
  have high : step (frame afterLow locals [.memory (.store .i64 8 3 8)] [.i64 hi, .i32 ptr]) =
      .next (frame afterStore locals [] []) :=
    ReceiptSubtraction.step_store_i64 _ _ _ (frame afterLow locals [] []) afterLowBytes ptr 8 hi written [] rfl highStore
  have writesAdvance : VM.Advances step writes (frame afterStore locals [] []) :=
    .next rfl (.next rfl (.next low (.next rfl (.next rfl (.next high .refl)))))
  have returns : VM.Advances step (frame afterStore locals [] [])
      (frame {state with inst := {state.inst with memory := some afterBoth}}
        state.frame.locals rest saved) :=
    .next rfl .refl
  have addResult : hi ++ lo = sum := (addition_matches_i128 xh xl yh yl).1
  have lowWord : sum.extractLsb' 0 64 = lo := by rw [← addResult, BitVec.extractLsb'_append_eq_right]
  have upperWord : sum.extractLsb' 64 64 = hi := by rw [← addResult, BitVec.extractLsb'_append_eq_left]
  obtain ⟨readLo, readHi⟩ := ReceiptSubtraction.reads_written_receipt memory.bytes mid written ptr sum bounds
    (by rwa [lowWord]) (by rwa [upperWord])
  have exactSum := BitVec.toInt_add_of_not_saddOverflow (by rw [noOverflow]; decide)
  obtain ⟨middleSize, _, lowUnchanged⟩ := Memory.store_spec lowStore
  obtain ⟨writtenSize, _, highUnchanged⟩ := Memory.store_spec highStore
  refine ⟨written, (advances_to_overflow_test artifact.core hostCallback limits checked state ptr xh xl yh yl
    rest saved capacity).trans (passed.trans (writesAdvance.trans returns)), readLo, readHi, exactSum, writtenSize.trans middleSize, ?_⟩
  intro index outside
  rw [highUnchanged index (by simp [Memory.effectiveAddress]; omega),
      lowUnchanged index (by simp [Memory.effectiveAddress]; omega)]


/-- The exact compiled signed overflow branch rejects before either result
store and leaves the Wasm instance and linked Host state unchanged. -/
theorem loaded_pool_checked_add_overflows {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : adderChecked artifact.core = true)
    (wrapper : ContractError.failWrapperChecked poolError artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (ptr : BitVec 32) (xh xl yh yl : Word)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) (capacity : 5 ≤ limits.locals)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (diagnostic : BitVec 32) (read : Memory.loadU 32 1 memory.bytes 16880 0 = .ok diagnostic)
    (overflow : (xh ++ xl).saddOverflow (yh ++ yl) = true) :
    let hostCallback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ steps final,
      VM.Terminates (VM.step artifact.core hostCallback limits)
        (atCall state ptr xh xl yh yl rest saved) steps (.error (.hostError 0 33)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  intro hostCallback
  let step := VM.step artifact.core hostCallback limits
  let before := atOverflowTest state ptr xh xl yh yl rest saved
  let failed := { before with
    frame := {before.frame with
      code := rejectOverflow
      stack := []
      labels := [⟨.block, none, [], writeWords⟩]}}
  have guardIsOne : Integer.evalRel .ltS (signMask xh xl yh yl) 0 = 1 := by
    rw [(addition_matches_i128 xh xl yh yl).2, overflow]
    rfl
  have enter : step before = .next failed := by
    simp only [before, failed, atOverflowTest, guardIsOne]
    rfl
  obtain ⟨final, stopped, sameHost, sameInstance⟩ := ContractError.loaded_contract_error_traps
    artifact poolError wrapper ctx nested limits failed 16880 33 memory diagnostic rfl rfl visible read (by omega)
  obtain ⟨steps, trace⟩ := (advances_to_overflow_test artifact.core hostCallback limits checked state
    ptr xh xl yh yl rest saved capacity).thenTerminates (.next enter stopped)
  exact ⟨steps, final, trace, sameHost, sameInstance⟩

private def positionInputs : List Instr := [.localGet 11, .localGet 23, .localGet 22, .localGet 16, .localGet 14]

private def totalInputs : List Instr :=
  [.localGet 10, .localGet 1, .memory (.load .i64 8 false 3 352),
   .localGet 1, .memory (.load .i64 8 false 3 360), .localGet 16, .localGet 14]

private def shareWrites : List Instr := positionInputs ++ .call addIndex :: totalInputs ++ [.call addIndex]

def supplyLoop (wasm : Module) : Option (List Instr) := do
  let entry ← wasm.exports.find? fun entry => entry.name == "supply" && entry.kind == .func
  guard (entry.index = 164 ∧ wasm.imports.size ≤ entry.index)
  let fn ← wasm.functions[entry.index - wasm.imports.size]?
  let .block none outer ← fn.body[11]? | none
  let .block none middle ← outer[0]? | none
  let .block none inner ← middle[0]? | none
  let .ite none positive [] ← inner[5]? | none
  let .block none outerLoop ← positive[41]? | none
  let .loop none loop ← outerLoop[0]? | none
  return loop

/-- These are the actual consecutive position-share and total-share writes
following the zero-share guard in Pool Supply's released loop. -/
def shareSitesChecked (wasm : Module) : Bool :=
  (supplyLoop wasm).any fun code => ReceiptSubtraction.checksPrefix shareWrites (code.drop 118)

theorem share_sites_exact {wasm : Module} (checked : shareSitesChecked wasm = true) :
    ∃ rest, (supplyLoop wasm).map (·.drop 118) = some (shareWrites ++ rest) := by
  cases found : supplyLoop wasm with
  | none => simp [shareSitesChecked, found] at checked
  | some code =>
    have accepted : ReceiptSubtraction.checksPrefix shareWrites (code.drop 118) = true := by
      simpa [shareSitesChecked, found] using checked
    obtain ⟨rest, tail⟩ := ReceiptSubtraction.checked_has_prefix accepted
    exact ⟨rest, tail ▸ rfl⟩

def releaseChecked (wasm : Module) : Bool :=
  adderChecked wasm && shareSitesChecked wasm && ContractError.failWrapperChecked poolError wasm


private theorem local_get (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : SorobanLean.Wasm.Value)
    (rest : List Instr) (stack : List SorobanLean.Wasm.Value)
    (found : state.frame.locals[index]? = some value) :
    VM.step wasm guestHost limits (frame state state.frame.locals (.localGet index :: rest) stack) =
      .next (frame state state.frame.locals rest (value :: stack)) := by
  simpa [ReceiptSubtraction.frame, found] using
    VM.local_get_step wasm guestHost limits (frame state state.frame.locals [] stack) rest index

/-- Operand bindings at the checked Pool Supply continuation. Earlier steps
must establish these from the decoded entry, synced cache, and floor helper. -/
structure ShareOperands (locals : Array SorobanLean.Wasm.Value) (base : BitVec 32)
    (positionHigh positionLow mintedHigh mintedLow : Word) : Prop where
  baseLocal : locals[1]? = some (.i32 base)
  positionPointer : locals[11]? = some (.i32 (base + 160))
  totalPointer : locals[10]? = some (.i32 (base + 352))
  positionHighLocal : locals[22]? = some (.i64 positionHigh)
  positionLowLocal : locals[23]? = some (.i64 positionLow)
  mintedHighLocal : locals[14]? = some (.i64 mintedHigh)
  mintedLowLocal : locals[16]? = some (.i64 mintedLow)

private theorem push_position_inputs (wasm : Module) (guestHost : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (base : BitVec 32)
    (positionHigh positionLow mintedHigh mintedLow : Word)
    (inputs : ShareOperands state.frame.locals base positionHigh positionLow mintedHigh mintedLow)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state state.frame.locals (positionInputs ++ .call addIndex :: rest) saved)
      (atCall state (base + 160) positionHigh positionLow mintedHigh mintedLow rest saved) := by
  let get := local_get wasm guestHost limits state
  exact .next (get _ _ _ _ inputs.positionPointer) <|
    .next (get _ _ _ _ inputs.positionLowLocal) <|
    .next (get _ _ _ _ inputs.positionHighLocal) <|
    .next (get _ _ _ _ inputs.mintedLowLocal) <|
    .next (get _ _ _ _ inputs.mintedHighLocal) .refl

private theorem push_total_inputs (wasm : Module) (guestHost : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (base : BitVec 32)
    (positionHigh positionLow totalHigh totalLow mintedHigh mintedLow : Word)
    (inputs : ShareOperands state.frame.locals base positionHigh positionLow mintedHigh mintedLow)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (lo : Memory.loadU 64 8 memory.bytes base 352 = .ok totalLow)
    (hi : Memory.loadU 64 8 memory.bytes base 360 = .ok totalHigh)
    (rest : List Instr) (saved : List SorobanLean.Wasm.Value) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state state.frame.locals (totalInputs ++ .call addIndex :: rest) saved)
      (atCall state (base + 352) totalHigh totalLow mintedHigh mintedLow rest saved) := by
  let get := local_get wasm guestHost limits state
  exact .next (get _ _ _ _ inputs.totalPointer) <|
    .next (get _ _ _ _ inputs.baseLocal) <|
    .next (ReceiptSubtraction.step_load_i64 wasm guestHost limits state memory base 352 totalLow
      (.i32 (base + 352) :: saved) _ visible lo) <|
    .next (get _ _ _ _ inputs.baseLocal) <|
    .next (ReceiptSubtraction.step_load_i64 wasm guestHost limits state memory base 360 totalHigh
      (.i64 totalLow :: .i32 (base + 352) :: saved) _ visible hi) <|
    .next (get _ _ _ _ inputs.mintedLowLocal) <|
    .next (get _ _ _ _ inputs.mintedHighLocal) .refl

private theorem plus_address (base : BitVec 32) (offset : Nat)
    (fits : base.toNat + offset < 2^32) :
    (base + BitVec.ofNat 32 offset).toNat = base.toNat + offset := by
  simp only [BitVec.toNat_add, BitVec.toNat_ofNat]
  have offsetFits : offset < 2^32 := by omega
  rw [Nat.mod_eq_of_lt offsetFits, Nat.mod_eq_of_lt fits]

/-- At the exact post-zero-share-check continuation of released Pool Supply,
the same minted share value is added to the position and to total supply.
Both additions execute and preserve each other's scratch words. The final
state resumes the checked supply loop tail without a Host or unrelated
linear-memory mutation. -/
theorem loaded_supply_writes_exact_share_deltas {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (checked : adderChecked artifact.core = true) (sites : shareSitesChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (base : BitVec 32)
    (positionHigh positionLow totalHigh totalLow mintedHigh mintedLow : Word)
    (inputs : ShareOperands state.frame.locals base positionHigh positionLow mintedHigh mintedLow)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (memoryBounds : base.toNat + 368 ≤ memory.bytes.size) (pointerBounds : base.toNat + 368 < 2^32)
    (totalReadLow : Memory.loadU 64 8 memory.bytes base 352 = .ok totalLow)
    (totalReadHigh : Memory.loadU 64 8 memory.bytes base 360 = .ok totalHigh)
    (capacity : 5 ≤ limits.locals)
    (positionFits : (positionHigh ++ positionLow).saddOverflow (mintedHigh ++ mintedLow) = false)
    (totalFits : (totalHigh ++ totalLow).saddOverflow (mintedHigh ++ mintedLow) = false)
    (saved : List SorobanLean.Wasm.Value) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let positionSum := (positionHigh ++ positionLow) + (mintedHigh ++ mintedLow)
    let totalSum := (totalHigh ++ totalLow) + (mintedHigh ++ mintedLow)
    ∃ rest written,
      (supplyLoop artifact.core).map (·.drop 118) = some (shareWrites ++ rest) ∧
      VM.Advances (VM.step artifact.core guestHost limits)
        (frame state state.frame.locals (shareWrites ++ rest) saved)
        (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
          state.frame.locals rest saved) ∧
      Memory.loadU 64 8 written (base + 160) 0 = .ok (positionSum.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written (base + 160) 8 = .ok (positionSum.extractLsb' 64 64) ∧
      Memory.loadU 64 8 written (base + 352) 0 = .ok (totalSum.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written (base + 352) 8 = .ok (totalSum.extractLsb' 64 64) ∧
      positionSum.toInt = (positionHigh ++ positionLow).toInt + (mintedHigh ++ mintedLow).toInt ∧
      totalSum.toInt = (totalHigh ++ totalLow).toInt + (mintedHigh ++ mintedLow).toInt ∧
      ∀ index, (index < base.toNat + 160 ∨ base.toNat + 176 ≤ index) →
        (index < base.toNat + 352 ∨ base.toNat + 368 ≤ index) →
        written[index]? = memory.bytes[index]? := by
  intro guestHost positionSum totalSum
  obtain ⟨rest, site⟩ := share_sites_exact sites
  let afterPosition := totalInputs ++ .call addIndex :: rest
  have posAddress : (base + 160).toNat = base.toNat + 160 :=
    plus_address base 160 (by omega)
  have totalAddress : (base + 352).toNat = base.toNat + 352 :=
    plus_address base 352 (by omega)
  have first := push_position_inputs artifact.core guestHost limits state base
    positionHigh positionLow mintedHigh mintedLow inputs afterPosition saved
  obtain ⟨middle, positionTrace, positionLo, positionHi, positionExact, midSize, positionUntouched⟩ :=
    loaded_pool_checked_add_returns artifact checked ctx nested limits state (base + 160)
      positionHigh positionLow mintedHigh mintedLow afterPosition saved capacity memory visible
      (by omega) positionFits
  let afterPositionMemory := { memory with bytes := middle }
  let middleState := { state with inst := {state.inst with memory := some afterPositionMemory} }
  have sameLoad (offset : BitVec 32) (physical : offset = 352 ∨ offset = 360) :
      Memory.loadU 64 8 middle base offset = Memory.loadU 64 8 memory.bytes base offset := by
    apply ReceiptSubtraction.load_of_equal_bytes
    · rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
    · rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
    · intro index inside
      apply positionUntouched
      rw [posAddress]
      rcases physical with rfl | rfl <;> simp [Memory.effectiveAddress] <;> omega
  have next := push_total_inputs artifact.core guestHost limits middleState base
    positionHigh positionLow totalHigh totalLow mintedHigh mintedLow inputs afterPositionMemory rfl
    ((sameLoad 352 (.inl rfl)).trans totalReadLow) ((sameLoad 360 (.inr rfl)).trans totalReadHigh)
    rest saved
  obtain ⟨written, totalTrace, totalLo, totalHi, totalExact, finalSize, totalUntouched⟩ :=
    loaded_pool_checked_add_returns artifact checked ctx nested limits middleState (base + 352)
      totalHigh totalLow mintedHigh mintedLow rest saved capacity afterPositionMemory rfl
      (by change (base + 352).toNat + 16 ≤ middle.size; omega) totalFits
  have keepsPosition (offset : BitVec 32) (physical : offset = 0 ∨ offset = 8) :
      Memory.loadU 64 8 written (base + 160) offset = Memory.loadU 64 8 middle (base + 160) offset := by
    have finalSize : written.size = middle.size := finalSize
    apply ReceiptSubtraction.load_of_equal_bytes
    · simp only [Memory.effectiveAddress, posAddress]
      rcases physical with rfl | rfl <;> simp <;> omega
    · simp only [Memory.effectiveAddress, posAddress]
      rcases physical with rfl | rfl <;> simp <;> omega
    · intro index inside
      apply totalUntouched
      simp only [Memory.effectiveAddress, posAddress, totalAddress]
      rcases physical with rfl | rfl <;> simp <;> omega
  refine ⟨rest, written, site, ?_, (keepsPosition 0 (.inl rfl)).trans positionLo,
    (keepsPosition 8 (.inr rfl)).trans positionHi, totalLo, totalHi, positionExact, totalExact, ?_⟩
  · exact first.trans (positionTrace.trans (next.trans totalTrace))
  · intro index outsidePosition outsideTotal
    rw [totalUntouched index (by omega), positionUntouched index (by omega)]


end LendingVerification.PoolSupplyShares

#audit_soroban_theorem LendingVerification.PoolSupplyShares.addition_matches_i128

#audit_soroban_theorem LendingVerification.PoolSupplyShares.loaded_pool_checked_add_returns

#audit_soroban_theorem LendingVerification.PoolSupplyShares.loaded_pool_checked_add_overflows
#audit_soroban_theorem LendingVerification.PoolSupplyShares.share_sites_exact

#audit_soroban_theorem LendingVerification.PoolSupplyShares.loaded_supply_writes_exact_share_deltas
