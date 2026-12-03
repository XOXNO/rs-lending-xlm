import SorobanLean.Wasm.Execution

namespace LendingSupply.ReceiptSubtraction

open SorobanLean.Wasm

private def borrowWord (post pre : BitVec 64) : BitVec 64 :=
  (Integer.evalRel .ltU post pre).setWidth 64

def highWord (postHi postLo preHi preLo : BitVec 64) : BitVec 64 :=
  postHi - preHi - borrowWord postLo preLo

private theorem limbs_sub (ph pl qh ql : BitVec 64) :
    highWord ph pl qh ql ++ (pl - ql) = (ph ++ pl) - (qh ++ ql) := by
  apply BitVec.eq_of_toNat_eq
  have phBound := ph.isLt
  have plBound := pl.isLt
  have qhBound := qh.isLt
  have qlBound := ql.isLt
  by_cases borrowed : pl.toNat < ql.toNat
  · have bit : pl.ult ql = true := by simpa [BitVec.ult] using borrowed
    simp only [highWord, borrowWord, Integer.evalRel, bit, BitVec.toNat_append_eq_mul_add, BitVec.toNat_sub,
      show (((BitVec.ofBool true).setWidth 32).setWidth 64).toNat = 1 from rfl]
    omega
  · have bit : pl.ult ql = false := by simpa [BitVec.ult] using borrowed
    simp only [highWord, borrowWord, Integer.evalRel, bit, BitVec.toNat_append_eq_mul_add, BitVec.toNat_sub,
      show (((BitVec.ofBool false).setWidth 32).setWidth 64).toNat = 0 from rfl]
    omega

private theorem msb_negative (x : BitVec w) : x.msb = decide (x.toInt < 0) := by
  cases h : x.msb with
  | false => simp [Int.not_lt_of_ge (BitVec.toInt_nonneg_of_msb_false h)]
  | true => simp [BitVec.toInt_neg_of_msb_true h]

private theorem overflow_sign_check (post pre : BitVec 128) :
    ((post.msb ^^ pre.msb) && (post.msb ^^ (post - pre).msb)) = post.ssubOverflow pre := by
  rw [msb_negative post, msb_negative pre, msb_negative (post - pre), BitVec.toInt_sub]
  let diff := post.toInt - pre.toInt
  have xlo := BitVec.le_toInt post
  have xhi := BitVec.toInt_lt (x := post)
  have ylo := BitVec.le_toInt pre
  have yhi := BitVec.toInt_lt (x := pre)
  change ((decide (post.toInt < 0) ^^ decide (pre.toInt < 0)) &&
    (decide (post.toInt < 0) ^^ decide (diff.bmod (2^128) < 0))) =
      (decide ((2^127 : Int) ≤ diff) || decide (diff < -(2^127 : Int)))
  by_cases low : diff < -(2^127 : Int)
  · have xneg : post.toInt < 0 := by dsimp [diff] at low; omega
    have ynonneg : ¬pre.toInt < 0 := by dsimp [diff] at low; omega
    have wrap : diff.bmod (2^128) = diff + ((2^128 : Nat) : Int) := by
      rw [← Int.add_bmod_right diff (2^128)]
      apply Int.bmod_eq_of_le <;> dsimp [diff] <;> omega
    have nonneg : ¬ diff.bmod (2^128) < 0 := by rw [wrap]; dsimp [diff]; omega
    simp [xneg, ynonneg, nonneg] <;> omega
  · by_cases high : (2^127 : Int) ≤ diff
    · have xnonneg : ¬post.toInt < 0 := by dsimp [diff] at high; omega
      have yneg : pre.toInt < 0 := by dsimp [diff] at high; omega
      have wrap : diff.bmod (2^128) = diff - ((2^128 : Nat) : Int) := by
        rw [← Int.sub_bmod_right diff (2^128)]
        apply Int.bmod_eq_of_le <;> dsimp [diff] <;> omega
      have neg : diff.bmod (2^128) < 0 := by rw [wrap]; dsimp [diff]; omega
      simp [xnonneg, yneg, neg] <;> omega
    · have exactDiff : diff.bmod (2^128) = diff :=
        Int.bmod_eq_of_le (by omega) (by omega)
      rw [exactDiff]
      by_cases xneg : post.toInt < 0 <;> by_cases yneg : pre.toInt < 0
      · simp [xneg, yneg] <;> omega
      · have neg : diff < 0 := by dsimp [diff]; omega
        simp [xneg, yneg, neg] <;> omega
      · have nonneg : ¬diff < 0 := by dsimp [diff]; omega
        simp [xneg, yneg, nonneg] <;> omega
      · simp [xneg, yneg] <;> omega

private def signMask (postHi postLo preHi preLo : BitVec 64) : BitVec 64 :=
  (preHi ^^^ postHi) &&& (postHi ^^^ highWord postHi postLo preHi preLo)

private theorem high_word_sign (high low : BitVec 64) : (high ++ low).msb = high.msb :=
  BitVec.msb_append

private theorem sign_mask_overflow (postHi postLo preHi preLo : BitVec 64) :
    (signMask postHi postLo preHi preLo).msb = (postHi ++ postLo).ssubOverflow (preHi ++ preLo) := by
  have highSign := congrArg BitVec.msb (limbs_sub postHi postLo preHi preLo)
  change (highWord postHi postLo preHi preLo ++ (postLo - preLo)).msb = _ at highSign
  rw [high_word_sign] at highSign
  simp only [signMask, BitVec.msb_and, BitVec.msb_xor, highSign]
  simpa [high_word_sign, Bool.xor_comm] using overflow_sign_check (postHi ++ postLo) (preHi ++ preLo)

/-- The Controller's two-word subtraction implements the exact wrapping result
    and signed overflow predicate of a single 128-bit subtraction. -/
