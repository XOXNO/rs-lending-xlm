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
  obtain ⟨_, _, untouchedHigh⟩ := Memory.store_spec storeHigh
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
  refine ⟨final, afterHigh, ?_, rfl, rfl, rfl, rfl, rfl, readBack.1, readBack.2, ?_⟩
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

end LendingVerification.PoolFlashMinimum

#audit_soroban_theorem LendingVerification.PoolFlashMinimum.loaded_pool_flash_minimum_after_rounding
