import SorobanLean.Host.Math
import SorobanLean.ProofAudit

namespace LendingVerification.PoolHalfUp

open SorobanLean.Host

def ray : Int := 1000000000000000000000000000

def rayLow : BitVec 64 := -6930898827444486144

def rayHigh : BitVec 64 := 54210108

theorem ray_words_match : (rayHigh ++ rayLow).toInt = ray := by decide

def widen (value : BitVec 128) : Math.Word := BitVec.ofInt 256 value.toInt

theorem widened_value (value : BitVec 128) : (widen value).toInt = value.toInt := by
  have lower := BitVec.le_toInt value
  have upper := BitVec.toInt_lt (x := value)
  apply BitVec.toInt_ofInt_eq_self (by decide) <;> omega

def halfUpHostArithmetic (x y d : BitVec 128) : Except Math.ArithmeticError Math.Word := do
  let product ← Math.i256_mul (widen x) (widen y)
  let shifted ← Math.i256_add product (BitVec.ofInt 256 (d.toInt / 2))
  Math.i256_div shifted (widen d)

def rounded (x y d : BitVec 128) : Int := (x.toInt * y.toInt + d.toInt / 2) / d.toInt

private theorem product_bound (x y : BitVec 128) (hx : 0 ≤ x.toInt) (hy : 0 ≤ y.toInt) :
    0 ≤ x.toInt * y.toInt ∧ x.toInt * y.toInt ≤ (2^127 : Int) * 2^127 := by
  have xBound : x.toInt ≤ (2^127 : Int) := by have := BitVec.toInt_lt (x := x); omega
  have yBound : y.toInt ≤ (2^127 : Int) := by have := BitVec.toInt_lt (x := y); omega
  exact ⟨Int.mul_nonneg hx hy, Int.le_trans (Int.mul_le_mul_of_nonneg_right xBound hy)
    (Int.mul_le_mul_of_nonneg_left yBound (by decide))⟩

private theorem ok_of_map {result : Except Math.ArithmeticError Math.Word} {value : Int}
    (computed : result.map BitVec.toInt = .ok value) :
    ∃ word, result = .ok word ∧ word.toInt = value := by
  cases result with
  | ok word => exact ⟨word, rfl, Except.ok.inj computed⟩
  | error error => contradiction

/-- The Host's concrete signed wide operations compute half-up rounding for
nonnegative I128 operands and a positive I128 divisor without I256 overflow. -/
theorem host_half_up_steps (x y d : BitVec 128)
    (hx : 0 ≤ x.toInt) (hy : 0 ≤ y.toInt) (hd : 0 < d.toInt) :
    ∃ product shifted result,
      Math.i256_mul (widen x) (widen y) = .ok product ∧
      Math.i256_add product (BitVec.ofInt 256 (d.toInt / 2)) = .ok shifted ∧
      Math.i256_div shifted (widen d) = .ok result ∧ result.toInt = rounded x y d := by
  have ⟨nonnegative, bound⟩ := product_bound x y hx hy
  have dBound := BitVec.toInt_lt (x := d)
  have productFits : Math.minI256 ≤ x.toInt * y.toInt ∧ x.toInt * y.toInt < Math.maxI256Exclusive := by
    unfold Math.minI256 Math.maxI256Exclusive
    omega
  have productValue := Math.i256_mul_spec (widen x) (widen y)
  rw [widened_value, widened_value] at productValue
  simp only [Math.signedRange, productFits, Math.arithmeticResult] at productValue
  obtain ⟨product, multiplies, productExact⟩ := ok_of_map productValue
  have decodedHalf : (BitVec.ofInt 256 (d.toInt / 2)).toInt = d.toInt / 2 := by
    apply BitVec.toInt_ofInt_eq_self (by decide) <;> omega
  have shiftedFits : Math.minI256 ≤ x.toInt * y.toInt + d.toInt / 2 ∧
      x.toInt * y.toInt + d.toInt / 2 < Math.maxI256Exclusive := by
    unfold Math.minI256 Math.maxI256Exclusive
    omega
  have shiftedValue := Math.i256_add_spec product (BitVec.ofInt 256 (d.toInt / 2))
  rw [productExact, decodedHalf] at shiftedValue
  simp only [Math.signedRange, shiftedFits, Math.arithmeticResult] at shiftedValue
  obtain ⟨shifted, adds, shiftedExact⟩ := ok_of_map shiftedValue
  have noDivisionError : ¬ Math.invalidSignedDivision shifted (widen d) = true := by
    intro error
    obtain zero | ⟨_, minusOne⟩ := (Math.invalidSignedDivision_spec shifted (widen d)).1 error
    · have hdZero := congrArg BitVec.toInt zero
      rw [widened_value] at hdZero
      change d.toInt = 0 at hdZero
      omega
    · have hdNegative := congrArg BitVec.toInt minusOne
      rw [widened_value] at hdNegative
      change d.toInt = -1 at hdNegative
      omega
  have exactValue := Math.i256_div_spec shifted (widen d)
  have numeratorNonneg : 0 ≤ x.toInt * y.toInt + d.toInt / 2 := by omega
  rw [ite_eq_right noDivisionError, shiftedExact, widened_value, Int.tdiv_eq_ediv_of_nonneg numeratorNonneg]
    at exactValue
  obtain ⟨quotient, divides, quotientExact⟩ := ok_of_map exactValue
  exact ⟨product, shifted, quotient, multiplies, adds, divides, quotientExact⟩

