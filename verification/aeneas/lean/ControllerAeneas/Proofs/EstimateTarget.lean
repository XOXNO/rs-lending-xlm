import ControllerAeneas.Proofs.Estimate
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
set_option maxRecDepth 20000
namespace ControllerAeneas.Proofs
def HitsTarget (D Wc p T b r : Int) : Prop :=
  ∃ δ, IsHalfUp (p * (10^18 + b * 10^14)) (10^18) δ ∧ δ < T ∧
    2 * (T * (D - r)) - (T - δ) - 10^18 < 2 * (10^18 * Wc - δ * r) ∧
    2 * (10^18 * Wc - δ * r) ≤ 2 * (T * (D - r)) + (T - δ) + 10^18
def Exhausts (C b r : Int) : Prop :=
  C * 10^18 - (10^18 + b * 10^14) < r * (10^18 + b * 10^14) ∧
  2 * (r * (10^18 + b * 10^14)) ≤ 2 * (C * 10^18) + (10^18 + b * 10^14)
theorem exhausts_of_halfUp {C b r : Int} (h : IsHalfUp (C * 10^18) (10^18 + b * 10^14) r) : Exhausts C b r := by
  have := IsHalfUp.mul_le h; have := IsHalfUp.lt_mul h; constructor <;> linarith
theorem exhausts_of_floor {C b r : Int} (hb : 0 ≤ b)
    (h : IsFloor (C * 10^18) (10^18 + b * 10^14) r) : Exhausts C b r := by
  have h' := (isFloor_pos (by nlinarith : (0 : Int) < 10^18 + b * 10^14)).mp h
  exact ⟨by linarith [h'.2], by linarith [h'.1]⟩
theorem LiqAtTarget.target {C D Wc p T b r : Int} (h : LiqAtTarget C D Wc p T b r) :
    r = D ∨ Exhausts C b r ∨ HitsTarget D Wc p T b r := by
  obtain ⟨dmax, δ, τ, hdm, hδ, hτ, h1, h2⟩ := h
  have hx := exhausts_of_halfUp hdm
  by_cases c : T ≤ δ ∨ τ ≤ Wc
  · rw [h1 c]
    rcases le_total dmax D with hl | hl
    · exact Or.inr (Or.inl (by rwa [min_eq_left hl]))
    · exact Or.inl (min_eq_right hl)
  · obtain ⟨q, hq, hr⟩ := h2 (by omega) (by omega); rw [hr]
    rcases le_total (min q dmax) D with hl | hl
    · rw [min_eq_left hl]
      rcases le_total q dmax with hl2 | hl2
      · rw [min_eq_left hl2]; exact Or.inr (Or.inr ⟨δ, hδ, by omega,
          by nlinarith [IsHalfUp.lt_mul hq, IsHalfUp.lt_mul hτ],
          by nlinarith [IsHalfUp.mul_le hq, IsHalfUp.mul_le hτ]⟩)
      · rw [min_eq_right hl2]; exact Or.inr (Or.inl hx)
    · exact Or.inl (min_eq_right hl)
theorem rate_branch_dead {p b h T δ : Int} (hrate : (10^4 + b) * p ≤ h * 10^4) (hhT : h < T)
    (hδ : IsHalfUp (p * (10^18 + b * 10^14)) (10^18) δ) : δ < T := by
  have : δ ≤ h := IsHalfUp.le_of (by norm_num) hδ (by nlinarith); omega
theorem estimate_hits_curve_target (env : Env) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds) (curve : positions.liquidation.curve.LiquidationCurve)
    (hd : EstDomain snap bounds curve) :
    positions.liquidation.curve.estimate_liquidation_amount env snap bounds curve ⦃ res =>
      res.1.val = snap.total_debt.val ∨ Exhausts snap.total_collateral.val res.2.val res.1.val ∨
      HitsTarget snap.total_debt.val snap.weighted_collateral.val snap.proportion_seized.val
        curve.target_hf.val res.2.val res.1.val ⦄ := by
  refine WP.spec_mono (estimate_liquidation_amount_spec env snap bounds curve hd) ?_
  rintro ⟨r, b⟩ ⟨sb, -, -, -, hA, hB⟩; simp only at hA hB ⊢
  have dust : ∀ ideal : Int, LiqAtTarget snap.total_collateral.val snap.total_debt.val
      snap.weighted_collateral.val snap.proportion_seized.val curve.target_hf.val b.val ideal →
      DustAdj snap.total_debt.val ideal r.val →
      r.val = snap.total_debt.val ∨ Exhausts snap.total_collateral.val b.val r.val ∨
        HitsTarget snap.total_debt.val snap.weighted_collateral.val snap.proportion_seized.val
          curve.target_hf.val b.val r.val := fun ideal hlat hdust => by
    by_cases c : 0 < snap.total_debt.val - ideal ∧ snap.total_debt.val - ideal < 5 * 10^18
    · exact Or.inl (hdust.1 c)
    · rw [hdust.2 c]; exact LiqAtTarget.target hlat
  by_cases hc : snap.proportion_seized.val ≤ 0 ∨ 10^18 ≤ snap.hf.val
  · obtain ⟨hb, ideal, hlat, hdust⟩ := hA hc; exact dust ideal (by rwa [hb]) hdust
  · obtain ⟨cap, -, hC, hcb, hcs⟩ := hB (by omega)
    by_cases cCD : snap.total_collateral.val < snap.total_debt.val
    · obtain ⟨hb, f, hf, hr⟩ := hC cCD; rw [hr, hb]
      rcases le_total f snap.total_debt.val with hl | hl
      · exact Or.inr (Or.inl (by rw [min_eq_left hl]; exact exhausts_of_floor hd.base0 hf))
      · exact Or.inl (min_eq_right hl)
    · by_cases ccap : cap < bounds.base.val
      · exact Or.inl (hcb (by omega) ccap).1
      · obtain ⟨-, ideal, hlat, hdust⟩ := hcs (by omega) (by omega); exact dust ideal hlat hdust
