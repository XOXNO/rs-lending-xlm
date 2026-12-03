import PoolAeneas.Proofs.ValueCeiling
import PoolAeneas.Proofs.SupplyBatch

open Aeneas Aeneas.Std Result FixedPoint.Spec pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolTreasuryFollowup

private theorem renewed_market_admitted {env key initial}
    (loaded : market_cache.Cache.load env key = ok initial)
    (invariant : PoolInv initial) (rate : PoolAeneas.RatesProofs.ValidRateModel initial.params)
    (ceiling : ValueCeil initial) :
    ∃ cache, ops.renewed_market env key = ok cache ∧ PoolInv cache ∧
      ValueCeil cache ∧ cache.params = initial.params := by
  obtain ⟨cache, sync, nextInvariant, _, params, _, _, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env key initial loaded invariant rate)
  exact ⟨cache, by simp [ops.renewed_market, renew_instance_eq, sync], nextInvariant,
    spec_ok_eq (synced_market_keeps_ceiling env key initial loaded invariant rate ceiling) sync, params⟩

/-- The measured shortfall can be credited in full without overflowing the
reserve book, even when the offer itself is close to the scalar upper bound. -/
theorem bounded_backing_credit (cache : market_cache.Cache) (invariant : PoolInv cache)
    (ceiling : ValueCeil cache) (decimals : cache.params.asset_decimals.val ≤ 27) :
    ∃ shortfall, guards.backing_shortfall cache = ok shortfall ∧ 0 ≤ shortfall.val ∧
      cache.cash.val + shortfall.val < 2^127 := by
  obtain ⟨claim, claimValue, claimFits⟩ :=
    ceiling.1.fits_floor invariant.si_pos.le (le_refl cache.supplied.val)
  obtain ⟨debt, debtValue, debtFits⟩ :=
    ceiling.2.fits_ceil invariant.bi_pos.le (le_refl cache.borrowed.val)
  obtain ⟨shortfall, assessed, covered, uncovered, bounded⟩ := spec_imp_eq_ok
    (backing_shortfall_spec cache claim debt invariant.shares.2.2 invariant.bi_pos.le
      (invariant.shares.1.trans invariant.shares.2.1) invariant.si_pos.le invariant.cash
      decimals claimValue claimFits debtValue debtFits)
  have nonnegative : 0 ≤ shortfall.val := by
    by_cases enough : claim ≤ debt
    · rw [covered enough]
    · obtain ⟨_, _, exactValue⟩ := uncovered (lt_of_not_ge enough)
      rw [exactValue]; exact le_max_left _ _
  refine ⟨shortfall, assessed, nonnegative, ?_⟩
  by_cases zero : shortfall.val = 0
  · have cashFits := i128_bounds cache.cash
    omega
  · have debtNonnegative : 0 ≤ debt := by
      unfold IsCeil at debtValue
      rw [ite_eq_left (by norm_num)] at debtValue
      have product := mul_nonneg invariant.shares.2.2 invariant.bi_pos.le
      nlinarith
    have limited := bounded (by omega)
    have positiveScale : (0 : Int) < 10^(27 - cache.params.asset_decimals.val) := by positivity
    have scale : (1 : Int) ≤ 10^(27 - cache.params.asset_decimals.val) := by omega
    have scaled : cache.cash.val + shortfall.val ≤
        (cache.cash.val + shortfall.val) * 10^(27 - cache.params.asset_decimals.val) := by
      simpa only [mul_one] using mul_le_mul_of_nonneg_left scale (add_nonneg invariant.cash nonnegative)
    nlinarith

private theorem checked_nonnegative_sub {amount debit : I128}
    (nonnegative : 0 ≤ debit.val) (fits : debit.val ≤ amount.val) :
    ∃ refund, I128.checked_sub amount debit = some refund := by
  have amountBound := i128_bounds amount
  have checked := I128.checked_sub_bv_spec amount debit
  change (match core.num.checked_sub_IScalar amount debit with
    | some z => _
    | none => _) at checked
  cases sub : core.num.checked_sub_IScalar amount debit with
  | none =>
    rw [sub] at checked
    simp only [I128.min_eq, I128.max_eq] at checked
    exact (checked ⟨by omega, by omega⟩).elim
  | some refund => exact ⟨refund, sub⟩

