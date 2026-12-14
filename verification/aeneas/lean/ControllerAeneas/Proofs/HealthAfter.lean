import ControllerAeneas.Proofs.HealthAfterCombine
import ControllerAeneas.Proofs.SeizeBonus
import ControllerAeneas.Proofs.EstimateTarget

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 4000000

namespace ControllerAeneas.Proofs

theorem ha_forall2_lsum {α β : Type} {R : α → β → Prop} (f : α → Int) (g : β → Int)
    (h : ∀ a b, R a b → g b = f a) :
    ∀ {m : List α} {l : List β}, List.Forall₂ R m l → lsum g l = lsum f m := by
  intro m l hf; induction hf with
  | nil => rfl
  | @cons a b m l hab _ ih => rw [lsum_cons, lsum_cons, ih, h a b hab]

theorem ha_forall2_lsum_le {α β : Type} {R : α → β → Prop} (f : α → Int) (g : β → Int)
    (h : ∀ a b, R a b → f a ≤ g b) :
    ∀ {m : List α} {l : List β}, List.Forall₂ R m l → lsum f m ≤ lsum g l := by
  intro m l hf; induction hf with
  | nil => exact le_refl _
  | @cons a b m l hab _ ih => rw [lsum_cons, lsum_cons]; linarith [h a b hab]

theorem ha_lsum_sub {α : Type} (f g : α → Int) (l : List α) :
    lsum (fun e => f e - g e) l = lsum f l - lsum g l := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [lsum_cons, ih]; ring

theorem ha_lsum_add {α : Type} (f g : α → Int) (l : List α) :
    lsum (fun e => f e + g e) l = lsum f l + lsum g l := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [lsum_cons, ih]; ring

theorem ha_lsum_le_add {α : Type} (f g : α → Int) (c : Int) :
    ∀ l : List α, (∀ e ∈ l, f e ≤ g e + c) → lsum f l ≤ lsum g l + l.length * c := by
  intro l; induction l with
  | nil => intro _; simp
  | cons x l ih =>
    intro h; simp only [lsum_cons, List.length_cons]; push_cast
    linarith [h x (by simp), ih fun e he => h e (by simp [he])]

theorem ha_forall2_sum_le {α β : Type} {R : α → β → Prop} (f g : α → Int) (h : β → Int)
    (hR : ∀ a b, R a b → f a ≤ g a - h b) :
    ∀ {m : List α} {l : List β}, List.Forall₂ R m l → lsum f m ≤ lsum g m - lsum h l := by
  intro m l hf; induction hf with
  | nil => simp
  | @cons a b m l hab _ ih => simp only [lsum_cons]; linarith [hR a b hab]

theorem ha_forall2_sum_le_mem {α β : Type} {R : α → β → Prop} (f g : α → Int) (h : β → Int) :
    ∀ {m : List α} {l : List β}, List.Forall₂ R m l →
      (∀ a ∈ m, ∀ b, R a b → f a ≤ g a - h b) → lsum f m ≤ lsum g m - lsum h l := by
  intro m l hf; induction hf with
  | nil => intro _; simp
  | @cons a b m l hab _ ih =>
    intro hR; simp only [lsum_cons]
    linarith [hR a (by simp) b hab, ih fun x hx y hy => hR x (by simp [hx]) y hy]

