import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingConfig.SpokeAssetRisk

open SorobanLean.Wasm
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix frame step_load_i32 step_load_i64)

private def upsertIndex : Nat := 458

private def exportCallsUpsert (wasm : Module) (name : String) (mode : BitVec 32) : Bool :=
  (wasm.exports.find? (fun entry => entry.name == name && entry.kind == .func)).any fun entry =>
    wasm.imports.size ≤ entry.index &&
    (wasm.functions[entry.index - wasm.imports.size]?).any fun fn =>
      fn.body.length == 3 &&
        checksPrefix [.localGet 0, .const (.i32 mode), .call upsertIndex] fn.body

private def innerBlocks : Nat → List Instr → Option (List Instr)
  | 0, body => some body
  | depth + 1, .block none body :: _ => innerBlocks depth body
  | _ + 1, _ => none

private def thresholdTail (wasm : Module) : Option (List Instr) := do
  guard (wasm.imports.size ≤ upsertIndex)
  let upsert ← wasm.functions[upsertIndex - wasm.imports.size]?
  upsert.body.findSome? fun
    | .block none body => innerBlocks 5 body
    | _ => none

private def load (offset : BitVec 32) : Instr :=
  .memory (.load .i32 4 false 2 offset)

private def thresholdCode : List Instr :=
  [.localGet 3, load 52, .localTee 8, .localGet 3, load 48, .localTee 13,
    .numeric (.rel .i32 .leU), .localGet 8, .const (.i32 10001),
    .numeric (.rel .i32 .geU), .numeric (.bin .i32 .or), .numeric (.eqz .i32)]

def checked (wasm : Module) : Bool :=
  exportCallsUpsert wasm "add_asset_to_spoke" 0 &&
    exportCallsUpsert wasm "edit_asset_in_spoke" 1 &&
    (thresholdTail wasm).any fun tail =>
      checksPrefix thresholdCode tail &&
        match tail.drop thresholdCode.length with
        | .ite none (_ :: _) [] :: _ => true
        | _ => false

private def thresholdBit (ltv threshold : BitVec 32) : BitVec 32 :=
  Integer.evalEqz (Integer.evalRel .leU threshold ltv |||
    Integer.evalRel .geU threshold (10001 : BitVec 32))

theorem threshold_bit (ltv threshold : BitVec 32) :
    thresholdBit ltv threshold = if ltv.toNat < threshold.toNat ∧ threshold.toNat ≤ 10000
      then 1 else 0 := by
  have ordered : threshold.ule ltv = true ↔ threshold.toNat ≤ ltv.toNat :=
    BitVec.ule_iff_toNat_le
  have upper : (10001 : BitVec 32).ule threshold = true ↔ 10001 ≤ threshold.toNat :=
    BitVec.ule_iff_toNat_le
  cases low : threshold.ule ltv <;> cases high : (10001 : BitVec 32).ule threshold <;>
    simp only [thresholdBit, Integer.evalEqz, Integer.evalRel, low, high] <;>
    simp_all only [Bool.false_eq_true, true_iff, false_iff] <;>
    (split <;> first | rfl | omega)

private def inputLocals (pointer oldThreshold oldLtv : BitVec 32) (others : Fin 25 → Value) :
    Array Value :=
  #[others 0, others 1, others 2, .i32 pointer, others 4, others 5, others 6, others 7,
    .i32 oldThreshold, others 9, others 10, others 11, others 12, .i32 oldLtv, others 14, others 15,
    others 16, others 17, others 18, others 19, others 20, others 21, others 22, others 23, others 24]

/-- Once both decoded risk fields are in the released upsert routine's scratch
    record, its first gate opens exactly when LTV is below LLTV and LLTV is
    at most 100%. The existing bonus, fees, and storage stages follow this gate. -/
