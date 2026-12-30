import OracleAeneas.Proofs.LpStable

open Aeneas Aeneas.Std Result
open oracle_aeneas

set_option maxRecDepth 20000

namespace OracleAeneas.Proofs

def stableG (K a S D : Int) : Int := D ^ 3 + K * (a - 1) * D - K * a * S

def stableNewton (x y a d : Nat) : Nat :=
  let p := d * d / (x * 2) * d / (y * 2)
  (a * (x + y) + 2 * p) * d / ((a - 1) * d + (2 + 1) * p)

theorem stableG_mono {K a S u v : Int} (hK : 0 ≤ K) (ha : 1 ≤ a) (huv : u ≤ v) :
    stableG K a S u ≤ stableG K a S v := by
  unfold stableG
  have h1 : 0 ≤ v ^ 2 + u * v + u ^ 2 + K * (a - 1) := by
    nlinarith [sq_nonneg (u + v), sq_nonneg u, sq_nonneg v, mul_nonneg hK (by linarith : (0:Int) ≤ a - 1)]
  nlinarith [mul_nonneg (sub_nonneg.2 huv) h1]

theorem stableG_neg {K a S u : Int} (hK : 0 < K) (ha : 1 ≤ a) (hS : 1 ≤ S) (hu : u ≤ 0) :
    stableG K a S u < 0 := by
  unfold stableG
  have h1 : u ^ 3 ≤ 0 := by nlinarith [sq_nonneg u]
  have h2 : K * (a - 1) * u ≤ 0 := mul_nonpos_of_nonneg_of_nonpos (mul_nonneg hK.le (by linarith)) hu
  have h3 : 0 < K * a * S := by positivity
  linarith

theorem newton_lower (K a S d p s : Int) (hd : 0 < d) (hK : 0 < K)
    (hKp : K * p ≤ d ^ 3) (hp : 0 ≤ p) (hs : 0 ≤ s)
    (hlt : (a * S + 2 * p) * d < s * ((a - 1) * d + 3 * p)) : 0 < stableG K a S s := by
  have key : d * stableG K a S s = d * s ^ 3 - K * p * (3 * s - 2 * d) +
      K * (s * ((a - 1) * d + 3 * p) - (a * S + 2 * p) * d) := by unfold stableG; ring
  have hpos : 0 < K * (s * ((a - 1) * d + 3 * p) - (a * S + 2 * p) * d) := mul_pos hK (by linarith)
  have hmain : 0 ≤ d * s ^ 3 - K * p * (3 * s - 2 * d) := by
    by_cases h3 : 2 * d ≤ 3 * s
    · nlinarith [mul_le_mul_of_nonneg_right hKp (by linarith : 0 ≤ 3 * s - 2 * d),
        mul_nonneg hd.le (mul_nonneg (sq_nonneg (s - d)) (by linarith : 0 ≤ s + 2 * d))]
    · linarith [mul_nonpos_of_nonneg_of_nonpos (mul_nonneg hK.le hp) (by linarith : 3 * s - 2 * d ≤ 0),
        mul_nonneg hd.le (pow_nonneg hs 3)]
  exact pos_of_mul_pos_right (by rw [key]; linarith : 0 < d * stableG K a S s) hd.le

theorem newton_upper (a S d p : Int) (ha : 2 ≤ a) (hS : 0 ≤ S) (hd : 0 ≤ d) (hd2 : d ≤ 2 * S)
    (hp : 0 ≤ p) : (a * S + 2 * p) * d ≤ 2 * S * ((a - 1) * d + 3 * p) := by
  nlinarith [mul_nonneg (mul_nonneg hS hd) (by linarith : (0:Int) ≤ a - 2),
    mul_nonneg hp (by linarith : (0:Int) ≤ 6 * S - 2 * d)]

