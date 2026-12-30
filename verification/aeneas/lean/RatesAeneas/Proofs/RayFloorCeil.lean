-- `Ray` floor/ceiling wrappers and `unscale_supply_floor` / `unscale_borrow_ceil`.
import RatesAeneas.Proofs.FloorCeilRescale

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem ray_decimals_val : (constants.production.shared.RAY_DECIMALS).val = 27 := by
  unfold constants.production.shared.RAY_DECIMALS; simp

theorem ray_mul_floor_spec (env : Env) (a b : Std.I128)
    (hfit : ∃ q : Int, IsFloor (a.val * b.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.mul_floor a env b ⦃ r => IsFloor (a.val * b.val) (10^27) r.val ⦄ := by
  unfold math.fp.Ray.mul_floor
  step with mul_div_floor_spec env a b constants.production.shared.RAY
    (by rw [ray_val]; norm_num) (by rwa [ray_val]) as ⟨q, hq⟩
  rwa [ray_val] at hq

theorem ray_mul_ceil_spec (env : Env) (a b : Std.I128)
    (hfit : ∃ q : Int, IsCeil (a.val * b.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.mul_ceil a env b ⦃ r => IsCeil (a.val * b.val) (10^27) r.val ⦄ := by
  unfold math.fp.Ray.mul_ceil
  step with mul_div_ceil_spec env a b constants.production.shared.RAY
    (by rw [ray_val]; norm_num) (by rwa [ray_val]) as ⟨q, hq⟩
  rwa [ray_val] at hq

theorem ray_div_floor_spec (env : Env) (a b : Std.I128) (hb : b.val ≠ 0)
    (hfit : ∃ q : Int, IsFloor (a.val * 10^27) b.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.div_floor a env b ⦃ r => IsFloor (a.val * 10^27) b.val r.val ⦄ := by
  unfold math.fp.Ray.div_floor
  step with mul_div_floor_spec env a constants.production.shared.RAY b hb (by rwa [ray_val]) as ⟨q, hq⟩
  rwa [ray_val] at hq

theorem ray_div_ceil_spec (env : Env) (a b : Std.I128) (hb : b.val ≠ 0)
    (hfit : ∃ q : Int, IsCeil (a.val * 10^27) b.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.div_ceil a env b ⦃ r => IsCeil (a.val * 10^27) b.val r.val ⦄ := by
  unfold math.fp.Ray.div_ceil
  step with mul_div_ceil_spec env a constants.production.shared.RAY b hb (by rwa [ray_val]) as ⟨q, hq⟩
  rwa [ray_val] at hq

theorem ray_to_asset_floor_spec (env : Env) (a : Std.I128) (dec : Std.U32) (hdec : dec.val ≤ 27) :
    math.fp.Ray.to_asset_floor a env dec ⦃ r =>
      (0 ≤ a.val → IsFloor a.val (10 ^ (27 - dec.val)) r.val) ∧
      (a.val < 0 → IsCeil a.val (10 ^ (27 - dec.val)) r.val) ⦄ := by
  unfold math.fp.Ray.to_asset_floor
  by_cases h27 : dec.val = 27
  · rw [rescale_floor_eq env a _ _ (UScalar.eq_of_val_eq (by rw [ray_decimals_val, h27])), h27]
    simpa only [Nat.sub_self, pow_zero, WP.spec_ok] using ⟨fun _ => isFloor_one _, fun _ => isCeil_one _⟩
  · simpa only [ray_decimals_val] using
      rescale_floor_down_spec env a constants.production.shared.RAY_DECIMALS dec (by rw [ray_decimals_val]; omega)

theorem ray_to_asset_ceil_spec (env : Env) (a : Std.I128) (dec : Std.U32) (hdec : dec.val ≤ 27) :
    math.fp.Ray.to_asset_ceil a env dec ⦃ r => IsCeil a.val (10 ^ (27 - dec.val)) r.val ⦄ := by
  unfold math.fp.Ray.to_asset_ceil
  by_cases h27 : dec.val = 27
  · rw [rescale_ceil_eq env a _ _ (UScalar.eq_of_val_eq (by rw [ray_decimals_val, h27])), h27]
    simpa only [Nat.sub_self, pow_zero, WP.spec_ok] using isCeil_one _
  · simpa only [ray_decimals_val] using
      rescale_ceil_down_spec env a constants.production.shared.RAY_DECIMALS dec (by rw [ray_decimals_val]; omega)

theorem unscale_supply_floor_isFloor (env : Env) (scaled index : Std.I128) (dec : Std.U32)
    (hdec : dec.val ≤ 27) (hnn : 0 ≤ scaled.val * index.val)
    (hfit : ∃ q : Int, IsFloor (scaled.val * index.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.unscale_supply_floor env scaled index dec ⦃ r =>
      IsFloor (scaled.val * index.val) (10^27 * 10^(27 - dec.val)) r.val ⦄ := by
  unfold rates.scaling.unscale_supply_floor
  step with ray_mul_floor_spec env scaled index hfit as ⟨m, hm⟩
  step with ray_to_asset_floor_spec env m dec hdec as ⟨r, hr, _⟩
  have hm0 : 0 ≤ m.val := by
    have hm' := hm; unfold IsFloor at hm'; rw [ite_eq_left (by norm_num)] at hm'
    by_contra h; nlinarith
  exact IsFloor.nest (by norm_num) (by positivity) hm (hr hm0)

theorem unscale_borrow_ceil_spec (env : Env) (scaled index : Std.I128) (dec : Std.U32)
    (hdec : dec.val ≤ 27)
    (hfit : ∃ q : Int, IsCeil (scaled.val * index.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.unscale_borrow_ceil env scaled index dec ⦃ r =>
      IsCeil (scaled.val * index.val) (10^27 * 10^(27 - dec.val)) r.val ⦄ := by
  unfold rates.scaling.unscale_borrow_ceil
  step with ray_mul_ceil_spec env scaled index hfit as ⟨m, hm⟩
  step with ray_to_asset_ceil_spec env m dec hdec as ⟨r, hr⟩
  exact IsCeil.nest (by norm_num) (by positivity) hm hr

end RatesAeneas.Proofs
