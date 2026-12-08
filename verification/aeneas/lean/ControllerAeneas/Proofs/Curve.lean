import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.Value
import ControllerAeneas.Proofs.Basic
import ControllerAeneas.Proofs.Wrappers

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas

set_option maxRecDepth 20000

namespace ControllerAeneas.Proofs

theorem BAD_DEBT_USD_THRESHOLD_spec :
    constants.controller.BAD_DEBT_USD_THRESHOLD ⦃ v => v.val = 5 * 10^18 ⦄ := by
  unfold constants.controller.BAD_DEBT_USD_THRESHOLD
    constants.production.shared.DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD
  have hw := WAD_val; step as ⟨v, hv⟩; rw [hv, hw]

theorem is_socializable_bad_debt_spec (debt coll : math.fp.Wad) :
    positions.liquidation.curve.is_socializable_bad_debt debt coll ⦃ b =>
      (b = true ↔ (coll.val < debt.val ∧ coll.val ≤ 5 * 10^18)) ⦄ := by
  unfold positions.liquidation.curve.is_socializable_bad_debt
  rw [wad_gt]; simp only [bind_ok]
  by_cases h : coll.val < debt.val
  · simp only [decide_eq_true h, ↓reduceIte]
    step with BAD_DEBT_USD_THRESHOLD_spec as ⟨t, ht⟩; simp [ht, h]
  · rw [decide_eq_false h]; simp [h]

