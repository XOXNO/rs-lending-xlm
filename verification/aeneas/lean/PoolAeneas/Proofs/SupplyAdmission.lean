import PoolAeneas.Proofs.Scaling
import PoolAeneas.Proofs.Guards

namespace PoolAeneas.Proofs.SupplyAdmission

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

/-- The asset rescale is checked before division by the supply index. -/
theorem supply_rescale_overflows {env : Env} {amount : I128} {decimals : U32}
    {index : math.fp.Ray}
    (supported : decimals.val < 27)
    (overflow : ¬ (-2^127 ≤ amount.val * 10^(27 - decimals.val) ∧
      amount.val * 10^(27 - decimals.val) < 2^127)) :
    rates.scaling.calculate_scaled_supply env amount decimals index = fail .panic := by
  have rayDecimals : constants.shared.RAY_DECIMALS.val = 27 := by simp [constants.shared.RAY_DECIMALS]
  have rescaled := rescale_up_overflow
    math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128
    env amount decimals constants.shared.RAY_DECIMALS env
    (by simpa only [rayDecimals] using supported)
    (Or.inr (by simpa only [rayDecimals] using overflow))
  simp [rates.scaling.calculate_scaled_supply, math.fp.Ray.from_asset,
    math.fp_core.rescale_half_up, rescaled]

/-- When the rescale fits, the generated zero-divisor assertion runs before
either the narrow or widened multiply-divide path. -/
theorem supply_zero_index_rejects {env : Env} {amount : I128} {decimals : U32}
    {index : math.fp.Ray}
    (supported : decimals.val < 27)
    (fits : -2^127 ≤ amount.val * 10^(27 - decimals.val) ∧
      amount.val * 10^(27 - decimals.val) < 2^127)
    (zero : index = 0#i128) :
    rates.scaling.calculate_scaled_supply env amount decimals index = fail .assertionFailure := by
  obtain ⟨_, scaled, _⟩ := spec_imp_eq_ok (from_asset_spec env amount decimals supported fits)
  simp [rates.scaling.calculate_scaled_supply, scaled, zero, math.fp.Ray.div_floor,
    math.fp_core.mul_div_floor, math.fp_core.require_nonzero_divisor, massert]

/-- The RAY conversion can fit while the scaled share count does not.
The quotient is checked only after a successful conversion and positive index. -/
theorem supply_scaled_quotient_overflows {env : Env} {amount : I128} {decimals : U32}
    {index : math.fp.Ray}
    (supported : decimals.val < 27)
    (fits : -2^127 ≤ amount.val * 10^(27 - decimals.val) ∧
      amount.val * 10^(27 - decimals.val) < 2^127)
    (positive : 0 < index.val)
    (overflow : let q := amount.val * 10^(27 - decimals.val) * 10^27 / index.val
      ¬ (-2^127 ≤ q ∧ q < 2^127)) :
    rates.scaling.calculate_scaled_supply env amount decimals index = fail .panic := by
  obtain ⟨scaled, converted, value⟩ := spec_imp_eq_ok (from_asset_spec env amount decimals supported fits)
  let q := scaled.val * constants.shared.RAY.val / index.val
  have floor := isFloor_ediv (scaled.val * constants.shared.RAY.val) index.val positive
  have outside : ¬ IScalar.inBounds .I128 q := by
    simpa [q, value, ray_val, IScalar.inBounds, IScalarTy.numBits] using overflow
  have failed : IScalar.tryMkOpt .I128 q = none := by
    have cast := IScalar.tryMkOpt_eq .I128 q
    cases h : IScalar.tryMkOpt .I128 q with
    | none => rfl
    | some result =>
      rw [h] at cast
      exact (outside (cast.1 ▸ result.hBounds)).elim
  have divided := mul_div_floor_outcome env scaled constants.shared.RAY index (ne_of_gt positive) q floor
  simp [rates.scaling.calculate_scaled_supply, converted, math.fp.Ray.div_floor, divided, failed]

/-- Successful receipt scaling returns the exact share floor. Both the
    intermediate asset rescaling and the final share count fit by success. -/
theorem calculate_scaled_supply_eq_ok (env : Env) (amount : Std.I128)
    (dec : Std.U32) (index minted : math.fp.Ray) (decimals : dec.val < 27)
    (positiveIndex : 0 < index.val)
    (calculated : rates.scaling.calculate_scaled_supply env amount dec index = ok minted) :
    IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val minted.val := by
  have fits : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧
      amount.val * 10^(27 - dec.val) < 2^127 := by
    by_contra overflow
    have aborted := supply_rescale_overflows (env := env) (index := index) decimals overflow
    rw [aborted] at calculated
    simp at calculated
  unfold rates.scaling.calculate_scaled_supply at calculated
  obtain ⟨scaled, scaledOk, divided⟩ := PoolAeneas.Proofs.bind_eq_ok calculated
  have scaledVal := spec_ok_eq (from_asset_spec env amount dec decimals fits) scaledOk
  unfold math.fp.Ray.div_floor at divided
  obtain ⟨quotient, quotientOk, result⟩ := PoolAeneas.Proofs.bind_eq_ok divided
  simp only [ok.injEq] at result
  subst minted
  have floor := mul_div_floor_eq_ok env scaled constants.shared.RAY index quotient
    (by omega) quotientOk
  rwa [scaledVal, ray_val] at floor

/-- After a market has loaded and passed its backing check, a positive
    receipt that floors to zero shares is rejected by the extracted supply leg. -/
theorem supply_apply_rejects_zero_share_receipt
    (env : Env) (entry : types.pool.PoolSupplyEntry)
    (cache : market_cache.Cache) (position : math.fp.Ray) (u : Unit)
    (loaded : ops.load_leg env entry.action = ok (cache, position))
    (backed : guards.require_backed_market env cache = ok u)
    (positive : 0 < entry.action.amount.val)
    (decimals : cache.params.asset_decimals.val < 27)
    (index : 0 < cache.supply_index.val)
    (rescaleFits : entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) < 2^127)
    (roundsToZero : IsFloor
      (entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) * 10^27)
      cache.supply_index.val 0) :
    ops.supply.apply env entry = fail .assertionFailure := by
  have rescaleNonnegative :
      0 ≤ entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val) := by
    positivity
  obtain ⟨minted, calculated, floor⟩ := spec_imp_eq_ok
    (calculate_scaled_supply_spec cache.env entry.action.amount cache.params.asset_decimals
      cache.supply_index decimals index ⟨by omega, rescaleFits⟩
      ⟨0, roundsToZero, by norm_num, by norm_num⟩)
  have mintedZero : minted.val = 0 := IsFloor.unique (by omega) floor roundsToZero
  have amountNonzero : entry.action.amount ≠ 0#i128 := by
    intro zero
    simp [zero] at positive
  have failed : ops.supply.prepare env entry = fail .assertionFailure := by
    unfold ops.supply.prepare
    simp only [loaded, bind_ok]
    change Aeneas.Std.bind (guards.require_backed_market env cache) _ = _
    rw [backed, bind_ok]
    change Aeneas.Std.bind (rates.scaling.calculate_scaled_supply cache.env entry.action.amount
      cache.params.asset_decimals cache.supply_index) _ = _
    rw [calculated, bind_ok, ite_eq_right amountNonzero]
    simp [math.fp.Ray.raw, IScalar.lt_equiv, mintedZero, massert]
  simp [ops.supply.apply, failed]

