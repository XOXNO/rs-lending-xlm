-- Borrow/supply index accrual, supplier-rewards split, and reward shortfall (`rates::index`).
import RatesAeneas.Proofs.CurveBase

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

local notation "rv " r:max => IScalar.val (ty := IScalarTy.I128) r

theorem spec_bind_inv {α β : Type} {m : Result α} {k : α → Result β} {Q : β → Prop}
    (h : (Std.bind m k) ⦃ v => Q v ⦄) : m ⦃ v => k v ⦃ w => Q w ⦄ ⦄ := by
  cases m using Result.cases with
  | ret v => simpa using h
  | vis _ _ | div => simp at h

theorem max_borrow_index_val : rv constants.production.pool.MAX_BORROW_INDEX_RAY = 10^36 := by
  unfold constants.production.pool.MAX_BORROW_INDEX_RAY; simp

theorem max_supply_index_val : rv constants.production.pool.MAX_SUPPLY_INDEX_RAY = 10^36 := by
  unfold constants.production.pool.MAX_SUPPLY_INDEX_RAY; exact max_borrow_index_val

theorem update_borrow_index_spec (env : Env) (old f : math.fp.Ray)
    (ho : 0 ≤ rv old) (hoM : rv old ≤ 10^36) (hf : 0 ≤ rv f) (hfM : rv f ≤ 100 * 10^27) :
    rates.index.update_borrow_index env old f ⦃ n =>
      rv n ≤ 10^36 ∧ (10^27 ≤ rv f → rv old ≤ rv n) ∧
      (∀ q, IsHalfUp (rv old * rv f) (10^27) q → rv n = min q (10^36)) ⦄ := by
  unfold rates.index.update_borrow_index
  obtain ⟨q, hq⟩ := IsHalfUp.exists (rv old * rv f) (10^27) (by norm_num)
  have hqle : q ≤ 100 * 10^36 := by
    have hm : rv old * rv f ≤ 100 * 10^36 * 10^27 := by
      nlinarith [Int.mul_le_mul_of_nonneg_right hoM hf, Int.mul_le_mul_of_nonneg_left hfM (by norm_num : (0:Int) ≤ 10^36)]
    exact IsHalfUp.mono (by norm_num) hm hq (IsHalfUp.mul_self (100 * 10^36) (10^27) (by norm_num))
  step with ray_mul_spec env old f ho hf ⟨q, hq, by omega⟩ as ⟨n, hn⟩
  have hnq : rv n = q := IsHalfUp.unique (by norm_num) hn hq
  have hmono : 10^27 ≤ rv f → rv old ≤ q := fun h =>
    IsHalfUp.mono (by norm_num) (Int.mul_le_mul_of_nonneg_left h ho)
      (IsHalfUp.mul_self (rv old) (10^27) (by norm_num)) hq
  have uniq : ∀ q', IsHalfUp (rv old * rv f) (10^27) q' → q' = q := fun _ h => IsHalfUp.unique (by norm_num) h hq
  simp only [math.fp.Ray.raw, bind_ok]
  by_cases hc : n > constants.production.pool.MAX_BORROW_INDEX_RAY
  · have hc' : 10^36 < rv n := by simpa [IScalar.lt_equiv, max_borrow_index_val] using hc
    simp only [hc, ↓reduceIte, math.fp.Ray.from, core.convert.IntoFrom.into,
      core.convert.FromSame.from, bind_ok, WP.spec_ok, max_borrow_index_val]
    exact ⟨le_refl _, fun h => by have := hmono h; omega, fun q' h => by rw [uniq q' h]; omega⟩
  · have hc' : ¬ 10^36 < rv n := by simpa [IScalar.lt_equiv, max_borrow_index_val] using hc
    simp only [hc, ↓reduceIte, WP.spec_ok]
    exact ⟨by omega, fun h => by have := hmono h; omega, fun q' h => by rw [uniq q' h]; omega⟩

theorem quotient_is_negative_returns (x y d : Std.I128) :
    math.fp_core.quotient_is_negative x y d ⦃ _ => True ⦄ := by
  unfold math.fp_core.quotient_is_negative; split_ifs <;> simp

