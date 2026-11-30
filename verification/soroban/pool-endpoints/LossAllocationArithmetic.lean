import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingVerification.LossAllocationArithmetic

open SorobanLean.Wasm
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix)

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none else wasm.functions[index - wasm.imports.size]?

private def load8 : Instr := .memory (.load .i32 1 false 0 0)
private def store64 (offset : BitVec 32) : Instr := .memory (.store .i64 8 3 offset)

private def checkedSub128Body : List Instr :=
  [.localGet 1, .localGet 3, .numeric (.rel .i64 .ltU), .localTee 5,
   .localGet 2, .localGet 4, .numeric (.rel .i64 .ltS),
   .localGet 2, .localGet 4, .numeric (.rel .i64 .eq), .select,
   .numeric (.eqz .i32),
   .localGet 2, .localGet 4, .numeric (.bin .i64 .or),
   .const (.i64 0), .numeric (.rel .i64 .geS),
   .numeric (.bin .i32 .and), .numeric (.eqz .i32),
   .ite none
     [.const (.i32 16880), load8, .drop, .const (.i64 141733920771),
      .call 45, .unreachable]
     [],
   .localGet 0, .localGet 1, .localGet 3, .numeric (.bin .i64 .sub), store64 0,
   .localGet 0, .localGet 2, .localGet 4, .numeric (.bin .i64 .sub),
   .localGet 5, .numeric (.extendI32 false), .numeric (.bin .i64 .sub), store64 8]

private def requireAtLeastBody : List Instr :=
  [.localGet 0, .localGet 2, .numeric (.rel .i64 .geU),
   .localGet 1, .localGet 3, .numeric (.rel .i64 .geS),
   .localGet 1, .localGet 3, .numeric (.rel .i64 .eq), .select,
   .numeric (.eqz .i32),
   .ite none
     [.const (.i32 16880), load8, .drop, .const (.i64 146028888067),
      .call 45, .unreachable]
     []]

private def checkedAdd128Body : List Instr :=
  [.localGet 2, .localGet 4, .numeric (.bin .i64 .xor), .const (.i64 (-1)),
   .numeric (.bin .i64 .xor),
   .localGet 2, .localGet 1, .localGet 1, .localGet 3,
   .numeric (.bin .i64 .add), .localTee 3, .numeric (.rel .i64 .gtU),
   .numeric (.extendI32 false),
   .localGet 2, .localGet 4, .numeric (.bin .i64 .add),
   .numeric (.bin .i64 .add), .localTee 1,
   .numeric (.bin .i64 .xor), .numeric (.bin .i64 .and),
   .const (.i64 0), .numeric (.rel .i64 .ltS),
   .ite none
     [.const (.i32 16880), load8, .drop, .const (.i64 141733920771),
      .call 45, .unreachable]
     [],
   .localGet 0, .localGet 3, store64 0,
   .localGet 0, .localGet 1, store64 8]

private def exactBody (wasm : Module) (index : Nat) (body : List Instr) : Bool :=
  (functionAt wasm index).any fun fn =>
    checksPrefix body fn.body && decide (fn.body.length = body.length)

/-- Release-shape checker for the exact two-limb operations used by Pool
    `seize_positions`: f63 burns debt shares with an underflow/sign guard, f64
    rejects revenue above total supplied shares, and f66 performs the checked
    addition used for deposit-to-revenue reclassification. -/
