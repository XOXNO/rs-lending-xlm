import ContractError

namespace LendingStrategy.SwapGuard

open SorobanLean.Wasm
open SorobanLean LendingSupply

private abbrev Word := BitVec 64

private def swapOutputContinuation (wasm : Module) : Option (List Instr) := do
  guard (wasm.imports.size ≤ 222)
  let fn ← wasm.functions[222 - wasm.imports.size]?
  let .block none (.block none _ :: continuation) :: _ := fn.body.drop 8 | none
  pure continuation

private def measureOutput : List Instr :=
  [.localGet 0, .localGet 5, .call 21, .localGet 16, .localGet 15, .call 180]

private def positivityInstructions : List Instr :=
  [.localGet 0, .memory (.load .i64 8 false 3 0), .const (.i64 0), .numeric (.rel .i64 .ne),
    .localGet 0, .memory (.load .i64 8 false 3 8), .localTee 1,
    .const (.i64 0), .numeric (.rel .i64 .gtS), .localGet 1, .numeric (.eqz .i64), .select]

private def returnMeasured : List Instr :=
  [.localGet 7, .const (.i32 (-64)), .numeric (.bin .i32 .sub), .globalSet 0, .ret]

private def noOutput : List Instr := ContractError.rejectCode ContractError.controllerSite 18832 502

def outputGuardCode : List Instr := positivityInstructions ++ .ite none returnMeasured [] :: noOutput

private def returnChecked : List Instr → Bool
  | [.localGet 7, .const (.i32 size), .numeric (.bin .i32 .sub), .globalSet 0, .ret] =>
    decide (size = -64)
  | _ => false

private theorem checked_return {code : List Instr} (checked : returnChecked code = true) :
    code = returnMeasured := by
  unfold returnChecked at checked
  split at checked
  · rw [of_decide_eq_true checked]
    rfl
  · contradiction

private def outputSuffixChecked : List Instr → Bool
  | .select :: .ite none yes [] :: no =>
    returnChecked yes && ContractError.rejectCodeChecked ContractError.controllerSite 18832 502 no
  | _ => false

private theorem checked_output_suffix {code : List Instr} (checked : outputSuffixChecked code = true) :
    code = .select :: .ite none returnMeasured [] :: noOutput := by
  unfold outputSuffixChecked at checked
  split at checked
  · obtain ⟨yes, no⟩ := Bool.and_eq_true_iff.mp checked
    rw [checked_return yes, ContractError.checked_reject_code no]
    rfl
  · contradiction

private def outputPrefix : List Instr := measureOutput ++ positivityInstructions.take 11

def controllerSwapOutputChecked (wasm : Module) : Bool :=
  ContractError.failWrapperChecked ContractError.controllerSite wasm &&
    (swapOutputContinuation wasm).any fun code =>
      ReceiptSubtraction.checksPrefix outputPrefix code && outputSuffixChecked (code.drop outputPrefix.length)

theorem checked_output_site {wasm : Module} (checked : controllerSwapOutputChecked wasm = true) :
    swapOutputContinuation wasm = some (measureOutput ++ outputGuardCode) := by
  have site := (Bool.and_eq_true_iff.mp checked).2
  cases found : swapOutputContinuation wasm with
  | none => simp [found] at site
  | some code =>
    have shape : ReceiptSubtraction.checksPrefix outputPrefix code &&
        outputSuffixChecked (code.drop outputPrefix.length) = true := by
      simpa [found] using site
    obtain ⟨front, back⟩ := Bool.and_eq_true_iff.mp shape
    obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix front
    rw [List.drop_left] at back
    rw [checked_output_suffix back]
    rfl

private def outputFlag (hi lo : Word) : BitVec 32 :=
  if Integer.evalEqz hi = 0#32 then Integer.evalRel .gtS hi 0 else Integer.evalRel .ne lo 0