theorem subtraction_matches_i128 (postHi postLo preHi preLo : BitVec 64) :
    highWord postHi postLo preHi preLo ++ (postLo - preLo) =
      (postHi ++ postLo) - (preHi ++ preLo) ∧
    Integer.evalRel .ltS (signMask postHi postLo preHi preLo) 0 =
      (BitVec.ofBool ((postHi ++ postLo).ssubOverflow (preHi ++ preLo))).setWidth 32 := by
  refine ⟨limbs_sub postHi postLo preHi preLo, ?_⟩
  rw [← sign_mask_overflow, msb_negative]
  have signedComparison : (signMask postHi postLo preHi preLo).slt 0 =
      decide ((signMask postHi postLo preHi preLo).toInt < 0) := by
    by_cases negative : (signMask postHi postLo preHi preLo).toInt < 0
    · have yes : (signMask postHi postLo preHi preLo).slt 0 := BitVec.slt_iff_toInt_lt.mpr (by simpa using negative)
      rw [yes, decide_eq_true negative]
    · have no : ¬ (signMask postHi postLo preHi preLo).slt 0 := by
        simpa [BitVec.slt_iff_toInt_lt] using negative
      rw [Bool.not_eq_true] at no
      rw [no, decide_eq_false negative]
  simp only [Integer.evalRel, signedComparison]

private def readHigh : MemoryOp := .load .i64 8 false 3 8
private def readLow : MemoryOp := .load .i64 8 false 3 0

private def beforeHighLoad : List Instr := [.localGet 9, .localGet 7]

private def beforeLowLoad : List Instr :=
  [.localTee 1, .numeric (.bin .i64 .xor), .localGet 1, .localGet 1, .localGet 9,
     .numeric (.bin .i64 .sub), .localGet 7]

private def beforeOverflowBranch : List Instr :=
  [.localTee 2, .localGet 8, .numeric (.rel .i64 .ltU), .numeric (.extendI32 false),
    .numeric (.bin .i64 .sub), .localTee 3, .numeric (.bin .i64 .xor),
    .numeric (.bin .i64 .and), .const (.i64 0), .numeric (.rel .i64 .ltS)]

def calculation : List Instr :=
  beforeHighLoad ++ [.memory readHigh] ++ beforeLowLoad ++ [.memory readLow] ++ beforeOverflowBranch

structure Input where
  resultPtr : BitVec 32
  token : BitVec 64
  payer : BitVec 64
  pool : BitVec 64
  amountLow : BitVec 64
  amountHigh : BitVec 64
  inputError : BitVec 32
  balancePtr : BitVec 32
  preLow : BitVec 64
  preHigh : BitVec 64

def Input.locals (input : Input) : Array Value :=
  #[.i32 input.resultPtr, .i64 input.token, .i64 input.payer, .i64 input.pool,
    .i64 input.amountLow, .i64 input.amountHigh, .i32 input.inputError, .i32 input.balancePtr,
    .i64 input.preLow, .i64 input.preHigh]

def Input.afterCalculation (input : Input) (postHi postLo : BitVec 64) : Array Value :=
  let locals := (input.locals.setIfInBounds 1 (.i64 postHi)).setIfInBounds 2 (.i64 postLo)
  locals.setIfInBounds 3 (.i64 (highWord postHi postLo input.preHigh input.preLow))

def frame (state : VM.State σ) (locals : Array Value) (code : List Instr)
    (stack : List Value := []) : VM.State σ :=
  { state with frame := { state.frame with locals, code, stack } }

private def takeSteps (step : VM.State σ → VM.Step σ) : Nat → VM.State σ → Option (VM.State σ)
  | 0, state => some state
  | count + 1, state =>
    match step state with
    | .next next => takeSteps step count next
    | .done .. => none

private theorem steps_advance {step : VM.State σ → VM.Step σ} {before after : VM.State σ}
    {count : Nat} (ran : takeSteps step count before = some after) : VM.Advances step before after := by
  induction count generalizing before with
  | zero => cases Option.some.inj ran; exact .refl
  | succ count ih =>
    cases one : step before with
    | next next => exact .next one (ih (by simpa [takeSteps, one] using ran))
    | done _ _ => simp [takeSteps, one] at ran

private theorem steps_append {step : VM.State σ → VM.Step σ} {before middle after : VM.State σ}
    {left right : Nat} (first : takeSteps step left before = some middle)
    (second : takeSteps step right middle = some after) :
    takeSteps step (left + right) before = some after := by
  induction left generalizing before with
  | zero => cases Option.some.inj first; simpa using second
  | succ count ih =>
    rw [Nat.succ_add, takeSteps]
    cases one : step before with
    | next next => exact ih (by simpa [takeSteps, one] using first)
    | done _ _ => simp [takeSteps, one] at first

theorem step_load_i64_aligned (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32) (align : Nat) (word : BitVec 64)
    (stack : List Value) (rest : List Instr) (visible : state.inst.memory = some memory)
    (valid : Operands.validLoad .i64 8 align false)
    (loaded : Memory.loadU 64 8 memory.bytes pointer offset = .ok word) :
    VM.step module host limits
      { state with frame := { state.frame with
        code := .memory (.load .i64 8 false align offset) :: rest, stack := .i32 pointer :: stack } } =
      .next { state with frame := { state.frame with code := rest, stack := .i64 word :: stack } } := by
  let operation := MemoryOp.load .i64 8 false align offset
  have evaluated : Operands.evalMemory operation state.inst.memory (.i32 pointer :: stack) =
      .ok (state.inst.memory, .i64 word :: stack) := by
    rw [visible, Operands.load_step memory pointer offset .i64 8 align false stack valid]
    change (do
      let bits ← (Memory.loadU 64 8 memory.bytes pointer offset).mapError Trap.memory
      pure (some memory, Value.i64 bits :: stack)) = _
    rw [loaded]
    rfl
  let before := { state with frame := { state.frame with
    code := .memory operation :: rest, stack := .i32 pointer :: stack } }
  let execution : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory operation state.inst.memory (.i32 pointer :: stack)
    return .next { state with inst := { state.inst with memory }, frame := { state.frame with code := rest, stack } }
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [evaluated]
  cases state with
  | mk frame callers inst live => cases inst; rfl

