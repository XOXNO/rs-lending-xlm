import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingConfig.PoolRateSlope

open SorobanLean.Wasm
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix frame)

private def defined (wasm : Module) (index : Nat) : Option Function := do
  guard (wasm.imports.size ≤ index)
  wasm.functions[index - wasm.imports.size]?

private def callAt (instructions : List Instr) (callee : Nat) : Bool :=
  instructions.any fun
    | .call index => index == callee
    | _ => false

private def checkUpdate (wasm : Module) : Bool :=
  (wasm.exports.find? (fun entry => entry.name == "update_params" && entry.kind == .func)).any
    fun entry => (defined wasm entry.index).any fun fn => fn.body.any fun
      | .block none body => callAt body 130
      | _ => false

private def leadingBlock : Nat → List Instr → Option (List Instr)
  | 0, code => some code
  | n + 1, .block none body :: _ => leadingBlock n body
  | _ + 1, _ => none

private def slopeCallSites (wasm : Module) : Option Nat := do
  let validator ← defined wasm 130
  let check ← leadingBlock 9 validator.body
  let .ite none accepted [] :: _ := check.drop 5 | none
  return (accepted.filter fun
    | .call index => index == 187
    | _ => false).length

private def slopeCode : List Instr :=
  [.localGet 0, .localGet 3, .numeric (.rel .i64 .leU),
    .localGet 1, .localGet 2, .numeric (.rel .i64 .leS),
    .localGet 1, .localGet 2, .numeric (.rel .i64 .eq), .select]

private def comparisonTail (wasm : Module) : Option (List Instr) := do
  let comparator ← defined wasm 187
  return comparator.body.drop 23

def checked (wasm : Module) : Bool :=
  checkUpdate wasm && slopeCallSites wasm == some 2 &&
    (comparisonTail wasm).any fun body =>
      body.length == slopeCode.length && checksPrefix slopeCode body

private def signedLe (leftHi leftLo rightHi rightLo : BitVec 64) : Bool :=
  if leftHi = rightHi then leftLo.ule rightLo else leftHi.sle rightHi

theorem signed_comparison (leftHi leftLo rightHi rightLo : BitVec 64) :
    signedLe leftHi leftLo rightHi rightLo = true ↔
      (leftHi ++ leftLo).toInt ≤ (rightHi ++ rightLo).toInt := by
  simp only [signedLe, BitVec.toInt_append,
    show ((64 : Nat) == 0) = false by decide, Bool.false_eq_true, ↓reduceIte]
  have leftBound := leftLo.isLt
  have rightBound := rightLo.isLt
  by_cases same : leftHi = rightHi
  · rw [ite_eq_left same, BitVec.ule_iff_toNat_le, same]
    omega
  · rw [ite_eq_right same, BitVec.sle_iff_toInt_le]
    have separate : leftHi.toInt ≠ rightHi.toInt := fun equal => same (BitVec.eq_of_toInt_eq equal)
    omega

private def locals (leftHi leftLo rightHi rightLo : BitVec 64) (others : Fin 5 → Value) :
    Array Value :=
  #[.i64 leftLo, .i64 leftHi, .i64 rightHi, .i64 rightLo,
    others 0, others 1, others 2, others 3, others 4]

/-- Both kink tests call the same released helper. Once the saturating kernel
    has produced the quotient limbs, the helper leaves the exact signed
    current-rise comparison on its return stack. -/
theorem loaded_slope_comparison {bytes : ByteArray} (pool : Contract.Loaded bytes protocol)
    (shape : checked pool.core = true)
    (dispatch : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (leftHi leftLo rightHi rightLo : BitVec 64) (others : Fin 5 → Value) :
    let values := locals leftHi leftLo rightHi rightLo others
    comparisonTail pool.core = some slopeCode ∧
    VM.Advances (VM.step pool.core dispatch limits) (frame state values slopeCode)
      (frame state values []
        [.i32 (if (leftHi ++ leftLo).toInt ≤ (rightHi ++ rightLo).toInt then 1 else 0)]) := by
  dsimp only
  have tail := (Bool.and_eq_true_iff.mp shape).2
  have located : comparisonTail pool.core = some slopeCode := by
    cases site : comparisonTail pool.core with
    | none => simp [site] at tail
    | some code =>
      rw [site] at tail
      have ⟨length, prefixMatches⟩ := Bool.and_eq_true_iff.mp tail
      obtain ⟨rest, rfl⟩ := checked_has_prefix prefixMatches
      have empty : rest = [] := by
        have count := beq_iff_eq.mp length
        simp [List.length_append] at count
        exact count
      simp [empty]
  let values := locals leftHi leftLo rightHi rightLo others
  let low := Integer.evalRel .leU leftLo rightLo
  let high := Integer.evalRel .leS leftHi rightHi
  let same := Integer.evalRel .eq leftHi rightHi
  have result : (if same = 0 then high else low) =
      if (leftHi ++ leftLo).toInt ≤ (rightHi ++ rightLo).toInt then 1 else 0 := by
    have comparison :
        (if same = 0 then high else low) =
          (BitVec.ofBool (signedLe leftHi leftLo rightHi rightLo)).setWidth 32 := by
      by_cases equal : leftHi = rightHi
      · subst rightHi
        simp [same, signedLe, Integer.evalRel, low]
      · have bit : (leftHi == rightHi) = false :=
          Bool.eq_false_iff.mpr (fun yes => equal (beq_iff_eq.mp yes))
        simp [same, high, signedLe, Integer.evalRel, equal, bit]
    rw [comparison]
    by_cases valid : (leftHi ++ leftLo).toInt ≤ (rightHi ++ rightLo).toInt
    · rw [(signed_comparison leftHi leftLo rightHi rightLo).mpr valid, ite_eq_left valid]
      rfl
    · have invalid : signedLe leftHi leftLo rightHi rightLo = false :=
        Bool.eq_false_iff.mpr (fun yes => valid ((signed_comparison leftHi leftLo rightHi rightLo).mp yes))
      rw [invalid, ite_eq_right valid]
      rfl
  have selected : VM.step pool.core dispatch limits
      (frame state values [.select] [.i32 same, .i32 high, .i32 low]) =
    .next (frame state values []
      [.i32 (if (leftHi ++ leftLo).toInt ≤ (rightHi ++ rightLo).toInt then 1 else 0)]) := by
    rw [← result]
    have source := VM.select_step pool.core dispatch limits (frame state values [])
      [] same (.i32 low) (.i32 high) rfl
    have output : (if same = 0 then Value.i32 high else Value.i32 low) =
        Value.i32 (if same = 0 then high else low) := by
      split <;> rfl
    simpa only [frame, output] using source
  refine ⟨located, ?_⟩
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next rfl
    (.next rfl (.next rfl (.next rfl (.next rfl (.next selected .refl)))))))))

end LendingConfig.PoolRateSlope

#audit_soroban_theorem LendingConfig.PoolRateSlope.signed_comparison
#audit_soroban_theorem LendingConfig.PoolRateSlope.loaded_slope_comparison

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Pool Wasm path")
  let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
    | throw (IO.userError "invalid Pool Wasm")
  unless LendingConfig.PoolRateSlope.checked pool.core do
    throw (IO.userError "Pool slope comparator or validation call sites differ from the checked release")
  IO.println "Pool update_params validator, both kink call sites, and signed slope comparator match."