/-- With the protocol bounds on asset decimals and supply index, the exact
    share floor of every positive receipt is at least one. -/
theorem positive_receipt_has_positive_share_floor
    (amount : Std.I128) (decimals : Std.U32) (index : Std.I128) (shares : Int)
    (positiveAmount : 0 < amount.val)
    (marketDecimals : decimals.val ≤ 18)
    (positiveIndex : 0 < index.val)
    (indexCeiling : index.val ≤ 10 ^ 36)
    (calculated : IsFloor (amount.val * 10^(27 - decimals.val) * 10^27)
      index.val shares) :
    0 < shares := by
  have minExponent : 9 ≤ 27 - decimals.val := by omega
  have minScale : (10 : Int)^9 ≤ 10^(27 - decimals.val) :=
    pow_le_pow_right₀ (by norm_num) minExponent
  have atLeastOne : 1 ≤ amount.val := by omega
  have minNumerator : (10 : Int)^36 ≤ amount.val * 10^(27 - decimals.val) * 10^27 := by
    calc
      (10 : Int)^36 = 1 * 10^9 * 10^27 := by norm_num
      _ ≤ _ := by gcongr
  unfold IsFloor at calculated
  rw [ite_eq_left positiveIndex] at calculated
  by_contra noPositiveShares
  have belowOneShare : (shares + 1) * index.val ≤ 1 * index.val :=
    mul_le_mul_of_nonneg_right (by omega) (le_of_lt positiveIndex)
  rw [add_mul, one_mul] at belowOneShare
  exact (not_lt_of_ge (le_trans belowOneShare (le_trans indexCeiling minNumerator))) calculated.2

end PoolAeneas.Proofs.SupplyAdmission
