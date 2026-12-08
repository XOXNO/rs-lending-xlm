-- Three-segment borrow-rate curve specifications (`rates::curve::calculate_annual_borrow_rate`).
import RatesAeneas.Proofs.CurveBase
import RatesAeneas.Proofs.RayRatio

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace RatesAeneas.Proofs

local notation "rv " r:max => IScalar.val (ty := IScalarTy.I128) r

structure ValidRateModel (p : types.MarketParams) : Prop where
  base_nonneg : 0 ≤ rv p.base_borrow_rate
  s1_nonneg : 0 ≤ rv p.slope1
  s2_nonneg : 0 ≤ rv p.slope2
  s3_nonneg : 0 ≤ rv p.slope3
  s3_le_max : rv p.slope3 ≤ rv p.max_borrow_rate
  base_lt_max : rv p.base_borrow_rate < rv p.max_borrow_rate
  max_le : rv p.max_borrow_rate ≤ 2 * 10^27
  sum_le_max : rv p.base_borrow_rate + rv p.slope1 + rv p.slope2 + rv p.slope3 ≤ rv p.max_borrow_rate
  mid_pos : 0 < rv p.mid_utilization
  mid_lt_opt : rv p.mid_utilization < rv p.optimal_utilization
  opt_lt_ray : rv p.optimal_utilization < 10^27
  opt_le_maxu : rv p.optimal_utilization ≤ rv p.max_utilization
  maxu_le_ray : rv p.max_utilization ≤ 10^27
  rf_nonneg : 0 ≤ rv p.reserve_factor
  rf_lt_bps : rv p.reserve_factor < 10000

def AnnualRate (p : types.MarketParams) (m r : Int) : Prop :=
  (m < rv p.mid_utilization →
    ∃ c, SegContrib m (rv p.slope1) (rv p.mid_utilization) c ∧
      r = min (rv p.base_borrow_rate + c) (rv p.max_borrow_rate)) ∧
  (rv p.mid_utilization ≤ m → m < rv p.optimal_utilization →
    ∃ c, SegContrib (m - rv p.mid_utilization) (rv p.slope2)
        (rv p.optimal_utilization - rv p.mid_utilization) c ∧
      r = min (rv p.base_borrow_rate + rv p.slope1 + c) (rv p.max_borrow_rate)) ∧
  (rv p.optimal_utilization ≤ m →
    ∃ c, SegContrib (m - rv p.optimal_utilization) (rv p.slope3)
        (10^27 - rv p.optimal_utilization) c ∧
      r = min (rv p.base_borrow_rate + rv p.slope1 + rv p.slope2 + c) (rv p.max_borrow_rate))

theorem slope_contribution_spec (env : Env) (e s g : math.fp.Ray)
    (he : 0 ≤ rv e) (heg : rv e ≤ rv g) (hg : 0 < rv g) (hs : 0 ≤ rv s) :
    rates.curve.slope_contribution env e s g ⦃ c =>
      SegContrib (rv e) (rv s) (rv g) (rv c) ∧ 0 ≤ rv c ∧ rv c ≤ rv s ⦄ := by
  unfold rates.curve.slope_contribution
  exact ray_mul_ray_ratio_frac_spec env s e g hs he heg hg

