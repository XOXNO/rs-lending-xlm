/-
`Ray` floor/ceiling wrappers (`common/src/math/fp.rs`) and `unscale_borrow_ceil`
(`common/src/rates/scaling.rs`).
-/
import RatesAeneas.Proofs.FloorCeilRescale

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

/-- `RAY_DECIMALS = 27`. -/
theorem ray_decimals_val : (constants.production.shared.RAY_DECIMALS).val = 27 := by
  unfold constants.production.shared.RAY_DECIMALS; simp

/-! ## `Ray` wrappers -/

/-- `Ray::mul_floor(a, b)` is `⌊a*b/RAY⌋` whenever that fits `i128` (it
returns, does not abort). Hypothesis: the result fits (production aborts with
`MathOverflow` otherwise). -/
theorem ray_mul_floor_spec (env : Env) (a b : Std.I128)
    (hfit : ∃ q : Int, IsFloor (a.val * b.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.mul_floor a env b ⦃ r => IsFloor (a.val * b.val) (10^27) r.val ⦄ := by
  unfold math.fp.Ray.mul_floor
  step with mul_div_floor_spec env a b constants.production.shared.RAY
    (by rw [ray_val]; norm_num) (by rw [ray_val]; exact hfit) as ⟨q, hq⟩
  rw [ray_val] at hq; exact hq

/-- `Ray::mul_ceil(a, b)` is `⌈a*b/RAY⌉` whenever that fits `i128`. -/
theorem ray_mul_ceil_spec (env : Env) (a b : Std.I128)
    (hfit : ∃ q : Int, IsCeil (a.val * b.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.mul_ceil a env b ⦃ r => IsCeil (a.val * b.val) (10^27) r.val ⦄ := by
  unfold math.fp.Ray.mul_ceil
  step with mul_div_ceil_spec env a b constants.production.shared.RAY
    (by rw [ray_val]; norm_num) (by rw [ray_val]; exact hfit) as ⟨q, hq⟩
  rw [ray_val] at hq; exact hq

/-- `Ray::div_floor(a, b)` is `⌊a*RAY/b⌋` for every nonzero `b` whenever that
fits `i128`. -/
theorem ray_div_floor_spec (env : Env) (a b : Std.I128) (hb : b.val ≠ 0)
    (hfit : ∃ q : Int, IsFloor (a.val * 10^27) b.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.div_floor a env b ⦃ r => IsFloor (a.val * 10^27) b.val r.val ⦄ := by
  unfold math.fp.Ray.div_floor
  step with mul_div_floor_spec env a constants.production.shared.RAY b hb
    (by rw [ray_val]; exact hfit) as ⟨q, hq⟩
  rw [ray_val] at hq; exact hq

/-- `Ray::div_ceil(a, b)` is `⌈a*RAY/b⌉` for every nonzero `b` whenever that
fits `i128`. -/
theorem ray_div_ceil_spec (env : Env) (a b : Std.I128) (hb : b.val ≠ 0)
    (hfit : ∃ q : Int, IsCeil (a.val * 10^27) b.val q ∧ -2^127 ≤ q ∧ q < 2^127) :
    math.fp.Ray.div_ceil a env b ⦃ r => IsCeil (a.val * 10^27) b.val r.val ⦄ := by
  unfold math.fp.Ray.div_ceil
  step with mul_div_ceil_spec env a constants.production.shared.RAY b hb
    (by rw [ray_val]; exact hfit) as ⟨q, hq⟩
  rw [ray_val] at hq; exact hq

/-- `Ray::to_asset_floor(a, decimals)` for `decimals ≤ 27` truncates
`a / 10^(27 - decimals)` toward zero: the floor for `a ≥ 0`, the ceiling for
`a < 0`. Never aborts. Hypothesis `decimals ≤ 27`: listed assets have at most
`MAX_ASSET_DECIMALS = 18` decimals. -/
theorem ray_to_asset_floor_spec (env : Env) (a : Std.I128) (dec : Std.U32)
    (hdec : dec.val ≤ 27) :
    math.fp.Ray.to_asset_floor a env dec ⦃ r =>
      (0 ≤ a.val → IsFloor a.val (10 ^ (27 - dec.val)) r.val) ∧
      (a.val < 0 → IsCeil a.val (10 ^ (27 - dec.val)) r.val) ⦄ := by
  unfold math.fp.Ray.to_asset_floor
  by_cases h27 : dec.val = 27
  · have he : constants.production.shared.RAY_DECIMALS = dec := by
      apply UScalar.eq_of_val_eq; rw [ray_decimals_val, h27]
    rw [rescale_floor_eq env a _ _ he, h27]
    simp only [Nat.sub_self, pow_zero, WP.spec_ok]
    exact ⟨fun _ => isFloor_one _, fun _ => isCeil_one _⟩
  · have := rescale_floor_down_spec env a constants.production.shared.RAY_DECIMALS dec
      (by rw [ray_decimals_val]; omega)
    rw [ray_decimals_val] at this
    exact this

/-- `Ray::to_asset_ceil(a, decimals)` for `decimals ≤ 27` is
`⌈a / 10^(27 - decimals)⌉` for every `a`. Never aborts. -/
theorem ray_to_asset_ceil_spec (env : Env) (a : Std.I128) (dec : Std.U32)
    (hdec : dec.val ≤ 27) :
    math.fp.Ray.to_asset_ceil a env dec ⦃ r => IsCeil a.val (10 ^ (27 - dec.val)) r.val ⦄ := by
  unfold math.fp.Ray.to_asset_ceil
  by_cases h27 : dec.val = 27
  · have he : constants.production.shared.RAY_DECIMALS = dec := by
      apply UScalar.eq_of_val_eq; rw [ray_decimals_val, h27]
    rw [rescale_ceil_eq env a _ _ he, h27]
    simp only [Nat.sub_self, pow_zero, WP.spec_ok]
    exact isCeil_one _
  · have := rescale_ceil_down_spec env a constants.production.shared.RAY_DECIMALS dec
      (by rw [ray_decimals_val]; omega)
    rw [ray_decimals_val] at this
    exact this

/-- **`unscale_supply_floor` is a single floor.** For `scaled * index ≥ 0`
(production: share balances and indexes are non-negative, INV-ACCT-01,
INV-IDX-02) and `decimals ≤ 27`, the asset amount paid for `scaled` shares
is exactly `⌊scaled*index / (RAY * 10^(27-decimals))⌋`: the two floors
(`mul_floor`, then `to_asset_floor`) compose to one, so the claim is never
worth more than the shares. Hypothesis: the intermediate `⌊scaled*index/RAY⌋`
fits `i128` (otherwise production aborts). -/
theorem unscale_supply_floor_isFloor (env : Env) (scaled index : Std.I128) (dec : Std.U32)
    (hdec : dec.val ≤ 27) (hnn : 0 ≤ scaled.val * index.val)
    (hfit : ∃ q : Int, IsFloor (scaled.val * index.val) (10^27) q ∧ -2^127 ≤ q ∧ q < 2^127) :
    rates.scaling.unscale_supply_floor env scaled index dec ⦃ r =>
      IsFloor (scaled.val * index.val) (10^27 * 10^(27 - dec.val)) r.val ⦄ := by
  unfold rates.scaling.unscale_supply_floor
  step with ray_mul_floor_spec env scaled index hfit as ⟨m, hm⟩
  step with ray_to_asset_floor_spec env m dec hdec as ⟨r, hr, _⟩
  have hm0 : 0 ≤ m.val := by
    unfold IsFloor at hm; rw [ite_eq_left (by norm_num)] at hm
    by_contra h
    have : (m.val + 1) * 10^27 ≤ 0 := by nlinarith
    omega
  exact IsFloor.nest (by norm_num) (by positivity) hm (hr hm0)

/-- **`unscale_borrow_ceil` is a single ceiling.** For every `scaled` and
`index` and `decimals ≤ 27`, the debt owed for `scaled` debt shares is
exactly `⌈scaled*index / (RAY * 10^(27-decimals))⌉`: `mul_ceil` then
`to_asset_ceil` compose to one ceiling, so the debt is never valued below its
exact amount. Hypothesis: `⌈scaled*index/RAY⌉` fits `i128`. -/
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