theorem step_load_i64 (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32) (word : BitVec 64)
    (stack : List Value) (rest : List Instr) (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 64 8 memory.bytes pointer offset = .ok word) :
    VM.step module host limits
      { state with frame := { state.frame with
        code := .memory (.load .i64 8 false 3 offset) :: rest, stack := .i32 pointer :: stack } } =
      .next { state with frame := { state.frame with code := rest, stack := .i64 word :: stack } } :=
  step_load_i64_aligned module host limits state memory pointer offset 3 word stack rest visible (by decide) loaded

theorem step_load_i32 (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32)
    (width align : Nat) (word : BitVec 32) (stack : List Value) (rest : List Instr)
    (valid : Operands.validLoad .i32 width align false) (visible : state.inst.memory = some memory)
    (loaded : Memory.loadU 32 width memory.bytes pointer offset = .ok word) :
    let op := MemoryOp.load .i32 width false align offset
    VM.step module host limits
      { state with frame := { state.frame with code := .memory op :: rest, stack := .i32 pointer :: stack } } =
      .next { state with frame := { state.frame with code := rest, stack := .i32 word :: stack } } := by
  intro op
  have evaluated : Operands.evalMemory op state.inst.memory (.i32 pointer :: stack) =
      .ok (state.inst.memory, .i32 word :: stack) := by
    rw [visible, Operands.load_step memory pointer offset .i32 width align false stack valid]
    change ((Memory.loadU 32 width memory.bytes pointer offset).mapError Trap.memory).map
      (fun bits => (some memory, Value.i32 bits :: stack)) = _
    rw [loaded]
    rfl
  let before := { state with frame := { state.frame with
    code := .memory op :: rest, stack := .i32 pointer :: stack } }
  let execution : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory op state.inst.memory (.i32 pointer :: stack)
    return .next { state with
      inst := { state.inst with memory }
      frame := { state.frame with code := rest, stack } }
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [evaluated]
  cases state with
  | mk frame callers inst live => cases inst; rfl

/-- From the two balance words in memory, the Controller's WASM reaches its
    overflow branch with exactly the checked i128 predicate. The locals used
    by the success stores contain the corresponding wrapped difference. -/
