import ControllerAeneas.Proofs.EstimateBasic
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
open SorobanLeanAeneas.ResultLemmas (i128_bounds)
set_option maxRecDepth 20000
namespace ControllerAeneas.Proofs
structure EstDomain (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) : Prop where
  hm0 : 0 ≤ curve.hf_for_max_bonus.val
  hmt : curve.hf_for_max_bonus.val < curve.target_hf.val
  tW : 10^18 < curve.target_hf.val
  tmax : curve.target_hf.val ≤ 10 * 10^18
  fac0 : 0 ≤ curve.bonus_factor.val
  fac : curve.bonus_factor.val ≤ 10^4
  base0 : 0 ≤ bounds.base.val
  basemax : bounds.base.val ≤ bounds.max.val
  maxB : bounds.max.val ≤ 10^4 * (10^4 - 1)
  maxp : 10^18 ≤ snap.hf.val → (10^4 + bounds.max.val) * snap.proportion_seized.val ≤ 10^4 * 10^18
  hf0 : 0 ≤ snap.hf.val
  p0 : 0 ≤ snap.proportion_seized.val
  C0 : 0 ≤ snap.total_collateral.val
  Wc0 : 0 ≤ snap.weighted_collateral.val
  D0 : 0 ≤ snap.total_debt.val
  Dmax : snap.total_debt.val ≤ 10^36
  cons : snap.hf.val * snap.total_debt.val ≤ snap.weighted_collateral.val * 10^18
def DustAdj (D ideal r : Int) : Prop :=
  ((0 < D - ideal ∧ D - ideal < 5 * 10^18) → r = D) ∧
  (¬ (0 < D - ideal ∧ D - ideal < 5 * 10^18) → r = ideal)
def EstimateSpec (C D Wc p hf T base sb r b : Int) : Prop :=
  ((p ≤ 0 ∨ 10^18 ≤ hf) → b = sb ∧ ∃ ideal, LiqAtTarget C D Wc p T sb ideal ∧ DustAdj D ideal r) ∧
  ((0 < p ∧ hf < 10^18) → ∃ cap, IsFloor (hf * 10^4) p (cap + 10^4) ∧
    (C < D → b = base ∧ ∃ f, IsFloor (C * 10^18) (10^18 + base * 10^14) f ∧ r = min f D) ∧
    (D ≤ C → cap < base → r = D ∧ b = max cap 0) ∧
    (D ≤ C → base ≤ cap → b = min sb cap ∧ ∃ ideal, LiqAtTarget C D Wc p T b ideal ∧ DustAdj D ideal r))
@[simp] theorem est_bps_min (a b : math.fp.Bps) : core.cmp.Ord.min.trait_default math.fp.Bps.Insts.CoreCmpOrd a b =
      ok (if b.val < a.val then b else a) := by
  simp only [core.cmp.Ord.min.trait_default, core.cmp.Ord.min.default, core.cmp.Ord.min_body,
    core.cmp.PartialOrd.lt.default, core.cmp.PartialOrd.lt_body,
    math.fp.Bps.Insts.CoreCmpPartialOrdBps.partial_cmp, math.fp.Bps.Insts.CoreCmpOrd.cmp,
    core.cmp.impls.OrdI128.cmp, bind_ok]
  by_cases h : b.val < a.val
  · simp [compare_lt_iff_lt.mpr h]; intro h'; omega
  · simp [compare_lt_iff_lt, h]
