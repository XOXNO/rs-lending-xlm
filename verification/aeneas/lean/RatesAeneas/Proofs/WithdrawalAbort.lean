/-
Abort characterization for `rates::scaling::resolve_withdrawal` (split from
`Withdrawal.lean`, since `PoolAeneas/Proofs/NoFit.lean` proves
`resolve_withdrawal_aborts` separately).
-/
import RatesAeneas.Proofs.Withdrawal

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

/-- **When `resolve_withdrawal` aborts.** If `hu(pos*index, RAY)` does not
fit `i128`, the call aborts (`MathOverflow` / the `debug_assert` in
`mul_div_half_up`), whatever the amount, decimals or sign of the inputs: the
first call (`Ray::mul` in `unscale_supply`) cannot return. (For a negative
operand `mul_div_half_up` aborts too; that case is outside production,
INV-ACCT-01 and INV-IDX-02.) No hypothesis. Together with
`resolve_withdrawal_spec` this is the exact abort condition on the production
domain (`resolve_withdrawal_returns_iff`). -/
theorem resolve_withdrawal_aborts (env : Env) (amount pos index : Std.I128) (dec : Std.U32)
    (hover : ¬ ∃ q : Int, IsHalfUp (pos.val * index.val) (10^27) q ∧ q < 2^127) :
    ¬ (rates.scaling.resolve_withdrawal env amount pos index dec ⦃ _ => True ⦄) := by
  intro h
  unfold rates.scaling.resolve_withdrawal rates.scaling.unscale_supply
    rates.scaling.scaled_to_original math.fp.Ray.mul at h
  have hret : math.fp_core.mul_div_half_up env pos index constants.production.shared.RAY
      ⦃ _ => True ⦄ := WP.spec_mono (spec_bind_inv (spec_bind_inv (spec_bind_inv h))) (fun _ _ => trivial)
  obtain ⟨_, _, _, hfit⟩ := (mul_div_half_up_returns_iff env pos index _).1 hret
  rw [ray_val_hu] at hfit
  exact hover hfit

/-- **Exact abort condition.** On the production domain (`decimals < 27`
since listed assets have ≤ 18 decimals; `0 < index`, supply index ≥
`SUPPLY_INDEX_FLOOR_RAW`; `0 ≤ pos`, INV-ACCT-01; `0 ≤ amount`, the entry
rejects non-positive amounts) `resolve_withdrawal` returns exactly when
`hu(pos*index, RAY)` fits `i128`, i.e. when the position's RAY-valued supply
`Ray::mul(pos, index)` is representable. -/
theorem resolve_withdrawal_returns_iff (env : Env) (amount pos index : Std.I128) (dec : Std.U32)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hpos : 0 ≤ pos.val) (hamt : 0 ≤ amount.val) :
    (rates.scaling.resolve_withdrawal env amount pos index dec ⦃ _ => True ⦄) ↔
      ∃ q : Int, IsHalfUp (pos.val * index.val) (10^27) q ∧ q < 2^127 := by
  constructor
  · intro h
    by_contra hover
    exact resolve_withdrawal_aborts env amount pos index dec hover h
  · intro hfit
    exact WP.spec_mono (resolve_withdrawal_spec env amount pos index dec hdec hidx hpos hamt hfit)
      (fun _ _ => trivial)

end RatesAeneas.Proofs