theorem advances_to_overflow_branch (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (input : Input) (memory : MemoryState) (postHi postLo : BitVec 64)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (loadedHigh : Memory.loadU 64 8 memory.bytes input.balancePtr 8 = .ok postHi)
    (loadedLow : Memory.loadU 64 8 memory.bytes input.balancePtr 0 = .ok postLo) :
    let locals := input.afterCalculation postHi postLo
    let overflow := (postHi ++ postLo).ssubOverflow (input.preHigh ++ input.preLow)
    VM.Advances (VM.step module host limits)
      (frame state input.locals (calculation ++ .brIf 1 :: rest))
      (frame state locals (.brIf 1 :: rest) [.i32 ((BitVec.ofBool overflow).setWidth 32)]) := by
  intro locals overflow
  let step := VM.step module host limits
  let afterLowCode := beforeOverflowBranch ++ (.brIf 1 :: rest)
  let afterHighCode := beforeLowLoad ++ (.memory readLow :: afterLowCode)
  let afterHighLocals := input.locals.setIfInBounds 1 (.i64 postHi)
  let left : List Value := [.i64 input.preHigh]
  let withDifference : List Value := [.i64 (postHi - input.preHigh), .i64 postHi, .i64 (input.preHigh ^^^ postHi)]
  have enter : takeSteps step 2 (frame state input.locals (calculation ++ .brIf 1 :: rest)) =
      some (frame state input.locals (.memory readHigh :: afterHighCode) (.i32 input.balancePtr :: left)) := rfl
  have highStep : step (frame state input.locals (.memory readHigh :: afterHighCode) (.i32 input.balancePtr :: left)) =
      .next (frame state input.locals afterHighCode (.i64 postHi :: left)) :=
    step_load_i64 module host limits (frame state input.locals []) memory input.balancePtr 8
      postHi left afterHighCode visible loadedHigh
  have high : takeSteps step 1
      (frame state input.locals (.memory readHigh :: afterHighCode) (.i32 input.balancePtr :: left)) =
        some (frame state input.locals afterHighCode (.i64 postHi :: left)) := by
    rw [takeSteps, highStep]
    rfl
  have highMath : takeSteps step 7 (frame state input.locals afterHighCode (.i64 postHi :: left)) =
      some (frame state afterHighLocals (.memory readLow :: afterLowCode) (.i32 input.balancePtr :: withDifference)) := rfl
  have lowStep : step
      (frame state afterHighLocals (.memory readLow :: afterLowCode) (.i32 input.balancePtr :: withDifference)) =
        .next (frame state afterHighLocals afterLowCode (.i64 postLo :: withDifference)) :=
    step_load_i64 module host limits (frame state afterHighLocals []) memory input.balancePtr 0
      postLo withDifference afterLowCode visible loadedLow
  have low : takeSteps step 1
      (frame state afterHighLocals (.memory readLow :: afterLowCode) (.i32 input.balancePtr :: withDifference)) =
        some (frame state afterHighLocals afterLowCode (.i64 postLo :: withDifference)) := by
    rw [takeSteps, lowStep]
    rfl
  have lowMath : takeSteps step 10 (frame state afterHighLocals afterLowCode (.i64 postLo :: withDifference)) =
      some (frame state locals (.brIf 1 :: rest)
        [.i32 (Integer.evalRel .ltS (signMask postHi postLo input.preHigh input.preLow) 0)]) := rfl
  have sign := (subtraction_matches_i128 postHi postLo input.preHigh input.preLow).2
  rw [sign] at lowMath
  exact steps_advance (steps_append enter (steps_append high (steps_append highMath (steps_append low lowMath))))

private def storeLow : MemoryOp := .store .i64 8 3 0
private def storeHigh : MemoryOp := .store .i64 8 3 8

private def pushLow : List Instr := [.localGet 0, .localGet 2, .localGet 8, .numeric (.bin .i64 .sub)]
private def pushHigh : List Instr := [.localGet 0, .localGet 3]

def writeback : List Instr := pushLow ++ [.memory storeLow] ++ pushHigh ++ [.memory storeHigh]

theorem step_store_i64_aligned (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32) (align : Nat) (word : BitVec 64)
    (bytes : Memory.LinearMemory) (tail : List Value) (rest : List Instr) (visible : state.inst.memory = some memory)
    (valid : Operands.validAccess .i64 8 align)
    (written : Memory.store memory.bytes pointer offset 8 word = .ok bytes) :
    VM.step module host limits
      { state with frame := { state.frame with
        code := .memory (.store .i64 8 align offset) :: rest, stack := (.i64 word :: .i32 pointer :: tail) } } =
      .next { state with
        inst := { state.inst with memory := some { memory with bytes } }
        frame := { state.frame with code := rest, stack := tail } } := by
  let operation := MemoryOp.store .i64 8 align offset
  have evaluated : Operands.evalMemory operation state.inst.memory (.i64 word :: .i32 pointer :: tail) =
      .ok (some { memory with bytes }, tail) := by
    rw [visible]
    simp only [operation, Operands.evalMemory, valid]
    change (do
      let contents ← (Memory.store memory.bytes pointer offset 8 word).mapError Trap.memory
      pure (some { memory with bytes := contents }, tail)) = _
    rw [written]
    rfl
  let before := { state with frame := { state.frame with
    code := .memory operation :: rest, stack := (.i64 word :: .i32 pointer :: tail) } }
  let execution : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory operation state.inst.memory (.i64 word :: .i32 pointer :: tail)
    return .next { state with inst := { state.inst with memory }, frame := { state.frame with code := rest, stack } }
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [evaluated]
  rfl

theorem step_store_i64_with_tail (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32) (word : BitVec 64)
    (bytes : Memory.LinearMemory) (tail : List Value) (rest : List Instr) (visible : state.inst.memory = some memory)
    (written : Memory.store memory.bytes pointer offset 8 word = .ok bytes) :
    VM.step module host limits
      { state with frame := { state.frame with
        code := .memory (.store .i64 8 3 offset) :: rest, stack := (.i64 word :: .i32 pointer :: tail) } } =
      .next { state with
        inst := { state.inst with memory := some { memory with bytes } }
        frame := { state.frame with code := rest, stack := tail } } :=
  step_store_i64_aligned module host limits state memory pointer offset 3 word bytes tail rest visible (by decide) written

theorem step_store_i32_aligned (wasm : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset word : BitVec 32) (align : Nat)
    (bytes : Memory.LinearMemory) (tail : List Value) (rest : List Instr)
    (visible : state.inst.memory = some memory)
    (valid : Operands.validAccess .i32 4 align)
    (written : Memory.store memory.bytes pointer offset 4 word = .ok bytes) :
    VM.step wasm host limits
      {state with frame := {state.frame with
        code := .memory (.store .i32 4 align offset) :: rest, stack := .i32 word :: .i32 pointer :: tail}} =
      .next {state with
        inst := {state.inst with memory := some {memory with bytes}}
        frame := {state.frame with code := rest, stack := tail}} := by
  let operation := MemoryOp.store .i32 4 align offset
  have evaluated : Operands.evalMemory operation state.inst.memory
      (.i32 word :: .i32 pointer :: tail) = .ok (some {memory with bytes}, tail) := by
    rw [visible]
    simp only [operation, Operands.evalMemory, valid]
    change (do
      let contents ← (Memory.store memory.bytes pointer offset 4 word).mapError Trap.memory
      pure (some {memory with bytes := contents}, tail)) = _
    rw [written]
    rfl
  let before := {state with frame := {state.frame with
    code := .memory operation :: rest, stack := .i32 word :: .i32 pointer :: tail}}
  let execution : Except Trap (VM.Step σ) := do
    let (nextMemory, nextStack) ← Operands.evalMemory operation state.inst.memory
      (.i32 word :: .i32 pointer :: tail)
    return .next {state with
      inst := {state.inst with memory := nextMemory}
      frame := {state.frame with code := rest, stack := nextStack}}
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [evaluated]
  rfl

theorem step_store_i32 (wasm : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset word : BitVec 32)
    (bytes : Memory.LinearMemory) (tail : List Value) (rest : List Instr)
    (visible : state.inst.memory = some memory)
    (written : Memory.store memory.bytes pointer offset 4 word = .ok bytes) :
    VM.step wasm host limits
      {state with frame := {state.frame with
        code := .memory (.store .i32 4 2 offset) :: rest, stack := .i32 word :: .i32 pointer :: tail}} =
      .next {state with
        inst := {state.inst with memory := some {memory with bytes}}
        frame := {state.frame with code := rest, stack := tail}} :=
  step_store_i32_aligned wasm host limits state memory pointer offset word 2 bytes tail rest visible (by decide) written

theorem step_store_i32_byte {σ : Type} (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset word : BitVec 32)
    (bytes : Memory.LinearMemory) (tail : List SorobanLean.Wasm.Value) (rest : List Instr)
    (visible : state.inst.memory = some memory)
    (written : Memory.store memory.bytes pointer offset 1 word = .ok bytes) :
    VM.step wasm callback limits
      {state with frame := {state.frame with
        code := .memory (.store .i32 1 0 offset) :: rest, stack := .i32 word :: .i32 pointer :: tail}} =
      .next {state with
        inst := {state.inst with memory := some {memory with bytes}}
        frame := {state.frame with code := rest, stack := tail}} := by
  let operation := MemoryOp.store .i32 1 0 offset
  have evaluated : Operands.evalMemory operation state.inst.memory
      (.i32 word :: .i32 pointer :: tail) = .ok (some {memory with bytes}, tail) := by
    rw [visible]
    change (do
      let contents ← (Memory.store memory.bytes pointer offset 1 word).mapError Trap.memory
      pure (some {memory with bytes := contents}, tail)) = _
    rw [written]
    rfl
  let before := {state with frame := {state.frame with
    code := .memory operation :: rest, stack := .i32 word :: .i32 pointer :: tail}}
  let execution : Except Trap (VM.Step σ) := do
    let (nextMemory, nextStack) ← Operands.evalMemory operation state.inst.memory
      (.i32 word :: .i32 pointer :: tail)
    return .next {state with
      inst := {state.inst with memory := nextMemory}
      frame := {state.frame with code := rest, stack := nextStack}}
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [evaluated]
  rfl


theorem step_store_i64 (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32) (word : BitVec 64)
    (bytes : Memory.LinearMemory) (rest : List Instr) (visible : state.inst.memory = some memory)
    (written : Memory.store memory.bytes pointer offset 8 word = .ok bytes) :
    VM.step module host limits
      { state with frame := { state.frame with
        code := .memory (.store .i64 8 3 offset) :: rest, stack := [.i64 word, .i32 pointer] } } =
      .next { state with
        inst := { state.inst with memory := some { memory with bytes } }
        frame := { state.frame with code := rest, stack := [] } } :=
  step_store_i64_with_tail module host limits state memory pointer offset word bytes [] rest visible written

/-- A non-overflowing subtraction advances past the branch and writes the low
    and high words of the exact i128 receipt to the result pointer. -/
theorem writes_checked_receipt (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (input : Input) (memory : MemoryState) (postHi postLo : BitVec 64)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (loadedHigh : Memory.loadU 64 8 memory.bytes input.balancePtr 8 = .ok postHi)
    (loadedLow : Memory.loadU 64 8 memory.bytes input.balancePtr 0 = .ok postLo)
    (bounds : input.resultPtr.toNat + 16 ≤ memory.bytes.size)
    (safe : (postHi ++ postLo).ssubOverflow (input.preHigh ++ input.preLow) = false) :
    let receipt := (postHi ++ postLo) - (input.preHigh ++ input.preLow)
    ∃ middle written,
      Memory.store memory.bytes input.resultPtr 0 8 (receipt.extractLsb' 0 64) = .ok middle ∧
      Memory.store middle input.resultPtr 8 8 (receipt.extractLsb' 64 64) = .ok written ∧
      VM.Advances (VM.step module host limits)
        (frame state input.locals (calculation ++ .brIf 1 :: writeback ++ rest))
        (frame { state with inst := { state.inst with memory := some { memory with bytes := written } } }
          (input.afterCalculation postHi postLo) rest) := by
  intro receipt
  let diffLow := postLo - input.preLow
  let diffHigh := highWord postHi postLo input.preHigh input.preLow
  have parts : diffHigh ++ diffLow = receipt := limbs_sub postHi postLo input.preHigh input.preLow
  have lowPart : receipt.extractLsb' 0 64 = diffLow := by rw [← parts, BitVec.extractLsb'_append_eq_right]
  have highPart : receipt.extractLsb' 64 64 = diffHigh := by rw [← parts, BitVec.extractLsb'_append_eq_left]
  obtain ⟨middle, lowStore⟩ : ∃ bytes, Memory.store memory.bytes input.resultPtr 0 8 diffLow = .ok bytes := by
    have fits : input.resultPtr.toNat + 8 ≤ memory.bytes.size := by omega
    exact ⟨Memory.writeBytes memory.bytes input.resultPtr.toNat (Memory.disassembleLE diffLow.toNat 8),
      by simp [Memory.store, Memory.effectiveAddress, fits]⟩
  obtain ⟨written, highStore⟩ : ∃ bytes, Memory.store middle input.resultPtr 8 8 diffHigh = .ok bytes := by
    have sameSize := (Memory.store_spec lowStore).1
    have fits : input.resultPtr.toNat + 8 + 8 ≤ middle.size := by omega
    exact ⟨Memory.writeBytes middle (input.resultPtr.toNat + 8) (Memory.disassembleLE diffHigh.toNat 8),
      by simp [Memory.store, Memory.effectiveAddress, fits]⟩
  refine ⟨middle, written, ?_, ?_, ?_⟩
  · rw [lowPart, lowStore]
  · rw [highPart, highStore]
  let locals := input.afterCalculation postHi postLo
  let step := VM.step module host limits
  let initial := frame state locals []
  let afterLow := { state with inst := { state.inst with memory := some { memory with bytes := middle } } }
  let afterHigh := { state with inst := { state.inst with memory := some { memory with bytes := written } } }
  let highCode := pushHigh ++ .memory storeHigh :: rest
  have advanced := advances_to_overflow_branch module host limits state input memory postHi postLo
    (writeback ++ rest) visible loadedHigh loadedLow
  dsimp only at advanced
  rw [safe] at advanced
  have enter : step (frame state locals (.brIf 1 :: writeback ++ rest) [.i32 0]) =
      .next (frame state locals (writeback ++ rest)) :=
    VM.branch_if_zero module host limits initial 1 (writeback ++ rest)
  have pushLowRan : takeSteps step 4 (frame state locals (writeback ++ rest)) =
      some (frame state locals (.memory storeLow :: highCode) [.i64 diffLow, .i32 input.resultPtr]) := rfl
  have low : step (frame state locals (.memory storeLow :: highCode) [.i64 diffLow, .i32 input.resultPtr]) =
      .next (frame afterLow locals highCode) :=
    step_store_i64 module host limits initial memory input.resultPtr 0 diffLow middle highCode visible lowStore
  have pushHighRan : takeSteps step 2 (frame afterLow locals highCode) =
      some (frame afterLow locals (.memory storeHigh :: rest) [.i64 diffHigh, .i32 input.resultPtr]) := rfl
  have high : step (frame afterLow locals (.memory storeHigh :: rest) [.i64 diffHigh, .i32 input.resultPtr]) =
      .next (frame afterHigh locals rest) :=
    step_store_i64 module host limits (frame afterLow locals []) { memory with bytes := middle }
      input.resultPtr 8 diffHigh written rest rfl highStore
  exact advanced.trans (.next enter ((steps_advance pushLowRan).trans
    (.next low ((steps_advance pushHighRan).trans (.next high .refl)))))

theorem load_matches_store {before after : Memory.LinearMemory} (pointer offset : BitVec 32)
    (word : BitVec 64) (fits : Memory.effectiveAddress pointer offset + 8 ≤ before.size)
    (stored : Memory.store before pointer offset 8 word = .ok after) :
    Memory.loadU 64 8 after pointer offset = .ok word := by
  have loaded := Memory.store_load_roundtrip before pointer offset 8 word
  rw [stored, ite_eq_left fits] at loaded
  change (Memory.load after pointer offset 8).map BitVec.toNat = _ at loaded
  have bound : word.toNat < 256^8 := word.isLt
  rw [Nat.mod_eq_of_lt bound] at loaded
  cases read : Memory.load after pointer offset 8 with
  | error trap => simp [read, Except.map] at loaded
  | ok result =>
    rw [read] at loaded
    have same : result = word := BitVec.eq_of_toNat_eq (Except.ok.inj loaded)
    subst result
    simp [Memory.loadU, read, Except.map]

private theorem read_slice_of_equal_bytes (before after : Memory.LinearMemory) (start : Nat)
    (beforeFits : start + 8 ≤ before.size) (afterFits : start + 8 ≤ after.size)
    (same : ∀ index, index < 8 → after[start + index]? = before[start + index]?) :
    Memory.readBytes after start 8 = Memory.readBytes before start 8 := by
  apply List.ext_getElem?
  intro index
  by_cases inside : index < 8
  · rw [Memory.readBytes_get afterFits inside, Memory.readBytes_get beforeFits inside, same index inside]
  · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length afterFits]; omega),
      List.getElem?_eq_none (by rw [Memory.readBytes_length beforeFits]; omega)]

