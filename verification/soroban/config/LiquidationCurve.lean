import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingConfig

open SorobanLean.Wasm
open LendingSupply

private def bonusGuard : List Instr :=
  [.const (.i32 1), .numeric (.bin .i32 .sub), .const (.i32 10000),
    .numeric (.rel .i32 .geU)]

private def liquidationCurveSite (wasm : Module) : Option (List Instr × List Instr) := do
  let entry ← wasm.exports.find? (fun entry => entry.name == "set_spoke_liquidation_curve" &&
    entry.kind == .func)
  guard (wasm.imports.size ≤ entry.index)
  let fn ← wasm.functions[entry.index - wasm.imports.size]?
  let .block none (.block none inner :: _) :: rest := fn.body.drop 5 | none
  return (inner, rest)

private def liquidationCurveBody (wasm : Module) : Option (List Instr) :=
  (liquidationCurveSite wasm).map Prod.fst

private def bonusTail (wasm : Module) : Option (List Instr) :=
  (liquidationCurveBody wasm).map (·.drop 88)

private def targetTail (wasm : Module) : Option (List Instr) :=
  (liquidationCurveBody wasm).map (·.drop 45)

private def targetGuard : List Instr :=
  [.localGet 9, .const (.i64 1000000000000000001), .numeric (.bin .i64 .sub),
    .localTee 10, .const (.i64 9000000000000000000), .numeric (.rel .i64 .ltU),
    .localGet 8, .localGet 9, .localGet 10, .numeric (.rel .i64 .gtU),
    .numeric (.extendI32 false), .numeric (.bin .i64 .add), .const (.i64 1),
    .numeric (.rel .i64 .eq), .numeric (.bin .i32 .and), .numeric (.eqz .i32)]

def curveTargetGuardChecked (wasm : Module) : Bool :=
  (targetTail wasm).any (ReceiptSubtraction.checksPrefix (targetGuard ++ [.localGet 2]))

private def lowerFactorOperands : List Instr :=
  [.localGet 2, .localGet 9, .numeric (.rel .i64 .ltU),
    .localGet 1, .localGet 8, .numeric (.rel .i64 .ltS),
    .localGet 1, .localGet 8, .numeric (.rel .i64 .eq)]

private def positiveFactorOperands : List Instr :=
  [.numeric (.eqz .i32), .localGet 2, .numeric (.eqz .i64), .localGet 1,
    .const (.i64 0), .numeric (.rel .i64 .ltS), .localGet 1, .numeric (.eqz .i64)]

private def joinChecks : List Instr := [.numeric (.bin .i32 .or), .numeric (.bin .i32 .or)]

private def maxBonusGuard : List Instr :=
  lowerFactorOperands ++ [.select] ++ positiveFactorOperands ++ [.select] ++ joinChecks

private def maxBonusTail (wasm : Module) : Option (List Instr) :=
  (liquidationCurveBody wasm).map (·.drop 61)

def curveMaxBonusGuardChecked (wasm : Module) : Bool :=
  (maxBonusTail wasm).any (ReceiptSubtraction.checksPrefix (maxBonusGuard ++ [.brIf 1]))

def curveBonusGuardChecked (wasm : Module) : Bool :=
  (bonusTail wasm).any (ReceiptSubtraction.checksPrefix (bonusGuard ++ [.brIf 1]))

private def targetAccepted (high low : BitVec 64) : Bool :=
  let offset := low - (1000000000000000001 : BitVec 64)
  offset.ult 9000000000000000000#64 &&
    (high + (BitVec.ofBool (offset.ult low)).setWidth 64 == 1)

/-- The released target-factor calculation is a two-limb signed i128
    test for the interval (1 WAD, 10 WAD]. -/
