import SorobanLean.Wasm.Integer

namespace LendingVerification.I128Order

open SorobanLean.Wasm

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

/-- Rust's Wasm lowering compares low limbs unsigned when high limbs match
    and compares the signed high limbs otherwise. -/
theorem wasm_signed_le (leftHi leftLo rightHi rightLo : BitVec 64) :
    (if Integer.evalRel .eq leftHi rightHi = 0 then Integer.evalRel .leS leftHi rightHi
      else Integer.evalRel .leU leftLo rightLo) =
      if (leftHi ++ leftLo).toInt ≤ (rightHi ++ rightLo).toInt then 1 else 0 := by
  have comparison :
      (if Integer.evalRel .eq leftHi rightHi = 0 then Integer.evalRel .leS leftHi rightHi
        else Integer.evalRel .leU leftLo rightLo) =
        (BitVec.ofBool (signedLe leftHi leftLo rightHi rightLo)).setWidth 32 := by
    by_cases equal : leftHi = rightHi
    · subst rightHi
      simp [signedLe, Integer.evalRel]
    · have bit : (leftHi == rightHi) = false :=
        Bool.eq_false_iff.mpr (fun yes => equal (beq_iff_eq.mp yes))
      simp [signedLe, Integer.evalRel, equal, bit]
  rw [comparison]
  by_cases valid : (leftHi ++ leftLo).toInt ≤ (rightHi ++ rightLo).toInt
  · rw [(signed_comparison leftHi leftLo rightHi rightLo).mpr valid, ite_eq_left valid]
    rfl
  · have invalid : signedLe leftHi leftLo rightHi rightLo = false :=
      Bool.eq_false_iff.mpr (fun yes => valid ((signed_comparison leftHi leftLo rightHi rightLo).mp yes))
    rw [invalid, ite_eq_right valid]
    rfl

end LendingVerification.I128Order
