-- Settlement resolver bounds (`rates::scaling::{resolve_repay, resolve_net_settle}`).
import RatesAeneas.Proofs.FloorCeilRoundTrip

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem resolve_repay_spec (env : Env) (amount pos index : Std.I128) (dec : Std.U32)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hpos : 0 ≤ pos.val) (hamt : 0 ≤ amount.val)
    (hfit : ∃ q : Int, IsCeil (pos.val * index.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.resolve_repay env amount pos index dec ⦃ p => ∀ D : Int,
      IsCeil (pos.val * index.val) (10^27 * 10^(27 - dec.val)) D →
      (D ≤ amount.val → p.1 = pos ∧ p.2.val = amount.val - D ∧ 0 ≤ p.2.val) ∧
      (amount.val < D → p.2.val = 0 ∧
        IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val p.1.val ∧
        0 ≤ p.1.val ∧ p.1.val < pos.val) ⦄ := by
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
  have hP : (0:Int) < 10^27 * 10^(27 - dec.val) := by positivity
  have hposb := SorobanLeanAeneas.ResultLemmas.i128_bounds pos
  have hamtb := SorobanLeanAeneas.ResultLemmas.i128_bounds amount
  obtain ⟨q0, hq0, hq0lo, hq0hi⟩ := hfit
  unfold rates.scaling.resolve_repay
  step with unscale_borrow_ceil_spec env pos index dec hdec.le ⟨q0, hq0, hq0lo, hq0hi⟩ as ⟨D0, hD0⟩
  have hpi : 0 ≤ pos.val * index.val := by positivity
  have hD0c := hD0; unfold IsCeil at hD0c; rw [ite_eq_left hP] at hD0c
  have hD0nn : 0 ≤ D0.val := by by_contra h; nlinarith
  by_cases hge : D0.val ≤ amount.val
  · obtain ⟨r, _, hrv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
      (v := amount.val - D0.val) (by omega) (by omega)
    have hsub := SorobanLeanAeneas.ResultLemmas.i128_checked_sub_some amount D0 r hrv.symm
    simp only [show amount >= D0 by simp [IScalar.le_equiv, hge], ↓reduceIte, lift, bind_ok,
      hsub, core.option.Option.unwrap_or_else, WP.spec_ok]
    intro D hD; obtain rfl := IsCeil.unique (by omega) hD hD0
    exact ⟨fun _ => ⟨trivial, by simp [hrv], by omega⟩, fun h => absurd h (by omega)⟩
  · simp only [show ¬ amount >= D0 by simp [IScalar.le_equiv]; omega, ↓reduceIte]
    have hAP : amount.val * (10^27 * 10^(27 - dec.val)) < pos.val * index.val := by
      nlinarith [mul_le_mul_of_nonneg_right (by omega : amount.val ≤ D0.val - 1) hP.le]
    have hq0c := hq0; unfold IsCeil at hq0c; rw [ite_eq_left (by norm_num)] at hq0c
    have hA0 : 0 ≤ amount.val * 10^(27 - dec.val) := by positivity
    have hAlt : amount.val * 10^(27 - dec.val) < 2^127 := by
      have := lt_of_mul_lt_mul_right (by nlinarith : amount.val * 10^(27 - dec.val) * 10^27 < q0 * 10^27) (by norm_num)
      omega
    obtain ⟨b, hb⟩ := exists_isFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val (by omega)
    have hbc := hb; unfold IsFloor at hbc; rw [ite_eq_left hidx] at hbc
    have hb0 : 0 ≤ b := by by_contra h; nlinarith
    have hbpos : b < pos.val := by
      by_contra h; nlinarith [mul_le_mul_of_nonneg_right (by omega : pos.val ≤ b) hidx.le]
    step with calculate_scaled_borrow_floor_spec env amount dec index hdec (by omega)
      ⟨by omega, hAlt⟩ ⟨b, hb, by omega, by omega⟩ as ⟨s, hs⟩
    have hsb : s.val = b := IsFloor.unique (by omega) hs hb
    intro D hD; obtain rfl := IsCeil.unique (by omega) hD hD0
    exact ⟨fun h => absurd h (by omega), fun _ => ⟨by simp, hs, by omega, by omega⟩⟩

theorem ray_min_spec (x y : Std.I128) :
    core.cmp.Ord.min.trait_default math.fp.Ray.Insts.CoreCmpOrd x y ⦃ r =>
      IScalar.val (ty := .I128) r = min x.val y.val ⦄ :=
  ordI128Newtype_min_spec (ordI128Newtype_lt_eq (po := math.fp.Ray.Insts.CoreCmpPartialOrdRay)
    (fun _ _ => by simp [math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp,
      math.fp.Ray.Insts.CoreCmpOrd.cmp])) x y

theorem ray_zero_val : IScalar.val (ty := .I128) math.fp.Ray.ZERO = 0 := by
  unfold math.fp.Ray.ZERO; simp

theorem resolve_net_settle_spec (env : Env) (amount ss ds si bi : Std.I128) (dec : Std.U32)
    (hdec : dec.val < 27) (hsi : 0 < si.val) (hbi : 0 < bi.val)
    (hss : 0 ≤ ss.val) (hds : 0 ≤ ds.val)
    (hfitS : ∃ q : Int, IsFloor (ss.val * si.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127)
    (hfitD : ∃ q : Int, IsCeil (ds.val * bi.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.resolve_net_settle env amount ss ds si bi dec ⦃ p => ∀ F D : Int,
      IsFloor (ss.val * si.val) (10^27 * 10^(27 - dec.val)) F →
      IsCeil (ds.val * bi.val) (10^27 * 10^(27 - dec.val)) D →
      (0 ≤ p.1.val ∧ p.1.val ≤ ss.val) ∧
      (0 ≤ p.2.1.val ∧ p.2.1.val ≤ ds.val) ∧
      0 ≤ p.2.2.val ∧
      (0 < p.2.2.val → p.2.2.val ≤ amount.val ∧ p.2.2.val ≤ F ∧ p.2.2.val ≤ D) ∧
      (p.2.2.val = 0 → p.1.val = 0 ∧ p.2.1.val = 0) ∧
      (0 < p.2.2.val → p.2.2.val = F → p.1 = ss) ∧
      (0 < p.2.2.val → p.2.2.val = D → p.2.1 = ds) ∧
      (0 < p.2.2.val → p.2.2.val < F →
        p.2.2.val * 10^(27 - dec.val) * 10^27 ≤ p.1.val * si.val) ∧
      (0 < p.2.2.val → p.2.2.val < D →
        p.2.1.val * bi.val ≤ p.2.2.val * 10^(27 - dec.val) * 10^27) ⦄ := by
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
  have hP : (0:Int) < 10^27 * 10^(27 - dec.val) := by positivity
  have hssb := SorobanLeanAeneas.ResultLemmas.i128_bounds ss
  have hdsb := SorobanLeanAeneas.ResultLemmas.i128_bounds ds
  obtain ⟨qS, hqS, hqSlo, hqShi⟩ := hfitS
  obtain ⟨qD, hqD, hqDlo, hqDhi⟩ := hfitD
  unfold rates.scaling.resolve_net_settle
  step with unscale_supply_floor_spec env ss si dec hdec.le (by positivity) ⟨qS, hqS, hqSlo, hqShi⟩ as ⟨F0, hF0⟩
  step with unscale_borrow_ceil_spec env ds bi dec hdec.le ⟨qD, hqD, hqDlo, hqDhi⟩ as ⟨D0, hD0⟩
  have hF0c := hF0; unfold IsFloor at hF0c; rw [ite_eq_left hP] at hF0c
  have hD0c := hD0; unfold IsCeil at hD0c; rw [ite_eq_left hP] at hD0c
  have hqSc := hqS; unfold IsFloor at hqSc; rw [ite_eq_left (by norm_num)] at hqSc
  have hqDc := hqD; unfold IsCeil at hqDc; rw [ite_eq_left (by norm_num)] at hqDc
  simp only [lift, bind_ok]
  generalize hi : core.cmp.impls.OrdI128.min amount F0 = i
  have hiv : i.val = min amount.val F0.val := by rw [← hi]; simp
  generalize hst : core.cmp.impls.OrdI128.min i D0 = st
  have hstv : st.val = min i.val D0.val := by rw [← hst]; simp
  by_cases hle : st.val ≤ 0
  · simp only [show st <= 0#i128 by simp [IScalar.le_equiv, hle], ↓reduceIte, WP.spec_ok]
    intro _ _ _ _; simp only [ray_zero_val, show (0#i128 : Std.I128).val = 0 by simp]
    exact ⟨le_refl _, hss, le_refl _, hds, le_refl _, by simp, by simp, by simp, by simp, by simp, by simp⟩
  · simp only [show ¬ st <= 0#i128 by simp [IScalar.le_equiv]; omega, ↓reduceIte]
    have hstB : st.val ≤ F0.val ∧ st.val ≤ D0.val ∧ st.val ≤ amount.val := ⟨by omega, by omega, by omega⟩
    have hA0 : 0 ≤ st.val * 10^(27 - dec.val) := mul_nonneg (by omega) hk.le
    have debt_side : ∀ (bs : Std.I128), (do
        if st = D0 then ok (bs, ds, st)
        else
          let r ← rates.scaling.calculate_scaled_borrow_floor env st dec bi
          let burned_debt ← core.cmp.Ord.min.trait_default math.fp.Ray.Insts.CoreCmpOrd r ds
          ok (bs, burned_debt, st)) ⦃ p => p.1 = bs ∧ p.2.2 = st ∧
            0 ≤ p.2.1.val ∧ p.2.1.val ≤ ds.val ∧
            (st.val = D0.val → p.2.1 = ds) ∧
            (st.val < D0.val → p.2.1.val * bi.val ≤ st.val * 10^(27 - dec.val) * 10^27) ⦄ := fun bs => by
      by_cases he : st = D0
      · simp only [he, ↓reduceIte, WP.spec_ok]
        exact ⟨trivial, trivial, hds, le_refl _, fun _ => trivial, fun h => absurd h (lt_irrefl _)⟩
      · simp only [he, ↓reduceIte]
        have hlt : st.val < D0.val := lt_of_le_of_ne hstB.2.1 fun h => he (IScalar.eq_of_val_eq h)
        have hsP : st.val * (10^27 * 10^(27 - dec.val)) < ds.val * bi.val := by
          nlinarith [mul_le_mul_of_nonneg_right (by omega : st.val ≤ D0.val - 1) hP.le]
        have hAlt : st.val * 10^(27 - dec.val) < 2^127 := by
          have := lt_of_mul_lt_mul_right (by nlinarith : st.val * 10^(27 - dec.val) * 10^27 < qD * 10^27) (by norm_num)
          omega
        obtain ⟨b, hb⟩ := exists_isFloor (st.val * 10^(27 - dec.val) * 10^27) bi.val (by omega)
        have hbc := hb; unfold IsFloor at hbc; rw [ite_eq_left hbi] at hbc
        have hb0 : 0 ≤ b := by by_contra h; nlinarith
        have hbds : b < ds.val := by
          by_contra h; nlinarith [mul_le_mul_of_nonneg_right (by omega : ds.val ≤ b) hbi.le]
        step with calculate_scaled_borrow_floor_spec env st dec bi hdec (by omega)
          ⟨by omega, hAlt⟩ ⟨b, hb, by omega, by omega⟩ as ⟨r, hr⟩
        have hrb : r.val = b := IsFloor.unique (by omega) hr hb
        step with ray_min_spec r ds as ⟨m, hm⟩
        exact ⟨by omega, by omega, fun h => absurd h (by omega), fun _ => by rw [hm, hrb, min_eq_left hbds.le]; exact hbc.1⟩
    by_cases heF : st = F0
    · simp only [heF, ↓reduceIte, bind_ok]; subst heF
      refine WP.spec_mono (debt_side ss) fun ⟨p1, p2, p3⟩ ⟨h1, h2, h3, h4, h5, h6⟩ F D hF hD => ?_
      simp only at h1 h2 h3 h4 h5 h6 ⊢; subst h1 h2
      obtain rfl := IsFloor.unique (by omega) hF hF0; obtain rfl := IsCeil.unique (by omega) hD hD0
      exact ⟨hss, le_refl _, h3, h4, by omega, fun _ => ⟨hstB.2.2, le_refl _, hstB.2.1⟩,
        fun h => absurd h (by omega), fun _ _ => rfl, fun _ => h5, fun _ h => absurd h (lt_irrefl _), fun _ => h6⟩
    · simp only [heF, ↓reduceIte]
      have hlt : st.val < F0.val := lt_of_le_of_ne hstB.1 fun h => heF (IScalar.eq_of_val_eq h)
      have hsP : st.val * (10^27 * 10^(27 - dec.val)) + 10^27 * 10^(27 - dec.val) ≤ ss.val * si.val := by
        nlinarith [mul_le_mul_of_nonneg_right (by omega : st.val ≤ F0.val - 1) hP.le]
      have hAlt : st.val * 10^(27 - dec.val) < 2^127 := by
        have := lt_of_mul_lt_mul_right (by nlinarith : st.val * 10^(27 - dec.val) * 10^27 < (qS + 1) * 10^27) (by norm_num)
        omega
      obtain ⟨c, hc⟩ := exists_isCeil (st.val * 10^(27 - dec.val) * 10^27) si.val (by omega)
      have hcc := hc; unfold IsCeil at hcc; rw [ite_eq_left hsi] at hcc
      have hc0 : 0 ≤ c := by by_contra h; nlinarith [mul_neg_of_neg_of_pos (by omega : c < 0) hsi, show 0 ≤ st.val * 10^(27 - dec.val) * 10^27 by positivity]
      have hcss : c ≤ ss.val := by
        by_contra h; nlinarith [mul_le_mul_of_nonneg_right (by omega : ss.val + 1 ≤ c) hsi.le]
      step with calculate_scaled_supply_ceil_spec env st dec si hdec (by omega)
        ⟨by omega, hAlt⟩ ⟨c, hc, by omega, by omega⟩ as ⟨r, hr⟩
      have hrc : r.val = c := IsCeil.unique (by omega) hr hc
      step with ray_min_spec r ss as ⟨m, hm⟩
      refine WP.spec_mono (debt_side m) fun ⟨p1, p2, p3⟩ ⟨h1, h2, h3, h4, h5, h6⟩ F D hF hD => ?_
      simp only at h1 h2 h3 h4 h5 h6 ⊢; subst h1 h2
      obtain rfl := IsFloor.unique (by omega) hF hF0; obtain rfl := IsCeil.unique (by omega) hD hD0
      exact ⟨by omega, by omega, h3, h4, by omega, fun _ => ⟨hstB.2.2, hstB.1, hstB.2.1⟩,
        fun h => absurd h (by omega), fun _ h => absurd h (by omega), fun _ => h5,
        fun _ _ => by rw [hm, hrc, min_eq_left hcss]; exact hcc.1, fun _ => h6⟩

end RatesAeneas.Proofs
