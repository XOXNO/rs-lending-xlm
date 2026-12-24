import ControllerAeneas.Proofs.EstimateTarget
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
open SorobanLeanAeneas.ResultLemmas (bind_eq_ok i128_bounds)
set_option maxRecDepth 20000
namespace ControllerAeneas.Proofs
theorem est_lift_ok {α : Type} (x : α) : Aeneas.Std.lift x = ok x := rfl
theorem est_bind_eq_ok_inv {α β : Type} {m : Result α} {k : α → Result β} {r : β}
    (h : Std.bind m k = ok r) : ∃ v, m = ok v :=
  let ⟨v, hv, _⟩ := bind_eq_ok h; ⟨v, hv⟩
theorem mul_div_half_up_overflow (env : Env) (x y d : Std.I128) (hx : 0 ≤ x.val)
    (hy : 0 ≤ y.val) (hd : 0 < d.val) (q : Int) (hq : IsHalfUp (x.val * y.val) d.val q)
    (hbig : 2^127 ≤ q) : ∀ r, math.fp_core.mul_div_half_up env x y d ≠ ok r := by
  intro r hr
  unfold math.fp_core.mul_div_half_up math.fp_core.require_nonzero_divisor at hr
  have hd0 : ¬ (d = 0#i128) := fun h => by rw [h] at hd; simp at hd
  have hx0 : x >= 0#i128 := by simp [IScalar.le_equiv]; omega
  have hy0 : y >= 0#i128 := by simp [IScalar.le_equiv]; omega
  have hdp : d > 0#i128 := by simp [IScalar.lt_equiv]; omega
  simp only [massert, hd0, hx0, hy0, hdp, not_false_eq_true, ↓reduceIte, bind_ok] at hr
  obtain ⟨o, ho, hP⟩ := spec_imp_eq_ok (try_mul_div_half_up_spec env x y d)
  rw [ho] at hr
  cases o with
  | none =>
    simp [core.option.Option.unwrap_or_else,
      math.fp_core.mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hr
  | some v =>
    have := IsHalfUp.unique hd (hP.2 ⟨hx, hy, hd⟩) hq
    have := i128_bounds v; omega
theorem liquidation_at_target_abort (env : Env)
    (snap : positions.liquidation.curve.LiquidationSnapshot) (bonus : math.fp.Bps) (T : math.fp.Wad)
    (hb0 : 0 ≤ bonus.val) (hb : bonus.val ≤ 10^8) (hC : 0 ≤ snap.total_collateral.val) (hD0 : 0 ≤ snap.total_debt.val)
    (hD : snap.total_debt.val ≤ 10^36) (hWc : 0 ≤ snap.weighted_collateral.val)
    (hp : 0 ≤ snap.proportion_seized.val) (hp1 : snap.proportion_seized.val ≤ 10^22)
    (hT0 : 0 < T.val) (hT : T.val ≤ 10 * 10^18) (δ τ q : Int)
    (hδ : IsHalfUp (snap.proportion_seized.val * (10^18 + bonus.val * 10^14)) (10^18) δ)
    (hτ : IsHalfUp (T.val * snap.total_debt.val) (10^18) τ) (hδT : δ < T.val) (hτW : snap.weighted_collateral.val < τ)
    (hq : IsHalfUp ((τ - snap.weighted_collateral.val) * 10^18) (T.val - δ) q) (hbig : 2^127 ≤ q) :
    ¬ (positions.liquidation.curve.liquidation_at_target env snap bonus T ⦃ _ => True ⦄) := by
  intro hspec
  obtain ⟨r, hr, -⟩ := spec_imp_eq_ok hspec
  unfold positions.liquidation.curve.liquidation_at_target at hr
  obtain ⟨w, hw, hwv⟩ := spec_imp_eq_ok (bps_to_wad_spec env bonus hb0 hb)
  rw [hw, bind_ok] at hr; unfold math.fp.Wad.checked_add at hr
  obtain ⟨opb, hopb, hopbv⟩ := spec_imp_eq_ok (checked_add_raw_spec env math.fp.Wad.ONE w
    (by rw [est_WAD_ONE_val, hwv]; constructor <;> nlinarith))
  rw [hopb, bind_ok, bind_ok] at hr; rw [est_WAD_ONE_val, hwv] at hopbv
  have hCb := i128_bounds snap.total_collateral
  obtain ⟨dm, hdm⟩ := IsHalfUp.exists (snap.total_collateral.val * 10^18) opb.val (by omega)
  have hdmC : dm ≤ snap.total_collateral.val := IsHalfUp.le_of (by omega) hdm (by nlinarith)
  unfold math.fp.Wad.div math.fp.Wad.mul at hr
  obtain ⟨dmax, hdmax, -⟩ := spec_imp_eq_ok (mul_div_half_up_spec env snap.total_collateral
    constants.production.shared.WAD opb hC (by rw [WAD_val]; norm_num) (by omega) ⟨dm, by rwa [WAD_val], by omega⟩)
  rw [hdmax, bind_ok, bind_ok] at hr
  have hδ' : IsHalfUp (snap.proportion_seized.val * opb.val) (10^18) δ := by rwa [hopbv]
  have hδb : δ ≤ snap.proportion_seized.val * 10^5 := IsHalfUp.le_of (by norm_num) hδ' (by rw [hopbv]; nlinarith)
  obtain ⟨dt, hdt, hdtv⟩ := spec_imp_eq_ok (mul_div_half_up_spec env snap.proportion_seized opb
    constants.production.shared.WAD hp (by omega) (by rw [WAD_val]; norm_num) ⟨δ, by rwa [WAD_val], by omega⟩)
  rw [hdt, bind_ok, bind_ok] at hr; rw [WAD_val] at hdtv
  have hdte : dt.val = δ := IsHalfUp.unique (by norm_num) hdtv hδ'
  have hδ0 : 0 ≤ δ := IsHalfUp.nonneg (by norm_num) (by rw [hopbv]; positivity) hδ'
  have hτb : τ ≤ 10 * snap.total_debt.val := IsHalfUp.le_of (by norm_num) hτ (by nlinarith)
  obtain ⟨td, htd, htdv⟩ := spec_imp_eq_ok (mul_div_half_up_spec env T snap.total_debt
    constants.production.shared.WAD (by omega) hD0 (by rw [WAD_val]; norm_num) ⟨τ, by rwa [WAD_val], by omega⟩)
  rw [htd, bind_ok] at hr; rw [WAD_val] at htdv
  have htde : td.val = τ := IsHalfUp.unique (by norm_num) htdv hτ
  have c1 : ¬ T.val ≤ dt.val := by omega
  have c2 : ¬ td.val ≤ snap.weighted_collateral.val := by omega
  simp only [wad_le, bind_ok, c1, c2, decide_false, Bool.false_eq_true, ↓reduceIte] at hr
  unfold math.fp.Wad.checked_sub at hr
  obtain ⟨num, hnum, hnumv⟩ := spec_imp_eq_ok (checked_sub_nonneg_spec env td snap.weighted_collateral hWc (by omega))
  obtain ⟨den, hden, hdenv⟩ := spec_imp_eq_ok (checked_sub_nonneg_spec env T dt (by omega) (by omega))
  rw [hnum, bind_ok, bind_ok, hden, bind_ok, bind_ok] at hr
  have hfail := mul_div_half_up_overflow env num constants.production.shared.WAD den
    (by omega) (by rw [WAD_val]; norm_num) (by omega) q (by rwa [WAD_val, hnumv, htde, hdenv, hdte]) hbig
  obtain ⟨v, hv⟩ := est_bind_eq_ok_inv hr
  obtain ⟨v', hv'⟩ := est_bind_eq_ok_inv hv
  exact hfail v' hv'
theorem estimate_aborts_inconsistent (env : Env) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds) (curve : positions.liquidation.curve.LiquidationCurve)
    (hT : curve.target_hf.val = 10^18 + 1) (hm : curve.hf_for_max_bonus.val = 5 * 10^17)
    (hfac : curve.bonus_factor.val = 10^4) (hbase : bounds.base.val = 0) (hmax : bounds.max.val = 0)
    (hC : snap.total_collateral.val = 10^21) (hD : snap.total_debt.val = 10^21)
    (hWc : snap.weighted_collateral.val = 0)
    (hp : snap.proportion_seized.val = 10^18 - 1) (hhf : snap.hf.val = 10^18 - 1) :
    ¬ (positions.liquidation.curve.estimate_liquidation_amount env snap bounds curve ⦃ _ => True ⦄) := by
  intro hspec
  obtain ⟨res, hr, -⟩ := spec_imp_eq_ok hspec
  unfold positions.liquidation.curve.estimate_liquidation_amount at hr
  obtain ⟨sb, hsbeq, -, -, sblo, sbhi⟩ := spec_imp_eq_ok
    (calculate_linear_bonus_spec env snap.hf bounds.base bounds.max curve curve.target_hf
      (by omega) (by omega) (by omega) (by omega) (by omega) (by omega) (by omega) (by omega))
  rw [hsbeq, bind_ok] at hr
  obtain ⟨o, ho, -, hsome⟩ := spec_imp_eq_ok (max_hf_preserving_bonus_bps_spec env snap (by omega))
  obtain ⟨q, hfl, hcapcase⟩ := hsome ⟨by omega, by omega⟩
  have hq : q = 10^4 := by
    rw [hhf, hp] at hfl
    exact IsFloor.unique (by norm_num) hfl (by unfold IsFloor; norm_num)
  obtain ⟨-, cap, hcapo, hcap0⟩ := hcapcase.resolve_left fun h => by omega
  cases hcapo; rw [ho, bind_ok] at hr
  have c1 : ¬ snap.total_collateral.val < snap.total_debt.val := by omega
  have c2 : ¬ cap.val < bounds.base.val := by omega
  simp only [wad_lt, c1, decide_false, Bool.false_eq_true, ↓reduceIte, bps_lt, c2, bind_ok, est_bps_min] at hr
  generalize hbn : (if cap.val < sb.val then cap else sb) = bn at hr
  have hbnv : bn.val = 0 := by rw [← hbn]; split <;> omega
  obtain ⟨v, hv⟩ := est_bind_eq_ok_inv hr
  refine liquidation_at_target_abort env snap bn curve.target_hf (by omega) (by omega)
    (by omega) (by omega) (by omega) (by omega) (by omega) (by omega) (by omega) (by omega)
    (10^18 - 1) (10^21 + 10^3) ((10^21 + 10^3) * (5 * 10^17)) ?_ ?_ (by omega) (by omega) ?_
    (by norm_num) (by rw [hv]; simp)
  · rw [hp, hbnv]; convert IsHalfUp.mul_self (10^18 - 1) (10^18) (by norm_num) using 1; ring
  · rw [hT, hD]; convert IsHalfUp.mul_self (10^21 + 10^3) (10^18) (by norm_num) using 1; ring
  · rw [hWc, hT]; convert IsHalfUp.mul_self ((10^21 + 10^3) * (5 * 10^17)) 2 (by norm_num) using 1 <;> ring
end ControllerAeneas.Proofs