theorem curve_target_condition (high low : BitVec 64) :
    targetAccepted high low = true ↔
      (1000000000000000000 : Int) < (high ++ low).toInt ∧
        (high ++ low).toInt ≤ 10000000000000000000 := by
  let offset := low - (1000000000000000001 : BitVec 64)
  let minTarget : Nat := 1000000000000000001
  let maxTarget : Nat := 10000000000000000000
  have exactBounds : targetAccepted high low = true ↔
      high = 0 ∧ minTarget ≤ low.toNat ∧ low.toNat ≤ maxTarget := by
    by_cases above : minTarget ≤ low.toNat
    · have lowGE : (1000000000000000001 : BitVec 64) ≤ low := above
      have offsetNat : offset.toNat = low.toNat - minTarget :=
        BitVec.toNat_sub_of_le lowGE
      have carry : offset.ult low = true := by
        apply BitVec.ult_iff_toNat_lt.mpr
        rw [offsetNat]
        unfold minTarget at *
        omega
      have cancel : high + (1 : BitVec 64) = 1 ↔ high = 0 := by
        rw [BitVec.toNat_eq, BitVec.toNat_add, BitVec.toNat_eq]
        have highBound := high.isLt
        change (high.toNat + 1) % 2^64 = 1 ↔ high.toNat = 0
        omega
      change (offset.ult _ && _) = true ↔ _
      rw [Bool.and_eq_true_iff, BitVec.ult_iff_toNat_lt, carry, beq_iff_eq]
      change (offset.toNat < 9000000000000000000 ∧ high + 1 = 1) ↔ _
      rw [offsetNat, cancel]
      constructor
      · rintro ⟨inRange, highZero⟩
        refine ⟨highZero, above, ?_⟩
        unfold minTarget maxTarget at *
        omega
      · rintro ⟨highZero, _, below⟩
        refine ⟨?_, highZero⟩
        unfold minTarget maxTarget at *
        omega
    · have offsetNat : offset.toNat = 2^64 - minTarget + low.toNat := by
        change (low - (1000000000000000001 : BitVec 64)).toNat = _
        rw [BitVec.toNat_sub]
        change (2^64 - minTarget + low.toNat) % 2^64 = _
        unfold minTarget at *
        omega
      have out : offset.ult 9000000000000000000#64 = false := by
        apply Bool.eq_false_iff.mpr
        intro accepted
        have comparison := BitVec.ult_iff_toNat_lt.mp accepted
        rw [offsetNat] at comparison
        change 2^64 - minTarget + low.toNat < 9000000000000000000 at comparison
        unfold minTarget at *
        omega
      change (offset.ult _ && _) = true ↔ _
      rw [out, Bool.false_and]
      exact ⟨fun impossible => by contradiction, fun valid => (above valid.2.1).elim⟩
  rw [exactBounds, BitVec.toInt_append]
  change (high = 0 ∧ minTarget ≤ low.toNat ∧ low.toNat ≤ maxTarget) ↔
    (1000000000000000000 : Int) < 2^64 * high.toInt + low.toNat ∧
      2^64 * high.toInt + low.toNat ≤ 10000000000000000000
  have lowBound := low.isLt
  constructor
  · rintro ⟨rfl, lo, hi⟩
    rw [show (0 : BitVec 64).toInt = 0 by decide, Int.mul_zero, Int.zero_add]
    unfold minTarget maxTarget at *
    omega
  · intro fitted
    have highZero : high.toInt = 0 := by omega
    have highWord : high = 0 := BitVec.eq_of_toInt_eq (by simpa using highZero)
    refine ⟨highWord, ?_⟩
    rw [highZero] at fitted
    unfold minTarget maxTarget
    omega

private def maxBonusLess (high low targetHigh targetLow : BitVec 64) : Bool :=
  if high = targetHigh then low.ult targetLow else high.slt targetHigh

private def maxBonusNonpositive (high low : BitVec 64) : Bool :=
  if high = 0 then low == 0 else high.slt 0

private theorem max_bonus_less (high low targetHigh targetLow : BitVec 64) :
    maxBonusLess high low targetHigh targetLow = true ↔
      (high ++ low).toInt < (targetHigh ++ targetLow).toInt := by
  unfold maxBonusLess
  simp only [BitVec.toInt_append]
  change (if high = targetHigh then low.ult targetLow else high.slt targetHigh) = true ↔
    2^64 * high.toInt + low.toNat < 2^64 * targetHigh.toInt + targetLow.toNat
  have lowBound := low.isLt
  have targetBound := targetLow.isLt
  by_cases same : high = targetHigh
  · rw [ite_eq_left same, BitVec.ult_iff_toNat_lt, same]
    omega
  · rw [ite_eq_right same, BitVec.slt_iff_toInt_lt]
    have separate : high.toInt ≠ targetHigh.toInt := fun equal => same (BitVec.eq_of_toInt_eq equal)
    omega

private theorem max_bonus_nonpositive (high low : BitVec 64) :
    maxBonusNonpositive high low = true ↔ (high ++ low).toInt ≤ 0 := by
  unfold maxBonusNonpositive
  rw [BitVec.toInt_append]
  change (if high = 0 then low == 0 else high.slt 0) = true ↔ 2^64 * high.toInt + low.toNat ≤ 0
  have lowBound := low.isLt
  by_cases zero : high = 0
  · rw [ite_eq_left zero, beq_iff_eq, zero, show (0 : BitVec 64).toInt = 0 by decide]
    rw [BitVec.toNat_eq]
    change low.toNat = 0 ↔ 0 + low.toNat ≤ (0 : Int)
    omega
  · rw [ite_eq_right zero, BitVec.slt_iff_toInt_lt]
    have nonzero : high.toInt ≠ 0 := fun equal => zero (BitVec.eq_of_toInt_eq (by simpa using equal))
    change high.toInt < 0 ↔ _
    omega

/-- The two-limb comparisons admit a max-bonus health factor exactly when it
    is positive and lies strictly below the target health factor. -/
