import ControllerAeneas.Proofs.Repayment
import ControllerAeneas.Proofs.Sum
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
set_option maxRecDepth 20000
set_option maxHeartbeats 2000000
namespace ControllerAeneas.Proofs
theorem rp_wad_val : (constants.production.shared.WAD : Std.I128).val = 10^18 := WAD_val
theorem rp_zero_val : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
theorem rp_one_val : (math.fp.Wad.ONE : Std.I128).val = 10^18 := by unfold math.fp.Wad.ONE; exact WAD_val
theorem rp_div_floor_spec (env : Env) (a b : math.fp.Wad) (ha : 0 ≤ a.val) (hb : 0 < b.val)
    (hfit : a.val * 10^18 < 2^127 * b.val) :
    math.fp.Wad.div_floor a env b ⦃ q => IsFloor (a.val * 10^18) b.val q.val ⦄ := by
  unfold math.fp.Wad.div_floor
  obtain ⟨q, hq⟩ := isFloor_exists (a.val * 10^18) b.val hb
  have hq0 : 0 ≤ q := IsFloor.nonneg_of hb hq (by positivity)
  have hqhi : q < 2^127 := by
    by_contra h; linarith [((isFloor_pos hb).mp hq).1, mul_le_mul_of_nonneg_right (not_lt.mp h) hb.le]
  have h := mul_div_floor_spec env a constants.production.shared.WAD b (by omega)
    ⟨q, by rwa [rp_wad_val], by omega, hqhi⟩
  rw [rp_wad_val] at h; step with h as ⟨r, hr⟩; simpa using hr
theorem rp_div_ceil_spec (env : Env) (a b : math.fp.Wad) (ha : 0 ≤ a.val) (hb : 0 < b.val)
    (hfit : a.val * 10^18 < (2^127 - 1) * b.val) :
    math.fp.Wad.div_ceil a env b ⦃ q => IsCeil (a.val * 10^18) b.val q.val ⦄ := by
  unfold math.fp.Wad.div_ceil
  obtain ⟨q, hq⟩ := isCeil_exists (a.val * 10^18) b.val hb
  have hq' := (isCeil_pos hb).mp hq
  have hq0 : 0 ≤ q := by
    by_contra h; linarith [hq'.1, mul_neg_of_neg_of_pos (not_le.mp h) hb, show 0 ≤ a.val * 10^18 by positivity]
  have hqhi : q < 2^127 := by
    by_contra h; linarith [hq'.2, mul_le_mul_of_nonneg_right (not_lt.mp h) hb.le]
  have h := mul_div_ceil_spec env a constants.production.shared.WAD b (by omega)
    ⟨q, by rwa [rp_wad_val], by omega, hqhi⟩
  rw [rp_wad_val] at h; step with h as ⟨r, hr⟩; simpa using hr
theorem rp_mul_floor_spec (env : Env) (a b : math.fp.Wad) (ha : 0 ≤ a.val) (hb : 0 ≤ b.val)
    (hfit : a.val * b.val < 2^127 * 10^18) :
    math.fp.Wad.mul_floor a env b ⦃ q => IsFloor (a.val * b.val) (10^18) q.val ⦄ := by
  unfold math.fp.Wad.mul_floor
  obtain ⟨q, hq⟩ := isFloor_exists (a.val * b.val) (10^18) (by norm_num)
  have hq0 : 0 ≤ q := IsFloor.nonneg_of (by norm_num) hq (mul_nonneg ha hb)
  have hqhi : q < 2^127 := by
    by_contra h
    linarith [((isFloor_pos (by norm_num : (0:Int) < 10^18)).mp hq).1,
      mul_le_mul_of_nonneg_right (not_lt.mp h) (by norm_num : (0:Int) ≤ 10^18)]
  have h := mul_div_floor_spec env a b constants.production.shared.WAD (by rw [rp_wad_val]; norm_num)
    ⟨q, by rwa [rp_wad_val], by omega, hqhi⟩
  rw [rp_wad_val] at h; step with h as ⟨r, hr⟩; simpa using hr
theorem rp_mul_spec (env : Env) (a b : math.fp.Wad) (ha : 0 ≤ a.val) (hb : 0 ≤ b.val)
    (hfit : huD (a.val * b.val) (10^18) < 2^127) :
    math.fp.Wad.mul a env b ⦃ q => q.val = huD (a.val * b.val) (10^18) ⦄ := by
  unfold math.fp.Wad.mul
  obtain ⟨q, hq⟩ := IsHalfUp.exists (a.val * b.val) (10^18) (by norm_num)
  have hqe : q = huD (a.val * b.val) (10^18) := isHalfUp_eq (by norm_num) hq
  have h := mul_div_half_up_spec env a b constants.production.shared.WAD ha hb
    (by rw [rp_wad_val]; norm_num) ⟨q, by rwa [rp_wad_val], by rwa [hqe]⟩
  rw [rp_wad_val] at h; step with h as ⟨r, hr⟩; exact isHalfUp_eq (by norm_num) hr
theorem rp_to_token_floor_spec (env : Env) (a : math.fp.Wad) (dec : Std.U32) (hdec : dec.val ≤ 18) (ha : 0 ≤ a.val) :
    math.fp.Wad.to_token_floor a env dec ⦃ r => IsFloor a.val (10^(18 - dec.val)) r.val ⦄ := by
  unfold math.fp.Wad.to_token_floor; rw [WAD_DECIMALS_eq]
  by_cases h18 : dec.val = 18
  · rw [rescale_floor_eq env a _ _ (UScalar.eq_of_val_eq (by simp [h18])), h18]
    simp [isFloor_one]
  · exact WP.spec_mono (rescale_floor_down_spec env a 18#u32 dec (by simp; omega))
      fun r hr => by simpa using hr.1 ha
end ControllerAeneas.Proofs