theorem mul_div_floor_saturating_returns (env : Env) (x y d : Std.I128) (hd : d.val ≠ 0) :
    math.fp_core.mul_div_floor_saturating env x y d ⦃ _ => True ⦄ :=
  WP.spec_mono (mul_div_floor_saturating_spec env x y d hd) fun _ _ => trivial

theorem ray_div_floor_saturating_returns (env : Env) (a b : math.fp.Ray) (hb : rv b ≠ 0) :
    math.fp.Ray.div_floor_saturating a env b ⦃ _ => True ⦄ := by
  unfold math.fp.Ray.div_floor_saturating
  step with mul_div_floor_saturating_returns env a constants.production.shared.RAY b hb as ⟨_⟩

theorem ray_ord_min_spec (x y : math.fp.Ray) :
    core.cmp.Ord.min.trait_default math.fp.Ray.Insts.CoreCmpOrd x y ⦃ r => rv r = min (rv x) (rv y) ⦄ :=
  ordI128Newtype_min_spec ray_lt_eq x y

theorem ray_ord_max_spec (x y : math.fp.Ray) :
    core.cmp.Ord.max.trait_default math.fp.Ray.Insts.CoreCmpOrd x y ⦃ r => rv r = max (rv x) (rv y) ⦄ :=
  ordI128Newtype_max_spec ray_lt_eq x y

theorem update_supply_index_spec (env : Env) (s old rw : math.fp.Ray)
    (hs : 0 ≤ rv s) (ho : 0 ≤ rv old) (hr : 0 ≤ rv rw)
    (hfit : ∀ t, IsHalfUp (rv s * rv old) (10^27) t → t + rv rw < 2^127) :
    rates.index.update_supply_index env s old rw ⦃ n =>
      rv n = rv old ∨ (min (rv old) (10^36) ≤ rv n ∧ rv n ≤ 10^36) ⦄ := by
  unfold rates.index.update_supply_index
  simp only [ray_eq_eq, bind_ok, ray_zero_val_hu]
  by_cases h1 : rv s = 0; · simp [h1]
  simp only [h1, decide_false, Bool.false_eq_true, ↓reduceIte]
  by_cases h2 : rv rw = 0; · simp [h2]
  simp only [h2, decide_false, Bool.false_eq_true, ↓reduceIte]
  obtain ⟨t, ht⟩ := IsHalfUp.exists (rv s * rv old) (10^27) (by norm_num)
  have ht0 := IsHalfUp.nonneg (by norm_num) (Int.mul_nonneg hs ho) ht
  have htf := hfit t ht
  step with ray_mul_spec env s old hs ho ⟨t, ht, by omega⟩ as ⟨v, hv⟩
  have hvt : rv v = t := IsHalfUp.unique (by norm_num) hv ht
  by_cases h3 : rv v = 0; · simp [h3]
  simp only [h3, decide_false, Bool.false_eq_true, ↓reduceIte]
  step with ray_checked_add_spec env v rw (by omega) as ⟨nv, _⟩
  step with ray_div_floor_saturating_returns env nv s h1 as ⟨g⟩
  simp only [math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from, bind_ok]
  step with ray_ord_min_spec g constants.production.pool.MAX_SUPPLY_INDEX_RAY as ⟨m1, hm1⟩
  step with ray_ord_min_spec old constants.production.pool.MAX_SUPPLY_INDEX_RAY as ⟨m2, hm2⟩
  refine WP.spec_mono (ray_ord_max_spec m1 m2) fun n hn => Or.inr ?_
  rw [max_supply_index_val] at hm1 hm2; rw [hn, hm1, hm2]
  exact ⟨le_max_right _ _, max_le (min_le_right _ _) (min_le_right _ _)⟩

theorem update_supply_index_monotone (env : Env) (s old rw : math.fp.Ray)
    (hs : 0 ≤ rv s) (ho : 0 ≤ rv old) (hoM : rv old ≤ 10^36) (hr : 0 ≤ rv rw)
    (hfit : ∀ t, IsHalfUp (rv s * rv old) (10^27) t → t + rv rw < 2^127) :
    rates.index.update_supply_index env s old rw ⦃ n => rv old ≤ rv n ∧ rv n ≤ 10^36 ⦄ :=
  WP.spec_mono (update_supply_index_spec env s old rw hs ho hr hfit) fun _ h =>
    h.elim (fun he => ⟨he.ge, he ▸ hoM⟩) fun ⟨h1, h2⟩ => ⟨min_eq_left hoM ▸ h1, h2⟩

