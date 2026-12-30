import ControllerAeneas.Proofs.Repayment
import ControllerAeneas.Proofs.Seizure
import ControllerAeneas.Proofs.Apply
import SorobanLeanAeneas.ResultLemmas

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace ControllerAeneas.Proofs

theorem sz_isHalfUp_huD (n d : Int) (hd : 0 < d) : IsHalfUp n d (huD n d) := by
  obtain ⟨q, hq⟩ := IsHalfUp.exists n d hd; rwa [← isHalfUp_eq hd hq]

theorem sz_isFloor_div (n d : Int) (hd : 0 < d) : IsFloor n d (n / d) := by
  obtain ⟨q, hq⟩ := isFloor_exists n d hd; rwa [← isFloor_eq hd hq]

theorem sz_isCeil_clD (n d : Int) (hd : 0 < d) : IsCeil n d (clD n d) := by
  obtain ⟨q, hq⟩ := isCeil_exists n d hd; rwa [← isCeil_eq hd hq]

theorem sz_huD_bounds (n d : Int) (hd : 0 < d) :
    2 * (huD n d) * d ≤ 2 * n + d ∧ 2 * n + d < 2 * (huD n d) * d + 2 * d :=
  sz_isHalfUp_huD n d hd

theorem sz_div_bounds (n d : Int) (hd : 0 < d) : (n / d) * d ≤ n ∧ n < (n / d) * d + d :=
  (isFloor_pos hd).mp (sz_isFloor_div n d hd)

theorem sz_clD_bounds (n d : Int) (hd : 0 < d) : n ≤ (clD n d) * d ∧ (clD n d) * d < n + d :=
  (isCeil_pos hd).mp (sz_isCeil_clD n d hd)

theorem sz_huD_nonneg (n d : Int) (hd : 0 < d) (hn : 0 ≤ n) : 0 ≤ huD n d :=
  IsHalfUp.nonneg hd hn (sz_isHalfUp_huD n d hd)

theorem sz_div_nonneg (n d : Int) (hd : 0 < d) (hn : 0 ≤ n) : 0 ≤ n / d :=
  Int.ediv_nonneg hn hd.le

theorem sz_clD_nonneg (n d : Int) (hd : 0 < d) (hn : 0 ≤ n) : 0 ≤ clD n d := by
  by_contra h; linarith [(sz_clD_bounds n d hd).1, mul_neg_of_neg_of_pos (by omega : clD n d < 0) hd]

theorem sz_huD_le_of (n d c : Int) (hd : 0 < d) (h : n ≤ c * d) : huD n d ≤ c :=
  IsHalfUp.le_of hd (sz_isHalfUp_huD n d hd) h

theorem sz_div_le_of (n d c : Int) (hd : 0 < d) (h : n ≤ c * d) : n / d ≤ c :=
  IsFloor.le_of hd (sz_isFloor_div n d hd) h

theorem sz_wad_one_val : (math.fp.Wad.ONE : Std.I128).val = 10^18 := by
  unfold math.fp.Wad.ONE; exact WAD_val

theorem sz_wad_zero_val : (math.fp.Wad.ZERO : Std.I128).val = 0 := by
  unfold math.fp.Wad.ZERO; rfl

theorem sz_ray_zero_val : (math.fp.Ray.ZERO : Std.I128).val = 0 := by
  unfold math.fp.Ray.ZERO; rfl

theorem sz_min_dec_val : (constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS).val = 3 := by
  unfold constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS; rfl

theorem sz_ray_div_wad :
    constants.production.shared.RAY / constants.production.shared.WAD ⦃ r => r.val = 10^9 ⦄ := by
  have h1 := RAY_val; have h2 := WAD_val; step as ⟨r, hr⟩; rw [hr, h1, h2]; norm_num