theorem host_half_up_total (x y d : BitVec 128)
    (hx : 0 ≤ x.toInt) (hy : 0 ≤ y.toInt) (hd : 0 < d.toInt) :
    ∃ result, halfUpHostArithmetic x y d = .ok result ∧ result.toInt = rounded x y d := by
  obtain ⟨product, shifted, quotient, multiplies, adds, divides, exactValue⟩ := host_half_up_steps x y d hx hy hd
  refine ⟨quotient, ?_, exactValue⟩
  unfold halfUpHostArithmetic
  rw [multiplies]
  change (do let sum ← Math.i256_add product (BitVec.ofInt 256 (d.toInt / 2))
             Math.i256_div sum (widen d)) = .ok quotient
  rw [adds]
  exact divides

def narrowNonnegative (value : Math.Word) : Option (BitVec 128) :=
  let upper := value.extractLsb' 128 128
  let lower := value.extractLsb' 0 128
  if upper = 0 ∧ lower.msb = false then some lower else none

/-- The nonnegative wide value fits exactly when its two upper limbs are
zero and the sign bit of the retained I128 is clear. -/
theorem narrow_nonnegative_exact (value : Math.Word) (nonnegative : 0 ≤ value.toInt) :
    (narrowNonnegative value).map BitVec.toInt =
      if value.toInt < 2^127 then some value.toInt else none := by
  let upper := value.extractLsb' 128 128
  let lower := value.extractLsb' 0 128
  have split : upper ++ lower = value := BitVec.extractLsb'_append_extractLsb'
  have total : value.toInt = 2^128 * upper.toInt + lower.toNat := by
    rw [← split]
    exact BitVec.toInt_append
  have lowBound := lower.isLt
  have upperNonnegative : 0 ≤ upper.toInt := by omega
  have resultFits : (upper = 0 ∧ lower.msb = false) ↔ value.toInt < 2^127 := by
    constructor
    · rintro ⟨zero, clear⟩
      have upperZero : upper.toInt = 0 := by rw [zero]; rfl
      have unsigned := BitVec.toInt_eq_toNat_of_msb clear
      have signedBound := BitVec.toInt_lt (x := lower)
      omega
    · intro fits
      have upperZero : upper.toInt = 0 := by omega
      have lowerNonnegative : 0 ≤ lower.toInt := by
        cases sign : lower.msb with
        | false => exact BitVec.toInt_nonneg_of_msb_false sign
        | true =>
          have signDef := BitVec.msb_eq_decide (x := lower)
          have lowersTooBig : (2^127 : Nat) ≤ lower.toNat := by
            rw [sign] at signDef
            simpa using (of_decide_eq_true signDef.symm)
          omega
      refine ⟨BitVec.eq_of_toInt_eq (by change upper.toInt = 0; exact upperZero), ?_⟩
      cases sign : lower.msb with
      | false => rfl
      | true => have := BitVec.toInt_neg_of_msb_true sign; omega
  change (if upper = 0 ∧ lower.msb = false then some lower else none).map BitVec.toInt = _
  by_cases check : upper = 0 ∧ lower.msb = false
  · rw [ite_eq_left check, ite_eq_left (resultFits.mp check)]
    have upperZero : upper.toInt = 0 := by rw [check.1]; rfl
    have unsigned := BitVec.toInt_eq_toNat_of_msb check.2
    simp only [Option.map_some]
    congr 1
    omega
  · rw [ite_eq_right check, ite_eq_right (fun fits => check (resultFits.mpr fits))]
    rfl

/-- For RAY, the quotient satisfies the division-free nearest-integer
inequalities, with exact halves going to the larger integer. -/
theorem ray_rounding_bracket (x y : BitVec 128) :
    let n := x.toInt * y.toInt
    let q := rounded x y (rayHigh ++ rayLow)
    2 * q * ray ≤ 2 * n + ray ∧ 2 * n + ray < 2 * q * ray + 2 * ray := by
  dsimp only [rounded]
  rw [ray_words_match]
  change 2 * ((x.toInt * y.toInt + 500000000000000000000000000) / 1000000000000000000000000000) *
      1000000000000000000000000000 ≤ 2 * (x.toInt * y.toInt) + 1000000000000000000000000000 ∧ _
  unfold ray
  omega

/-- The wide path followed by I128 narrowing reports the exactly rounded
value when it fits, with none for every unrepresentable result. -/
theorem host_half_up_narrows_exactly (x y d : BitVec 128)
    (hx : 0 ≤ x.toInt) (hy : 0 ≤ y.toInt) (hd : 0 < d.toInt) :
    (halfUpHostArithmetic x y d).map (fun result => (narrowNonnegative result).map BitVec.toInt) =
      .ok (if rounded x y d < 2^127 then some (rounded x y d) else none) := by
  obtain ⟨wide, succeeds, exactValue⟩ := host_half_up_total x y d hx hy hd
  have nonnegative : 0 ≤ wide.toInt := by
    rw [exactValue, rounded]
    exact Int.ediv_nonneg (by have := Int.mul_nonneg hx hy; omega) (by omega)
  rw [succeeds]
  change Except.ok (ε := Math.ArithmeticError) ((narrowNonnegative wide).map BitVec.toInt) = _
  rw [narrow_nonnegative_exact wide nonnegative, exactValue]

end LendingVerification.PoolHalfUp

#audit_soroban_theorem LendingVerification.PoolHalfUp.ray_words_match
#audit_soroban_theorem LendingVerification.PoolHalfUp.host_half_up_steps
#audit_soroban_theorem LendingVerification.PoolHalfUp.host_half_up_total

#audit_soroban_theorem LendingVerification.PoolHalfUp.narrow_nonnegative_exact
#audit_soroban_theorem LendingVerification.PoolHalfUp.ray_rounding_bracket

#audit_soroban_theorem LendingVerification.PoolHalfUp.host_half_up_narrows_exactly
