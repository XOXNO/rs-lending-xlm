import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingConfig

open SorobanLean.Wasm
open LendingSupply

private def bonusGuard : List Instr :=
  [.const (.i32 1), .numeric (.bin .i32 .sub), .const (.i32 10000),
    .numeric (.rel .i32 .geU)]

private def liquidationCurveBody (wasm : Module) : Option (List Instr) := do
  let entry ← wasm.exports.find? (fun entry => entry.name == "set_spoke_liquidation_curve" &&
    entry.kind == .func)
  guard (wasm.imports.size ≤ entry.index)
  let fn ← wasm.functions[entry.index - wasm.imports.size]?
  let .block none (.block none inner :: _) :: _ := fn.body.drop 5 | none
  return inner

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

end LendingConfig

#audit_soroban_theorem LendingConfig.curve_target_condition
#audit_soroban_theorem LendingConfig.loaded_curve_target_guard
#audit_soroban_theorem LendingConfig.curve_bonus_guard_condition
#audit_soroban_theorem LendingConfig.loaded_curve_bonus_guard

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingConfig.curveTargetGuardChecked controller.core do
    throw (IO.userError "Controller liquidation curve target guard differs from the checked release")
  unless LendingConfig.curveBonusGuardChecked controller.core do
    throw (IO.userError "Controller liquidation curve bonus guard differs from the checked release")
  IO.println "Controller liquidation curve target and bonus guards match."