theorem sz_wad_to_ray_saturating_val (env : Env) (w : math.fp.Wad) (hw : 0 ≤ w.val) :
    math.fp.Wad.to_ray_saturating w env ⦃ r => r.val = min (w.val * 10^9) (2^127 - 1) ⦄ := by
  unfold math.fp.Wad.to_ray_saturating
  step with mul_div_floor_saturating_spec env w constants.production.shared.RAY
    constants.production.shared.WAD (by rw [WAD_val]; norm_num) as ⟨r, hr⟩
  rw [hr (w.val * 10^9) (by
    rw [RAY_val, WAD_val]; unfold IsFloor; simp only [ite_eq_left (by norm_num : (0 : Int) < 10^18)]
    constructor <;> nlinarith)]
  have : 0 ≤ w.val * 10^9 := by positivity
  omega

@[simp] theorem sz_ray_le (a b : math.fp.Ray) :
    core.cmp.PartialOrd.le.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay a b
      = ok (decide (a.val ≤ b.val)) := by
  simp only [core.cmp.PartialOrd.le.trait_default, core.cmp.PartialOrd.le.default,
    core.cmp.PartialOrd.le_body, math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp,
    math.fp.Ray.Insts.CoreCmpOrd.cmp, core.cmp.impls.OrdI128.cmp, bind_ok]
  rcases lt_trichotomy a.val b.val with h | h | h
  · simp [compare_lt_iff_lt.mpr h, h.le]
  · simp [compare_eq_iff_eq.mpr h, h.le]
  · simp [compare_gt_iff_gt.mpr h, not_le.mpr h]

@[simp] theorem sz_ray_min (a b : math.fp.Ray) :
    core.cmp.Ord.min.trait_default math.fp.Ray.Insts.CoreCmpOrd a b
      = ok (if b.val < a.val then b else a) := by
  simp only [core.cmp.Ord.min.trait_default, core.cmp.Ord.min.default, core.cmp.Ord.min_body,
    core.cmp.PartialOrd.lt.default, core.cmp.PartialOrd.lt_body,
    math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp, math.fp.Ray.Insts.CoreCmpOrd.cmp,
    core.cmp.impls.OrdI128.cmp, bind_ok]
  by_cases h : b.val < a.val
  · simp [compare_lt_iff_lt.mpr h]; omega
  · simp [compare_lt_iff_lt, h]

@[simp] theorem sz_ray_eq (a b : math.fp.Ray) :
    math.fp.Ray.Insts.CoreCmpPartialEqRay.eq a b = ok (decide (a.val = b.val)) := by
  simp only [math.fp.Ray.Insts.CoreCmpPartialEqRay.eq]
  by_cases h : a = b
  · subst h; simp
  · simp [h, show a.val ≠ b.val from fun e => h (IScalar.eq_of_val_eq e)]

theorem sz_i128_min_val (a b : Std.I128) :
    (core.cmp.impls.OrdI128.min a b).val = min a.val b.val := by simp

theorem sz_ray_mul_val (env : Env) (a b : math.fp.Ray) (ha : 0 ≤ a.val) (hb : 0 ≤ b.val)
    (hfit : huD (a.val * b.val) (10^27) < 2^127) :
    math.fp.Ray.mul a env b ⦃ r => r.val = huD (a.val * b.val) (10^27) ⦄ := by
  unfold math.fp.Ray.mul
  step with mul_div_half_up_spec env a b constants.production.shared.RAY ha hb
    (by rw [RAY_val]; norm_num) ⟨_, by rw [RAY_val]; exact sz_isHalfUp_huD _ _ (by norm_num), hfit⟩ as ⟨q, hq⟩
  rw [RAY_val] at hq; exact isHalfUp_eq (by norm_num) hq

