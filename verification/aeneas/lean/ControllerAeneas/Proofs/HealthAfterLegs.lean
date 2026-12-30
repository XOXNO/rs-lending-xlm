import ControllerAeneas.Proofs.SeizeBudget

open FixedPoint.Spec FixedPoint.HalfUpSpec

set_option maxRecDepth 20000

namespace ControllerAeneas.Proofs

theorem ha_fv_le (s i p : Int) (hsi : 0 ≤ s * i) (hp : 0 ≤ p) :
    fv s i p * 10^54 ≤ s * i * p := by
  unfold fv
  have h1 := sz_div_bounds (s * i) (10^27) (by norm_num)
  have h2 := sz_div_bounds (s * i / 10^27) (10^9) (by norm_num)
  have h3 := sz_div_bounds (s * i / 10^27 / 10^9 * p) (10^18) (by norm_num)
  have a1 : s * i / 10^27 / 10^9 * 10^36 ≤ s * i := by nlinarith
  nlinarith [mul_le_mul_of_nonneg_right a1 hp]

theorem ha_fv_ge (s i p : Int) (hsi : 0 ≤ s * i) (hp : 0 ≤ p) :
    s * i * p < fv s i p * 10^54 + 10^54 + 2 * 10^36 * p := by
  unfold fv
  have h1 := sz_div_bounds (s * i) (10^27) (by norm_num)
  have h2 := sz_div_bounds (s * i / 10^27) (10^9) (by norm_num)
  have h3 := sz_div_bounds (s * i / 10^27 / 10^9 * p) (10^18) (by norm_num)
  have a1 : s * i < (s * i / 10^27 / 10^9) * 10^36 + 10^36 + 10^27 := by nlinarith
  nlinarith [mul_le_mul_of_nonneg_right a1.le hp]

theorem ha_cv_ge (s i p : Int) (hsi : 0 ≤ s * i) (hp : 0 ≤ p) :
    s * i * p ≤ cv s i p * 10^54 := by
  unfold cv
  have h1 := sz_clD_bounds (s * i) (10^27) (by norm_num)
  have h2 := sz_clD_bounds (clD (s * i) (10^27)) (10^9) (by norm_num)
  have h3 := sz_clD_bounds (clD (clD (s * i) (10^27)) (10^9) * p) (10^18) (by norm_num)
  have a1 : s * i ≤ clD (clD (s * i) (10^27)) (10^9) * 10^36 := by nlinarith
  nlinarith [mul_le_mul_of_nonneg_right a1 hp]

theorem ha_cv_le (s i p : Int) (hsi : 0 ≤ s * i) (hp : 0 ≤ p) :
    cv s i p * 10^54 < s * i * p + 10^54 + 2 * 10^36 * p := by
  unfold cv
  have h1 := sz_clD_bounds (s * i) (10^27) (by norm_num)
  have h2 := sz_clD_bounds (clD (s * i) (10^27)) (10^9) (by norm_num)
  have h3 := sz_clD_bounds (clD (clD (s * i) (10^27)) (10^9) * p) (10^18) (by norm_num)
  have a1 : clD (clD (s * i) (10^27)) (10^9) * 10^36 < s * i + 10^36 + 10^27 := by nlinarith
  nlinarith [mul_le_mul_of_nonneg_right a1.le hp]

theorem ha_huv_le (s i p : Int) (hsi : 0 ≤ s * i) (hp : 0 ≤ p) :
    huv s i p * 10^54 < s * i * p + 10^54 + 2 * 10^36 * p := by
  unfold huv
  have h1 := sz_huD_bounds (s * i) (10^27) (by norm_num)
  have h2 := sz_huD_bounds (huD (s * i) (10^27)) (10^9) (by norm_num)
  have h3 := sz_huD_bounds (huD (huD (s * i) (10^27)) (10^9) * p) (10^18) (by norm_num)
  have a1 : huD (huD (s * i) (10^27)) (10^9) * 10^36 < s * i + 10^36 + 10^27 := by nlinarith
  nlinarith [mul_le_mul_of_nonneg_right a1.le hp]

theorem ha_coll_leg (s σ i p LT : Int) (hσ : 0 ≤ σ) (hσs : σ ≤ s) (hi : 0 ≤ i) (hp : 0 ≤ p)
    (hLT : 0 ≤ LT) :
    10^4 * 10^54 * (fv s i p * LT / 10^4 - fv (s - σ) i p * LT / 10^4) ≤
      LT * (σ * i * p + 10^54 + 2 * 10^36 * p) + 10^4 * 10^54 := by
  have e1 := ha_fv_le s i p (mul_nonneg (by omega) hi) hp
  have e2 := ha_fv_ge (s - σ) i p (mul_nonneg (by omega) hi) hp
  have d : 10^54 * (fv s i p - fv (s - σ) i p) ≤ σ * i * p + 10^54 + 2 * 10^36 * p := by
    have : (s - σ) * i * p = s * i * p - σ * i * p := by ring
    nlinarith
  nlinarith [sz_div_bounds (fv s i p * LT) (10^4) (by norm_num),
    sz_div_bounds (fv (s - σ) i p * LT) (10^4) (by norm_num), mul_le_mul_of_nonneg_right d hLT]

