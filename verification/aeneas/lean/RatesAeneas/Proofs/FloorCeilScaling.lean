-- Directed share conversions (`calculate_scaled_*`, `unscale_supply_floor`, `div_floor_saturating`).
import RatesAeneas.Proofs.RayFloorCeil
import RatesAeneas.Proofs.Scaling

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem calculate_scaled_supply_ceil_spec (env : Env) (amount : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : index.val ≠ 0)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.calculate_scaled_supply_ceil env amount dec index ⦃ s =>
      IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val s.val ⦄ := by
  unfold rates.scaling.calculate_scaled_supply_ceil
  step with from_asset_spec env amount dec hdec hA as ⟨r, hr⟩
  step with ray_div_ceil_spec env r index hidx (by rwa [hr]) as ⟨q, hq⟩
  rwa [hr] at hq

theorem calculate_scaled_borrow_spec (env : Env) (amount : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : index.val ≠ 0)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.calculate_scaled_borrow env amount dec index ⦃ s =>
      IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val s.val ⦄ := by
  unfold rates.scaling.calculate_scaled_borrow
  step with from_asset_spec env amount dec hdec hA as ⟨r, hr⟩
  step with ray_div_ceil_spec env r index hidx (by rwa [hr]) as ⟨q, hq⟩
  rwa [hr] at hq

theorem calculate_scaled_borrow_floor_spec (env : Env) (amount : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : index.val ≠ 0)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.calculate_scaled_borrow_floor env amount dec index ⦃ s =>
      IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val s.val ⦄ := by
  unfold rates.scaling.calculate_scaled_borrow_floor
  step with from_asset_spec env amount dec hdec hA as ⟨r, hr⟩
  step with ray_div_floor_spec env r index hidx (by rwa [hr]) as ⟨q, hq⟩
  rwa [hr] at hq

abbrev unscale_supply_floor_spec := @unscale_supply_floor_isFloor

theorem ray_div_floor_saturating_spec (env : Env) (a b : Std.I128) (hb : b.val ≠ 0) :
    math.fp.Ray.div_floor_saturating a env b ⦃ r => ∀ q : Int,
      IsFloor (a.val * 10^27) b.val q → r.val = max (-2^127) (min (2^127 - 1) q) ⦄ := by
  unfold math.fp.Ray.div_floor_saturating
  step with mul_div_floor_saturating_spec env a constants.production.shared.RAY b hb as ⟨q, hq⟩
  rwa [ray_val] at hq

theorem calculate_scaled_cap_spec (env : Env) (cap : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : index.val ≠ 0)
    (hA : -2^127 ≤ cap.val * 10^(27 - dec.val) ∧ cap.val * 10^(27 - dec.val) < 2^127) :
    rates.scaling.calculate_scaled_cap env cap dec index ⦃ s => ∀ q : Int,
      IsFloor (cap.val * 10^(27 - dec.val) * 10^27) index.val q →
      s.val = max (-2^127) (min (2^127 - 1) q) ⦄ := by
  unfold rates.scaling.calculate_scaled_cap
  step with from_asset_spec env cap dec hdec hA as ⟨r, hr⟩
  exact WP.spec_mono (ray_div_floor_saturating_spec env r index hidx) fun _ hq f hf =>
    by rw [hr] at hq; exact hq f hf

end RatesAeneas.Proofs
