import ReceiptSubtraction
import PauseSymbol
import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit

namespace LendingVerification.BadDebtGate

open SorobanLean.Wasm

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none else wasm.functions[index - wasm.imports.size]?

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) :=
  (functionAt wasm index).map (·.body)

private def load64 (offset : BitVec 32) : Instr :=
  .memory (.load .i64 8 false 3 offset)

private def load8 (offset : BitVec 32) : Instr :=
  .memory (.load .i32 1 false 0 offset)

private def cleanEntry : Nat := 362
private def forceEntry : Nat := 374
private def socialize : Nat := 267
private def cleanup : Nat := 268

private def cleanType : FuncType := ⟨#[.i64, .i64], some .i64⟩
private def forceType : FuncType := ⟨#[.i64], some .i64⟩
private def socializeType : FuncType := ⟨#[.i32, .i64, .i32], none⟩

private def cleanBody : List Instr :=
  [.globalGet 0, .const (.i32 32), .numeric (.bin .i32 .sub), .localTee 2,
   .globalSet 0,
   .block none
     [.localGet 0, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 77),
      .numeric (.rel .i64 .ne), .brIf 0,
      .localGet 2, .const (.i32 8), .numeric (.bin .i32 .add), .localGet 1, .call 249,
      .localGet 2, load64 8, .const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0,
      .localGet 2, load64 16, .localSet 1,
      .localGet 0, .call 18, .drop,
      .call 227,
      .localGet 2, .const (.i32 31), .numeric (.bin .i32 .add),
      .localGet 1, .const (.i32 0), .call socialize,
      .localGet 2, .const (.i32 32), .numeric (.bin .i32 .add), .globalSet 0,
      .const (.i64 2), .ret],
   .unreachable]

private def forceBody : List Instr :=
  [.globalGet 0, .const (.i32 32), .numeric (.bin .i32 .sub), .localTee 1,
   .globalSet 0,
   .localGet 1, .const (.i32 8), .numeric (.bin .i32 .add), .localGet 0, .call 249,
   .localGet 1, load64 8, .const (.i64 1), .numeric (.rel .i64 .eq),
   .ite none [.unreachable] [],
   .localGet 1, load64 16, .localSet 0,
   .call 353, .call 142,
   .call 227,
   .localGet 1, .const (.i32 31), .numeric (.bin .i32 .add),
   .localGet 0, .const (.i32 1), .call socialize,
   .localGet 1, .const (.i32 32), .numeric (.bin .i32 .add), .globalSet 0,
   .const (.i64 2)]

private def forceComparison : List Instr :=
  [.localGet 3, load64 224, .localTee 7,
   .localGet 3, load64 176, .localTee 6, .numeric (.rel .i64 .gtU),
   .localGet 3, load64 232, .localTee 5,
   .localGet 3, load64 184, .localTee 4, .numeric (.rel .i64 .gtS),
   .localGet 4, .localGet 5, .numeric (.rel .i64 .eq), .select,
   .brIf 1, .br 3]

private def dustComparison : List Instr :=
  [.localGet 3, load64 224, .localTee 7,
   .localGet 3, load64 176, .localTee 6, .numeric (.rel .i64 .leU),
   .localGet 3, load64 232, .localTee 5,
   .localGet 3, load64 184, .localTee 4, .numeric (.rel .i64 .leS),
   .localGet 4, .localGet 5, .numeric (.rel .i64 .eq), .select,
   .localGet 6, .const (.i64 5000000000000000001), .numeric (.rel .i64 .ltU),
   .localGet 4, .const (.i64 0), .numeric (.rel .i64 .ltS),
   .localGet 4, .numeric (.eqz .i64), .select,
   .numeric (.eqz .i32), .numeric (.bin .i32 .or), .brIf 2]

private def cleanupCall : List Instr :=
  [.localGet 3, .localGet 1,
   .localGet 3, .const (.i32 144), .numeric (.bin .i32 .add),
   .localGet 6, .localGet 4, .localGet 7, .localGet 5, .call cleanup,
   .localGet 3, .const (.i32 256), .numeric (.bin .i32 .add), .globalSet 0, .ret]

private def cannotClean : List Instr :=
  [.const (.i32 19042), load8 0, .drop, .const (.i64 515396075523), .call 78,
   .unreachable]

private def debtMissing : List Instr :=
  [.const (.i32 19042), load8 0, .drop, .const (.i64 489626271747), .call 78,
   .unreachable]

private def socializeBody : List Instr :=
  [.globalGet 0, .const (.i32 256), .numeric (.bin .i32 .sub), .localTee 3,
   .globalSet 0,
   .localGet 3, .call 141,
   .localGet 3, .const (.i32 144), .numeric (.bin .i32 .add), .localGet 1, .call 156,
   .block none
     ([.localGet 3, load64 160, .localTee 4, .call 11,
       .const (.i64 4294967296), .numeric (.rel .i64 .geU),
       .ite none
         ([.localGet 3, .const (.i32 176), .numeric (.bin .i32 .add),
           .localGet 0, .localGet 3, .localGet 3, load64 152, .localGet 4, .call 158,
           .block none
             ([.localGet 2, .ite none forceComparison []] ++ dustComparison)] ++
           cleanupCall)
         []] ++ cannotClean),
     ] ++ debtMissing