theorem loaded_threshold_guard {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (pointer ltv threshold oldThreshold oldLtv : BitVec 32)
    (others : Fin 25 → Value) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (ltvRead : Memory.loadU 32 4 memory.bytes pointer 48 = .ok ltv)
    (thresholdRead : Memory.loadU 32 4 memory.bytes pointer 52 = .ok threshold) :
    let locals := inputLocals pointer oldThreshold oldLtv others
    let updated := (locals.setIfInBounds 8 (.i32 threshold)).setIfInBounds 13 (.i32 ltv)
    ∃ rest, thresholdTail controller.core = some (thresholdCode ++ rest) ∧
      VM.Advances (VM.step controller.core dispatch limits)
        (frame state locals (thresholdCode ++ rest))
        (frame state updated rest
          [.i32 (if ltv.toNat < threshold.toNat ∧ threshold.toNat ≤ 10000 then 1 else 0)]) := by
  dsimp only
  have required := (Bool.and_eq_true_iff.mp shape).2
  cases site : thresholdTail controller.core with
  | none => simp [site] at required
  | some body =>
    rw [site] at required
    have prefixMatches : checksPrefix thresholdCode body = true :=
      (Bool.and_eq_true_iff.mp required).1
    obtain ⟨rest, rfl⟩ := checked_has_prefix prefixMatches
    let locals := inputLocals pointer oldThreshold oldLtv others
    let written := locals.setIfInBounds 8 (.i32 threshold)
    have loadThreshold := step_load_i32 controller.core dispatch limits
      (frame state locals []) memory pointer 52 4 2 threshold [] (thresholdCode.drop 2 ++ rest)
      (by decide) visible thresholdRead
    have loadLtv := step_load_i32 controller.core dispatch limits
      (frame state written []) memory pointer 48 4 2 ltv [.i32 threshold] (thresholdCode.drop 5 ++ rest)
      (by decide) visible ltvRead
    let updated := written.setIfInBounds 13 (.i32 ltv)
    let lowerCheck := Integer.evalRel .leU threshold ltv
    let upperCheck := Integer.evalRel .geU threshold (10001 : BitVec 32)
    have compare : VM.Advances (VM.step controller.core dispatch limits)
        (frame state updated (thresholdCode.drop 6 ++ rest) [.i32 ltv, .i32 threshold])
        (frame state updated rest [.i32 (thresholdBit ltv threshold)]) := by
      have bitOr : VM.step controller.core dispatch limits
          (frame state updated (thresholdCode.drop 10 ++ rest) [.i32 upperCheck, .i32 lowerCheck]) =
        .next (frame state updated (thresholdCode.drop 11 ++ rest) [.i32 (lowerCheck ||| upperCheck)]) := rfl
      exact .next rfl (.next rfl (.next rfl (.next rfl (.next bitOr (.next rfl .refl)))))
    refine ⟨rest, rfl, ?_⟩
    rw [← threshold_bit]
    refine VM.Advances.trans ?_ compare
    exact .next rfl (.next loadThreshold (.next rfl (.next rfl (.next loadLtv (.next rfl .refl)))))

private def bonusResultTail (wasm : Module) : Option (List Instr) := do
  let threshold ← thresholdTail wasm
  let .ite none accepted [] :: _ := threshold.drop thresholdCode.length | none
  let .call 239 :: resultCheck := accepted.drop 18 | none
  return resultCheck

private def loadWord (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)

private def bonusResultCode : List Instr :=
  [.localGet 2, loadWord 0, .const (.i64 10001), .numeric (.rel .i64 .ltU),
    .localGet 2, loadWord 8, .localTee 0, .const (.i64 0), .numeric (.rel .i64 .ltS),
    .localGet 0, .numeric (.eqz .i64), .select, .numeric (.eqz .i32)]

def bonusResultChecked (wasm : Module) : Bool :=
  (bonusResultTail wasm).any (checksPrefix (bonusResultCode ++ [.brIf 4]))

private def bonusAccepted (high low : BitVec 64) : Bool :=
  if high = 0 then low.ult 10001 else high.slt 0

theorem bonus_accepted (high low : BitVec 64) :
    bonusAccepted high low = true ↔ (high ++ low).toInt ≤ 10000 := by
  rw [BitVec.toInt_append]
  simp only [show ((64 : Nat) == 0) = false by decide, Bool.false_eq_true, ↓reduceIte]
  have lowBound := low.isLt
  by_cases zero : high = 0
  · subst high
    simp only [bonusAccepted, ↓reduceIte, BitVec.ult_iff_toNat_lt,
      show (0 : BitVec 64).toInt = 0 by decide, Int.mul_zero, Int.zero_add]
    change low.toNat < 10001 ↔ (low.toNat : Int) ≤ 10000
    omega
  · rw [bonusAccepted, ite_eq_right zero, BitVec.slt_iff_toInt_lt]
    change high.toInt < 0 ↔ 2^64 * high.toInt + low.toNat ≤ 10000
    have highNonzero : high.toInt ≠ 0 := fun equal => zero (BitVec.eq_of_toInt_eq (by simpa using equal))
    omega

private def bonusLocals (pointer : BitVec 32) (oldHigh : BitVec 64)
    (others : Fin 25 → Value) : Array Value :=
  #[.i64 oldHigh, others 1, .i32 pointer, others 3, others 4, others 5, others 6, others 7,
    others 8, others 9, others 10, others 11, others 12, others 13, others 14, others 15,
    others 16, others 17, others 18, others 19, others 20, others 21, others 22, others 23, others 24]