private theorem cmp_nonzero (word : Word) :
    Integer.evalRel .ne word 0 = if word = 0 then 0 else 1 := by
  by_cases h : word = 0
  · simp [h, Integer.evalRel]
  · have neq : (word != (0 : Word)) = true := bne_iff_ne.mpr h
    rw [ite_eq_right h]
    change (BitVec.ofBool (word != (0 : Word))).setWidth 32 = 1
    rw [neq]
    rfl

private theorem positive_high (word : Word) :
    Integer.evalRel .gtS word 0 = if 0 < word.toInt then 1 else 0 := by
  by_cases h : 0 < word.toInt
  · have yes : (0 : Word).slt word = true := BitVec.slt_iff_toInt_lt.mpr (by simpa using h)
    rw [ite_eq_left h]
    change (BitVec.ofBool ((0 : Word).slt word)).setWidth 32 = 1
    rw [yes]
    rfl
  · have no : (0 : Word).slt word = false := Bool.eq_false_iff.mpr fun yes =>
      h (by simpa using BitVec.slt_iff_toInt_lt.mp yes)
    rw [ite_eq_right h]
    change (BitVec.ofBool ((0 : Word).slt word)).setWidth 32 = 0
    rw [no]
    rfl

private theorem positive_pair (hi lo : Word) :
    outputFlag hi lo = if 0 < (hi ++ lo).toInt then 1 else 0 := by
  unfold outputFlag
  by_cases top : hi = 0
  · subst hi
    change Integer.evalRel .ne lo 0 = if 0 < (0#64 ++ lo).toInt then 1 else 0
    rw [cmp_nonzero]
    have value : (0#64 ++ lo).toInt = lo.toNat := by
      rw [BitVec.toInt_append]
      simp
    rw [value]
    by_cases low : lo = 0
    · simp [low]
    · have nonzero : lo.toNat ≠ 0 := fun h => low (BitVec.eq_of_toNat_eq h)
      rw [ite_eq_right low, ite_eq_left]
      exact_mod_cast Nat.pos_of_ne_zero nonzero
  · have eqFalse : (hi == 0#64) = false := Bool.eq_false_iff.mpr fun h => top (beq_iff_eq.mp h)
    have flag : Integer.evalEqz hi = 0#32 := by
      change (BitVec.ofBool (hi == (0 : Word))).setWidth 32 = 0
      rw [show (hi == (0 : Word)) = false from eqFalse]
      rfl
    rw [ite_eq_left flag, positive_high]
    have nonzero : hi.toInt ≠ 0 := fun v => top (BitVec.eq_of_toInt_eq v)
    have value : (hi ++ lo).toInt = 2^64 * hi.toInt + lo.toNat := by
      rw [BitVec.toInt_append]
      rfl
    rw [value]
    have bound := lo.isLt
    by_cases positive : 0 < hi.toInt
    · rw [ite_eq_left positive, ite_eq_left (by omega)]
    · rw [ite_eq_right positive, ite_eq_right (by omega)]

private abbrev frame := @ReceiptSubtraction.frame

private theorem getLocal (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (locals : Array Value) (index : Nat) (value : Value)
    (stack : List Value) (rest : List Instr) (lookup : locals[index]? = some value) :
    VM.step wasm guestHost limits (frame state locals (.localGet index :: rest) stack) =
      .next (frame state locals rest (value :: stack)) := by
  simpa [ReceiptSubtraction.frame, lookup] using
    VM.local_get_step wasm guestHost limits (frame state locals [] stack) rest index

private theorem read_output_flag
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (out : BitVec 32) (previous hi lo : Word) (memory : MemoryState)
    (outLocal : state.frame.locals[0]? = some (.i32 out))
    (previousLocal : state.frame.locals[1]? = some (.i64 previous))
    (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes out 0 = .ok lo)
    (high : Memory.loadU 64 8 memory.bytes out 8 = .ok hi) :
    VM.Advances (VM.step wasm guestHost limits)
      (frame state state.frame.locals outputGuardCode [])
      (frame state (state.frame.locals.setIfInBounds 1 (.i64 hi))
        (.ite none returnMeasured [] :: noOutput) [.i32 (outputFlag hi lo)]) := by
  let step := VM.step wasm guestHost limits
  let locals := state.frame.locals
  let changed := locals.setIfInBounds 1 (.i64 hi)
  let tail := Instr.ite none returnMeasured [] :: noOutput
  let lowCode := positivityInstructions.drop 2 ++ tail
  let highCode := positivityInstructions.drop 6 ++ tail
  let afterTee := positivityInstructions.drop 7 ++ tail
  let lowFlag := Value.i32 (Integer.evalRel .ne lo 0)
  let highFlag := Value.i32 (Integer.evalRel .gtS hi 0)
  have fromLow := ReceiptSubtraction.step_load_i64 wasm guestHost limits
    (frame state locals [] []) memory out 0 lo [] lowCode visible low
  have fromHigh := ReceiptSubtraction.step_load_i64 wasm guestHost limits
    (frame state locals [] [lowFlag]) memory out 8 hi [lowFlag] highCode visible high
  have tee : step (frame state locals highCode [.i64 hi, lowFlag]) =
      .next (frame state changed afterTee [.i64 hi, lowFlag]) := by
    have write := VM.local_write_step wasm guestHost limits
      (frame state locals [] [.i64 hi, lowFlag]) afterTee 1 true
    simpa [step, highCode, afterTee, positivityInstructions, ReceiptSubtraction.frame,
      locals, changed, previousLocal, Value.type] using write
  have inBounds : 1 < state.frame.locals.size := by
    by_cases bound : 1 < state.frame.locals.size
    · exact bound
    · rw [Array.getElem?_eq_none (by omega)] at previousLocal
      contradiction
  have savedHigh : changed[1]? = some (.i64 hi) :=
    Array.getElem?_setIfInBounds_self_of_lt inBounds
  have choose : step (frame state changed (.select :: tail)
      [.i32 (Integer.evalEqz hi), highFlag, lowFlag]) =
      .next (frame state changed tail [.i32 (outputFlag hi lo)]) := by
    have selected := VM.select_step wasm guestHost limits (frame state changed [] []) tail
      (Integer.evalEqz hi) lowFlag highFlag rfl
    have value : (if Integer.evalEqz hi = 0#32 then highFlag else lowFlag) = .i32 (outputFlag hi lo) := by
      unfold outputFlag
      split <;> rfl
    change step (frame state changed (.select :: tail) [.i32 (Integer.evalEqz hi), highFlag, lowFlag]) =
      .next (frame state changed tail [if Integer.evalEqz hi = 0#32 then highFlag else lowFlag]) at selected
    rwa [value] at selected
  exact .next (getLocal wasm guestHost limits state locals 0 (.i32 out) [] _ outLocal)
    (.next fromLow (.next rfl (.next rfl
      (.next (getLocal wasm guestHost limits state locals 0 (.i32 out) [lowFlag] _ outLocal)
        (.next fromHigh (.next tee (.next rfl (.next rfl
          (.next (getLocal wasm guestHost limits state changed 1 (.i64 hi) [highFlag, lowFlag] _ savedHigh)
            (.next rfl (.next choose .refl)))))))))))

/-- For the checked release guard, the output limbs are read from the measured
result slot and tested as a signed i128. The trace ends at the `if` condition. -/
theorem loaded_swap_tests_output
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerSwapOutputChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (out : BitVec 32) (previous hi lo : Word) (memory : MemoryState)
    (code : state.frame.code = outputGuardCode) (stack : state.frame.stack = [])
    (outLocal : state.frame.locals[0]? = some (.i32 out))
    (previousLocal : state.frame.locals[1]? = some (.i64 previous))
    (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes out 0 = .ok lo)
    (high : Memory.loadU 64 8 memory.bytes out 8 = .ok hi) :
    swapOutputContinuation controller.core = some (measureOutput ++ outputGuardCode) ∧
    VM.Advances (VM.step controller.core guestHost limits) state
      (frame state (state.frame.locals.setIfInBounds 1 (.i64 hi))
        (.ite none returnMeasured [] :: noOutput) [.i32 (if 0 < (hi ++ lo).toInt then 1 else 0)]) := by
  have trace := read_output_flag controller.core guestHost limits state out previous hi lo memory
    outLocal previousLocal visible low high
  rw [positive_pair] at trace
  exact ⟨checked_output_site checked, by simpa only [ReceiptSubtraction.frame, ← code, ← stack] using trace⟩

/-- A nonpositive checked output reaches `NoSwapOutput` (502). Requires the
wrapper's diagnostic byte to be readable and the already-produced signed
balance delta in the result slot. The prefix starts after the balance call
and subtraction, keeping their state as the input to the guard. -/
theorem loaded_swap_rejects_nonpositive_output
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : controllerSwapOutputChecked controller.core = true)
    (ctx : Host.GuestLedger.Context) (child : Host.LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State Host.GuestLedger.State) (out : BitVec 32) (previous hi lo : Word)
    (memory : MemoryState) (byte : BitVec 32)
    (code : state.frame.code = outputGuardCode) (stack : state.frame.stack = [])
    (outLocal : state.frame.locals[0]? = some (.i32 out))
    (previousLocal : state.frame.locals[1]? = some (.i64 previous))
    (visible : state.inst.memory = some memory)
    (low : Memory.loadU 64 8 memory.bytes out 0 = .ok lo)
    (high : Memory.loadU 64 8 memory.bytes out 8 = .ok hi)
    (nonpositive : (hi ++ lo).toInt ≤ 0)
    (diagnostic : Memory.loadU 32 1 memory.bytes 18832 0 = .ok byte)
    (capacity : 1 ≤ limits.locals) :
    let dispatch := Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
    ∃ steps final, VM.Terminates (VM.step controller.core dispatch limits) state
      steps (.error (.hostError 0 502)) final ∧ final.host = state.host ∧ final.inst = state.inst := by
  dsimp only
  let dispatch := Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
  let step := VM.step controller.core dispatch limits
  let locals := state.frame.locals.setIfInBounds 1 (.i64 hi)
  have trace := (loaded_swap_tests_output controller checked dispatch limits state out previous hi lo memory
    code stack outLocal previousLocal visible low high).2
  rw [ite_eq_right (by omega : ¬ 0 < (hi ++ lo).toInt)] at trace
  let label : VM.Label := ⟨.block, none, [], noOutput⟩
  let skipped := { (frame state locals [] []) with
    frame := { (frame state locals [] []).frame with labels := label :: state.frame.labels } }
  let failed := frame state locals noOutput []
  have skip : step (frame state locals (.ite none returnMeasured [] :: noOutput) [.i32 0]) = .next skipped := rfl
  have close : step skipped = .next failed := by
    have left := VM.end_label_step controller.core dispatch limits skipped label state.frame.labels rfl
    simpa [step, skipped, frame, ReceiptSubtraction.frame, label, failed] using left
  have wrapper := (Bool.and_eq_true_iff.mp checked).1
  obtain ⟨final, trap, sameHost, sameInstance⟩ := ContractError.loaded_contract_error_traps controller
    ContractError.controllerSite wrapper ctx child limits failed 18832 502 memory byte rfl rfl visible diagnostic capacity
  obtain ⟨steps, terminated⟩ := trace.thenTerminates (.next skip (.next close trap))
  exact ⟨steps, final, terminated, sameHost, sameInstance⟩

def checkSwapGuardFile (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless controllerSwapOutputChecked controller.core do
    throw (IO.userError "Controller swap output guard differs from the checked release shape")
  IO.println "Controller swap output guard and error wrapper match."

end LendingStrategy.SwapGuard

#audit_soroban_theorem LendingStrategy.SwapGuard.checked_output_site
#audit_soroban_theorem LendingStrategy.SwapGuard.loaded_swap_tests_output
#audit_soroban_theorem LendingStrategy.SwapGuard.loaded_swap_rejects_nonpositive_output