theorem curve_max_bonus_condition (high low targetHigh targetLow : BitVec 64) :
    (!maxBonusLess high low targetHigh targetLow || maxBonusNonpositive high low) = false ↔
      0 < (high ++ low).toInt ∧ (high ++ low).toInt < (targetHigh ++ targetLow).toInt := by
  rw [Bool.or_eq_false_iff, Bool.not_eq_false', Bool.eq_false_iff, max_bonus_less]
  change (high ++ low).toInt < (targetHigh ++ targetLow).toInt ∧
    ¬ (maxBonusNonpositive high low = true) ↔ _
  rw [max_bonus_nonpositive]
  omega

private def word32 (bit : Bool) : BitVec 32 := (BitVec.ofBool bit).setWidth 32

private theorem word32_select (condition yes no : Bool) :
    (if word32 condition = 0 then word32 no else word32 yes) =
      word32 (if condition then yes else no) := by
  cases condition <;> rfl

private theorem word32_eqz (value : Bool) :
    Integer.evalEqz (word32 value) = word32 (!value) := by
  cases value <;> rfl

private theorem word32_or (lhs rhs : Bool) :
    word32 lhs ||| word32 rhs = word32 (lhs || rhs) := by
  cases lhs <;> cases rhs <;> rfl

private def maxBonusCheckBit (high low targetHigh targetLow : BitVec 64) : BitVec 32 :=
  let less := if Integer.evalRel .eq high targetHigh = 0 then
      Integer.evalRel .ltS high targetHigh else Integer.evalRel .ltU low targetLow
  let nonpositive := if Integer.evalEqz high = 0 then
      Integer.evalRel .ltS high 0 else Integer.evalEqz low
  Integer.evalEqz less ||| nonpositive

private theorem max_bonus_check_bit (high low targetHigh targetLow : BitVec 64) :
    maxBonusCheckBit high low targetHigh targetLow =
      if 0 < (high ++ low).toInt ∧ (high ++ low).toInt < (targetHigh ++ targetLow).toInt then
        0 else 1 := by
  let less := maxBonusLess high low targetHigh targetLow
  let nonpositive := maxBonusNonpositive high low
  have rawLess :
      (if high == targetHigh then low.ult targetLow else high.slt targetHigh) = less := by
    by_cases same : high = targetHigh <;> simp [less, maxBonusLess, same]
  have rawNonpositive :
      (if high == 0 then low == 0 else high.slt 0) = nonpositive := by
    by_cases zero : high = 0 <;> simp [nonpositive, maxBonusNonpositive, zero]
  change Integer.evalEqz (if word32 (high == targetHigh) = 0 then word32 (high.slt targetHigh)
      else word32 (low.ult targetLow)) |||
        (if word32 (high == 0) = 0 then word32 (high.slt 0) else word32 (low == 0)) = _
  rw [word32_select, word32_select, rawLess, rawNonpositive, word32_eqz, word32_or]
  have admitted := curve_max_bonus_condition high low targetHigh targetLow
  change ((!less) || nonpositive) = false ↔ _ at admitted
  have verdict : word32 (!less || nonpositive) =
      if 0 < (high ++ low).toInt ∧ (high ++ low).toInt < (targetHigh ++ targetLow).toInt then
        0 else 1 := by
    cases invalid : (!less || nonpositive) with
    | false => rw [ite_eq_left (admitted.mp invalid)]; rfl
    | true =>
      have rejected : ¬(0 < (high ++ low).toInt ∧
          (high ++ low).toInt < (targetHigh ++ targetLow).toInt) := by
        intro valid
        have equal := admitted.mpr valid
        rw [invalid] at equal
        contradiction
      rw [ite_eq_right rejected]
      rfl
  exact verdict

private def targetCheckBit (high low : BitVec 64) : BitVec 32 :=
  let offset := low - (1000000000000000001 : BitVec 64)
  let carry := (Integer.evalRel .gtU low offset).setWidth 64
  let upper := Integer.evalRel .ltU offset 9000000000000000000
  let top := Integer.evalRel .eq (high + carry) 1
  Integer.evalEqz (upper &&& top)

private theorem target_check_bit (high low : BitVec 64) :
    targetCheckBit high low = if targetAccepted high low then 0 else 1 := by
  let offset := low - (1000000000000000001 : BitVec 64)
  unfold targetCheckBit targetAccepted
  dsimp only
  change Integer.evalEqz (Integer.evalRel .ltU offset 9000000000000000000 &&&
    Integer.evalRel .eq (high + (Integer.evalRel .gtU low offset).setWidth 64) 1) =
    (if offset.ult 9000000000000000000#64 &&
      (high + (BitVec.ofBool (offset.ult low)).setWidth 64 == 1) then 0 else 1)
  unfold Integer.evalRel Integer.evalEqz
  dsimp only
  have extend (bit : Bool) : ((BitVec.ofBool bit).setWidth 32).setWidth 64 =
      (BitVec.ofBool bit).setWidth 64 := by
    cases bit <;> rfl
  rw [extend]
  generalize offset.ult 9000000000000000000#64 = upper
  generalize (high + (BitVec.ofBool (offset.ult low)).setWidth 64 == 1) = equal
  cases upper <;> cases equal <;> rfl

private def targetLocals (before : Fin 8 → Value) (high low scratch : BitVec 64) : Array Value :=
  #[before 0, before 1, before 2, before 3, before 4, before 5, before 6, before 7,
    .i64 high, .i64 low, .i64 scratch]

/-- From the decoded target words, the released setter computes its signed
    target range check before evaluating the other liquidation parameters. -/