theorem newton_stop_accuracy (x y a d p : Int) (hx : 1 ≤ x) (hxy : x ≤ y) (ha : 2 ≤ a)
    (hd2 : d ≤ 2 * (x + y))
    (hp : d ^ 3 < 4 * x * y * (p + 1) + 2 * x * d)
    (hstop : (d - 1) * ((a - 1) * d + 3 * p) ≤ (a * (x + y) + 2 * p) * d) :
    stableG (4 * x * y) a (x + y) (d - 4) ≤ 0 := by
  have hK : 0 < 4 * x * y := by nlinarith
  by_cases h3 : d ≤ 3
  · exact (stableG_neg hK (by linarith) (by linarith) (by linarith)).le
  set K := 4 * x * y; set S := x + y
  have h1 : K * (a - 1) * d ^ 2 - K * (a - 1) * d + K * p * (d - 3) ≤ K * a * S * d := by
    nlinarith [mul_le_mul_of_nonneg_left hstop hK.le]
  have h2 : (d ^ 3 - 2 * x * d - K) * (d - 3) ≤ K * p * (d - 3) :=
    mul_le_mul_of_nonneg_right (by nlinarith) (by omega)
  have h4 : 2 * x * d ≤ 2 * K := by nlinarith
  have hG : d * stableG K a S d ≤ d * (3 * d ^ 2 + K * (a + 2)) := by
    unfold stableG
    nlinarith [mul_nonneg (by linarith : (0:Int) ≤ 2 * K - 2 * x * d) (by omega : (0:Int) ≤ d),
      mul_nonneg (mul_nonneg (by linarith : (0:Int) ≤ x) (by omega : (0:Int) ≤ d)) (by linarith : (0:Int) ≤ 6), hK]
  have hG' : stableG K a S d ≤ 3 * d ^ 2 + K * (a + 2) := le_of_mul_le_mul_left hG (by omega)
  have h5 : stableG K a S d - stableG K a S (d - 4) = 12 * d ^ 2 - 48 * d + 64 + 4 * K * (a - 1) := by
    unfold stableG; ring
  nlinarith [sq_nonneg (3 * d - 8), mul_nonneg hK.le (by linarith : (0:Int) ≤ a - 2)]

theorem stable_p_bounds (x y d : Nat) (hx : 1 ≤ x) (hxy : x ≤ y) (hd2 : d ≤ 2 * (x + y)) :
    4 * x * y * (d * d / (x * 2) * d / (y * 2)) ≤ d ^ 3 ∧
    d ^ 3 < 4 * x * y * (d * d / (x * 2) * d / (y * 2) + 1) + 2 * x * d ∧
    d * d / (x * 2) * d / (y * 2) ≤ 2 * (d * d) := by
  set q := d * d / (x * 2) with hq
  set p := q * d / (y * 2) with hp
  have hx2 : 0 < x * 2 := by omega
  have hy2 : 0 < y * 2 := by omega
  have hq1 : q * (x * 2) ≤ d * d := Nat.div_mul_le_self _ _
  have hq2 : d * d < (q + 1) * (x * 2) := by
    have := Nat.div_add_mod (d * d) (x * 2); have := Nat.mod_lt (d * d) hx2; rw [← hq] at *; nlinarith
  have hp1 : p * (y * 2) ≤ q * d := Nat.div_mul_le_self _ _
  have hp2 : q * d < (p + 1) * (y * 2) := by
    have := Nat.div_add_mod (q * d) (y * 2); have := Nat.mod_lt (q * d) hy2; rw [← hp] at *; nlinarith
  have hqd : q ≤ d * d := by nlinarith
  refine ⟨?_, ?_, ?_⟩
  · calc 4 * x * y * p = (p * (y * 2)) * (x * 2) := by ring
      _ ≤ q * d * (x * 2) := Nat.mul_le_mul_right _ hp1
      _ = (q * (x * 2)) * d := by ring
      _ ≤ d * d * d := Nat.mul_le_mul_right _ hq1
      _ = d ^ 3 := by ring
  · have h1 : q * d * (x * 2) < (p + 1) * (y * 2) * (x * 2) := Nat.mul_lt_mul_of_pos_right hp2 hx2
    have : d ^ 3 = d * d * d := by ring
    rw [this]; nlinarith [show d * d ≤ q * (x * 2) + x * 2 by nlinarith]
  · have h1 : p * (y * 2) ≤ (2 * (d * d)) * (y * 2) := by
      calc p * (y * 2) ≤ q * d := hp1
        _ ≤ d * d * d := Nat.mul_le_mul_right _ hqd
        _ ≤ d * d * (2 * (x + y)) := Nat.mul_le_mul_left _ hd2
        _ ≤ (2 * (d * d)) * (y * 2) := by nlinarith
    exact Nat.le_of_mul_le_mul_right h1 hy2

