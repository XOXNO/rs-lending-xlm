import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingVerification.LossAllocationDispatch

open SorobanLean.Wasm

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none else wasm.functions[index - wasm.imports.size]?

private def load64 (offset : BitVec 32) : Instr :=
  .memory (.load .i64 8 false 3 offset)

private def store64 (offset : BitVec 32) : Instr :=
  .memory (.store .i64 8 3 offset)

private def checksLossPrefix (needle code : List Instr) : Bool :=
  match needle.getLast? with
  | some (.br depth) =>
    LendingSupply.ReceiptSubtraction.checksPrefix needle.dropLast code &&
      match code.drop (needle.length - 1) with
      | .br found :: _ => depth == found
      | _ => false
  | _ => LendingSupply.ReceiptSubtraction.checksPrefix needle code

private def containsTree (needle : List Instr) : List Instr → Bool
  | [] => false
  | code@(.block _ body :: rest) =>
      checksLossPrefix needle code ||
        containsTree needle body || containsTree needle rest
  | code@(.loop _ body :: rest) =>
      checksLossPrefix needle code ||
        containsTree needle body || containsTree needle rest
  | code@(.ite _ yes no :: rest) =>
      checksLossPrefix needle code ||
        containsTree needle yes || containsTree needle no || containsTree needle rest
  | code@(_ :: rest) =>
      checksLossPrefix needle code || containsTree needle rest

private def depositReclassification : List Instr :=
  [.localGet 1, .localGet 1, load64 176, .localGet 1, load64 184,
   .localGet 9, .localGet 10, .call 66,
   .localGet 1, .localGet 1, load64 8, .localTee 5, store64 184,
   .localGet 1, .localGet 1, load64 0, .localTee 6, store64 176,
   .localGet 1, load64 144, .localGet 1, load64 152,
   .localGet 6, .localGet 5, .call 64, .br 1]

private def debtValuation : List Instr :=
  [.localGet 1, .localGet 9, .localGet 10,
   .localGet 1, load64 192, .localGet 1, load64 200, .call 90,
   .localGet 1, load64 8, .localSet 11,
   .localGet 1, load64 0, .localSet 13,
   .localGet 1, .const (.i32 432), .numeric (.bin .i32 .add),
   .localGet 1, load64 144, .localGet 1, load64 152,
   .localGet 1, load64 208, .localTee 15,
   .localGet 1, load64 216, .localTee 16, .call 60]

private def cappedRemaining : List Instr :=
  [.localGet 1, .localGet 6, .localGet 5,
   .localGet 6, .localGet 13, .localGet 6, .localGet 13,
   .numeric (.rel .i64 .ltU),
   .localGet 5, .localGet 11, .numeric (.rel .i64 .ltS),
   .localGet 5, .localGet 11, .numeric (.rel .i64 .eq), .select,
   .localTee 2, .select,
   .localGet 5, .localGet 11, .localGet 2, .select, .call 63]

private def newIndexAndFloor : List Instr :=
  [.localGet 1, .localGet 1, load64 0, .localGet 1, load64 8,
   .localGet 6, .localGet 5, .call 163,
   .localGet 1, .localGet 15, .localGet 16,
   .localGet 1, load64 0, .localGet 1, load64 8, .call 89,
   .localGet 1, .localGet 1, load64 8, .localTee 5, .const (.i64 54210),
   .localGet 1, load64 0, .localTee 6, .const (.i64 2003764205206896640),
   .numeric (.rel .i64 .gtU),
   .localGet 5, .const (.i64 54210), .numeric (.rel .i64 .gtS),
   .localGet 5, .const (.i64 54210), .numeric (.rel .i64 .eq), .select,
   .localTee 2, .select, store64 216,
   .localGet 1, .localGet 6, .const (.i64 2003764205206896640),
   .localGet 2, .select, store64 208]

private def burnDebtShares : List Instr :=
  [.localGet 1, .const (.i32 128), .numeric (.bin .i32 .add),
   .localGet 9, .localGet 10, .call 67]

/-- Checks the exact release export index and the critical nested sequences of
    both `seize_positions` modes. Deposit mode uses checked addition followed
    by the revenue-backed assertion. Borrow mode performs ceil debt valuation,
    half-up supplied valuation, caps the loss, subtracts the remaining value,
    floors both ratio operations, clamps the supply index to RAY/1000, and only
    then burns the debt shares. -/
def poolLossAllocationDispatchChecked (wasm : Module) : Bool :=
  decide ((wasm.exports.find? (·.name == "seize_positions")).map (·.index) = some 162 ∧
    (VM.functionType wasm 162).toOption = some ⟨#[.i64], some .i64⟩) &&
  (functionAt wasm 162).any (fun fn =>
    containsTree depositReclassification fn.body &&
    containsTree debtValuation fn.body &&
    containsTree cappedRemaining fn.body &&
    containsTree newIndexAndFloor fn.body &&
    containsTree burnDebtShares fn.body)

theorem checked_release_contains_both_loss_modes {wasm : Module}
    (checked : poolLossAllocationDispatchChecked wasm = true) :
    ∃ fn, functionAt wasm 162 = some fn ∧
      containsTree depositReclassification fn.body = true ∧
      containsTree debtValuation fn.body = true ∧
      containsTree cappedRemaining fn.body = true ∧
      containsTree newIndexAndFloor fn.body = true ∧
      containsTree burnDebtShares fn.body = true := by
  unfold poolLossAllocationDispatchChecked at checked
  obtain ⟨_, sequences⟩ := Bool.and_eq_true_iff.mp checked
  cases found : functionAt wasm 162 with
  | none => simp [found] at sequences
  | some fn =>
      rw [found, Option.any_some] at sequences
      simp only [Bool.and_eq_true] at sequences
      obtain ⟨⟨⟨⟨deposit, debt⟩, capped⟩, index⟩, burned⟩ := sequences
      exact ⟨fn, rfl, deposit, debt, capped, index, burned⟩

end LendingVerification.LossAllocationDispatch

#audit_soroban_theorem LendingVerification.LossAllocationDispatch.checked_release_contains_both_loss_modes