theorem load_of_equal_bytes (before after : Memory.LinearMemory) (pointer offset : BitVec 32)
    (beforeFits : Memory.effectiveAddress pointer offset + 8 ≤ before.size)
    (afterFits : Memory.effectiveAddress pointer offset + 8 ≤ after.size)
    (same : ∀ index, index < 8 →
      after[Memory.effectiveAddress pointer offset + index]? = before[Memory.effectiveAddress pointer offset + index]?) :
    Memory.loadU 64 8 after pointer offset = Memory.loadU 64 8 before pointer offset := by
  have bytes := read_slice_of_equal_bytes before after (Memory.effectiveAddress pointer offset)
    beforeFits afterFits same
  simp [Memory.loadU, Memory.load, beforeFits, afterFits, bytes]

/-- Both adjacent 64-bit words survive writeback and are loadable in the same order. -/
theorem reads_written_words (before middle written : Memory.LinearMemory)
    (pointer : BitVec 32) (lo hi : BitVec 64) (bounds : pointer.toNat + 16 ≤ before.size)
    (low : Memory.store before pointer 0 8 lo = .ok middle)
    (high : Memory.store middle pointer 8 8 hi = .ok written) :
    Memory.loadU 64 8 written pointer 0 = .ok lo ∧
      Memory.loadU 64 8 written pointer 8 = .ok hi := by
  obtain ⟨middleSize, _, _⟩ := Memory.store_spec low
  obtain ⟨writtenSize, _, untouched⟩ := Memory.store_spec high
  have beforeLow : Memory.effectiveAddress pointer 0 + 8 ≤ before.size := by
    simp [Memory.effectiveAddress]; omega
  have middleLow : Memory.effectiveAddress pointer 0 + 8 ≤ middle.size := by omega
  have writtenLow : Memory.effectiveAddress pointer 0 + 8 ≤ written.size := by omega
  have middleHigh : Memory.effectiveAddress pointer 8 + 8 ≤ middle.size := by
    simp [Memory.effectiveAddress]; omega
  refine ⟨?_, load_matches_store pointer 8 _ middleHigh high⟩
  rw [load_of_equal_bytes middle written pointer 0 middleLow writtenLow]
  · exact load_matches_store pointer 0 _ beforeLow low
  · intro index fits
    apply untouched
    left
    simp [Memory.effectiveAddress]
    omega