theorem loaded_curve_target_guard
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : curveTargetGuardChecked controller.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (unchanged : Fin 8 → Value) (high low scratch : BitVec 64) :
    let before := targetLocals unchanged high low scratch
    let after := targetLocals unchanged high low (low - 1000000000000000001)
    ∃ rest, targetTail controller.core = some (targetGuard ++ .localGet 2 :: rest) ∧
      VM.Advances (VM.step controller.core dispatch limits)
        (ReceiptSubtraction.frame state before (targetGuard ++ .localGet 2 :: rest))
        (ReceiptSubtraction.frame state after (.localGet 2 :: rest)
          [.i32 (if (1000000000000000000 : Int) < (high ++ low).toInt ∧
            (high ++ low).toInt ≤ 10000000000000000000 then 0 else 1)]) := by
  cases found : targetTail controller.core with
  | none => simp [curveTargetGuardChecked, found] at checked
  | some tail =>
    have prefixChecked : ReceiptSubtraction.checksPrefix (targetGuard ++ [.localGet 2]) tail = true := by
      simpa only [curveTargetGuardChecked, found, Option.any_some] using checked
    obtain ⟨rest, code⟩ := ReceiptSubtraction.checked_has_prefix prefixChecked
    refine ⟨rest, by simpa [List.append_assoc] using congrArg some code, ?_⟩
    have bit : targetCheckBit high low =
        if (1000000000000000000 : Int) < (high ++ low).toInt ∧
          (high ++ low).toInt ≤ 10000000000000000000 then 0 else 1 := by
      rw [target_check_bit]
      by_cases valid : (1000000000000000000 : Int) < (high ++ low).toInt ∧
          (high ++ low).toInt ≤ 10000000000000000000
      · rw [(curve_target_condition high low).mpr valid, ite_eq_left valid]
        rfl
      · have rejected : targetAccepted high low = false :=
          Bool.eq_false_iff.mpr (fun success => valid ((curve_target_condition high low).mp success))
        rw [rejected, ite_eq_right valid]
        rfl
    rw [← bit]
    exact .next rfl (.next rfl (.next rfl (.next rfl
      (.next rfl (.next rfl (.next rfl (.next rfl
      (.next rfl (.next rfl (.next rfl (.next rfl
      (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))))))))))))

private def curveCheckLocals (unchanged : Fin 7 → Value)
    (high low targetHigh targetLow : BitVec 64) : Array Value :=
  #[unchanged 0, .i64 high, .i64 low, unchanged 1, unchanged 2, unchanged 3,
    unchanged 4, unchanged 5, .i64 targetHigh, .i64 targetLow, unchanged 6]

/-- The checked signed max-bonus comparisons combine with the preceding target
    test and leave their joint rejection flag at the setter's actual branch. -/
theorem loaded_curve_max_bonus_guard
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : curveMaxBonusGuardChecked controller.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (unchanged : Fin 7 → Value) (high low targetHigh targetLow : BitVec 64) (targetFailed : BitVec 32) :
    let locals := curveCheckLocals unchanged high low targetHigh targetLow
    ∃ rest, maxBonusTail controller.core = some (maxBonusGuard ++ .brIf 1 :: rest) ∧
      VM.Advances (VM.step controller.core dispatch limits)
        (ReceiptSubtraction.frame state locals (maxBonusGuard ++ .brIf 1 :: rest) [.i32 targetFailed])
        (ReceiptSubtraction.frame state locals (.brIf 1 :: rest)
          [.i32 (targetFailed ||| if 0 < (high ++ low).toInt ∧
            (high ++ low).toInt < (targetHigh ++ targetLow).toInt then 0 else 1)]) := by
  cases found : maxBonusTail controller.core with
  | none => simp [curveMaxBonusGuardChecked, found] at checked
  | some tail =>
    have prefixChecked : ReceiptSubtraction.checksPrefix (maxBonusGuard ++ [.brIf 1]) tail = true := by
      simpa only [curveMaxBonusGuardChecked, found, Option.any_some] using checked
    obtain ⟨rest, code⟩ := ReceiptSubtraction.checked_has_prefix prefixChecked
    refine ⟨rest, by simpa [List.append_assoc] using congrArg some code, ?_⟩
    let locals := curveCheckLocals unchanged high low targetHigh targetLow
    let step := VM.step controller.core dispatch limits
    have select32 (cond yes no : BitVec 32) (remaining : List Instr) (stack : List Value) :
        step (ReceiptSubtraction.frame state locals (.select :: remaining)
          (.i32 cond :: .i32 no :: .i32 yes :: stack)) =
          .next (ReceiptSubtraction.frame state locals remaining
            (.i32 (if cond = 0 then no else yes) :: stack)) := by
      have selected : (if cond = (0 : BitVec 32) then Value.i32 no else Value.i32 yes) =
          Value.i32 (if cond = (0 : BitVec 32) then no else yes) := by
        split <;> rfl
      simpa only [step, ReceiptSubtraction.frame, selected] using
        VM.select_step controller.core dispatch limits (ReceiptSubtraction.frame state locals [] stack)
          remaining cond (.i32 yes) (.i32 no) rfl
    rw [← max_bonus_check_bit]
    exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
      (.next rfl (.next (select32 _ _ _ _ _) (.next rfl (.next rfl (.next rfl (.next rfl
      (.next rfl (.next rfl (.next rfl (.next rfl (.next (select32 _ _ _ _ _) (.next rfl
      (.next rfl .refl))))))))))))))))))))

/-- Taking the unsigned subtract-and-compare guard is equivalent to rejecting
    a bonus factor outside the accepted basis-point range. -/