theorem calculate_annual_borrow_rate_spec (env : Env) (u : math.fp.Ray) (p : types.MarketParams)
    (hu : 0 ≤ rv u) (hp : ValidRateModel p) :
    rates.curve.calculate_annual_borrow_rate env u p ⦃ r =>
      AnnualRate p (min (rv u) (10^27)) (rv r) ⦄ := by
  obtain ⟨hb0, hbs1, hs2n, hs3n, hs3m, hbm, hm2, hsum, hmid, hmo, hor, _, _, _, _⟩ := hp
  unfold rates.curve.calculate_annual_borrow_rate
  rw [ray_gt_eq u math.fp.Ray.ONE, ray_one_val]; simp only [bind_ok]
  generalize hm : min (rv u) (10^27) = m
  have cap : ∀ a : math.fp.Ray, (do
      let b2 ← core.cmp.PartialOrd.gt.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay a p.max_borrow_rate
      if b2 then ok p.max_borrow_rate else ok a) ⦃ r => rv r = min (rv a) (rv p.max_borrow_rate) ⦄ := fun a => by
    simp only [ray_gt_eq, bind_ok]
    by_cases hc : rv p.max_borrow_rate < rv a <;> simp [hc] <;> omega
  have tail : ∀ X : math.fp.Ray, 0 ≤ rv X → rv X ≤ 10^27 → rv X = m →
      (do
        let b1 ← core.cmp.PartialOrd.lt.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay X p.mid_utilization
        let annual_rate ←
          if b1 then do
            let contribution ← rates.curve.slope_contribution env X p.slope1 p.mid_utilization
            math.fp.Ray.checked_add p.base_borrow_rate env contribution
          else do
            let b2 ← core.cmp.PartialOrd.lt.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay X p.optimal_utilization
            if b2 then do
              let excess ← math.fp.Ray.checked_sub X env p.mid_utilization
              let range ← math.fp.Ray.checked_sub p.optimal_utilization env p.mid_utilization
              let contribution ← rates.curve.slope_contribution env excess p.slope2 range
              let r1 ← math.fp.Ray.checked_add p.base_borrow_rate env p.slope1
              math.fp.Ray.checked_add r1 env contribution
            else do
              let r ← math.fp.Ray.checked_add p.base_borrow_rate env p.slope1
              let base_rate ← math.fp.Ray.checked_add r env p.slope2
              let excess ← math.fp.Ray.checked_sub X env p.optimal_utilization
              let range ← math.fp.Ray.checked_sub math.fp.Ray.ONE env p.optimal_utilization
              let contribution ← rates.curve.slope_contribution env excess p.slope3 range
              math.fp.Ray.checked_add base_rate env contribution
        let b2 ← core.cmp.PartialOrd.gt.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay annual_rate p.max_borrow_rate
        if b2 then ok p.max_borrow_rate else ok annual_rate) ⦃ r => AnnualRate p m (rv r) ⦄ := by
    intro X hX0 hX1 hXm; simp only [ray_lt_eq, bind_ok]
    by_cases h1 : rv X < rv p.mid_utilization
    · simp only [h1, decide_true, ↓reduceIte]
      step with slope_contribution_spec env X p.slope1 p.mid_utilization hX0 (by omega) hmid hbs1 as ⟨c, hc, hc0, hcs⟩
      step with ray_checked_add_spec env p.base_borrow_rate c (by omega) as ⟨a, ha⟩
      exact WP.spec_mono (cap a) fun z hz =>
        ⟨fun _ => ⟨rv c, hXm ▸ hc, by rw [hz, ha]⟩, fun h => absurd h (by omega), fun h => absurd h (by omega)⟩
    · simp only [h1, decide_false, Bool.false_eq_true, ↓reduceIte]
      by_cases h2 : rv X < rv p.optimal_utilization
      · simp only [h2, decide_true, ↓reduceIte]
        step with ray_checked_sub_spec env X p.mid_utilization (by omega) (by omega) as ⟨e, he⟩
        step with ray_checked_sub_spec env p.optimal_utilization p.mid_utilization (by omega) (by omega) as ⟨g, hg⟩
        step with slope_contribution_spec env e p.slope2 g (by omega) (by omega) (by omega) hs2n as ⟨c, hc, hc0, hcs⟩
        step with ray_checked_add_spec env p.base_borrow_rate p.slope1 (by omega) as ⟨a1, ha1⟩
        step with ray_checked_add_spec env a1 c (by omega) as ⟨a, ha⟩
        exact WP.spec_mono (cap a) fun z hz =>
          ⟨fun h => absurd h (by omega), fun _ _ => ⟨rv c, by rwa [← hXm, ← he, ← hg], by rw [hz, ha, ha1]⟩,
           fun h => absurd h (by omega)⟩
      · simp only [h2, decide_false, Bool.false_eq_true, ↓reduceIte]
        step with ray_checked_add_spec env p.base_borrow_rate p.slope1 (by omega) as ⟨a1, ha1⟩
        step with ray_checked_add_spec env a1 p.slope2 (by omega) as ⟨a2, ha2⟩
        step with ray_checked_sub_spec env X p.optimal_utilization (by omega) (by omega) as ⟨e, he⟩
        step with ray_checked_sub_spec env math.fp.Ray.ONE p.optimal_utilization (by omega)
          (by rw [ray_one_val]; omega) as ⟨g, hg⟩
        rw [ray_one_val] at hg
        step with slope_contribution_spec env e p.slope3 g (by omega) (by omega) (by omega) hs3n as ⟨c, hc, hc0, hcs⟩
        step with ray_checked_add_spec env a2 c (by omega) as ⟨a, ha⟩
        exact WP.spec_mono (cap a) fun z hz =>
          ⟨fun h => absurd h (by omega), fun _ h => absurd h (by omega),
           fun _ => ⟨rv c, by rwa [← hXm, ← he, ← hg], by rw [hz, ha, ha2, ha1]⟩⟩
  by_cases hU : 10^27 < rv u
  · simp only [hU, decide_true, ↓reduceIte, bind_ok]
    exact tail math.fp.Ray.ONE (by rw [ray_one_val]; norm_num) (by rw [ray_one_val]) (by rw [ray_one_val, ← hm]; omega)
  · simp only [hU, decide_false, Bool.false_eq_true, ↓reduceIte, bind_ok]
    exact tail u hu (by omega) (by rw [← hm]; omega)

