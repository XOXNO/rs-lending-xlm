import PoolAeneas.Proofs.RepayVertical
import PoolAeneas.Proofs.WithdrawSourceSummary

open Aeneas Aeneas.Std Result pool_aeneas
open FixedPoint.Spec

namespace PoolAeneas.Proofs

/-- One token base unit in the numerator of the exact share valuation. -/
def marketAssetUnit (cache : market_cache.Cache) : Int :=
  10^(27 - cache.params.asset_decimals.val) * 10^27

/-- Cash plus borrower receivables less non-revenue supplier claims,
valued at the cache indexes before any rounding. This uses the internally
booked cash and the post-sync indexes. -/
def supplierBackingNumerator (cache : market_cache.Cache) : Int :=
  cache.cash.val * marketAssetUnit cache + cache.borrowed.val * cache.borrow_index.val -
    (cache.supplied.val - cache.revenue.val) * cache.supply_index.val

private theorem marketAssetUnit_pos (cache : market_cache.Cache) : 0 < marketAssetUnit cache := by
  unfold marketAssetUnit
  positivity

private theorem share_index_le_marketAssetUnit (cache : market_cache.Cache)
    {index : Int} (indexCap : index ≤ 10^36) (decimals : cache.params.asset_decimals.val ≤ 18) :
    index ≤ marketAssetUnit cache := by
  calc
    index ≤ 10^36 := indexCap
    _ = (10 : Int)^9 * 10^27 := by norm_num
    _ ≤ marketAssetUnit cache :=
      mul_le_mul_of_nonneg_right
        (pow_le_pow_right₀ (by norm_num) (by omega)) (by positivity)

/-- Successful Rust Pool repayment increases exact supplier backing by the
booked payment less the value of debt shares retired. The increase lies in
`[0, 1)` token base units, including the full-close ceiling and partial
floor branches. Refunded overpayment is already excluded from the booked
amount. -/
theorem repay_preserves_supplier_backing (env : Env) (action : types.pool.PoolAction)
    (before : market_cache.Cache)
    (synced : ops.synced_market env action.hub_asset = ok before)
    (invariant : PoolInv before) (decimals : before.params.asset_decimals.val ≤ 18)
    (r : ops.repay.RepayOutcome) (returned : ops.repay.accounting env action = ok r) :
    let unit := marketAssetUnit before
    let burned := action.position.scaled_amount.val - r.mutation.position.scaled_amount.val
    let rounding := r.mutation.actual_amount.val * unit - burned * before.borrow_index.val
    0 ≤ rounding ∧ rounding < unit ∧
    supplierBackingNumerator r.cache = supplierBackingNumerator before + rounding ∧
    supplierBackingNumerator before ≤ supplierBackingNumerator r.cache := by
  intro unit burned rounding
  have summary := repay_accounting_summary_nofit env action before synced invariant
    decimals r returned
  obtain ⟨debt, debtCeiling⟩ := isCeil_exists
    (action.position.scaled_amount.val * before.borrow_index.val)
    (10^27 * 10^(27 - before.params.asset_decimals.val)) (by positivity)
  have branches := summary.exactBranches debt debtCeiling
  have roundingBounds : 0 ≤ rounding ∧ rounding < unit := by
    by_cases full : debt ≤ action.amount.val
    · obtain ⟨closed, booked⟩ := branches.1 full
      dsimp only [rounding, burned]
      rw [closed, sub_zero, booked]
      unfold IsCeil at debtCeiling
      have denomPositive : (0 : Int) < 10^27 * 10^(27 - before.params.asset_decimals.val) := by
        positivity
      rw [ite_eq_left denomPositive] at debtCeiling
      have denom : (10 : Int)^27 * 10^(27 - before.params.asset_decimals.val) = unit := by
        apply mul_comm
      rw [denom] at debtCeiling
      constructor <;> linarith only [debtCeiling.1, debtCeiling.2]
    · obtain ⟨booked, floor⟩ := branches.2 (by omega)
      unfold IsFloor at floor
      rw [ite_eq_left invariant.bi_pos, mul_assoc] at floor
      have indexBound := share_index_le_marketAssetUnit before invariant.bi_hi decimals
      dsimp only [rounding]
      rw [booked]
      change burned * before.borrow_index.val ≤ action.amount.val * unit ∧
        action.amount.val * unit < burned * before.borrow_index.val + before.borrow_index.val at floor
      constructor <;> nlinarith only [floor.1, floor.2, indexBound]
  have backingExact :
      supplierBackingNumerator r.cache = supplierBackingNumerator before + rounding := by
    have sameUnit : marketAssetUnit r.cache = unit := by
      change marketAssetUnit r.cache = marketAssetUnit before
      unfold marketAssetUnit
      rw [show r.cache.params = before.params by rw [summary.frame]]
    have sameBorrowIndex : r.cache.borrow_index = before.borrow_index := by rw [summary.frame]
    have sameSupplyIndex : r.cache.supply_index = before.supply_index := by rw [summary.frame]
    have sameSupply : r.cache.supplied = before.supplied := by rw [summary.frame]
    have sameRevenue : r.cache.revenue = before.revenue := by rw [summary.frame]
    unfold supplierBackingNumerator
    rw [sameUnit, sameBorrowIndex, sameSupplyIndex, sameSupply, sameRevenue]
    have cash : r.cache.cash.val = before.cash.val + r.mutation.actual_amount.val := by
      linarith only [summary.cashConservation]
    have debt : r.cache.borrowed.val = before.borrowed.val - burned := by
      linarith only [summary.debtConservation]
    rw [cash, debt]
    dsimp only [rounding]
    change _ = _ * unit + _ - _ + _
    ring
  exact ⟨roundingBounds.1, roundingBounds.2, backingExact, by
    linarith only [backingExact, roundingBounds.1]⟩