theorem curve_bonus_guard_condition (bonus : BitVec 32) :
    Integer.evalRel .geU (bonus - 1) (10000 : BitVec 32) =
      if 0 < bonus.toNat ∧ bonus.toNat ≤ 10000 then 0 else 1 := by
  have range : (bonus - 1).toNat < 10000 ↔ 0 < bonus.toNat ∧ bonus.toNat ≤ 10000 := by
    by_cases zero : bonus.toNat = 0
    · have value : bonus = 0 := BitVec.eq_of_toNat_eq (by simpa using zero)
      subst bonus
      decide
    · have one : (1 : BitVec 32) ≤ bonus := by
        change (1 : Nat) ≤ bonus.toNat
        omega
      rw [BitVec.toNat_sub_of_le one]
      change bonus.toNat - 1 < 10000 ↔ 0 < bonus.toNat ∧ bonus.toNat ≤ 10000
      omega
  have branch : (10000 : BitVec 32).ule (bonus - 1) = true ↔
      ¬ (0 < bonus.toNat ∧ bonus.toNat ≤ 10000) := by
    rw [BitVec.ule_iff_toNat_le]
    change 10000 ≤ (bonus - 1).toNat ↔ _
    omega
  by_cases valid : 0 < bonus.toNat ∧ bonus.toNat ≤ 10000
  · have noBranch : (10000 : BitVec 32).ule (bonus - 1) = false :=
      Bool.eq_false_iff.mpr (fun taken => (branch.mp taken) valid)
    rw [ite_eq_left valid]
    change (BitVec.ofBool ((10000 : BitVec 32).ule (bonus - 1))).setWidth 32 = 0
    rw [noBranch]
    rfl
  · rw [ite_eq_right valid]
    change (BitVec.ofBool ((10000 : BitVec 32).ule (bonus - 1))).setWidth 32 = 1
    rw [branch.mpr valid]
    rfl

/-- Starting with the unpacked bonus factor on the operand stack, the checked
    export computes the entry condition without calling the host. -/
theorem loaded_curve_bonus_guard
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : curveBonusGuardChecked controller.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (bonus : BitVec 32) :
    ∃ rest, bonusTail controller.core = some (bonusGuard ++ .brIf 1 :: rest) ∧
      VM.Advances (VM.step controller.core dispatch limits)
        (ReceiptSubtraction.frame state state.frame.locals (bonusGuard ++ .brIf 1 :: rest) [.i32 bonus])
        (ReceiptSubtraction.frame state state.frame.locals (.brIf 1 :: rest)
          [.i32 (if 0 < bonus.toNat ∧ bonus.toNat ≤ 10000 then 0 else 1)]) := by
  cases found : bonusTail controller.core with
  | none => simp [curveBonusGuardChecked, found] at checked
  | some tail =>
    have prefixChecked : ReceiptSubtraction.checksPrefix (bonusGuard ++ [.brIf 1]) tail = true := by
      simpa only [curveBonusGuardChecked, found, Option.any_some] using checked
    obtain ⟨rest, code⟩ := ReceiptSubtraction.checked_has_prefix prefixChecked
    refine ⟨rest, by simpa [List.append_assoc] using congrArg some code, ?_⟩
    rw [← curve_bonus_guard_condition]
    exact .next rfl (.next rfl (.next rfl (.next rfl .refl)))

private def errorRead : MemoryOp := .load .i32 1 false 0 0

private def curveErrorWord : BitVec 64 := 575525617667

private def rejectCode : List Instr :=
  [.const (.i32 19042), .memory errorRead, .drop, .const (.i64 curveErrorWord),
    .call 78, .unreachable]

private def failBody : List Instr := [.localGet 0, .call 58, .drop]
private def failImport : Import := ⟨"x", "5", 0⟩
private def failType : FuncType := ⟨#[.i64], some .i64⟩
private def wrapperType : FuncType := ⟨#[.i64], none⟩

private def matchesCode (expected actual : List Instr) : Bool :=
  (actual.length == expected.length) && ReceiptSubtraction.checksPrefix expected actual

private theorem matches_code {expected actual : List Instr}
    (checked : matchesCode expected actual = true) : actual = expected := by
  have ⟨length, shapeChecked⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨suffix, rfl⟩ := ReceiptSubtraction.checked_has_prefix shapeChecked
  have empty : suffix = [] := by
    have count := beq_iff_eq.mp length
    simp [List.length_append] at count
    exact count
  simp [empty]

def curveRejectionChecked (wasm : Module) : Bool :=
  (liquidationCurveSite wasm).any (fun site => matchesCode rejectCode site.2) &&
    ((wasm.functions[78 - wasm.imports.size]?).any fun fn =>
      fn.locals.isEmpty && matchesCode failBody fn.body) &&
    decide (wasm.exports.any (fun entry => entry.name == "memory" &&
        entry.kind == .memory && entry.index == 0) = true ∧
      58 < wasm.imports.size ∧ wasm.imports.size ≤ 78 ∧
      wasm.imports[58]? = some failImport ∧
      (VM.functionType wasm 58).toOption = some failType ∧
      (VM.functionType wasm 78).toOption = some wrapperType)

