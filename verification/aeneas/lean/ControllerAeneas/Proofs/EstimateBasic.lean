import ControllerAeneas.Proofs.Curve
import SorobanLeanAeneas.ResultLemmas
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
open SorobanLeanAeneas.ResultLemmas (i128_bounds)
set_option maxRecDepth 20000
namespace ControllerAeneas.Proofs
theorem est_WAD_ONE_val : (math.fp.Wad.ONE : Std.I128).val = 10^18 := by unfold math.fp.Wad.ONE; exact WAD_val
theorem est_WAD_ZERO_val : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
theorem est_wad_min_val (a b : math.fp.Wad) :
    (if b.val < a.val then b else a).val = min a.val b.val := by split <;> omega
theorem bps_to_wad_spec (env : Env) (b : math.fp.Bps) (hb0 : 0 ≤ b.val) (hb : b.val ≤ 10^8) :
    math.fp.Bps.to_wad b env ⦃ w => w.val = b.val * 10^14 ⦄ := by
  unfold math.fp.Bps.to_wad
  have hx : IsHalfUp (b.val * 10^18) (10^4) (b.val * 10^14) := by
    convert IsHalfUp.mul_self (b.val * 10^14) (10^4) (by norm_num) using 1; ring
  step with mul_div_half_up_spec env b constants.production.shared.WAD constants.production.shared.BPS
    hb0 (by rw [WAD_val]; norm_num) (by rw [BPS_val]; norm_num)
    ⟨b.val * 10^14, by rwa [WAD_val, BPS_val], by omega⟩ as ⟨w, hw⟩
  rw [WAD_val, BPS_val] at hw; exact IsHalfUp.unique (by norm_num) hw hx
theorem one_plus_bonus_spec (env : Env) (b : math.fp.Bps) (hb0 : 0 ≤ b.val) (hb : b.val ≤ 10^8) :
    (do let w ← math.fp.Bps.to_wad b env
        math.fp.Wad.checked_add math.fp.Wad.ONE env w) ⦃ o => o.val = 10^18 + b.val * 10^14 ⦄ := by
  step with bps_to_wad_spec env b hb0 hb as ⟨w, hw⟩; unfold math.fp.Wad.checked_add
  step with checked_add_raw_spec env math.fp.Wad.ONE w
    (by rw [est_WAD_ONE_val, hw]; constructor <;> nlinarith) as ⟨o, ho⟩
  rw [ho, est_WAD_ONE_val, hw]
theorem max_hf_preserving_bonus_bps_spec (env : Env)
    (snap : positions.liquidation.curve.LiquidationSnapshot) (hhf : 0 ≤ snap.hf.val) :
    positions.liquidation.curve.max_hf_preserving_bonus_bps env snap ⦃ o =>
      ((snap.proportion_seized.val ≤ 0 ∨ 10^18 ≤ snap.hf.val) → o = none) ∧
      ((0 < snap.proportion_seized.val ∧ snap.hf.val < 10^18) →
        ∃ q : Int, IsFloor (snap.hf.val * 10^4) snap.proportion_seized.val q ∧
          ((q < 10^4 ∧ o = some positions.liquidation.curve.HfPreservingBonusCap.BelowZero) ∨
            (10^4 ≤ q ∧ ∃ cap : math.fp.Bps,
              o = some (positions.liquidation.curve.HfPreservingBonusCap.NonNegative cap) ∧
              cap.val = q - 10^4))) ⦄ := by
  unfold positions.liquidation.curve.max_hf_preserving_bonus_bps
  simp only [wad_le, est_WAD_ZERO_val, bind_ok]
  by_cases hp : snap.proportion_seized.val ≤ 0
  · simp only [hp, decide_true, ↓reduceIte, WP.spec_ok]; exact ⟨fun _ => trivial, fun h => by omega⟩
  simp only [hp, decide_false, Bool.false_eq_true, ↓reduceIte, wad_ge, est_WAD_ONE_val, bind_ok]
  by_cases hh : 10^18 ≤ snap.hf.val
  · simp only [hh, decide_true, ↓reduceIte, WP.spec_ok]; exact ⟨fun _ => trivial, fun h => by omega⟩
  simp only [hh, decide_false, Bool.false_eq_true, ↓reduceIte]
  have hp0 : 0 < snap.proportion_seized.val := by omega
  obtain ⟨q, hq⟩ := isFloor_exists (snap.hf.val * 10^4) snap.proportion_seized.val hp0
  have hq0 : 0 ≤ q := IsFloor.nonneg_of hp0 hq (by positivity)
  have hqmax : q ≤ 10^22 := IsFloor.le_of hp0 hq (by nlinarith)
  unfold math.fp.Bps.from_fraction_floor
  step with mul_div_floor_spec env snap.hf constants.production.shared.BPS snap.proportion_seized (by omega)
    ⟨q, by rwa [BPS_val], by omega, by norm_num at hqmax ⊢; omega⟩ as ⟨ratio, hratio⟩
  rw [BPS_val] at hratio
  have hrq : ratio.val = q := IsFloor.unique (by omega) hratio hq
  have hB : (math.fp.Bps.ONE : Std.I128).val = 10^4 := by unfold math.fp.Bps.ONE; exact BPS_val
  simp only [bps_lt, hB, bind_ok]
  by_cases hsmall : q < 10000
  · simp only [show decide (ratio.val < 10^4) = true by simp [hrq, hsmall], ↓reduceIte, WP.spec_ok]
    exact ⟨by simp, fun _ _ => ⟨q, hq, Or.inl ⟨by omega, by simp⟩⟩⟩
  · simp only [show decide (ratio.val < 10^4) = false by simp [hrq, hsmall], Bool.false_eq_true, ↓reduceIte]
    unfold math.fp.Bps.checked_sub
    step with checked_sub_nonneg_spec env ratio math.fp.Bps.ONE (by rw [hB]; norm_num) (by omega) as ⟨cap, hcap⟩
    exact ⟨by simp, fun _ _ => ⟨q, hq, Or.inr ⟨by omega, cap, by simp, by rw [hcap, hrq, hB]⟩⟩⟩