theorem sz_wad_mul_val (env : Env) (a b : math.fp.Wad) (ha : 0 ≤ a.val) (hb : 0 ≤ b.val)
    (hfit : huD (a.val * b.val) (10^18) < 2^127) :
    math.fp.Wad.mul a env b ⦃ r => r.val = huD (a.val * b.val) (10^18) ⦄ := by
  unfold math.fp.Wad.mul
  step with mul_div_half_up_spec env a b constants.production.shared.WAD ha hb
    (by rw [WAD_val]; norm_num) ⟨_, by rw [WAD_val]; exact sz_isHalfUp_huD _ _ (by norm_num), hfit⟩ as ⟨q, hq⟩
  rw [WAD_val] at hq; exact isHalfUp_eq (by norm_num) hq

theorem sz_wad_div_val (env : Env) (a b : math.fp.Wad) (ha : 0 ≤ a.val) (hb : 0 < b.val)
    (hfit : huD (a.val * 10^18) b.val < 2^127) :
    math.fp.Wad.div a env b ⦃ r => r.val = huD (a.val * 10^18) b.val ⦄ := by
  unfold math.fp.Wad.div
  step with mul_div_half_up_spec env a constants.production.shared.WAD b ha
    (by rw [WAD_val]; norm_num) hb ⟨_, by rw [WAD_val]; exact sz_isHalfUp_huD _ _ hb, hfit⟩ as ⟨q, hq⟩
  rw [WAD_val] at hq; exact isHalfUp_eq hb hq

theorem sz_wad_div_floor_val (env : Env) (a b : math.fp.Wad) (hb : 0 < b.val)
    (hfit : -2^127 ≤ a.val * 10^18 / b.val ∧ a.val * 10^18 / b.val < 2^127) :
    math.fp.Wad.div_floor a env b ⦃ r => r.val = a.val * 10^18 / b.val ⦄ := by
  unfold math.fp.Wad.div_floor
  step with mul_div_floor_spec env a constants.production.shared.WAD b (by omega)
    ⟨_, by rw [WAD_val]; exact sz_isFloor_div _ _ hb, hfit.1, hfit.2⟩ as ⟨q, hq⟩
  rw [WAD_val] at hq; exact isFloor_eq hb hq

theorem sz_ray_div_floor_val (env : Env) (a b : math.fp.Ray) (hb : 0 < b.val)
    (hfit : -2^127 ≤ a.val * 10^27 / b.val ∧ a.val * 10^27 / b.val < 2^127) :
    math.fp.Ray.div_floor a env b ⦃ r => r.val = a.val * 10^27 / b.val ⦄ := by
  step with ray_div_floor_spec env a b (by omega) ⟨_, sz_isFloor_div _ _ hb, hfit.1, hfit.2⟩ as ⟨q, hq⟩
  exact isFloor_eq hb hq

theorem sz_to_asset_floor_val (env : Env) (a : math.fp.Ray) (dec : Std.U32)
    (hdec : dec.val ≤ 27) (ha : 0 ≤ a.val) :
    math.fp.Ray.to_asset_floor a env dec ⦃ r => r.val = a.val / 10^(27 - dec.val) ⦄ := by
  step with ray_to_asset_floor_spec env a dec hdec as ⟨r, hr, _⟩
  exact isFloor_eq (by positivity) (hr ha)

theorem sz_to_asset_ceil_val (env : Env) (a : math.fp.Ray) (dec : Std.U32) (hdec : dec.val ≤ 27) :
    math.fp.Ray.to_asset_ceil a env dec ⦃ r => r.val = clD a.val (10^(27 - dec.val)) ⦄ := by
  step with ray_to_asset_ceil_spec env a dec hdec as ⟨r, hr⟩
  exact isCeil_eq (by positivity) hr

theorem sz_to_wad_val (env : Env) (a : math.fp.Ray) (ha : 0 ≤ a.val) :
    math.fp.Ray.to_wad a env ⦃ r => r.val = huD a.val (10^9) ⦄ := by
  step with to_wad_spec env a ha as ⟨r, hr⟩
  exact isHalfUp_eq (by norm_num) hr

