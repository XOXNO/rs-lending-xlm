import PoolAeneas.FunsExternal
import SorobanLean.Host.Math

namespace LendingIntegration

open Aeneas Aeneas.Std Result
open SorobanLean.Host

/-- The Pool model returns the host product decoded as a signed integer.
    Host arithmetic-domain failure corresponds to the Pool's overflow trap. -/
theorem pool_mul_eq_host_mul (lhs rhs : Math.Word) :
    aeneas_pool_shim.I256.mul lhs.toInt rhs.toInt =
      match (Math.i256_mul lhs rhs).map BitVec.toInt with
      | .ok product => ok product
      | .error .arithDomain => fail .integerOverflow := by
  rw [Math.i256_mul_spec]
  unfold aeneas_pool_shim.I256.mul aeneas_pool_shim.I256.checked Math.signedRange
  have sameBounds :
      (aeneas_pool_shim.I256.MIN ≤ lhs.toInt * rhs.toInt ∧
        lhs.toInt * rhs.toInt ≤ aeneas_pool_shim.I256.MAX) ↔
      (Math.minI256 ≤ lhs.toInt * rhs.toInt ∧
        lhs.toInt * rhs.toInt < Math.maxI256Exclusive) := by
    unfold aeneas_pool_shim.I256.MIN aeneas_pool_shim.I256.MAX
      Math.minI256 Math.maxI256Exclusive
    omega
  by_cases fits : Math.minI256 ≤ lhs.toInt * rhs.toInt ∧
      lhs.toInt * rhs.toInt < Math.maxI256Exclusive
  · rw [ite_eq_left (sameBounds.mpr fits), ite_eq_left fits]
    rfl
  · have poolOverflow := fun h => fits (sameBounds.mp h)
    rw [ite_eq_right poolOverflow, ite_eq_right fits]
    rfl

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

end LendingIntegration