theorem dust_tail_spec (env : Env) (D ideal : math.fp.Wad) (b : math.fp.Bps)
    (h0 : 0 ≤ ideal.val) (hD : ideal.val ≤ D.val) :
    (do let remaining_debt ← math.fp.Wad.checked_sub D env ideal
        let c ← core.cmp.PartialOrd.gt.trait_default math.fp.Wad.Insts.CoreCmpPartialOrdWad
          remaining_debt math.fp.Wad.ZERO
        if c then
          let i ← constants.controller.BAD_DEBT_USD_THRESHOLD
          let w ← math.fp.Wad.from (core.convert.IntoFrom (core.convert.FromSame Std.I128)) i
          let c1 ← core.cmp.PartialOrd.lt.trait_default math.fp.Wad.Insts.CoreCmpPartialOrdWad
            remaining_debt w
          if c1 then ok (D, b) else ok (ideal, b)
        else ok (ideal, b)) ⦃ res => res.2 = b ∧ DustAdj D.val ideal.val res.1.val ⦄ := by
  unfold math.fp.Wad.checked_sub
  step with checked_sub_nonneg_spec env D ideal h0 hD as ⟨rem, hrem⟩
  simp only [wad_gt, est_WAD_ZERO_val, bind_ok]
  by_cases c : 0 < rem.val
  · simp only [c, decide_true, ↓reduceIte]
    step with BAD_DEBT_USD_THRESHOLD_spec as ⟨t, ht⟩
    simp only [wad_from_same, wad_lt, bind_ok, ht]
    by_cases c1 : rem.val < 5 * 10^18
    · simp only [c1, decide_true, ↓reduceIte, WP.spec_ok]; exact ⟨trivial, fun _ => rfl, fun h => by omega⟩
    · simp only [c1, decide_false, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]; exact ⟨trivial, fun h => by omega, fun _ => rfl⟩
  · simp only [c, decide_false, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]; exact ⟨trivial, fun h => by omega, fun _ => rfl⟩
