import PoolHalfUpValuation

namespace LendingVerification.PoolHalfUp

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private def load64 (offset : Nat) : Instr := .memory (.load .i64 8 false 3 offset)
private def store64 (offset : Nat) : Instr := .memory (.store .i64 8 3 offset)
private def load32 (offset : Nat) : Instr := .memory (.load .i32 4 false 2 offset)
private def store32 (offset : Nat) : Instr := .memory (.store .i32 4 2 offset)
def push64 (value : BitVec 64) : Instr := .const (.i64 value)
private def push32 (value : BitVec 32) : Instr := .const (.i32 value)
def wide (op : Integer.BinOp) : Instr := .numeric (.bin .i64 op)
private def small (op : Integer.BinOp) : Instr := .numeric (.bin .i32 op)
private def cmp (op : Integer.RelOp) : Instr := .numeric (.rel .i64 op)
private def zero64 : Instr := .numeric (.eqz .i64)
private def zero32 : Instr := .numeric (.eqz .i32)

private def invalidInput : List Instr :=
  [.localGet 0, push64 0, store64 8, .localGet 0, push64 0, store64 0, .br 1]

private def domainTest : List Instr :=
  [.localGet 2, .localGet 4, wide .or, push64 0, cmp .geS, push32 0,
   .localGet 5, push64 0, cmp .ne, .localGet 6, push64 0, cmp .gtS,
   .localGet 6, zero64, .select, .select, zero32, .ite none invalidInput []]

private def multiplyAndHalve : List Instr :=
  [.localGet 7, push32 0, store32 36, .localGet 7, push32 16, small .add,
   .localGet 1, .localGet 2, .localGet 3, .localGet 4, .localGet 7, push32 36, small .add, .call 191,
   .localGet 6, push64 63, wide .shl, .localGet 5, push64 1, wide .shrU, wide .or, .localSet 10,
   .localGet 6, push64 1, wide .shrU, .localSet 8]

private def narrowPath : List Instr :=
  [.localGet 7, load32 36, .brIf 0,
   .localGet 7, load64 24, .localTee 11, .localGet 8, wide .xor, push64 (-1), wide .xor,
   .localGet 11, .localGet 7, load64 16, .localTee 9, .localGet 10, wide .add,
   .localTee 12, .localGet 9, cmp .ltU, .numeric (.extendI32 false),
   .localGet 8, .localGet 11, wide .add, wide .add, .localTee 9, wide .xor, wide .and,
   push64 0, cmp .ltS, .brIf 0,
   .localGet 7, .localGet 12, .localGet 9, .localGet 5, .localGet 6, .call 194,
   .localGet 0, push64 0, store64 8, .localGet 0, push64 1, store64 0,
   .localGet 0, .localGet 7, load64 8, store64 24, .localGet 0, .localGet 7, load64 0, store64 16, .br 1]

def widePath : List Instr :=
  [.localGet 7, push32 40, small .add, .localGet 1, .localGet 2, .localGet 3, .localGet 4,
   .localGet 5, .localGet 6, .call 169, .localGet 7, load64 56, .localSet 1, .localGet 0,
   .localGet 7, load64 40, .localGet 7, load64 48, .call 21,
   .localGet 10, .localGet 8, .call 170, .call 22, .localGet 1, .call 18, .call 182]

private def body : List Instr :=
  [.globalGet 0, push32 (-64), small .add, .localTee 7, .globalSet 0,
    .block none (domainTest ++ multiplyAndHalve ++ [.block none narrowPath] ++ widePath),
    .localGet 7, push32 (-64), small .sub, .globalSet 0]

def fromI128 : List Instr :=
  [.localGet 1, push64 63, wide .shrS, .localTee 2, .localGet 2, .localGet 1, .localGet 0, .call 36]

private def fromOperands : List Instr :=
  [.localGet 1, .localGet 2, .call 170, .localSet 1, .localGet 3, .localGet 4, .call 170, .localSet 2,
   .localGet 0, .localGet 5, .localGet 6, .call 170, store64 16,
   .localGet 0, .localGet 2, store64 8, .localGet 0, .localGet 1, store64 0]

private def arithmeticType : FuncType := ⟨#[.i32, .i64, .i64, .i64, .i64, .i64, .i64], none⟩
def binType : FuncType := ⟨#[.i64, .i64], some .i64⟩
def piecesType : FuncType := ⟨#[.i64, .i64, .i64, .i64], some .i64⟩

private def definedChecked (wasm : Module) (index : Nat) (signature : FuncType)
    (locals : Array (Nat × ValType)) (instructions : List Instr) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some signature) &&
    (wasm.functions[index - wasm.imports.size]?).any (fun fn =>
      decide (fn.locals = locals) && LendingController.PauseSymbol.codeMatches 256 instructions fn.body)

private def importChecked (wasm : Module) (index typeIndex : Nat) (name : String) (signature : FuncType) : Bool :=
  decide (wasm.imports[index]? = some ⟨"i", name, typeIndex⟩ ∧
    (VM.functionType wasm index).toOption = some signature)

/-- Compare the complete arithmetic helper, both signed widening wrappers,
and the concrete protocol 28 host imports for the I256 arithmetic path. -/
def executionChecked (wasm : Module) : Bool :=
  definedChecked wasm 181 arithmeticType #[(1, .i32), (5, .i64)] body &&
  definedChecked wasm 169 arithmeticType #[] fromOperands &&
  definedChecked wasm 170 binType #[(1, .i64)] fromI128 &&
  importChecked wasm 21 1 "x" binType && importChecked wasm 22 1 "v" binType &&
  importChecked wasm 18 1 "y" binType && importChecked wasm 36 15 "g" piecesType

theorem signed_widening_shape {wasm : Module} (checked : executionChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 170 ∧ wasm.functions[170 - wasm.imports.size]? = some fn ∧
      VM.functionType wasm 170 = .ok binType ∧ fn.locals = #[(1, .i64)] ∧ fn.body = fromI128 := by
  simp only [executionChecked, Bool.and_eq_true] at checked
  have called := checked.1.1.1.1.2
  unfold definedChecked at called
  obtain ⟨abi, found⟩ := Bool.and_eq_true_iff.mp called
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have signature : VM.functionType wasm 170 = .ok binType := by
    cases result : VM.functionType wasm 170 <;> simp_all [Except.toOption]
  cases function : wasm.functions[170 - wasm.imports.size]? with
  | none => simp [function] at found
  | some fn =>
    rw [function, Option.any_some, Bool.and_eq_true] at found
    exact ⟨fn, defined, rfl, signature, of_decide_eq_true found.1, LendingController.PauseSymbol.code_matches found.2⟩

theorem signed_widening_import {wasm : Module} (checked : executionChecked wasm = true) :
    36 < wasm.imports.size ∧ wasm.imports[36]? = some ⟨"i", "g", 15⟩ ∧
      VM.functionType wasm 36 = .ok piecesType := by
  simp only [executionChecked, Bool.and_eq_true] at checked
  obtain ⟨imported, typed⟩ := of_decide_eq_true checked.2
  have signature : VM.functionType wasm 36 = .ok piecesType := by
    cases result : VM.functionType wasm 36 <;> simp_all [Except.toOption]
  exact ⟨(Array.getElem?_eq_some_iff.mp imported).1, imported, signature⟩

end LendingVerification.PoolHalfUp
