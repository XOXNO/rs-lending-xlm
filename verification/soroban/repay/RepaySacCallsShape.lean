import RepayMeasuredHandoff
import BalanceRequest
import TransferRequest

namespace LendingRepay.SacCalls

open SorobanLean.Wasm

def beforeBalance : List Instr := [.localGet 7, .localGet 1, .localGet 3, .call 76]

def saveBalance : List Instr :=
  [.localGet 7, .memory (.load .i64 8 false 3 0), .localSet 8,
    .localGet 7, .memory (.load .i64 8 false 3 8), .localSet 9]

def transfer : List Instr :=
  [.localGet 1, .localGet 2, .localGet 3, .localGet 4, .localGet 5, .call 187]

def measurementCalls : List Instr := beforeBalance ++ saveBalance ++ transfer ++ beforeBalance

def positiveArm (wasm : Module) : Option (List Instr) := do
  guard (wasm.imports.size ≤ 213)
  let entry ← wasm.functions[213 - wasm.imports.size]?
  let .block none block :: _ := entry.body.drop 5 | none
  let .ite none positive [] :: _ := block.drop 9 | none
  return positive

def checked (wasm : Module) : Bool :=
  (positiveArm wasm).any (LendingSupply.ReceiptSubtraction.checksPrefix measurementCalls) &&
  LendingRepay.MeasuredHandoff.measurementReturnChecked wasm &&
  LendingSupply.BalanceRequest.controllerBalanceRequestsChecked wasm &&
  LendingSupply.BalanceRequest.controllerBalanceVectorImportChecked wasm &&
  LendingSupply.TransferRequest.transferHelpersChecked wasm

theorem calls_shape {wasm : Module} (accepted : checked wasm = true) :
    ∃ continuation, positiveArm wasm = some (measurementCalls ++ continuation) ∧
      LendingRepay.MeasuredHandoff.measurementFinish wasm = some continuation := by
  simp only [checked, Bool.and_eq_true] at accepted
  have prefixChecked := accepted.1.1.1.1
  cases found : positiveArm wasm with
  | none => simp [found] at prefixChecked
  | some code =>
    have fit : LendingSupply.ReceiptSubtraction.checksPrefix measurementCalls code = true := by
      simpa only [found, Option.any_some] using prefixChecked
    obtain ⟨rest, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix fit
    have finish : LendingRepay.MeasuredHandoff.measurementFinish wasm =
        (positiveArm wasm >>= fun code =>
          if LendingSupply.ReceiptSubtraction.checksPrefix measurementCalls code then
            some (code.drop measurementCalls.length) else none) := by
      unfold LendingRepay.MeasuredHandoff.measurementFinish positiveArm
      by_cases defined : wasm.imports.size ≤ 213
      · simp only [guard, defined, ite_true, Bind.bind, Pure.pure, Option.bind_some]
        cases selected : wasm.functions[213 - wasm.imports.size]? with
        | none => rfl
        | some fn =>
          simp only [Option.bind_some]
          split <;> rename_i blockShape
          · rw [blockShape]
            dsimp only
            split <;> rename_i armShape
            · rw [armShape]
              dsimp only
              split <;> rename_i condition
              · change LendingSupply.ReceiptSubtraction.checksPrefix measurementCalls _ = true at condition
                simp only [Option.bind_some, ite_eq_left condition]
                rfl
              · change ¬LendingSupply.ReceiptSubtraction.checksPrefix measurementCalls _ = true at condition
                simp only [Option.bind_some, ite_eq_right condition]
                rfl
            · split <;> simp_all [Option.bind]
          · split <;> simp_all [Option.bind]
      · simp [guard, defined, Bind.bind, Option.bind, failure]
    refine ⟨rest, rfl, ?_⟩
    rw [finish, found]
    simp [Bind.bind, Option.bind, fit]

end LendingRepay.SacCalls

#audit_soroban_theorem LendingRepay.SacCalls.calls_shape