theorem estimate_liquidation_amount_spec (env : Env) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds) (curve : positions.liquidation.curve.LiquidationCurve)
    (hd : EstDomain snap bounds curve) :
    positions.liquidation.curve.estimate_liquidation_amount env snap bounds curve ⦃ res => ∃ sb : math.fp.Bps,
        positions.liquidation.curve.calculate_linear_bonus_with_target env snap.hf bounds.base
          bounds.max curve curve.target_hf = ok sb ∧ bounds.base.val ≤ sb.val ∧ sb.val ≤ bounds.max.val ∧
        EstimateSpec snap.total_collateral.val snap.total_debt.val snap.weighted_collateral.val
          snap.proportion_seized.val snap.hf.val curve.target_hf.val bounds.base.val sb.val
          res.1.val res.2.val ⦄ := by
  obtain ⟨hm0, hmt, tW, tmax, fac0, fac, base0, basemax, maxB, maxp, hf0, p0, C0, Wc0, D0, Dmax, cons⟩ := hd
  unfold positions.liquidation.curve.estimate_liquidation_amount
  obtain ⟨sb, hsbeq, -, -, sblo, sbhi⟩ := spec_imp_eq_ok (calculate_linear_bonus_spec env snap.hf
    bounds.base bounds.max curve curve.target_hf hm0 hmt tmax fac0 fac hf0 base0 basemax)
  rw [hsbeq, bind_ok]
  step with max_hf_preserving_bonus_bps_spec env snap hf0 as ⟨o, hnone, hsome⟩
  cases o with
  | none =>
    have hc : snap.proportion_seized.val ≤ 0 ∨ 10^18 ≤ snap.hf.val := by
      by_contra hn; obtain ⟨q, -, ⟨-, hbad⟩ | ⟨-, _, hbad, -⟩⟩ := hsome (by omega) (by omega) <;> cases hbad
    have ⟨h, hh0, hhT, hrate, hcons⟩ : ∃ h, 0 ≤ h ∧ h < curve.target_hf.val ∧
        (10^4 + sb.val) * snap.proportion_seized.val ≤ h * 10^4 ∧
        h * snap.total_debt.val ≤ snap.weighted_collateral.val * 10^18 := by
      rcases hc with hc | hc
      · exact ⟨0, le_refl _, by omega, by rw [show snap.proportion_seized.val = 0 by omega]; simp, by nlinarith⟩
      · exact ⟨10^18, by norm_num, tW,
          by linarith [maxp hc, mul_le_mul_of_nonneg_right (show 10^4 + sb.val ≤ 10^4 + bounds.max.val by omega) p0],
          by linarith [mul_le_mul_of_nonneg_right hc D0]⟩
    simp only
    step with liquidation_at_target_spec env snap sb curve.target_hf h (by omega) (by omega)
      C0 D0 Dmax Wc0 p0 (by omega) tmax hh0 hhT hrate hcons as ⟨ideal, hlat, hi0, hiD, _⟩
    refine WP.spec_mono (dust_tail_spec env snap.total_debt ideal sb hi0 hiD) ?_
    rintro ⟨r, b⟩ ⟨hb, hdust⟩; simp only at hb hdust
    exact ⟨sblo, sbhi, fun _ => ⟨by rw [hb], ideal.val, hlat, hdust⟩, fun _ => by rcases hc with hc | hc <;> omega⟩
  | some hpbc =>
    have hc : 0 < snap.proportion_seized.val ∧ snap.hf.val < 10^18 := by
      by_contra hn; cases hnone (by omega)
    obtain ⟨q, hfl, hcap⟩ := hsome hc.1 hc.2
    let capZ := q - 10^4
    have hflZ : IsFloor (snap.hf.val * 10^4) snap.proportion_seized.val (capZ + 10^4) := by
      convert hfl using 1; dsimp [capZ]; omega
    have ⟨hcb1, _⟩ := max_hf_cap_bounds hc.1 hflZ
    rw [wad_lt]; simp only [bind_ok]
    by_cases cCD : snap.total_collateral.val < snap.total_debt.val
    · simp only [cCD, decide_true, ↓reduceIte]
      step with bps_to_wad_spec env bounds.base base0 (by omega) as ⟨w, hw⟩
      unfold math.fp.Wad.checked_add
      step with checked_add_raw_spec env math.fp.Wad.ONE w
        (by rw [est_WAD_ONE_val, hw]; constructor <;> nlinarith) as ⟨opb, hopb⟩
      rw [est_WAD_ONE_val, hw] at hopb
      obtain ⟨f, hf⟩ := isFloor_exists (snap.total_collateral.val * 10^18) opb.val (by omega)
      have hfC : f ≤ snap.total_collateral.val := IsFloor.le_of (by omega) hf (by nlinarith)
      have hf0 : 0 ≤ f := IsFloor.nonneg_of (by omega) hf (by nlinarith)
      have hCb := i128_bounds snap.total_collateral
      unfold math.fp.Wad.div_floor
      step with mul_div_floor_spec env snap.total_collateral constants.production.shared.WAD opb
        (by omega) ⟨f, by rwa [WAD_val], by omega, by omega⟩ as ⟨bk, hbk⟩
      rw [WAD_val] at hbk
      have hbke : bk.val = f := IsFloor.unique (by omega) hbk hf
      simp only [wad_min, bind_ok, WP.spec_ok]
      exact ⟨sblo, sbhi, fun _ => by omega, fun _ => ⟨capZ, hflZ,
        fun _ => ⟨rfl, f, by rwa [← hopb], by rw [est_wad_min_val, hbke]⟩,
        fun _ => by omega, fun _ => by omega⟩⟩
    · simp only [cCD, decide_false, Bool.false_eq_true, ↓reduceIte]
      cases hpbc with
      | BelowZero =>
        obtain ⟨hq, -⟩ := hcap.resolve_right fun ⟨_, _, hbad, _⟩ => by cases hbad
        simp only [WP.spec_ok]
        exact ⟨sblo, sbhi, fun _ => by omega, fun _ => ⟨capZ, hflZ, fun h' => absurd h' cCD,
          fun _ _ => ⟨rfl, by rw [max_eq_right (by dsimp [capZ]; omega)]; norm_num [math.fp.Bps.ZERO]⟩,
          fun _ _ => by dsimp [capZ]; omega⟩⟩
      | NonNegative cap =>
        obtain ⟨hq, _, heq, hv⟩ := hcap.resolve_left fun ⟨_, hbad⟩ => by cases hbad
        cases heq
        have hq0 : 0 ≤ capZ := by dsimp [capZ]; omega
        have hcapv : cap.val = capZ := hv
        by_cases ccap : cap.val < bounds.base.val
        · simp only [bps_lt, bind_ok, ccap, decide_true, ↓reduceIte, WP.spec_ok]
          exact ⟨sblo, sbhi, fun _ => by omega, fun _ => ⟨capZ, hflZ, fun h' => absurd h' cCD,
            fun _ _ => ⟨rfl, by rw [hcapv, max_eq_left hq0]⟩, fun _ _ => by omega⟩⟩
        · simp only [bps_lt, bind_ok, ccap, decide_false, Bool.false_eq_true, ↓reduceIte, est_bps_min]
          let bn := if cap.val < sb.val then cap else sb
          have hbnv : bn.val = min sb.val capZ := by dsimp [bn]; split <;> omega
          have hrate : (10^4 + bn.val) * snap.proportion_seized.val ≤ snap.hf.val * 10^4 := by
            linarith [mul_le_mul_of_nonneg_right (show 10^4 + bn.val ≤ 10^4 + capZ by omega) p0]
          step with liquidation_at_target_spec env snap bn curve.target_hf snap.hf.val
            (by omega) (by omega) C0 D0 Dmax Wc0 p0 (by omega) tmax hf0 (by omega) hrate cons
            as ⟨ideal, hlat, hi0, hiD, _⟩
          refine WP.spec_mono (dust_tail_spec env snap.total_debt ideal bn hi0 hiD) ?_
          rintro ⟨r, b⟩ ⟨hb, hdust⟩; simp only at hb hdust
          exact ⟨sblo, sbhi, fun _ => by omega, fun _ => ⟨capZ, hflZ, fun h' => absurd h' cCD,
            fun _ _ => by omega, fun _ _ => ⟨by rw [hb, hbnv], ideal.val, by rwa [hb], hdust⟩⟩⟩
