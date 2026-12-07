/-
Directed share conversions of `common/src/rates/scaling.rs` (`calculate_scaled_*`,
`unscale_supply_floor`, `Ray::div_floor_saturating`, `calculate_scaled_cap`).

Notation used in the doc comments: `RAY = 10^27`, `k = 27 - decimals`,
`A = amount * 10^k` (the amount in RAY units, `Ray::from_asset`).
-/
import RatesAeneas.Proofs.RayFloorCeil
import RatesAeneas.Proofs.Scaling

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

/-! ## `rates/scaling.rs` -/

/-- **`calculate_scaled_supply_ceil` is the exact ceiling** `⌈A*RAY/index⌉`,
for every amount, `decimals < 27` and nonzero index, whenever `A` and the
result fit `i128` (the call then returns). Used for withdrawal burns
(`resolve_withdrawal`, `resolve_net_settle`): burning the ceiling means the
protocol never burns fewer shares than the withdrawn value (ADR-0003). -/
theorem calculate_scaled_supply_ceil_spec (env : Env) (amount : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : index.val ≠ 0)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.calculate_scaled_supply_ceil env amount dec index ⦃ s =>
      IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val s.val ⦄ := by
  unfold rates.scaling.calculate_scaled_supply_ceil
  step with from_asset_spec env amount dec hdec hA as ⟨r, hr⟩
  step with ray_div_ceil_spec env r index hidx (by rw [hr]; exact hfit) as ⟨q, hq⟩
  rw [hr] at hq; exact hq

/-- **`calculate_scaled_borrow` is the exact ceiling** `⌈A*RAY/index⌉`
(same hypotheses as `calculate_scaled_supply_ceil_spec`): borrowing mints the
ceiling of debt shares, so the recorded debt is never below the borrowed
value (ADR-0003). -/
theorem calculate_scaled_borrow_spec (env : Env) (amount : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : index.val ≠ 0)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.calculate_scaled_borrow env amount dec index ⦃ s =>
      IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val s.val ⦄ := by
  unfold rates.scaling.calculate_scaled_borrow
  step with from_asset_spec env amount dec hdec hA as ⟨r, hr⟩
  step with ray_div_ceil_spec env r index hidx (by rw [hr]; exact hfit) as ⟨q, hq⟩
  rw [hr] at hq; exact hq

/-- **`calculate_scaled_borrow_floor` is the exact floor** `⌊A*RAY/index⌋`
(same hypotheses, floor version): partial repayment burns the floor of debt
shares, so a repayment never clears more debt than it pays (ADR-0003). -/
theorem calculate_scaled_borrow_floor_spec (env : Env) (amount : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : index.val ≠ 0)
    (hA : -2^127 ≤ amount.val * 10^(27 - dec.val) ∧ amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.calculate_scaled_borrow_floor env amount dec index ⦃ s =>
      IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val s.val ⦄ := by
  unfold rates.scaling.calculate_scaled_borrow_floor
  step with from_asset_spec env amount dec hdec hA as ⟨r, hr⟩
  step with ray_div_floor_spec env r index hidx (by rw [hr]; exact hfit) as ⟨q, hq⟩
  rw [hr] at hq; exact hq

/-- **`unscale_supply_floor` is a single floor.** Alias for `unscale_supply_floor_isFloor`
(kept separate from `RayFloorCeil.lean` because `ControllerAeneas/Proofs/Seizure.lean`
defines `unscale_supply_floor_spec` with a narrower signature). -/
abbrev unscale_supply_floor_spec := @unscale_supply_floor_isFloor

/-- **`Ray::div_floor_saturating` is the clamped floor quotient.** For every
`a` and nonzero `b` it never aborts and returns `⌊a*RAY/b⌋` clamped to
`[i128::MIN, i128::MAX]` (the exact floor whenever it fits). A zero divisor
still aborts (`require_nonzero_divisor`). Wrapper added by #224 (typed
fixed-point boundary) over `fp_core::mul_div_floor_saturating`. -/
theorem ray_div_floor_saturating_spec (env : Env) (a b : Std.I128) (hb : b.val ≠ 0) :
    math.fp.Ray.div_floor_saturating a env b ⦃ r => ∀ q : Int,
      IsFloor (a.val * 10^27) b.val q → r.val = max (-2^127) (min (2^127 - 1) q) ⦄ := by
  unfold math.fp.Ray.div_floor_saturating
  step with mul_div_floor_saturating_spec env a constants.production.shared.RAY b hb as ⟨q, hq⟩
  rw [ray_val] at hq; exact hq

/-- **`calculate_scaled_cap` is the saturating floor.** For every cap,
`decimals < 27` and nonzero index with `C = cap * 10^(27-decimals)` fitting
`i128`, the scaled cap is `⌊C*RAY/index⌋` clamped to
`[i128::MIN, i128::MAX]` (never aborts on the division; INV-HALT-03 "scaled
conversion can fail open"). Hypotheses: `C` fits (listings validate caps with
`require_cap_within_asset_domain`), `index ≠ 0` (indexes are ≥
`SUPPLY_INDEX_FLOOR_RAW = RAY/1000`). -/
theorem calculate_scaled_cap_spec (env : Env) (cap : Std.I128) (dec : Std.U32)
    (index : Std.I128) (hdec : dec.val < 27) (hidx : index.val ≠ 0)
    (hA : -2^127 ≤ cap.val * 10^(27 - dec.val) ∧ cap.val * 10^(27 - dec.val) < 2^127) :
    rates.scaling.calculate_scaled_cap env cap dec index ⦃ s => ∀ q : Int,
      IsFloor (cap.val * 10^(27 - dec.val) * 10^27) index.val q →
      s.val = max (-2^127) (min (2^127 - 1) q) ⦄ := by
  unfold rates.scaling.calculate_scaled_cap
  step with from_asset_spec env cap dec hdec hA as ⟨r, hr⟩
  apply WP.spec_mono (ray_div_floor_saturating_spec env r index hidx)
  intro q hq f hf
  rw [hr] at hq
  exact hq f hf

end RatesAeneas.Proofs