theorem sz_sat_mul_val (a b : Std.I128) (h : 0 ≤ a.val * b.val) :
    core.num.I128.saturating_mul a b ⦃ r => r.val = min (a.val * b.val) (2^127 - 1) ⦄ := by
  unfold core.num.I128.saturating_mul IScalar.tryMk
  have e : max (-2^127) (min (2^127 - 1) (a.val * b.val)) = min (a.val * b.val) (2^127 - 1) := by
    rw [min_comm]; exact max_eq_right (le_trans (by norm_num : (-2^127 : Int) ≤ 0) (le_min h (by norm_num)))
  obtain ⟨y, hy, hyv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
    (v := min (a.val * b.val) (2^127 - 1))
    (le_trans (by norm_num : (-2^127 : Int) ≤ 0) (le_min h (by norm_num)))
    (lt_of_le_of_lt (min_le_right _ _) (by norm_num))
  rw [e, hy]; simp [Result.ofOption, hyv]

theorem sz_apply_to_ray_val (env : Env) (f : math.fp.Bps) (v : math.fp.Ray)
    (hf0 : 0 ≤ f.val) (hf : f.val ≤ 10^4) (hv : 0 ≤ v.val) :
    math.fp.Bps.apply_to_ray f env v ⦃ r => r.val = huD (v.val * f.val) (10^4) ∧
      0 ≤ r.val ∧ r.val ≤ v.val ⦄ := by
  unfold math.fp.Bps.apply_to_ray math.fp.Ray.raw
  have hvb := SorobanLeanAeneas.ResultLemmas.i128_bounds v
  have hq := sz_isHalfUp_huD (v.val * f.val) (10^4) (by norm_num)
  have hle := IsHalfUp.le_of_ratio_le_one (by norm_num) hv hf0 hf hq
  simp only [bind_ok]
  step with mul_div_half_up_spec env v f constants.production.shared.BPS hv hf0
    (by rw [BPS_val]; norm_num) ⟨_, by rw [BPS_val]; exact hq, by omega⟩ as ⟨q, hq'⟩
  rw [BPS_val] at hq'; have e := isHalfUp_eq (by norm_num) hq'
  exact ⟨e, by omega, by omega⟩

theorem sz_ray_checked_sub_val (env : Env) (a b : math.fp.Ray) (hb : 0 ≤ b.val) (hab : b.val ≤ a.val) :
    math.fp.Ray.checked_sub a env b ⦃ r => r.val = a.val - b.val ⦄ := by
  unfold math.fp.Ray.checked_sub; step with checked_sub_nonneg_spec env a b hb hab as ⟨c, hc⟩; exact hc

theorem sz_wad_checked_sub_val (env : Env) (a b : math.fp.Wad) (hb : 0 ≤ b.val) (hab : b.val ≤ a.val) :
    math.fp.Wad.checked_sub a env b ⦃ r => r.val = a.val - b.val ⦄ := by
  unfold math.fp.Wad.checked_sub; step with checked_sub_nonneg_spec env a b hb hab as ⟨c, hc⟩; exact hc

theorem sz_wad_checked_add_val (env : Env) (a b : math.fp.Wad)
    (h : -2^127 ≤ a.val + b.val ∧ a.val + b.val < 2^127) :
    math.fp.Wad.checked_add a env b ⦃ r => r.val = a.val + b.val ⦄ := by
  unfold math.fp.Wad.checked_add; step with checked_add_raw_spec env a b h as ⟨c, hc⟩; exact hc

theorem sz_isHalfAway_zero (a D : Int) (hD : 0 < D) (h : 2 * |a| < D) : IsHalfAway a D 0 := by
  unfold IsHalfAway IsHalfUp
  split <;> rename_i ha
  · rw [abs_of_nonneg ha] at h; constructor <;> nlinarith
  · rw [abs_of_neg (by omega)] at h; constructor <;> nlinarith