/-- The upsert's compiled guard checks the signed quotient returned by its
    ceiling helper. It branches on exactly the quotients above 10,000. -/
theorem loaded_bonus_result_guard
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : bonusResultChecked controller.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (pointer : BitVec 32) (high low oldHigh : BitVec 64)
    (others : Fin 25 → Value) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (lowRead : Memory.loadU 64 8 memory.bytes pointer 0 = .ok low)
    (highRead : Memory.loadU 64 8 memory.bytes pointer 8 = .ok high) :
    let locals := bonusLocals pointer oldHigh others
    let updated := locals.setIfInBounds 0 (.i64 high)
    ∃ rest, bonusResultTail controller.core = some (bonusResultCode ++ .brIf 4 :: rest) ∧
      VM.Advances (VM.step controller.core dispatch limits)
        (frame state locals (bonusResultCode ++ .brIf 4 :: rest))
        (frame state updated (.brIf 4 :: rest)
          [.i32 (if (high ++ low).toInt ≤ 10000 then 0 else 1)]) := by
  dsimp only
  cases site : bonusResultTail controller.core with
  | none => simp [bonusResultChecked, site] at shape
  | some body =>
    have prefixMatches : checksPrefix (bonusResultCode ++ [.brIf 4]) body = true := by
      simpa only [bonusResultChecked, site, Option.any_some] using shape
    obtain ⟨rest, found⟩ := checked_has_prefix prefixMatches
    have bodyMatches : body = bonusResultCode ++ .brIf 4 :: rest := by
      simpa [List.append_assoc] using found
    let continuation := Instr.brIf 4 :: rest
    let locals := bonusLocals pointer oldHigh others
    let updated := locals.setIfInBounds 0 (.i64 high)
    let lowCheck := Integer.evalRel .ltU low (10001 : BitVec 64)
    let negative := Integer.evalRel .ltS high (0 : BitVec 64)
    let zero := Integer.evalEqz high
    let step := VM.step controller.core dispatch limits
    have loadLo := step_load_i64 controller.core dispatch limits (frame state locals [])
      memory pointer 0 low [] (bonusResultCode.drop 2 ++ continuation) visible lowRead
    have loadHi := step_load_i64 controller.core dispatch limits (frame state locals [])
      memory pointer 8 high [.i32 lowCheck] (bonusResultCode.drop 6 ++ continuation) visible highRead
    have selected : step
        (frame state updated (bonusResultCode.drop 11 ++ continuation)
          [.i32 zero, .i32 negative, .i32 lowCheck]) =
      .next (frame state updated (bonusResultCode.drop 12 ++ continuation)
        [.i32 (if high = 0 then lowCheck else negative)]) := by
      have selectCode : bonusResultCode.drop 11 ++ continuation =
          .select :: (bonusResultCode.drop 12 ++ continuation) := rfl
      rw [selectCode]
      have transition := VM.select_step controller.core dispatch limits
        (frame state updated []) (bonusResultCode.drop 12 ++ continuation)
        zero (.i32 lowCheck) (.i32 negative) rfl
      by_cases zeroHigh : high = 0
      · subst high
        exact transition
      · have zeroBit : zero = 0 := by
          have bit : (high == (0 : BitVec 64)) = false :=
            Bool.eq_false_iff.mpr (fun isZero => zeroHigh (beq_iff_eq.mp isZero))
          simp only [zero, Integer.evalEqz, bit]
          rfl
        simpa only [step, frame, ite_eq_right zeroHigh, zeroBit, ↓reduceIte] using transition
    have flag : Integer.evalEqz (if high = 0 then lowCheck else negative) =
        if (high ++ low).toInt ≤ 10000 then 0 else 1 := by
      have computed : (if high = 0 then lowCheck else negative) =
          (BitVec.ofBool (bonusAccepted high low)).setWidth 32 := by
        by_cases highZero : high = 0
        · rw [ite_eq_left highZero, bonusAccepted, ite_eq_left highZero]
          rfl
        · rw [ite_eq_right highZero, bonusAccepted, ite_eq_right highZero]
          rfl
      rw [computed]
      by_cases valid : (high ++ low).toInt ≤ 10000
      · have accepted := (bonus_accepted high low).mpr valid
        simp [accepted, Integer.evalEqz, valid]
      · have rejected : bonusAccepted high low = false :=
          Bool.eq_false_iff.mpr (fun ok => valid ((bonus_accepted high low).mp ok))
        simp [rejected, Integer.evalEqz, valid]
    have finish : step (frame state updated (bonusResultCode.drop 12 ++ continuation)
        [.i32 (if high = 0 then lowCheck else negative)]) =
      .next (frame state updated continuation
        [.i32 (if (high ++ low).toInt ≤ 10000 then 0 else 1)]) := by
      rw [← flag]
      rfl
    refine ⟨rest, congrArg some bodyMatches, ?_⟩
    exact .next rfl (.next loadLo (.next rfl (.next rfl (.next rfl (.next loadHi
      (.next rfl (.next rfl (.next rfl (.next rfl
        (.next rfl (.next selected (.next finish .refl))))))))))))

