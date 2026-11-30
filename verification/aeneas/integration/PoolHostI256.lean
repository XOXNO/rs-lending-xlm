import PoolAeneas.FunsExternal
import SorobanLean.Host.Math

namespace LendingIntegration

open Aeneas Aeneas.Std Result
open SorobanLean.Host

/-- Interpret a host arithmetic result in the Aeneas Pool model. -/
def poolArithmeticResult (result : Except Math.ArithmeticError Int)
    (error : Error := .integerOverflow) : Result aeneas_pool_shim.I256 :=
  match result with
  | .ok value => ok value
  | .error .arithDomain => fail error

private theorem pool_checked_eq_host (value : Int) :
    aeneas_pool_shim.I256.checked value =
      poolArithmeticResult (Math.arithmeticResult (Math.signedRange value)) := by
  unfold aeneas_pool_shim.I256.checked Math.signedRange
  have sameBounds :
      (aeneas_pool_shim.I256.MIN ≤ value ∧ value ≤ aeneas_pool_shim.I256.MAX) ↔
      (Math.minI256 ≤ value ∧ value < Math.maxI256Exclusive) := by
    unfold aeneas_pool_shim.I256.MIN aeneas_pool_shim.I256.MAX
      Math.minI256 Math.maxI256Exclusive
    omega
  by_cases fits : Math.minI256 ≤ value ∧ value < Math.maxI256Exclusive
  · rw [ite_eq_left (sameBounds.mpr fits), ite_eq_left fits]
    rfl
  · have poolOverflow := fun h => fits (sameBounds.mp h)
    rw [ite_eq_right poolOverflow, ite_eq_right fits]
    rfl

