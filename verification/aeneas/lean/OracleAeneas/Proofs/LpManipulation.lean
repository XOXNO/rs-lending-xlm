import OracleAeneas.Proofs.Lp
import OracleAeneas.Proofs.StableD
import SorobanLeanAeneas.Tactics

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open SorobanLeanAeneas.ResultLemmas
open oracle_aeneas

set_option maxRecDepth 20000

namespace OracleAeneas.Proofs

private theorem ok_ne_err_contradiction {α β : Type _} {e : β} {p : α}
    (h : (ok (core.result.Result.Err e) : Result (core.result.Result α β)) = ok (.Ok p)) : False := by
  cases SorobanLeanAeneas.Tactics.unwrap_ok_inj h

theorem fair_lp_price_wad_swap_exact_invariant (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b a' b' : oracle.lp.LpLeg) (s : oracle.lp.LpSupply)
    (hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧ 0 < b.price_wad.val ∧
      0 < s.total_shares.val)
    (hpos' : 0 < a'.reserve.val ∧ 0 < b'.reserve.val ∧ 0 < a'.price_wad.val ∧ 0 < b'.price_wad.val)
    (va vb va' vb' S : Std.I128)
    (ha : oracle.lp.reserve_value_wad env a = ok (.Ok va))
    (hb : oracle.lp.reserve_value_wad env b = ok (.Ok vb))
    (ha' : oracle.lp.reserve_value_wad env a' = ok (.Ok va'))
    (hb' : oracle.lp.reserve_value_wad env b' = ok (.Ok vb'))
    (hS : oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S))
    (hSpos : 0 < S.val)
    (hprod : va'.val * vb'.val = va.val * vb.val) :
    oracle.lp.fair_lp_price_wad env a' b' s = oracle.lp.fair_lp_price_wad env a b s := by
  have hnat : va'.val.toNat * vb'.val.toNat = va.val.toNat * vb.val.toNat := by
    zify; rw [Int.toNat_of_nonneg (reserve_value_wad_nonneg env a' va' ha'),
      Int.toNat_of_nonneg (reserve_value_wad_nonneg env b' vb' hb'),
      Int.toNat_of_nonneg (reserve_value_wad_nonneg env a va ha),
      Int.toNat_of_nonneg (reserve_value_wad_nonneg env b vb hb), hprod]
  obtain ⟨r, hr, hspec⟩ := spec_ok_eq (fair_lp_price_wad_value env a b s hpos va vb S ha hb hS hSpos)
  obtain ⟨r', hr', hspec'⟩ := spec_ok_eq
    (fair_lp_price_wad_value env a' b' s ⟨hpos'.1, hpos'.2.1, hpos'.2.2.1, hpos'.2.2.2, hpos.2.2.2.2⟩
      va' vb' S ha' hb' hS hSpos)
  rw [hr, hr']; rw [hnat] at hspec'
  rcases r with p | e <;> rcases r' with p' | e'
  · congr 2; exact IScalar.eq_of_val_eq (IsFloorPos.unique hSpos hspec' hspec)
  · exfalso; have := i128_bounds p; have := hspec'.2 p.val hspec; omega
  · exfalso; have := i128_bounds p'; have := hspec.2 p'.val hspec'; omega
  · rw [hspec.1, hspec'.1]

private theorem isHalfUp_two_mul_bounds {n d q : Int} (hd : 0 < d) (hn : 0 ≤ n) (h : IsHalfUp n d q) :
    max (2 * q - 1) 0 * d ≤ 2 * n ∧ 2 * n < (2 * q + 1) * d := by
  have hq : 0 ≤ q := IsHalfUp.nonneg hd hn h
  unfold IsHalfUp at h
  by_cases hq0 : q = 0
  · subst hq0; simp; omega
  · rw [max_eq_left (by omega : 0 ≤ 2 * q - 1)]; constructor <;> linarith

private theorem fair_lp_swap_rounding_one_dir (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b a' b' : oracle.lp.LpLeg)
    (hdecA : a'.decimals = a.decimals) (hdecB : b'.decimals = b.decimals)
    (hpA : a'.price_wad = a.price_wad) (hpB : b'.price_wad = b.price_wad)
    (hswap : a'.reserve.val * b'.reserve.val = a.reserve.val * b.reserve.val)
    (va vb va' vb' : Std.I128)
    (ha : oracle.lp.reserve_value_wad env a = ok (.Ok va))
    (hb : oracle.lp.reserve_value_wad env b = ok (.Ok vb))
    (ha' : oracle.lp.reserve_value_wad env a' = ok (.Ok va'))
    (hb' : oracle.lp.reserve_value_wad env b' = ok (.Ok vb')) :
    max (2 * va'.val - 1) 0 * max (2 * vb'.val - 1) 0 < (2 * va.val + 1) * (2 * vb.val + 1) := by
  have hsa := reserve_value_wad_spec env a; rw [ha, WP.spec_ok] at hsa
  have hsb := reserve_value_wad_spec env b; rw [hb, WP.spec_ok] at hsb
  have hsa' := reserve_value_wad_spec env a'; rw [ha', WP.spec_ok, hdecA, hpA] at hsa'
  have hsb' := reserve_value_wad_spec env b'; rw [hb', WP.spec_ok, hdecB, hpB] at hsb'
  have hda : (0 : Int) < 10 ^ a.decimals.val := by positivity
  have hdb : (0 : Int) < 10 ^ b.decimals.val := by positivity
  have hA := isHalfUp_two_mul_bounds hda (mul_nonneg hsa.1 hsa.2.1) hsa.2.2.2
  have hB := isHalfUp_two_mul_bounds hdb (mul_nonneg hsb.1 hsb.2.1) hsb.2.2.2
  have hA' := isHalfUp_two_mul_bounds hda (mul_nonneg hsa'.1 hsa'.2.1) hsa'.2.2.2
  have hB' := isHalfUp_two_mul_bounds hdb (mul_nonneg hsb'.1 hsb'.2.1) hsb'.2.2.2
  have hva := reserve_value_wad_nonneg env a va ha
  have hP_eq : 4 * (a'.reserve.val * a.price_wad.val) * (b'.reserve.val * b.price_wad.val) =
      4 * (a.reserve.val * a.price_wad.val) * (b.reserve.val * b.price_wad.val) := by
    calc 4 * (a'.reserve.val * a.price_wad.val) * (b'.reserve.val * b.price_wad.val)
        = 4 * (a'.reserve.val * b'.reserve.val) * (a.price_wad.val * b.price_wad.val) := by ring
      _ = 4 * (a.reserve.val * a.price_wad.val) * (b.reserve.val * b.price_wad.val) := by rw [hswap]; ring
  have hlo : max (2 * va'.val - 1) 0 * max (2 * vb'.val - 1) 0 * (10 ^ a.decimals.val * 10 ^ b.decimals.val) ≤
      4 * (a'.reserve.val * a.price_wad.val) * (b'.reserve.val * b.price_wad.val) := by
    have h2 := mul_le_mul hA'.1 hB'.1 (mul_nonneg (le_max_right _ _) hdb.le)
      (by have := mul_nonneg hsa'.1 hsa'.2.1; omega)
    linarith
  have hhi : 4 * (a.reserve.val * a.price_wad.val) * (b.reserve.val * b.price_wad.val) <
      (2 * va.val + 1) * (2 * vb.val + 1) * (10 ^ a.decimals.val * 10 ^ b.decimals.val) := by
    have h1 := mul_le_mul_of_nonneg_right hA.2.le (show 0 ≤ 2 * (b.reserve.val * b.price_wad.val) by
      have := mul_nonneg hsb.1 hsb.2.1; omega)
    have h2 := mul_lt_mul_of_pos_left hB.2 (mul_pos (by omega : 0 < 2 * va.val + 1) hda)
    linarith
  exact lt_of_mul_lt_mul_right (by linarith) (mul_pos hda hdb).le

theorem fair_lp_swap_rounding_product_bound (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b a' b' : oracle.lp.LpLeg)
    (hdecA : a'.decimals = a.decimals) (hdecB : b'.decimals = b.decimals)
    (hpA : a'.price_wad = a.price_wad) (hpB : b'.price_wad = b.price_wad)
    (hswap : a'.reserve.val * b'.reserve.val = a.reserve.val * b.reserve.val)
    (va vb va' vb' : Std.I128)
    (ha : oracle.lp.reserve_value_wad env a = ok (.Ok va))
    (hb : oracle.lp.reserve_value_wad env b = ok (.Ok vb))
    (ha' : oracle.lp.reserve_value_wad env a' = ok (.Ok va'))
    (hb' : oracle.lp.reserve_value_wad env b' = ok (.Ok vb')) :
    max (2 * va'.val - 1) 0 * max (2 * vb'.val - 1) 0 < (2 * va.val + 1) * (2 * vb.val + 1) ∧
    max (2 * va.val - 1) 0 * max (2 * vb.val - 1) 0 < (2 * va'.val + 1) * (2 * vb'.val + 1) :=
  ⟨fair_lp_swap_rounding_one_dir env a b a' b' hdecA hdecB hpA hpB hswap va vb va' vb' ha hb ha' hb',
   fair_lp_swap_rounding_one_dir env a' b' a b hdecA.symm hdecB.symm hpA.symm hpB.symm hswap.symm va' vb' va vb ha' hb' ha hb⟩

theorem fair_lp_price_wad_swap_rounding_bound (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b a' b' : oracle.lp.LpLeg) (s : oracle.lp.LpSupply)
    (hdecA : a'.decimals = a.decimals) (hdecB : b'.decimals = b.decimals)
    (hpA : a'.price_wad = a.price_wad) (hpB : b'.price_wad = b.price_wad)
    (hswap : a'.reserve.val * b'.reserve.val = a.reserve.val * b.reserve.val)
    (p p' : Std.I128)
    (hp : oracle.lp.fair_lp_price_wad env a b s = ok (.Ok p))
    (hp' : oracle.lp.fair_lp_price_wad env a' b' s = ok (.Ok p'))
    (K : Nat) (hK : 1 ≤ K) :
    ∃ va vb va' vb' S : Std.I128,
      oracle.lp.reserve_value_wad env a = ok (.Ok va) ∧
      oracle.lp.reserve_value_wad env b = ok (.Ok vb) ∧
      oracle.lp.reserve_value_wad env a' = ok (.Ok va') ∧
      oracle.lp.reserve_value_wad env b' = ok (.Ok vb') ∧
      oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S) ∧
      0 < S.val ∧
      ((K : Int) ≤ va'.val ∧ (K : Int) ≤ vb'.val →
        (2 * (K : Int) - 1) * (p'.val * S.val) ≤
          2 * (K : Int) * (Nat.sqrt ((2 * va.val.toNat + 1) * (2 * vb.val.toNat + 1)) : Int) * 10 ^ 18 +
            2 * ((K : Int) - 1) * 10 ^ 18) := by
  obtain ⟨va, vb, S, ha, hb, hS, _⟩ := fair_lp_ok_formula env a b s p hp
  obtain ⟨va', vb', S', ha', hb', hS', hfl'⟩ := fair_lp_ok_formula env a' b' s p' hp'
  rw [show S' = S by rw [hS] at hS'; exact core.result.Result.Ok.inj (SorobanLeanAeneas.Tactics.unwrap_ok_inj hS'.symm)] at hfl'
  have hSpos : 0 < S.val := by
    refine try_amount_to_wad_pos s.total_shares s.decimals S ?_ hS
    by_contra hle; rw [fair_lp_price_wad_rejects_degenerate env a b s (by omega)] at hp
    exact ok_ne_err_contradiction hp
  refine ⟨va, vb, va', vb', S, ha, hb, ha', hb', hS, hSpos, fun ⟨hKa, hKb⟩ => ?_⟩
  have ⟨hbound, _⟩ := fair_lp_swap_rounding_product_bound env a b a' b' hdecA hdecB hpA hpB hswap va vb va' vb' ha hb ha' hb'
  have hva := reserve_value_wad_nonneg env a va ha; have hvb := reserve_value_wad_nonneg env b vb hb
  have hva' := reserve_value_wad_nonneg env a' va' ha'; have hvb' := reserve_value_wad_nonneg env b' vb' hb'
  rw [max_eq_left (by omega), max_eq_left (by omega)] at hbound
  have hsq_le : (2 * (K : Int) - 1) ^ 2 * (va'.val * vb'.val) <
      (K : Int) ^ 2 * ((2 * va.val + 1) * (2 * vb.val + 1)) := by
    have h1 := mul_le_mul (by nlinarith : (2 * (K : Int) - 1) * va'.val ≤ (K : Int) * (2 * va'.val - 1))
      (by nlinarith : (2 * (K : Int) - 1) * vb'.val ≤ (K : Int) * (2 * vb'.val - 1))
      (mul_nonneg (by omega) hvb') (mul_nonneg (by omega) (by omega))
    have h2 := mul_lt_mul_of_pos_left hbound (by positivity : (0 : Int) < (K : Int) ^ 2)
    linarith
  have hnat_sq : (2 * K - 1) ^ 2 * (va'.val.toNat * vb'.val.toNat) <
      K ^ 2 * ((2 * va.val.toNat + 1) * (2 * vb.val.toNat + 1)) := by
    zify; rwa [Nat.cast_sub (by omega), Int.toNat_of_nonneg hva', Int.toNat_of_nonneg hvb',
      Int.toNat_of_nonneg hva, Int.toNat_of_nonneg hvb]
  set M := (2 * va.val.toNat + 1) * (2 * vb.val.toNat + 1)
  set r' := Nat.sqrt (va'.val.toNat * vb'.val.toNat)
  have hlt_sq : ((2 * K - 1) * r') * ((2 * K - 1) * r') < (K * (Nat.sqrt M + 1)) * (K * (Nat.sqrt M + 1)) := by
    calc ((2 * K - 1) * r') * ((2 * K - 1) * r')
        = (2 * K - 1) ^ 2 * (r' * r') := by ring
      _ ≤ (2 * K - 1) ^ 2 * (va'.val.toNat * vb'.val.toNat) := Nat.mul_le_mul_left _ (Nat.sqrt_le _)
      _ < K ^ 2 * M := hnat_sq
      _ < K ^ 2 * ((Nat.sqrt M + 1) * (Nat.sqrt M + 1)) := Nat.mul_lt_mul_of_pos_left (Nat.lt_succ_sqrt M) (by positivity)
      _ = (K * (Nat.sqrt M + 1)) * (K * (Nat.sqrt M + 1)) := by ring
  have hlt_lin := Nat.mul_self_lt_mul_self_iff.mp hlt_sq
  have hnat_le : (2 * K - 1) * r' ≤ K * Nat.sqrt M + K - 1 := by
    have : K * (Nat.sqrt M + 1) = K * Nat.sqrt M + K := by ring
    omega
  have hle_int : (2 * (K : Int) - 1) * (r' : Int) ≤ (K : Int) * (Nat.sqrt M : Int) + ((K : Int) - 1) := by
    have := Int.ofNat_le.mpr hnat_le
    rw [Nat.cast_mul, Nat.cast_sub (by omega), Nat.cast_sub (by omega)] at this
    push_cast at this; linarith
  calc (2 * (K : Int) - 1) * (p'.val * S.val)
      ≤ (2 * (K : Int) - 1) * (2 * (r' : Int) * 10 ^ 18) := mul_le_mul_of_nonneg_left hfl'.1 (by omega)
    _ ≤ 2 * ((K : Int) * (Nat.sqrt M : Int) + ((K : Int) - 1)) * 10 ^ 18 := by
        nlinarith [show (0 : Int) < 10 ^ 18 by positivity]
    _ = 2 * (K : Int) * (Nat.sqrt M : Int) * 10 ^ 18 + 2 * ((K : Int) - 1) * 10 ^ 18 := by ring

theorem fair_lp_price_wad_monotone (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b a' b' : oracle.lp.LpLeg) (s s' : oracle.lp.LpSupply)
    (hdecA : a'.decimals = a.decimals) (hdecB : b'.decimals = b.decimals)
    (hdecS : s'.decimals = s.decimals)
    (hresA : a.reserve.val ≤ a'.reserve.val) (hresB : b.reserve.val ≤ b'.reserve.val)
    (hpA : a.price_wad.val ≤ a'.price_wad.val) (hpB : b.price_wad.val ≤ b'.price_wad.val)
    (hsh : s'.total_shares.val ≤ s.total_shares.val)
    (p p' : Std.I128)
    (hp : oracle.lp.fair_lp_price_wad env a b s = ok (.Ok p))
    (hp' : oracle.lp.fair_lp_price_wad env a' b' s' = ok (.Ok p')) :
    p.val ≤ p'.val := by
  obtain ⟨va, vb, S, ha, hb, hS, hfl⟩ := fair_lp_ok_formula env a b s p hp
  obtain ⟨va', vb', S', ha', hb', hS', hfl'⟩ := fair_lp_ok_formula env a' b' s' p' hp'
  have hsa := reserve_value_wad_spec env a; rw [ha, WP.spec_ok] at hsa
  have hsb := reserve_value_wad_spec env b; rw [hb, WP.spec_ok] at hsb
  have hsa' := reserve_value_wad_spec env a'; rw [ha', WP.spec_ok, hdecA] at hsa'
  have hsb' := reserve_value_wad_spec env b'; rw [hb', WP.spec_ok, hdecB] at hsb'
  have hva_le : va.val ≤ va'.val := IsHalfUp.mono (by positivity) (mul_le_mul hresA hpA hsa.2.1 hsa'.1) hsa.2.2.2 hsa'.2.2.2
  have hvb_le : vb.val ≤ vb'.val := IsHalfUp.mono (by positivity) (mul_le_mul hresB hpB hsb.2.1 hsb'.1) hsb.2.2.2 hsb'.2.2.2
  have hsS := try_amount_to_wad_spec s.total_shares s.decimals; rw [hS, WP.spec_ok] at hsS
  have hsS' := try_amount_to_wad_spec s'.total_shares s'.decimals; rw [hS', WP.spec_ok, hdecS] at hsS'
  have hSpos : 0 < S.val := by
    have : 0 < s.total_shares.val := by
      by_contra hle; rw [fair_lp_price_wad_rejects_degenerate env a b s (by omega)] at hp; simp at hp
    rw [hsS.2.2]; positivity
  have hS'pos : 0 < S'.val := by
    have : 0 < s'.total_shares.val := by
      by_contra hle; rw [fair_lp_price_wad_rejects_degenerate env a' b' s' (by omega)] at hp'; simp at hp'
    rw [hsS'.2.2]; positivity
  have hSle : S'.val ≤ S.val := by rw [hsS'.2.2, hsS.2.2]; exact mul_le_mul_of_nonneg_right hsh (by positivity)
  have hnat_le := Nat.sqrt_le_sqrt (Nat.mul_le_mul (by omega : va.val.toNat ≤ va'.val.toNat) (by omega : vb.val.toNat ≤ vb'.val.toNat))
  have hnum_le : 2 * (Nat.sqrt (va.val.toNat * vb.val.toNat) : Int) * 10 ^ 18 ≤
      2 * (Nat.sqrt (va'.val.toNat * vb'.val.toNat) : Int) * 10 ^ 18 := by
    nlinarith [show (0 : Int) < 10 ^ 18 by positivity]
  have hnn : 0 ≤ p.val := by
    by_contra hneg
    nlinarith [hfl.2, show (0 : Int) ≤ 2 * (Nat.sqrt (va.val.toNat * vb.val.toNat) : Int) * 10 ^ 18 by positivity]
  by_contra hgt; nlinarith [hfl.1, hfl'.2]

private theorem isHalfUp_add_ceil_bound {r Δ p d q q' : Int} (hd : 0 < d) (_hΔ : 0 ≤ Δ) (_hp : 0 ≤ p)
    (hq : IsHalfUp (r * p) d q) (hq' : IsHalfUp ((r + Δ) * p) d q') :
    q' ≤ q + (Δ * p + d - 1) / d := by
  set c := (Δ * p + d - 1) / d
  have hc := Int.mul_ediv_add_emod (Δ * p + d - 1) d; rw [Int.mul_comm] at hc
  have hrem := Int.emod_lt_of_pos (Δ * p + d - 1) hd
  have hrem0 := Int.emod_nonneg (Δ * p + d - 1) (Int.ne_of_gt hd)
  have hcd : Δ * p ≤ c * d := by linarith
  have hmul : 2 * q' * d < 2 * (q + c + 1) * d := by
    calc 2 * q' * d ≤ 2 * (r * p) + 2 * (Δ * p) + d := by linarith [hq'.1]
      _ < 2 * q * d + 2 * d + 2 * (c * d) := by linarith [hq.2]
      _ = 2 * (q + c + 1) * d := by ring
  nlinarith

theorem fair_lp_price_wad_donation_balanced_bound (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (Δ : Std.I128)
    (hΔ : 0 ≤ Δ.val)
    (a' : oracle.lp.LpLeg)
    (ha'_eq : a' = { a with reserve := ⟨a.reserve.bv + Δ.bv⟩ })
    (hres' : a'.reserve.val = a.reserve.val + Δ.val)
    (p p' : Std.I128)
    (hp : oracle.lp.fair_lp_price_wad env a b s = ok (.Ok p))
    (hp' : oracle.lp.fair_lp_price_wad env a' b s = ok (.Ok p')) :
    ∃ va vb va' S : Std.I128,
      oracle.lp.reserve_value_wad env a = ok (.Ok va) ∧
      oracle.lp.reserve_value_wad env b = ok (.Ok vb) ∧
      oracle.lp.reserve_value_wad env a' = ok (.Ok va') ∧
      oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S) ∧
      0 < S.val ∧
      (let vΔ_ceil := (Δ.val * a.price_wad.val + 10 ^ a.decimals.val - 1) / 10 ^ a.decimals.val
       va'.val ≤ va.val + vΔ_ceil ∧
       p'.val * S.val ≤ (va'.val + vb.val) * 10 ^ 18 ∧
       (vb.val ≤ va.val →
         p'.val * S.val ≤
           (2 * (Nat.sqrt (va.val.toNat * vb.val.toNat) : Int) + vΔ_ceil + 1) * 10 ^ 18) ∧
       (va.val = vb.val →
         p'.val * S.val ≤ (2 * va.val + vΔ_ceil) * 10 ^ 18)) := by
  obtain ⟨va, vb, S, ha, hb, hS, _⟩ := fair_lp_ok_formula env a b s p hp
  obtain ⟨va', vb', S', ha', hb', hS', hfl'⟩ := fair_lp_ok_formula env a' b s p' hp'
  rw [show vb' = vb by rw [hb] at hb'; exact core.result.Result.Ok.inj (SorobanLeanAeneas.Tactics.unwrap_ok_inj hb'.symm),
      show S' = S by rw [hS] at hS'; exact core.result.Result.Ok.inj (SorobanLeanAeneas.Tactics.unwrap_ok_inj hS'.symm)] at hfl'
  have hsa := reserve_value_wad_spec env a; rw [ha, WP.spec_ok] at hsa
  have hsa' := reserve_value_wad_spec env a'
  rw [ha', WP.spec_ok, show a'.decimals = a.decimals by rw [ha'_eq],
      show a'.price_wad = a.price_wad by rw [ha'_eq], hres'] at hsa'
  have hda : (0 : Int) < 10 ^ a.decimals.val := by positivity
  have hva_le := isHalfUp_add_ceil_bound hda hΔ hsa.2.1 hsa.2.2.2 hsa'.2.2.2
  have hva := reserve_value_wad_nonneg env a va ha; have hvb := reserve_value_wad_nonneg env b vb hb
  have hva' := reserve_value_wad_nonneg env a' va' ha'
  have hsS := try_amount_to_wad_spec s.total_shares s.decimals; rw [hS, WP.spec_ok] at hsS
  have hSpos : 0 < S.val := by
    have : 0 < s.total_shares.val := by
      by_contra hle; rw [fair_lp_price_wad_rejects_degenerate env a b s (by omega)] at hp; simp at hp
    rw [hsS.2.2]; positivity
  set vΔ_ceil := (Δ.val * a.price_wad.val + 10 ^ a.decimals.val - 1) / 10 ^ a.decimals.val
  have hvΔ_nn : 0 ≤ vΔ_ceil := Int.ediv_nonneg (by nlinarith [mul_nonneg hΔ hsa.2.1]) hda.le
  have hamgm : 2 * (Nat.sqrt (va'.val.toNat * vb.val.toNat) : Int) ≤ va'.val + vb.val := by
    have hsq : (2 * Nat.sqrt (va'.val.toNat * vb.val.toNat)) ^ 2 ≤ (va'.val.toNat + vb.val.toNat) ^ 2 := by
      calc (2 * Nat.sqrt (va'.val.toNat * vb.val.toNat)) ^ 2
          = 4 * (Nat.sqrt (va'.val.toNat * vb.val.toNat) * Nat.sqrt (va'.val.toNat * vb.val.toNat)) := by ring
        _ ≤ 4 * (va'.val.toNat * vb.val.toNat) := Nat.mul_le_mul_left 4 (Nat.sqrt_le _)
        _ ≤ (va'.val.toNat + vb.val.toNat) ^ 2 := by zify; nlinarith [sq_nonneg ((va'.val.toNat : Int) - vb.val.toNat)]
    have hle := (Nat.pow_le_pow_iff_left (by omega : 2 ≠ 0)).mp hsq
    zify at hle; rwa [Int.toNat_of_nonneg hva', Int.toNat_of_nonneg hvb] at hle
  have hspot : p'.val * S.val ≤ (va'.val + vb.val) * 10 ^ 18 :=
    le_trans hfl'.1 (by nlinarith [show (0 : Int) < 10 ^ 18 by positivity])
  refine ⟨va, vb, va', S, ha, hb, ha', hS, hSpos, hva_le, hspot, ?_, fun _ =>
    le_trans hspot (by nlinarith [show (0 : Int) < 10 ^ 18 by positivity])⟩
  intro hbal
  set r := Nat.sqrt (va.val.toNat * vb.val.toNat)
  set r' := Nat.sqrt (va'.val.toNat * vb.val.toNat)
  have hvb_le_r : vb.val.toNat ≤ r := Nat.le_sqrt.mpr (Nat.mul_le_mul_right _ (by omega))
  have hlt_prod : 4 * (va'.val.toNat * vb.val.toNat) < (2 * (r + 1) + vΔ_ceil.toNat) ^ 2 := by
    have h1 := Nat.mul_le_mul_left 4 (Nat.mul_le_mul_right vb.val.toNat (show va'.val.toNat ≤ va.val.toNat + vΔ_ceil.toNat by omega))
    have h2 : va.val.toNat * vb.val.toNat < (r + 1) ^ 2 := by rw [sq]; exact Nat.lt_succ_sqrt _
    nlinarith
  have hlt_r' : 2 * r' < 2 * (r + 1) + vΔ_ceil.toNat :=
    (Nat.pow_lt_pow_iff_left (by omega : 2 ≠ 0)).mp <| by
      calc (2 * r') ^ 2 = 4 * (r' * r') := by ring
        _ ≤ 4 * (va'.val.toNat * vb.val.toNat) := Nat.mul_le_mul_left 4 (Nat.sqrt_le _)
        _ < (2 * (r + 1) + vΔ_ceil.toNat) ^ 2 := hlt_prod
  have hle_int : 2 * (r' : Int) ≤ 2 * (r : Int) + vΔ_ceil + 1 := by
    zify at hlt_r'; rw [Int.toNat_of_nonneg hvΔ_nn] at hlt_r'; omega
  exact le_trans hfl'.1 (by nlinarith [show (0 : Int) < 10 ^ 18 by positivity])

theorem stableG_at_sum_nonneg (x y a : Int) (hx : 0 ≤ x) (hy : 0 ≤ y) :
    0 ≤ stableG (4 * x * y) a (x + y) (x + y) := by
  rw [show stableG (4 * x * y) a (x + y) (x + y) = (x + y) * (x - y) ^ 2 by unfold stableG; ring]
  exact mul_nonneg (by omega) (sq_nonneg _)

private theorem stableG_nonpos_of_sq_le (x y a D : Int)
    (hx : 0 ≤ x) (hy : 0 ≤ y) (ha : 1 ≤ a) (hD0 : 0 ≤ D) (hsq : D ^ 2 ≤ 4 * x * y) :
    stableG (4 * x * y) a (x + y) D ≤ 0 := by
  have ham : D ≤ x + y := by
    have : D ^ 2 ≤ (x + y) ^ 2 := by nlinarith [sq_nonneg (x - y)]
    nlinarith
  have h1 : D ^ 3 ≤ 4 * x * y * D := by nlinarith
  have h2 := mul_le_mul_of_nonneg_left ham (show 0 ≤ 4 * x * y * a by positivity)
  unfold stableG; linarith

theorem stableG_at_two_sqrt_nonpos (x y : Nat) (a : Int) (ha : 1 ≤ a) :
    stableG (4 * x * y) a (x + y) (2 * (Nat.sqrt (x * y) : Int)) ≤ 0 := by
  apply stableG_nonpos_of_sq_le (x : Int) (y : Int) a _ (by positivity) (by positivity) ha (by positivity)
  have hnat : Nat.sqrt (x * y) * Nat.sqrt (x * y) ≤ x * y := Nat.sqrt_le (x * y)
  have : ((Nat.sqrt (x * y) : Int) * (Nat.sqrt (x * y) : Int)) ≤ (x : Int) * y := by exact_mod_cast hnat
  nlinarith

theorem solve_stable_d_tight_bounds (env : oracle_soroban_sdk_aeneas_shim.Env)
    (xa xb : Std.I128) (amp : Std.U128) (D : oracle_soroban_sdk_aeneas_shim.U256)
    (h : oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Ok D)) :
    0 < xa.val ∧ 0 < xb.val ∧ xa.val ≤ 10 ^ 34 ∧ xb.val ≤ 10 ^ 34 ∧
    (1 ≤ amp.val ∧ amp.val ≤ 1000000) ∧
    2 * (Nat.sqrt (xa.val.toNat * xb.val.toNat) : Int) ≤ (D.val : Int) + 1 ∧
    (D.val : Int) ≤ xa.val + xb.val + 5 := by
  obtain ⟨hxa0, hxb0, hxa1, hxb1, hamp, hpost⟩ := solve_stable_d_ok_post env xa xb amp D h
  set xs := (min xa.val xb.val).toNat; set xl := (max xa.val xb.val).toNat
  have hprod : xs * xl = xa.val.toNat * xb.val.toNat := by
    zify; rw [Int.toNat_of_nonneg (by omega), Int.toNat_of_nonneg (by omega),
      Int.toNat_of_nonneg (by omega), Int.toNat_of_nonneg (by omega)]
    by_cases hle : xa.val ≤ xb.val <;> simp [hle, mul_comm]
  have ⟨hbr_le, hbr_gt⟩ := post_brackets xs xl (2 * amp.val) D (by omega) (by omega) (by omega) hpost
  have hlo : 2 * (Nat.sqrt (xa.val.toNat * xb.val.toNat) : Int) ≤ (D.val : Int) + 1 := by
    have hgn := stableG_at_two_sqrt_nonpos xs xl (2 * amp.val) (by omega)
    have hlt := hbr_le (2 * (Nat.sqrt (xs * xl) : Int)) (by simpa using hgn)
    rw [hprod] at hlt; omega
  have hhi : (D.val : Int) ≤ xa.val + xb.val + 5 := by
    have hgp := stableG_at_sum_nonneg xs xl (2 * amp.val) (by omega) (by omega)
    have hK : (0 : Int) < 4 * xs * xl := by
      have : (0 : Int) < xs := by omega
      have : (0 : Int) < xl := by omega
      positivity
    have hgs : stableG (4 * xs * xl) (2 * amp.val) (xs + xl) (xs + xl) <
        stableG (4 * xs * xl) (2 * amp.val) (xs + xl) (xs + xl + 1) :=
      stableG_strict hK (by omega) (by omega)
    have hbr_gt' : ∀ z : Int, 0 < stableG (4 * xs * xl) (2 * (amp.val : Int)) (xs + xl) z →
        (D.val : Int) - 5 < z := by simpa using hbr_gt
    have hgt := hbr_gt' (xs + xl + 1) (by linarith)
    omega
  exact ⟨hxa0, hxb0, hxa1, hxb1, hamp, hlo, hhi⟩

private theorem solve_stable_d_balanced_exact_spec (env : oracle_soroban_sdk_aeneas_shim.Env)
    (x : Std.I128) (amp : Std.U128)
    (hx0 : 0 < x.val) (hx1 : x.val ≤ 10 ^ 34) (hamp1 : 1 ≤ amp.val) (hamp2 : amp.val ≤ 1000000) :
    oracle.lp_stable.solve_stable_d env x x amp ⦃ r =>
      ∃ D : oracle_soroban_sdk_aeneas_shim.U256, r = .Ok D ∧ D.val = 2 * x.val.toNat ⦄ := by
  have h0 : (0#i128 : Std.I128).val = 0 := by simp
  have hca := hcast_u128_val x (by omega)
  have hamp : 1 ≤ amp.val ∧ amp.val ≤ 1000000 := ⟨hamp1, hamp2⟩
  obtain ⟨M, hM, hMv⟩ := max_normalized_reserve_eq
  unfold oracle.lp_stable.solve_stable_d
  simp only [show ¬ (x ≤ 0#i128) by rw [IScalar.le_equiv, h0]; omega, ↓reduceIte,
    core.ops.range.RangeInclusive.new, bind_ok, amp_contains, hamp, lift, hM,
    show ¬ (IScalar.hcast .U128 x > M) by simp only [gt_iff_lt, UScalar.lt_equiv]; omega,
    and_self, decide_true]
  have hN : (oracle.lp_stable.N_COINS).val = 2 := by unfold oracle.lp_stable.N_COINS; rfl
  step as ⟨n, hn⟩; step as ⟨one, hone⟩
  rw [show core.cmp.impls.OrdI128.min x x = x from IScalar.eq_of_val_eq (by simp [core.cmp.impls.OrdI128.min_val]),
      show core.cmp.impls.OrdI128.max x x = x from IScalar.eq_of_val_eq (by simp [core.cmp.impls.OrdI128.max_val])]
  step as ⟨xs, hxs⟩; step as ⟨xl, hxl⟩
  have hxsv : xs.val = x.val.toNat := by zify; omega
  have hxlv : xl.val = x.val.toNat := by zify; omega
  step with oracle_soroban_sdk_aeneas_shim.U256.add_spec xs xl (by omega) as ⟨sum, hsum⟩
  step as ⟨u, hu⟩
  step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec u n (by rw [hu, hn, hN]; omega) as ⟨ann, hann⟩
  step as ⟨d, hd⟩; subst d
  unfold oracle.lp_stable.solve_stable_d_loop
  apply loop.spec_decr_nat
    (fun _ : core.ops.range.Range Std.U32 × oracle_soroban_sdk_aeneas_shim.U256 => (0 : Nat))
    (fun st => st = ({ start := 0#u32, «end» := oracle.lp_stable.MAX_D_ITERATIONS }, sum))
  · rintro ⟨it, d0⟩ hst
    obtain ⟨hit, hd0⟩ := Prod.mk.inj hst; subst hit; subst d0
    unfold oracle.lp_stable.solve_stable_d_loop.body
    step with core.iter.range.IteratorRange.next_UScalar_some_spec clone_u32 lt_u32
      ⟨0#u32, oracle.lp_stable.MAX_D_ITERATIONS⟩ (by unfold oracle.lp_stable.MAX_D_ITERATIONS; simp)
      as ⟨o, it1, ho, _, _⟩
    subst ho; simp only
    have hsum_v : sum.val = 2 * x.val.toNat := by omega
    have hn2 : n.val = 2 := by rw [hn]; exact hN
    have hannv : ann.val = 2 * amp.val := by rw [hann, hu, hn2]; ring
    have hsum_le : sum.val ≤ 2 * 10 ^ 34 := by omega
    have hsum_sq : sum.val * sum.val ≤ 2 ^ 256 - 1 :=
      le_trans (Nat.mul_le_mul hsum_le hsum_le) (by norm_num)
    step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec sum sum hsum_sq as ⟨u_sq, hu_sq⟩
    step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec xs n (by rw [hn2]; omega) as ⟨u1_d, hu1_d⟩
    step with oracle_soroban_sdk_aeneas_shim.U256.div_spec u_sq u1_d (by rw [hu1_d, hn2]; omega) as ⟨d_p, hd_p⟩
    have hdp1 : d_p.val = 2 * x.val.toNat := by
      rw [hd_p, hu_sq, hu1_d, hsum_v, hxsv, hn2,
          show 2 * x.val.toNat * (2 * x.val.toNat) = (2 * x.val.toNat) * (x.val.toNat * 2) by ring,
          Nat.mul_div_cancel _ (by omega)]
    step with oracle_soroban_sdk_aeneas_shim.U256.checked_mul_spec d_p sum as ⟨o1, ho1⟩
    obtain ⟨val, rfl, hval⟩ := ho1 (by rw [hdp1, ← hsum_v]; exact hsum_sq)
    simp only [core.option.Option.ok_or, bind_ok, core.result.Result.Insts.CoreOpsTry.branch]
    step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec xl n (by rw [hn2]; omega) as ⟨u2_d, hu2_d⟩
    step with oracle_soroban_sdk_aeneas_shim.U256.div_spec val u2_d (by rw [hu2_d, hn2]; omega) as ⟨d_p1, hd_p1⟩
    have hdp1' : d_p1.val = 2 * x.val.toNat := by
      rw [hd_p1, hval, hdp1, hsum_v, hu2_d, hxlv, hn2,
          show 2 * x.val.toNat * (2 * x.val.toNat) = (2 * x.val.toNat) * (x.val.toNat * 2) by ring,
          Nat.mul_div_cancel _ (by omega)]
    step as ⟨d_prev, hd_prev⟩; subst d_prev
    have hann_sum : ann.val * sum.val ≤ (2 * 10 ^ 6) * (2 * 10 ^ 34) := Nat.mul_le_mul (by omega) (by omega)
    step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec ann sum (le_trans hann_sum (by norm_num)) as ⟨u3, hu3⟩
    step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec n d_p1 (by rw [hn2, hdp1']; omega) as ⟨u4, hu4⟩
    have hu4_le : u4.val ≤ 2 * (2 * 10 ^ 34) := by rw [hu4, hn2, hdp1']; omega
    step with oracle_soroban_sdk_aeneas_shim.U256.add_spec u3 u4 (by rw [hu3]; omega) as ⟨u5, hu5⟩
    step with oracle_soroban_sdk_aeneas_shim.U256.checked_mul_spec u5 sum as ⟨o2, ho2⟩
    have hu5_sum_le : u5.val * sum.val ≤ 2 ^ 256 - 1 :=
      le_trans (Nat.mul_le_mul (show u5.val ≤ (2 * 10 ^ 6) * (2 * 10 ^ 34) + 2 * (2 * 10 ^ 34) by rw [hu5, hu3]; omega)
        (show sum.val ≤ 2 * 10 ^ 34 by omega)) (by norm_num)
    obtain ⟨val1, rfl, hval1⟩ := ho2 hu5_sum_le; simp only [bind_ok]
    step with oracle_soroban_sdk_aeneas_shim.U256.sub_spec ann one (by omega) as ⟨u6, hu6⟩
    have hu6_sum : u6.val * sum.val ≤ (2 * 10 ^ 6) * (2 * 10 ^ 34) := Nat.mul_le_mul (by omega) (by omega)
    step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec u6 sum (le_trans hu6_sum (by norm_num)) as ⟨u7, hu7⟩
    step with oracle_soroban_sdk_aeneas_shim.U256.add_spec n one (by omega) as ⟨u8, hu8⟩
    step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec u8 d_p1 (by rw [hu8, hn2, hone, hdp1']; omega) as ⟨u9, hu9⟩
    have hu9_le : u9.val ≤ 3 * (2 * 10 ^ 34) := by rw [hu9, hu8, hn2, hone, hdp1']; omega
    step with oracle_soroban_sdk_aeneas_shim.U256.add_spec u7 u9 (by rw [hu7]; omega) as ⟨den, hden⟩
    have hden_val : den.val = (2 * amp.val + 2) * (2 * x.val.toNat) := by
      rw [hden, hu7, hu9, hu6, hu8, hannv, hsum_v, hn2, hone, hdp1']
      zify; rw [Nat.cast_sub (by omega)]; push_cast; ring
    have hden_pos : den.val ≠ 0 := by rw [hden_val]; exact Nat.mul_ne_zero (by omega) (by omega)
    step with oracle_soroban_sdk_aeneas_shim.U256.div_spec val1 den hden_pos as ⟨d1, hd1⟩
    have hd1_val : d1.val = 2 * x.val.toNat := by
      rw [hd1, hval1, hu5, hu3, hu4, hannv, hsum_v, hn2, hdp1', hden_val,
          show (2 * amp.val * (2 * x.val.toNat) + 2 * (2 * x.val.toNat)) * (2 * x.val.toNat) =
            (2 * x.val.toNat) * ((2 * amp.val + 2) * (2 * x.val.toNat)) by ring,
          Nat.mul_div_cancel _ (by rw [← hden_val]; exact Nat.pos_of_ne_zero hden_pos)]
    simp only [oracle_soroban_sdk_aeneas_shim.U256.ge_eq, bind_ok, show sum.val ≤ d1.val by omega, decide_true, ↓reduceIte]
    step with oracle_soroban_sdk_aeneas_shim.U256.sub_spec d1 sum (by omega) as ⟨diff, hdiff⟩
    simp only [oracle_soroban_sdk_aeneas_shim.U256.le_eq, bind_ok, show diff.val ≤ one.val by omega, decide_true, ↓reduceIte, WP.spec_ok]
    exact ⟨d1, rfl, hd1_val⟩
  · rfl

theorem solve_stable_d_balanced_exact (env : oracle_soroban_sdk_aeneas_shim.Env)
    (x : Std.I128) (amp : Std.U128)
    (hx0 : 0 < x.val) (hx1 : x.val ≤ 10 ^ 34) (hamp1 : 1 ≤ amp.val) (hamp2 : amp.val ≤ 1000000) :
    ∃ D : oracle_soroban_sdk_aeneas_shim.U256,
      oracle.lp_stable.solve_stable_d env x x amp = ok (.Ok D) ∧ D.val = 2 * x.val.toNat := by
  obtain ⟨r, hr, D, rfl, hD⟩ := spec_ok_eq (solve_stable_d_balanced_exact_spec env x amp hx0 hx1 hamp1 hamp2)
  exact ⟨D, hr, hD⟩

private theorem stableG_donation_diff_nonneg (x y a D Δ : Int)
    (hy : 1 ≤ y) (hyx : y ≤ x) (_ha : 2 ≤ a) (hΔ : 0 ≤ Δ)
    (hDlo : 4 * x * y ≤ D ^ 2) (hDhi : D ≤ x + y) (hD0 : 0 < D) :
    0 ≤ x * stableG (4 * (x + Δ) * y) a (x + Δ + y) (D + Δ) -
        (x + Δ) * stableG (4 * x * y) a (x + y) D := by
  have hK : 0 < 4 * x * y := by nlinarith
  have hDpos : 2 * y ≤ D := by
    have : (2 * y) ^ 2 ≤ D ^ 2 := by nlinarith
    nlinarith
  have hderiv : D ^ 3 + 4 * x ^ 2 * y ≤ 3 * x * D ^ 2 := by
    nlinarith [mul_le_mul_of_nonneg_right hDlo (show 0 ≤ 3 * x - D by omega),
      mul_nonneg hK.le (show 0 ≤ 2 * x - D by omega)]
  rw [show x * stableG (4 * (x + Δ) * y) a (x + Δ + y) (D + Δ) - (x + Δ) * stableG (4 * x * y) a (x + y) D =
      Δ * ((3 * x * D ^ 2 - D ^ 3 - 4 * x ^ 2 * y) + Δ * (x * (3 * D - 4 * y) + x * Δ)) by unfold stableG; ring]
  exact mul_nonneg hΔ (add_nonneg (by linarith)
    (mul_nonneg hΔ (by nlinarith [show 0 ≤ 3 * D - 4 * y by omega, show 0 ≤ x by omega])))

theorem stableG_donation_larger_leg (x y a D Δ : Int)
    (hy : 1 ≤ y) (hyx : y ≤ x) (ha : 2 ≤ a) (hΔ : 0 ≤ Δ)
    (hDlo : 4 * x * y ≤ D ^ 2) (hDhi : D ≤ x + y)
    (hG : 0 ≤ stableG (4 * x * y) a (x + y) D) :
    0 ≤ stableG (4 * (x + Δ) * y) a (x + Δ + y) (D + Δ) := by
  have hD0 : 0 < D := by
    by_contra hc; linarith [stableG_neg (K := 4 * x * y) (a := a) (S := x + y) (u := D) (by nlinarith) (by omega) (by omega) (by omega)]
  have hdiff := stableG_donation_diff_nonneg x y a D Δ hy hyx ha hΔ hDlo hDhi hD0
  have hxG : 0 ≤ (x + Δ) * stableG (4 * x * y) a (x + y) D := mul_nonneg (by omega) hG
  exact nonneg_of_mul_nonneg_right (by linarith) (by omega : 0 < x)

private theorem stableG_strict_pos_donation (x y a D Δ : Int)
    (hy : 1 ≤ y) (hyx : y ≤ x) (ha : 2 ≤ a) (hΔ : 0 ≤ Δ)
    (hDlo : 4 * x * y ≤ D ^ 2) (hDhi : D ≤ x + y)
    (hG : 0 < stableG (4 * x * y) a (x + y) D) :
    0 < stableG (4 * (x + Δ) * y) a (x + Δ + y) (D + Δ) := by
  have hD0 : 0 < D := by
    by_contra hc; linarith [stableG_neg (K := 4 * x * y) (a := a) (S := x + y) (u := D) (by nlinarith) (by omega) (by omega) (by omega)]
  have hdiff := stableG_donation_diff_nonneg x y a D Δ hy hyx ha hΔ hDlo hDhi hD0
  have hxG : 0 < (x + Δ) * stableG (4 * x * y) a (x + y) D := mul_pos (by omega) hG
  exact pos_of_mul_pos_right (by linarith : 0 < x * _) (by omega : 0 ≤ x)

theorem solve_stable_d_donation_bound (env : oracle_soroban_sdk_aeneas_shim.Env)
    (xa xb xa' : Std.I128) (amp : Std.U128) (Δ : Int)
    (hΔ : 0 ≤ Δ) (hxa' : xa'.val = xa.val + Δ)
    (D1 D2 : oracle_soroban_sdk_aeneas_shim.U256)
    (h1 : oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Ok D1))
    (h2 : oracle.lp_stable.solve_stable_d env xa' xb amp = ok (.Ok D2)) :
    (D2.val : Int) ≤ xa.val + xb.val + Δ + 5 ∧
    (xb.val ≤ xa.val → (D2.val : Int) ≤ (D1.val : Int) + Δ + 5) := by
  obtain ⟨hxa0, hxb0, _, _, hamp, _, _⟩ := solve_stable_d_tight_bounds env xa xb amp D1 h1
  obtain ⟨hxa'0, hxb'0, _, _, _, _, hD2hi⟩ := solve_stable_d_tight_bounds env xa' xb amp D2 h2
  refine ⟨by linarith, fun hxb_le => ?_⟩
  by_cases hwrap : xa.val + xb.val ≤ (D1.val : Int)
  · linarith
  · obtain ⟨_, _, _, _, _, hpost1⟩ := solve_stable_d_ok_post env xa xb amp D1 h1
    obtain ⟨_, _, _, _, _, hpost2⟩ := solve_stable_d_ok_post env xa' xb amp D2 h2
    rw [show (min xa.val xb.val).toNat = xb.val.toNat by omega,
        show (max xa.val xb.val).toNat = xa.val.toNat by omega] at hpost1
    rw [show (min xa'.val xb.val).toNat = xb.val.toNat by omega,
        show (max xa'.val xb.val).toNat = xa'.val.toNat by omega] at hpost2
    have hG1_strict : 0 < stableG (4 * (xa.val.toNat : Int) * (xb.val.toNat : Int)) (2 * amp.val)
        ((xa.val.toNat : Int) + (xb.val.toNat : Int)) ((D1.val : Int) + 1) := by
      have hG1 : 0 < stableG (4 * (xb.val.toNat : Int) * (xa.val.toNat : Int)) (2 * amp.val)
          ((xb.val.toNat : Int) + (xa.val.toNat : Int)) ((D1.val : Int) + 1) := by simpa using hpost1.2.2.1
      rwa [show stableG (4 * (xa.val.toNat : Int) * (xb.val.toNat : Int)) (2 * amp.val)
          ((xa.val.toNat : Int) + (xb.val.toNat : Int)) ((D1.val : Int) + 1) =
          stableG (4 * (xb.val.toNat : Int) * (xa.val.toNat : Int)) (2 * amp.val)
          ((xb.val.toNat : Int) + (xa.val.toNat : Int)) ((D1.val : Int) + 1) by unfold stableG; ring]
    have hD1p_lo : 4 * (xa.val.toNat : Int) * (xb.val.toNat : Int) ≤ ((D1.val : Int) + 1) ^ 2 := by
      by_contra hlt; push Not at hlt
      linarith [stableG_nonpos_of_sq_le xa.val.toNat xb.val.toNat (2 * amp.val) ((D1.val : Int) + 1)
        (by positivity) (by positivity) (by omega) (by positivity) hlt.le]
    have hG2_pos := stableG_strict_pos_donation xa.val.toNat xb.val.toNat (2 * amp.val)
      ((D1.val : Int) + 1) Δ (by omega) (by omega) (by omega) hΔ hD1p_lo (by omega) hG1_strict
    have ⟨_, hbr_gt⟩ := post_brackets xb.val.toNat xa'.val.toNat (2 * amp.val) D2 (by omega) (by omega) (by omega) hpost2
    have hG2_eq : stableG (4 * (xb.val.toNat : Int) * (xa'.val.toNat : Int)) (2 * amp.val)
        ((xb.val.toNat : Int) + (xa'.val.toNat : Int)) ((D1.val : Int) + 1 + Δ) =
        stableG (4 * ((xa.val.toNat : Int) + Δ) * (xb.val.toNat : Int)) (2 * amp.val)
        ((xa.val.toNat : Int) + Δ + (xb.val.toNat : Int)) ((D1.val : Int) + 1 + Δ) := by
      rw [show (xa'.val.toNat : Int) = (xa.val.toNat : Int) + Δ by omega]; unfold stableG; ring
    have hlt2 := hbr_gt ((D1.val : Int) + 1 + Δ) (by push_cast [hG2_eq]; exact hG2_pos)
    omega

theorem fair_stable_lp_ok_formula (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128) (p : Std.I128)
    (h : oracle.lp_stable.fair_stable_lp_price_wad env a b s amp = ok (.Ok p)) :
    ∃ xa xb S : Std.I128, ∃ D : oracle_soroban_sdk_aeneas_shim.U256,
      oracle.observation.try_amount_to_wad a.reserve a.decimals = ok (.Ok xa) ∧
      oracle.observation.try_amount_to_wad b.reserve b.decimals = ok (.Ok xb) ∧
      oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Ok D) ∧
      oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S) ∧
      0 < S.val ∧
      IsFloorPos ((D.val : Int) * min a.price_wad.val b.price_wad.val) S.val p.val := by
  by_cases hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0
  · rw [fair_stable_lp_price_wad_rejects_degenerate env a b s amp hdeg] at h
    exact False.elim (ok_ne_err_contradiction h)
  have hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧
      0 < b.price_wad.val ∧ 0 < s.total_shares.val := by omega
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards hpos
  rcases try_amount_to_wad_cases a.reserve a.decimals with ⟨xa, ha⟩ | ha
  on_goal 1 =>
    rcases try_amount_to_wad_cases b.reserve b.decimals with ⟨xb, hb⟩ | hb
    on_goal 1 =>
      obtain ⟨rD, hrD, hPD⟩ := spec_ok_eq (solve_stable_d_fails_closed env xa xb amp)
      rcases rD with D | eD
      on_goal 1 =>
        rcases try_amount_to_wad_cases s.total_shares s.decimals with ⟨S, hS⟩ | hS
        on_goal 1 =>
          have hSpos := try_amount_to_wad_pos s.total_shares s.decimals S hpos.2.2.2.2 hS
          have hv := fair_stable_lp_price_wad_value env a b s amp hpos xa xb S D ha hb hrD hS
          rw [h, WP.spec_ok] at hv; exact ⟨xa, xb, S, D, ha, hb, hrD, hS, hSpos, hv⟩
  all_goals
    unfold oracle.lp_stable.fair_stable_lp_price_wad at h
    simp [*, lift, core.result.Result.Insts.CoreOpsTry.branch,
      core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual,
      core.convert.FromSame.from] at h

theorem fair_stable_lp_price_wad_tight_bound (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128) (p : Std.I128)
    (h : oracle.lp_stable.fair_stable_lp_price_wad env a b s amp = ok (.Ok p)) :
    ∃ xa xb S : Std.I128, ∃ D : oracle_soroban_sdk_aeneas_shim.U256,
      oracle.observation.try_amount_to_wad a.reserve a.decimals = ok (.Ok xa) ∧
      oracle.observation.try_amount_to_wad b.reserve b.decimals = ok (.Ok xb) ∧
      oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Ok D) ∧
      oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S) ∧
      0 < S.val ∧
      p.val * S.val ≤ (xa.val + xb.val + 5) * min a.price_wad.val b.price_wad.val := by
  obtain ⟨xa, xb, S, D, ha, hb, hD, hS, hSpos, hfl⟩ := fair_stable_lp_ok_formula env a b s amp p h
  obtain ⟨_, _, _, _, _, _, hDhi⟩ := solve_stable_d_tight_bounds env xa xb amp D hD
  have hmin_nn : 0 ≤ min a.price_wad.val b.price_wad.val := by
    by_contra hneg
    rw [fair_stable_lp_price_wad_rejects_degenerate env a b s amp (by omega)] at h; simp at h
  exact ⟨xa, xb, S, D, ha, hb, hD, hS, hSpos, le_trans hfl.1 (mul_le_mul_of_nonneg_right hDhi hmin_nn)⟩

theorem fair_stable_lp_price_wad_donation_bound (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128) (Δ : Std.I128)
    (hΔ : 0 ≤ Δ.val)
    (a' : oracle.lp.LpLeg)
    (ha'_eq : a' = { a with reserve := ⟨a.reserve.bv + Δ.bv⟩ })
    (hres' : a'.reserve.val = a.reserve.val + Δ.val)
    (p p' : Std.I128)
    (hp : oracle.lp_stable.fair_stable_lp_price_wad env a b s amp = ok (.Ok p))
    (hp' : oracle.lp_stable.fair_stable_lp_price_wad env a' b s amp = ok (.Ok p')) :
    ∃ xa xb xa' S : Std.I128, ∃ D1 D2 : oracle_soroban_sdk_aeneas_shim.U256,
      oracle.observation.try_amount_to_wad a.reserve a.decimals = ok (.Ok xa) ∧
      oracle.observation.try_amount_to_wad b.reserve b.decimals = ok (.Ok xb) ∧
      oracle.observation.try_amount_to_wad a'.reserve a'.decimals = ok (.Ok xa') ∧
      oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Ok D1) ∧
      oracle.lp_stable.solve_stable_d env xa' xb amp = ok (.Ok D2) ∧
      oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S) ∧
      0 < S.val ∧
      (let Δ_wad := Δ.val * 10 ^ (18 - a.decimals.val)
       xa'.val = xa.val + Δ_wad ∧
       p'.val * S.val ≤ (xa.val + xb.val + Δ_wad + 5) * min a.price_wad.val b.price_wad.val ∧
       (xb.val ≤ xa.val →
         p'.val * S.val ≤ (D1.val + Δ_wad + 5) * min a.price_wad.val b.price_wad.val)) := by
  obtain ⟨xa, xb, S, D1, ha, hb, hD1, hS, hSpos, _⟩ := fair_stable_lp_ok_formula env a b s amp p hp
  obtain ⟨xa', xb', S', D2, ha', hb', hD2, hS', _, hfl'⟩ := fair_stable_lp_ok_formula env a' b s amp p' hp'
  rw [show xb' = xb by rw [hb] at hb'; exact core.result.Result.Ok.inj (SorobanLeanAeneas.Tactics.unwrap_ok_inj hb'.symm)] at hD2
  rw [show S' = S by rw [hS] at hS'; exact core.result.Result.Ok.inj (SorobanLeanAeneas.Tactics.unwrap_ok_inj hS'.symm),
      show a'.price_wad = a.price_wad by rw [ha'_eq]] at hfl'
  have hsa := try_amount_to_wad_spec a.reserve a.decimals; rw [ha, WP.spec_ok] at hsa
  have hsa' := try_amount_to_wad_spec a'.reserve a'.decimals
  rw [ha', WP.spec_ok, show a'.decimals = a.decimals by rw [ha'_eq], hres'] at hsa'
  have hxa'_val : xa'.val = xa.val + Δ.val * 10 ^ (18 - a.decimals.val) := by rw [hsa'.2.2, hsa.2.2]; ring
  have ⟨hspot, hbal⟩ := solve_stable_d_donation_bound env xa xb xa' amp
    (Δ.val * 10 ^ (18 - a.decimals.val)) (by positivity) hxa'_val D1 D2 hD1 hD2
  have hmin_nn : 0 ≤ min a.price_wad.val b.price_wad.val := by
    by_contra hneg
    rw [fair_stable_lp_price_wad_rejects_degenerate env a b s amp (by omega)] at hp; simp at hp
  exact ⟨xa, xb, xa', S, D1, D2, ha, hb, ha', hD1, hD2, hS, hSpos, hxa'_val,
    le_trans hfl'.1 (mul_le_mul_of_nonneg_right hspot hmin_nn),
    fun hxb_le => le_trans hfl'.1 (mul_le_mul_of_nonneg_right (hbal hxb_le) hmin_nn)⟩

theorem solve_stable_d_root_stability (x1 y1 x2 y2 a1 a2 : Nat)
    (hx1 : 1 ≤ x1) (hy1 : 1 ≤ y1) (ha1 : 2 ≤ a1)
    (hx2 : 1 ≤ x2) (hy2 : 1 ≤ y2) (ha2 : 2 ≤ a2)
    (D1 D2 : oracle_soroban_sdk_aeneas_shim.U256)
    (h1 : StableDPost x1 y1 a1 (.Ok D1))
    (h2 : StableDPost x2 y2 a2 (.Ok D2))
    (D_star : Int)
    (hroot1 : stableG (4 * x1 * y1) a1 (x1 + y1) D_star = 0)
    (hroot2 : stableG (4 * x2 * y2) a2 (x2 + y2) D_star = 0) :
    (D2.val : Int) - (D1.val : Int) ≤ 6 ∧ (D1.val : Int) - (D2.val : Int) ≤ 6 := by
  have ⟨hb1, _⟩ := post_brackets x1 y1 a1 D1 hx1 hy1 ha1 h1
  have ⟨hb2, _⟩ := post_brackets x2 y2 a2 D2 hx2 hy2 ha2 h2
  have h1hi : D_star < (D1.val : Int) + 1 := hb1 D_star (by simpa using hroot1.le)
  have h2hi : D_star < (D2.val : Int) + 1 := hb2 D_star (by simpa using hroot2.le)
  have h1lo : (D1.val : Int) - 5 ≤ D_star := by
    by_contra hc; push Not at hc
    linarith [stableG_strict (K := 4 * (x1 : Int) * y1) (a := (a1 : Int)) (S := (x1 : Int) + y1) (by positivity) (by omega) hc, h1.2.2.2.1, hroot1]
  have h2lo : (D2.val : Int) - 5 ≤ D_star := by
    by_contra hc; push Not at hc
    linarith [stableG_strict (K := 4 * (x2 : Int) * y2) (a := (a2 : Int)) (S := (x2 : Int) + y2) (by positivity) (by omega) hc, h2.2.2.2.1, hroot2]
  omega

end OracleAeneas.Proofs