theorem stableNewton_facts (x y a d : Nat) (hx : 1 ≤ x) (hxy : x ≤ y) (ha : 2 ≤ a)
    (hd1 : 1 ≤ d) (hd2 : d ≤ 2 * (x + y)) :
    1 ≤ stableNewton x y a d ∧ stableNewton x y a d ≤ 2 * (x + y) ∧
    0 < stableG (4 * x * y) a (x + y) ((stableNewton x y a d : Int) + 1) ∧
    (d ≤ stableNewton x y a d + 1 → stableG (4 * x * y) a (x + y) ((d : Int) - 4) ≤ 0) := by
  obtain ⟨hp1, hp2, -⟩ := stable_p_bounds x y d hx hxy hd2
  unfold stableNewton
  set p := d * d / (x * 2) * d / (y * 2) with hp
  set num := (a * (x + y) + 2 * p) * d with hnum
  set den := (a - 1) * d + (2 + 1) * p with hden
  have hden0 : 0 < den := by
    have : 1 ≤ (a - 1) * d := Nat.one_le_iff_ne_zero.mpr (Nat.mul_ne_zero (by omega) (by omega)); omega
  have hq1 : num / den * den ≤ num := Nat.div_mul_le_self _ _
  have hq2 : num < (num / den + 1) * den := by
    have := Nat.div_add_mod num den; have := Nat.mod_lt num hden0; nlinarith
  set D := num / den
  have hdenI : (den : Int) = ((a : Int) - 1) * d + 3 * p := by
    rw [hden]; push_cast [Nat.cast_sub (by omega : 1 ≤ a)]; ring
  have hnumI : (num : Int) = ((a : Int) * (x + y) + 2 * p) * d := by rw [hnum]; push_cast; ring
  have hx' : (1:Int) ≤ x := by exact_mod_cast hx
  have hy' : (1:Int) ≤ y := by exact_mod_cast (le_trans hx hxy)
  have ha' : (2:Int) ≤ a := by exact_mod_cast ha
  have hlow : 0 < stableG (4 * x * y) a (x + y) ((D : Int) + 1) := by
    apply newton_lower (4 * x * y) a (x + y) d p ((D : Int) + 1) (by exact_mod_cast hd1)
      (by nlinarith) (by exact_mod_cast hp1) (by positivity) (by positivity)
    rw [← hnumI, ← hdenI]; exact_mod_cast hq2
  refine ⟨?_, ?_, hlow, ?_⟩
  · by_contra h0
    have hD0 : D = 0 := Nat.lt_one_iff.mp (Nat.not_le.mp h0)
    rw [hD0] at hlow; unfold stableG at hlow; push_cast at hlow
    have hKa : 0 ≤ (4 * x * y : Int) * a := by positivity
    nlinarith [mul_le_mul_of_nonneg_left (by linarith : (2:Int) ≤ x + y) hKa]
  · apply Nat.div_le_of_le_mul
    have h := newton_upper a (x + y) d p ha' (by positivity) (by positivity) (by exact_mod_cast hd2) (by positivity)
    rw [← hnumI, ← hdenI] at h
    exact_mod_cast (show (num : Int) ≤ ((den * (2 * (x + y)) : Nat) : Int) by push_cast; linarith)
  · intro hstop
    have hst : ((d : Int) - 1) * den ≤ num := by
      have h2 : ((d : Int) - 1) * den ≤ (D : Int) * den := mul_le_mul_of_nonneg_right (by omega) (by positivity)
      have h3 : ((D * den : Nat) : Int) ≤ num := by exact_mod_cast hq1
      push_cast at h3; linarith
    rw [hnumI, hdenI] at hst
    exact newton_stop_accuracy x y a d p hx' (by exact_mod_cast hxy) ha' (by exact_mod_cast hd2) (by exact_mod_cast hp2) hst

