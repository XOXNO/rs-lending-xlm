import RatesAeneas.Proofs.Curve

/-
`rates::curve::calculate_borrow_rate` (per-millisecond rate) and
`rates::curve::calculate_deposit_rate`.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

local notation "rv " r:max => IScalar.val (ty := IScalarTy.I128) r

/-- **`calculate_borrow_rate` is the annual rate divided by
`MILLISECONDS_PER_YEAR`, rounded half up, and never aborts.** Under the same
hypotheses as `calculate_annual_borrow_rate_spec` (utilization `≥ 0`, a rate
model passing `InterestRateModel::verify`), the per-millisecond rate `r`
satisfies `r = half_up(a / 31_556_926_000)` where `a` is the annual rate at
the clamped utilization (`AnnualRate`), which lies in
`[base_borrow_rate, max_borrow_rate]`. -/
theorem calculate_borrow_rate_spec (env : Env) (u : math.fp.Ray) (p : types.MarketParams)
    (hu : 0 ≤ rv u) (hp : ValidRateModel p) :
    rates.curve.calculate_borrow_rate env u p ⦃ r =>
      ∃ a, AnnualRate p (min (rv u) (10^27)) a ∧
        rv p.base_borrow_rate ≤ a ∧ a ≤ rv p.max_borrow_rate ∧
        IsHalfUp a 31556926000 (rv r) ⦄ := by
  unfold rates.curve.calculate_borrow_rate math.fp.Ray.div_by_int
  step with calculate_annual_borrow_rate_spec env u p hu hp as ⟨a, ha⟩
  have hab := AnnualRate.bounds hp (by omega) (by omega) ha
  have hmpy : constants.production.shared.MILLISECONDS_PER_YEAR = 31556926000#u64 := by
    unfold constants.production.shared.MILLISECONDS_PER_YEAR; rfl
  rw [hmpy]
  step with UScalar.hcast_inBounds_spec .I128 (31556926000#u64)
    (by scalar_tac) as ⟨n, hn⟩
  have hn' : n.val = 31556926000 := by rw [hn]; simp
  step with div_by_int_half_up_spec env a n (by omega) as ⟨q, hq⟩
  have hb0 := hp.base_nonneg
  refine ⟨rv a, ha, hab.1, hab.2, ?_⟩
  unfold IsHalfAway at hq
  rw [ite_eq_left (by omega), hn'] at hq
  exact hq

/-- **The per-millisecond borrow rate never decreases as utilization rises.**
For a rate model passing `InterestRateModel::verify` and utilizations
`0 ≤ u ≤ u'`, both calls return and `calculate_borrow_rate u ≤
calculate_borrow_rate u'`. This is the rate accrual applies
(`interest::simulate`); `calculate_annual_borrow_rate_monotone` covers the
annual rate it is derived from, and half-up division by
`MILLISECONDS_PER_YEAR` preserves the order. -/
theorem calculate_borrow_rate_monotone (env : Env) (u u' : math.fp.Ray)
    (p : types.MarketParams) (hu : 0 ≤ rv u) (huu : rv u ≤ rv u') (hp : ValidRateModel p) :
    rates.curve.calculate_borrow_rate env u p ⦃ r =>
      rates.curve.calculate_borrow_rate env u' p ⦃ r' => rv r ≤ rv r' ⦄ ⦄ := by
  obtain ⟨r, hr, a, ha, -, -, hra⟩ := spec_imp_eq_ok (calculate_borrow_rate_spec env u p hu hp)
  obtain ⟨r', hr', a', ha', -, -, hra'⟩ :=
    spec_imp_eq_ok (calculate_borrow_rate_spec env u' p (le_trans hu huu) hp)
  rw [hr, hr']
  simp only [WP.spec_ok]
  have haa : a ≤ a' := AnnualRate.mono hp (le_min hu (by norm_num))
    (min_le_min_right _ huu) (min_le_right _ _) ha ha'
  exact IsHalfUp.mono (by norm_num) haa hra hra'

end RatesAeneas.Proofs