theorem AnnualRate.bounds {p : types.MarketParams} {m r : Int} (hp : ValidRateModel p)
    (hm0 : 0 ≤ m) (hm1 : m ≤ 10^27) (h : AnnualRate p m r) :
    rv p.base_borrow_rate ≤ r ∧ r ≤ rv p.max_borrow_rate := by
  obtain ⟨hb0, hbs1, hs2n, hs3n, hs3m, hbm, hm2, hsum, hmid, hmo, hor, _, _, _, _⟩ := hp
  obtain ⟨h1, h2, h3⟩ := h
  by_cases c1 : m < rv p.mid_utilization
  · obtain ⟨c, hc, rfl⟩ := h1 c1; have := SegContrib.bound hm0 c1.le hmid hbs1 hc
    exact ⟨le_min (by omega) hbm.le, min_le_right _ _⟩
  by_cases c2 : m < rv p.optimal_utilization
  · obtain ⟨c, hc, rfl⟩ := h2 (by omega) c2
    have := SegContrib.bound (by omega) (by omega) (by omega) hs2n hc
    exact ⟨le_min (by omega) hbm.le, min_le_right _ _⟩
  · obtain ⟨c, hc, rfl⟩ := h3 (by omega)
    have := SegContrib.bound (by omega) (by omega) (by omega) hs3n hc
    exact ⟨le_min (by omega) hbm.le, min_le_right _ _⟩

theorem calculate_annual_borrow_rate_bounds (env : Env) (u : math.fp.Ray) (p : types.MarketParams)
    (hu : 0 ≤ rv u) (hp : ValidRateModel p) :
    rates.curve.calculate_annual_borrow_rate env u p ⦃ r =>
      rv p.base_borrow_rate ≤ rv r ∧ rv r ≤ rv p.max_borrow_rate ⦄ :=
  WP.spec_mono (calculate_annual_borrow_rate_spec env u p hu hp) fun _ => AnnualRate.bounds hp (by omega) (by omega)