theorem ha_huv_weighted (s i p LT : Int) (hsi : 0 ≤ s * i) (hp : 0 ≤ p) (hLT : 0 ≤ LT) :
    10^54 * (LT * huv s i p) ≤
      10^54 * 10^4 * (fv s i p * LT / 10^4 + 1) + LT * (2 * 10^54 + 4 * 10^36 * p) := by
  have d : 10^54 * huv s i p ≤ 10^54 * fv s i p + 2 * 10^54 + 4 * 10^36 * p := by
    linarith [ha_fv_ge s i p hsi hp, ha_huv_le s i p hsi hp]
  nlinarith [sz_div_bounds (fv s i p * LT) (10^4) (by norm_num), mul_le_mul_of_nonneg_left d hLT]

def DebtStep (t ib p : Int) (dec : Nat) (a u t' : Int) : Prop :=
  (a = 0 ∧ u = 0 ∧ t' = t) ∨
  (0 < a ∧ a < clD (t * ib) (10^27 * 10^(27 - dec)) ∧
    u ≤ huD (a * 10^(18 - dec) * p) (10^18) ∧ t' = t - a * 10^(27 - dec) * 10^27 / ib) ∨
  (clD (t * ib) (10^27 * 10^(27 - dec)) ≤ a ∧ u ≤ cv t ib p ∧ t' = 0)

theorem ha_debt_leg (t ib p : Int) (dec : Nat) (a u t' : Int) (ht : 0 ≤ t) (hib : 0 < ib)
    (hibB : ib ≤ 10^36) (hp : 0 ≤ p) (hdec : dec ≤ 18) (h : DebtStep t ib p dec a u t') :
    0 ≤ t' ∧ t' ≤ t ∧
    2 * 10^54 * u - 3 * 10^54 - 6 * 10^36 * p ≤ 2 * 10^54 * (cv t ib p - cv t' ib p) := by
  have hti : 0 ≤ t * ib := mul_nonneg ht hib.le
  rcases h with ⟨_, hu, rfl⟩ | ⟨ha, hlt, hu, rfl⟩ | ⟨_, hu, rfl⟩
  · exact ⟨ht, le_refl _, by rw [hu]; nlinarith⟩
  · have hK : (0:Int) < 10^(27 - dec) := by positivity
    have hK18 : (10:Int)^(27 - dec) = 10^9 * 10^(18 - dec) := by rw [← pow_add]; congr 1; omega
    set bu := a * 10^(27 - dec) * 10^27 / ib with hbu
    have hb := sz_div_bounds (a * 10^(27 - dec) * 10^27) ib hib; rw [← hbu] at hb
    have hb0 : 0 ≤ bu := sz_div_nonneg _ _ hib (by positivity)
    have hD := sz_clD_bounds (t * ib) (10^27 * 10^(27 - dec)) (by positivity)
    have hbt : bu ≤ t := sz_div_le_of _ _ _ hib (by
      nlinarith [mul_le_mul_of_nonneg_right (by omega : a ≤ clD (t * ib) (10^27 * 10^(27 - dec)) - 1)
        (by positivity : (0 : Int) ≤ 10^27 * 10^(27 - dec))])
    refine ⟨by omega, by omega, ?_⟩
    have e2 : a * 10^(27 - dec) * 10^27 * p = 10^36 * (a * 10^(18 - dec) * p) := by rw [hK18]; ring
    have e5 : (t - bu) * ib * p = t * ib * p - bu * ib * p := by ring
    nlinarith [ha_cv_ge t ib p hti hp, ha_cv_le (t - bu) ib p (mul_nonneg (by omega) hib.le) hp,
      sz_huD_bounds (a * 10^(18 - dec) * p) (10^18) (by norm_num),
      mul_le_mul_of_nonneg_right (by linarith [hb.2] : a * 10^(27 - dec) * 10^27 - ib ≤ bu * ib) hp,
      mul_le_mul_of_nonneg_right hibB hp]
  · refine ⟨le_refl _, ht, ?_⟩
    rw [show cv 0 ib p = 0 by unfold cv clD; norm_num]; nlinarith [ha_cv_ge t ib p hti hp]

end ControllerAeneas.Proofs
