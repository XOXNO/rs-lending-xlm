import PoolAeneas.Proofs.ValueCeiling

open Aeneas Aeneas.Std Result FixedPoint.Spec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.Treasury

def recapNegativeAmount : Prop :=
  ∀ env key (offer : I128), offer.val < 0 →
    ops.recapitalize.accounting env key offer = fail .assertionFailure

theorem recap_negative_amount : recapNegativeAmount := by
  intro env key offer negative
  have rejects : ¬ (offer >= 0#i128) := by simpa [IScalar.le_equiv] using negative
  simp [ops.recapitalize.accounting, validation.require_nonneg_amount, rejects, massert]

def recapAllApplied : Prop :=
  ∀ env key (offer shortfall : I128) (cache : market_cache.Cache) (result : ops.recapitalize.RecapitalizationOutcome),
    ops.synced_market env key = ok cache → PoolInv cache →
    guards.backing_shortfall cache = ok shortfall →
    ops.recapitalize.accounting env key offer = ok result →
    offer.val ≤ shortfall.val →
    result.mutation.actual_amount.val = offer.val ∧ result.refund.val = 0 ∧
    result.cache.cash.val = cache.cash.val + offer.val ∧
    result.cache = { cache with cash := result.cache.cash }

theorem recap_all_applied : recapAllApplied := by
  intro env key offer shortfall cache result synced invariant backing returned all
  obtain ⟨_, ⟨short, measured, _, credited⟩, _, _, refund, cash, frame, _⟩ :=
    recapitalize_accounting_spec env key offer cache synced invariant result returned
  have same := Result.ok_injective (measured.symm.trans backing)
  subst short
  rw [min_eq_left all] at credited
  exact ⟨credited, by simp [refund, credited], by simpa only [credited] using cash, frame⟩

def recapPartialOrZero : Prop :=
  ∀ env key (offer shortfall : I128) (cache : market_cache.Cache) (result : ops.recapitalize.RecapitalizationOutcome),
    ops.synced_market env key = ok cache → PoolInv cache →
    guards.backing_shortfall cache = ok shortfall →
    ops.recapitalize.accounting env key offer = ok result →
    shortfall.val < offer.val →
    result.mutation.actual_amount.val = shortfall.val ∧
    result.refund.val = offer.val - shortfall.val ∧ 0 < result.refund.val ∧
    result.cache.cash.val = cache.cash.val + shortfall.val ∧
    result.cache = { cache with cash := result.cache.cash }

theorem recap_partial_or_zero : recapPartialOrZero := by
  intro env key offer shortfall cache result synced invariant backing returned part
  obtain ⟨_, ⟨short, measured, _, credited⟩, _, _, refund, cash, frame, _⟩ :=
    recapitalize_accounting_spec env key offer cache synced invariant result returned
  have same := Result.ok_injective (measured.symm.trans backing)
  subst short
  rw [min_eq_right part.le] at credited
  rw [credited] at refund cash
  exact ⟨credited, refund, by omega, cash, frame⟩

private theorem claim_at_value {env key cache result value}
    (synced : ops.synced_market env key = ok cache) (invariant : PoolInv cache)
    (ceiling : ValueCeil cache) (decimals : cache.params.asset_decimals.val ≤ 18)
    (returned : ops.revenue.accounting env key = ok result)
    (floorValue : IsFloor (cache.revenue.val * cache.supply_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) value) :
    ∃ burned,
      ClaimResult cache value result.mutation.actual_amount.val burned ∧
      result.cache.cash.val = burned.cash.val - result.mutation.actual_amount.val ∧
      result.cache = { burned with cash := result.cache.cash } := by
  obtain ⟨other, burned, exactFloor, claim, _, _, _, cash, frame, _, _⟩ :=
    revenue_accounting_spec env key cache synced invariant (by omega)
      (ceiling.revenue_fits invariant.shares invariant.si_pos.le) result returned
  have same := IsFloor.unique (by positivity) exactFloor floorValue
  exact ⟨burned, same ▸ claim, cash, frame⟩

def revenueNothingClaimable : Prop :=
  ∀ env key (cache : market_cache.Cache) (result : ops.revenue.RevenueOutcome) value,
    ops.synced_market env key = ok cache → PoolInv cache → ValueCeil cache →
    cache.params.asset_decimals.val ≤ 18 → ops.revenue.accounting env key = ok result →
    IsFloor (cache.revenue.val * cache.supply_index.val) (10^27 * 10^(27 - cache.params.asset_decimals.val)) value →
    (cache.cash.val ≤ 0 ∨ value ≤ 0) →
    result.mutation.actual_amount.val = 0 ∧ result.cache = cache

theorem revenue_nothing_claimable : revenueNothingClaimable := by
  intro env key cache result value synced invariant ceiling decimals returned floorValue nothing
  obtain ⟨burned, claim, cash, frame⟩ := claim_at_value synced invariant ceiling decimals returned floorValue
  obtain ⟨_, _, _, zeroIff, _, unchanged, _⟩ := claim
  have zero := zeroIff.mpr nothing
  rw [unchanged zero, zero, sub_zero] at cash
  have cashEq : result.cache.cash = cache.cash := IScalar.eq_of_val_eq cash
  exact ⟨zero, by rw [frame, unchanged zero, cashEq]⟩

def revenuePayOwner : Prop :=
  ∀ env key (cache : market_cache.Cache) (result : ops.revenue.RevenueOutcome) value,
    ops.synced_market env key = ok cache → PoolInv cache → ValueCeil cache →
    cache.params.asset_decimals.val ≤ 18 → ops.revenue.accounting env key = ok result →
    IsFloor (cache.revenue.val * cache.supply_index.val) (10^27 * 10^(27 - cache.params.asset_decimals.val)) value →
    0 < cache.cash.val → 0 < value →
    let payout := result.mutation.actual_amount.val
    payout = min cache.cash.val value ∧ result.cache.cash.val = cache.cash.val - payout ∧
    ∃ shares : Int, 0 < shares ∧ shares ≤ cache.revenue.val ∧
      result.cache.revenue.val = cache.revenue.val - shares ∧
      result.cache.supplied.val = cache.supplied.val - shares ∧
      payout * (10^27 * 10^(27 - cache.params.asset_decimals.val)) ≤ shares * cache.supply_index.val ∧
      (payout = value → shares = cache.revenue.val) ∧
      (payout < value → IsCeil (cache.revenue.val * payout) value shares)

theorem revenue_pay_owner : revenuePayOwner := by
  intro env key cache result value synced invariant ceiling decimals returned floorValue hasCash hasValue
  obtain ⟨burned, claim, cash, frame⟩ := claim_at_value synced invariant ceiling decimals returned floorValue
  obtain ⟨_, _, nonnegative, zeroIff, minimum, _, burn⟩ := claim
  have positive : 0 < result.mutation.actual_amount.val := by
    refine lt_of_le_of_ne nonnegative ?_
    intro zero
    exact (zeroIff.mp zero.symm).elim (not_le_of_gt hasCash) (not_le_of_gt hasValue)
  obtain ⟨shares, gt, bound, revenue, supply, other, backed, entire, rounded⟩ := burn positive
  refine ⟨minimum positive, ?_, shares, gt, bound, ?_, ?_, backed, entire, rounded⟩
  · rw [cash, other]
  · rw [frame, revenue]
  · rw [frame, supply]

/-- In an admitted cache the generated burn succeeds, and every positive
payout burns a strictly positive number of treasury shares. -/
def revenueZeroShareBurnUnreachable : Prop :=
  ∀ (cache : market_cache.Cache), PoolInv cache → ValueCeil cache →
    cache.params.asset_decimals.val ≤ 18 →
    ∃ payout after, market_cache.shares.Cache.burn_claimable_revenue cache = ok (payout, after) ∧
      (0 < payout.val → 0 < cache.revenue.val - after.revenue.val)

theorem revenue_zero_share_burn_unreachable : revenueZeroShareBurnUnreachable := by
  intro cache invariant ceiling decimals
  obtain ⟨⟨payout, after⟩, computed, _, _, claim⟩ := spec_imp_eq_ok
    (burn_claimable_revenue_spec cache invariant.si_pos invariant.shares.1 invariant.cash invariant.shares.2.1
      (by omega) (ceiling.revenue_fits invariant.shares invariant.si_pos.le))
  refine ⟨payout, after, computed, ?_⟩
  intro positive
  obtain ⟨_, _, _, _, _, _, burn⟩ := claim
  obtain ⟨shares, nonzero, _, exactRevenue, _⟩ := burn positive
  change after.revenue.val = cache.revenue.val - shares at exactRevenue
  omega

/-- The post-burn utilization check rejects an above-cap conservative
valuation before the debt-without-supply check or cash debit. -/
def revenueUtilizationAboveMax : Prop :=
  ∀ env key (synced burned : market_cache.Cache) (amount : I128) (B S : Int),
    ops.renewed_market env key = ok synced →
    market_cache.shares.Cache.burn_claimable_revenue synced = ok (amount, burned) →
    PoolInv burned → ValueCeil burned →
    0 ≤ burned.params.max_utilization.val → burned.params.max_utilization.val < 10^27 →
    IsCeil (burned.borrowed.val * burned.borrow_index.val) (10^27) B →
    IsFloor (burned.supplied.val * burned.supply_index.val) (10^27) S →
    burned.supplied.val ≠ 0 → B ≠ 0 →
    burned.params.max_utilization.val * S < B * 10^27 →
    ops.revenue.accounting env key = fail .assertionFailure

theorem revenue_utilization_above_max : revenueUtilizationAboveMax := by
  intro env key synced burned amount B S renewed claim invariant ceiling nonnegative enabled
    debtValue supplyValue hasSupply hasDebt aboveCap
  obtain ⟨debt, debtRounded, debtFits⟩ := ceiling.2.fits_ceil invariant.bi_pos.le (le_refl _)
  obtain ⟨supply, supplyRounded, supplyFits⟩ := ceiling.1.fits_floor invariant.si_pos.le (le_refl _)
  have debtEq := IsCeil.unique (by norm_num) debtRounded debtValue
  have supplyEq := IsFloor.unique (by norm_num) supplyRounded supplyValue
  subst debt
  subst supply
  have noPass : ¬ UtilPass burned B S := by
    rintro (zeroSupply | zeroDebt | within)
    · exact hasSupply zeroSupply
    · exact hasDebt zeroDebt
    · exact (not_le_of_gt aboveCap) within
  have rejected := require_exit_utilization_rejects_above_max env burned B S
    invariant.shares.2.2 invariant.bi_pos.le (invariant.shares.1.trans invariant.shares.2.1)
    invariant.si_pos.le nonnegative enabled debtValue debtFits supplyValue supplyFits noPass
  simp [ops.revenue.accounting, renewed, claim, rejected]

/-- Debt without supply fails after a successful exit-utilization check,
before the extracted cash debit and commit. -/
def revenueDebtWithoutSupply : Prop :=
  ∀ env key (synced burned : market_cache.Cache) (amount : I128),
    ops.renewed_market env key = ok synced →
    market_cache.shares.Cache.burn_claimable_revenue synced = ok (amount, burned) →
    guards.require_exit_utilization_below_max env burned = ok () →
    burned.supplied.val = 0 → burned.borrowed.val ≠ 0 →
    ops.revenue.accounting env key = fail .assertionFailure

theorem revenue_debt_without_supply : revenueDebtWithoutSupply := by
  intro env key synced burned amount renewed claim utilization noSupply debt
  simp [ops.revenue.accounting, renewed, claim, utilization, guards.require_supply_for_debt,
    market_cache.Cache.impl.supplied, market_cache.Cache.impl.borrowed,
    ray_eq_eq, ray_ne_eq, zero_val, noSupply, debt, massert]

end SourceBranches.Treasury