theorem calculate_supplier_rewards_spec (env : Env) (p : types.MarketParams)
    (b ni oi : math.fp.Ray) (hb : 0 ≤ rv b) (ho : 0 ≤ rv oi) (hon : rv oi ≤ rv ni)
    (hrf : 0 ≤ rv p.reserve_factor ∧ rv p.reserve_factor ≤ 10000)
    (hfit : ∀ t, IsHalfUp (rv b * rv ni) (10^27) t → t < 2^127) :
    rates.index.calculate_supplier_rewards env p b ni oi ⦃ sr fee =>
      0 ≤ rv sr ∧ 0 ≤ rv fee ∧
      ∃ od nd, IsHalfUp (rv b * rv oi) (10^27) od ∧ IsHalfUp (rv b * rv ni) (10^27) nd ∧
        rv sr + rv fee = nd - od ∧ IsHalfUp ((nd - od) * rv p.reserve_factor) 10000 (rv fee) ⦄ := by
  unfold rates.index.calculate_supplier_rewards
  obtain ⟨nd, hnd⟩ := IsHalfUp.exists (rv b * rv ni) (10^27) (by norm_num)
  obtain ⟨od, hod⟩ := IsHalfUp.exists (rv b * rv oi) (10^27) (by norm_num)
  have hle : od ≤ nd := IsHalfUp.mono (by norm_num) (Int.mul_le_mul_of_nonneg_left hon hb) hod hnd
  have hod0 := IsHalfUp.nonneg (by norm_num) (Int.mul_nonneg hb ho) hod
  have hndf := hfit nd hnd
  step with ray_mul_spec env b oi hb ho ⟨od, hod, by omega⟩ as ⟨o, hoo⟩
  have hov : rv o = od := IsHalfUp.unique (by norm_num) hoo hod
  step with ray_mul_spec env b ni hb (by omega) ⟨nd, hnd, hndf⟩ as ⟨n, hn⟩
  have hnv : rv n = nd := IsHalfUp.unique (by norm_num) hn hnd
  step with ray_checked_sub_spec env n o (by omega) (by omega) as ⟨a, ha⟩
  step with bps_apply_to_ray_spec env p.reserve_factor a hrf (by omega) as ⟨f, hf, hf0, hfa⟩
  step with ray_checked_sub_spec env a f hf0 hfa as ⟨r, hr⟩
  exact ⟨by omega, hf0, od, nd, hod, hnd, by omega, by rwa [← hov, ← hnv, ← ha]⟩

theorem ray_checked_sub_returns (env : Env) (a b : math.fp.Ray)
    (h : math.fp.Ray.checked_sub a env b ⦃ _ => True ⦄) : 0 ≤ rv b ∧ rv b ≤ rv a := by
  by_contra hc; exact ray_checked_sub_aborts env a b (by omega) h

theorem supply_index_reward_shortfall_spec (env : Env) (s oi ni rw : math.fp.Ray)
    (hret : rates.index.supply_index_reward_shortfall env s oi ni rw ⦃ _ => True ⦄) :
    rates.index.supply_index_reward_shortfall env s oi ni rw ⦃ r => 0 ≤ rv r ∧ rv r ≤ rv rw ⦄ := by
  unfold rates.index.supply_index_reward_shortfall at hret ⊢
  obtain ⟨r1, h1, hk1⟩ := spec_imp_eq_ok (spec_bind_inv hret); rw [h1]; simp only [bind_ok]
  obtain ⟨r2, h2, hk2⟩ := spec_imp_eq_ok (spec_bind_inv hk1); rw [h2]; simp only [bind_ok]
  obtain ⟨d, h3, hk3⟩ := spec_imp_eq_ok (spec_bind_inv hk2)
  rw [h3]; simp only [bind_ok]
  have he := ray_checked_sub_returns env rw d hk3
  exact WP.spec_mono (ray_checked_sub_spec env rw d he.1 he.2) fun _ _ => by omega

end RatesAeneas.Proofs