theorem reads_written_receipt (before middle written : Memory.LinearMemory)
    (pointer : BitVec 32) (receipt : BitVec 128) (bounds : pointer.toNat + 16 ≤ before.size)
    (low : Memory.store before pointer 0 8 (receipt.extractLsb' 0 64) = .ok middle)
    (high : Memory.store middle pointer 8 8 (receipt.extractLsb' 64 64) = .ok written) :
    Memory.loadU 64 8 written pointer 0 = .ok (receipt.extractLsb' 0 64) ∧
      Memory.loadU 64 8 written pointer 8 = .ok (receipt.extractLsb' 64 64) :=
  reads_written_words before middle written pointer _ _ bounds low high

/-- The Controller's receipt and Pool action pointers refer to the same two
    words. Other steps may run in between if they preserve the receipt bytes. -/
theorem pool_amount_loads_after_receipt (base : BitVec 32)
    (written atEncoder : Memory.LinearMemory) (receipt : BitVec 128)
    (noWrap : base.toNat + 288 ≤ 2^32) (bounds : base.toNat + 288 ≤ written.size)
    (encoderBounds : base.toNat + 288 ≤ atEncoder.size)
    (preserved : ∀ index, base.toNat + 272 ≤ index → index < base.toNat + 288 →
      atEncoder[index]? = written[index]?)
    (low : Memory.loadU 64 8 written (base + 272) 0 = .ok (receipt.extractLsb' 0 64))
    (high : Memory.loadU 64 8 written (base + 272) 8 = .ok (receipt.extractLsb' 64 64)) :
    Memory.loadU 64 8 atEncoder (base + 256) 16 = .ok (receipt.extractLsb' 0 64) ∧
      Memory.loadU 64 8 atEncoder (base + 256) 24 = .ok (receipt.extractLsb' 64 64) := by
  have action : (base + 256).toNat = base.toNat + 256 := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change base.toNat + 256 < 2^32; omega)
  have result : (base + 272).toNat = base.toNat + 272 := by
    rw [BitVec.toNat_add]
    exact Nat.mod_eq_of_lt (by change base.toNat + 272 < 2^32; omega)
  have lowAction : Memory.effectiveAddress (base + 256) 16 = base.toNat + 272 := by
    rw [Memory.effectiveAddress, action]
    change base.toNat + 256 + 16 = base.toNat + 272
    omega
  have highAction : Memory.effectiveAddress (base + 256) 24 = base.toNat + 280 := by
    rw [Memory.effectiveAddress, action]
    change base.toNat + 256 + 24 = base.toNat + 280
    omega
  have lowResult : Memory.effectiveAddress (base + 272) 0 = base.toNat + 272 := by
    rw [Memory.effectiveAddress, result]
    rfl
  have highResult : Memory.effectiveAddress (base + 272) 8 = base.toNat + 280 := by
    rw [Memory.effectiveAddress, result]
    change base.toNat + 272 + 8 = base.toNat + 280
    omega
  constructor
  · rw [load_of_equal_bytes written atEncoder (base + 256) 16 (by rw [lowAction]; omega)
      (by rw [lowAction]; omega) (by intro index fits; rw [lowAction]; exact preserved _ (by omega) (by omega))]
    simpa only [Memory.loadU, Memory.load, lowAction, lowResult] using low
  · rw [load_of_equal_bytes written atEncoder (base + 256) 24 (by rw [highAction]; omega)
      (by rw [highAction]; omega) (by intro index fits; rw [highAction]; exact preserved _ (by omega) (by omega))]
    simpa only [Memory.loadU, Memory.load, highAction, highResult] using high

private def poolLow : MemoryOp := .load .i64 8 false 3 16
private def poolHigh : MemoryOp := .load .i64 8 false 3 24

private def poolPrepareLow : List Instr :=
  [.localGet 2, .const (.i32 8), .numeric (.bin .i32 .add), .localTee 3, .localGet 1]

def poolReadAmount : List Instr :=
  poolPrepareLow ++ [.memory poolLow, .localGet 1, .memory poolHigh]

def poolEncoderLocals (result argument scratch : BitVec 32) : Array Value :=
  #[.i32 result, .i32 argument, .i32 scratch, .i32 0, .i64 0, .i64 0, .i64 0]

/-- The Pool action serializer reads the amount as a low/high pair, and
    passes it in that order to the signed-128 Soroban value encoder. -/
theorem advances_to_pool_amount_encoder (module : Module) (host : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (result argument scratch : BitVec 32) (memory : MemoryState) (receipt : BitVec 128)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (loadedLow : Memory.loadU 64 8 memory.bytes argument 16 = .ok (receipt.extractLsb' 0 64))
    (loadedHigh : Memory.loadU 64 8 memory.bytes argument 24 = .ok (receipt.extractLsb' 64 64)) :
    let locals := poolEncoderLocals result argument scratch
    ∃ atEncoder, VM.Advances (VM.step module host limits)
        (frame state locals (poolReadAmount ++ .call 136 :: rest)) atEncoder ∧
      atEncoder.frame.code = .call 136 :: rest ∧
      atEncoder.frame.stack = [.i64 (receipt.extractLsb' 64 64), .i64 (receipt.extractLsb' 0 64), .i32 (scratch + 8)] ∧
      atEncoder.inst = state.inst ∧ atEncoder.host = state.host := by
  intro locals
  let step := VM.step module host limits
  let adjusted := locals.setIfInBounds 3 (.i32 (scratch + 8))
  let highRead := .memory poolHigh :: .call 136 :: rest
  let lowRead := .memory poolLow :: .localGet 1 :: highRead
  let startStack : List Value := [.i32 (scratch + 8)]
  let nextStack : List Value := [.i64 (receipt.extractLsb' 0 64), .i32 (scratch + 8)]
  let finalStack : List Value := [.i64 (receipt.extractLsb' 64 64), .i64 (receipt.extractLsb' 0 64), .i32 (scratch + 8)]
  have first : takeSteps step 5 (frame state locals (poolReadAmount ++ .call 136 :: rest)) =
      some (frame state adjusted lowRead (.i32 argument :: startStack)) := rfl
  have low : step (frame state adjusted lowRead (.i32 argument :: startStack)) =
      .next (frame state adjusted (.localGet 1 :: highRead) nextStack) :=
    step_load_i64 module host limits (frame state adjusted []) memory argument 16 _ startStack
      (.localGet 1 :: highRead) visible loadedLow
  have next : step (frame state adjusted (.localGet 1 :: highRead) nextStack) =
      .next (frame state adjusted highRead (.i32 argument :: nextStack)) := rfl
  have high : step (frame state adjusted highRead (.i32 argument :: nextStack)) =
      .next (frame state adjusted (.call 136 :: rest) finalStack) :=
    step_load_i64 module host limits (frame state adjusted []) memory argument 24 _ nextStack
      (.call 136 :: rest) visible loadedHigh
  exact ⟨frame state adjusted (.call 136 :: rest) finalStack,
    (steps_advance first).trans (.next low (.next next (.next high .refl))), rfl, rfl, rfl, rfl⟩

private def matchesLeaf : Instr → Instr → Bool
  | .localGet i, .localGet j | .localTee i, .localTee j | .localSet i, .localSet j
  | .br i, .br j | .brIf i, .brIf j
  | .call i, .call j | .globalGet i, .globalGet j | .globalSet i, .globalSet j => decide (i = j)
  | .const x, .const y => decide (x = y)
  | .numeric x, .numeric y => decide (x = y)
  | .memory x, .memory y => decide (x = y)
  | .select, .select | .drop, .drop | .unreachable, .unreachable | .ret, .ret => true
  | _, _ => false

private theorem matched_leaf {expected actual : Instr}
    (checked : matchesLeaf expected actual = true) : actual = expected := by
  unfold matchesLeaf at checked
  split at checked
  all_goals first | contradiction | rfl | (have same := of_decide_eq_true checked; subst_vars; rfl)

/-- Structured instructions compare their result type and complete nested
lists. Exhausting the comparison bound rejects the match. -/
private def matchesNestedCode : Nat → List Instr → List Instr → Bool
  | 0, _, _ => false
  | fuel + 1, expected, actual =>
    match expected, actual with
    | [], [] => true
    | .block expectedType expectedBody :: expectedTail, .block actualType actualBody :: actualTail =>
      decide (actualType = expectedType) && matchesNestedCode fuel expectedBody actualBody &&
        matchesNestedCode fuel expectedTail actualTail
    | .loop expectedType expectedBody :: expectedTail, .loop actualType actualBody :: actualTail =>
      decide (actualType = expectedType) && matchesNestedCode fuel expectedBody actualBody &&
        matchesNestedCode fuel expectedTail actualTail
    | .ite expectedType expectedThen expectedElse :: expectedTail,
        .ite actualType actualThen actualElse :: actualTail =>
      decide (actualType = expectedType) && matchesNestedCode fuel expectedThen actualThen &&
        matchesNestedCode fuel expectedElse actualElse && matchesNestedCode fuel expectedTail actualTail
    | expected :: expectedTail, actual :: actualTail =>
      matchesLeaf expected actual && matchesNestedCode fuel expectedTail actualTail
    | _, _ => false

private theorem matched_nested_code {fuel : Nat} {expected actual : List Instr}
    (checked : matchesNestedCode fuel expected actual = true) : actual = expected := by
  induction fuel generalizing expected actual with
  | zero => contradiction
  | succ fuel ih =>
    simp only [matchesNestedCode] at checked
    split at checked <;> subst_vars
    · rfl
    · simp only [Bool.and_eq_true] at checked
      obtain ⟨⟨type, body⟩, tail⟩ := checked
      rw [of_decide_eq_true type, ih body, ih tail]
    · simp only [Bool.and_eq_true] at checked
      obtain ⟨⟨type, body⟩, tail⟩ := checked
      rw [of_decide_eq_true type, ih body, ih tail]
    · simp only [Bool.and_eq_true] at checked
      obtain ⟨⟨⟨type, thenCode⟩, elseCode⟩, tail⟩ := checked
      rw [of_decide_eq_true type, ih thenCode, ih elseCode, ih tail]
    · obtain ⟨head, tail⟩ := Bool.and_eq_true_iff.mp checked
      rw [matched_leaf head, ih tail]
    · contradiction

private def matchesInstruction : Instr → Instr → Bool
  | expected@(.block _ _), actual
  | expected@(.loop _ _), actual
  | expected@(.ite _ _ _), actual =>
    matchesNestedCode 256 [expected] [actual]
  | expected, actual => matchesLeaf expected actual

private theorem matched_instruction {expected actual : Instr}
    (checked : matchesInstruction expected actual = true) : actual = expected := by
  unfold matchesInstruction at checked
  split at checked
  all_goals first | exact (List.cons.inj (matched_nested_code checked)).1 | exact matched_leaf checked

def checksPrefix : List Instr → List Instr → Bool
  | [], _ => true
  | _ :: _, [] => false
  | expected :: expectedTail, actual :: actualTail =>
      matchesInstruction expected actual && checksPrefix expectedTail actualTail

theorem checked_has_prefix {expected actual : List Instr} (checked : checksPrefix expected actual = true) :
    ∃ rest, actual = expected ++ rest := by
  induction expected generalizing actual with
  | nil => exact ⟨actual, rfl⟩
  | cons op ops ih =>
    cases actual with
    | nil => contradiction
    | cons instruction tail =>
      have ⟨same, matched⟩ := Bool.and_eq_true_iff.mp checked
      have shape : instruction = op := matched_instruction same
      obtain ⟨rest, rfl⟩ := ih matched
      exact ⟨rest, by rw [shape]; rfl⟩

end LendingSupply.ReceiptSubtraction
