import OracleAeneas.Proofs.Lp

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open SorobanLeanAeneas.ResultLemmas
open oracle_aeneas

set_option maxRecDepth 20000

namespace OracleAeneas.Proofs

theorem wad_decimals_eq : constants.production.shared.WAD_DECIMALS = 18#u32 := by
  unfold constants.production.shared.WAD_DECIMALS; rfl

theorem oracle_decimal_bounds_eq :
    oracle.observation.MIN_ORACLE_DECIMALS = 1#u32 ∧ oracle.observation.MAX_ORACLE_DECIMALS = 18#u32 :=
  ⟨by unfold oracle.observation.MIN_ORACLE_DECIMALS; rfl,
   by unfold oracle.observation.MAX_ORACLE_DECIMALS; rfl⟩

theorem valid_oracle_decimals_iff (dec : Std.U32) :
    (oracle.observation.MIN_ORACLE_DECIMALS.val ≤ dec.val ∧
      dec.val ≤ oracle.observation.MAX_ORACLE_DECIMALS.val) ↔ (1 ≤ dec.val ∧ dec.val ≤ 18) := by
  rw [oracle_decimal_bounds_eq.1, oracle_decimal_bounds_eq.2]; simp

theorem valid_oracle_decimals_le_wad (dec : Std.U32)
    (hmin : oracle.observation.MIN_ORACLE_DECIMALS.val ≤ dec.val)
    (hmax : dec.val ≤ oracle.observation.MAX_ORACLE_DECIMALS.val) :
    dec.val ≤ constants.production.shared.WAD_DECIMALS.val := by
  rw [wad_decimals_eq]; simpa using ((valid_oracle_decimals_iff dec).1 ⟨hmin, hmax⟩).2