private theorem type_of_option {wasm : Module} {index : Nat} {ty : FuncType}
    (found : (VM.functionType wasm index).toOption = some ty) :
    VM.functionType wasm index = .ok ty := by
  cases code : VM.functionType wasm index <;> simp_all [Except.toOption]

/-- A taken parameter-rejection branch exits the two checked validation blocks,
    enters the released fail wrapper, and traps with InvalidLiquidationCurve.
    The trace retains the current frame's Host state until outer rollback. -/
theorem loaded_curve_rejects_parameters
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (checked : curveRejectionChecked controller.core = true)
    (ctx : SorobanLean.Host.GuestLedger.Context) (child : SorobanLean.Host.LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State SorobanLean.Host.GuestLedger.State)
    (inner : VM.Label) (remaining : List Instr) (memory : MemoryState) (byte : BitVec 32)
    (blocks : state.frame.labels = [inner, ⟨.block, none, [], rejectCode⟩])
    (visible : state.inst.memory = some memory)
    (read : Memory.loadU 32 1 memory.bytes 19042 0 = .ok byte)
    (capacity : 1 ≤ limits.locals) :
    let dispatch := SorobanLean.Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
    ∃ innerCode final, liquidationCurveSite controller.core = some (innerCode, rejectCode) ∧
      VM.Terminates (VM.step controller.core dispatch limits)
        (ReceiptSubtraction.frame state state.frame.locals (.brIf 1 :: remaining) [.i32 1])
        8 (.error (.hostError 0 134)) final ∧ final.host = state.host := by
  open SorobanLean.Host in
  dsimp only
  have ⟨sitesAndWrapper, importsChecked⟩ := Bool.and_eq_true_iff.mp checked
  have ⟨siteChecked, wrapperChecked⟩ := Bool.and_eq_true_iff.mp sitesAndWrapper
  obtain ⟨memoryExported, isImport, isDefined, foundImport, importType, fnType⟩ :=
    of_decide_eq_true importsChecked
  have site : ∃ innerCode, liquidationCurveSite controller.core = some (innerCode, rejectCode) := by
    cases found : liquidationCurveSite controller.core with
    | none => simp [found] at siteChecked
    | some pair =>
      obtain ⟨innerCode, tail⟩ := pair
      have exactTail := matches_code (by simpa [found] using siteChecked)
      exact ⟨innerCode, by rw [exactTail]⟩
  obtain ⟨innerCode, foundSite⟩ := site
  have wrapper : ∃ fn, controller.core.functions[78 - controller.core.imports.size]? = some fn ∧
      fn.locals = #[] ∧ fn.body = failBody := by
    cases found : controller.core.functions[78 - controller.core.imports.size]? with
    | none => simp [found] at wrapperChecked
    | some fn =>
      have accepted : fn.locals.isEmpty && matchesCode failBody fn.body = true := by
        simpa [found] using wrapperChecked
      have ⟨empty, body⟩ := Bool.and_eq_true_iff.mp accepted
      exact ⟨fn, rfl, Array.isEmpty_iff.mp empty, matches_code body⟩
  obtain ⟨fn, foundFunction, empty, body⟩ := wrapper
  let dispatch := LinkedLedger.contractFrameHost protocol controller.core ctx child
  let step := VM.step controller.core dispatch limits
  let branchState := ReceiptSubtraction.frame state state.frame.locals remaining
  let atTail := { (ReceiptSubtraction.frame state state.frame.locals rejectCode) with
    frame := { (ReceiptSubtraction.frame state state.frame.locals rejectCode).frame with labels := [] } }
  let before := ReceiptSubtraction.frame state state.frame.locals (.brIf 1 :: remaining) [.i32 1]
  have branched : step before = .next atTail := by
    let target : VM.Label := ⟨.block, none, [], rejectCode⟩
    have selected : branchState.frame.labels.drop 1 = [target] := by
      simp [branchState, ReceiptSubtraction.frame, blocks, target]
    have taken : step (ReceiptSubtraction.frame state state.frame.locals (.br 1 :: remaining)) =
        .next atTail :=
      VM.branch_to_block controller.core dispatch limits branchState 1 remaining target [] selected rfl
    have condition := VM.branch_if_step controller.core dispatch limits
      (ReceiptSubtraction.frame state state.frame.locals remaining [.i32 1]) 1 remaining
    have nonzero : (1 : BitVec 32) ≠ 0 := by decide
    simp only [step, atTail, ReceiptSubtraction.frame] at taken
    simp only [ReceiptSubtraction.frame, nonzero, ↓reduceIte] at condition
    rw [taken] at condition
    exact condition
  let callState := ReceiptSubtraction.frame atTail state.frame.locals [.call 78, .unreachable] [.i64 curveErrorWord]
  let startWrapper : VM.State GuestLedger.State := { callState with
    frame := { result := none, locals := #[.i64 curveErrorWord], code := failBody }
    callers := {callState.frame with code := [.unreachable], stack := []} :: callState.callers }
  have entered : step callState = .next startWrapper := by
    have enter := VM.call_defined_step controller.core dispatch limits callState [.unreachable]
      78 wrapperType fn isDefined foundFunction (type_of_option fnType)
    simpa [step, callState, startWrapper, ReceiptSubtraction.frame, wrapperType, empty, body,
      Value.type, Nat.not_lt.mpr capacity] using enter
  let atError := ReceiptSubtraction.frame startWrapper startWrapper.frame.locals
    [.call 58, .drop] [.i64 curveErrorWord]
  let final := ReceiptSubtraction.frame startWrapper startWrapper.frame.locals [.drop] [.i64 curveErrorWord]
  have signedRequest : state.host.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.host.objects failImport #[.i64 curveErrorWord]) = none := by
    cases state.host.signedAuthorization <;> rfl
  have routed := LinkedLedger.contractFrameHost_ledger protocol controller.core ctx child
    failImport #[.i64 curveErrorWord] state.inst.memory state.host memoryExported rfl rfl
    (.inl (by decide)) rfl signedRequest
  have reply : dispatch failImport #[.i64 curveErrorWord] state.inst.memory state.host =
      ⟨.error (.hostError 0 134), state.inst.memory, state.host⟩ :=
    routed.trans (GuestError.fail_wire curveErrorWord ⟨0, 134⟩ state.inst.memory state.host rfl)
  have trapped : step atError = .done (.error (.hostError 0 134)) final := by
    have call := VM.call_import_step controller.core dispatch limits atError [.drop]
      58 failType failImport isImport foundImport (type_of_option importType)
    simpa [step, atError, final, startWrapper, callState, atTail, ReceiptSubtraction.frame,
      failType, Value.type, reply] using call
  exact ⟨innerCode, final, foundSite, .next branched (.next rfl
    (.next (ReceiptSubtraction.step_load_i32 _ _ _ atTail memory 19042 0 1 0 byte [] _ (by decide) visible read)
      (.next rfl (.next rfl (.next entered (.next rfl (.done trapped))))))), rfl⟩

private def factorLocals (unchanged : Fin 7 → Value) (high low : BitVec 64) (i : Fin 8) : Value :=
  (#[unchanged 0, .i64 high, .i64 low, unchanged 1, unchanged 2, unchanged 3,
    unchanged 4, unchanged 5] : Array Value)[i.val]'i.isLt