theorem max_hf_cap_bounds {hf p cap : Int} (hp : 0 < p) (h : IsFloor (hf * 10^4) p (cap + 10^4)) :
    (10^4 + cap) * p ≤ hf * 10^4 ∧ hf * 10^4 < (10^4 + cap + 1) * p := by
  unfold IsFloor at h; rw [ite_eq_left hp] at h; constructor <;> nlinarith [h.1, h.2]
def LiqAtTarget (C D Wc p T b r : Int) : Prop :=
  ∃ dmax δ τ, IsHalfUp (C * 10^18) (10^18 + b * 10^14) dmax ∧
    IsHalfUp (p * (10^18 + b * 10^14)) (10^18) δ ∧ IsHalfUp (T * D) (10^18) τ ∧
    ((T ≤ δ ∨ τ ≤ Wc) → r = min dmax D) ∧
    (δ < T → Wc < τ → ∃ q, IsHalfUp ((τ - Wc) * 10^18) (T - δ) q ∧ r = min (min q dmax) D)
theorem liquidation_at_target_spec_gen (env : Env)
    (snap : positions.liquidation.curve.LiquidationSnapshot) (bonus : math.fp.Bps) (T : math.fp.Wad)
    (hb0 : 0 ≤ bonus.val) (hb : bonus.val ≤ 10^8) (hC : 0 ≤ snap.total_collateral.val) (hD0 : 0 ≤ snap.total_debt.val)
    (hD : snap.total_debt.val ≤ 10^36) (hWc : 0 ≤ snap.weighted_collateral.val)
    (hp : 0 ≤ snap.proportion_seized.val) (hT0 : 0 < T.val) (hT : T.val ≤ 10 * 10^18)
    (hp1 : snap.proportion_seized.val ≤ 10^22) (hfit : ∀ δ τ q : Int,
      IsHalfUp (snap.proportion_seized.val * (10^18 + bonus.val * 10^14)) (10^18) δ →
      IsHalfUp (T.val * snap.total_debt.val) (10^18) τ → δ < T.val → snap.weighted_collateral.val < τ →
      IsHalfUp ((τ - snap.weighted_collateral.val) * 10^18) (T.val - δ) q → q < 2^127) :
    positions.liquidation.curve.liquidation_at_target env snap bonus T ⦃ r =>
      LiqAtTarget snap.total_collateral.val snap.total_debt.val snap.weighted_collateral.val
        snap.proportion_seized.val T.val bonus.val r.val ∧ 0 ≤ r.val ∧ r.val ≤ snap.total_debt.val ∧
      (∀ dmax, IsHalfUp (snap.total_collateral.val * 10^18) (10^18 + bonus.val * 10^14) dmax → r.val ≤ dmax) ⦄ := by
  unfold positions.liquidation.curve.liquidation_at_target
  have hCb := i128_bounds snap.total_collateral
  generalize hCv : snap.total_collateral.val = C at *
  generalize hDv : snap.total_debt.val = D at *
  generalize hWv : snap.weighted_collateral.val = Wc at *
  generalize hPv : snap.proportion_seized.val = p at *
  generalize hBv : bonus.val = b at *
  step with bps_to_wad_spec env bonus (by omega) (by omega) as ⟨w, hw⟩
  unfold math.fp.Wad.checked_add
  step with checked_add_raw_spec env math.fp.Wad.ONE w
    (by rw [est_WAD_ONE_val, hw]; constructor <;> nlinarith) as ⟨opb, hopb⟩
  rw [est_WAD_ONE_val, hw, hBv] at hopb
  have hopbW : 10^18 ≤ opb.val := by rw [hopb]; nlinarith
  obtain ⟨dm, hdm⟩ := IsHalfUp.exists (C * 10^18) opb.val (by omega)
  have hdmC : dm ≤ C := IsHalfUp.le_of (by omega) hdm (by nlinarith)
  have hdm0 : 0 ≤ dm := IsHalfUp.nonneg (by omega) (by nlinarith) hdm
  unfold math.fp.Wad.div
  step with mul_div_half_up_spec env snap.total_collateral constants.production.shared.WAD opb
    (by omega) (by rw [WAD_val]; norm_num) (by omega) ⟨dm, by rwa [WAD_val, hCv], by omega⟩ as ⟨dmax, hdmax⟩
  rw [WAD_val, hCv] at hdmax
  have hdme : dmax.val = dm := IsHalfUp.unique (by omega) hdmax hdm
  obtain ⟨δ, hδ⟩ := IsHalfUp.exists (p * opb.val) (10^18) (by norm_num)
  have hδh : δ ≤ p * 10^5 := IsHalfUp.le_of (by norm_num) hδ (by rw [hopb]; nlinarith)
  have hδ0 : 0 ≤ δ := IsHalfUp.nonneg (by norm_num) (by nlinarith) hδ
  unfold math.fp.Wad.mul
  step with mul_div_half_up_spec env snap.proportion_seized opb constants.production.shared.WAD
    (by omega) (by omega) (by rw [WAD_val]; norm_num) ⟨δ, by rwa [WAD_val, hPv], by omega⟩ as ⟨dt, hdt⟩
  rw [WAD_val, hPv] at hdt
  have hdte : dt.val = δ := IsHalfUp.unique (by norm_num) hdt hδ
  obtain ⟨τ, hτ⟩ := IsHalfUp.exists (T.val * D) (10^18) (by norm_num)
  have hτD : τ ≤ 10 * D := IsHalfUp.le_of (by norm_num) hτ (by nlinarith)
  have hτ0 : 0 ≤ τ := IsHalfUp.nonneg (by norm_num) (by nlinarith) hτ
  step with mul_div_half_up_spec env T snap.total_debt constants.production.shared.WAD
    (by omega) (by omega) (by rw [WAD_val]; norm_num) ⟨τ, by rwa [WAD_val, hDv], by omega⟩ as ⟨td, htd⟩
  rw [WAD_val, hDv] at htd
  have htde : td.val = τ := IsHalfUp.unique (by norm_num) htd hτ
  have hdmax_def : IsHalfUp (C * 10^18) (10^18 + b * 10^14) dmax.val := by rwa [← hopb]
  have hδdef : IsHalfUp (p * (10^18 + b * 10^14)) (10^18) δ := by rwa [← hopb]
  have hdmaxle : ∀ d', IsHalfUp (C * 10^18) (10^18 + b * 10^14) d' → dmax.val = d' :=
    fun _ => IsHalfUp.unique (by omega) hdmax_def
  simp only [wad_le, bind_ok]
  by_cases c1 : T.val ≤ dt.val
  · simp only [c1, decide_true, ↓reduceIte, wad_min, WP.spec_ok]; rw [est_wad_min_val, hDv]
    exact ⟨⟨dmax.val, δ, τ, hdmax_def, hδdef, hτ, fun _ => rfl, fun _ _ => by omega⟩,
      by omega, min_le_right _ _, fun d' hd' => by rw [← hdmaxle d' hd']; exact min_le_left _ _⟩
  simp only [c1, decide_false, Bool.false_eq_true, ↓reduceIte]
  by_cases c2 : td.val ≤ snap.weighted_collateral.val
  · simp only [c2, decide_true, ↓reduceIte, wad_min, WP.spec_ok]; rw [est_wad_min_val, hDv]
    exact ⟨⟨dmax.val, δ, τ, hdmax_def, hδdef, hτ, fun _ => rfl, fun _ _ => by omega⟩,
      by omega, min_le_right _ _, fun d' hd' => by rw [← hdmaxle d' hd']; exact min_le_left _ _⟩
  simp only [c2, decide_false, Bool.false_eq_true, ↓reduceIte]
  unfold math.fp.Wad.checked_sub
  step with checked_sub_nonneg_spec env td snap.weighted_collateral (by omega) (by omega) as ⟨num, hnum⟩
  step with checked_sub_nonneg_spec env T dt (by omega) (by omega) as ⟨den, hden⟩
  rw [hWv, htde] at hnum; rw [hdte] at hden
  obtain ⟨q, hq⟩ := IsHalfUp.exists ((τ - Wc) * 10^18) (T.val - δ) (by omega)
  have hqb : q < 2^127 := hfit δ τ q hδdef hτ (by omega) (by omega) hq
  step with mul_div_half_up_spec env num constants.production.shared.WAD den
    (by omega) (by rw [WAD_val]; norm_num) (by omega)
    ⟨q, by rwa [WAD_val, hnum, hden], by omega⟩ as ⟨qv, hqv⟩
  rw [WAD_val, hnum, hden] at hqv
  have hqe : qv.val = q := IsHalfUp.unique (by omega) hqv hq
  have hq0 : 0 ≤ q := IsHalfUp.nonneg (by omega) (by nlinarith) hq
  simp only [wad_min, bind_ok, WP.spec_ok]; rw [est_wad_min_val, est_wad_min_val, hDv]
  exact ⟨⟨dmax.val, δ, τ, hdmax_def, hδdef, hτ, fun h3 => by rcases h3 with h3 | h3 <;> omega,
    fun _ _ => ⟨q, hq, by rw [hqe]⟩⟩, by omega, min_le_right _ _,
    fun d' hd' => by rw [← hdmaxle d' hd']; omega⟩
