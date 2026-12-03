import PoolAeneas.Proofs.ValueCeiling

open Aeneas Aeneas.Std Result FixedPoint.Spec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolSettlementRange

private theorem positive_ceil_bounds {n d q : Int} (nonnegative : 0 ≤ n) (positive : 0 < d)
    (rounded : IsCeil n d q) : 0 ≤ q ∧ q ≤ n := by
  unfold IsCeil at rounded
  rw [ite_eq_left positive] at rounded
  constructor
  · by_contra neg
    have := mul_neg_of_neg_of_pos (lt_of_not_ge neg) positive
    omega
  · by_contra above
    have one : 1 ≤ d := by omega
    have product := mul_le_mul_of_nonneg_left one nonnegative
    have lower := mul_le_mul_of_nonneg_right (show n ≤ q - 1 by omega) positive.le
    nlinarith

/-- For nonnegative operands and a positive divisor, a ceiling above the
signed upper bound forces the widened path and rejects when narrowed. -/
theorem ceil_mul_div_overflow (env : Env) (x y d : I128) (q : Int)
    (xNonnegative : 0 ≤ x.val) (yNonnegative : 0 ≤ y.val) (positive : 0 < d.val)
    (rounded : IsCeil (x.val * y.val) d.val q) (overflow : 2^127 ≤ q) :
    math.fp_core.mul_div_ceil env x y d = fail .panic := by
  have nn := mul_nonneg xNonnegative yNonnegative
  have product := (positive_ceil_bounds nn positive rounded).2
  have xBound := i128_bounds x
  have yBound := i128_bounds y
  have largeBounds : -2^254 ≤ x.val * y.val ∧ x.val * y.val ≤ 2^254 := by
    refine ⟨le_trans (by norm_num) nn, ?_⟩
    calc
      x.val * y.val ≤ (2^127 : Int) * 2^127 :=
        mul_le_mul (by omega) (by omega) yNonnegative (by positivity)
      _ = 2^254 := by norm_num
  have positiveDivisor : d ≠ 0#i128 := fun zero => by rw [zero] at positive; simp at positive
  have noProduct : I128.checked_mul x y = none := by
    change core.num.checked_mul_IScalar x y = none
    have spec := I128.checked_mul_bv_spec x y
    cases tried : core.num.checked_mul_IScalar x y with
    | none => rfl
    | some impossible =>
      rw [tried] at spec
      have upper := spec.2.1
      rw [I128.max_eq] at upper
      omega
  let wide : Result aeneas_pool_shim.I256 := do
    let operands ← math.fp_core.to_i256_operands env x y d
    let nonnegative ← math.fp_core.quotient_is_nonnegative x y d
    let product ← aeneas_pool_shim.I256.mul operands.1 operands.2.1
    math.fp_core.div_ceil_i256 env product operands.2.2 nonnegative
  have wideSpec : wide ⦃ r => IsCeil (x.val * y.val) d.val r ⦄ := by
    unfold wide math.fp_core.to_i256_operands
    step as ⟨a, ha⟩
    step as ⟨b, hb⟩
    step as ⟨c, hc⟩
    step with quotient_is_nonnegative_spec x y d (ne_of_gt positive) as ⟨nn, hnn⟩
    step as ⟨value, exactProduct⟩
    · simp only [aeneas_pool_shim.I256.InRange, ha, hb,
        show aeneas_pool_shim.I256.MIN = -2^255 from rfl,
        show aeneas_pool_shim.I256.MAX = 2^255 - 1 from rfl]
      omega
    rw [ha, hb] at exactProduct
    rw [hc] at *
    rw [← exactProduct]
    exact div_ceil_i256_spec env value d.val (ne_of_gt positive)
      (exactProduct ▸ largeBounds) nn (exactProduct ▸ hnn)
  obtain ⟨wideValue, computed, exactCeil⟩ := spec_imp_eq_ok wideSpec
  have exactQ : (wideValue : Int) = q := IsCeil.unique (ne_of_gt positive) exactCeil rounded
  have noNarrow : IScalar.tryMkOpt .I128 q = none := by
    have selected := IScalar.tryMkOpt_eq .I128 q
    cases narrowed : IScalar.tryMkOpt .I128 q with
    | none => rfl
    | some result =>
      rw [narrowed] at selected
      have bound := i128_bounds result
      omega
  have narrow : math.fp_core.to_i128 env wideValue = fail .panic := by
    simp [math.fp_core.to_i128, aeneas_pool_shim.I256.to_i128, exactQ, noNarrow,
      core.option.Option.unwrap_or_else,
      math.fp_core.to_i128.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
  have widened : (wide >>= math.fp_core.to_i128 env) = fail .panic := by
    rw [computed, bind_tc_ok, narrow]
  simp only [wide, bind_tc_eq, Std.bind_assoc] at widened
  unfold math.fp_core.mul_div_ceil math.fp_core.require_nonzero_divisor
  simp only [massert, positiveDivisor, not_false_eq_true, ↓reduceIte, noProduct, lift,
    core.option.Option.and_then, bind_ok]
  exact widened

private theorem revenue_add_overflow (env : Env) (x y : I128) (overflow : 2^127 ≤ x.val + y.val) :
    math.fp.Ray.checked_add x env y = fail .panic := by
  have noAdd : I128.checked_add x y = none := by
    change core.num.checked_add_IScalar x y = none
    have spec := I128.checked_add_bv_spec x y
    cases tried : core.num.checked_add_IScalar x y with
    | none => rfl
    | some impossible =>
      rw [tried] at spec
      have upper := spec.2.1
      rw [I128.max_eq] at upper
      omega
  simp [math.fp.Ray.checked_add, math.fp.checked_add_raw, noAdd, lift, core.option.Option.unwrap_or_else,
    math.fp.checked_add_raw.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-- On a synchronized market satisfying the accounting and value ceilings,
Seize classifies overflow and first guard rejection even for an oversized
leg. Deposit first checks the signed revenue sum; Borrow first checks the
ceiling-valued debt before socializing the loss or burning the shares. -/
def seizeCheckedMath : Prop :=
  ∀ env (entry : types.pool.PoolSeizeEntry) (initial : market_cache.Cache),
    market_cache.Cache.load env entry.hub_asset = ok initial → PoolInv initial → ValueCeil initial →
    PoolAeneas.RatesProofs.ValidRateModel initial.params → 0 ≤ entry.position.scaled_amount.val →
    ∃ cache : market_cache.Cache, ops.synced_market env entry.hub_asset = ok cache ∧
      (entry.side = .Deposit →
        if 2^127 ≤ cache.revenue.val + entry.position.scaled_amount.val then
          ops.seize.apply env entry = fail .panic
        else if cache.supplied.val < cache.revenue.val + entry.position.scaled_amount.val then
          ops.seize.apply env entry = fail .assertionFailure
        else ∃ snapshot, ops.seize.apply env entry = ok snapshot) ∧
      (entry.side = .Borrow → ∃ q : Int,
        IsCeil (entry.position.scaled_amount.val * cache.borrow_index.val) (10^27) q ∧
        (if 2^127 ≤ q then ops.seize.apply env entry = fail .panic
        else if cache.borrowed.val < entry.position.scaled_amount.val then
          ops.seize.apply env entry = fail .assertionFailure
        else ∃ snapshot, ops.seize.apply env entry = ok snapshot))

theorem seize_checked_math : seizeCheckedMath := by
  intro env entry initial loaded initialInvariant initialCeil model shares
  obtain ⟨cache, synced, invariant, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env _ initial loaded initialInvariant model)
  have ceiling := spec_ok_eq (synced_market_keeps_ceiling env _ initial loaded initialInvariant model initialCeil) synced
  obtain ⟨⟨⟩, validated⟩ := (require_nonneg_amount_iff env entry.position.scaled_amount).mpr shares
  refine ⟨cache, synced, ?_, ?_⟩
  · intro deposit
    by_cases exceeds : 2^127 ≤ cache.revenue.val + entry.position.scaled_amount.val
    · rw [ite_eq_left exceeds]
      simp [ops.seize.apply, validated, synced, ray_from_same, deposit,
        market_cache.shares.Cache.absorb_supply_as_revenue, revenue_add_overflow _ _ _ exceeds]
    · rw [ite_eq_right exceeds]
      have nonnegativeRevenue := invariant.shares.1
      obtain ⟨revenue, added, amount⟩ := spec_imp_eq_ok (ray_checked_add_spec cache.env cache.revenue
        entry.position.scaled_amount (by omega) (by omega))
      by_cases backs : cache.supplied.val < cache.revenue.val + entry.position.scaled_amount.val
      · rw [ite_eq_left backs]
        have denies : ¬ revenue.val ≤ cache.supplied.val := by rw [amount]; omega
        simp [ops.seize.apply, validated, synced, ray_from_same, deposit,
          market_cache.shares.Cache.absorb_supply_as_revenue, added,
          market_cache.shares.Cache.require_revenue_backed, ray_le_eq, denies, massert]
      · rw [ite_eq_right backs]
        have covered : revenue.val ≤ cache.supplied.val := by rw [amount]; omega
        simp [ops.seize.apply, validated, synced, ray_from_same, deposit,
          market_cache.shares.Cache.absorb_supply_as_revenue, added,
          market_cache.shares.Cache.require_revenue_backed, ray_le_eq, covered, massert, commit_eq]
  · intro borrow
    obtain ⟨q, rounded⟩ := exists_isCeil (entry.position.scaled_amount.val * cache.borrow_index.val)
      (10^27) (by norm_num)
    refine ⟨q, rounded, ?_⟩
    have nn := mul_nonneg shares invariant.bi_pos.le
    have rayPositive : 0 < constants.shared.RAY.val := by rw [ray_val]; norm_num
    by_cases exceeds : 2^127 ≤ q
    · rw [ite_eq_left exceeds]
      have rejected := ceil_mul_div_overflow cache.env entry.position.scaled_amount cache.borrow_index
        constants.shared.RAY q shares invariant.bi_pos.le rayPositive (by simpa only [ray_val] using rounded) exceeds
      simp [ops.seize.apply, validated, synced, ray_from_same, borrow,
        market_cache.scale.Cache.unscale_borrow_ceil_ray, math.fp.Ray.mul_ceil, rejected]
    · rw [ite_eq_right exceeds]
      have qNonnegative := (positive_ceil_bounds nn (by norm_num) rounded).1
      obtain ⟨badDebt, unscaled, debtExact⟩ := spec_imp_eq_ok (ray_mul_ceil_spec cache.env
        entry.position.scaled_amount cache.borrow_index ⟨q, rounded, by omega, by omega⟩)
      have debtNonnegative := (positive_ceil_bounds nn (by norm_num) debtExact).1
      obtain ⟨V, supplied, fits⟩ := ceiling.1.fits_half_up invariant.si_pos.le (le_refl _)
      obtain ⟨socialized, changed, frame, _, _⟩ := spec_imp_eq_ok
        (apply_bad_debt_spec cache badDebt V (invariant.shares.1.trans invariant.shares.2.1)
          invariant.si_pos debtNonnegative supplied fits)
      have debtUnchanged : socialized.borrowed = cache.borrowed := by rw [frame]
      by_cases excessive : cache.borrowed.val < entry.position.scaled_amount.val
      · rw [ite_eq_left excessive]
        have borrowNonnegative := invariant.shares.2.2
        simp [ops.seize.apply, validated, synced, ray_from_same, borrow,
          market_cache.scale.Cache.unscale_borrow_ceil_ray, unscaled, changed,
          market_cache.shares.Cache.burn_debt, debtUnchanged, math.fp.Ray.checked_sub,
          math.fp.checked_sub_nonneg, shares, borrowNonnegative, not_le_of_gt excessive, massert]
      · rw [ite_eq_right excessive]
        obtain ⟨_, subtracted, _⟩ := spec_imp_eq_ok
          (ray_checked_sub_spec socialized.env socialized.borrowed entry.position.scaled_amount
            shares (by rw [debtUnchanged]; exact le_of_not_gt excessive))
        simp [ops.seize.apply, validated, synced, ray_from_same, borrow,
          market_cache.scale.Cache.unscale_borrow_ceil_ray, unscaled, changed,
          market_cache.shares.Cache.burn_debt, subtracted, commit_eq]

end SourceBranches.PoolSettlementRange