/-- Successful Rust Pool withdrawal preserves exact supplier backing. The
change is the value of the shares burned less the gross payout (less than
one token base unit), plus any fee retained from the gross amount. Protocol
revenue shares cancel out of non-revenue supplier claims. -/
theorem withdraw_preserves_supplier_backing (env : Env) (liquidation : Bool)
    (entry : types.pool.PoolWithdrawEntry) (before : market_cache.Cache)
    (synced : ops.synced_market env entry.action.hub_asset = ok before)
    (invariant : PoolInv before) (decimals : before.params.asset_decimals.val ≤ 18)
    (r : ops.withdraw.WithdrawOutcome)
    (returned : ops.withdraw.accounting env liquidation entry = ok r) :
    let unit := marketAssetUnit before
    let burned := entry.action.position.scaled_amount.val - r.mutation.position.scaled_amount.val
    let rounding := burned * before.supply_index.val - r.mutation.actual_amount.val * unit
    let retained := (r.mutation.actual_amount.val - r.net_transfer.val) * unit
    0 ≤ rounding ∧ rounding < unit ∧
    supplierBackingNumerator r.cache = supplierBackingNumerator before + rounding + retained ∧
    supplierBackingNumerator before ≤ supplierBackingNumerator r.cache := by
  intro unit burned rounding retained
  have path := withdraw_source_path_complete env liquidation entry before synced invariant
    decimals r returned
  have unitPositive : 0 < unit := marketAssetUnit_pos before
  have roundingBounds : 0 ≤ rounding ∧ rounding < unit := by
    cases path with
    | full _ _ _ _ _ floor _ closed paid =>
      dsimp only [rounding, burned]
      rw [closed, sub_zero, paid]
      unfold IsFloor at floor
      have denomPositive : (0 : Int) < 10^27 * 10^(27 - before.params.asset_decimals.val) := by
        positivity
      rw [ite_eq_left denomPositive] at floor
      have denom : (10 : Int)^27 * 10^(27 - before.params.asset_decimals.val) = unit := by
        apply mul_comm
      rw [denom] at floor
      constructor <;> linarith only [floor.1, floor.2]
    | requested _ _ _ _ _ _ _ paid ceiling =>
      dsimp only [rounding]
      rw [paid]
      unfold IsCeil at ceiling
      rw [ite_eq_left invariant.si_pos, mul_assoc] at ceiling
      change entry.action.amount.val * unit ≤ burned * before.supply_index.val ∧
        burned * before.supply_index.val <
          entry.action.amount.val * unit + before.supply_index.val at ceiling
      have indexBound := share_index_le_marketAssetUnit before invariant.si_hi decimals
      constructor <;> linarith only [ceiling.1, ceiling.2, indexBound]
  have summary := withdraw_source_spec env liquidation entry before synced invariant decimals r returned
  unfold WithdrawSourceSpec at summary
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, netAtMostGross, _, _, _, _, _,
    ⟨feeShares, _, _, _, supplied, revenue⟩, cash, frame⟩ := summary
  have backingExact :
      supplierBackingNumerator r.cache = supplierBackingNumerator before + rounding + retained := by
    have sameUnit : marketAssetUnit r.cache = unit := by
      change marketAssetUnit r.cache = marketAssetUnit before
      unfold marketAssetUnit
      rw [show r.cache.params = before.params by rw [frame]]
    have sameBorrowIndex : r.cache.borrow_index = before.borrow_index := by rw [frame]
    have sameSupplyIndex : r.cache.supply_index = before.supply_index := by rw [frame]
    have sameDebt : r.cache.borrowed = before.borrowed := by rw [frame]
    unfold supplierBackingNumerator
    rw [sameUnit, sameBorrowIndex, sameSupplyIndex, sameDebt, cash, supplied, revenue]
    dsimp only [rounding, retained, burned]
    change _ = _ * unit + _ - _ + _ + _
    ring
  have feeNonnegative : 0 ≤ retained := mul_nonneg (by omega) unitPositive.le
  exact ⟨roundingBounds.1, roundingBounds.2, backingExact, by
    linarith only [backingExact, roundingBounds.1, feeNonnegative]⟩

end PoolAeneas.Proofs