/-- An invalid decoded target or max-bonus health factor follows the two
    comparison sequences into the released Controller's contract error. -/
theorem loaded_curve_rejects_health_factors
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (targetChecked : curveTargetGuardChecked controller.core = true)
    (maxBonusChecked : curveMaxBonusGuardChecked controller.core = true)
    (rejectionChecked : curveRejectionChecked controller.core = true)
    (ctx : SorobanLean.Host.GuestLedger.Context) (child : SorobanLean.Host.LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State SorobanLean.Host.GuestLedger.State)
    (unchanged : Fin 7 → Value) (high low targetHigh targetLow scratch : BitVec 64)
    (invalid :
      ¬ ((1000000000000000000 : Int) < (targetHigh ++ targetLow).toInt ∧
        (targetHigh ++ targetLow).toInt ≤ 10000000000000000000) ∨
      ¬ (0 < (high ++ low).toInt ∧ (high ++ low).toInt < (targetHigh ++ targetLow).toInt))
    (inner : VM.Label) (memory : MemoryState) (byte : BitVec 32)
    (blocks : state.frame.labels = [inner, ⟨.block, none, [], rejectCode⟩])
    (visible : state.inst.memory = some memory)
    (read : Memory.loadU 32 1 memory.bytes 19042 0 = .ok byte)
    (capacity : 1 ≤ limits.locals) :
    let dispatch := SorobanLean.Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
    ∃ code steps final, targetTail controller.core = some code ∧
      VM.Terminates (VM.step controller.core dispatch limits)
        (ReceiptSubtraction.frame state
          (targetLocals (factorLocals unchanged high low) targetHigh targetLow scratch) code)
        steps (.error (.hostError 0 134)) final ∧ final.host = state.host := by
  dsimp only
  let dispatch := SorobanLean.Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
  let unchangedAfter := fun i : Fin 7 =>
    if i = 6 then .i64 (targetLow - 1000000000000000001) else unchanged i
  obtain ⟨rest, targetCode, targetTrace⟩ := loaded_curve_target_guard controller targetChecked
    dispatch limits state (factorLocals unchanged high low) targetHigh targetLow scratch
  obtain ⟨suffix, maxBonusCode, maxBonusTrace⟩ := loaded_curve_max_bonus_guard controller
    maxBonusChecked dispatch limits state unchangedAfter high low targetHigh targetLow
    (if (1000000000000000000 : Int) < (targetHigh ++ targetLow).toInt ∧
      (targetHigh ++ targetLow).toInt ≤ 10000000000000000000 then 0 else 1)
  have adjacent : maxBonusTail controller.core = (targetTail controller.core).map (·.drop 16) := by
    cases body : liquidationCurveBody controller.core <;>
      simp [maxBonusTail, targetTail, body, List.drop_drop]
  have code : .localGet 2 :: rest = maxBonusGuard ++ .brIf 1 :: suffix := by
    rw [adjacent, targetCode] at maxBonusCode
    exact Option.some.inj (by simpa [targetGuard] using maxBonusCode)
  have locals :
      targetLocals (factorLocals unchanged high low) targetHigh targetLow
          (targetLow - 1000000000000000001) =
        curveCheckLocals unchangedAfter high low targetHigh targetLow := by
    rfl
  have failed :
      (if (1000000000000000000 : Int) < (targetHigh ++ targetLow).toInt ∧
        (targetHigh ++ targetLow).toInt ≤ 10000000000000000000 then (0 : BitVec 32) else 1) |||
      (if 0 < (high ++ low).toInt ∧ (high ++ low).toInt < (targetHigh ++ targetLow).toInt
        then 0 else 1) = 1 := by
    split
    next validTarget =>
      split
      next validMax => exact (invalid.elim (fun bad => bad validTarget) (fun bad => bad validMax)).elim
      next => rfl
    next => split <;> rfl
  let beforeBranch := ReceiptSubtraction.frame state
    (curveCheckLocals unchangedAfter high low targetHigh targetLow) []
  obtain ⟨_, final, _, trap, sameHost⟩ := loaded_curve_rejects_parameters controller rejectionChecked
    ctx child limits beforeBranch inner suffix memory byte blocks visible read capacity
  rw [failed] at maxBonusTrace
  change VM.Terminates (VM.step controller.core dispatch limits)
    (ReceiptSubtraction.frame state (curveCheckLocals unchangedAfter high low targetHigh targetLow)
      (.brIf 1 :: suffix) [.i32 1]) 8 (.error (.hostError 0 134)) final at trap
  have trace := (by
    exact targetTrace.trans (by simpa only [locals, code] using maxBonusTrace) :
    VM.Advances (VM.step controller.core dispatch limits)
      (ReceiptSubtraction.frame state
        (targetLocals (factorLocals unchanged high low) targetHigh targetLow scratch)
        (targetGuard ++ .localGet 2 :: rest))
      (ReceiptSubtraction.frame state (curveCheckLocals unchangedAfter high low targetHigh targetLow)
        (.brIf 1 :: suffix) [.i32 1]))
  obtain ⟨steps, terminated⟩ := trace.thenTerminates trap
  exact ⟨_, steps, final, targetCode, terminated, sameHost⟩