noncomputable def haSigma (G : types.HubAssetKey × types.AccountPositionRaw → SzLeg)
    (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  if (G e).Emit then (G e).Seized else 0

def SupplyAfter (G : types.HubAssetKey × types.AccountPositionRaw → SzLeg)
    (e e' : types.HubAssetKey × types.AccountPositionRaw) : Prop :=
  e'.1 = e.1 ∧ e'.2.scaled_amount.val = e.2.scaled_amount.val - haSigma G e ∧
  e'.2.liquidation_threshold = e.2.liquidation_threshold

noncomputable def DebtAfter (ctx : context.Context) (aOf uOf : types.HubAssetKey → Int)
    (e e' : types.HubAssetKey × types.DebtPositionRaw) : Prop :=
  e'.1 = e.1 ∧ DebtStep e.2.scaled_amount.val (borrowIndexOf ctx e.1) (priceOf ctx e.1.asset)
    (decOf ctx e.1.asset) (aOf e.1) (uOf e.1) e'.2.scaled_amount.val

def haLT (e : types.HubAssetKey × types.AccountPositionRaw) : Int := e.2.liquidation_threshold.val

private theorem health_after_common_bounds (env : Env) (ctx : context.Context)
    (sup sup' : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.AccountPositionRaw)
    (debt debt' : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.DebtPositionRaw)
    (rep : positions.liquidation.math.NormalizedRepaymentPlan)
    (aOf uOf : types.HubAssetKey → Int)
    (hs : ∀ e ∈ sup, RawSupplyOK ctx e) (hb : ∀ e ∈ debt, RawDebtOK ctx e)
    (hsfit : lsum (rCeil ctx) sup < 2^127) (hbfit : lsum (rDebt .Ceil ctx) debt < 2^127)
    (hs' : ∀ e ∈ sup', RawSupplyOK ctx e) (hb' : ∀ e ∈ debt', RawDebtOK ctx e)
    (hsfit' : lsum (rCeil ctx) sup' < 2^127) (hbfit' : lsum (rDebt .Ceil ctx) debt' < 2^127)
    (hr0 : 0 ≤ rep.repay_usd.val) (hb0 : 0 ≤ rep.bonus.val) (hsa : rep.seize_all = false)
    (hlegs : ∀ e ∈ sup, SzLegOK (planLeg ctx (lsum (rHU ctx) sup) rep e))
    (hsup : List.Forall₂ (SupplyAfter (planLeg ctx (lsum (rHU ctx) sup) rep)) sup sup')
    (hdebt : List.Forall₂ (DebtAfter ctx aOf uOf) debt debt')
    (hrep : rep.repay_usd.val = lsum (fun e => uOf e.1) debt)
    (hdl : ∀ e ∈ debt, 0 < borrowIndexOf ctx e.1 ∧ borrowIndexOf ctx e.1 ≤ 10^36 ∧ decOf ctx e.1.asset ≤ 18)
    (hC : 0 < lsum (rHU ctx) sup) :
    ∃ pre post : risk.totals.AccountRiskTotals,
      risk.totals.calculate_account_risk_totals env ctx sup debt = ok (pre, ctx) ∧
      risk.totals.calculate_account_risk_totals env ctx sup' debt' = ok (post, ctx) ∧
      let G := planLeg ctx (lsum (rHU ctx) sup) rep
      let C := lsum (rHU ctx) sup
      let Wc := lsum (rLt ctx) sup
      let D := lsum (rDebt .Ceil ctx) debt
      let B := szBudget rep.repay_usd.val rep.bonus.val
      let opb := szOpb rep.bonus.val
      let prop := huD (Wc * 10^18) C
      let X := lsum (fun e => haLT e * (haSigma G e * supplyIndexOf ctx e.1 * priceOf ctx e.1.asset)) sup
      let Y := lsum (fun e => haLT e * (G e).L) sup
      let Z := lsum (fun e => haLT e * rHU ctx e) sup
      let Ec := lsum (fun e => haLT e * (10^54 + 2 * 10^36 * priceOf ctx e.1.asset)) sup
      let Es := lsum (fun e => haLT e * (G e).Slack) sup
      let Ev := lsum (fun e => haLT e * (2 * 10^54 + 4 * 10^36 * priceOf ctx e.1.asset)) sup
      let Ed := lsum (fun e => 3 * 10^54 + 6 * 10^36 * priceOf ctx e.1.asset) debt
      let SLT := lsum haLT sup
      pre.total_collateral.val = C ∧ pre.weighted_collateral.val = Wc ∧ pre.total_debt.val = D ∧
      post.weighted_collateral.val = lsum (rLt ctx) sup' ∧
      post.total_debt.val = lsum (rDebt .Ceil ctx) debt' ∧
      0 ≤ B ∧ 0 ≤ opb ∧ 0 ≤ Wc ∧ Wc ≤ C ∧
      10^4 * 10^54 * (Wc - lsum (rLt ctx) sup') ≤ X + Ec + sup.length * 10^4 * 10^54 ∧
      2 * X ≤ 2 * 10^54 * Y + Es ∧
      4 * 10^18 * C * Y ≤ 4 * B * 10^18 * Z + 2 * C * (B + 10^18) * SLT ∧
      10^54 * Z ≤ 10^54 * 10^4 * (Wc + sup.length) + Ev ∧
      2 * 10^18 * B ≤ 2 * rep.repay_usd.val * opb + 10^18 ∧
      2 * Wc * 10^18 ≤ C * (2 * prop + 1) ∧
      2 * 10^54 * rep.repay_usd.val - Ed ≤ 2 * 10^54 * (D - lsum (rDebt .Ceil ctx) debt') := by
  obtain ⟨⟨pre, c⟩, hpre, hpc, hC1, -, hW1, hD1, -⟩ :=
    spec_imp_eq_ok (calculate_account_risk_totals_spec env ctx sup debt hs hb hsfit hbfit)
  obtain ⟨pre2, hpre2, -, -, -, hWC, -, -, -⟩ :=
    spec_imp_eq_ok (calculate_account_risk_totals_conservative env ctx sup debt hs hb hsfit hbfit)
  obtain ⟨⟨post, c'⟩, hpost, hqc, -, -, hW2, hD2, -⟩ :=
    spec_imp_eq_ok (calculate_account_risk_totals_spec env ctx sup' debt' hs' hb' hsfit' hbfit')
  simp only at hpc hqc; subst c c'
  rw [hpre] at hpre2; obtain rfl : pre2 = (pre, ctx) := by simpa using hpre2.symm
  refine ⟨pre, post, hpre, hpost, ?_⟩
  set G := planLeg ctx (lsum (rHU ctx) sup) rep
  set C := lsum (rHU ctx) sup
  set Wc := lsum (rLt ctx) sup
  set D := lsum (rDebt .Ceil ctx) debt
  set B := szBudget rep.repay_usd.val rep.bonus.val
  set opb := szOpb rep.bonus.val
  set prop := huD (Wc * 10^18) C
  set X := lsum (fun e => haLT e * (haSigma G e * supplyIndexOf ctx e.1 * priceOf ctx e.1.asset)) sup
  set Ec := lsum (fun e => haLT e * (10^54 + 2 * 10^36 * priceOf ctx e.1.asset)) sup
  have hWc' : lsum (rLt ctx) sup' =
      lsum (fun e => fv (e.2.scaled_amount.val - haSigma G e) (supplyIndexOf ctx e.1)
        (priceOf ctx e.1.asset) * haLT e / 10^4) sup :=
    ha_forall2_lsum _ _ (by rintro e e' ⟨h1, h2, h3⟩; simp only [rLt, rFloor, rLT, haLT, h1, h2, h3]) hsup
  have h1 : 10^4 * 10^54 * (Wc - lsum (rLt ctx) sup') ≤ X + Ec + sup.length * 10^4 * 10^54 := by
    rw [hWc', ← ha_lsum_sub, ← sz_lsum_mul_left]
    have hl := ha_lsum_le_add
      (fun e => 10^4 * 10^54 * (rLt ctx e - fv (e.2.scaled_amount.val - haSigma G e)
        (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset) * haLT e / 10^4))
      (fun e => haLT e * (haSigma G e * supplyIndexOf ctx e.1 * priceOf ctx e.1.asset) +
        haLT e * (10^54 + 2 * 10^36 * priceOf ctx e.1.asset))
      (10^4 * 10^54) sup fun e he => by
        obtain ⟨-, ⟨hs0, hi0, hp0, -, -⟩, -⟩ := hs e he; have hleg := hlegs e he
        have hσ : 0 ≤ haSigma G e ∧ haSigma G e ≤ e.2.scaled_amount.val := by
          unfold haSigma; split_ifs with c
          · exact ⟨(hleg.seized_le c).1.le, (hleg.seized_le c).2⟩
          · exact ⟨le_refl _, hs0⟩
        have := ha_coll_leg e.2.scaled_amount.val (haSigma G e) (supplyIndexOf ctx e.1)
          (priceOf ctx e.1.asset) (haLT e) hσ.1 hσ.2 hi0 hp0 (by unfold haLT; positivity)
        simp only [rLt, rFloor, rLT]; unfold haLT at this ⊢; linarith
    rw [ha_lsum_add] at hl; linarith
  set Y := lsum (fun e => haLT e * (G e).L) sup
  set Es := lsum (fun e => haLT e * (G e).Slack) sup
  have h2 : 2 * X ≤ 2 * 10^54 * Y + Es := by
    rw [← sz_lsum_mul_left, ← sz_lsum_lin]; refine lsum_le fun e he => ?_
    have hv := (hlegs e he).seizedVal_le hsa
    have hsv : haSigma G e * supplyIndexOf ctx e.1 * priceOf ctx e.1.asset = (G e).SeizedVal := by
      unfold haSigma SzLeg.SeizedVal; split_ifs <;> first | rfl | simp
    rw [hsv]; linarith [mul_le_mul_of_nonneg_left hv (show 0 ≤ haLT e by unfold haLT; positivity)]
  set Z := lsum (fun e => haLT e * rHU ctx e) sup
  set SLT := lsum haLT sup
  have h3 : 4 * 10^18 * C * Y ≤ 4 * B * 10^18 * Z + 2 * C * (B + 10^18) * SLT := by
    have hl : lsum (fun e => 4 * 10^18 * C * (haLT e * (G e).L)) sup ≤
        lsum (fun e => 4 * B * 10^18 * (haLT e * rHU ctx e) + 2 * C * (B + 10^18) * haLT e) sup :=
      lsum_le fun e he => by
        have hv := (hlegs e he).L_share
        change 4 * 10^18 * C * (G e).L ≤ 4 * B * 10^18 * rHU ctx e + 2 * C * (B + 10^18) at hv
        nlinarith [mul_le_mul_of_nonneg_left hv (show 0 ≤ haLT e by unfold haLT; positivity)]
    rwa [sz_lsum_mul_left, ha_lsum_add, sz_lsum_mul_left, sz_lsum_mul_left] at hl
  set Ev := lsum (fun e => haLT e * (2 * 10^54 + 4 * 10^36 * priceOf ctx e.1.asset)) sup
  have h4 : 10^54 * Z ≤ 10^54 * 10^4 * (Wc + sup.length) + Ev := by
    have hl := ha_lsum_le_add (fun e => 10^54 * (haLT e * rHU ctx e))
      (fun e => 10^54 * 10^4 * rLt ctx e + haLT e * (2 * 10^54 + 4 * 10^36 * priceOf ctx e.1.asset))
      (10^54 * 10^4) sup fun e he => by
        obtain ⟨-, ⟨hs0, hi0, hp0, -, -⟩, -⟩ := hs e he
        have := ha_huv_weighted e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset)
          (haLT e) (mul_nonneg hs0 hi0) hp0 (by unfold haLT; positivity)
        simp only [rHU, rLt, rFloor, rLT]; unfold haLT at this ⊢; linarith
    rw [sz_lsum_mul_left, sz_lsum_lin] at hl; linarith
  have h5 : 2 * 10^18 * B ≤ 2 * rep.repay_usd.val * opb + 10^18 := by
    have hb := (sz_huD_bounds (rep.repay_usd.val * opb) (10^18) (by norm_num)).1
    rw [show huD (rep.repay_usd.val * opb) (10^18) = B from rfl] at hb; linarith
  have h6 : 2 * Wc * 10^18 ≤ C * (2 * prop + 1) := by linarith [(sz_huD_bounds (Wc * 10^18) C hC).2]
  set Ed := lsum (fun e => 3 * 10^54 + 6 * 10^36 * priceOf ctx e.1.asset) debt
  have h9 : 2 * 10^54 * rep.repay_usd.val - Ed ≤ 2 * 10^54 * (D - lsum (rDebt .Ceil ctx) debt') := by
    have hl := ha_forall2_sum_le_mem
      (fun e => 2 * 10^54 * uOf e.1 - (3 * 10^54 + 6 * 10^36 * priceOf ctx e.1.asset))
      (fun e => 2 * 10^54 * rDebt .Ceil ctx e) (fun e => 2 * 10^54 * rDebt .Ceil ctx e) hdebt
      (by rintro e he e' ⟨hk, hst⟩
          obtain ⟨hib0, hibB, hdec⟩ := hdl e he; obtain ⟨-, ⟨ht0, -, hp0, -, -⟩⟩ := hb e he
          simp only [rDebt, debtVal, hk]
          linarith [(ha_debt_leg _ _ _ _ _ _ _ ht0 hib0 hibB hp0 hdec hst).2.2])
    rw [sz_lsum_mul_left, sz_lsum_mul_left, ha_lsum_sub, sz_lsum_mul_left, ← hrep] at hl; linarith
  have hWc0 : 0 ≤ Wc := List.sum_nonneg fun x hx => by
    obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; obtain ⟨-, ⟨hs0, hi0, hp0, -, -⟩, -⟩ := hs y hy
    unfold rLt rFloor rLT fv
    exact sz_div_nonneg _ _ (by norm_num) (mul_nonneg (sz_div_nonneg _ _ (by norm_num)
      (mul_nonneg (sz_div_nonneg _ _ (by norm_num) (sz_div_nonneg _ _ (by norm_num) (mul_nonneg hs0 hi0))) hp0))
      (by positivity))
  have hopb0 : 0 ≤ opb := by unfold opb szOpb; nlinarith
  exact ⟨hC1, hW1, hD1, hW2, hD2, sz_huD_nonneg _ _ (by norm_num) (mul_nonneg hr0 hopb0),
    hopb0, hWc0, by rwa [← hW1, ← hC1], h1, h2, h3, h4, h5, h6, h9⟩

noncomputable abbrev ErrC := haErrC

theorem health_after_hf_preserving (env : Env) (ctx : context.Context)
    (sup sup' : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.AccountPositionRaw)
    (debt debt' : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.DebtPositionRaw)
    (rep : positions.liquidation.math.NormalizedRepaymentPlan)
    (aOf uOf : types.HubAssetKey → Int)
    (hs : ∀ e ∈ sup, RawSupplyOK ctx e) (hb : ∀ e ∈ debt, RawDebtOK ctx e)
    (hsfit : lsum (rCeil ctx) sup < 2^127) (hbfit : lsum (rDebt .Ceil ctx) debt < 2^127)
    (hs' : ∀ e ∈ sup', RawSupplyOK ctx e) (hb' : ∀ e ∈ debt', RawDebtOK ctx e)
    (hsfit' : lsum (rCeil ctx) sup' < 2^127) (hbfit' : lsum (rDebt .Ceil ctx) debt' < 2^127)
    (hr0 : 0 ≤ rep.repay_usd.val) (hb0 : 0 ≤ rep.bonus.val) (hbB : rep.bonus.val ≤ 10^8)
    (hsa : rep.seize_all = false)
    (hlegs : ∀ e ∈ sup, SzLegOK (planLeg ctx (lsum (rHU ctx) sup) rep e))
    (hsup : List.Forall₂ (SupplyAfter (planLeg ctx (lsum (rHU ctx) sup) rep)) sup sup')
    (hdebt : List.Forall₂ (DebtAfter ctx aOf uOf) debt debt')
    (hrep : rep.repay_usd.val = lsum (fun e => uOf e.1) debt)
    (hdl : ∀ e ∈ debt, 0 < borrowIndexOf ctx e.1 ∧ borrowIndexOf ctx e.1 ≤ 10^36 ∧ decOf ctx e.1.asset ≤ 18)
    (hD : 0 < lsum (rDebt .Ceil ctx) debt) (hC : 0 < lsum (rHU ctx) sup)
    (hcap : (10^4 + rep.bonus.val) * huD (lsum (rLt ctx) sup * 10^18) (lsum (rHU ctx) sup) ≤
      lsum (rLt ctx) sup * 10^18 / lsum (rDebt .Ceil ctx) debt * 10^4) :
    ∃ pre post : risk.totals.AccountRiskTotals,
      risk.totals.calculate_account_risk_totals env ctx sup debt = ok (pre, ctx) ∧
      risk.totals.calculate_account_risk_totals env ctx sup' debt' = ok (post, ctx) ∧
      (pre.weighted_collateral.val : ℚ) * post.total_debt.val -
          pre.weighted_collateral.val *
            (lsum (fun e => 3 * 10^54 + 6 * 10^36 * priceOf ctx e.1.asset) debt : ℚ) / (2 * 10^54) -
          pre.total_debt.val * haErrC rep.repay_usd.val (szOpb rep.bonus.val)
            (szBudget rep.repay_usd.val rep.bonus.val) pre.total_collateral.val sup.length
            (lsum haLT sup)
            (lsum (fun e => haLT e * (10^54 + 2 * 10^36 * priceOf ctx e.1.asset)) sup)
            (lsum (fun e => haLT e * (planLeg ctx (lsum (rHU ctx) sup) rep e).Slack) sup)
            (lsum (fun e => haLT e * (2 * 10^54 + 4 * 10^36 * priceOf ctx e.1.asset)) sup)
        ≤ (post.weighted_collateral.val : ℚ) * pre.total_debt.val := by
  obtain ⟨pre, post, hpre, hpost, hC1, hW1, hD1, hW2, hD2, hB0, hopb0, hWc0, hWcC,
      h1, h2, h3, h4, h5, h6, h9⟩ :=
    health_after_common_bounds env ctx sup sup' debt debt' rep aOf uOf hs hb hsfit hbfit
      hs' hb' hsfit' hbfit' hr0 hb0 hsa hlegs hsup hdebt hrep hdl hC
  refine ⟨pre, post, hpre, hpost, ?_⟩
  set C := lsum (rHU ctx) sup
  set Wc := lsum (rLt ctx) sup
  set D := lsum (rDebt .Ceil ctx) debt
  set B := szBudget rep.repay_usd.val rep.bonus.val
  set opb := szOpb rep.bonus.val
  set prop := huD (Wc * 10^18) C
  set hf := Wc * 10^18 / D
  have h7 : opb * prop ≤ hf * 10^18 := by
    have : opb = (10^4 + rep.bonus.val) * 10^14 := by unfold opb szOpb; ring
    nlinarith
  have h8 : hf * D ≤ Wc * 10^18 := (sz_div_bounds (Wc * 10^18) D hD).1
  set X := lsum (fun e => haLT e * (haSigma (planLeg ctx C rep) e * supplyIndexOf ctx e.1 * priceOf ctx e.1.asset)) sup
  set Y := lsum (fun e => haLT e * (planLeg ctx C rep e).L) sup
  set Z := lsum (fun e => haLT e * rHU ctx e) sup
  set Ec := lsum (fun e => haLT e * (10^54 + 2 * 10^36 * priceOf ctx e.1.asset)) sup
  set Es := lsum (fun e => haLT e * (planLeg ctx C rep e).Slack) sup
  set Ev := lsum (fun e => haLT e * (2 * 10^54 + 4 * 10^36 * priceOf ctx e.1.asset)) sup
  set Ed := lsum (fun e => 3 * 10^54 + 6 * 10^36 * priceOf ctx e.1.asset) debt
  set SLT := lsum haLT sup
  rw [hW1, hD1, hC1, hW2, hD2]
  exact ha_combine (Wc : ℚ) (lsum (rLt ctx) sup' : ℚ) (D : ℚ) (lsum (rDebt .Ceil ctx) debt' : ℚ)
    (C : ℚ) (B : ℚ) (rep.repay_usd.val : ℚ) (opb : ℚ) (prop : ℚ) (hf : ℚ) (X : ℚ) (Y : ℚ) (Z : ℚ)
    (Ec : ℚ) (Es : ℚ) (Ev : ℚ) (Ed : ℚ) (sup.length : ℚ) (SLT : ℚ)
    (by exact_mod_cast hC) (by exact_mod_cast hD) (by exact_mod_cast hB0) (by exact_mod_cast hr0)
    (by exact_mod_cast hopb0) (by exact_mod_cast hWc0) (by exact_mod_cast hWcC)
    (by exact_mod_cast h1) (by exact_mod_cast h2) (by exact_mod_cast h3) (by exact_mod_cast h4)
    (by exact_mod_cast h5) (by exact_mod_cast h6) (by exact_mod_cast h7) (by exact_mod_cast h8)
    (by exact_mod_cast h9)

theorem health_after_target (env : Env) (ctx : context.Context)
    (sup sup' : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.AccountPositionRaw)
    (debt debt' : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.DebtPositionRaw)
    (rep : positions.liquidation.math.NormalizedRepaymentPlan)
    (aOf uOf : types.HubAssetKey → Int)
    (hs : ∀ e ∈ sup, RawSupplyOK ctx e) (hb : ∀ e ∈ debt, RawDebtOK ctx e)
    (hsfit : lsum (rCeil ctx) sup < 2^127) (hbfit : lsum (rDebt .Ceil ctx) debt < 2^127)
    (hs' : ∀ e ∈ sup', RawSupplyOK ctx e) (hb' : ∀ e ∈ debt', RawDebtOK ctx e)
    (hsfit' : lsum (rCeil ctx) sup' < 2^127) (hbfit' : lsum (rDebt .Ceil ctx) debt' < 2^127)
    (hr0 : 0 ≤ rep.repay_usd.val) (hb0 : 0 ≤ rep.bonus.val) (hbB : rep.bonus.val ≤ 10^8)
    (hsa : rep.seize_all = false)
    (hlegs : ∀ e ∈ sup, SzLegOK (planLeg ctx (lsum (rHU ctx) sup) rep e))
    (hsup : List.Forall₂ (SupplyAfter (planLeg ctx (lsum (rHU ctx) sup) rep)) sup sup')
    (hdebt : List.Forall₂ (DebtAfter ctx aOf uOf) debt debt')
    (hrep : rep.repay_usd.val = lsum (fun e => uOf e.1) debt)
    (hdl : ∀ e ∈ debt, 0 < borrowIndexOf ctx e.1 ∧ borrowIndexOf ctx e.1 ≤ 10^36 ∧ decOf ctx e.1.asset ≤ 18)
    (hD : 0 < lsum (rDebt .Ceil ctx) debt) (hC : 0 < lsum (rHU ctx) sup)
    (T r : Int) (hT0 : 0 ≤ T) (hrr : r ≤ rep.repay_usd.val)
    (htgt : HitsTarget (lsum (rDebt .Ceil ctx) debt) (lsum (rLt ctx) sup)
      (huD (lsum (rLt ctx) sup * 10^18) (lsum (rHU ctx) sup)) T rep.bonus.val r) :
    ∃ pre post : risk.totals.AccountRiskTotals,
      risk.totals.calculate_account_risk_totals env ctx sup debt = ok (pre, ctx) ∧
      risk.totals.calculate_account_risk_totals env ctx sup' debt' = ok (post, ctx) ∧
      (T : ℚ) * post.total_debt.val -
          ((T : ℚ) * (lsum (fun e => 3 * 10^54 + 6 * 10^36 * priceOf ctx e.1.asset) debt : ℚ) / (2 * 10^54) +
            ((T : ℚ) - huD (huD (lsum (rLt ctx) sup * 10^18) (lsum (rHU ctx) sup) *
              szOpb rep.bonus.val) (10^18) + 10^18) / 2 + (rep.repay_usd.val : ℚ) / 2 +
            10^18 * haErrC rep.repay_usd.val (szOpb rep.bonus.val)
            (szBudget rep.repay_usd.val rep.bonus.val) pre.total_collateral.val sup.length
            (lsum haLT sup)
            (lsum (fun e => haLT e * (10^54 + 2 * 10^36 * priceOf ctx e.1.asset)) sup)
            (lsum (fun e => haLT e * (planLeg ctx (lsum (rHU ctx) sup) rep e).Slack) sup)
            (lsum (fun e => haLT e * (2 * 10^54 + 4 * 10^36 * priceOf ctx e.1.asset)) sup))
        ≤ 10^18 * (post.weighted_collateral.val : ℚ) := by
  obtain ⟨pre, post, hpre, hpost, hC1, -, -, hW2, hD2, hB0, hopb0, hWc0, hWcC,
      h1, h2, h3, h4, h5, h6, h9⟩ :=
    health_after_common_bounds env ctx sup sup' debt debt' rep aOf uOf hs hb hsfit hbfit
      hs' hb' hsfit' hbfit' hr0 hb0 hsa hlegs hsup hdebt hrep hdl hC
  refine ⟨pre, post, hpre, hpost, ?_⟩
  set C := lsum (rHU ctx) sup
  set Wc := lsum (rLt ctx) sup
  set D := lsum (rDebt .Ceil ctx) debt
  set B := szBudget rep.repay_usd.val rep.bonus.val
  set opb := szOpb rep.bonus.val
  set prop := huD (Wc * 10^18) C
  obtain ⟨δ, hδ, hδT, hT1, -⟩ := htgt
  have hδe : δ = huD (prop * opb) (10^18) := isHalfUp_eq (by norm_num) hδ
  have h7 : 2 * (opb * prop) < 2 * δ * 10^18 + 10^18 := by
    have := (sz_huD_bounds (prop * opb) (10^18) (by norm_num)).2; rw [← hδe] at this; linarith
  set X := lsum (fun e => haLT e * (haSigma (planLeg ctx C rep) e * supplyIndexOf ctx e.1 * priceOf ctx e.1.asset)) sup
  set Y := lsum (fun e => haLT e * (planLeg ctx C rep e).L) sup
  set Z := lsum (fun e => haLT e * rHU ctx e) sup
  set Ec := lsum (fun e => haLT e * (10^54 + 2 * 10^36 * priceOf ctx e.1.asset)) sup
  set Es := lsum (fun e => haLT e * (planLeg ctx C rep e).Slack) sup
  set Ev := lsum (fun e => haLT e * (2 * 10^54 + 4 * 10^36 * priceOf ctx e.1.asset)) sup
  set Ed := lsum (fun e => 3 * 10^54 + 6 * 10^36 * priceOf ctx e.1.asset) debt
  set SLT := lsum haLT sup
  have key := ha_combine_target (Wc : ℚ) (lsum (rLt ctx) sup' : ℚ) (D : ℚ)
    (lsum (rDebt .Ceil ctx) debt' : ℚ) (C : ℚ) (B : ℚ) (rep.repay_usd.val : ℚ) (opb : ℚ) (prop : ℚ)
    (δ : ℚ) (T : ℚ) (r : ℚ) (X : ℚ) (Y : ℚ) (Z : ℚ)
    (Ec : ℚ) (Es : ℚ) (Ev : ℚ) (Ed : ℚ) (sup.length : ℚ) (SLT : ℚ)
    (by exact_mod_cast hC) (by exact_mod_cast hB0) (by exact_mod_cast hr0)
    (by exact_mod_cast hopb0) (by exact_mod_cast hWc0) (by exact_mod_cast hWcC) (by exact_mod_cast hT0)
    (by exact_mod_cast h1) (by exact_mod_cast h2) (by exact_mod_cast h3) (by exact_mod_cast h4)
    (by exact_mod_cast h5) (by exact_mod_cast h6) (by exact_mod_cast h7) (by exact_mod_cast hδT)
    (by exact_mod_cast hrr) (by exact_mod_cast hT1) (by exact_mod_cast h9)
  rw [hC1, hW2, hD2, ← hδe]; convert key using 2

def haCexLeg : SzLeg :=
  ⟨1100 * 10^27, 10^27, 10^18, 18, 0, 1100 * 10^18, szBudget 1001 1000, szOpb 1000, false, false⟩

theorem ha_counterexample :
    let s : Int := 1100 * 10^27
    let t : Int := 1000 * 10^27
    let Wc := fv s (10^27) (10^18) * 5000 / 10^4
    let D := cv t (10^27) (10^18)
    let hf := Wc * 10^18 / D
    let prop := huD (Wc * 10^18) (huv s (10^27) (10^18))
    let Wc' := fv (s - haCexLeg.Seized) (10^27) (10^18) * 5000 / 10^4
    let D' := cv (t - 1001 * 10^9 * 10^27 / 10^27) (10^27) (10^18)
    Wc = 550 * 10^18 ∧ D = 1000 * 10^18 ∧ hf = 55 * 10^16 ∧ prop = 5 * 10^17 ∧
    (10^4 + 1000) * prop = hf * 10^4 ∧ huD (1001 * 10^(18 - 18) * 10^18) (10^18) = 1001 ∧
    haCexLeg.Emit ∧ haCexLeg.Seized = 1101 * 10^9 ∧
    Wc' = 550 * 10^18 - 551 ∧ D' = 1000 * 10^18 - 1001 ∧
    Wc' * D < Wc * D' ∧ Wc' * 10^18 / D' = 55 * 10^16 - 1 := by
  have hseized : haCexLeg.Seized = 1101 * 10^9 := by
    simp only [haCexLeg, SzLeg.Seized, SzLeg.Capped, SzLeg.S1, SzLeg.WU, SzLeg.S0, SzLeg.Q,
      SzLeg.L, SzLeg.Sh, SzLeg.V, SzLeg.A, szBudget, szOpb, huv, huD]; norm_num
  have hemit : haCexLeg.Emit := by
    simp only [haCexLeg, SzLeg.Emit, SzLeg.Seized, SzLeg.Capped, SzLeg.S1, SzLeg.WU, SzLeg.S0,
      SzLeg.Q, SzLeg.L, SzLeg.Sh, SzLeg.V, SzLeg.A, SzLeg.Amt, SzLeg.Dd, szBudget, szOpb, huv, huD]; norm_num
  simp only [hseized]
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_, hemit, trivial, ?_, ?_, ?_, ?_⟩ <;>
    simp only [fv, cv, huv, huD, clD] <;> norm_num

end ControllerAeneas.Proofs
