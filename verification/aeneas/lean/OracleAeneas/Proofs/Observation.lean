/-
Oracle observation validation & timestamp/conversion safety,
`common/src/oracle/observation.rs`:
- `try_normalize_positive_price`: rejects `price ≤ 0` (`i128::MIN`, negative,
  zero), `decimals > 18`, and overflow; whenever it returns `ok (some p)`,
  `0 < p.val` and `p.val = price.val * 10^(18 - decimals.val)`. Also relates to
  the oracle decimal bounds `MIN_ORACLE_DECIMALS = 1` and `MAX_ORACLE_DECIMALS = 18`.
- `is_stale`: exact boolean semantics, future-timestamp safety, and monotonicity
  in `now_secs`, `feed_ts`, and `max_stale`.
- `check_not_future_at` & `is_future_at`: fail-closed overflow/skew rejection,
  exact semantics, monotonicity, and agreement.
- `u256_to_i128` & `try_u256_to_i128`: fail-closed above `i128::MAX` (`2^127 - 1`),
  exact non-negative conversion below `2^127`.
- `millis_to_seconds`: total division by `1000`, floor bounds, monotonicity,
  and super-additivity.
-/
import OracleAeneas.Proofs.Lp

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open SorobanLeanAeneas.ResultLemmas
open oracle_aeneas

set_option maxRecDepth 20000

namespace OracleAeneas.Proofs

/-! ## `try_normalize_positive_price` and oracle decimal bounds -/

/-- `WAD_DECIMALS` is `18`. -/
theorem wad_decimals_eq : constants.production.shared.WAD_DECIMALS = 18#u32 := by
  unfold constants.production.shared.WAD_DECIMALS; rfl

/-- `MIN_ORACLE_DECIMALS` is `1` and `MAX_ORACLE_DECIMALS` is `18`. -/
theorem oracle_decimal_bounds_eq :
    oracle.observation.MIN_ORACLE_DECIMALS = 1#u32 ∧
    oracle.observation.MAX_ORACLE_DECIMALS = 18#u32 := by
  unfold oracle.observation.MIN_ORACLE_DECIMALS oracle.observation.MAX_ORACLE_DECIMALS
  exact ⟨rfl, rfl⟩

/-- Oracle feed configuration decimal validity (`MIN_ORACLE_DECIMALS..=MAX_ORACLE_DECIMALS`):
rejects `< 1` and `> 18`, and every valid oracle decimal count satisfies `decimals ≤ WAD_DECIMALS`. -/
theorem valid_oracle_decimals_iff (dec : Std.U32) :
    (oracle.observation.MIN_ORACLE_DECIMALS.val ≤ dec.val ∧
      dec.val ≤ oracle.observation.MAX_ORACLE_DECIMALS.val) ↔
      (1 ≤ dec.val ∧ dec.val ≤ 18) := by
  obtain ⟨hmin, hmax⟩ := oracle_decimal_bounds_eq
  rw [hmin, hmax]
  simp

theorem valid_oracle_decimals_le_wad (dec : Std.U32)
    (hmin : oracle.observation.MIN_ORACLE_DECIMALS.val ≤ dec.val)
    (hmax : dec.val ≤ oracle.observation.MAX_ORACLE_DECIMALS.val) :
    dec.val ≤ constants.production.shared.WAD_DECIMALS.val := by
  obtain ⟨h1, h2⟩ := (valid_oracle_decimals_iff dec).1 ⟨hmin, hmax⟩
  rw [wad_decimals_eq]
  simpa using h2

/-- **`try_normalize_positive_price` is exact and fail-closed.** For every
`i128` price and `u32` decimal count, it returns (never aborts):
- `some p` with `0 < p.val` and `p.val = price.val * 10^(18 - decimals.val)`,
  only when `0 < price.val` and `decimals.val ≤ 18`;
- `none`, only when `price.val ≤ 0`, `decimals.val > 18`, or the scaled price
  does not fit `i128` (`≥ 2^127`).

