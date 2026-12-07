/-
Bounds on `rates/index.rs::protocol_fee_shares` (split out from
`FloorCeilResolve.lean`, since `PoolAeneas` proves this in `Accrual.lean`).
-/
import RatesAeneas.Proofs.FloorCeilScaling

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

/-- `i128::saturating_sub` is the exact difference when it fits. -/
theorem i128_saturating_sub_val (x y : Std.I128)
    (h : -2^127 ≤ x.val - y.val ∧ x.val - y.val < 2^127) :
    (core.num.I128.saturating_sub x y).val = x.val - y.val := by
  have hm : max (IScalar.min .I128) (min (IScalar.max .I128) (x.val - y.val)) = x.val - y.val := by
    simp only [IScalar.min, IScalar.max, IScalarTy.numBits]; omega
  simp only [core.num.I128.saturating_sub, IScalar.saturating_sub, hm]
  simp only [IScalar.val, BitVec.toInt_ofInt, IScalarTy.numBits]
  apply Int.bmod_eq_of_le <;> norm_num <;> omega

/-- **`protocol_fee_shares` is non-negative and cannot overflow the supply.**
For a non-negative protocol fee, a positive supply index and a non-negative
total supply, the minted revenue shares `r` satisfy `0 ≤ r` and
`supplied + r ≤ i128::MAX` (so the caller's `supplied + r` cannot overflow);
precisely, `r = min(⌊fee*RAY/index⌋, i128::MAX - supplied)` (floor at the new
index, capped at the remaining share headroom, INV-IDX-05). Never aborts.

Hypotheses: `0 ≤ fee` (the reserve-factor share of accrued interest,
`Bps::apply_to_ray` of a non-negative amount); `0 < index` (supply index ≥
`SUPPLY_INDEX_FLOOR_RAW`, INV-IDX-02); `0 ≤ supplied` (INV-ACCT-01). -/
theorem protocol_fee_shares_spec (env : Env) (fee index supplied : Std.I128)
    (hfee : 0 ≤ fee.val) (hidx : 0 < index.val) (hsup : 0 ≤ supplied.val) :
    rates.index.protocol_fee_shares env fee index supplied ⦃ r =>
      0 ≤ r.val ∧ supplied.val + r.val ≤ 2^127 - 1 ∧
      ∀ q : Int, IsFloor (fee.val * 10^27) index.val q →
        r.val = min q (2^127 - 1 - supplied.val) ⦄ := by
  have hsb := supplied.hBounds
  simp only [IScalarTy.numBits] at hsb
  unfold rates.index.protocol_fee_shares math.fp.Ray.raw math.fp.Ray.from
  simp only [bind_ok]
  step with ray_div_floor_saturating_spec env fee index (by omega) as ⟨raw, hraw⟩
  simp only [lift, bind_ok]
  obtain ⟨q, hq⟩ := IsFloor.exists (fee.val * 10^27) index.val (by omega)
  have hq0 : 0 ≤ q := by
    have hqc := hq
    unfold IsFloor at hqc; rw [ite_eq_left hidx] at hqc
    by_contra h
    have : (q + 1) * index.val ≤ 0 := by nlinarith
    nlinarith
  have hrv : raw.val = min q (2^127 - 1) := by
    rw [hraw q hq]; omega
  have hhd : (core.num.I128.saturating_sub core.num.I128.MAX supplied).val
      = 2^127 - 1 - supplied.val := by
    rw [i128_saturating_sub_val _ _ (by rw [i128_max_val]; omega), i128_max_val]
  simp only [WP.spec_ok, core.cmp.impls.OrdI128.min_val, hrv, hhd]
  refine ⟨by omega, by omega, fun q' hq' => ?_⟩
  have := IsFloor.unique (by omega) hq' hq
  subst this; omega

end RatesAeneas.Proofs