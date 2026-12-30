-- Abort characterization for `rates::scaling::resolve_withdrawal`.
import RatesAeneas.Proofs.Withdrawal

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem resolve_withdrawal_aborts (env : Env) (amount pos index : Std.I128) (dec : Std.U32)
    (hover : ¬ ∃ q : Int, IsHalfUp (pos.val * index.val) (10^27) q ∧ q < 2^127) :
    ¬ (rates.scaling.resolve_withdrawal env amount pos index dec ⦃ _ => True ⦄) := fun h => by
  unfold rates.scaling.resolve_withdrawal rates.scaling.unscale_supply
    rates.scaling.scaled_to_original math.fp.Ray.mul at h
  obtain ⟨_, _, _, hfit⟩ := (mul_div_half_up_returns_iff env pos index _).1
    (WP.spec_mono (spec_bind_inv (spec_bind_inv (spec_bind_inv h))) fun _ _ => trivial)
  rw [ray_val_hu] at hfit; exact hover hfit

theorem resolve_withdrawal_returns_iff (env : Env) (amount pos index : Std.I128) (dec : Std.U32)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hpos : 0 ≤ pos.val) (hamt : 0 ≤ amount.val) :
    (rates.scaling.resolve_withdrawal env amount pos index dec ⦃ _ => True ⦄) ↔
      ∃ q : Int, IsHalfUp (pos.val * index.val) (10^27) q ∧ q < 2^127 :=
  ⟨fun h => Classical.byContradiction fun hover => resolve_withdrawal_aborts env amount pos index dec hover h,
   fun hfit => WP.spec_mono (resolve_withdrawal_spec env amount pos index dec hdec hidx hpos hamt hfit)
     fun _ _ => trivial⟩

end RatesAeneas.Proofs
