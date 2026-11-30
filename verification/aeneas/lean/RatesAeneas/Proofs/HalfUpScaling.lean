import RatesAeneas.Proofs.HalfUpWrappers

open Aeneas Aeneas.Std
open FixedPoint.HalfUpSpec
open rates_aeneas

namespace RatesAeneas.Proofs

/-- Valuation rounds the indexed position to a Ray, then rounds that Ray to
the asset's precision. -/
def UnscaleHalfUp (scaled index : Int) (decimals : Nat) (amount : Int) : Prop :=
  ∃ ray : Int, IsHalfUp (scaled * index) (10^27) ray ∧
    IsHalfUp ray (10 ^ (27 - decimals)) amount

theorem UnscaleHalfUp.mono {scaled lowerIndex higherIndex lower higher : Int} {decimals : Nat}
    (nonnegative : 0 ≤ scaled) (ordered : lowerIndex ≤ higherIndex)
    (atLower : UnscaleHalfUp scaled lowerIndex decimals lower)
    (atHigher : UnscaleHalfUp scaled higherIndex decimals higher) : lower ≤ higher := by
  obtain ⟨lowerRay, lowerProduct, lowerAmount⟩ := atLower
  obtain ⟨higherRay, higherProduct, higherAmount⟩ := atHigher
  have rays := IsHalfUp.mono (by norm_num)
    (mul_le_mul_of_nonneg_left ordered nonnegative) lowerProduct higherProduct
  exact IsHalfUp.mono (by positivity) rays lowerAmount higherAmount

/-- The production scaled position times its index rounds half up to a Ray. -/
theorem scaled_to_original_spec (env : Env) (scaled index : Std.I128)
    (scaledNonnegative : 0 ≤ scaled.val) (indexNonnegative : 0 ≤ index.val)
    (fits : ∃ ray : Int, IsHalfUp (scaled.val * index.val) (10^27) ray ∧ ray < 2^127) :
    rates.scaling.scaled_to_original env scaled index ⦃ ray =>
      IsHalfUp (scaled.val * index.val) (10^27) ray.val ⦄ := by
  unfold rates.scaling.scaled_to_original
  exact ray_mul_spec env scaled index scaledNonnegative indexNonnegative fits

/-- Supply valuation returns the exact two-stage half-up result in asset
units. The intermediate Ray must fit a signed 128-bit value. -/
theorem unscale_supply_spec (env : Env) (scaled index : Std.I128) (decimals : Std.U32)
    (scaledNonnegative : 0 ≤ scaled.val) (indexNonnegative : 0 ≤ index.val)
    (precision : decimals.val < 27)
    (fits : ∃ ray : Int, IsHalfUp (scaled.val * index.val) (10^27) ray ∧ ray < 2^127) :
    rates.scaling.unscale_supply env scaled index decimals ⦃ amount =>
      UnscaleHalfUp scaled.val index.val decimals.val amount.val ⦄ := by
  unfold rates.scaling.unscale_supply
  step with scaled_to_original_spec env scaled index scaledNonnegative indexNonnegative fits as ⟨ray, product⟩
  have nonnegative : 0 ≤ ray.val :=
    IsHalfUp.nonneg (by norm_num) (mul_nonneg scaledNonnegative indexNonnegative) product
  step with ray_to_asset_spec env ray decimals precision as ⟨amount, rounded⟩
  exact ⟨ray.val, product, by simpa only [IsHalfAway, ite_eq_left nonnegative] using rounded⟩

/-- Borrow valuation uses the same two rounding stages at the borrow index. -/
theorem unscale_borrow_spec (env : Env) (scaled index : Std.I128) (decimals : Std.U32)
    (scaledNonnegative : 0 ≤ scaled.val) (indexNonnegative : 0 ≤ index.val)
    (precision : decimals.val < 27)
    (fits : ∃ ray : Int, IsHalfUp (scaled.val * index.val) (10^27) ray ∧ ray < 2^127) :
    rates.scaling.unscale_borrow env scaled index decimals ⦃ amount =>
      UnscaleHalfUp scaled.val index.val decimals.val amount.val ⦄ := by
  exact unscale_supply_spec env scaled index decimals scaledNonnegative indexNonnegative precision fits

/-- Raising the index cannot lower the supply valuation at fixed asset
precision when both calls fit. -/
theorem unscale_supply_monotone (env : Env) (scaled lowerIndex higherIndex : Std.I128)
    (decimals : Std.U32) (scaledNonnegative : 0 ≤ scaled.val) (indexNonnegative : 0 ≤ lowerIndex.val)
    (ordered : lowerIndex.val ≤ higherIndex.val) (precision : decimals.val < 27)
    (lowerFits : ∃ ray : Int, IsHalfUp (scaled.val * lowerIndex.val) (10^27) ray ∧ ray < 2^127)
    (higherFits : ∃ ray : Int, IsHalfUp (scaled.val * higherIndex.val) (10^27) ray ∧ ray < 2^127) :
    (do
      let lower ← rates.scaling.unscale_supply env scaled lowerIndex decimals
      let higher ← rates.scaling.unscale_supply env scaled higherIndex decimals
      pure (lower, higher)) ⦃ amounts => amounts.1.val ≤ amounts.2.val ⦄ := by
  step with unscale_supply_spec env scaled lowerIndex decimals scaledNonnegative indexNonnegative
    precision lowerFits as ⟨lower, atLower⟩
  step with unscale_supply_spec env scaled higherIndex decimals scaledNonnegative
    (le_trans indexNonnegative ordered) precision higherFits as ⟨higher, atHigher⟩
  simpa only [Pure.pure, WP.spec_ok] using UnscaleHalfUp.mono scaledNonnegative ordered atLower atHigher

/-- Raising the borrow index likewise cannot lower the borrow valuation. -/
theorem unscale_borrow_monotone (env : Env) (scaled lowerIndex higherIndex : Std.I128)
    (decimals : Std.U32) (scaledNonnegative : 0 ≤ scaled.val) (indexNonnegative : 0 ≤ lowerIndex.val)
    (ordered : lowerIndex.val ≤ higherIndex.val) (precision : decimals.val < 27)
    (lowerFits : ∃ ray : Int, IsHalfUp (scaled.val * lowerIndex.val) (10^27) ray ∧ ray < 2^127)
    (higherFits : ∃ ray : Int, IsHalfUp (scaled.val * higherIndex.val) (10^27) ray ∧ ray < 2^127) :
    (do
      let lower ← rates.scaling.unscale_borrow env scaled lowerIndex decimals
      let higher ← rates.scaling.unscale_borrow env scaled higherIndex decimals
      pure (lower, higher)) ⦃ amounts => amounts.1.val ≤ amounts.2.val ⦄ := by
  exact unscale_supply_monotone env scaled lowerIndex higherIndex decimals scaledNonnegative indexNonnegative
    ordered precision lowerFits higherFits

end RatesAeneas.Proofs