theorem pool_add_eq_host_add (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.add lhs.toInt rhs.toInt =
      poolArithmeticResult ((Math.i256_add lhs rhs).map BitVec.toInt) := by
  rw [Math.i256_add_spec]
  exact pool_checked_eq_host _

theorem pool_sub_eq_host_sub (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.sub lhs.toInt rhs.toInt =
      poolArithmeticResult ((Math.i256_sub lhs rhs).map BitVec.toInt) := by
  rw [Math.i256_sub_spec]
  exact pool_checked_eq_host _

/-- The Pool model returns the host product decoded as a signed integer.
    Host arithmetic-domain failure corresponds to the Pool's overflow trap. -/
theorem pool_mul_eq_host_mul (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.mul lhs.toInt rhs.toInt =
      match (Math.i256_mul lhs rhs).map BitVec.toInt with
      | .ok product => ok product
      | .error .arithDomain => fail .integerOverflow := by
  rw [Math.i256_mul_spec]
  exact pool_checked_eq_host _

/-- Every in-range Pool operand survives encoding as a host word and decoding
    back to the mathematical integer used by the Pool model. -/
theorem pool_mul_eq_host_mul_of_int (lhs rhs : aeneas_pool_shim.I256)
    (lhsInRange : Math.minI256 ≤ lhs ∧ lhs < Math.maxI256Exclusive)
    (rhsInRange : Math.minI256 ≤ rhs ∧ rhs < Math.maxI256Exclusive) :
    aeneas_pool_shim.I256.mul lhs rhs =
      match (Math.i256_mul (BitVec.ofInt 256 lhs) (BitVec.ofInt 256 rhs)).map BitVec.toInt with
      | .ok product => ok product
      | .error .arithDomain => fail .integerOverflow := by
  have lhsDecoded := BitVec.toInt_ofInt_eq_self (w := 256) (by decide)
    lhsInRange.1 lhsInRange.2
  have rhsDecoded := BitVec.toInt_ofInt_eq_self (w := 256) (by decide)
    rhsInRange.1 rhsInRange.2
  simpa only [lhsDecoded, rhsDecoded] using
    pool_mul_eq_host_mul (BitVec.ofInt 256 lhs) (BitVec.ofInt 256 rhs)

private theorem decoded_eq (word expected : Math.Word) :
    word = expected ↔ word.toInt = expected.toInt :=
  ⟨congrArg BitVec.toInt, BitVec.eq_of_toInt_eq⟩

private theorem signed_division_invalid (lhs rhs : Math.Word) :
    Math.invalidSignedDivision lhs rhs = true ↔
      rhs.toInt = 0 ∨
        (lhs.toInt = aeneas_pool_shim.I256.MIN ∧ rhs.toInt = -1) := by
  rw [Math.invalidSignedDivision_spec, decoded_eq rhs (0#256),
    decoded_eq lhs (BitVec.intMin 256), decoded_eq rhs (-1#256)]
  rfl

def poolDivisionError (divisor : Int) : Error :=
  if divisor = 0 then .divisionByZero else .integerOverflow

/-- The host reports one arithmetic-domain error for both exceptional inputs.
    The divisor distinguishes the two errors used by the Pool model. -/
theorem pool_rem_eq_host_rem (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.rem_euclid lhs.toInt rhs.toInt =
      poolArithmeticResult ((Math.i256_rem_euclid lhs rhs).map BitVec.toInt)
        (poolDivisionError rhs.toInt) := by
  rw [Math.i256_rem_euclid_spec]
  by_cases zero : rhs.toInt = 0
  · have invalid := (signed_division_invalid lhs rhs).mpr (.inl zero)
    simp [aeneas_pool_shim.I256.rem_euclid, poolArithmeticResult, poolDivisionError, zero, invalid]
  by_cases overflow : lhs.toInt = aeneas_pool_shim.I256.MIN ∧ rhs.toInt = -1
  · have invalid := (signed_division_invalid lhs rhs).mpr (.inr overflow)
    simp [aeneas_pool_shim.I256.rem_euclid, poolArithmeticResult, poolDivisionError, invalid, overflow]
  · have valid : ¬ Math.invalidSignedDivision lhs rhs = true :=
      fun invalid => ((signed_division_invalid lhs rhs).mp invalid).elim zero overflow
    simp [aeneas_pool_shim.I256.rem_euclid, poolArithmeticResult, zero, valid, overflow]
    rfl

theorem pool_div_eq_host_div (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.div lhs.toInt rhs.toInt =
      poolArithmeticResult ((Math.i256_div lhs rhs).map BitVec.toInt)
        (poolDivisionError rhs.toInt) := by
  rw [Math.i256_div_spec]
  by_cases zero : rhs.toInt = 0
  · have invalid := (signed_division_invalid lhs rhs).mpr (.inl zero)
    simp [aeneas_pool_shim.I256.div, poolArithmeticResult, poolDivisionError, zero, invalid]
  by_cases overflow : lhs.toInt = aeneas_pool_shim.I256.MIN ∧ rhs.toInt = -1
  · have invalid := (signed_division_invalid lhs rhs).mpr (.inr overflow)
    simp [aeneas_pool_shim.I256.div, aeneas_pool_shim.I256.checked, poolArithmeticResult,
      poolDivisionError, invalid, overflow.1, overflow.2, Int.tdiv_neg]
    decide
  · have valid : ¬ Math.invalidSignedDivision lhs rhs = true :=
      fun invalid => ((signed_division_invalid lhs rhs).mp invalid).elim zero overflow
    have noOverflow : lhs ≠ BitVec.intMin 256 ∨ rhs ≠ -1#256 := by
      by_cases smallest : lhs = BitVec.intMin 256
      · exact .inr fun negativeOne =>
          overflow ⟨(decoded_eq _ _).mp smallest, (decoded_eq _ _).mp negativeOne⟩
      · exact .inl smallest
    have quotient := BitVec.toInt_sdiv_of_ne_or_ne lhs rhs noOverflow
    have lower : aeneas_pool_shim.I256.MIN ≤ (lhs.sdiv rhs).toInt := BitVec.le_toInt _
    have upper : (lhs.sdiv rhs).toInt ≤ aeneas_pool_shim.I256.MAX := by
      have bound : (lhs.sdiv rhs).toInt < Math.maxI256Exclusive := BitVec.toInt_lt
      unfold Math.maxI256Exclusive at bound
      unfold aeneas_pool_shim.I256.MAX
      omega
    simp only [aeneas_pool_shim.I256.div, ite_eq_right zero, ite_eq_right valid, poolArithmeticResult,
      ← quotient, aeneas_pool_shim.I256.checked, ite_eq_left (And.intro lower upper)]

end LendingIntegration