theorem max_bonus_for_threshold_spec (env : Env) (p : math.fp.Wad) :
    positions.liquidation.curve.max_bonus_for_threshold env p ⦃ r =>
      (p.val ≤ 0 → r.val = 0) ∧
      (0 < p.val → ∃ c e, IsCeil (p.val * 10^4) (10^18) c ∧ 1 ≤ c ∧
        e = min c (10^4) ∧ IsFloor (10^4 * (10^4 - e)) e r.val) ⦄ := by
  unfold positions.liquidation.curve.max_bonus_for_threshold
  have hz : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  simp only [wad_le, hz]
  by_cases hp : p.val ≤ 0
  · simp only [hp, decide_true, bind_ok, ↓reduceIte]; rw [WP.spec_ok]
    exact ⟨fun _ => by unfold math.fp.Bps.ZERO; rfl, fun h => by omega⟩
  · have hp' : 0 < p.val := by omega
    simp only [hp, decide_false, Bool.false_eq_true, ↓reduceIte, bind_ok]
    have hpb := SorobanLeanAeneas.ResultLemmas.i128_bounds p
    norm_num at hpb
    obtain ⟨c, hc⟩ := isCeil_exists (p.val * 10^4) (10^18) (by norm_num)
    have hc' := (isCeil_pos (by norm_num)).mp hc
    have hc1 : 1 ≤ c := by by_contra h; nlinarith [hc'.1]
    have hcM : c < 2^127 := by nlinarith [hc'.2]
    rw [from_fraction_ceil_eq, show math.fp.Wad.ONE = constants.production.shared.WAD by unfold math.fp.Wad.ONE; rfl]
    step with mul_div_ceil_spec env p constants.production.shared.BPS
      constants.production.shared.WAD (by rw [WAD_val]; norm_num)
      ⟨c, by rw [BPS_val, WAD_val]; exact hc, by omega, hcM⟩ as ⟨i1, hi1⟩
    rw [BPS_val, WAD_val] at hi1
    have hie : i1.val = c := IsCeil.unique (by norm_num) hi1 hc
    have hB : (constants.production.shared.BPS : Std.I128).val = 10000 := by
      simpa using BPS_val
    rw [show math.fp.Bps.ONE = constants.production.shared.BPS by unfold math.fp.Bps.ONE; rfl]
    simp only [bps_from_same, bind_ok, core.cmp.Ord.clamp.trait_default, core.cmp.Ord.clamp.default,
      core.cmp.Ord.clamp_body, core.cmp.PartialOrd.le.default, core.cmp.PartialOrd.le_body,
      core.cmp.PartialOrd.lt.default, core.cmp.PartialOrd.lt_body,
      core.cmp.PartialOrd.gt.default, core.cmp.PartialOrd.gt_body,
      math.fp.Bps.Insts.CoreCmpPartialOrdBps.partial_cmp, math.fp.Bps.Insts.CoreCmpOrd.cmp,
      core.cmp.impls.OrdI128.cmp, massert]
    simp [hB, compare_lt_iff_lt, compare_gt_iff_gt, show ¬ i1.val < 1 by omega]
    by_cases hbig : 10000 < i1.val
    · simp only [hbig, ↓reduceIte, bind_ok, math.fp.Bps.checked_sub, math.fp.Bps.div_floor]
      step with checked_sub_nonneg_spec env constants.production.shared.BPS
        constants.production.shared.BPS (by rw [hB]; norm_num) (le_refl _) as ⟨d, hd⟩
      rw [sub_self] at hd
      step with mul_div_floor_spec env d constants.production.shared.BPS
        constants.production.shared.BPS (by rw [hB]; norm_num)
        ⟨0, by rw [hd, hB]; unfold IsFloor; norm_num, by norm_num, by norm_num⟩ as ⟨q, hq⟩
      intro _; refine ⟨c, hc, hc1, ?_⟩
      rw [show min c 10000 = 10000 by omega]; simpa [hd, hB] using hq
    · have hle : i1.val ≤ 10^4 := by omega
      simp only [hbig, ↓reduceIte, bind_ok, math.fp.Bps.checked_sub, math.fp.Bps.div_floor]
      step with checked_sub_nonneg_spec env constants.production.shared.BPS i1
        (by omega) (by rw [hB]; norm_num at hle ⊢; exact hle) as ⟨d, hd⟩
      have hi1pos : 0 < i1.val := by omega
      obtain ⟨q, hq⟩ := isFloor_exists (d.val * constants.production.shared.BPS.val) i1.val hi1pos
      have hq0 : 0 ≤ q := IsFloor.nonneg_of hi1pos hq (by rw [hd, hB]; norm_num at hle; nlinarith)
      have hqmax : q ≤ 10^8 := IsFloor.le_of hi1pos hq (by rw [hd, hB]; norm_num at hle ⊢; nlinarith)
      step with mul_div_floor_spec env d constants.production.shared.BPS i1 (by omega)
        ⟨q, hq, by omega, by norm_num at hqmax ⊢; omega⟩ as ⟨r, hr⟩
      intro _; refine ⟨c, hc, hc1, ?_⟩
      rw [show min c 10000 = c by norm_num at hle; omega]
      simpa [hd, hB, hie, mul_comm] using hr

theorem max_bonus_for_threshold_bound (env : Env) (p : math.fp.Wad)
    (hp0 : 0 < p.val) (hp1 : p.val ≤ 10^18) :
    positions.liquidation.curve.max_bonus_for_threshold env p ⦃ r =>
      0 ≤ r.val ∧ r.val ≤ 10^4 * (10^4 - 1) ∧ (10^4 + r.val) * p.val ≤ 10^4 * 10^18 ⦄ := by
  apply WP.spec_mono (max_bonus_for_threshold_spec env p)
  rintro r ⟨_, h⟩
  obtain ⟨c, e, hc, hc1, he, hf⟩ := h hp0
  have hc' := (isCeil_pos (by norm_num)).mp hc
  have hcB : c ≤ 10^4 := by by_contra h; nlinarith [hc'.2]
  have hee : e = c := by rw [he]; exact min_eq_left hcB
  subst hee
  have hf' := (isFloor_pos (by omega)).mp hf
  have hr0 : 0 ≤ r.val := IsFloor.nonneg_of (by omega) hf (by nlinarith)
  refine ⟨hr0, IsFloor.le_of (by omega) hf (by nlinarith), ?_⟩
  have h1 : (10^4 + r.val) * e ≤ 10^4 * 10^4 := by nlinarith [hf'.1]
  nlinarith [mul_le_mul_of_nonneg_left hc'.1 (show 0 ≤ 10^4 + r.val by omega)]

theorem max_bonus_for_threshold_antitone (env : Env) (p₁ p₂ : math.fp.Wad)
    (hp1 : 0 < p₁.val) (h12 : p₁.val ≤ p₂.val) :
    ∃ r₁ r₂, positions.liquidation.curve.max_bonus_for_threshold env p₁ = ok r₁ ∧
      positions.liquidation.curve.max_bonus_for_threshold env p₂ = ok r₂ ∧
      r₂.val ≤ r₁.val := by
  obtain ⟨r₁, e1, -, h1⟩ := spec_imp_eq_ok (max_bonus_for_threshold_spec env p₁)
  obtain ⟨r₂, e2, -, h2⟩ := spec_imp_eq_ok (max_bonus_for_threshold_spec env p₂)
  obtain ⟨c1, f1, hc1, hc11, hf1e, hf1⟩ := h1 hp1
  obtain ⟨c2, f2, hc2, -, hf2e, hf2⟩ := h2 (by omega)
  have hc1' := (isCeil_pos (by norm_num)).mp hc1
  have hc2' := (isCeil_pos (by norm_num)).mp hc2
  have hcc : c1 ≤ c2 := by
    by_contra hlt
    nlinarith [mul_le_mul_of_nonneg_right (show c2 ≤ c1 - 1 by omega) (by norm_num : (0 : Int) ≤ 10^18), hc1'.2, hc2'.1]
  have hf12 : f1 ≤ f2 := by rw [hf1e, hf2e]; exact min_le_min_right _ hcc
  have hf1p : 1 ≤ f1 := by rw [hf1e]; exact le_min hc11 (by norm_num)
  have hf2B : f2 ≤ 10^4 := by rw [hf2e]; exact min_le_right _ _
  have hf1' := (isFloor_pos (by omega)).mp hf1
  have hf2' := (isFloor_pos (by omega)).mp hf2
  refine ⟨r₁, r₂, e1, e2, ?_⟩
  by_contra h
  have : (r₁.val + 1) * f2 ≤ 10^4 * (10^4 - f2) := by nlinarith [hf2'.1]
  have : 10^4 * (10^4 - f1) < (r₁.val + 1) * f1 := by nlinarith [hf1'.2]
  nlinarith

theorem bonus_scale_spec (env : Env) (curve : positions.liquidation.curve.LiquidationCurve)
    (hf target : math.fp.Wad)
    (hm0 : 0 ≤ curve.hf_for_max_bonus.val) (hmt : curve.hf_for_max_bonus.val < target.val)
    (ht : target.val ≤ 10 * 10^18) (hf0 : 0 ≤ hf.val) (hft : hf.val ≤ target.val) :
    positions.liquidation.curve.LiquidationCurve.bonus_scale curve env hf target ⦃ s =>
      ∃ q, IsHalfUp ((target.val - hf.val) * 10^18) (target.val - curve.hf_for_max_bonus.val) q ∧
        s.val = min q (10^18) ⦄ := by
  unfold positions.liquidation.curve.LiquidationCurve.bonus_scale
  simp only [wad_le, bind_ok, show decide (target.val ≤ curve.hf_for_max_bonus.val) = false by simp; omega,
    Bool.false_eq_true, ↓reduceIte, math.fp.Wad.checked_sub, math.fp.Wad.div]
  step with checked_sub_nonneg_spec env target hf hf0 hft as ⟨w, hw⟩
  step with checked_sub_nonneg_spec env target curve.hf_for_max_bonus hm0 hmt.le as ⟨w1, hw1⟩
  obtain ⟨q, hq⟩ := IsHalfUp.exists ((target.val - hf.val) * 10^18)
    (target.val - curve.hf_for_max_bonus.val) (by omega)
  have hqle : q ≤ (target.val - hf.val) * 10^18 := IsHalfUp.le_of (by omega) hq (by nlinarith)
  step with mul_div_half_up_spec env w constants.production.shared.WAD w1
    (by omega) (by rw [WAD_val]; norm_num) (by omega)
    ⟨q, by rw [WAD_val, hw, hw1]; exact hq, by nlinarith⟩ as ⟨d, hd⟩
  rw [WAD_val, hw, hw1] at hd
  have hde : d.val = q := IsHalfUp.unique (by omega) hd hq
  rw [wad_min, WP.spec_ok]; refine ⟨q, hq, ?_⟩
  have hONE : (math.fp.Wad.ONE : Std.I128).val = 10^18 := by unfold math.fp.Wad.ONE; exact WAD_val
  split <;> rename_i hlt <;> [rw [hONE] at hlt ⊢; rw [hONE] at hlt] <;> rw [hde] at * <;> omega

theorem bonus_scale_range {n d q : Int} (hn : 0 ≤ n) (hd : 0 < d) (hq : IsHalfUp n d q) :
    0 ≤ min q (10^18) ∧ min q (10^18) ≤ 10^18 :=
  ⟨le_min (IsHalfUp.nonneg hd hn hq) (by norm_num), min_le_right _ _⟩

def LinearBonus (hf target hfmax base max factor b : Int) : Prop :=
  ∃ q s i j, IsHalfUp ((target - hf) * 10^18) (target - hfmax) q ∧ s = min q (10^18) ∧
    IsHalfUp ((max - base) * s) (10^18) i ∧ IsHalfUp (i * factor) (10^4) j ∧ b = base + j

theorem calculate_linear_bonus_spec (env : Env) (hf : math.fp.Wad) (base max : math.fp.Bps)
    (curve : positions.liquidation.curve.LiquidationCurve) (target : math.fp.Wad)
    (hm0 : 0 ≤ curve.hf_for_max_bonus.val) (hmt : curve.hf_for_max_bonus.val < target.val)
    (ht : target.val ≤ 10 * 10^18) (hfac0 : 0 ≤ curve.bonus_factor.val)
    (hfac : curve.bonus_factor.val ≤ 10^4) (hf0 : 0 ≤ hf.val)
    (hb0 : 0 ≤ base.val) (hbm : base.val ≤ max.val) :
    positions.liquidation.curve.calculate_linear_bonus_with_target env hf base max curve target
      ⦃ b => (target.val ≤ hf.val → b.val = base.val) ∧
        (hf.val < target.val → LinearBonus hf.val target.val curve.hf_for_max_bonus.val
          base.val max.val curve.bonus_factor.val b.val) ∧
        base.val ≤ b.val ∧ b.val ≤ max.val ⦄ := by
  unfold positions.liquidation.curve.calculate_linear_bonus_with_target
  rw [wad_ge]; simp only [bind_ok]
  by_cases hge : target.val ≤ hf.val
  · simp [decide_eq_true hge, WP.spec_ok]; simp_all
  · simp only [decide_eq_false hge, Bool.false_eq_true, ↓reduceIte]
    step with bonus_scale_spec env curve hf target hm0 hmt ht hf0 (by omega) as ⟨sc, q, hq, hsc⟩
    have hsr := bonus_scale_range (n := (target.val - hf.val) * 10^18) (by nlinarith) (by omega) hq
    rw [← hsc] at hsr
    unfold math.fp.Bps.checked_sub
    step with checked_sub_nonneg_spec env max base hb0 hbm as ⟨r, hr⟩
    obtain ⟨i, hi⟩ := IsHalfUp.exists (r.val * sc.val) (10^18) (by norm_num)
    have hir := IsHalfUp.le_of_ratio_le_one (by norm_num) (by omega) hsr.1 hsr.2 hi
    unfold math.fp.Bps.mul_wad
    step with mul_div_half_up_spec env r sc constants.production.shared.WAD (by omega) hsr.1
      (by rw [WAD_val]; norm_num)
      ⟨i, by rw [WAD_val]; exact hi, by have := SorobanLeanAeneas.ResultLemmas.i128_bounds r; omega⟩ as ⟨iv, hiv⟩
    rw [WAD_val] at hiv
    have hie : iv.val = i := IsHalfUp.unique (by norm_num) hiv hi
    obtain ⟨j, hj⟩ := IsHalfUp.exists (iv.val * curve.bonus_factor.val) (10^4) (by norm_num)
    have hjr := IsHalfUp.le_of_ratio_le_one (by norm_num) (by omega) hfac0 hfac hj
    unfold math.fp.Bps.mul
    step with mul_div_half_up_spec env iv curve.bonus_factor constants.production.shared.BPS
      (by omega) hfac0 (by rw [BPS_val]; norm_num)
      ⟨j, by rw [BPS_val]; exact hj, by have := SorobanLeanAeneas.ResultLemmas.i128_bounds iv; omega⟩ as ⟨jv, hjv⟩
    rw [BPS_val] at hjv
    have hje : jv.val = j := IsHalfUp.unique (by norm_num) hjv hj
    unfold math.fp.Bps.checked_add
    step with checked_add_raw_spec env base jv (by
      have := SorobanLeanAeneas.ResultLemmas.i128_bounds max; omega) as ⟨v, hv⟩
    exact ⟨fun h => absurd h hge,
      fun _ => ⟨q, sc.val, i, j, hq, hsc, by rwa [← hr], by rwa [← hie], by rw [hv, hje]⟩,
      by omega, by omega⟩

theorem calculate_linear_bonus_antitone (env : Env) (hf₁ hf₂ : math.fp.Wad)
    (base max : math.fp.Bps)
    (curve : positions.liquidation.curve.LiquidationCurve) (target : math.fp.Wad)
    (hm0 : 0 ≤ curve.hf_for_max_bonus.val) (hmt : curve.hf_for_max_bonus.val < target.val)
    (ht : target.val ≤ 10 * 10^18) (hfac0 : 0 ≤ curve.bonus_factor.val)
    (hfac : curve.bonus_factor.val ≤ 10^4) (hf0 : 0 ≤ hf₁.val) (h12 : hf₁.val ≤ hf₂.val)
    (hb0 : 0 ≤ base.val) (hbm : base.val ≤ max.val) :
    ∃ b₁ b₂,
      positions.liquidation.curve.calculate_linear_bonus_with_target env hf₁ base max curve target = ok b₁ ∧
      positions.liquidation.curve.calculate_linear_bonus_with_target env hf₂ base max curve target = ok b₂ ∧
      b₂.val ≤ b₁.val := by
  obtain ⟨b₁, e1, t1, l1, lo1, _⟩ := spec_imp_eq_ok
    (calculate_linear_bonus_spec env hf₁ base max curve target hm0 hmt ht hfac0 hfac hf0 hb0 hbm)
  obtain ⟨b₂, e2, t2, l2, _, _⟩ := spec_imp_eq_ok
    (calculate_linear_bonus_spec env hf₂ base max curve target hm0 hmt ht hfac0 hfac (by omega) hb0 hbm)
  refine ⟨b₁, b₂, e1, e2, ?_⟩
  by_cases c2 : target.val ≤ hf₂.val
  · rw [t2 c2]; exact lo1
  · obtain ⟨q1, s1, i1, j1, hq1, hs1, hi1, hj1, hb1⟩ := l1 (by omega)
    obtain ⟨q2, s2, i2, j2, hq2, hs2, hi2, hj2, hb2⟩ := l2 (by omega)
    have hq : q2 ≤ q1 := IsHalfUp.mono (by omega) (by nlinarith) hq2 hq1
    have hs : s2 ≤ s1 := by rw [hs1, hs2]; exact min_le_min_right _ hq
    have hi : i2 ≤ i1 := IsHalfUp.mono (by norm_num) (mul_le_mul_of_nonneg_left hs (by omega)) hi2 hi1
    have hj : j2 ≤ j1 := IsHalfUp.mono (by norm_num) (mul_le_mul_of_nonneg_right hi hfac0) hj2 hj1
    omega

theorem calculate_linear_bonus_max_below_floor (env : Env) (hf : math.fp.Wad)
    (base max : math.fp.Bps)
    (curve : positions.liquidation.curve.LiquidationCurve) (target : math.fp.Wad)
    (hm0 : 0 ≤ curve.hf_for_max_bonus.val) (hmt : curve.hf_for_max_bonus.val < target.val)
    (ht : target.val ≤ 10 * 10^18) (hfac : curve.bonus_factor.val = 10^4)
    (hf0 : 0 ≤ hf.val) (hfm : hf.val ≤ curve.hf_for_max_bonus.val)
    (hb0 : 0 ≤ base.val) (hbm : base.val ≤ max.val) :
    positions.liquidation.curve.calculate_linear_bonus_with_target env hf base max curve target
      ⦃ b => b.val = max.val ⦄ := by
  apply WP.spec_mono (calculate_linear_bonus_spec env hf base max curve target hm0 hmt ht
    (by omega) (by omega) hf0 hb0 hbm)
  rintro b ⟨-, hl, -, -⟩
  obtain ⟨q, s, i, j, hq, hs, hi, hj, hb⟩ := hl (by omega)
  have hsW : s = 10^18 := by
    rw [hs]; exact min_eq_right (IsHalfUp.ge_of (by omega) hq (by nlinarith))
  rw [hsW] at hi
  have hie : i = max.val - base.val := IsHalfUp.unique (by norm_num) hi (IsHalfUp.mul_self _ _ (by norm_num))
  rw [hie, hfac] at hj
  have hje : j = max.val - base.val := IsHalfUp.unique (by norm_num) hj (IsHalfUp.mul_self _ _ (by norm_num))
  omega

end ControllerAeneas.Proofs