/-- The ceiling division used by the risk check compares the exact
    bonus-adjusted threshold against BPS squared. -/
theorem bonus_threshold_ceiling (threshold bonus : Nat) :
    (threshold * (10000 + bonus) + 9999) / 10000 ≤ 10000 ↔
      threshold * (10000 + bonus) ≤ 100000000 := by
  generalize threshold * (10000 + bonus) = product
  omega

end LendingConfig.SpokeAssetRisk

#audit_soroban_theorem LendingConfig.SpokeAssetRisk.threshold_bit
#audit_soroban_theorem LendingConfig.SpokeAssetRisk.loaded_threshold_guard
#audit_soroban_theorem LendingConfig.SpokeAssetRisk.bonus_accepted
#audit_soroban_theorem LendingConfig.SpokeAssetRisk.loaded_bonus_result_guard
#audit_soroban_theorem LendingConfig.SpokeAssetRisk.bonus_threshold_ceiling

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let .ok controller := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "invalid Controller Wasm")
  unless LendingConfig.SpokeAssetRisk.checked controller.core do
    throw (IO.userError "Controller spoke asset exports or LLTV guard differ from the checked release")
  unless LendingConfig.SpokeAssetRisk.bonusResultChecked controller.core do
    throw (IO.userError "Controller spoke asset bonus result guard differs from the checked release")
  IO.println "Controller spoke asset exports, LTV/LLTV limit, and bonus result guard match."