theorem try_normalize_positive_price_spec (price : Std.I128) (decimals : Std.U32) :
    oracle.observation.try_normalize_positive_price price decimals ⦃ o =>
      match o with
      | some p => 0 < price.val ∧ decimals.val ≤ 18 ∧ 0 < p.val ∧
          p.val = price.val * 10 ^ (18 - decimals.val)
      | none => price.val ≤ 0 ∨ 18 < decimals.val ∨
          2 ^ 127 ≤ price.val * 10 ^ (18 - decimals.val) ⦄ := by
  unfold oracle.observation.try_normalize_positive_price; rw [wad_decimals_eq]
  have h0 : (0#i128 : Std.I128).val = 0 := by simp
  have h18 : (18#u32 : Std.U32).val = 18 := by simp
  by_cases hp : price.val ≤ 0
  · simp only [show price ≤ 0#i128 by rw [IScalar.le_equiv, h0]; exact hp, ↓reduceIte, WP.spec_ok]; exact Or.inl hp
  · have hp' : ¬ (price ≤ 0#i128) := by rw [IScalar.le_equiv, h0]; omega
    by_cases hd : 18 < decimals.val
    · simp only [hp', ↓reduceIte, show decimals > 18#u32 by simp [gt_iff_lt, UScalar.lt_equiv, h18, hd], WP.spec_ok]
      exact Or.inr (Or.inl hd)
    · simp only [hp', ↓reduceIte, show ¬ (decimals > 18#u32) by simp [gt_iff_lt, UScalar.lt_equiv, h18]; omega]
      step with Wad_try_from_token_upscale_spec price decimals as ⟨o, ho⟩
      cases o with
      | none =>
        simp only [core.option.Option.map_none, WP.spec_ok]
        rcases ho with h | h | h <;> [exact Or.inl (by omega); exact Or.inr (Or.inl h); exact Or.inr (Or.inr h)]
      | some w =>
        simp only [core.option.Option.map_some, P.Insts.CoreOpsFunctionFnOnceTupleWadI128,
          P.Insts.CoreOpsFunctionFnOnceTupleWadI128.call_once, math.fp.Wad.raw, bind_tc_ok, WP.spec_ok]
        obtain ⟨_, hdec, hw⟩ := ho
        exact ⟨by omega, hdec, by rw [hw]; exact Int.mul_pos (by omega) (by positivity), hw⟩

theorem try_normalize_positive_price_rejects_nonpos (price : Std.I128) (decimals : Std.U32)
    (hp : price.val ≤ 0) :
    oracle.observation.try_normalize_positive_price price decimals = ok none := by
  unfold oracle.observation.try_normalize_positive_price
  simp [show price ≤ 0#i128 by simp [IScalar.le_equiv, hp]]

theorem try_normalize_positive_price_rejects_i128_min (decimals : Std.U32) :
    oracle.observation.try_normalize_positive_price core.num.I128.MIN decimals = ok none :=
  try_normalize_positive_price_rejects_nonpos _ _ (by simp [core.num.I128.MIN, I128.rMin])

theorem try_normalize_positive_price_rejects_gt_18 (price : Std.I128) (decimals : Std.U32)
    (hd : 18 < decimals.val) :
    oracle.observation.try_normalize_positive_price price decimals = ok none := by
  by_cases hp : price.val ≤ 0
  · exact try_normalize_positive_price_rejects_nonpos price decimals hp
  · unfold oracle.observation.try_normalize_positive_price; rw [wad_decimals_eq]
    simp [show ¬ (price ≤ 0#i128) by simp [IScalar.le_equiv]; omega,
      show decimals > 18#u32 by simp [gt_iff_lt, UScalar.lt_equiv, hd]]

theorem try_normalize_positive_price_rejects_overflow (price : Std.I128) (decimals : Std.U32)
    (_hdec : decimals.val ≤ 18) (hov : 2 ^ 127 ≤ price.val * 10 ^ (18 - decimals.val)) :
    oracle.observation.try_normalize_positive_price price decimals = ok none := by
  obtain ⟨o, ho, hspec⟩ := spec_imp_eq_ok (try_normalize_positive_price_spec price decimals)
  rcases o with _ | p <;> [exact ho; (exfalso; have := i128_bounds p; omega)]

theorem try_normalize_positive_price_pos {price : Std.I128} {decimals : Std.U32} {p : Std.I128}
    (h : oracle.observation.try_normalize_positive_price price decimals = ok (some p)) :
    0 < p.val := by
  have hs := try_normalize_positive_price_spec price decimals; rw [h, WP.spec_ok] at hs; exact hs.2.2.1

theorem is_stale_spec (now_secs feed_ts max_stale : Std.U64) :
    oracle.observation.is_stale now_secs feed_ts max_stale ⦃ b =>
      b = decide (feed_ts.val + max_stale.val < now_secs.val) ⦄ := by
  unfold oracle.observation.is_stale
  by_cases hgt : feed_ts.val < now_secs.val
  · simp only [show now_secs > feed_ts by simp [gt_iff_lt, UScalar.lt_equiv, hgt], ↓reduceIte]
    step as ⟨diff, hdiff⟩; simp only [gt_iff_lt, UScalar.lt_equiv]
    by_cases hs : max_stale.val < diff.val
    · simp [hs, show feed_ts.val + max_stale.val < now_secs.val by omega]
    · simp [hs, show ¬ (feed_ts.val + max_stale.val < now_secs.val) by omega]
  · simp [show ¬ (now_secs > feed_ts) by simp [gt_iff_lt, UScalar.lt_equiv, hgt],
      show ¬ (feed_ts.val + max_stale.val < now_secs.val) by omega]

theorem is_stale_false_of_now_le (now_secs feed_ts max_stale : Std.U64)
    (h : now_secs.val ≤ feed_ts.val) :
    oracle.observation.is_stale now_secs feed_ts max_stale = ok false := by
  obtain ⟨b, hb, hspec⟩ := spec_imp_eq_ok (is_stale_spec now_secs feed_ts max_stale)
  rw [hb, hspec]; simp [show ¬ (feed_ts.val + max_stale.val < now_secs.val) by omega]

theorem is_stale_mono {now₁ now₂ ts₁ ts₂ max₁ max₂ : Std.U64}
    (hnow : now₁.val ≤ now₂.val) (hts : ts₂.val ≤ ts₁.val) (hmax : max₂.val ≤ max₁.val)
    (h : oracle.observation.is_stale now₁ ts₁ max₁ = ok true) :
    oracle.observation.is_stale now₂ ts₂ max₂ = ok true := by
  have h1 := is_stale_spec now₁ ts₁ max₁; rw [h, WP.spec_ok] at h1
  obtain ⟨b, hb, h2⟩ := spec_imp_eq_ok (is_stale_spec now₂ ts₂ max₂)
  have h1' : ts₁.val + max₁.val < now₁.val := of_decide_eq_true h1.symm
  rw [hb, h2, decide_eq_true (by omega)]

theorem max_future_skew_eq : oracle.observation.MAX_FUTURE_SKEW_SECONDS = 60#u64 := by
  unfold oracle.observation.MAX_FUTURE_SKEW_SECONDS; rfl

private theorem u64_checked_add_eq_spec (a b : Std.U64) :
    (match U64.checked_add a b with
    | some s => a.val + b.val ≤ U64.max ∧ s.val = a.val + b.val
    | none => U64.max < a.val + b.val) := by
  have hs := U64.checked_add_bv_spec a b
  cases hc : U64.checked_add a b <;> rw [hc] at hs <;> [exact hs; exact ⟨hs.1, hs.2.1⟩]

private theorem fail_ne_ok {α : Type _} (e : Error) (x : α) : fail e ≠ ok x := by
  intro h; exact (WP.spec_fail e).mp (by rw [h]; simp : (fail e : Result α) ⦃ _ => True ⦄)

theorem check_not_future_at_iff (env : oracle_soroban_sdk_aeneas_shim.Env) (now_secs feed_ts : Std.U64) :
    oracle.observation.check_not_future_at env now_secs feed_ts = ok () ↔
      now_secs.val + 60 ≤ U64.max ∧ feed_ts.val ≤ now_secs.val + 60 := by
  unfold oracle.observation.check_not_future_at; rw [max_future_skew_eq]
  have hs := u64_checked_add_eq_spec now_secs 60#u64
  rw [show (60#u64 : Std.U64).val = 60 by simp] at hs
  cases hc : U64.checked_add now_secs 60#u64 with
  | none =>
    rw [hc] at hs
    simp only [lift, bind_ok, core.option.Option.unwrap_or_else,
      oracle.observation.check_not_future_at.closure.Insts.CoreOpsFunctionFnOnceTupleU64.call_once]
    exact ⟨fun h => by simp [Result.fail_eq_vis] at h, fun _ => by omega⟩
  | some max_ts =>
    rw [hc] at hs
    simp only [lift, bind_ok, core.option.Option.unwrap_or_else, massert, UScalar.le_equiv]
    by_cases hle : feed_ts.val ≤ max_ts.val
    · simp only [hle, ↓reduceIte, true_iff]; exact ⟨hs.1, by omega⟩
    · simp only [hle, ↓reduceIte]
      exact ⟨fun h => absurd h (fail_ne_ok .assertionFailure ()), fun _ => by omega⟩

theorem check_not_future_at_overflow (env : oracle_soroban_sdk_aeneas_shim.Env) (now_secs feed_ts : Std.U64)
    (hov : U64.max < now_secs.val + 60) :
    oracle.observation.check_not_future_at env now_secs feed_ts = fail .panic := by
  unfold oracle.observation.check_not_future_at; rw [max_future_skew_eq]
  have hs := u64_checked_add_eq_spec now_secs 60#u64
  rw [show (60#u64 : Std.U64).val = 60 by simp] at hs
  cases hc : U64.checked_add now_secs 60#u64 with
  | none =>
    simp only [lift, bind_ok, core.option.Option.unwrap_or_else,
      oracle.observation.check_not_future_at.closure.Insts.CoreOpsFunctionFnOnceTupleU64.call_once,
      Result.fail_eq_vis, Aeneas.Std.bind_vis]
    congr 1; funext x; cases x
  | some _ => rw [hc] at hs; omega

theorem check_not_future_at_rejects_future (env : oracle_soroban_sdk_aeneas_shim.Env)
    (now_secs feed_ts : Std.U64) (hle : now_secs.val + 60 ≤ U64.max)
    (hfut : now_secs.val + 60 < feed_ts.val) :
    oracle.observation.check_not_future_at env now_secs feed_ts = fail .assertionFailure := by
  unfold oracle.observation.check_not_future_at; rw [max_future_skew_eq]
  have hs := u64_checked_add_eq_spec now_secs 60#u64
  rw [show (60#u64 : Std.U64).val = 60 by simp] at hs
  cases hc : U64.checked_add now_secs 60#u64 with
  | none => rw [hc] at hs; omega
  | some max_ts =>
    rw [hc] at hs
    simp [lift, core.option.Option.unwrap_or_else, massert, UScalar.le_equiv, show ¬ (feed_ts.val ≤ max_ts.val) by omega]

theorem is_future_at_spec (now_secs feed_ts : Std.U64) :
    oracle.observation.is_future_at now_secs feed_ts ⦃ b =>
      b = decide (now_secs.val + 60 < feed_ts.val) ⦄ := by
  unfold oracle.observation.is_future_at; rw [max_future_skew_eq]
  have hs := u64_checked_add_eq_spec now_secs 60#u64
  rw [show (60#u64 : Std.U64).val = 60 by simp] at hs
  cases hc : U64.checked_add now_secs 60#u64 with
  | none =>
    rw [hc] at hs; have hfb := feed_ts.hBounds
    simp only [UScalarTy.numBits, U64.max_eq] at hfb hs
    simp only [lift, bind_ok, WP.spec_ok]; symm; exact decide_eq_false (by omega)
  | some max_ts => rw [hc] at hs; simp only [lift, bind_ok, gt_iff_lt, UScalar.lt_equiv, WP.spec_ok, hs.2]

theorem is_future_at_mono {now₁ now₂ ts₁ ts₂ : Std.U64}
    (hnow : now₂.val ≤ now₁.val) (hts : ts₁.val ≤ ts₂.val)
    (h : oracle.observation.is_future_at now₁ ts₁ = ok true) :
    oracle.observation.is_future_at now₂ ts₂ = ok true := by
  have h1 := is_future_at_spec now₁ ts₁; rw [h, WP.spec_ok] at h1
  obtain ⟨b, hb, h2⟩ := spec_imp_eq_ok (is_future_at_spec now₂ ts₂)
  have h1' : now₁.val + 60 < ts₁.val := of_decide_eq_true h1.symm
  rw [hb, h2, decide_eq_true (by omega)]

theorem is_future_at_false_of_check_not_future_at {env : oracle_soroban_sdk_aeneas_shim.Env}
    {now_secs feed_ts : Std.U64}
    (h : oracle.observation.check_not_future_at env now_secs feed_ts = ok ()) :
    oracle.observation.is_future_at now_secs feed_ts = ok false := by
  have ⟨_, hle⟩ := (check_not_future_at_iff env now_secs feed_ts).1 h
  obtain ⟨b, hb, hspec⟩ := spec_imp_eq_ok (is_future_at_spec now_secs feed_ts)
  rw [hb, hspec, decide_eq_false (by omega)]

theorem u256_to_i128_spec (env : oracle_soroban_sdk_aeneas_shim.Env) (value : oracle_soroban_sdk_aeneas_shim.U256) :
    (value.val < 2 ^ 127 →
      oracle.observation.u256_to_i128 env value ⦃ q => q.val = (value.val : Int) ∧ 0 ≤ q.val ⦄) ∧
    (2 ^ 127 ≤ value.val →
      oracle.observation.u256_to_i128 env value = fail .panic) := by
  constructor
  · intro hlt; unfold oracle.observation.u256_to_i128
    step with try_u256_to_i128_spec value as ⟨o, ho⟩
    rcases o with _ | q <;> [omega; (simp only [core.option.Option.unwrap_or_else, WP.spec_ok]; exact ⟨ho.1, by omega⟩)]
  · intro hge; unfold oracle.observation.u256_to_i128
    obtain ⟨o, ho, hspec⟩ := spec_imp_eq_ok (try_u256_to_i128_spec value); rw [ho]
    rcases o with _ | _ <;>
      [simp [core.option.Option.unwrap_or_else, oracle.observation.u256_to_i128.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once];
       omega]

theorem u256_to_i128_eq_ok {env : oracle_soroban_sdk_aeneas_shim.Env} {value : oracle_soroban_sdk_aeneas_shim.U256}
    {q : Std.I128} (h : oracle.observation.u256_to_i128 env value = ok q) :
    q.val = (value.val : Int) ∧ 0 ≤ q.val ∧ value.val < 2 ^ 127 := by
  by_cases hlt : value.val < 2 ^ 127
  · have hs := (u256_to_i128_spec env value).1 hlt; rw [h, WP.spec_ok] at hs; exact ⟨hs.1, hs.2, hlt⟩
  · rw [(u256_to_i128_spec env value).2 (by omega)] at h; exact absurd h (fail_ne_ok .panic q)

theorem ms_per_second_eq : constants.production.shared.MS_PER_SECOND = 1000#u64 := by
  unfold constants.production.shared.MS_PER_SECOND; rfl

theorem millis_to_seconds_spec (ts : Std.U64) :
    oracle.observation.millis_to_seconds ts ⦃ q =>
      q.val = ts.val / 1000 ∧
      q.val * 1000 ≤ ts.val ∧ ts.val < (q.val + 1) * 1000 ∧
      q.val ≤ ts.val ⦄ := by
  unfold oracle.observation.millis_to_seconds; rw [ms_per_second_eq]
  have h1000 : (1000#u64 : Std.U64).val = 1000 := by simp
  obtain ⟨q, hq, hqv, _⟩ := UScalar.div_bv_spec (x := ts) (y := 1000#u64) (by simp [h1000])
  rw [hq, WP.spec_ok, show q.val = ts.val / 1000 by simpa [h1000] using hqv]
  refine ⟨rfl, Nat.div_mul_le_self _ _, ?_, Nat.div_le_self _ _⟩
  have := Nat.div_add_mod ts.val 1000; have := Nat.mod_lt ts.val (by omega : 0 < 1000); omega

theorem millis_to_seconds_mono {ts₁ ts₂ q₁ q₂ : Std.U64}
    (hle : ts₁.val ≤ ts₂.val)
    (h1 : oracle.observation.millis_to_seconds ts₁ = ok q₁)
    (h2 : oracle.observation.millis_to_seconds ts₂ = ok q₂) :
    q₁.val ≤ q₂.val := by
  have hs1 := millis_to_seconds_spec ts₁; rw [h1, WP.spec_ok] at hs1
  have hs2 := millis_to_seconds_spec ts₂; rw [h2, WP.spec_ok] at hs2
  rw [hs1.1, hs2.1]; exact Nat.div_le_div_right hle

theorem millis_to_seconds_superadditive {ts₁ ts₂ tsSum q₁ q₂ qSum : Std.U64}
    (hsum : tsSum.val = ts₁.val + ts₂.val)
    (h1 : oracle.observation.millis_to_seconds ts₁ = ok q₁)
    (h2 : oracle.observation.millis_to_seconds ts₂ = ok q₂)
    (h3 : oracle.observation.millis_to_seconds tsSum = ok qSum) :
    q₁.val + q₂.val ≤ qSum.val := by
  have hs1 := millis_to_seconds_spec ts₁; rw [h1, WP.spec_ok] at hs1
  have hs2 := millis_to_seconds_spec ts₂; rw [h2, WP.spec_ok] at hs2
  have hs3 := millis_to_seconds_spec tsSum; rw [h3, WP.spec_ok] at hs3
  omega

end OracleAeneas.Proofs