theorem LiqAtTarget.bounds {C D Wc p T b r : Int} (hC : 0 ≤ C) (hD : 0 ≤ D) (hb : 0 ≤ b)
    (h : LiqAtTarget C D Wc p T b r) : 0 ≤ r ∧ r ≤ D := by
  obtain ⟨dmax, δ, τ, hdm, -, -, h1, h2⟩ := h
  have hdm0 : 0 ≤ dmax := IsHalfUp.nonneg (by nlinarith) (by nlinarith) hdm
  by_cases c : T ≤ δ ∨ τ ≤ Wc
  · rw [h1 c]; exact ⟨le_min hdm0 hD, min_le_right _ _⟩
  · obtain ⟨q, hq, hr⟩ := h2 (by omega) (by omega)
    rw [hr]; exact ⟨le_min (le_min (IsHalfUp.nonneg (by omega) (Int.mul_nonneg (by omega) (by norm_num)) hq) hdm0) hD, min_le_right _ _⟩
theorem DustAdj.no_dust {D ideal r : Int} (h0 : 0 ≤ ideal) (hD : ideal ≤ D)
    (h : DustAdj D ideal r) : 0 ≤ r ∧ r ≤ D ∧ (r = D ∨ r + 5 * 10^18 ≤ D) := by
  by_cases c : 0 < D - ideal ∧ D - ideal < 5 * 10^18
  · rw [h.1 c]; omega
  · rw [h.2 c]; omega