Note: `try_normalize_positive_price` itself admits `decimals = 0` (upscaling by
`10^18`); the stricter `1 ≤ decimals ≤ 18` check is enforced on configured feeds
by `MIN_ORACLE_DECIMALS..=MAX_ORACLE_DECIMALS` (`feed_shape`). -/
theorem try_normalize_positive_price_spec (price : Std.I128) (decimals : Std.U32) :
    oracle.observation.try_normalize_positive_price price decimals ⦃ o =>
      match o with
      | some p => 0 < price.val ∧ decimals.val ≤ 18 ∧ 0 < p.val ∧
          p.val = price.val * 10 ^ (18 - decimals.val)
      | none => price.val ≤ 0 ∨ 18 < decimals.val ∨
          2 ^ 127 ≤ price.val * 10 ^ (18 - decimals.val) ⦄ := by
  unfold oracle.observation.try_normalize_positive_price
  rw [wad_decimals_eq]
  have h0 : (0#i128 : Std.I128).val = 0 := by simp
  have h18 : (18#u32 : Std.U32).val = 18 := by simp
  by_cases hp : price.val ≤ 0
  · have hpi : price ≤ 0#i128 := by rw [IScalar.le_equiv, h0]; exact hp
    simp only [hpi, ↓reduceIte, WP.spec_ok]
    exact Or.inl hp
  · have hp' : ¬ (price ≤ 0#i128) := by rw [IScalar.le_equiv, h0]; omega
    by_cases hd : 18 < decimals.val
    · have hdi : decimals > 18#u32 := by simp [gt_iff_lt, UScalar.lt_equiv, h18, hd]
      simp only [hp', ↓reduceIte, hdi, WP.spec_ok]
      exact Or.inr (Or.inl hd)
    · have hd' : ¬ (decimals > 18#u32) := by simp [gt_iff_lt, UScalar.lt_equiv, h18]; omega
      simp only [hp', ↓reduceIte, hd']
      step with Wad_try_from_token_upscale_spec price decimals as ⟨o, ho⟩
      cases o with
      | none =>
        simp only [core.option.Option.map_none, WP.spec_ok]
        rcases ho with h | h | h
        · exact Or.inl (by omega)
        · exact Or.inr (Or.inl h)
        · exact Or.inr (Or.inr h)
      | some w =>
        simp only [core.option.Option.map_some, P.Insts.CoreOpsFunctionFnOnceTupleWadI128,
          P.Insts.CoreOpsFunctionFnOnceTupleWadI128.call_once, math.fp.Wad.raw,
          bind_tc_ok, WP.spec_ok]
        obtain ⟨_, hdec, hw⟩ := ho
        have hpow : (0 : Int) < 10 ^ (18 - decimals.val) := by positivity
        have hpos : 0 < price.val := by omega
        exact ⟨hpos, hdec, by rw [hw]; exact Int.mul_pos hpos hpow, hw⟩

/-- `try_normalize_positive_price` rejects every non-positive price (`≤ 0`,
including negative prices and `0`). -/
theorem try_normalize_positive_price_rejects_nonpos (price : Std.I128) (decimals : Std.U32)
    (hp : price.val ≤ 0) :
    oracle.observation.try_normalize_positive_price price decimals = ok none := by
  unfold oracle.observation.try_normalize_positive_price
  have hpi : price ≤ 0#i128 := by simp [IScalar.le_equiv, hp]
  simp [hpi]

/-- `try_normalize_positive_price` rejects `i128::MIN` (`-2^127`). -/
theorem try_normalize_positive_price_rejects_i128_min (decimals : Std.U32) :
    oracle.observation.try_normalize_positive_price core.num.I128.MIN decimals = ok none := by
  apply try_normalize_positive_price_rejects_nonpos
  simp [core.num.I128.MIN, I128.rMin]

/-- `try_normalize_positive_price` rejects `decimals > 18` (`> MAX_ORACLE_DECIMALS`). -/
theorem try_normalize_positive_price_rejects_gt_18 (price : Std.I128) (decimals : Std.U32)
    (hd : 18 < decimals.val) :
    oracle.observation.try_normalize_positive_price price decimals = ok none := by
  by_cases hp : price.val ≤ 0
  · exact try_normalize_positive_price_rejects_nonpos price decimals hp
  · unfold oracle.observation.try_normalize_positive_price
    rw [wad_decimals_eq]
    have hp' : ¬ (price ≤ 0#i128) := by simp [IScalar.le_equiv]; omega
    have hdi : decimals > 18#u32 := by simp [gt_iff_lt, UScalar.lt_equiv, hd]
    simp [hp', hdi]

/-- `try_normalize_positive_price` rejects overflow (`price * 10^(18 - dec) ≥ 2^127`). -/
theorem try_normalize_positive_price_rejects_overflow (price : Std.I128) (decimals : Std.U32)
    (_hdec : decimals.val ≤ 18) (hov : 2 ^ 127 ≤ price.val * 10 ^ (18 - decimals.val)) :
    oracle.observation.try_normalize_positive_price price decimals = ok none := by
  obtain ⟨o, ho, hspec⟩ := spec_imp_eq_ok (try_normalize_positive_price_spec price decimals)
  cases o with
  | none => exact ho
  | some p =>
    exfalso
    have hp := i128_bounds p
    omega

/-- Whenever `try_normalize_positive_price` returns `ok (some p)`, `0 < p.val`. -/
theorem try_normalize_positive_price_pos {price : Std.I128} {decimals : Std.U32} {p : Std.I128}
    (h : oracle.observation.try_normalize_positive_price price decimals = ok (some p)) :
    0 < p.val := by
  have hs := try_normalize_positive_price_spec price decimals
  rw [h, WP.spec_ok] at hs
  exact hs.2.2.1

/-! ## `is_stale` -/

/-- **`is_stale` is exact and never aborts.** Returns `ok true` iff
`feed_ts.val + max_stale.val < now_secs.val`. -/
theorem is_stale_spec (now_secs feed_ts max_stale : Std.U64) :
    oracle.observation.is_stale now_secs feed_ts max_stale ⦃ b =>
      b = decide (feed_ts.val + max_stale.val < now_secs.val) ⦄ := by
  unfold oracle.observation.is_stale
  by_cases hgt : feed_ts.val < now_secs.val
  · have hgt' : now_secs > feed_ts := by simp [gt_iff_lt, UScalar.lt_equiv, hgt]
    simp only [hgt', ↓reduceIte]
    step as ⟨diff, hdiff⟩
    simp only [gt_iff_lt, UScalar.lt_equiv]
    by_cases hs : max_stale.val < diff.val
    · simp [hs, show feed_ts.val + max_stale.val < now_secs.val by omega]
    · simp [hs, show ¬ (feed_ts.val + max_stale.val < now_secs.val) by omega]
  · have hgt' : ¬ (now_secs > feed_ts) := by simp [gt_iff_lt, UScalar.lt_equiv, hgt]
    simp only [hgt', ↓reduceIte, WP.spec_ok]
    simp [show ¬ (feed_ts.val + max_stale.val < now_secs.val) by omega]

/-- `is_stale` returns `ok false` whenever `now_secs ≤ feed_ts`. -/
theorem is_stale_false_of_now_le (now_secs feed_ts max_stale : Std.U64)
    (h : now_secs.val ≤ feed_ts.val) :
    oracle.observation.is_stale now_secs feed_ts max_stale = ok false := by
  obtain ⟨b, hb, hspec⟩ := spec_imp_eq_ok (is_stale_spec now_secs feed_ts max_stale)
  rw [hb, hspec]
  simp [show ¬ (feed_ts.val + max_stale.val < now_secs.val) by omega]

/-- Monotonicity of `is_stale`: advancing `now_secs`, making `feed_ts` older,
or tightening `max_stale` preserves staleness. -/
theorem is_stale_mono {now₁ now₂ ts₁ ts₂ max₁ max₂ : Std.U64}
    (hnow : now₁.val ≤ now₂.val) (hts : ts₂.val ≤ ts₁.val) (hmax : max₂.val ≤ max₁.val)
    (h : oracle.observation.is_stale now₁ ts₁ max₁ = ok true) :
    oracle.observation.is_stale now₂ ts₂ max₂ = ok true := by
  have h1 := is_stale_spec now₁ ts₁ max₁
  rw [h, WP.spec_ok] at h1
  obtain ⟨b, hb, h2⟩ := spec_imp_eq_ok (is_stale_spec now₂ ts₂ max₂)
  rw [hb, h2]
  have h1' : ts₁.val + max₁.val < now₁.val := of_decide_eq_true h1.symm
  rw [decide_eq_true (by omega)]

/-! ## `check_not_future_at` and `is_future_at` -/

/-- `MAX_FUTURE_SKEW_SECONDS` is `60`. -/
theorem max_future_skew_eq : oracle.observation.MAX_FUTURE_SKEW_SECONDS = 60#u64 := by
  unfold oracle.observation.MAX_FUTURE_SKEW_SECONDS; rfl

private theorem u64_checked_add_eq_spec (a b : Std.U64) :
    (match U64.checked_add a b with
    | some s => a.val + b.val ≤ U64.max ∧ s.val = a.val + b.val
    | none => U64.max < a.val + b.val) := by
  have hs := U64.checked_add_bv_spec a b
  cases hc : U64.checked_add a b with
  | none => rw [hc] at hs; exact hs
  | some s => rw [hc] at hs; exact ⟨hs.1, hs.2.1⟩

private theorem fail_ne_ok {α : Type _} (e : Error) (x : α) : fail e ≠ ok x := by
  intro h
  have hs : (fail e : Result α) ⦃ _ => True ⦄ := by rw [h]; simp
  exact (WP.spec_fail e).mp hs

/-- **`check_not_future_at` is exact and fail-closed.** Succeeds (`= ok ()`)
if and only if `now_secs + 60` fits in `u64` and `feed_ts ≤ now_secs + 60`.
Fails closed on either `u64` overflow or excessive future skew. -/
theorem check_not_future_at_iff (env : aeneas_oracle_shim.Env) (now_secs feed_ts : Std.U64) :
    oracle.observation.check_not_future_at env now_secs feed_ts = ok () ↔
      now_secs.val + 60 ≤ U64.max ∧ feed_ts.val ≤ now_secs.val + 60 := by
  unfold oracle.observation.check_not_future_at
  rw [max_future_skew_eq]
  have h60 : (60#u64 : Std.U64).val = 60 := by simp
  have hs := u64_checked_add_eq_spec now_secs 60#u64
  rw [h60] at hs
  cases hc : U64.checked_add now_secs 60#u64 with
  | none =>
    rw [hc] at hs
    simp only [lift, bind_ok, core.option.Option.unwrap_or_else,
      oracle.observation.check_not_future_at.closure.Insts.CoreOpsFunctionFnOnceTupleU64.call_once]
    constructor
    · intro h
      simp [Result.fail_eq_vis] at h
    · intro h; omega
  | some max_ts =>
    rw [hc] at hs
    simp only [lift, bind_ok, core.option.Option.unwrap_or_else, massert, UScalar.le_equiv]
    by_cases hle : feed_ts.val ≤ max_ts.val
    · simp only [hle, ↓reduceIte, true_iff]; exact ⟨hs.1, by omega⟩
    · simp only [hle, ↓reduceIte]
      constructor
      · intro h; exact absurd h (fail_ne_ok .assertionFailure ())
      · intro h; omega

/-- `check_not_future_at` fails closed on `u64` addition overflow (`now_secs + 60 > U64.max`). -/
theorem check_not_future_at_overflow (env : aeneas_oracle_shim.Env) (now_secs feed_ts : Std.U64)
    (hov : U64.max < now_secs.val + 60) :
    oracle.observation.check_not_future_at env now_secs feed_ts = fail .panic := by
  unfold oracle.observation.check_not_future_at
  rw [max_future_skew_eq]
  have h60 : (60#u64 : Std.U64).val = 60 := by simp
  have hs := u64_checked_add_eq_spec now_secs 60#u64
  rw [h60] at hs
  cases hc : U64.checked_add now_secs 60#u64 with
  | none =>
    simp only [lift, bind_ok, core.option.Option.unwrap_or_else,
      oracle.observation.check_not_future_at.closure.Insts.CoreOpsFunctionFnOnceTupleU64.call_once]
    simp only [Result.fail_eq_vis, Aeneas.Std.bind_vis]
    congr 1; funext x; cases x
  | some _ =>
    rw [hc] at hs; omega

/-- `check_not_future_at` fails closed when `feed_ts > now_secs + 60`. -/
theorem check_not_future_at_rejects_future (env : aeneas_oracle_shim.Env)
    (now_secs feed_ts : Std.U64) (hle : now_secs.val + 60 ≤ U64.max)
    (hfut : now_secs.val + 60 < feed_ts.val) :
    oracle.observation.check_not_future_at env now_secs feed_ts = fail .assertionFailure := by
  unfold oracle.observation.check_not_future_at
  rw [max_future_skew_eq]
  have h60 : (60#u64 : Std.U64).val = 60 := by simp
  have hs := u64_checked_add_eq_spec now_secs 60#u64
  rw [h60] at hs
  cases hc : U64.checked_add now_secs 60#u64 with
  | none => rw [hc] at hs; omega
  | some max_ts =>
    rw [hc] at hs
    have hnot : ¬ (feed_ts.val ≤ max_ts.val) := by omega
    simp [lift, core.option.Option.unwrap_or_else, massert, UScalar.le_equiv, hnot]

/-- **`is_future_at` is total and exact over mathematical integers.** Even when
`now_secs + 60` overflows `u64`, every `u64` `feed_ts ≤ U64.max < now_secs + 60`,
so returning `false` matches `decide (now_secs.val + 60 < feed_ts.val)` unconditionally. -/
theorem is_future_at_spec (now_secs feed_ts : Std.U64) :
    oracle.observation.is_future_at now_secs feed_ts ⦃ b =>
      b = decide (now_secs.val + 60 < feed_ts.val) ⦄ := by
  unfold oracle.observation.is_future_at
  rw [max_future_skew_eq]
  have h60 : (60#u64 : Std.U64).val = 60 := by simp
  have hs := u64_checked_add_eq_spec now_secs 60#u64
  rw [h60] at hs
  cases hc : U64.checked_add now_secs 60#u64 with
  | none =>
    rw [hc] at hs
    have hfb := feed_ts.hBounds
    simp only [UScalarTy.numBits, U64.max_eq] at hfb hs
    simp only [lift, bind_ok, WP.spec_ok]
    symm; exact decide_eq_false (by omega)
  | some max_ts =>
    rw [hc] at hs
    simp only [lift, bind_ok, gt_iff_lt, UScalar.lt_equiv, WP.spec_ok, hs.2]

/-- Monotonicity of `is_future_at`: a later `feed_ts` or earlier `now_secs`
preserves `is_future_at = true`. -/
theorem is_future_at_mono {now₁ now₂ ts₁ ts₂ : Std.U64}
    (hnow : now₂.val ≤ now₁.val) (hts : ts₁.val ≤ ts₂.val)
    (h : oracle.observation.is_future_at now₁ ts₁ = ok true) :
    oracle.observation.is_future_at now₂ ts₂ = ok true := by
  have h1 := is_future_at_spec now₁ ts₁
  rw [h, WP.spec_ok] at h1
  obtain ⟨b, hb, h2⟩ := spec_imp_eq_ok (is_future_at_spec now₂ ts₂)
  rw [hb, h2]
  have h1' : now₁.val + 60 < ts₁.val := of_decide_eq_true h1.symm
  rw [decide_eq_true (by omega)]

/-- Agreement between `check_not_future_at` and `is_future_at`: whenever
`check_not_future_at` succeeds, `is_future_at` returns `ok false`. -/
theorem is_future_at_false_of_check_not_future_at {env : aeneas_oracle_shim.Env}
    {now_secs feed_ts : Std.U64}
    (h : oracle.observation.check_not_future_at env now_secs feed_ts = ok ()) :
    oracle.observation.is_future_at now_secs feed_ts = ok false := by
  have ⟨_, hle⟩ := (check_not_future_at_iff env now_secs feed_ts).1 h
  obtain ⟨b, hb, hspec⟩ := spec_imp_eq_ok (is_future_at_spec now_secs feed_ts)
  rw [hb, hspec, decide_eq_false (by omega)]

/-! ## `u256_to_i128` -/

/-- **`u256_to_i128` is exact below `2^127` and fails closed at `≥ 2^127`.** -/
theorem u256_to_i128_spec (env : aeneas_oracle_shim.Env) (value : aeneas_oracle_shim.U256) :
    (value.val < 2 ^ 127 →
      oracle.observation.u256_to_i128 env value ⦃ q => q.val = (value.val : Int) ∧ 0 ≤ q.val ⦄) ∧
    (2 ^ 127 ≤ value.val →
      oracle.observation.u256_to_i128 env value = fail .panic) := by
  constructor
  · intro hlt
    unfold oracle.observation.u256_to_i128
    step with try_u256_to_i128_spec value as ⟨o, ho⟩
    cases o with
    | none => exfalso; omega
    | some q =>
      simp only [core.option.Option.unwrap_or_else, WP.spec_ok]
      exact ⟨ho.1, by omega⟩
  · intro hge
    unfold oracle.observation.u256_to_i128
    obtain ⟨o, ho, hspec⟩ := spec_imp_eq_ok (try_u256_to_i128_spec value)
    rw [ho]
    cases o with
    | some _ => exfalso; omega
    | none =>
      simp [core.option.Option.unwrap_or_else,
        oracle.observation.u256_to_i128.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-- `u256_to_i128` success yields a non-negative `i128` equal to `value`. -/
theorem u256_to_i128_eq_ok {env : aeneas_oracle_shim.Env} {value : aeneas_oracle_shim.U256}
    {q : Std.I128} (h : oracle.observation.u256_to_i128 env value = ok q) :
    q.val = (value.val : Int) ∧ 0 ≤ q.val ∧ value.val < 2 ^ 127 := by
  by_cases hlt : value.val < 2 ^ 127
  · have hs := (u256_to_i128_spec env value).1 hlt
    rw [h, WP.spec_ok] at hs
    exact ⟨hs.1, hs.2, hlt⟩
  · have hf := (u256_to_i128_spec env value).2 (by omega)
    rw [hf] at h
    exact absurd h (fail_ne_ok .panic q)

/-! ## `millis_to_seconds` -/

/-- `MS_PER_SECOND` is `1000`. -/
theorem ms_per_second_eq : constants.production.shared.MS_PER_SECOND = 1000#u64 := by
  unfold constants.production.shared.MS_PER_SECOND; rfl

/-- **`millis_to_seconds` is exact floor division by `1000` and never aborts.** -/
theorem millis_to_seconds_spec (ts : Std.U64) :
    oracle.observation.millis_to_seconds ts ⦃ q =>
      q.val = ts.val / 1000 ∧
      q.val * 1000 ≤ ts.val ∧ ts.val < (q.val + 1) * 1000 ∧
      q.val ≤ ts.val ⦄ := by
  unfold oracle.observation.millis_to_seconds
  rw [ms_per_second_eq]
  have h1000 : (1000#u64 : Std.U64).val = 1000 := by simp
  obtain ⟨q, hq, hqv, _⟩ := UScalar.div_bv_spec (x := ts) (y := 1000#u64) (by simp [h1000])
  rw [hq, WP.spec_ok]
  have hqv' : q.val = ts.val / 1000 := by simpa [h1000] using hqv
  rw [hqv']
  refine ⟨rfl, Nat.div_mul_le_self _ _, ?_, Nat.div_le_self _ _⟩
  have := Nat.div_add_mod ts.val 1000
  have := Nat.mod_lt ts.val (by omega : 0 < 1000)
  omega

/-- Monotonicity of `millis_to_seconds`: `ts₁ ≤ ts₂ → millis_to_seconds ts₁ ≤ millis_to_seconds ts₂`. -/
theorem millis_to_seconds_mono {ts₁ ts₂ q₁ q₂ : Std.U64}
    (hle : ts₁.val ≤ ts₂.val)
    (h1 : oracle.observation.millis_to_seconds ts₁ = ok q₁)
    (h2 : oracle.observation.millis_to_seconds ts₂ = ok q₂) :
    q₁.val ≤ q₂.val := by
  have hs1 := millis_to_seconds_spec ts₁; rw [h1, WP.spec_ok] at hs1
  have hs2 := millis_to_seconds_spec ts₂; rw [h2, WP.spec_ok] at hs2
  rw [hs1.1, hs2.1]
  exact Nat.div_le_div_right hle

/-- Super-additivity of `millis_to_seconds`: rounding down loses at most `999` ms,
so `⌊a/1000⌋ + ⌊b/1000⌋ ≤ ⌊(a+b)/1000⌋`. -/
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