private def exactBody (wasm : Module) (index : Nat) (expected : List Instr) : Bool :=
  (bodyAt wasm index).any fun actual =>
    LendingController.PauseSymbol.codeMatches 1024 expected actual

/-- Artifact-shape checker for both public bad-debt entries and their shared
    admission/cleanup helper. The three bodies include exact branch depths,
    exact error words, and the mode bit passed by each public entry. -/
def cleanBodyChecked (wasm : Module) : Bool := exactBody wasm cleanEntry cleanBody

def forceBodyChecked (wasm : Module) : Bool := exactBody wasm forceEntry forceBody

def socializeBodyChecked (wasm : Module) : Bool := exactBody wasm socialize socializeBody

def controllerBadDebtGateChecked (wasm : Module) : Bool :=
  decide ((wasm.exports.find? (·.name == "clean_bad_debt")).map (·.index) = some cleanEntry ∧
      (wasm.exports.find? (·.name == "force_socialize_bad_debt")).map (·.index) = some forceEntry ∧
      (VM.functionType wasm cleanEntry).toOption = some cleanType ∧
      (VM.functionType wasm forceEntry).toOption = some forceType ∧
      (VM.functionType wasm socialize).toOption = some socializeType) &&
    cleanBodyChecked wasm && forceBodyChecked wasm && socializeBodyChecked wasm

private theorem exact_of_checked {wasm : Module} {index : Nat} {expected : List Instr}
    (checked : exactBody wasm index expected = true) : bodyAt wasm index = some expected := by
  unfold exactBody at checked
  cases found : bodyAt wasm index with
  | none => simp [found] at checked
  | some body =>
      have exactCheck : LendingController.PauseSymbol.codeMatches 1024 expected body = true := by
        simpa only [found, Option.any_some] using checked
      have shape := LendingController.PauseSymbol.code_matches exactCheck
      exact congrArg some shape

/-- The checked public permissionless entry performs caller authorization
    before the flash-loan guard, and selects mode 0 only after both succeed.
    The owner-only entry executes the injected owner gate before the same flash
    guard and selects mode 1. The shared helper checks open debt first and then
    applies the exact dust-capped or insolvency-only predicate before f268. -/
theorem controller_bad_debt_entry_and_gate_order {wasm : Module}
    (checked : controllerBadDebtGateChecked wasm = true) :
    bodyAt wasm cleanEntry = some cleanBody ∧
    bodyAt wasm forceEntry = some forceBody ∧
    bodyAt wasm socialize = some socializeBody := by
  unfold controllerBadDebtGateChecked at checked
  obtain ⟨⟨⟨_, clean⟩, force⟩, shared⟩ := by
    simpa only [Bool.and_eq_true] using checked
  exact ⟨exact_of_checked clean, exact_of_checked force, exact_of_checked shared⟩

private def pairGt (aLow aHigh bLow bHigh : BitVec 64) : BitVec 32 :=
  if aHigh = bHigh then Integer.evalRel .gtU aLow bLow else Integer.evalRel .gtS aHigh bHigh

private def pairLe (aLow aHigh bLow bHigh : BitVec 64) : BitVec 32 :=
  if aHigh = bHigh then Integer.evalRel .leU aLow bLow else Integer.evalRel .leS aHigh bHigh

private def atMostDust (low high : BitVec 64) : BitVec 32 :=
  if high = 0 then Integer.evalRel .ltU low 5000000000000000001
  else Integer.evalRel .ltS high 0

/-- Logical statement of the exact f267 branch condition, kept in the same
    low/high limb order as the release Wasm. -/
def Admits (forced : Bool) (collateralLow collateralHigh debtLow debtHigh : BitVec 64) : Prop :=
  if forced then pairGt debtLow debtHigh collateralLow collateralHigh ≠ 0
  else pairLe debtLow debtHigh collateralLow collateralHigh = 0 ∧
    atMostDust collateralLow collateralHigh ≠ 0

theorem force_zero_high_admits_iff (collateral debt : BitVec 64) :
    Admits true collateral 0 debt 0 ↔ Integer.evalRel .gtU debt collateral ≠ 0 := by
  simp [Admits, pairGt]

theorem dust_zero_high_admits_iff (collateral debt : BitVec 64) :
    Admits false collateral 0 debt 0 ↔
      Integer.evalRel .leU debt collateral = 0 ∧
      Integer.evalRel .ltU collateral 5000000000000000001 ≠ 0 := by
  simp [Admits, pairLe, atMostDust]

end LendingVerification.BadDebtGate

#audit_soroban_theorem LendingVerification.BadDebtGate.controller_bad_debt_entry_and_gate_order
#audit_soroban_theorem LendingVerification.BadDebtGate.force_zero_high_admits_iff
#audit_soroban_theorem LendingVerification.BadDebtGate.dust_zero_high_admits_iff
