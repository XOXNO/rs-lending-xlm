import SourceBranches.PoolBorrowScaling
import PoolAeneas.Proofs.ValueCeiling

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolBorrowRange

open PoolBorrowScaling

private theorem sum_overflow (env : Env) (a b : I128)
    (overflow : 2^127 ≤ a.val + b.val) : math.fp.Ray.checked_add a env b = fail .panic := by
  have bounds := I128.checked_add_bv_spec a b
  have absent : I128.checked_add a b = none := by
    change core.num.checked_add_IScalar a b = none
    cases chosen : core.num.checked_add_IScalar a b with
    | none => rfl
    | some value =>
      rw [chosen] at bounds
      simp only [I128.max_eq] at bounds
      omega
  simp [math.fp.Ray.checked_add, math.fp.checked_add_raw, absent, lift,
    core.option.Option.unwrap_or_else,
    math.fp.checked_add_raw.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

private theorem liquidation_buffer_outcome (env : Env) (cache : market_cache.Cache)
    (amount : I128) (invariant : PoolInv cache) (ceiling : ValueCeil cache)
    (decimals : cache.params.asset_decimals.val ≤ 27) :
    guards.require_liquidation_buffer env cache amount = ok () ∨
      guards.require_liquidation_buffer env cache amount = fail .assertionFailure := by
  have supply := invariant.shares.1.trans invariant.shares.2.1
  have product : 0 ≤ cache.supplied.val * cache.supply_index.val :=
    mul_nonneg supply invariant.si_pos.le
  obtain ⟨floor, rounded, fit⟩ := ceiling.1.fits_floor invariant.si_pos.le (le_refl _)
  obtain ⟨supplied, unscaled, suppliedFloor⟩ := spec_imp_eq_ok
    (unscale_supply_floor_spec cache.env cache.supplied cache.supply_index cache.params.asset_decimals
      decimals product ⟨floor, rounded, by
        have := IsFloor.nonneg (by norm_num) product rounded
        omega, fit⟩)
  have suppliedNonnegative : 0 ≤ supplied.val := IsFloor.nonneg (by positivity) product suppliedFloor
  obtain ⟨reserve, reserveCeil⟩ := isCeil_exists (supplied.val * 200) 10000 (by norm_num)
  have reserveBound : 0 ≤ reserve ∧ reserve ≤ supplied.val := by
    unfold IsCeil at reserveCeil
    rw [ite_eq_left (by norm_num)] at reserveCeil
    constructor <;> nlinarith
  obtain ⟨reserved, calculated, _⟩ := spec_imp_eq_ok
    (bps_apply_to_ceil_spec env constants.pool.LIQUIDATION_BUFFER_BPS supplied
      ⟨reserve, by rwa [liq_buffer_val], by omega, by have := i128_bounds supplied; omega⟩)
  have loadedSupply : market_cache.scale.Cache.unscale_supply_floor cache cache.supplied =
      ok supplied := unscaled
  by_cases passes : reserved.val ≤ (core.num.I128.saturating_sub cache.cash amount).val
  · left
    simp [guards.require_liquidation_buffer, market_cache.Cache.impl.supplied, loadedSupply,
      bps_from_same, calculated, market_cache.Cache.impl.cash, lift, passes, massert]
  · right
    simp [guards.require_liquidation_buffer, market_cache.Cache.impl.supplied, loadedSupply,
      bps_from_same, calculated, market_cache.Cache.impl.cash, lift, passes, massert]

private noncomputable def afterShares (env : Env) (cache : market_cache.Cache) (position : math.fp.Ray)
    (amount : I128) : Result ops.borrow.BorrowOutcome := do
  guards.require_within_entry_ceiling env cache
  guards.require_utilization_below_max env cache
  guards.require_supply_for_debt env cache
  let debited ← market_cache.cash.Cache.debit_cash cache amount
  let snapshot ← market_cache.Cache.commit debited
  let mutation ← market_cache.report.Cache.position_mutation debited position amount
  ok ⟨debited, mutation, snapshot⟩

private theorem after_shares_outcome (env : Env) (cache : market_cache.Cache)
    (position : math.fp.Ray) (amount : I128)
    (invariant : PoolInv cache) (model : PoolAeneas.RatesProofs.ValidRateModel cache.params)
    (nonnegative : 0 ≤ amount.val) (cash : amount.val ≤ cache.cash.val) :
    (∃ result, afterShares env cache position amount = ok result) ∨
      afterShares env cache position amount = fail .assertionFailure := by
  have supply := invariant.shares.1.trans invariant.shares.2.1
  have debt := invariant.shares.2.2
  have within := require_within_entry_ceiling_outcome env cache supply invariant.si_pos.le
    debt invariant.bi_pos.le
  by_cases ceiling : EntryFits cache.supplied.val cache.supply_index.val ∧
      EntryFits cache.borrowed.val cache.borrow_index.val
  · have entryCeiling : guards.require_within_entry_ceiling env cache = ok () := by
      simp [within, ceiling, massert]
    have value : ValueCeil cache := ⟨ValueWithin.of_entryFits ceiling.1,
      ValueWithin.of_entryFits ceiling.2⟩
    obtain ⟨borrowed, borrowVal, borrowFits⟩ := value.2.fits_ceil invariant.bi_pos.le (le_refl _)
    obtain ⟨supplied, supplyVal, supplyFits⟩ := value.1.fits_floor invariant.si_pos.le (le_refl _)
    have utilNonnegative : 0 ≤ cache.params.max_utilization.val := by
      have low := model.mid_pos
      have optimal := model.mid_lt_opt
      have maxUtil := model.opt_le_maxu
      omega
    have utilization := require_utilization_below_max_result env cache borrowed supplied debt
      invariant.bi_pos.le supply invariant.si_pos.le utilNonnegative model.maxu_le_ray
      borrowVal borrowFits supplyVal supplyFits
    by_cases passes : UtilPass cache borrowed supplied
    · have utilPassed : guards.require_utilization_below_max env cache = ok () := by
        simp [utilization, passes]
      by_cases supported : ¬ (cache.supplied.val = 0 ∧ cache.borrowed.val ≠ 0)
      · obtain ⟨⟨⟩, backs⟩ := (require_supply_for_debt_spec env cache).mpr supported
        obtain ⟨after, debited⟩ := (debit_cash_spec cache amount).1.mpr ⟨nonnegative, cash⟩
        exact Or.inl ⟨⟨after, ⟨⟨position⟩, indexOf after, amount, after.params.asset_decimals⟩,
          snapOf after⟩, by simp [afterShares, entryCeiling, utilPassed, backs, debited,
          commit_eq, position_mutation_eq]⟩
      · have unbacked : cache.supplied.val = 0 ∧ cache.borrowed.val ≠ 0 := by tauto
        exact Or.inr (by simp [afterShares, entryCeiling, utilPassed,
          guards.require_supply_for_debt, market_cache.Cache.impl.supplied,
          market_cache.Cache.impl.borrowed, ray_eq_eq, ray_ne_eq, zero_val,
          unbacked.1, unbacked.2, massert])
    · exact Or.inr (by simp [afterShares, entryCeiling, utilization, passes])
  · exact Or.inr (by simp [afterShares, within, ceiling, massert])

private theorem after_scaling {env entry cache minted}
    (reached : ScalingPrefix env entry cache)
    (scaled : market_cache.scale.Cache.calculate_scaled_borrow cache entry.action.amount = ok minted)
    (nonzero : 0 < minted.val) :
    ops.borrow.accounting env entry = (do
      let updated ← math.fp.Ray.checked_add entry.action.position.scaled_amount env minted
      let raised ← market_cache.shares.Cache.mint_debt cache minted
      afterShares env raised updated entry.action.amount) := by
  obtain ⟨⟨position, loaded⟩, positive, reserves, buffer⟩ := reached
  obtain ⟨_, _, _, same⟩ := load_leg_ok env entry.action cache position loaded
  subst position
  have admitted : entry.action.amount > 0#i128 := by simpa [IScalar.lt_equiv] using positive
  simp [ops.borrow.accounting, loaded, ops.borrow.mint_debt,
    validation.require_positive_amount, market_cache.cash.Cache.require_reserves, admitted, reserves,
    buffer, massert, scaled, math.fp.Ray.raw, nonzero, Std.bind_assoc, afterShares]

/-- First reached checked overflow in typed Borrow accounting. A valid
market cannot overflow on the ceiling division after a representable
asset rescale, because the debt index is at least RAY. -/
inductive ReachedBorrowOverflow (env : Env) (entry : types.pool.PoolBorrowEntry) : Prop
  | rescale {cache} (reached : ScalingPrefix env entry cache)
      (decimals : cache.params.asset_decimals.val < 27)
      (outside : 2^127 ≤ entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val))
  | position {cache minted} (reached : ScalingPrefix env entry cache)
      (scaled : market_cache.scale.Cache.calculate_scaled_borrow cache entry.action.amount = ok minted)
      (nonzero : 0 < minted.val)
      (outside : 2^127 ≤ entry.action.position.scaled_amount.val + minted.val)
  | market {cache minted updated} (reached : ScalingPrefix env entry cache)
      (scaled : market_cache.scale.Cache.calculate_scaled_borrow cache entry.action.amount = ok minted)
      (nonzero : 0 < minted.val)
      (added : math.fp.Ray.checked_add entry.action.position.scaled_amount env minted = ok updated)
      (outside : 2^127 ≤ cache.borrowed.val + minted.val)