theorem estimate_full_close_of_low_cap (env : Env) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds) (curve : positions.liquidation.curve.LiquidationCurve)
    (hd : EstDomain snap bounds curve) (hp : 0 < snap.proportion_seized.val) (hhf : snap.hf.val < 10^18)
    (hCD : snap.total_debt.val ≤ snap.total_collateral.val)
    (hlow : snap.hf.val * 10^4 < (10^4 + bounds.base.val) * snap.proportion_seized.val) :
    positions.liquidation.curve.estimate_liquidation_amount env snap bounds curve ⦃ res =>
      res.1.val = snap.total_debt.val ∧ ∃ cap, IsFloor (snap.hf.val * 10^4) snap.proportion_seized.val (cap + 10^4) ∧
        res.2.val = max cap 0 ⦄ := by
  refine WP.spec_mono (estimate_liquidation_amount_spec env snap bounds curve hd) ?_
  rintro ⟨r, b⟩ ⟨_, -, -, -, -, hB⟩; simp only at hB ⊢
  obtain ⟨cap, hfl, -, hcb, -⟩ := hB ⟨hp, hhf⟩
  have ⟨hc1, _⟩ := max_hf_cap_bounds hp hfl
  have hcap : cap < bounds.base.val := by
    by_contra hn; linarith [mul_le_mul_of_nonneg_right (show 10^4 + bounds.base.val ≤ 10^4 + cap by omega) hd.p0]
  obtain ⟨hr, hb⟩ := hcb hCD hcap; exact ⟨hr, cap, hfl, hb⟩
theorem certora_estimate_rules (env : Env) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds) (curve : positions.liquidation.curve.LiquidationCurve)
    (hm0 : 0 ≤ curve.hf_for_max_bonus.val) (hmt : curve.hf_for_max_bonus.val < curve.target_hf.val)
    (tW : 10^18 < curve.target_hf.val) (tmax : curve.target_hf.val ≤ 10 * 10^18)
    (fac0 : 0 ≤ curve.bonus_factor.val) (fac : curve.bonus_factor.val ≤ 10^4)
    (hD : 0 < snap.total_debt.val) (hDmax : snap.total_debt.val ≤ 10^36) (hWc : 0 < snap.weighted_collateral.val)
    (hC : snap.total_collateral.val = snap.total_debt.val)
    (hp : IsHalfUp (snap.weighted_collateral.val * 10^18) snap.total_debt.val snap.proportion_seized.val)
    (hhf : IsFloor (snap.weighted_collateral.val * 10^18) snap.total_debt.val snap.hf.val)
    (hhf0 : 0 < snap.hf.val) (hhf1 : snap.hf.val < 10^18)
    (hb0 : 0 < bounds.base.val) (hbm : bounds.base.val ≤ bounds.max.val) (hmB : bounds.max.val ≤ 10^4) :
    positions.liquidation.curve.estimate_liquidation_amount env snap bounds curve ⦃ res =>
      res.1.val = snap.total_debt.val ∧ res.2.val = 0 ⦄ := by
  have hf' := (isFloor_pos hD).mp hhf
  have hfp : snap.hf.val ≤ snap.proportion_seized.val := by
    by_contra hn
    nlinarith [hf'.1, IsHalfUp.lt_mul hp, IsHalfUp.mul_le hp,
      mul_le_mul_of_nonneg_right (show snap.proportion_seized.val + 1 ≤ snap.hf.val by omega) hD.le]
  have hp0 : 0 < snap.proportion_seized.val := by omega
  have hd : EstDomain snap bounds curve :=
    { hm0, hmt, tW, tmax, fac0, fac, base0 := hb0.le, basemax := hbm, maxB := by omega,
      maxp := fun _ => by omega, hf0 := hhf0.le, p0 := hp0.le, C0 := by omega,
      Wc0 := hWc.le, D0 := hD.le, Dmax := hDmax, cons := hf'.1 }
  refine WP.spec_mono (estimate_full_close_of_low_cap env snap bounds curve hd hp0 hhf1 (by omega) (by nlinarith)) ?_
  rintro res ⟨hr, cap, hfl, hb⟩
  have hcap : cap ≤ 0 := by
    by_contra hn
    nlinarith [(max_hf_cap_bounds hp0 hfl).1,
      mul_le_mul_of_nonneg_right (show (10^4 + 1 : Int) ≤ 10^4 + cap by omega) hp0.le]
  exact ⟨hr, by rw [hb, max_eq_right hcap]⟩
end ControllerAeneas.Proofs
