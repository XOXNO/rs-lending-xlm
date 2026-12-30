-- Share conversion round-trip bounds (`supply_round_trip`, `borrow_round_trip`, ADR-0003).
import RatesAeneas.Proofs.FloorCeilScaling

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

abbrev exists_isFloor := @IsFloor.exists
abbrev exists_isCeil := @IsCeil.exists

theorem supply_round_trip (env : Env) (amount : Std.I128) (dec : Std.U32) (index : Std.I128)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hamt : 0 ≤ amount.val)
    (hA : amount.val * 10^(27 - dec.val) < 2^127)
    (hfit : ∃ q : Int, IsFloor (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    (do
      let s ← rates.scaling.calculate_scaled_supply env amount dec index
      rates.scaling.unscale_supply_floor env s index dec) ⦃ r => r.val ≤ amount.val ⦄ := by
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
  have hA0 : 0 ≤ amount.val * 10^(27 - dec.val) := by positivity
  step with calculate_scaled_supply_spec env amount dec index hdec hidx ⟨by omega, hA⟩ hfit as ⟨s, hs⟩
  generalize hAdef : amount.val * 10^(27 - dec.val) = A at hs hA hA0
  unfold IsFloor at hs; rw [ite_eq_left hidx] at hs
  have hs0 : 0 ≤ s.val := by by_contra h; nlinarith
  obtain ⟨m, hm⟩ := exists_isFloor (s.val * index.val) (10^27) (by norm_num)
  have hm' := hm; unfold IsFloor at hm'; rw [ite_eq_left (by norm_num)] at hm'
  have hmb : -2^127 ≤ m ∧ m < 2^127 :=
    ⟨by by_contra h; nlinarith [show 0 ≤ s.val * index.val by positivity],
     by by_contra h; have := lt_of_mul_lt_mul_right (by nlinarith : A * 10^27 < m * 10^27) (by norm_num); omega⟩
  refine WP.spec_mono (unscale_supply_floor_spec env s index dec hdec.le (by positivity) ⟨m, hm, hmb.1, hmb.2⟩)
    fun r hr => ?_
  unfold IsFloor at hr; rw [ite_eq_left (by positivity)] at hr; rw [← hAdef] at hs
  exact le_of_mul_le_mul_right (by nlinarith : r.val * (10^27 * 10^(27 - dec.val)) ≤ amount.val * (10^27 * 10^(27 - dec.val))) (by positivity)

theorem borrow_round_trip (env : Env) (amount : Std.I128) (dec : Std.U32) (index : Std.I128)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hamt : 0 ≤ amount.val)
    (hA : (amount.val * 10^(27 - dec.val) + 1) * 10^27 + index.val ≤ 2^127 * 10^27)
    (hfit : ∃ q : Int, IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val q ∧
      -2^127 ≤ q ∧ q < 2^127) :
    (do
      let s ← rates.scaling.calculate_scaled_borrow env amount dec index
      rates.scaling.unscale_borrow_ceil env s index dec) ⦃ r => amount.val ≤ r.val ⦄ := by
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
  have hA0 : 0 ≤ amount.val * 10^(27 - dec.val) := by positivity
  have hAlt : amount.val * 10^(27 - dec.val) < 2^127 := by by_contra h; nlinarith
  step with calculate_scaled_borrow_spec env amount dec index hdec (by omega) ⟨by omega, hAlt⟩ hfit as ⟨s, hs⟩
  generalize hAdef : amount.val * 10^(27 - dec.val) = A at hs hA hA0 hAlt
  unfold IsCeil at hs; rw [ite_eq_left hidx] at hs
  obtain ⟨m, hm⟩ := exists_isCeil (s.val * index.val) (10^27) (by norm_num)
  have hm' := hm; unfold IsCeil at hm'; rw [ite_eq_left (by norm_num)] at hm'
  have hmb : -2^127 ≤ m ∧ m < 2^127 := ⟨by by_contra h; nlinarith, by by_contra h; nlinarith⟩
  refine WP.spec_mono (unscale_borrow_ceil_spec env s index dec hdec.le ⟨m, hm, hmb.1, hmb.2⟩) fun r hr => ?_
  unfold IsCeil at hr; rw [ite_eq_left (by positivity)] at hr; rw [← hAdef] at hs
  exact le_of_mul_le_mul_right (by nlinarith : amount.val * (10^27 * 10^(27 - dec.val)) ≤ r.val * (10^27 * 10^(27 - dec.val))) (by positivity)

end RatesAeneas.Proofs
