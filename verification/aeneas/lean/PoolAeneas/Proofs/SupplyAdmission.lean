import PoolAeneas.Proofs.Scaling
import PoolAeneas.Proofs.Guards

namespace PoolAeneas.Proofs.SupplyAdmission

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open pool_aeneas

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
  unfold ops.supply.apply
  simp only [loaded, bind_ok]
  change Aeneas.Std.bind (guards.require_backed_market env cache) _ = _
  rw [backed, bind_ok]
  change Aeneas.Std.bind (rates.scaling.calculate_scaled_supply cache.env entry.action.amount
    cache.params.asset_decimals cache.supply_index) _ = _
  rw [calculated, bind_ok, ite_eq_right amountNonzero]
  simp [math.fp.Ray.raw, IScalar.lt_equiv, mintedZero, massert]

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