/-- Once a valid market loads and the offer passes sign validation, generated
recapitalization finishes all arithmetic, including accrual and refund. -/
def recapArithmeticReturns : Prop :=
  ∀ env key (initial : market_cache.Cache) (offer : I128),
    market_cache.Cache.load env key = ok initial → PoolInv initial → ValueCeil initial →
    PoolAeneas.RatesProofs.ValidRateModel initial.params → initial.params.asset_decimals.val ≤ 27 →
    0 ≤ offer.val → ∃ result, ops.recapitalize.accounting env key offer = ok result

theorem recap_arithmetic_returns : recapArithmeticReturns := by
  intro env key initial offer loaded invariant ceiling model decimals offerNonnegative
  obtain ⟨cache, renewed, cacheInvariant, cacheCeil, params⟩ :=
    renewed_market_admitted loaded invariant model ceiling
  obtain ⟨shortfall, assessed, shortfallNonnegative, shortfallFits⟩ :=
    bounded_backing_credit cache cacheInvariant cacheCeil (params ▸ decimals)
  let applied := core.cmp.impls.OrdI128.min offer shortfall
  have exactApplied : applied.val = min offer.val shortfall.val := min_i128_val _ _
  obtain ⟨refund, refundReturns⟩ := checked_nonnegative_sub (debit := applied) (amount := offer)
    (by rw [exactApplied]; exact le_min offerNonnegative shortfallNonnegative)
    (by rw [exactApplied]; exact min_le_left _ _)
  obtain ⟨credited, cashReturns⟩ := (credit_cash_spec cache applied).1.mpr ⟨
    by rw [exactApplied]; exact le_min offerNonnegative shortfallNonnegative,
    by have h := min_le_right offer.val shortfall.val; omega⟩
  refine ⟨⟨credited, ⟨applied⟩, refund⟩, ?_⟩
  have validates : offer >= 0#i128 := by simpa [IScalar.le_equiv] using offerNonnegative
  change I128.checked_sub offer (core.cmp.impls.OrdI128.min offer shortfall) = some refund at refundReturns
  change market_cache.cash.Cache.credit_cash cache (core.cmp.impls.OrdI128.min offer shortfall) =
    ok credited at cashReturns
  simp [ops.recapitalize.accounting, validation.require_nonneg_amount, validates, massert,
    renewed, assessed, refundReturns, core.option.Option.unwrap_or_else, cashReturns, commit_eq, lift]
  rfl

private theorem claim_burn_admitted {cache burned : market_cache.Cache} {value : Int} {amount : I128}
    (invariant : PoolInv cache) (ceiling : ValueCeil cache)
    (claim : ClaimResult cache value amount.val burned) :
    PoolInv burned ∧ ValueCeil burned ∧ burned.params = cache.params ∧
      0 ≤ amount.val ∧ amount.val ≤ burned.cash.val := by
  obtain ⟨fitsCash, _, nonnegative, _, _, unchanged, burns⟩ := claim
  by_cases zero : amount.val = 0
  · rw [unchanged zero]
    exact ⟨invariant, ceiling, rfl, nonnegative, fitsCash⟩
  · obtain ⟨shares, positiveShares, available, revenue, supply, frame, _⟩ := burns (by omega)
    have postShares : SharesInv burned := by
      unfold SharesInv
      have priorRevenue := invariant.shares.1
      have backed := invariant.shares.2.1
      refine ⟨by omega, by omega, ?_⟩
      rw [frame]
      exact invariant.shares.2.2
    have cash : burned.cash = cache.cash := by rw [frame]
    have nextInv := invariant.of_eq postShares (by rw [cash]; exact invariant.cash)
      (by rw [frame]) (by rw [frame])
    have nextCeil : ValueCeil burned := by
      apply ceiling.of_le
      · have fst : burned.supplied.val ≤ cache.supplied.val := by omega
        rw [show burned.supply_index = cache.supply_index by rw [frame]]
        exact mul_le_mul_of_nonneg_right fst invariant.si_pos.le
      · rw [show burned.borrowed = cache.borrowed by rw [frame],
          show burned.borrow_index = cache.borrow_index by rw [frame]]
    exact ⟨nextInv, nextCeil, by rw [frame], nonnegative, by rw [cash]; exact fitsCash⟩