private theorem reached_overflow_rejects {env entry} (reason : ReachedBorrowOverflow env entry) :
    ops.borrow.accounting env entry = fail .panic := by
  cases reason with
  | rescale reached decimals outside =>
    exact borrow_rescale_overflow _ _ _ reached decimals (by omega)
  | position reached scaled nonzero outside =>
    simp [after_scaling reached scaled nonzero, sum_overflow _ _ _ outside]
  | market reached scaled nonzero added outside =>
    simp [after_scaling reached scaled nonzero, added, market_cache.shares.Cache.mint_debt,
      sum_overflow _ _ _ outside]

/-- Under a successfully loaded bounded market, generated Borrow accounting
panics exactly at one of its reached arithmetic overflow sites. Validation,
the liquidation buffer and post-mint risk comparisons can reject only by
assertion, and the reserve-backed cash debit cannot overflow. -/
def borrowCheckedMath : Prop :=
  ∀ env (entry : types.pool.PoolBorrowEntry) initial,
    market_cache.Cache.load env entry.action.hub_asset = ok initial →
    PoolInv initial → PoolAeneas.RatesProofs.ValidRateModel initial.params →
    ValueCeil initial → initial.params.asset_decimals.val ≤ 18 →
    (ops.borrow.accounting env entry = fail .panic ↔ ReachedBorrowOverflow env entry)

