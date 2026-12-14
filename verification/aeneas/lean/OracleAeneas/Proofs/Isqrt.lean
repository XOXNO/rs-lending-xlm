import OracleAeneas.Proofs.Host

open Aeneas Aeneas.Std Result
open oracle_aeneas

namespace OracleAeneas.Proofs

theorem newton_ge_root (n r x : Nat) (hr1 : r * r ≤ n) (hx : 0 < x) : r ≤ (x + n / x) / 2 := by
  have hq : n < (n / x + 1) * x := by have := Nat.lt_div_mul_add (a := n) hx; nlinarith
  by_contra hc
  have hlt : x + n / x + 1 ≤ 2 * r := by omega
  have : (n / x + 1) * x ≤ r * r := by zify at hlt ⊢; nlinarith [sq_nonneg ((r : Int) - x)]
  omega

theorem newton_lt_of_gt_root (n r x : Nat) (hr2 : n < (r + 1) * (r + 1)) (hx : r < x) :
    (x + n / x) / 2 < x := by
  have hq : n / x < x := (Nat.div_lt_iff_lt_mul (by omega)).mpr (by nlinarith)
  omega

theorem newton_quot_le (n r x : Nat) (hr2 : n < (r + 1) * (r + 1)) (hr : 1 ≤ r) (hx : r ≤ x) :
    n / x ≤ r + 2 :=
  le_trans (Nat.div_le_div_left hx hr) (Nat.div_le_of_le_mul (by nlinarith))

theorem root_lt (n r : Nat) (hr1 : r * r ≤ n) (hn : n < 2^256) : r < 2^128 := by
  by_contra h
  have : 2^128 * 2^128 ≤ r * r := Nat.mul_le_mul (by omega) (by omega)
  have h2 : (2:Nat)^128 * 2^128 = 2^256 := by norm_num
  omega

theorem isqrt_loop_spec (n two : oracle_soroban_sdk_aeneas_shim.U256) (htwo : two.val = 2)
    (r : Nat) (hr1 : r * r ≤ n.val) (hr2 : n.val < (r + 1) * (r + 1)) (hr : 1 ≤ r)
    (hn : n.val < 2^256)
    (x y : oracle_soroban_sdk_aeneas_shim.U256) (hx : r ≤ x.val) (hxb : x.val ≤ 2^128)
    (hy : y.val = (x.val + n.val / x.val) / 2) :
    oracle.lp.isqrt_of_product_loop n two x y ⦃ res => res.val = r ⦄ := by
  have hrb := root_lt n.val r hr1 hn
  unfold oracle.lp.isqrt_of_product_loop
  apply loop.spec_decr_nat (fun p : oracle_soroban_sdk_aeneas_shim.U256 × oracle_soroban_sdk_aeneas_shim.U256 => p.1.val)
    (fun p => r ≤ p.1.val ∧ p.1.val ≤ 2^128 ∧ p.2.val = (p.1.val + n.val / p.1.val) / 2)
  · rintro ⟨x, y⟩ ⟨hx, hxb, hy⟩
    simp only at hx hxb hy
    unfold oracle.lp.isqrt_of_product_loop.body
    simp only [oracle_soroban_sdk_aeneas_shim.U256.lt_eq, bind_ok]
    have hyr : r ≤ y.val := by rw [hy]; exact newton_ge_root n.val r x.val hr1 (by omega)
    by_cases hlt : y.val < x.val
    · simp only [hlt, decide_true, ↓reduceIte]
      step as ⟨x1, hx1⟩; subst x1; step as ⟨u, hu⟩
      step as ⟨u1, hu1⟩
      · have := newton_quot_le n.val r y.val hr2 hr hyr; rw [hu]; omega
      step as ⟨y1, hy1⟩
      exact ⟨hyr, by omega, by rw [hy1, hu1, hu, htwo], hlt⟩
    · simp only [hlt, decide_false, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]
      by_contra hne
      exact hlt (by rw [hy]; exact newton_lt_of_gt_root n.val r x.val hr2 (by omega))
  · exact ⟨hx, hxb, hy⟩

theorem sqrt_u128_lt (a : Std.U128) : Nat.sqrt a.val < 2^64 := by
  have ha := a.hBounds; simp only [UScalarTy.numBits] at ha; exact Nat.sqrt_lt'.mpr (by omega)