theorem estimate_liquidation_amount_contract (env : Env) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds) (curve : positions.liquidation.curve.LiquidationCurve)
    (hd : EstDomain snap bounds curve) :
    positions.liquidation.curve.estimate_liquidation_amount env snap bounds curve ⦃ res =>
      0 ≤ res.1.val ∧ res.1.val ≤ snap.total_debt.val ∧ 0 ≤ res.2.val ∧ res.2.val ≤ bounds.max.val ∧
      (¬ (0 < snap.proportion_seized.val ∧ snap.hf.val < 10^18 ∧ snap.total_collateral.val < snap.total_debt.val) →
        res.1.val = snap.total_debt.val ∨ res.1.val + 5 * 10^18 ≤ snap.total_debt.val) ∧
      ((0 < snap.proportion_seized.val ∧ snap.hf.val < 10^18 ∧ snap.total_debt.val ≤ snap.total_collateral.val) →
        (10^4 + res.2.val) * snap.proportion_seized.val ≤ snap.hf.val * 10^4 ∨
        (res.1.val = snap.total_debt.val ∧ res.2.val = 0)) ⦄ := by
  refine WP.spec_mono (estimate_liquidation_amount_spec env snap bounds curve hd) ?_
  rintro ⟨r, b⟩ ⟨sb, -, sblo, sbhi, hA, hB⟩; simp only at hA hB ⊢
  have C0 := hd.C0; have D0 := hd.D0; have b0 := hd.base0; have bm := hd.basemax; have hp := hd.p0
  by_cases hc : snap.proportion_seized.val ≤ 0 ∨ 10^18 ≤ snap.hf.val
  · obtain ⟨hb, ideal, hlat, hdust⟩ := hA hc
    have ⟨i0, iD⟩ := LiqAtTarget.bounds C0 D0 (by omega) hlat
    have ⟨r0, rD, rd⟩ := DustAdj.no_dust i0 iD hdust
    exact ⟨r0, rD, by omega, by omega, fun _ => rd, fun _ => by omega⟩
  · obtain ⟨cap, hfl, hC, hcb, hcs⟩ := hB (by omega)
    have ⟨hcb1, _⟩ := max_hf_cap_bounds (by omega) hfl
    by_cases cCD : snap.total_collateral.val < snap.total_debt.val
    · obtain ⟨hb, f, hf, hr⟩ := hC cCD
      rw [hr, hb]
      exact ⟨le_min (IsFloor.nonneg_of (by omega) hf (by nlinarith)) D0, min_le_right _ _,
        b0, bm, fun h => absurd ⟨by omega, by omega, cCD⟩ h, fun _ => by omega⟩
    · by_cases ccap : cap < bounds.base.val
      · obtain ⟨hr, hb⟩ := hcb (by omega) ccap; rw [hr, hb]
        refine ⟨D0, le_refl _, le_max_right _ _, by omega, fun _ => Or.inl rfl, fun _ => ?_⟩
        by_cases c0 : 0 ≤ cap
        · exact Or.inl (by rwa [max_eq_left c0])
        · exact Or.inr ⟨rfl, max_eq_right (by omega)⟩
      · obtain ⟨hb, ideal, hlat, hdust⟩ := hcs (by omega) (by omega)
        have hb0 : 0 ≤ b.val := by rw [hb]; exact le_min (by omega) (by omega)
        have ⟨i0, iD⟩ := LiqAtTarget.bounds C0 D0 hb0 hlat
        have ⟨r0, rD, rd⟩ := DustAdj.no_dust i0 iD hdust
        exact ⟨r0, rD, hb0, by rw [hb]; exact le_trans (min_le_left _ _) sbhi, fun _ => rd, fun _ => Or.inl <|
          by linarith [mul_le_mul_of_nonneg_right (show 10^4 + b.val ≤ 10^4 + cap by rw [hb]; have := min_le_right sb.val cap; omega) hp]⟩
theorem hf_preserved_of_rate (Wc D p hf b r : Int) (hr : 0 ≤ r) (hp : 0 ≤ p) (hb : 0 ≤ 10^4 + b) (hD : 0 ≤ D)
    (hrate : (10^4 + b) * p ≤ hf * 10^4) (hcons : hf * D ≤ Wc * 10^18) :
    10^4 * 10^18 * Wc * (D - r) ≤ (10^4 * 10^18 * Wc - p * (10^4 + b) * r) * D := by
  let _ := hp; let _ := hb
  have h2 : p * (10^4 + b) * D ≤ 10^4 * 10^18 * Wc := by nlinarith [mul_le_mul_of_nonneg_right hrate hD]
  nlinarith [mul_le_mul_of_nonneg_right h2 hr]
end ControllerAeneas.Proofs
