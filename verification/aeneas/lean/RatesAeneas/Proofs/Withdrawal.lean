-- Withdrawal resolver bounds (`rates::scaling::resolve_withdrawal`).
import RatesAeneas.Proofs.FloorCeilResolve
import RatesAeneas.Proofs.HalfUpWrappers
import RatesAeneas.Proofs.Index

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open rates_aeneas

set_option maxRecDepth 20000

namespace RatesAeneas.Proofs

theorem resolve_withdrawal_spec (env : Env) (amount pos index : Std.I128) (dec : Std.U32)
    (hdec : dec.val < 27) (hidx : 0 < index.val) (hpos : 0 ≤ pos.val) (hamt : 0 ≤ amount.val)
    (hfit : ∃ q : Int, IsHalfUp (pos.val * index.val) (10^27) q ∧ q < 2^127) :
    rates.scaling.resolve_withdrawal env amount pos index dec ⦃ p => ∀ r H F : Int,
      IsHalfUp (pos.val * index.val) (10^27) r →
      IsHalfUp r (10^(27 - dec.val)) H →
      IsFloor (pos.val * index.val) (10^27 * 10^(27 - dec.val)) F →
      (0 ≤ p.1.val ∧ p.1.val ≤ pos.val) ∧
      (0 ≤ p.2.val ∧ p.2.val ≤ F ∧ p.2.val ≤ amount.val) ∧
      (H ≤ amount.val → p.1 = pos ∧ p.2.val = F) ∧
      (amount.val < H → p.2 = amount ∧
        IsCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val p.1.val ∧
        amount.val * 10^(27 - dec.val) * 10^27 ≤ p.1.val * index.val ∧
        amount.val * 10^(27 - dec.val) * 10^27 ≤ pos.val * index.val) ⦄ := by
  have hk := pow_pos (show (0:Int) < 10 by norm_num) (27 - dec.val)
  have hD1 : (1:Int) ≤ 10^(27 - dec.val) := by omega
  have hP : (0:Int) < 10^27 * 10^(27 - dec.val) := by positivity
  have hposb := SorobanLeanAeneas.ResultLemmas.i128_bounds pos
  have hamtb := SorobanLeanAeneas.ResultLemmas.i128_bounds amount
  have hN : 0 ≤ pos.val * index.val := by positivity
  obtain ⟨q0, hq0, hq0hi⟩ := hfit
  obtain ⟨f0, hf0⟩ := exists_isFloor (pos.val * index.val) (10^27) (by norm_num)
  have hf0c := hf0; unfold IsFloor at hf0c; rw [ite_eq_left (by norm_num)] at hf0c
  have hf0nn : 0 ≤ f0 := by by_contra h; nlinarith
  have hf0le : f0 ≤ q0 := by
    by_contra h; nlinarith [hq0.lt_mul, mul_le_mul_of_nonneg_right (by omega : q0 + 1 ≤ f0) (by norm_num : (0:Int) ≤ 10^27)]
  unfold rates.scaling.resolve_withdrawal rates.scaling.unscale_supply rates.scaling.scaled_to_original
  step with ray_mul_spec env pos index hpos hidx.le ⟨q0, hq0, hq0hi⟩ as ⟨r0, hr0⟩
  have hr0nn : 0 ≤ r0.val := IsHalfUp.nonneg (by norm_num) hN hr0
  step with ray_to_asset_spec env r0 dec hdec as ⟨H0, hH0⟩
  have hH0' : IsHalfUp r0.val (10^(27 - dec.val)) H0.val := by
    unfold IsHalfAway at hH0; rwa [ite_eq_left hr0nn] at hH0
  step with unscale_supply_floor_spec env pos index dec hdec.le hN ⟨f0, hf0, by omega, by omega⟩ as ⟨F0, hF0⟩
  have hFH : F0.val ≤ H0.val := withdrawal_floor_le_halfup hD1 hr0 hH0' hF0
  have hF0c := hF0; unfold IsFloor at hF0c; rw [ite_eq_left hP] at hF0c
  have hF0nn : 0 ≤ F0.val := by
    by_contra h; linarith [mul_nonpos_of_nonpos_of_nonneg (by omega : F0.val + 1 ≤ 0) hP.le]
  by_cases hge : H0.val ≤ amount.val
  · simp only [show amount >= H0 by simp [IScalar.le_equiv, hge], ↓reduceIte, WP.spec_ok]
    intro r H F hr hH hF
    obtain rfl := IsHalfUp.unique (by norm_num) hr hr0
    obtain rfl := IsHalfUp.unique (by omega) hH hH0'
    obtain rfl := IsFloor.unique (by omega) hF hF0
    exact ⟨hpos, le_refl _, hF0nn, le_refl _, by omega, fun _ => ⟨trivial, rfl⟩, fun h => absurd h (by omega)⟩
  · simp only [show ¬ amount >= H0 by simp [IScalar.le_equiv]; omega, ↓reduceIte]
    have hAN := withdrawal_partial_le hD1 hr0 hH0' (by omega : amount.val < H0.val)
    have hr0q : r0.val = q0 := IsHalfUp.unique (by norm_num) hr0 hq0
    have hA0 : 0 ≤ amount.val * 10^(27 - dec.val) := by positivity
    have hAlt : amount.val * 10^(27 - dec.val) < 2^127 := by
      have := mul_le_mul_of_nonneg_right (by omega : amount.val + 1 ≤ H0.val) hk.le
      have := hH0'.mul_le; nlinarith
    obtain ⟨c, hc⟩ := exists_isCeil (amount.val * 10^(27 - dec.val) * 10^27) index.val (by omega)
    have hcc := hc; unfold IsCeil at hcc; rw [ite_eq_left hidx] at hcc
    have hc0 : 0 ≤ c := by
      by_contra h; have := mul_neg_of_neg_of_pos (by omega : c < 0) hidx; nlinarith
    have hcpos : c ≤ pos.val := by
      by_contra h; have := mul_le_mul_of_nonneg_right (by omega : pos.val + 1 ≤ c) hidx.le; nlinarith
    step with calculate_scaled_supply_ceil_spec env amount dec index hdec (by omega)
      ⟨by omega, hAlt⟩ ⟨c, hc, by omega, by omega⟩ as ⟨s, hs⟩
    have hsc : s.val = c := IsCeil.unique (by omega) hs hc
    have hsc' := hs; unfold IsCeil at hsc'; rw [ite_eq_left hidx] at hsc'
    have hamtF : amount.val ≤ F0.val := by
      by_contra h; have := mul_le_mul_of_nonneg_right (by omega : F0.val + 1 ≤ amount.val) hP.le; nlinarith
    intro r H F hr hH hF
    obtain rfl := IsHalfUp.unique (by norm_num) hr hr0
    obtain rfl := IsHalfUp.unique (by omega) hH hH0'
    obtain rfl := IsFloor.unique (by omega) hF hF0
    exact ⟨by omega, by omega, hamt, hamtF, le_refl _, fun h => absurd h (by omega), fun _ => ⟨hs, hsc'.1, hAN⟩⟩

end RatesAeneas.Proofs