theorem liquidation_at_target_spec (env : Env)
    (snap : positions.liquidation.curve.LiquidationSnapshot) (bonus : math.fp.Bps) (T : math.fp.Wad) (h : Int)
    (hb0 : 0 ≤ bonus.val) (hb : bonus.val ≤ 10^8) (hC : 0 ≤ snap.total_collateral.val) (hD0 : 0 ≤ snap.total_debt.val)
    (hD : snap.total_debt.val ≤ 10^36) (hWc : 0 ≤ snap.weighted_collateral.val)
    (hp : 0 ≤ snap.proportion_seized.val) (hT0 : 0 < T.val) (hT : T.val ≤ 10 * 10^18) (hh0 : 0 ≤ h) (hhT : h < T.val)
    (hrate : (10^4 + bonus.val) * snap.proportion_seized.val ≤ h * 10^4)
    (hcons : h * snap.total_debt.val ≤ snap.weighted_collateral.val * 10^18) :
    positions.liquidation.curve.liquidation_at_target env snap bonus T ⦃ r =>
      LiqAtTarget snap.total_collateral.val snap.total_debt.val snap.weighted_collateral.val
        snap.proportion_seized.val T.val bonus.val r.val ∧ 0 ≤ r.val ∧ r.val ≤ snap.total_debt.val ∧
      (∀ dmax, IsHalfUp (snap.total_collateral.val * 10^18) (10^18 + bonus.val * 10^14) dmax → r.val ≤ dmax) ⦄ := by
  let _ := hh0
  refine liquidation_at_target_spec_gen env snap bonus T hb0 hb hC hD0 hD hWc hp hT0 hT (by nlinarith) ?_
  intro δ τ q hδ hτ hδT hτW hq
  have hδh : δ ≤ h := IsHalfUp.le_of (by norm_num) hδ (by nlinarith)
  have h2τ := IsHalfUp.mul_le hτ
  have e1 := mul_le_mul_of_nonneg_left (show T.val - h ≤ T.val - δ by omega) hD0
  have hqb : q ≤ snap.total_debt.val + 10^18 := IsHalfUp.le_of (by omega) hq (by nlinarith)
  omega
end ControllerAeneas.Proofs
