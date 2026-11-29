import PauseKeyVector
import ReceiptSubtraction

namespace LendingController.PauseSymbol

open SorobanLean.Wasm
open LendingSupply

private def i32 (word : BitVec 32) : Instr := .const (.i32 word)
private def i64 (word : BitVec 64) : Instr := .const (.i64 word)
private def get := Instr.localGet
private def set := Instr.localSet
private def tee := Instr.localTee
private def bin32 (op : Integer.BinOp) := Instr.numeric (.bin .i32 op)
private def bin64 (op : Integer.BinOp) := Instr.numeric (.bin .i64 op)
private def rel32 (op : Integer.RelOp) := Instr.numeric (.rel .i32 op)
private def eqz32 := Instr.numeric (.eqz .i32)
private def zeroExtend := Instr.numeric (.extendI32 false)
private def loadByte := Instr.memory (.load .i32 1 false 0 0)

private def toSmallSymbol : List Instr :=
  [get 6, i64 8, bin64 .shl, i64 14, bin64 .or]

private def characterTest : List Instr :=
  [i32 1, get 5, loadByte, tee 3, i32 95, rel32 .eq, .brIf 0, .drop]

private def testLetters : List Instr :=
  [get 3, i32 65, bin32 .sub, i32 255, bin32 .and, i32 26, rel32 .ltU, .brIf 1,
    get 3, i32 97, bin32 .sub, i32 255, bin32 .and, i32 26, rel32 .geU, .brIf 4,
    get 3, i32 59, bin32 .sub, .br 2]

private def selectDigitOrLetter : List Instr :=
  [get 3, i32 48, bin32 .sub, i32 255, bin32 .and, i32 10, rel32 .geU,
    .ite none testLetters [], get 3, i32 46, bin32 .sub, .br 1]

private def uppercaseCode : List Instr := [get 3, i32 53, bin32 .sub]

private def selectCode : List Instr :=
  characterTest ++ .block none selectDigitOrLetter :: uppercaseCode

private def advanceCharacter : List Instr :=
  [zeroExtend, i64 255, bin64 .and, get 6, i64 6, bin64 .shl, bin64 .or, set 6,
    get 4, i32 1, bin32 .sub, set 4, get 5, i32 1, bin32 .add, set 5, .br 0]

private def loopBody : List Instr :=
  toSmallSymbol ++ [get 4, eqz32, .brIf 2, .drop, .block (some .i32) selectCode] ++ advanceCharacter

private def initInline : List Instr :=
  [get 2, i32 9, rel32 .gtU, .brIf 0, get 2, set 4, get 1, set 5,
    .loop none loopBody, .unreachable]

private def externalSymbol : List Instr :=
  [get 1, zeroExtend, i64 32, bin64 .shl, i64 4, bin64 .or,
    get 2, zeroExtend, i64 32, bin64 .shl, i64 4, bin64 .or, .call 46]

private def writeSymbol : List Instr :=
  [set 6, get 0, i64 0, .memory (.store .i64 8 3 0),
    get 0, get 6, .memory (.store .i64 8 3 8)]

/-- Exact body of the release's symbol encoder f447. -/
def symbolBody : List Instr :=
  .block (some .i64) (.block none initInline :: externalSymbol) :: writeSymbol

def codeMatches : Nat → List Instr → List Instr → Bool
  | 0, _, _ => false
  | fuel + 1, expected, actual =>
    match expected, actual with
    | [], [] => true
    | .block expectedTy expected :: expectedTail, .block actualTy actual :: actualTail =>
      decide (actualTy = expectedTy) && codeMatches fuel expected actual &&
        codeMatches fuel expectedTail actualTail
    | .loop expectedTy expected :: expectedTail, .loop actualTy actual :: actualTail =>
      decide (actualTy = expectedTy) && codeMatches fuel expected actual &&
        codeMatches fuel expectedTail actualTail
    | .ite expectedTy expectedYes expectedNo :: expectedTail,
        .ite actualTy actualYes actualNo :: actualTail =>
      decide (actualTy = expectedTy) && codeMatches fuel expectedYes actualYes &&
        codeMatches fuel expectedNo actualNo && codeMatches fuel expectedTail actualTail
    | .br expected :: expectedTail, .br actual :: actualTail =>
      decide (actual = expected) && codeMatches fuel expectedTail actualTail
    | .ret :: expectedTail, .ret :: actualTail => codeMatches fuel expectedTail actualTail
    | expected :: expectedTail, actual :: actualTail =>
      ReceiptSubtraction.checksPrefix [expected] [actual] && codeMatches fuel expectedTail actualTail
    | _, _ => false