theorem borrow_checked_math : borrowCheckedMath := by
  intro env entry initial read invariant model ceiling decimals
  refine ⟨?_, reached_overflow_rejects⟩
  intro failed
  by_contra noOverflow
  obtain ⟨cache, synced, valid, _, params, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env _ initial read invariant model)
  have bounded := spec_ok_eq (synced_market_keeps_ceiling env _ initial read invariant model ceiling) synced
  have supported : cache.params.asset_decimals.val < 27 := by rw [params]; omega
  have amountNonnegative : 0 ≤ entry.action.amount.val := by
    by_contra invalid
    simp [ops.borrow.accounting, ops.load_leg, validation.require_nonneg_amount,
      IScalar.le_equiv, invalid, massert] at failed
  have positionNonnegative : 0 ≤ entry.action.position.scaled_amount.val := by
    by_contra invalid
    simp [ops.borrow.accounting, ops.load_leg, validation.require_nonneg_amount,
      IScalar.le_equiv, amountNonnegative, invalid, massert] at failed
  have loaded : ops.load_leg env entry.action = ok (cache, entry.action.position.scaled_amount) := by
    simp [ops.load_leg, validation.require_nonneg_amount, IScalar.le_equiv, amountNonnegative,
      positionNonnegative, massert, synced, ray_from_same]
  have positive : 0 < entry.action.amount.val := by
    by_contra invalid
    simp [ops.borrow.accounting, loaded, ops.borrow.mint_debt,
      validation.require_positive_amount, invalid, massert] at failed
  have reserves : entry.action.amount.val ≤ cache.cash.val := by
    by_contra short
    simp [ops.borrow.accounting, loaded, ops.borrow.mint_debt, validation.require_positive_amount,
      positive, market_cache.cash.Cache.require_reserves, short, massert] at failed
  rcases liquidation_buffer_outcome env cache entry.action.amount valid bounded (by omega) with buffer | rejected
  swap
  · simp [ops.borrow.accounting, loaded, ops.borrow.mint_debt, validation.require_positive_amount,
      positive, market_cache.cash.Cache.require_reserves, reserves, rejected, massert] at failed
  have reached : ScalingPrefix env entry cache := ⟨⟨_, loaded⟩, positive, reserves, buffer⟩
  let rescaled : Int := entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val)
  have rescaledPositive : 0 < rescaled := by
    exact mul_pos positive (by positivity)
  have rescaledFits : rescaled < 2^127 := by
    by_contra! outside
    exact noOverflow (.rescale reached supported outside)
  obtain ⟨quotient, ceil⟩ := isCeil_exists (rescaled * 10^27) cache.borrow_index.val valid.bi_pos
  have quotientBounds := ceil_le_of_index_ge_ray rescaledPositive.le valid.bi_lo ceil
  obtain ⟨minted, calculated, mintCeil⟩ := spec_imp_eq_ok
    (calculate_scaled_borrow_spec cache.env entry.action.amount cache.params.asset_decimals
      cache.borrow_index supported valid.bi_pos.ne' ⟨by omega, rescaledFits⟩
      ⟨quotient, ceil, by omega, by omega⟩)
  have scaled : market_cache.scale.Cache.calculate_scaled_borrow cache entry.action.amount =
      ok minted := calculated
  have mintPositive : 0 < minted.val := by
    unfold IsCeil at mintCeil
    rw [ite_eq_left valid.bi_pos] at mintCeil
    have numerator : 0 < rescaled * 10^27 := mul_pos rescaledPositive (by norm_num)
    by_contra! nonpositive
    have product := mul_nonpos_of_nonpos_of_nonneg nonpositive valid.bi_pos.le
    exact (not_lt_of_ge product) (lt_of_lt_of_le numerator mintCeil.1)
  have positionFits : entry.action.position.scaled_amount.val + minted.val < 2^127 := by
    by_contra! outside
    exact noOverflow (.position reached scaled mintPositive outside)
  obtain ⟨updated, added, _⟩ := spec_imp_eq_ok
    (ray_checked_add_spec env entry.action.position.scaled_amount minted (by omega) positionFits)
  have marketFits : cache.borrowed.val + minted.val < 2^127 := by
    by_contra! outside
    exact noOverflow (.market reached scaled mintPositive added outside)
  have borrowedNonnegative := valid.shares.2.2
  obtain ⟨borrowed, addedDebt, debtExact⟩ :=
    spec_imp_eq_ok (ray_checked_add_spec cache.env cache.borrowed minted (by omega) marketFits)
  let raised := { cache with borrowed := borrowed }
  have mintedDebt : market_cache.shares.Cache.mint_debt cache minted = ok raised := by
    simp [market_cache.shares.Cache.mint_debt, addedDebt, raised]
  have shares := (mint_debt_preserves cache raised minted valid.shares mintPositive.le mintedDebt).1
  have raisedInvariant : PoolInv raised := valid.of_eq shares valid.cash rfl rfl
  have raisedModel : PoolAeneas.RatesProofs.ValidRateModel raised.params := by
    change PoolAeneas.RatesProofs.ValidRateModel cache.params
    rw [params]
    exact model
  rw [after_scaling reached scaled mintPositive, added, bind_ok, mintedDebt, bind_ok] at failed
  rcases after_shares_outcome env raised updated entry.action.amount raisedInvariant raisedModel
      amountNonnegative reserves with ⟨result, succeeded⟩ | rejected
  · rw [succeeded] at failed
    simp at failed
  · rw [rejected] at failed
    simp at failed

end SourceBranches.PoolBorrowRange