def poolLossAllocationArithmeticChecked (wasm : Module) : Bool :=
  decide ((VM.functionType wasm 63).toOption =
      some ⟨#[.i32, .i64, .i64, .i64, .i64], none⟩ ∧
    (VM.functionType wasm 64).toOption = some ⟨#[.i64, .i64, .i64, .i64], none⟩ ∧
    (VM.functionType wasm 66).toOption =
      some ⟨#[.i32, .i64, .i64, .i64, .i64], none⟩) &&
    exactBody wasm 63 checkedSub128Body &&
    exactBody wasm 64 requireAtLeastBody &&
    exactBody wasm 66 checkedAdd128Body

private theorem exact_of_checked {wasm : Module} {index : Nat} {expected : List Instr}
    (checked : exactBody wasm index expected = true) :
    ∃ fn, functionAt wasm index = some fn ∧ fn.body = expected := by
  unfold exactBody at checked
  cases found : functionAt wasm index with
  | none => simp [found] at checked
  | some fn =>
      rw [found, Option.any_some] at checked
      obtain ⟨prefixMatches, sameLength⟩ := Bool.and_eq_true_iff.mp checked
      obtain ⟨rest, body⟩ := checked_has_prefix prefixMatches
      have length := of_decide_eq_true sameLength
      rw [body, List.length_append] at length
      have empty : rest = [] := List.length_eq_zero_iff.mp (by omega)
      exact ⟨fn, rfl, by simpa only [empty, List.append_nil] using body⟩

theorem checked_release_uses_guarded_loss_arithmetic {wasm : Module}
    (checked : poolLossAllocationArithmeticChecked wasm = true) :
    (∃ fn, functionAt wasm 63 = some fn ∧ fn.body = checkedSub128Body) ∧
    (∃ fn, functionAt wasm 64 = some fn ∧ fn.body = requireAtLeastBody) ∧
    (∃ fn, functionAt wasm 66 = some fn ∧ fn.body = checkedAdd128Body) := by
  unfold poolLossAllocationArithmeticChecked at checked
  obtain ⟨⟨⟨_, sub⟩, backed⟩, add⟩ := by
    simpa only [Bool.and_eq_true] using checked
  exact ⟨exact_of_checked sub, exact_of_checked backed, exact_of_checked add⟩

def ray : Int := 1000000000000000000000000000
def supplyIndexFloor : Int := ray / 1000

def halfUp (a b denominator : Int) : Int := (a * b + denominator / 2) / denominator
def floorMul (a b denominator : Int) : Int := (a * b) / denominator

/-- Mathematical summary of the release source's bad-debt write. `none` is
    the exact zero-supply no-op; otherwise the debt is capped at the half-up
    total supplied value, the remaining ratio and new index are floored, and
    the index is clamped to RAY/1000. -/
def socializedSupplyIndex (supplied supplyIndex badDebt : Int) : Option Int :=
  let total := halfUp supplied supplyIndex ray
  if total = 0 then none
  else
    let capped := min badDebt total
    let remaining := total - capped
    let factor := floorMul remaining ray total
    some (max supplyIndexFloor (floorMul supplyIndex factor ray))

def debtSharesAfterSeize (debtShares seizedShares : Int) : Int := debtShares - seizedShares
def revenueAfterSeize (revenue seizedSupplyShares : Int) : Int := revenue + seizedSupplyShares

theorem debt_share_conservation (debtShares seizedShares : Int) :
    debtSharesAfterSeize debtShares seizedShares + seizedShares = debtShares := by
  simp [debtSharesAfterSeize]

theorem deposit_reclassification_conservation (revenue seizedSupplyShares : Int) :
    revenueAfterSeize revenue seizedSupplyShares - revenue = seizedSupplyShares := by
  unfold revenueAfterSeize
  omega

theorem socialization_zero_supply_noop {supplied supplyIndex badDebt : Int}
    (zero : halfUp supplied supplyIndex ray = 0) :
    socializedSupplyIndex supplied supplyIndex badDebt = none := by
  simp [socializedSupplyIndex, zero]

theorem socialization_respects_floor {supplied supplyIndex badDebt newIndex : Int}
    (result : socializedSupplyIndex supplied supplyIndex badDebt = some newIndex) :
    supplyIndexFloor ≤ newIndex := by
  unfold socializedSupplyIndex at result
  dsimp only at result
  split at result
  · contradiction
  · simp only [Option.some.injEq] at result
    subst newIndex
    exact Int.le_max_left _ _

end LendingVerification.LossAllocationArithmetic

#audit_soroban_theorem LendingVerification.LossAllocationArithmetic.checked_release_uses_guarded_loss_arithmetic
#audit_soroban_theorem LendingVerification.LossAllocationArithmetic.debt_share_conservation
#audit_soroban_theorem LendingVerification.LossAllocationArithmetic.deposit_reclassification_conservation
#audit_soroban_theorem LendingVerification.LossAllocationArithmetic.socialization_zero_supply_noop
#audit_soroban_theorem LendingVerification.LossAllocationArithmetic.socialization_respects_floor
