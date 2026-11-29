import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingConfig

open SorobanLean.Wasm
open LendingSupply

private def bonusGuard : List Instr :=
  [.const (.i32 1), .numeric (.bin .i32 .sub), .const (.i32 10000),
    .numeric (.rel .i32 .geU)]

private def bonusTail (wasm : Module) : Option (List Instr) := do
  let entry ← wasm.exports.find? (fun entry => entry.name == "set_spoke_liquidation_curve" &&
    entry.kind == .func)
  guard (wasm.imports.size ≤ entry.index)
  let fn ← wasm.functions[entry.index - wasm.imports.size]?
  let .block none (.block none inner :: _) :: _ := fn.body.drop 5 | none
  return inner.drop 88

def curveBonusGuardChecked (wasm : Module) : Bool :=
  (bonusTail wasm).any (ReceiptSubtraction.checksPrefix (bonusGuard ++ [.brIf 1]))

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

#audit_soroban_theorem LendingConfig.curve_bonus_guard_condition
#audit_soroban_theorem LendingConfig.loaded_curve_bonus_guard

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingConfig.curveBonusGuardChecked controller.core do
    throw (IO.userError "Controller liquidation curve bonus guard differs from the checked release")
  IO.println "Controller liquidation curve bonus guard matches."