/-- An out-of-range decoded bonus follows its own comparison into the same
    released contract error, without changing the current Host state. -/
theorem loaded_curve_rejects_bonus
    {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (bonusChecked : curveBonusGuardChecked controller.core = true)
    (rejectionChecked : curveRejectionChecked controller.core = true)
    (ctx : SorobanLean.Host.GuestLedger.Context) (child : SorobanLean.Host.LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State SorobanLean.Host.GuestLedger.State)
    (bonus : BitVec 32) (invalid : ¬ (0 < bonus.toNat ∧ bonus.toNat ≤ 10000))
    (inner : VM.Label) (memory : MemoryState) (byte : BitVec 32)
    (blocks : state.frame.labels = [inner, ⟨.block, none, [], rejectCode⟩])
    (visible : state.inst.memory = some memory)
    (read : Memory.loadU 32 1 memory.bytes 19042 0 = .ok byte)
    (capacity : 1 ≤ limits.locals) :
    let dispatch := SorobanLean.Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
    ∃ code steps final, bonusTail controller.core = some code ∧
      VM.Terminates (VM.step controller.core dispatch limits)
        (ReceiptSubtraction.frame state state.frame.locals code [.i32 bonus])
        steps (.error (.hostError 0 134)) final ∧ final.host = state.host := by
  dsimp only
  let dispatch := SorobanLean.Host.LinkedLedger.contractFrameHost protocol controller.core ctx child
  obtain ⟨rest, code, trace⟩ := loaded_curve_bonus_guard controller bonusChecked dispatch limits state bonus
  obtain ⟨_, final, _, trap, sameHost⟩ := loaded_curve_rejects_parameters controller rejectionChecked
    ctx child limits state inner rest memory byte blocks visible read capacity
  simp only [invalid, ↓reduceIte] at trace
  obtain ⟨steps, terminated⟩ := trace.thenTerminates trap
  exact ⟨_, steps, final, code, terminated, sameHost⟩

end LendingConfig

#audit_soroban_theorem LendingConfig.curve_max_bonus_condition
#audit_soroban_theorem LendingConfig.loaded_curve_max_bonus_guard
#audit_soroban_theorem LendingConfig.curve_target_condition
#audit_soroban_theorem LendingConfig.loaded_curve_target_guard
#audit_soroban_theorem LendingConfig.curve_bonus_guard_condition
#audit_soroban_theorem LendingConfig.loaded_curve_bonus_guard
#audit_soroban_theorem LendingConfig.loaded_curve_rejects_parameters
#audit_soroban_theorem LendingConfig.loaded_curve_rejects_health_factors
#audit_soroban_theorem LendingConfig.loaded_curve_rejects_bonus

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingConfig.curveTargetGuardChecked controller.core do
    throw (IO.userError "Controller liquidation curve target guard differs from the checked release")
  unless LendingConfig.curveMaxBonusGuardChecked controller.core do
    throw (IO.userError "Controller max-bonus health factor guard differs from the checked release")
  unless LendingConfig.curveBonusGuardChecked controller.core do
    throw (IO.userError "Controller liquidation curve bonus guard differs from the checked release")
  unless LendingConfig.curveRejectionChecked controller.core do
    throw (IO.userError "Controller liquidation curve rejection differs from the checked release")
  IO.println "Controller liquidation curve parameter guards and rejection match."