private theorem tryMk_u32_diff {n : Nat} (h : n < 2^32) :
    ∃ k : Std.U32, UScalar.tryMk .U32 n = ok k ∧ k.val = n := by
  have hk := UScalar.tryMkOpt_eq .U32 n
  cases hko : UScalar.tryMkOpt .U32 n with
  | none => exfalso; rw [hko] at hk; exact hk (by simp [UScalar.inBounds, UScalarTy.numBits]; omega)
  | some k => rw [hko] at hk; exact ⟨k, by simp [UScalar.tryMk, hko, Result.ofOption], hk.1⟩

theorem sz_rescale_half_up_down_spec (env : Env) (a : Std.I128) (fromD toD : Std.U32)
    (h : toD.val < fromD.val) :
    math.fp_core.rescale_half_up env a fromD toD ⦃ q =>
      IsHalfAway a.val (10 ^ (fromD.val - toD.val)) q.val ⦄ := by
  unfold math.fp_core.rescale_half_up math.fp_core.rescale
  have hne : ¬ (fromD = toD) := fun he => by rw [he] at h; omega
  have hgt : ¬ (toD > fromD) := by simp only [gt_iff_lt, UScalar.lt_equiv]; omega
  simp only [hne, hgt, ↓reduceIte, core.num.U32.abs_diff, show ¬ (fromD.val ≤ toD.val) by omega]
  have hab := SorobanLeanAeneas.ResultLemmas.i128_bounds a
  have hfb := SorobanLeanAeneas.ResultLemmas.u32_bounds fromD
  obtain ⟨k, hkOk, hkv⟩ := tryMk_u32_diff (n := fromD.val - toD.val) (by omega)
  rw [hkOk]; simp only [bind_ok, core.num.I128.checked_pow, show (10#i128).val = 10 by simp]
  have hxv : (10 : Int) ^ k.val = 10 ^ (fromD.val - toD.val) := by rw [hkv]
  generalize hx : (10 : Int) ^ k.val = x at hxv ⊢
  have hxpos : 0 < x := by rw [hxv]; positivity
  have hp := IScalar.tryMkOpt_eq .I128 x
  cases hpo : IScalar.tryMkOpt .I128 x with
  | none =>
    rw [hpo] at hp
    simp only [math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128.call]
    simp only [IScalar.inBounds, IScalarTy.numBits] at hp
    have hbig0 : 2^127 ≤ x := by by_contra h'; exact hp ⟨by omega, by omega⟩
    have hbig : 2^128 < x := by
      rw [hxv] at hbig0 ⊢
      by_cases hn : fromD.val - toD.val ≤ 38
      · have := pow_le_pow_right₀ (by norm_num : (1 : Int) ≤ 10) hn; norm_num at this hbig0; omega
      · have := pow_le_pow_right₀ (by norm_num : (1 : Int) ≤ 10) (by omega : 39 ≤ fromD.val - toD.val)
        norm_num at this ⊢; omega
    rw [← hxv]
    show (ok 0#i128 : Result Std.I128) ⦃ q => IsHalfAway a.val x q.val ⦄
    simp only [WP.spec_ok, show (IScalar.val (ty := .I128) 0#i128) = 0 by simp]
    have : |a.val| ≤ 2^127 := abs_le.mpr ⟨by omega, by omega⟩
    exact sz_isHalfAway_zero _ _ hxpos (by linarith)
  | some f =>
    rw [hpo] at hp
    simp only [math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128.call]
    exact WP.spec_mono (div_by_int_half_up_spec env a f (by rw [hp.1]; exact hxpos)) fun q hq => by rwa [← hxv, ← hp.1]

theorem sz_to_asset_val (env : Env) (r : math.fp.Ray) (dec : Std.U32) (hdec : dec.val < 27)
    (hr : 0 ≤ r.val) :
    math.fp.Ray.to_asset r env dec ⦃ q => q.val = huD r.val (10 ^ (27 - dec.val)) ⦄ := by
  unfold math.fp.Ray.to_asset; rw [RAY_DECIMALS_eq]
  refine WP.spec_mono (sz_rescale_half_up_down_spec env r 27#u32 dec (by simpa using hdec)) fun q hq => ?_
  unfold IsHalfAway at hq; rw [ite_eq_left hr] at hq
  simpa using isHalfUp_eq (by positivity) hq

theorem sz_from_asset_val (env : Env) (amount : Std.I128) (dec : Std.U32) (hdec : dec.val < 27)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127) :
    math.fp.Ray.from_asset env amount dec ⦃ r =>
      IScalar.val (ty := .I128) r = amount.val * 10^(27 - dec.val) ⦄ := by
  unfold math.fp.Ray.from_asset math.fp_core.rescale_half_up math.fp_core.rescale
  rw [RAY_DECIMALS_eq]
  have hne : ¬ (dec = 27#u32) := fun h => by rw [h] at hdec; simp at hdec
  have hgt : (27#u32 > dec) := by simpa [gt_iff_lt, UScalar.lt_equiv] using hdec
  simp only [hne, hgt, ↓reduceIte, core.num.U32.abs_diff, show (27#u32).val = 27 by simp,
    show dec.val ≤ 27 by omega]
  obtain ⟨k, hkOk, hkv⟩ := tryMk_u32_diff (n := 27 - dec.val) (by omega)
  rw [hkOk]; simp only [bind_ok, core.num.I128.checked_pow, show (10#i128).val = 10 by simp, hkv]
  have hpow : (10 : Int) ^ (27 - dec.val) ≤ 10 ^ 27 := pow_le_pow_right₀ (by norm_num) (by omega)
  have hpos : 0 < (10 : Int) ^ (27 - dec.val) := by positivity
  obtain ⟨f, hpo, hfv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
    (v := 10 ^ (27 - dec.val)) (by linarith) (by linarith)
  obtain ⟨r, _, hrv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
    (v := amount.val * 10 ^ (27 - dec.val)) hA.1 hA.2
  rw [hpo]; simp only [bind_ok, core.option.Option.and_then,
    math.fp_core.rescale.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once]
  rw [SorobanLeanAeneas.ResultLemmas.i128_checked_mul_some amount f r (by rw [hfv, hrv])]
  simp [core.option.Option.unwrap_or_else, hrv]

theorem sz_resolve_withdrawal_val (env : Env) (amount pos index : Std.I128) (dec : Std.U32)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hpos : 0 ≤ pos.val) (hamt : 0 ≤ amount.val)
    (hfit : huD (pos.val * index.val) (10^27) < 2^127) :
    rates.scaling.resolve_withdrawal env amount pos index dec ⦃ p =>
      p.2.val = (if huD (huD (pos.val * index.val) (10^27)) (10^(27 - dec.val)) ≤ amount.val
        then pos.val * index.val / 10^27 / 10^(27 - dec.val) else amount.val) ∧
      0 ≤ p.2.val ∧ p.2.val ≤ amount.val ∧
      p.2.val * 10^(27 - dec.val) ≤ pos.val * index.val / 10^27 ⦄ := by
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
  have hN : 0 ≤ pos.val * index.val := mul_nonneg hpos hidx.le
  unfold rates.scaling.resolve_withdrawal rates.scaling.unscale_supply rates.scaling.scaled_to_original
  step with sz_ray_mul_val env pos index hpos hidx.le hfit as ⟨r0, hr0⟩
  have hr0nn : 0 ≤ r0.val := by rw [hr0]; exact sz_huD_nonneg _ _ (by norm_num) hN
  step with sz_to_asset_val env r0 dec hdec hr0nn as ⟨H0, hH0⟩
  have h6 := sz_huD_bounds (pos.val * index.val) (10^27) (by norm_num)
  have h7 := sz_div_bounds (pos.val * index.val) (10^27) (by norm_num)
  step with unscale_supply_floor_spec env pos index dec hpos hidx.le hdec (by nlinarith) as ⟨F0, m, hm, hF0⟩
  have hF0e : F0.val = pos.val * index.val / 10^27 / 10^(27 - dec.val) := by
    rw [isFloor_eq hk hF0, isFloor_eq (by norm_num) hm]
  have hF0b := sz_div_bounds (pos.val * index.val / 10^27) (10^(27 - dec.val)) hk
  rw [← hF0e] at hF0b
  have hF0nn : 0 ≤ F0.val := by rw [hF0e]; exact sz_div_nonneg _ _ hk (sz_div_nonneg _ _ (by norm_num) hN)
  have h3 := sz_huD_bounds r0.val (10^(27 - dec.val)) hk
  rw [← hH0] at h3
  have hFH : F0.val ≤ H0.val := by
    by_contra h
    have : pos.val * index.val / 10^27 ≤ r0.val := by
      rw [hr0]; by_contra hc
      nlinarith [mul_le_mul_of_nonneg_right (by omega : huD (pos.val * index.val) (10^27) + 1 ≤
        pos.val * index.val / 10^27) (by norm_num : (0 : Int) ≤ 10^27)]
    nlinarith [mul_le_mul_of_nonneg_right (by omega : H0.val + 1 ≤ F0.val) hk.le]
  by_cases hge : H0.val ≤ amount.val
  · simp only [show amount >= H0 by simp [IScalar.le_equiv]; omega, ↓reduceIte, WP.spec_ok]
    rw [← hr0, ← hH0, ite_eq_left hge, ← hF0e]; exact ⟨rfl, hF0nn, by omega, hF0b.1⟩
  · simp only [show ¬ (amount >= H0) by simp [IScalar.le_equiv]; omega, ↓reduceIte]
    have h4 := mul_le_mul_of_nonneg_right (by omega : amount.val + 1 ≤ H0.val) hk.le
    have h5 : 2 * (amount.val * 10^(27 - dec.val)) + 10^(27 - dec.val) ≤ 2 * r0.val := by nlinarith
    have hAF : amount.val * 10^(27 - dec.val) ≤ pos.val * index.val / 10^27 := by
      rw [← hr0] at h6; by_contra h
      nlinarith [mul_le_mul_of_nonneg_right (by omega : pos.val * index.val / 10^27 + 1 ≤
          amount.val * 10^(27 - dec.val)) (by norm_num : (0 : Int) ≤ 10^27),
        mul_le_mul_of_nonneg_right h5 (by norm_num : (0 : Int) ≤ 10^27)]
    have hrb := SorobanLeanAeneas.ResultLemmas.i128_bounds r0
    have hA0 : 0 ≤ amount.val * 10^(27 - dec.val) := mul_nonneg hamt hk.le
    unfold rates.scaling.calculate_scaled_supply_ceil
    step with sz_from_asset_val env amount dec hdec ⟨by nlinarith, by nlinarith⟩ as ⟨a1, ha1⟩
    obtain ⟨c, hc⟩ := isCeil_exists (a1.val * 10^27) index.val hidx
    have hcc := (isCeil_pos hidx).mp hc
    have hcpos : c ≤ pos.val := by
      by_contra h
      nlinarith [mul_le_mul_of_nonneg_right (by omega : pos.val + 1 ≤ c) hidx.le,
        show a1.val * 10^27 ≤ pos.val * index.val by
          rw [ha1]; nlinarith [mul_le_mul_of_nonneg_right hAF (by norm_num : (0 : Int) ≤ 10^27)]]
    have hc0 : 0 ≤ c := by
      by_contra h; linarith [hcc.1, mul_neg_of_neg_of_pos (by omega : c < 0) hidx,
        show 0 ≤ a1.val * 10^27 by rw [ha1]; positivity]
    have hposb := SorobanLeanAeneas.ResultLemmas.i128_bounds pos
    step with ray_div_ceil_spec env a1 index (by omega) ⟨c, hc, by omega, by omega⟩ as ⟨s, _⟩
    rw [← hr0, ← hH0, ite_eq_right hge]; exact ⟨rfl, hamt, le_refl _, hAF⟩

end ControllerAeneas.Proofs