private theorem utilization_outcome (env : Env) (cache : market_cache.Cache)
    (invariant : PoolInv cache) (ceiling : ValueCeil cache) (cap : 0 ≤ cache.params.max_utilization.val) :
    guards.require_exit_utilization_below_max env cache = ok () ∨
      guards.require_exit_utilization_below_max env cache = fail .assertionFailure := by
  obtain ⟨B, debt, debtFits⟩ := ceiling.2.fits_ceil invariant.bi_pos.le (le_refl _)
  obtain ⟨S, supply, supplyFits⟩ := ceiling.1.fits_floor invariant.si_pos.le (le_refl _)
  have supplied := invariant.shares.1.trans invariant.shares.2.1
  by_cases skipped : 10^27 ≤ cache.params.max_utilization.val
  · left
    unfold guards.require_exit_utilization_below_max
    simp only [market_cache.Cache.impl.params, bind_ok, ray_ge_eq, ray_one_val,
      skipped, decide_true, ↓reduceIte]
  · have enabled := lt_of_not_ge skipped
    by_cases utilization : UtilPass cache B S
    · left
      obtain ⟨u, accepted⟩ := (require_exit_utilization_below_max_spec env cache B S
        invariant.shares.2.2 invariant.bi_pos.le supplied invariant.si_pos.le
        cap enabled.le debt debtFits supply supplyFits).mpr (Or.inr utilization)
      cases u
      exact accepted
    · right
      exact require_exit_utilization_rejects_above_max env cache B S invariant.shares.2.2
        invariant.bi_pos.le supplied invariant.si_pos.le cap enabled debt debtFits supply supplyFits utilization

/-- With valid loaded state, Claim Revenue has an accounting result or
rejects at utilization or solvency. None of its checked arithmetic fails. -/
def revenueArithmeticOutcome : Prop :=
  ∀ env key (initial : market_cache.Cache), market_cache.Cache.load env key = ok initial →
    PoolInv initial → ValueCeil initial → PoolAeneas.RatesProofs.ValidRateModel initial.params →
    initial.params.asset_decimals.val ≤ 27 →
    (∃ result, ops.revenue.accounting env key = ok result) ∨
      ops.revenue.accounting env key = fail .assertionFailure

theorem revenue_arithmetic_outcome : revenueArithmeticOutcome := by
  intro env key initial loaded invariant ceiling model decimals
  obtain ⟨cache, renewed, cacheInvariant, cacheCeil, params⟩ :=
    renewed_market_admitted loaded invariant model ceiling
  obtain ⟨⟨amount, burned⟩, burnedOk, value, _, claim⟩ := spec_imp_eq_ok
    (burn_claimable_revenue_spec cache cacheInvariant.si_pos cacheInvariant.shares.1 cacheInvariant.cash
      cacheInvariant.shares.2.1 (params ▸ decimals)
      (cacheCeil.revenue_fits cacheInvariant.shares cacheInvariant.si_pos.le))
  have exactClaim : ClaimResult cache value amount.val burned := claim
  obtain ⟨burnedInv, burnedCeil, burnedParams, nonnegative, fitsCash⟩ :=
    claim_burn_admitted cacheInvariant cacheCeil exactClaim
  have utilizationCap : 0 ≤ burned.params.max_utilization.val := by
    rw [burnedParams, params]
    exact le_of_lt (lt_of_lt_of_le (lt_trans model.mid_pos model.mid_lt_opt) model.opt_le_maxu)
  rcases utilization_outcome env burned burnedInv burnedCeil utilizationCap with util | rejected
  · by_cases supplied : burned.supplied.val = 0
    · by_cases debt : burned.borrowed.val = 0
      · obtain ⟨debited, debitedOk⟩ := (debit_cash_spec burned amount).1.mpr ⟨nonnegative, fitsCash⟩
        left
        refine ⟨⟨debited, ⟨amount⟩⟩, ?_⟩
        simp [ops.revenue.accounting, renewed, burnedOk, util, guards.require_supply_for_debt,
          market_cache.Cache.impl.supplied, market_cache.Cache.impl.borrowed, ray_eq_eq, ray_ne_eq,
          zero_val, supplied, debt, massert, debitedOk, commit_eq]
      · right
        simp [ops.revenue.accounting, renewed, burnedOk, util, guards.require_supply_for_debt,
          market_cache.Cache.impl.supplied, market_cache.Cache.impl.borrowed, ray_eq_eq, ray_ne_eq,
          zero_val, supplied, debt, massert]
    · obtain ⟨debited, debitedOk⟩ := (debit_cash_spec burned amount).1.mpr ⟨nonnegative, fitsCash⟩
      left
      refine ⟨⟨debited, ⟨amount⟩⟩, ?_⟩
      simp [ops.revenue.accounting, renewed, burnedOk, util, guards.require_supply_for_debt,
        market_cache.Cache.impl.supplied, ray_eq_eq, zero_val, supplied, debitedOk, commit_eq]
  · right
    simp [ops.revenue.accounting, renewed, burnedOk, rejected]

end SourceBranches.PoolTreasuryFollowup