theorem code_matches {fuel : Nat} {expected actual : List Instr}
    (checked : codeMatches fuel expected actual = true) : actual = expected := by
  induction fuel generalizing expected actual with
  | zero =>
    contradiction
  | succ fuel ih =>
    simp only [codeMatches] at checked
    split at checked <;> subst_vars
    · rfl
    · simp only [Bool.and_eq_true] at checked
      obtain ⟨⟨kind, body⟩, tail⟩ := checked
      rw [of_decide_eq_true kind, ih body, ih tail]
    · simp only [Bool.and_eq_true] at checked
      obtain ⟨⟨kind, body⟩, tail⟩ := checked
      rw [of_decide_eq_true kind, ih body, ih tail]
    · simp only [Bool.and_eq_true] at checked
      obtain ⟨⟨⟨kind, yes⟩, no⟩, tail⟩ := checked
      rw [of_decide_eq_true kind, ih yes, ih no, ih tail]
    · obtain ⟨depth, tail⟩ := Bool.and_eq_true_iff.mp checked
      rw [of_decide_eq_true depth, ih tail]
    · rw [ih checked]
    · obtain ⟨header, tail⟩ := Bool.and_eq_true_iff.mp checked
      obtain ⟨suffix, head⟩ := ReceiptSubtraction.checked_has_prefix header
      have same := List.cons.inj head
      rw [same.1, ih tail]
    · contradiction

def controllerPauseSymbolChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 447 ∧
      (VM.functionType wasm 447).toOption = some ⟨#[.i32, .i32, .i32], none⟩) &&
    (wasm.functions[447 - wasm.imports.size]?).any (fun fn =>
      decide (fn.locals = #[(3, .i32), (1, .i64)]) && codeMatches 128 symbolBody fn.body)

theorem checked_symbol_body {wasm : Module} (checked : controllerPauseSymbolChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 447 ∧
      VM.functionType wasm 447 = .ok ⟨#[.i32, .i32, .i32], none⟩ ∧
      wasm.functions[447 - wasm.imports.size]? = some fn ∧
      fn.locals = #[(3, .i32), (1, .i64)] ∧ fn.body = symbolBody := by
  obtain ⟨abi, body⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm 447 = .ok ⟨#[.i32, .i32, .i32], none⟩ := by
    cases actual : VM.functionType wasm 447 <;> simp_all [Except.toOption]
  cases found : wasm.functions[447 - wasm.imports.size]? with
  | none => simp [found] at body
  | some fn =>
    have accepted : (decide (fn.locals = #[(3, .i32), (1, .i64)]) &&
        codeMatches 128 symbolBody fn.body) = true := by simpa [found] using body
    obtain ⟨locals, code⟩ := Bool.and_eq_true_iff.mp accepted
    exact ⟨fn, defined, signature, rfl, of_decide_eq_true locals, code_matches code⟩

def takeSteps (step : VM.State σ → VM.Step σ) : Nat → VM.State σ → Option (VM.State σ)
  | 0, state => some state
  | count + 1, state =>
    match step state with
    | .next next => takeSteps step count next
    | .done .. => none

theorem steps_advance {step : VM.State σ → VM.Step σ} {before after : VM.State σ} {count : Nat}
    (ran : takeSteps step count before = some after) : VM.Advances step before after := by
  induction count generalizing before with
  | zero => cases Option.some.inj ran; exact .refl
  | succ count ih =>
    cases transition : step before with
    | next next => exact .next transition (ih (by simpa [takeSteps, transition] using ran))
    | done _ _ => simp [takeSteps, transition] at ran

private abbrev frame := @ReceiptSubtraction.frame

def locals (destination : BitVec 32) (character count cursor : BitVec 32)
    (contents : BitVec 64) : Array Value :=
  #[.i32 destination, .i32 22016, .i32 6, .i32 character, .i32 count, .i32 cursor, .i64 contents]

/-- Entry f447 receives an output pointer plus the released pause literal's
    fixed memory address and character count. -/
def entryState (state : VM.State σ) (destination : BitVec 32) : VM.State σ :=
  {state with frame := { result := none, locals := locals destination 0 0 0 0, code := symbolBody }}

private def loopState (state : VM.State σ) (destination : BitVec 32)
    (character count cursor : BitVec 32) (contents : BitVec 64) : VM.State σ :=
  {state with frame := {
    result := none
    locals := locals destination character count cursor contents
    code := loopBody
    labels := [⟨.loop loopBody, none, [], [.unreachable]⟩,
      ⟨.block, none, [], externalSymbol⟩, ⟨.block, some .i64, [], writeSymbol⟩] }}

private def afterByte : List Instr :=
  characterTest.drop 3 ++ .block none selectDigitOrLetter :: uppercaseCode

private def byteState (state : VM.State σ) (destination : BitVec 32)
    (character count cursor : BitVec 32) (contents : BitVec 64) :
    VM.State σ :=
  let loop := loopState state destination character count cursor contents
  {loop with frame := {
    loop.frame with
    labels := ⟨.block, some .i32, [], advanceCharacter⟩ :: loop.frame.labels
    code := loadByte :: afterByte
    stack := [.i32 cursor, .i32 1] }}

private theorem advance_to_byte (module : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (destination character count cursor : BitVec 32) (contents : BitVec 64)
    (nonempty : Integer.evalEqz count = 0) :
    VM.Advances (VM.step module callback limits)
      (loopState state destination character count cursor contents)
      (byteState state destination character count cursor contents) := by
  let step := VM.step module callback limits
  let loop := loopState state destination character count cursor contents
  let remaining := loopBody.drop 7
  let symbol := (contents <<< 8) ||| 14
  let test := frame loop loop.frame.locals remaining [.i32 (Integer.evalEqz count), .i64 symbol]
  have reaches : VM.Advances step loop test := steps_advance (count := 7) rfl
  have advances : VM.Advances step test (byteState state destination character count cursor contents) := by
    dsimp only [test]
    rw [nonempty]
    exact steps_advance (count := 5) rfl
  exact reaches.trans advances

private theorem load_character (module : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (destination character count cursor : BitVec 32) (contents : BitVec 64)
    (memory : MemoryState) (byte : BitVec 32) (visible : state.inst.memory = some memory)
    (read : Memory.loadU 32 1 memory.bytes cursor 0 = .ok byte) :
    VM.step module callback limits (byteState state destination character count cursor contents) =
      .next (frame (byteState state destination character count cursor contents)
        (locals destination character count cursor contents) afterByte [.i32 byte, .i32 1]) := by
  let current := byteState state destination character count cursor contents
  exact ReceiptSubtraction.step_load_i32 module callback limits current memory cursor 0 1 0
    byte [.i32 1] afterByte (by decide) visible read

/-- The six characters at f448's initialized literal address. A separate
    runner checks their input Wasm data and initialization. -/
structure PauseBytes (memory : MemoryState) : Prop where
  capitalP : Memory.loadU 32 1 memory.bytes 22016 0 = .ok 80
  lowerA : Memory.loadU 32 1 memory.bytes 22017 0 = .ok 97
  lowerU : Memory.loadU 32 1 memory.bytes 22018 0 = .ok 117
  lowerS : Memory.loadU 32 1 memory.bytes 22019 0 = .ok 115
  lowerE : Memory.loadU 32 1 memory.bytes 22020 0 = .ok 101
  lowerD : Memory.loadU 32 1 memory.bytes 22021 0 = .ok 100

def beforeSymbolWrites (state : VM.State σ) (destination : BitVec 32) : VM.State σ :=
  {state with frame := {
    result := none
    locals := locals destination 100 0 22022 0x6e6eb8aa9
    code := writeSymbol
    stack := [.i64 PauseKeyVector.pausedSymbolWire] }}

private theorem encode_pause_chars (module : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (destination : BitVec 32) (memory : MemoryState)
    (visible : state.inst.memory = some memory) (read : PauseBytes memory) :
    VM.Advances (VM.step module callback limits) (entryState state destination)
      (beforeSymbolWrites state destination) := by
  let step := VM.step module callback limits
  let loop := loopState state destination
  let init := loop 0 6 22016 0
  let iterA := loop 80 5 22017 27
  let iterU := loop 97 4 22018 1766
  let iterS := loop 117 3 22019 113082
  let iterE := loop 115 2 22020 7237304
  let iterD := loop 101 1 22021 463187498
  let done := loop 100 0 22022 0x6e6eb8aa9
  have enters : VM.Advances step (entryState state destination) init := steps_advance (count := 11) rfl
  have passP : VM.Advances step init iterA := by
    exact (advance_to_byte module callback limits state destination 0 6 22016 0 rfl).trans
      (.next (load_character module callback limits state destination 0 6 22016 0 memory 80 visible read.capitalP)
        (steps_advance (count := 43) rfl))
  have passA : VM.Advances step iterA iterU := by
    exact (advance_to_byte module callback limits state destination 80 5 22017 27 rfl).trans
      (.next (load_character module callback limits state destination 80 5 22017 27 memory 97 visible read.lowerA)
        (steps_advance (count := 51) rfl))
  have passU : VM.Advances step iterU iterS := by
    exact (advance_to_byte module callback limits state destination 97 4 22018 1766 rfl).trans
      (.next (load_character module callback limits state destination 97 4 22018 1766 memory 117 visible read.lowerU)
        (steps_advance (count := 51) rfl))
  have passS : VM.Advances step iterS iterE := by
    exact (advance_to_byte module callback limits state destination 117 3 22019 113082 rfl).trans
      (.next (load_character module callback limits state destination 117 3 22019 113082 memory 115 visible read.lowerS)
        (steps_advance (count := 51) rfl))
  have passE : VM.Advances step iterE iterD := by
    exact (advance_to_byte module callback limits state destination 115 2 22020 7237304 rfl).trans
      (.next (load_character module callback limits state destination 115 2 22020 7237304 memory 101 visible read.lowerE)
        (steps_advance (count := 51) rfl))
  have passD : VM.Advances step iterD done := by
    exact (advance_to_byte module callback limits state destination 101 1 22021 463187498 rfl).trans
      (.next (load_character module callback limits state destination 101 1 22021 463187498 memory 100 visible read.lowerD)
        (steps_advance (count := 51) rfl))
  have returns : VM.Advances step done (beforeSymbolWrites state destination) :=
    steps_advance (count := 8) rfl
  exact enters.trans (passP.trans (passA.trans (passU.trans (passS.trans (passE.trans (passD.trans returns))))))

/-- Decode the exact six memory bytes through the released Controller f447.
    Its stack holds the canonical encoded Paused symbol at the writeback. -/
theorem loaded_pause_symbol_packs_inline_word {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol) (checked : controllerPauseSymbolChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (destination : BitVec 32) (memory : MemoryState) (visible : state.inst.memory = some memory)
    (read : PauseBytes memory) :
    (∃ fn, artifact.core.functions[447 - artifact.core.imports.size]? = some fn ∧
       fn.body = symbolBody) ∧
    VM.Advances (VM.step artifact.core callback limits) (entryState state destination)
      (beforeSymbolWrites state destination) := by
  obtain ⟨fn, _, _, found, _, body⟩ := checked_symbol_body checked
  exact ⟨⟨fn, found, body⟩, encode_pause_chars artifact.core callback limits state destination memory visible read⟩

theorem store_word_fits (memory : Memory.LinearMemory) (pointer offset : BitVec 32)
    (word : BitVec 64) (fits : Memory.effectiveAddress pointer offset + 8 ≤ memory.size) :
    ∃ updated, Memory.store memory pointer offset 8 word = .ok updated := by
  unfold Memory.store
  rw [ite_eq_left fits]
  exact ⟨_, rfl⟩

/-- The checked symbol encoder writes the successful tagged record and
    returns to the saved caller without a Host call. Its scratch writes
    preserve the instance state outside the two eight-byte writes. -/
theorem loaded_pause_symbol_writes_record {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol) (checked : controllerPauseSymbolChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (destination : BitVec 32) (memory : MemoryState) (caller : VM.Frame) (callers : List VM.Frame)
    (saved : state.callers = caller :: callers)
    (visible : state.inst.memory = some memory) (read : PauseBytes memory)
    (capacity : destination.toNat + 16 ≤ memory.bytes.size) :
    ∃ lowBytes allBytes,
      Memory.store memory.bytes destination 0 8 (0#64) = .ok lowBytes ∧
      Memory.store lowBytes destination 8 8 PauseKeyVector.pausedSymbolWire = .ok allBytes ∧
      VM.Advances (VM.step artifact.core callback limits) (entryState state destination)
        {state with
          frame := caller
          callers
          inst := {state.inst with memory := some {memory with bytes := allBytes}}} := by
  let step := VM.step artifact.core callback limits
  have packed := (loaded_pause_symbol_packs_inline_word artifact checked callback limits
      state destination memory visible read).2
  have lowFits : Memory.effectiveAddress destination 0 + 8 ≤ memory.bytes.size := by
    change destination.toNat + 8 ≤ memory.bytes.size
    omega
  obtain ⟨lowBytes, writeLow⟩ := store_word_fits memory.bytes destination 0 0 lowFits
  have lowSize : lowBytes.size = memory.bytes.size := (Memory.store_spec writeLow).1
  have highFits : Memory.effectiveAddress destination 8 + 8 ≤ lowBytes.size := by
    change destination.toNat + 16 ≤ lowBytes.size
    omega
  obtain ⟨allBytes, writeHigh⟩ :=
    store_word_fits lowBytes destination 8 PauseKeyVector.pausedSymbolWire highFits
  let enc := beforeSymbolWrites state destination
  let adjusted := locals destination 100 0 22022 PauseKeyVector.pausedSymbolWire
  let highCode := writeSymbol.drop 4
  let low := frame enc adjusted (.memory (.store .i64 8 3 0) :: highCode) [.i64 0, .i32 destination]
  let lowDone := frame {enc with inst := {enc.inst with memory := some {memory with bytes := lowBytes}}}
    adjusted highCode []
  have atLow : VM.Advances step enc low := steps_advance (count := 3) rfl
  have lowStep : step low = .next lowDone :=
    ReceiptSubtraction.step_store_i64 artifact.core callback limits (frame enc adjusted []) memory destination 0
      0 lowBytes highCode visible writeLow
  let high := frame lowDone adjusted [.memory (.store .i64 8 3 8)] [.i64 PauseKeyVector.pausedSymbolWire,
    .i32 destination]
  have atHigh : VM.Advances step lowDone high := steps_advance (count := 2) rfl
  let highDone := {lowDone with
    inst := {lowDone.inst with memory := some {memory with bytes := allBytes}}
    frame := {lowDone.frame with code := [], stack := []}}
  have visibleLow : lowDone.inst.memory = some {memory with bytes := lowBytes} := rfl
  have highStep : step high = .next highDone := by
    have evaluated := ReceiptSubtraction.step_store_i64 artifact.core callback limits lowDone
      {memory with bytes := lowBytes} destination 8 PauseKeyVector.pausedSymbolWire allBytes []
      visibleLow writeHigh
    exact evaluated
  let restored := {state with
    frame := caller
    callers
    inst := {state.inst with memory := some {memory with bytes := allBytes}}}
  have returns : step highDone = .next restored := by
    simp only [highDone, lowDone, enc, beforeSymbolWrites, restored, ReceiptSubtraction.frame, saved]
    rfl
  exact ⟨lowBytes, allBytes, writeLow, writeHigh,
    packed.trans (atLow.trans (.next lowStep (atHigh.trans (.next highStep (.next returns .refl)))))⟩

end LendingController.PauseSymbol

#audit_soroban_theorem LendingController.PauseSymbol.checked_symbol_body
#audit_soroban_theorem LendingController.PauseSymbol.loaded_pause_symbol_packs_inline_word
#audit_soroban_theorem LendingController.PauseSymbol.loaded_pause_symbol_writes_record