theorem isqrt_of_product_spec (env : oracle_soroban_sdk_aeneas_shim.Env) (a b : Std.U128) :
    oracle.lp.isqrt_of_product env a b ⦃ r =>
      r.val * r.val ≤ a.val * b.val ∧ a.val * b.val < (r.val + 1) * (r.val + 1) ⦄ := by
  have habM : a.val * b.val < 2^256 := SorobanLeanAeneas.SdkModels.U256.u128_mul_fits_u256 a b
  unfold oracle.lp.isqrt_of_product
  step as ⟨u, hu⟩; step as ⟨u1, hu1⟩; step as ⟨n, hn⟩; rw [hu, hu1] at hn
  step as ⟨one, hone⟩
  simp only [oracle_soroban_sdk_aeneas_shim.U256.le_eq, bind_ok]
  by_cases h1 : n.val ≤ one.val
  · simp only [h1, decide_true, ↓reduceIte, WP.spec_ok]
    have hone1 : one.val = 1 := by rw [hone]
    rw [← hn]; rcases (show n.val = 0 ∨ n.val = 1 by omega) with h | h <;> rw [h] <;> norm_num
  · simp only [h1, decide_false, Bool.false_eq_true, ↓reduceIte]
    have hone1 : one.val = 1 := by rw [hone]
    step as ⟨two, htwo⟩; step as ⟨sa, hsa⟩; simp only [lift, bind_ok]
    step as ⟨u2, hu2⟩; step as ⟨sb, hsb⟩; step as ⟨u3, hu3⟩
    have hsa_lt := sqrt_u128_lt a; have hsb_lt := sqrt_u128_lt b
    have hmax : U128.max = 2^128 - 1 := by simp [U128.max, U128.numBits]
    rw [core.num.U128.saturating_add_val _ _ (by rw [hsa, hmax]; simp; omega), hsa] at hu2
    rw [core.num.U128.saturating_add_val _ _ (by rw [hsb, hmax]; simp; omega), hsb] at hu3
    simp only [show (1#u128 : Std.U128).val = 1 by simp] at hu2 hu3
    set r := Nat.sqrt n.val with hr
    have hr1 : r * r ≤ n.val := Nat.sqrt_le n.val
    have hr2 : n.val < (r + 1) * (r + 1) := Nat.lt_succ_sqrt n.val
    have hr_ge : 1 ≤ r := by
      by_contra h0; have h0' : r = 0 := by omega
      rw [h0'] at hr2; omega
    have hseed_le : u2.val * u3.val ≤ 2^128 := by
      rw [hu2, hu3]; exact le_trans (Nat.mul_le_mul (by omega) (by omega)) (by norm_num : 2^64 * 2^64 ≤ 2^128)
    have hseed_gt : r < u2.val * u3.val := by
      have hprod : a.val * b.val < (u2.val * u3.val) * (u2.val * u3.val) := by
        rw [hu2, hu3]
        calc a.val * b.val
            < ((Nat.sqrt a.val).succ * (Nat.sqrt a.val).succ) *
              ((Nat.sqrt b.val).succ * (Nat.sqrt b.val).succ) :=
              Nat.mul_lt_mul'' (Nat.lt_succ_sqrt a.val) (Nat.lt_succ_sqrt b.val)
          _ = _ := by simp only [Nat.succ_eq_add_one]; ring
      rw [← hn] at hprod; exact Nat.mul_self_lt_mul_self_iff.mp (by omega)
    step as ⟨seed, hseed⟩; rw [← hseed] at hseed_le hseed_gt
    step as ⟨q, hq⟩
    step as ⟨s, hs⟩
    · have := newton_quot_le n.val r seed.val hr2 hr_ge (by omega); rw [hq]; omega
    step as ⟨y, hy⟩
    apply WP.spec_mono (isqrt_loop_spec n two htwo r hr1 hr2 hr_ge (by omega) seed y
      (by omega) hseed_le (by rw [hy, hs, hq, htwo]))
    intro res hres; rw [hres, ← hn]; exact ⟨hr1, hr2⟩

end OracleAeneas.Proofs