def SameSegment (p : types.MarketParams) (m m' : Int) : Prop :=
  (m' < rv p.mid_utilization) ∨
  (rv p.mid_utilization ≤ m ∧ m' < rv p.optimal_utilization) ∨
  (rv p.optimal_utilization ≤ m)

theorem AnnualRate.mono_segment {p : types.MarketParams} {m m' r r' : Int}
    (hp : ValidRateModel p) (hmm : m ≤ m') (hseg : SameSegment p m m')
    (h : AnnualRate p m r) (h' : AnnualRate p m' r') : r ≤ r' := by
  obtain ⟨_, hbs1, hs2n, hs3n, _, _, _, _, hmid, hmo, hor, _, _, _, _⟩ := hp
  obtain ⟨h1, h2, h3⟩ := h; obtain ⟨h1', h2', h3'⟩ := h'
  rcases hseg with c | ⟨c1, c2⟩ | c
  · obtain ⟨x, hx, rfl⟩ := h1 (by omega); obtain ⟨x', hx', rfl⟩ := h1' c
    exact min_le_min_right _ (by have := SegContrib.mono hbs1 hmid hmm hx hx'; omega)
  · obtain ⟨x, hx, rfl⟩ := h2 c1 (by omega); obtain ⟨x', hx', rfl⟩ := h2' (by omega) c2
    exact min_le_min_right _ (by have := SegContrib.mono hs2n (by omega) (by omega) hx hx'; omega)
  · obtain ⟨x, hx, rfl⟩ := h3 c; obtain ⟨x', hx', rfl⟩ := h3' (by omega)
    exact min_le_min_right _ (by have := SegContrib.mono hs3n (by omega) (by omega) hx hx'; omega)

theorem calculate_annual_borrow_rate_mono (env : Env) (u u' : math.fp.Ray)
    (p : types.MarketParams) (hu : 0 ≤ rv u) (huu : rv u ≤ rv u') (hp : ValidRateModel p)
    (hseg : SameSegment p (min (rv u) (10^27)) (min (rv u') (10^27))) :
    rates.curve.calculate_annual_borrow_rate env u p ⦃ r =>
      rates.curve.calculate_annual_borrow_rate env u' p ⦃ r' => rv r ≤ rv r' ⦄ ⦄ :=
  WP.spec_mono (calculate_annual_borrow_rate_spec env u p hu hp) fun _ hr =>
    WP.spec_mono (calculate_annual_borrow_rate_spec env u' p (by omega) hp)
      fun _ hr' => AnnualRate.mono_segment hp (by omega) hseg hr hr'

theorem AnnualRate.mono {p : types.MarketParams} {m m' r r' : Int}
    (hp : ValidRateModel p) (hm0 : 0 ≤ m) (hmm : m ≤ m') (hm1 : m' ≤ 10^27)
    (h : AnnualRate p m r) (h' : AnnualRate p m' r') : r ≤ r' := by
  obtain ⟨_, hbs1, hs2n, hs3n, _, _, _, _, hmid, hmo, hor, _, _, _, _⟩ := hp
  obtain ⟨h1, h2, h3⟩ := h; obtain ⟨h1', h2', h3'⟩ := h'
  by_cases c1 : m < rv p.mid_utilization
  · obtain ⟨x, hx, rfl⟩ := h1 c1; have := SegContrib.bound hm0 c1.le hmid hbs1 hx
    by_cases d1 : m' < rv p.mid_utilization
    · obtain ⟨x', hx', rfl⟩ := h1' d1
      exact min_le_min_right _ (by have := SegContrib.mono hbs1 hmid hmm hx hx'; omega)
    by_cases d2 : m' < rv p.optimal_utilization
    · obtain ⟨x', hx', rfl⟩ := h2' (by omega) d2
      exact min_le_min_right _ (by have := SegContrib.bound (by omega) (by omega) (by omega) hs2n hx'; omega)
    · obtain ⟨x', hx', rfl⟩ := h3' (by omega)
      exact min_le_min_right _ (by have := SegContrib.bound (by omega) (by omega) (by omega) hs3n hx'; omega)
  by_cases c2 : m < rv p.optimal_utilization
  · obtain ⟨x, hx, rfl⟩ := h2 (by omega) c2
    have := SegContrib.bound (by omega) (by omega) (by omega) hs2n hx
    by_cases d2 : m' < rv p.optimal_utilization
    · obtain ⟨x', hx', rfl⟩ := h2' (by omega) d2
      exact min_le_min_right _ (by have := SegContrib.mono hs2n (by omega) (by omega) hx hx'; omega)
    · obtain ⟨x', hx', rfl⟩ := h3' (by omega)
      exact min_le_min_right _ (by have := SegContrib.bound (by omega) (by omega) (by omega) hs3n hx'; omega)
  · obtain ⟨x, hx, rfl⟩ := h3 (by omega); obtain ⟨x', hx', rfl⟩ := h3' (by omega)
    exact min_le_min_right _ (by have := SegContrib.mono hs3n (by omega) (by omega) hx hx'; omega)

theorem calculate_annual_borrow_rate_monotone (env : Env) (u u' : math.fp.Ray)
    (p : types.MarketParams) (hu : 0 ≤ rv u) (huu : rv u ≤ rv u') (hp : ValidRateModel p) :
    rates.curve.calculate_annual_borrow_rate env u p ⦃ r =>
      rates.curve.calculate_annual_borrow_rate env u' p ⦃ r' => rv r ≤ rv r' ⦄ ⦄ :=
  WP.spec_mono (calculate_annual_borrow_rate_spec env u p hu hp) fun _ hr =>
    WP.spec_mono (calculate_annual_borrow_rate_spec env u' p (by omega) hp)
      fun _ hr' => AnnualRate.mono hp (by omega) (min_le_min_right _ huu) (min_le_right _ _) hr hr'

theorem AnnualRate.at_kinks {p : types.MarketParams} {m r : Int} (hp : ValidRateModel p)
    (h : AnnualRate p m r) :
    (m = rv p.mid_utilization →
      r = min (rv p.base_borrow_rate + rv p.slope1) (rv p.max_borrow_rate) ∧
      r = rv p.base_borrow_rate + rv p.slope1) ∧
    (m = rv p.optimal_utilization →
      r = min (rv p.base_borrow_rate + rv p.slope1 + rv p.slope2) (rv p.max_borrow_rate) ∧
      r = rv p.base_borrow_rate + rv p.slope1 + rv p.slope2) ∧
    (m = 10^27 →
      r = min (rv p.base_borrow_rate + rv p.slope1 + rv p.slope2 + rv p.slope3)
        (rv p.max_borrow_rate) ∧
      r = rv p.base_borrow_rate + rv p.slope1 + rv p.slope2 + rv p.slope3) := by
  obtain ⟨_, hbs1, hs2n, hs3n, _, _, _, hsum, _, hmo, hor, _, _, _, _⟩ := hp
  obtain ⟨_, h2, h3⟩ := h
  refine ⟨fun hm => ?_, fun hm => ?_, fun hm => ?_⟩
  · obtain ⟨x, hx, rfl⟩ := h2 (by omega) (by omega)
    rw [show m - rv p.mid_utilization = 0 by omega] at hx
    rw [SegContrib.zero (by omega) hx]; simp; omega
  · obtain ⟨x, hx, rfl⟩ := h3 (by omega)
    rw [show m - rv p.optimal_utilization = 0 by omega] at hx
    rw [SegContrib.zero (by omega) hx]; simp; omega
  · obtain ⟨x, hx, rfl⟩ := h3 (by omega)
    rw [hm] at hx; rw [SegContrib.full (by omega) hx]; constructor <;> omega

theorem calculate_annual_borrow_rate_at_kinks (env : Env) (u : math.fp.Ray)
    (p : types.MarketParams) (hu : 0 ≤ rv u) (hp : ValidRateModel p) :
    rates.curve.calculate_annual_borrow_rate env u p ⦃ r =>
      (rv u = rv p.mid_utilization →
        rv r = min (rv p.base_borrow_rate + rv p.slope1) (rv p.max_borrow_rate) ∧
        rv r = rv p.base_borrow_rate + rv p.slope1) ∧
      (rv u = rv p.optimal_utilization →
        rv r = min (rv p.base_borrow_rate + rv p.slope1 + rv p.slope2) (rv p.max_borrow_rate) ∧
        rv r = rv p.base_borrow_rate + rv p.slope1 + rv p.slope2) ∧
      (10^27 ≤ rv u →
        rv r = min (rv p.base_borrow_rate + rv p.slope1 + rv p.slope2 + rv p.slope3)
          (rv p.max_borrow_rate) ∧
        rv r = rv p.base_borrow_rate + rv p.slope1 + rv p.slope2 + rv p.slope3) ⦄ := by
  have := hp.mid_lt_opt; have := hp.opt_lt_ray
  refine WP.spec_mono (calculate_annual_borrow_rate_spec env u p hu hp) fun _ hr => ?_
  obtain ⟨k1, k2, k3⟩ := AnnualRate.at_kinks hp hr
  exact ⟨fun _ => k1 (by omega), fun _ => k2 (by omega), fun _ => k3 (by omega)⟩

end RatesAeneas.Proofs