def StableDPost (x y a : Nat) (r : core.result.Result oracle_soroban_sdk_aeneas_shim.U256 errors.OracleError) : Prop :=
  match r with
  | .Ok D => 1 ≤ D.val ∧ D.val ≤ 2 * (x + y) ∧
      0 < stableG (4 * x * y) a (x + y) ((D.val : Int) + 1) ∧
      stableG (4 * x * y) a (x + y) ((D.val : Int) - 5) ≤ 0 ∧
      ∃ d : Nat, D.val = stableNewton x y a d ∧ d ≤ D.val + 1 ∧ D.val ≤ d + 1
  | .Err e => e = .InvalidPrice

theorem clone_u32 (v : Std.U32) : core.clone.CloneU32.clone v = ok v := rfl
theorem lt_u32 (u v : Std.U32) : core.cmp.PartialOrdU32.lt u v = ok (decide (u.val < v.val)) := by
  simp [core.cmp.impls.PartialOrdU32.lt]

theorem solve_stable_d_loop_spec (n one xs xl sum ann : oracle_soroban_sdk_aeneas_shim.U256)
    (hn : n.val = 2) (hone : one.val = 1) (hx : 1 ≤ xs.val) (hxy : xs.val ≤ xl.val)
    (hxl : xl.val ≤ 10 ^ 34) (hsum : sum.val = xs.val + xl.val)
    (ha : 2 ≤ ann.val) (ha' : ann.val ≤ 2 * 10 ^ 6)
    (iter : core.ops.range.Range Std.U32) (d : oracle_soroban_sdk_aeneas_shim.U256)
    (hd1 : 1 ≤ d.val) (hd2 : d.val ≤ 2 * sum.val) :
    oracle.lp_stable.solve_stable_d_loop iter n one xs xl sum ann d ⦃ r =>
      StableDPost xs.val xl.val ann.val r ⦄ := by
  unfold oracle.lp_stable.solve_stable_d_loop
  apply loop.spec_decr_nat
    (fun st : core.ops.range.Range Std.U32 × oracle_soroban_sdk_aeneas_shim.U256 => st.1.end.val - st.1.start.val)
    (fun st => 1 ≤ st.2.val ∧ st.2.val ≤ 2 * sum.val)
  · rintro ⟨it, d⟩ ⟨hd1, hd2⟩
    simp only at hd1 hd2; unfold oracle.lp_stable.solve_stable_d_loop.body
    by_cases hlt : it.start.val < it.end.val
    · step with core.iter.range.IteratorRange.next_UScalar_some_spec clone_u32 lt_u32 it hlt
        as ⟨o, it1, ho, hit1, hend⟩
      subst ho; simp only
      have hdB : d.val ≤ 4 * 10 ^ 34 := by omega
      have hdd : d.val * d.val ≤ 2 ^ 256 - 1 :=
        le_trans (Nat.mul_le_mul hdB hdB) (by norm_num : 4 * 10 ^ 34 * (4 * 10 ^ 34) ≤ 2 ^ 256 - 1)
      step as ⟨u, hu⟩; step as ⟨u1, hu1⟩; step as ⟨dp, hdp⟩; step as ⟨o1, ho1, ho1'⟩
      by_cases hov : dp.val * d.val ≤ 2 ^ 256 - 1
      · obtain ⟨c, rfl, hc⟩ := ho1 hov
        simp only [core.option.Option.ok_or, core.result.Result.Insts.CoreOpsTry.branch, bind_ok]
        have hdpv : dp.val = d.val * d.val / (xs.val * 2) := by rw [hdp, hu, hu1, hn]
        obtain ⟨_, _, hp3⟩ := stable_p_bounds xs.val xl.val d.val hx hxy (by omega)
        have hpB : d.val * d.val / (xs.val * 2) * d.val / (xl.val * 2) ≤ 32 * 10 ^ 68 := by
          have := Nat.mul_le_mul hdB hdB; omega
        have hAS : ann.val * sum.val ≤ 4 * 10 ^ 40 := by
          have := Nat.mul_le_mul ha' (show sum.val ≤ 2 * 10 ^ 34 by omega); omega
        have hAD : (ann.val - 1) * d.val ≤ 8 * 10 ^ 40 := by
          have := Nat.mul_le_mul (show ann.val - 1 ≤ 2 * 10 ^ 6 by omega) hdB; omega
        have hAD1 : 1 ≤ (ann.val - 1) * d.val :=
          Nat.one_le_iff_ne_zero.mpr (Nat.mul_ne_zero (by omega) (by omega))
        step as ⟨u2, hu2⟩; step as ⟨p, hp⟩
        have hpv : p.val = d.val * d.val / (xs.val * 2) * d.val / (xl.val * 2) := by rw [hp, hc, hdpv, hu2, hn]
        step as ⟨dprev, hdprev⟩; step as ⟨u3, hu3⟩; step as ⟨u4, hu4⟩; step as ⟨u5, hu5⟩
        step as ⟨o2, ho2, ho2'⟩
        by_cases hov2 : u5.val * d.val ≤ 2 ^ 256 - 1
        · obtain ⟨c2, rfl, hc2⟩ := ho2 hov2; simp only [bind_ok]
          step as ⟨u6, hu6⟩; step as ⟨u7, hu7⟩; step as ⟨u8, hu8⟩; step as ⟨u9, hu9⟩
          step as ⟨den, hden⟩; step as ⟨d1, hd1v⟩
          have hnewt : d1.val = stableNewton xs.val xl.val ann.val d.val := by
            rw [hd1v, hc2, hden, hu5, hu3, hu4, hu7, hu9, hu6, hu8, hn, hone, hpv, hsum]; rfl
          obtain ⟨hD1, hD2, hDlow, hDacc⟩ := stableNewton_facts xs.val xl.val ann.val d.val hx hxy ha hd1 (by omega)
          rw [← hnewt] at hD1 hD2 hDlow hDacc; subst dprev
          simp only [oracle_soroban_sdk_aeneas_shim.U256.ge_eq, bind_ok]
          have hpost : d.val ≤ d1.val + 1 → d1.val ≤ d.val + 1 → StableDPost xs.val xl.val ann.val (.Ok d1) :=
            fun h1 h2 => ⟨hD1, hD2, hDlow,
              le_trans (stableG_mono (by positivity) (by omega) (by omega)) (hDacc h1), d.val, hnewt, h1, h2⟩
          by_cases hb : d.val ≤ d1.val <;>
            simp only [hb, decide_true, decide_false, Bool.false_eq_true, ↓reduceIte] <;>
            step as ⟨u10, hu10⟩ <;> simp only [oracle_soroban_sdk_aeneas_shim.U256.le_eq, bind_ok] <;>
            by_cases hcv : u10.val ≤ one.val <;>
            simp only [hcv, decide_true, decide_false, Bool.false_eq_true, ↓reduceIte, WP.spec_ok]
          · rw [hu10, hone] at hcv; exact hpost (by omega) (by omega)
          · exact ⟨hD1, by omega, by rw [hend]; omega⟩
          · rw [hu10, hone] at hcv; exact hpost (by omega) (by omega)
          · exact ⟨hD1, by omega, by rw [hend]; omega⟩
        · rw [ho2' (by omega)]
          simp [core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual, core.convert.FromSame.from, StableDPost]
      · rw [ho1' (by omega)]
        simp [core.option.Option.ok_or, core.result.Result.Insts.CoreOpsTry.branch,
          core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual, core.convert.FromSame.from, StableDPost]
    · step with core.iter.range.IteratorRange.next_UScalar_none_spec lt_u32 it (by omega) as ⟨o, it1, ho, hit1⟩
      subst ho; simp [StableDPost]
  · exact ⟨hd1, hd2⟩

theorem solve_stable_d_spec (env : oracle_soroban_sdk_aeneas_shim.Env) (xa xb : Std.I128) (amp : Std.U128)
    (ha0 : 0 < xa.val) (hb0 : 0 < xb.val) (ha1 : xa.val ≤ 10 ^ 34) (hb1 : xb.val ≤ 10 ^ 34)
    (hamp : 1 ≤ amp.val ∧ amp.val ≤ 1000000) :
    oracle.lp_stable.solve_stable_d env xa xb amp ⦃ r =>
      StableDPost (min xa.val xb.val).toNat (max xa.val xb.val).toNat (2 * amp.val) r ⦄ := by
  have h0 : (0#i128 : Std.I128).val = 0 := by simp
  have hca := hcast_u128_val xa (by omega); have hcb := hcast_u128_val xb (by omega)
  obtain ⟨M, hM, hMv⟩ := max_normalized_reserve_eq
  unfold oracle.lp_stable.solve_stable_d
  simp only [show ¬ (xa ≤ 0#i128) by rw [IScalar.le_equiv, h0]; omega,
    show ¬ (xb ≤ 0#i128) by rw [IScalar.le_equiv, h0]; omega, ↓reduceIte,
    core.ops.range.RangeInclusive.new, bind_ok, amp_contains, hamp, lift, hM,
    show ¬ (IScalar.hcast .U128 xa > M) by simp only [gt_iff_lt, UScalar.lt_equiv]; omega,
    show ¬ (IScalar.hcast .U128 xb > M) by simp only [gt_iff_lt, UScalar.lt_equiv]; omega,
    and_self, decide_true]
  have hN : (oracle.lp_stable.N_COINS).val = 2 := by unfold oracle.lp_stable.N_COINS; rfl
  step as ⟨n, hn⟩; step as ⟨one, hone⟩
  have hmin := core.cmp.impls.OrdI128.min_val xa xb
  have hmax := core.cmp.impls.OrdI128.max_val xa xb
  have hcmin := hcast_u128_val (core.cmp.impls.OrdI128.min xa xb) (by rw [hmin]; omega)
  have hcmax := hcast_u128_val (core.cmp.impls.OrdI128.max xa xb) (by rw [hmax]; omega)
  step as ⟨xs, hxs⟩; step as ⟨xl, hxl⟩
  have hxsv : xs.val = (min xa.val xb.val).toNat := by omega
  have hxlv : xl.val = (max xa.val xb.val).toNat := by omega
  step with oracle_soroban_sdk_aeneas_shim.U256.add_spec xs xl (by omega) as ⟨sum, hsum⟩
  step as ⟨u, hu⟩
  step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec u n (by rw [hu, hn, hN]; omega) as ⟨ann, hann⟩
  step as ⟨d, hd⟩; subst d
  have hn2 : n.val = 2 := by rw [hn]; exact hN
  have hannv : ann.val = 2 * amp.val := by rw [hann, hu, hn2]; ring
  apply WP.spec_mono (solve_stable_d_loop_spec n one xs xl sum ann hn2 hone (by omega) (by omega)
    (by omega) hsum (by omega) (by omega) _ sum (by omega) (by omega))
  intro r hr; rwa [hxsv, hxlv, hannv] at hr

theorem solve_stable_d_ok_post (env : oracle_soroban_sdk_aeneas_shim.Env) (xa xb : Std.I128) (amp : Std.U128)
    (D : oracle_soroban_sdk_aeneas_shim.U256) (h : oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Ok D)) :
    0 < xa.val ∧ 0 < xb.val ∧ xa.val ≤ 10 ^ 34 ∧ xb.val ≤ 10 ^ 34 ∧
      (1 ≤ amp.val ∧ amp.val ≤ 1000000) ∧
      StableDPost (min xa.val xb.val).toNat (max xa.val xb.val).toNat (2 * amp.val) (.Ok D) := by
  by_cases hamp : amp.val < 1 ∨ 1000000 < amp.val
  · rw [solve_stable_d_rejects_amp env xa xb amp hamp] at h; simp at h
  by_cases hr : xa.val ≤ 0 ∨ xb.val ≤ 0 ∨ 10 ^ 34 < xa.val ∨ 10 ^ 34 < xb.val
  · rw [solve_stable_d_rejects_reserve env xa xb amp hr] at h; simp at h
  have hs := solve_stable_d_spec env xa xb amp (by omega) (by omega) (by omega) (by omega) (by omega)
  rw [h, WP.spec_ok] at hs
  exact ⟨by omega, by omega, by omega, by omega, by omega, hs⟩

theorem solve_stable_d_fails_closed (env : oracle_soroban_sdk_aeneas_shim.Env) (xa xb : Std.I128) (amp : Std.U128) :
    oracle.lp_stable.solve_stable_d env xa xb amp ⦃ r =>
      match r with
      | .Ok _ => True
      | .Err e => e = .InvalidPrice ⦄ := by
  by_cases hamp : amp.val < 1 ∨ 1000000 < amp.val
  · rw [solve_stable_d_rejects_amp env xa xb amp hamp]; simp
  by_cases hr : xa.val ≤ 0 ∨ xb.val ≤ 0 ∨ 10 ^ 34 < xa.val ∨ 10 ^ 34 < xb.val
  · rw [solve_stable_d_rejects_reserve env xa xb amp hr]; simp
  apply WP.spec_mono (solve_stable_d_spec env xa xb amp (by omega) (by omega) (by omega) (by omega) (by omega))
  rintro (_ | e) hr <;> [trivial; exact hr]

theorem fair_stable_lp_price_wad_value (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128)
    (hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧ 0 < b.price_wad.val ∧
      0 < s.total_shares.val)
    (xa xb S : Std.I128) (D : oracle_soroban_sdk_aeneas_shim.U256)
    (ha : oracle.observation.try_amount_to_wad a.reserve a.decimals = ok (.Ok xa))
    (hb : oracle.observation.try_amount_to_wad b.reserve b.decimals = ok (.Ok xb))
    (hD : oracle.lp_stable.solve_stable_d env xa xb amp = ok (.Ok D))
    (hS : oracle.observation.try_amount_to_wad s.total_shares s.decimals = ok (.Ok S)) :
    oracle.lp_stable.fair_stable_lp_price_wad env a b s amp ⦃ r =>
      match r with
      | .Ok p => IsFloorPos ((D.val : Int) * min a.price_wad.val b.price_wad.val) S.val p.val
      | .Err e => e = .InvalidPrice ∧
          ∀ q : Int, IsFloorPos ((D.val : Int) * min a.price_wad.val b.price_wad.val) S.val q →
            2^127 ≤ q ⦄ := by
  have hSpos := try_amount_to_wad_pos s.total_shares s.decimals S hpos.2.2.2.2 hS
  obtain ⟨hxa0, hxb0, hxa1, hxb1, -, hpost⟩ := solve_stable_d_ok_post env xa xb amp D hD
  have hDle : D.val ≤ 4 * 10 ^ 34 := by have := hpost.2.1; omega
  have hpa := a.price_wad.hBounds; have hpb := b.price_wad.hBounds
  simp only [IScalarTy.numBits] at hpa hpb
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards hpos
  have g6 : ¬ (S ≤ 0#i128) := by simp only [IScalar.le_equiv, show (0#i128 : Std.I128).val = 0 by simp]; omega
  unfold oracle.lp_stable.fair_stable_lp_price_wad
  simp only [g1, g2, g3, g4, g5, ↓reduceIte, ha, hb, hD, hS, bind_ok,
    core.result.Result.Insts.CoreOpsTry.branch, lift, g6]
  have hmin := core.cmp.impls.OrdI128.min_val a.price_wad b.price_wad
  have hcm := hcast_u128_val (core.cmp.impls.OrdI128.min a.price_wad b.price_wad) (by omega)
  step as ⟨mp, hmp⟩
  step with oracle_soroban_sdk_aeneas_shim.U256.mul_spec D mp (by
    exact le_trans (Nat.mul_le_mul hDle (show mp.val ≤ 2 ^ 127 by omega))
      (by norm_num : 4 * 10 ^ 34 * 2 ^ 127 ≤ 2 ^ 256 - 1)) as ⟨m, hm⟩
  have hdiv := u256_div_to_i128_spec env m S hSpos
  have hcastm : (m.val : Int) = (D.val : Int) * min a.price_wad.val b.price_wad.val := by
    rw [hm]; push_cast; rw [show (mp.val : Int) = min a.price_wad.val b.price_wad.val by omega]
  rwa [hcastm] at hdiv

theorem fair_stable_lp_price_wad_fails_closed (env : oracle_soroban_sdk_aeneas_shim.Env)
    (a b : oracle.lp.LpLeg) (s : oracle.lp.LpSupply) (amp : Std.U128) :
    oracle.lp_stable.fair_stable_lp_price_wad env a b s amp ⦃ r =>
      match r with
      | .Ok _ => True
      | .Err e => e = .InvalidPrice ⦄ := by
  by_cases hdeg : a.reserve.val ≤ 0 ∨ b.reserve.val ≤ 0 ∨ a.price_wad.val ≤ 0 ∨
      b.price_wad.val ≤ 0 ∨ s.total_shares.val ≤ 0
  · rw [fair_stable_lp_price_wad_rejects_degenerate env a b s amp hdeg]; simp
  have hpos : 0 < a.reserve.val ∧ 0 < b.reserve.val ∧ 0 < a.price_wad.val ∧
      0 < b.price_wad.val ∧ 0 < s.total_shares.val := by omega
  obtain ⟨g1, g2, g3, g4, g5⟩ := lp_pos_guards hpos
  rcases try_amount_to_wad_cases a.reserve a.decimals with ⟨xa, ha⟩ | ha
  on_goal 1 =>
    rcases try_amount_to_wad_cases b.reserve b.decimals with ⟨xb, hb⟩ | hb
    on_goal 1 =>
      obtain ⟨r, hr, hP⟩ := spec_ok_eq (solve_stable_d_fails_closed env xa xb amp)
      rcases r with D | e
      on_goal 1 =>
        rcases try_amount_to_wad_cases s.total_shares s.decimals with ⟨S, hS⟩ | hS
        on_goal 1 =>
          apply WP.spec_mono (fair_stable_lp_price_wad_value env a b s amp hpos xa xb S D ha hb hr hS)
          rintro (_ | e) hr' <;> [trivial; exact hr'.1]
  all_goals
    try simp only at hP
    unfold oracle.lp_stable.fair_stable_lp_price_wad
    simp [*, core.result.Result.Insts.CoreOpsTry.branch,
      core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual,
      core.convert.FromSame.from, lift]

theorem stableG_strict {K a S u v : Int} (hK : 0 < K) (ha : 2 ≤ a) (huv : u < v) :
    stableG K a S u < stableG K a S v := by
  unfold stableG
  have h1 : 0 < v ^ 2 + u * v + u ^ 2 + K * (a - 1) := by
    nlinarith [sq_nonneg (u + v), sq_nonneg u, sq_nonneg v, mul_pos hK (by linarith : (0:Int) < a - 1)]
  nlinarith [mul_pos (sub_pos.2 huv) h1]

theorem post_brackets (x y a : Nat) (D : oracle_soroban_sdk_aeneas_shim.U256) (hx : 1 ≤ x) (hy : 1 ≤ y)
    (ha : 2 ≤ a) (h : StableDPost x y a (.Ok D)) :
    (∀ z : Int, stableG (4 * x * y) a (x + y) z ≤ 0 → z < (D.val : Int) + 1) ∧
    (∀ z : Int, 0 < stableG (4 * x * y) a (x + y) z → (D.val : Int) - 5 < z) := by
  obtain ⟨_, _, hp, hn, _⟩ := h
  have hK : (0 : Int) < 4 * (x : Int) * y := by positivity
  refine ⟨fun z hz => ?_, fun z hz => ?_⟩ <;>
    · by_contra hc; push Not at hc
      have := stableG_mono (K := 4 * (x:Int) * y) (a := (a:Int)) (S := ((x + y : Nat) : Int))
        hK.le (by omega) hc
      push_cast at *; linarith

end OracleAeneas.Proofs
