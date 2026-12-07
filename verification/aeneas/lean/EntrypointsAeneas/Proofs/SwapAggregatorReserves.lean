/-
Formal security proofs directly against the Aeneas-extracted production
`contracts/swap-aggregator/src/{math,storage,fees}.rs` (`swap_agg_aeneas.*` in
`EntrypointsAeneas/Funs.lean`):

1. **Checked Arithmetic & `scale_amount` (`math.rs`)**:
   - Full iff characterization and overflow fail-closed (`fail .panic`, including
     `i128::MIN` edge cases) for `swap_agg_aeneas.math.{checked_add, checked_mul}`.
   - Exact `FixedPoint.Spec.IsFloor` / `FixedPoint.Spec.IsCeil` semantics for
     `swap_agg_aeneas.math.scale_amount` across BOTH the fast native `i128` path
     and the widened `I256` fallback path, plus zero/negative/`i128::MIN`/overflow
     fail-closed theorems and `floor ≤ ceil ≤ floor + 1`.

2. **Storage Reserve-Accounting Invariant & Monotonicity (`storage.rs`)**:
   - Exact correspondence between `swap_agg_aeneas.storage.{reserve, credit_bucket,
     accumulate_swap_fees, release, take_fee_bucket}` and a stateful persistent
     `FeeStorageState` over `swap_agg_aeneas.types.DataKey`.
   - Inductive preservation of
     `ReservedTotal(tok) = AdminFee(tok) + ∑ᶠ id, ReferralFee(id, tok)` and
     non-negativity (`≥ 0`) across `accumulate_swap_fees`, `take_fee_bucket`,
     paired `credit_bucket + reserve`, `reserve`, `release`, and arbitrary finite
     operation traces, plus reserve monotonicity and non-underflow of
     `take_fee_bucket` under the invariant.

3. **Fee Caps, Negative/Extreme Input Rejection & Conservation (`fees.rs`)**:
   - Universal fail-closed rejection (`< 0`, `i128::MIN`, `bps > 1000` (`FEE_CAP`),
     `u32` saturating wrap-around, `i128` overflow, slippage) and `≤ 10%` fee
     conservation (`admin_fee + referral_fee ≤ amount / 10`) across
     `{set_static_fee, checked_protocol_fee_bps, fee_amount, fee_amounts,
     apply_fees_on_token, accrue_fixed_output_fees}`, composed with storage
     reserve-accounting preservation.

4. **Concrete Non-Vacuity Witnesses**:
   - Wide `I256`-fallback `scale_amount` floor/ceil witness and multi-step
     `accumulateSwapFees` + `takeFeeBucket` reserve-accounting trace.
-/
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.SwapAggregator
import FixedPoint.FloorCeilSpec

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge
open EntrypointsAeneas.Proofs.SwapAggregator

namespace EntrypointsAeneas.Proofs.SwapAggregatorReserves

/-! ## 1. Checked Arithmetic & `scale_amount` (`math.rs`) -/

private theorem checked_add_none_iff (a b : Std.I128) :
    I128.checked_add a b = none ↔ (a.val + b.val < -2^127 ∨ 2^127 ≤ a.val + b.val) := by
  have hs := I128.checked_add_bv_spec a b
  rw [show I128.checked_add a b = core.num.checked_add_IScalar a b from rfl]
  cases hc : core.num.checked_add_IScalar a b with
  | none =>
    rw [hc] at hs
    simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs
    constructor
    · intro _; omega
    · intro _; rfl
  | some z =>
    rw [hc] at hs
    have hzb := i128_bounds z
    have hzv := hs.2.2.1
    constructor
    · intro h; simp at h
    · intro hout; exfalso; omega

private theorem checked_mul_none_iff (a b : Std.I128) :
    I128.checked_mul a b = none ↔ (a.val * b.val < -2^127 ∨ 2^127 ≤ a.val * b.val) := by
  have hs := I128.checked_mul_bv_spec a b
  rw [show I128.checked_mul a b = core.num.checked_mul_IScalar a b from rfl]
  cases hc : core.num.checked_mul_IScalar a b with
  | none =>
    rw [hc] at hs
    simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs
    constructor
    · intro _; omega
    · intro _; rfl
  | some z =>
    rw [hc] at hs
    have hzb := i128_bounds z
    have hzv := hs.2.2.1
    constructor
    · intro h; simp at h
    · intro hout; exfalso; omega

/-- `checked_add` fails closed with `.panic` whenever `a + b` overflows `i128`. -/
theorem checked_add_overflow_fails (env : aeneas_entrypoints_shim.Env) (a b : Std.I128)
    (hout : a.val + b.val < -2^127 ∨ 2^127 ≤ a.val + b.val) :
    swap_agg_aeneas.math.checked_add env a b = fail .panic := by
  unfold swap_agg_aeneas.math.checked_add
  have hn : I128.checked_add a b = none := (checked_add_none_iff a b).mpr hout
  simp [hn, lift, core.option.Option.unwrap_or_else,
    swap_agg_aeneas.math.checked_add.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-- Exact iff characterization of `checked_add`: succeeds with `a.val + b.val` iff
the sum fits in `[-2^127, 2^127 - 1]`. -/
theorem checked_add_ok_iff (env : aeneas_entrypoints_shim.Env) (a b : Std.I128) :
    (∃ r, swap_agg_aeneas.math.checked_add env a b = ok r ∧ r.val = a.val + b.val) ↔
      (-2^127 ≤ a.val + b.val ∧ a.val + b.val < 2^127) := by
  constructor
  · rintro ⟨r, _, hval⟩
    have hb := i128_bounds r
    omega
  · rintro ⟨hlo, hhi⟩
    obtain ⟨c, hcv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds hlo hhi
    have hc : I128.checked_add a b = some c := by
      have hs := I128.checked_add_bv_spec a b
      rw [show I128.checked_add a b = core.num.checked_add_IScalar a b from rfl]
      cases hopt : core.num.checked_add_IScalar a b with
      | none =>
        rw [hopt] at hs
        simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs
        omega
      | some z =>
        rw [hopt] at hs
        congr 1
        exact IScalar.eq_of_val_eq (by omega)
    refine ⟨c, ?_, hcv.2⟩
    unfold swap_agg_aeneas.math.checked_add
    simp [hc, lift, core.option.Option.unwrap_or_else]

private theorem checked_add_cases (env : aeneas_entrypoints_shim.Env) (a b : Std.I128) :
    (∃ r, swap_agg_aeneas.math.checked_add env a b = ok r) ∨
      swap_agg_aeneas.math.checked_add env a b = fail .panic := by
  by_cases h : -2^127 ≤ a.val + b.val ∧ a.val + b.val < 2^127
  · obtain ⟨r, hr, _⟩ := (checked_add_ok_iff env a b).mpr h
    exact Or.inl ⟨r, hr⟩
  · exact Or.inr (checked_add_overflow_fails env a b (by omega))

private theorem i128_sub_cases (a b : Std.I128) :
    (∃ r, a - b = ok r) ∨ a - b = fail .integerOverflow := by
  by_cases h : -2^127 ≤ a.val - b.val ∧ a.val - b.val < 2^127
  · obtain ⟨r, hr, _⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds h.1 h.2
    refine Or.inl ⟨r, ?_⟩
    change IScalar.tryMk .I128 (a.val - b.val) = ok r
    simp [IScalar.tryMk, hr, Result.ofOption]
  · have hopt := IScalar.tryMkOpt_eq .I128 (a.val - b.val)
    cases ho : IScalar.tryMkOpt .I128 (a.val - b.val) with
    | none =>
      refine Or.inr ?_
      change IScalar.tryMk .I128 (a.val - b.val) = fail .integerOverflow
      simp [IScalar.tryMk, ho, Result.ofOption]
    | some z =>
      rw [ho] at hopt
      have hzb := i128_bounds z
      exfalso; omega

/-- `checked_add env i128::MIN b` fails closed for every `b < 0`. -/
theorem checked_add_i128_min_neg_fails (env : aeneas_entrypoints_shim.Env) (b : Std.I128)
    (hb : b.val < 0) :
    swap_agg_aeneas.math.checked_add env core.num.I128.MIN b = fail .panic := by
  apply checked_add_overflow_fails
  have hmin : (core.num.I128.MIN).val = -2^127 := by simp [core.num.I128.MIN, I128.rMin]
  omega

/-- `checked_mul` fails closed with `.panic` whenever `a * b` overflows `i128`. -/
theorem checked_mul_overflow_fails (env : aeneas_entrypoints_shim.Env) (a b : Std.I128)
    (hout : a.val * b.val < -2^127 ∨ 2^127 ≤ a.val * b.val) :
    swap_agg_aeneas.math.checked_mul env a b = fail .panic := by
  unfold swap_agg_aeneas.math.checked_mul
  have hn : I128.checked_mul a b = none := (checked_mul_none_iff a b).mpr hout
  simp [hn, lift, core.option.Option.unwrap_or_else,
    swap_agg_aeneas.math.checked_mul.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-- Exact iff characterization of `checked_mul`: succeeds with `a.val * b.val` iff
the product fits in `[-2^127, 2^127 - 1]`. -/
theorem checked_mul_ok_iff (env : aeneas_entrypoints_shim.Env) (a b : Std.I128) :
    (∃ r, swap_agg_aeneas.math.checked_mul env a b = ok r ∧ r.val = a.val * b.val) ↔
      (-2^127 ≤ a.val * b.val ∧ a.val * b.val < 2^127) := by
  constructor
  · rintro ⟨r, _, hval⟩
    have hb := i128_bounds r
    omega
  · rintro ⟨hlo, hhi⟩
    obtain ⟨c, hcv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds hlo hhi
    have hc : I128.checked_mul a b = some c := by
      have hs := I128.checked_mul_bv_spec a b
      rw [show I128.checked_mul a b = core.num.checked_mul_IScalar a b from rfl]
      cases hopt : core.num.checked_mul_IScalar a b with
      | none =>
        rw [hopt] at hs
        simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs
        omega
      | some z =>
        rw [hopt] at hs
        congr 1
        exact IScalar.eq_of_val_eq (by omega)
    refine ⟨c, ?_, hcv.2⟩
    unfold swap_agg_aeneas.math.checked_mul
    simp [hc, lift, core.option.Option.unwrap_or_else]

/-- `checked_mul env i128::MIN negOne` fails closed with `.panic` whenever `negOne = -1`. -/
theorem checked_mul_i128_min_neg_one_fails (env : aeneas_entrypoints_shim.Env)
    (negOne : Std.I128) (hneg1 : negOne.val = -1) :
    swap_agg_aeneas.math.checked_mul env core.num.I128.MIN negOne = fail .panic := by
  apply checked_mul_overflow_fails
  have hmin : (core.num.I128.MIN).val = -2^127 := by simp [core.num.I128.MIN, I128.rMin]
  rw [hmin, hneg1]
  omega

/-- `checked_mul env i128::MIN b` fails closed for every `b < 0`. -/
theorem checked_mul_i128_min_neg_fails (env : aeneas_entrypoints_shim.Env) (b : Std.I128)
    (hb : b.val < 0) :
    swap_agg_aeneas.math.checked_mul env core.num.I128.MIN b = fail .panic := by
  apply checked_mul_overflow_fails
  have hmin : (core.num.I128.MIN).val = -2^127 := by simp [core.num.I128.MIN, I128.rMin]
  have hge : 2^127 ≤ (-2^127 : Int) * b.val := by nlinarith
  exact Or.inr (by simpa [hmin] using hge)

/-! ### Exact `RatioRounding.checked_scale` and `scale_amount` Semantics -/

private def scaleExact (rnd : common.math.RatioRounding) (amount num den : Int) : Int :=
  match rnd with
  | .Floor => (amount * num) / den
  | .Ceil => (amount * num + den - 1) / den

private theorem div_floor_i128_nonneg_pos (p d : Std.I128) (hp : 0 ≤ p.val) (hd : 0 < d.val) :
    ∃ q : Std.I128,
      common.math.fp_core.div_floor_i128 p d = ok (some q) ∧
      q.val = p.val / d.val ∧
      IsFloor p.val d.val q.val := by
  unfold common.math.fp_core.div_floor_i128
  have hdiv := I128.checked_div_bv_spec p d
  rw [show I128.checked_div p d = core.num.checked_div_IScalar p d from rfl]
  cases hc : core.num.checked_div_IScalar p d with
  | none =>
    rw [hc] at hdiv
    exfalso
    rcases hdiv with h0 | ⟨_, hd1⟩ <;> omega
  | some val =>
    rw [hc] at hdiv
    obtain ⟨_, _, hval, _⟩ := hdiv
    have hvt : val.val = p.val / d.val := by
      have : val.val = Int.tdiv p.val d.val := by simpa using hval
      rw [this, Int.tdiv_eq_ediv_of_nonneg hp]
    obtain ⟨rem, hrem⟩ : ∃ rem, p % d = ok rem := by
      change ∃ rem, IScalar.rem p d = ok rem
      simp [IScalar.rem, show d.val ≠ 0 by omega]
    have hrem_spec := IScalar.rem_bv_spec (x := p) (y := d) (by omega)
    rw [hrem, WP.spec_ok] at hrem_spec
    have hremv := hrem_spec.1
    have hnp : ¬ (p < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
    have hnd : ¬ (d < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
    have hisf : IsFloor p.val d.val val.val := by
      unfold IsFloor
      rw [ite_eq_left hd, hvt]
      have hsum := Int.mul_ediv_add_emod p.val d.val
      have hm0 := Int.emod_nonneg p.val (by omega : d.val ≠ 0)
      have hm1 := Int.emod_lt_of_pos p.val hd
      have hmc : p.val / d.val * d.val = d.val * (p.val / d.val) := mul_comm _ _
      omega
    refine ⟨val, ?_, hvt, hisf⟩
    simp only [lift, bind_ok, core.option.Option.Insts.CoreOpsTry_traitTry.branch, hrem]
    by_cases hrz : rem = 0#i128 <;> simp [hrz, hnp, hnd]

private theorem div_ceil_i128_nonneg_pos (p d : Std.I128) (hp : 0 ≤ p.val) (hd : 0 < d.val) :
    ∃ q : Std.I128,
      common.math.fp_core.div_ceil_i128 p d = ok (some q) ∧
      q.val = (p.val + d.val - 1) / d.val ∧
      IsCeil p.val d.val q.val := by
  unfold common.math.fp_core.div_ceil_i128
  have hdiv := I128.checked_div_bv_spec p d
  rw [show I128.checked_div p d = core.num.checked_div_IScalar p d from rfl]
  cases hc : core.num.checked_div_IScalar p d with
  | none =>
    rw [hc] at hdiv
    exfalso
    rcases hdiv with h0 | ⟨_, hd1⟩ <;> omega
  | some val =>
    rw [hc] at hdiv
    obtain ⟨_, _, hval, _⟩ := hdiv
    have hvt : val.val = p.val / d.val := by
      have : val.val = Int.tdiv p.val d.val := by simpa using hval
      rw [this, Int.tdiv_eq_ediv_of_nonneg hp]
    obtain ⟨rem, hrem⟩ : ∃ rem, p % d = ok rem := by
      change ∃ rem, IScalar.rem p d = ok rem
      simp [IScalar.rem, show d.val ≠ 0 by omega]
    have hrem_spec := IScalar.rem_bv_spec (x := p) (y := d) (by omega)
    rw [hrem, WP.spec_ok] at hrem_spec
    have hremv := hrem_spec.1
    have hrt : rem.val = p.val % d.val := by
      have : rem.val = Int.tmod p.val d.val := by simpa using hremv
      rw [this, Int.tmod_eq_emod_of_nonneg hp]
    have hnp : ¬ (p < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
    have hnd : ¬ (d < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
    by_cases hrz : rem = 0#i128
    · have hm0 : p.val % d.val = 0 := by rw [← hrt, hrz]; rfl
      have hdiv_exact : p.val = d.val * (p.val / d.val) := by
        have := Int.mul_ediv_add_emod p.val d.val; omega
      have hceil_eq : val.val = (p.val + d.val - 1) / d.val := by
        rw [hvt]
        have hnum : p.val + d.val - 1 = d.val * (p.val / d.val) + (d.val - 1) := by omega
        have hmul_div : (d.val * (p.val / d.val) + (d.val - 1)) / d.val =
            p.val / d.val + (d.val - 1) / d.val := Int.mul_add_ediv_left _ _ (by omega)
        have hrem_z : (d.val - 1) / d.val = 0 := Int.ediv_eq_zero_of_lt (by omega) (by omega)
        rw [hnum, hmul_div, hrem_z]
        omega
      have hisc : IsCeil p.val d.val val.val := by
        unfold IsCeil
        rw [ite_eq_left hd, hvt]
        have hmc : p.val / d.val * d.val = d.val * (p.val / d.val) := mul_comm _ _
        omega
      refine ⟨val, ?_, hceil_eq, hisc⟩
      simp [lift, core.option.Option.Insts.CoreOpsTry_traitTry.branch, hrem, hrz]
    · have hmnz : p.val % d.val ≠ 0 := by
        intro h0; apply hrz; apply IScalar.eq_of_val_eq; simp [hrt, h0]
      have hdge2 : 2 ≤ d.val := by
        by_contra hlt
        have hd1 : d.val = 1 := by omega
        simp [hd1] at hmnz
      have hvb := i128_bounds p
      have hval_le : val.val ≤ p.val / 2 := by
        rw [hvt]
        have h1 : d.val * (p.val / d.val) + p.val % d.val = p.val := Int.mul_ediv_add_emod p.val d.val
        have h2 : 0 ≤ p.val % d.val := Int.emod_nonneg p.val (by omega)
        have h3 : 0 ≤ p.val / d.val := Int.ediv_nonneg hp (by omega)
        have h4 : 2 * (p.val / d.val) ≤ d.val * (p.val / d.val) := by nlinarith
        have h5 : 2 * (p.val / 2) + p.val % 2 = p.val := Int.mul_ediv_add_emod p.val 2
        have h6 : p.val % 2 < 2 := Int.emod_lt_of_pos p.val (by omega)
        omega
      have hval_lt : val.val + 1 < 2^127 := by omega
      have hval_nn : -2^127 ≤ val.val + 1 := by
        have : 0 ≤ p.val / d.val := Int.ediv_nonneg hp (by omega)
        rw [hvt]; omega
      obtain ⟨q, hqv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds hval_nn hval_lt
      have h1 : (1#i128 : Std.I128).val = 1 := by decide
      have hadd1 : I128.checked_add val 1#i128 = some q := by
        have hs := I128.checked_add_bv_spec val 1#i128
        rw [show I128.checked_add val 1#i128 = core.num.checked_add_IScalar val 1#i128 from rfl]
        cases hopt : core.num.checked_add_IScalar val 1#i128 with
        | none =>
          rw [hopt] at hs
          simp only [I128.min, I128.max, I128.numBits, IScalarTy.numBits] at hs
          omega
        | some z =>
          rw [hopt] at hs
          congr 1
          exact IScalar.eq_of_val_eq (by have := hs.2.2.1; omega)
      have hmod_pos : 0 < p.val % d.val ∧ p.val % d.val < d.val := by
        have := Int.emod_nonneg p.val (by omega : d.val ≠ 0)
        have := Int.emod_lt_of_pos p.val hd
        omega
      have hceil_eq : q.val = (p.val + d.val - 1) / d.val := by
        have hsum : p.val = d.val * (p.val / d.val) + p.val % d.val := (Int.mul_ediv_add_emod p.val d.val).symm
        have hnum_eq : p.val + d.val - 1 = d.val * (p.val / d.val + 1) + (p.val % d.val - 1) := by
          rw [mul_add, mul_one]; omega
        have hmul_div : (d.val * (p.val / d.val + 1) + (p.val % d.val - 1)) / d.val =
            (p.val / d.val + 1) + (p.val % d.val - 1) / d.val :=
          Int.mul_add_ediv_left _ _ (by omega)
        have hrem_z : (p.val % d.val - 1) / d.val = 0 :=
          Int.ediv_eq_zero_of_lt (by omega) (by omega)
        rw [hqv.2, hvt, hnum_eq, hmul_div, hrem_z]
        omega
      have hisc : IsCeil p.val d.val q.val := by
        unfold IsCeil
        rw [ite_eq_left hd, hceil_eq]
        have hsum := Int.mul_ediv_add_emod (p.val + d.val - 1) d.val
        have hm0 := Int.emod_nonneg (p.val + d.val - 1) (by omega : d.val ≠ 0)
        have hm1 := Int.emod_lt_of_pos (p.val + d.val - 1) hd
        have hmc : (p.val + d.val - 1) / d.val * d.val = d.val * ((p.val + d.val - 1) / d.val) :=
          mul_comm _ _
        omega
      refine ⟨q, ?_, hceil_eq, hisc⟩
      have hrem_nz : rem.val ≠ 0 := by omega
      simp [lift, core.option.Option.Insts.CoreOpsTry_traitTry.branch, hrem, hrem_nz, hnp, hnd, hadd1]

private theorem checked_scale_nonneg_pos_spec
    (env : aeneas_entrypoints_shim.Env) (amount num den : Std.I128)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : 0 < den.val)
    (rnd : common.math.RatioRounding) :
    (scaleExact rnd amount.val num.val den.val < 2^127 → ∃ r : Std.I128,
      common.math.RatioRounding.checked_scale rnd env amount num den = ok (some r) ∧
      r.val = scaleExact rnd amount.val num.val den.val ∧
      0 ≤ r.val ∧
      (rnd = .Floor → IsFloor (amount.val * num.val) den.val r.val) ∧
      (rnd = .Ceil → IsCeil (amount.val * num.val) den.val r.val)) ∧
    (2^127 ≤ scaleExact rnd amount.val num.val den.val →
      common.math.RatioRounding.checked_scale rnd env amount num den = ok none) := by
  have hdnz : den ≠ 0#i128 := fun h => by
    have : den.val = 0 := by rw [h]; rfl
    omega
  have hprod_nn : 0 ≤ amount.val * num.val := mul_nonneg ha hn
  have hprod_bound : amount.val * num.val < 2^254 := by
    have hab := i128_bounds amount
    have hnb := i128_bounds num
    nlinarith
  have hfloor_nn : 0 ≤ (amount.val * num.val) / den.val := Int.ediv_nonneg hprod_nn (by omega)
  have hceil_nn : 0 ≤ (amount.val * num.val + den.val - 1) / den.val :=
    Int.ediv_nonneg (by omega) (by omega)
  have hfloor_isFloor : IsFloor (amount.val * num.val) den.val ((amount.val * num.val) / den.val) := by
    unfold IsFloor; rw [ite_eq_left hd]
    have hsum := Int.mul_ediv_add_emod (amount.val * num.val) den.val
    have hm0 := Int.emod_nonneg (amount.val * num.val) (by omega : den.val ≠ 0)
    have hm1 := Int.emod_lt_of_pos (amount.val * num.val) hd
    have hmc : (amount.val * num.val) / den.val * den.val =
        den.val * ((amount.val * num.val) / den.val) := mul_comm _ _
    omega
  have hceil_isCeil : IsCeil (amount.val * num.val) den.val ((amount.val * num.val + den.val - 1) / den.val) := by
    unfold IsCeil; rw [ite_eq_left hd]
    have hsum := Int.mul_ediv_add_emod (amount.val * num.val + den.val - 1) den.val
    have hm0 := Int.emod_nonneg (amount.val * num.val + den.val - 1) (by omega : den.val ≠ 0)
    have hm1 := Int.emod_lt_of_pos (amount.val * num.val + den.val - 1) hd
    have hmc : (amount.val * num.val + den.val - 1) / den.val * den.val =
        den.val * ((amount.val * num.val + den.val - 1) / den.val) := mul_comm _ _
    omega
  unfold common.math.RatioRounding.checked_scale
  simp only [hdnz, ↓reduceIte, lift, bind_ok]
  have hmul := I128.checked_mul_bv_spec amount num
  rw [show I128.checked_mul amount num = core.num.checked_mul_IScalar amount num from rfl]
  cases hm : core.num.checked_mul_IScalar amount num with
  | some prod =>
    rw [hm] at hmul
    obtain ⟨_, _, hpm, _⟩ := hmul
    have hpnn : 0 ≤ prod.val := by rw [hpm]; exact hprod_nn
    cases rnd with
    | Floor =>
      simp only [scaleExact]
      obtain ⟨q, hq, hqv, hqf⟩ := div_floor_i128_nonneg_pos prod den hpnn hd
      have hqex : q.val = (amount.val * num.val) / den.val := by rw [hqv, hpm]
      have hqlt : (amount.val * num.val) / den.val < 2^127 := by rw [← hqex]; exact (i128_bounds q).2
      refine ⟨fun _ => ⟨q, hq, hqex, by omega,
          fun _ => by simpa [hpm] using hqf, fun hc => by contradiction⟩,
        fun hge => by exfalso; omega⟩
    | Ceil =>
      simp only [scaleExact]
      obtain ⟨q, hq, hqv, hqc⟩ := div_ceil_i128_nonneg_pos prod den hpnn hd
      have hqex : q.val = (amount.val * num.val + den.val - 1) / den.val := by rw [hqv, hpm]
      have hqlt : (amount.val * num.val + den.val - 1) / den.val < 2^127 := by
        rw [← hqex]; exact (i128_bounds q).2
      refine ⟨fun _ => ⟨q, hq, hqex, by omega,
          fun hc => by contradiction, fun _ => by simpa [hpm] using hqc⟩,
        fun hge => by exfalso; omega⟩
  | none =>
    have hMIN : aeneas_entrypoints_shim.I256.MIN = -2^255 := rfl
    have hMAX : aeneas_entrypoints_shim.I256.MAX = 2^255 - 1 := rfl
    have hi256_prod : aeneas_entrypoints_shim.I256.mul amount.val num.val = ok (amount.val * num.val) := by
      simp [aeneas_entrypoints_shim.I256.mul, aeneas_entrypoints_shim.I256.checked, hMIN, hMAX]
      omega
    have hnonneg : common.math.fp_core.quotient_is_nonnegative amount num den = ok true := by
      unfold common.math.fp_core.quotient_is_nonnegative common.math.fp_core.quotient_is_negative
      by_cases ha0 : amount = 0#i128
      · simp [ha0]
      · by_cases hn0 : num = 0#i128
        · simp [ha0, hn0]
        · have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          have h2 : ¬ (num < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          have h3 : ¬ (den < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
          simp [ha0, hn0, h1, h2, h3]
    have hdiv_le : (amount.val * num.val) / den.val ≤ amount.val * num.val := by
      have hsum := Int.mul_ediv_add_emod (amount.val * num.val) den.val
      have hm0 := Int.emod_nonneg (amount.val * num.val) (by omega : den.val ≠ 0)
      nlinarith
    have hdiv256 : aeneas_entrypoints_shim.I256.div (amount.val * num.val) den.val =
        ok ((amount.val * num.val) / den.val) := by
      have hdnz' : den.val ≠ 0 := by omega
      simp only [aeneas_entrypoints_shim.I256.div, hdnz', ↓reduceIte,
        aeneas_entrypoints_shim.I256.checked, hMIN, hMAX, Int.tdiv_eq_ediv_of_nonneg hprod_nn]
      split_ifs with h
      · rfl
      · exfalso; apply h; omega
    simp only [common.math.fp_core.to_i256_operands, aeneas_entrypoints_shim.I256.from_i128,
      bind_ok, hnonneg]
    cases rnd with
    | Floor =>
      simp only [scaleExact]
      have hfl256 : common.math.fp_core.div_floor_i256 env (amount.val * num.val) den.val true =
          ok ((amount.val * num.val) / den.val) := by
        simp [common.math.fp_core.div_floor_i256, hdiv256]
      have heval : (do
          let product ← aeneas_entrypoints_shim.I256.mul amount.val num.val
          let i ← common.math.fp_core.div_floor_i256 env product den.val true
          aeneas_entrypoints_shim.I256.to_i128 i) =
            ok (IScalar.tryMkOpt .I128 ((amount.val * num.val) / den.val)) := by
        simp [hi256_prod, hfl256, aeneas_entrypoints_shim.I256.to_i128]
      constructor
      · intro hlt
        obtain ⟨r, hr, hrv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds (by omega) hlt
        refine ⟨r, ?_, hrv, by omega, fun _ => by rw [hrv]; exact hfloor_isFloor,
          fun hc => by contradiction⟩
        change (do
          let product ← aeneas_entrypoints_shim.I256.mul amount.val num.val
          let i ← common.math.fp_core.div_floor_i256 env product den.val true
          aeneas_entrypoints_shim.I256.to_i128 i) = ok (some r)
        rw [heval, hr]
      · intro hge
        change (do
          let product ← aeneas_entrypoints_shim.I256.mul amount.val num.val
          let i ← common.math.fp_core.div_floor_i256 env product den.val true
          aeneas_entrypoints_shim.I256.to_i128 i) = ok none
        rw [heval]
        have hspec := IScalar.tryMkOpt_eq .I128 ((amount.val * num.val) / den.val)
        cases hopt : IScalar.tryMkOpt .I128 ((amount.val * num.val) / den.val) with
        | none => rfl
        | some z =>
          rw [hopt] at hspec
          have hzb := i128_bounds z
          exfalso; omega
    | Ceil =>
      simp only [scaleExact]
      have hrem256 : aeneas_entrypoints_shim.I256.rem_euclid (amount.val * num.val) den.val =
          ok ((amount.val * num.val) % den.val) := by
        have hdnz' : den.val ≠ 0 := by omega
        simp [aeneas_entrypoints_shim.I256.rem_euclid, hdnz', show ¬ den.val = -1 by omega]
        rfl
      have hceil_unfold :
          common.math.fp_core.div_ceil_i256 env (amount.val * num.val) den.val true =
            ok ((amount.val * num.val + den.val - 1) / den.val) := by
        unfold common.math.fp_core.div_ceil_i256
        simp only [aeneas_entrypoints_shim.I256.from_i128, bind_ok, hdiv256, hrem256,
          core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
          aeneas_entrypoints_shim.I256.Insts.CoreCmpPartialEqI256.eq]
        by_cases hmod : (amount.val * num.val) % den.val = 0
        · have hdiv_exact : amount.val * num.val = den.val * ((amount.val * num.val) / den.val) := by
            have := Int.mul_ediv_add_emod (amount.val * num.val) den.val; omega
          have hnum : amount.val * num.val + den.val - 1 =
              den.val * ((amount.val * num.val) / den.val) + (den.val - 1) := by omega
          have hmul_div : (den.val * ((amount.val * num.val) / den.val) + (den.val - 1)) / den.val =
              (amount.val * num.val) / den.val + (den.val - 1) / den.val :=
            Int.mul_add_ediv_left _ _ (by omega)
          have hrem_z : (den.val - 1) / den.val = 0 := Int.ediv_eq_zero_of_lt (by omega) (by omega)
          have hceil_id : (amount.val * num.val) / den.val =
              (amount.val * num.val + den.val - 1) / den.val := by
            rw [hnum, hmul_div, hrem_z]; omega
          simp [hmod, hceil_id]
        · have hadd1 : aeneas_entrypoints_shim.I256.add ((amount.val * num.val) / den.val) 1 =
              ok ((amount.val * num.val) / den.val + 1) := by
            simp only [aeneas_entrypoints_shim.I256.add, aeneas_entrypoints_shim.I256.checked,
              hMIN, hMAX]
            split_ifs with h
            · rfl
            · exfalso; apply h; omega
          have h1 := Int.mul_ediv_add_emod (amount.val * num.val) den.val
          have hm1 := Int.emod_nonneg (amount.val * num.val) (by omega : den.val ≠ 0)
          have hm2 := Int.emod_lt_of_pos (amount.val * num.val) hd
          have hnum_eq : amount.val * num.val + den.val - 1 =
              den.val * ((amount.val * num.val) / den.val + 1) +
              ((amount.val * num.val) % den.val - 1) := by
            rw [mul_add, mul_one]; omega
          have hmul_div : (den.val * ((amount.val * num.val) / den.val + 1) +
              ((amount.val * num.val) % den.val - 1)) / den.val =
              ((amount.val * num.val) / den.val + 1) +
              ((amount.val * num.val) % den.val - 1) / den.val :=
            Int.mul_add_ediv_left _ _ (by omega)
          have hrem_z : ((amount.val * num.val) % den.val - 1) / den.val = 0 :=
            Int.ediv_eq_zero_of_lt (by omega) (by omega)
          have hceil_id : (amount.val * num.val) / den.val + 1 =
              (amount.val * num.val + den.val - 1) / den.val := by
            rw [hnum_eq, hmul_div, hrem_z]; omega
          simp [hmod, hadd1, hceil_id]
      have heval : (do
          let product ← aeneas_entrypoints_shim.I256.mul amount.val num.val
          let i ← common.math.fp_core.div_ceil_i256 env product den.val true
          aeneas_entrypoints_shim.I256.to_i128 i) =
            ok (IScalar.tryMkOpt .I128 ((amount.val * num.val + den.val - 1) / den.val)) := by
        simp [hi256_prod, hceil_unfold, aeneas_entrypoints_shim.I256.to_i128]
      constructor
      · intro hlt
        obtain ⟨r, hr, hrv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds (by omega) hlt
        refine ⟨r, ?_, hrv, by omega, fun hc => by contradiction,
          fun _ => by rw [hrv]; exact hceil_isCeil⟩
        change (do
          let product ← aeneas_entrypoints_shim.I256.mul amount.val num.val
          let i ← common.math.fp_core.div_ceil_i256 env product den.val true
          aeneas_entrypoints_shim.I256.to_i128 i) = ok (some r)
        rw [heval, hr]
      · intro hge
        change (do
          let product ← aeneas_entrypoints_shim.I256.mul amount.val num.val
          let i ← common.math.fp_core.div_ceil_i256 env product den.val true
          aeneas_entrypoints_shim.I256.to_i128 i) = ok none
        rw [heval]
        have hspec := IScalar.tryMkOpt_eq .I128 ((amount.val * num.val + den.val - 1) / den.val)
        cases hopt : IScalar.tryMkOpt .I128 ((amount.val * num.val + den.val - 1) / den.val) with
        | none => rfl
        | some z =>
          rw [hopt] at hspec
          have hzb := i128_bounds z
          exfalso; omega

/-- **Exact `scale_amount` Floor Semantics**:
Whenever `scale_amount env amount num den .Floor = ok r`:
- operands satisfy `0 ≤ amount`, `0 ≤ num`, `0 < den`,
- `0 ≤ r` and `IsFloor (amount * num) den r`, i.e., `r = (amount * num) / den`. -/
theorem scale_amount_floor_spec (env : aeneas_entrypoints_shim.Env)
    (amount num den r : Std.I128)
    (h : swap_agg_aeneas.math.scale_amount env amount num den .Floor = ok r) :
    0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val ∧ 0 ≤ r.val ∧
    IsFloor (amount.val * num.val) den.val r.val ∧
    r.val = (amount.val * num.val) / den.val := by
  have ⟨ha, hn, hd⟩ := scale_amount_ok_implies_valid_operands env amount num den r .Floor h
  unfold swap_agg_aeneas.math.scale_amount at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨o, ho, hunwrap⟩ := bind_eq_ok h
  have hOpt : o = some r := unwrap_or_else_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      swap_agg_aeneas.math.scale_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc)
    hunwrap
  subst hOpt
  have hs := checked_scale_nonneg_pos_spec env amount num den ha hn hd .Floor
  simp only [scaleExact] at hs
  by_cases hfit : (amount.val * num.val) / den.val < 2^127
  · obtain ⟨r', hr', hrv, hnn, hfl, _⟩ := hs.1 hfit
    rw [hr'] at ho
    simp only [ok.injEq, Option.some.injEq] at ho
    subst ho
    exact ⟨ha, hn, hd, hnn, hfl trivial, hrv⟩
  · have hnone := hs.2 (by omega)
    rw [hnone] at ho
    simp at ho

/-- **Exact `scale_amount` Ceil Semantics**:
Whenever `scale_amount env amount num den .Ceil = ok r`:
- operands satisfy `0 ≤ amount`, `0 ≤ num`, `0 < den`,
- `0 ≤ r` and `IsCeil (amount * num) den r`, i.e., `r = (amount * num + den - 1) / den`. -/
theorem scale_amount_ceil_spec (env : aeneas_entrypoints_shim.Env)
    (amount num den r : Std.I128)
    (h : swap_agg_aeneas.math.scale_amount env amount num den .Ceil = ok r) :
    0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val ∧ 0 ≤ r.val ∧
    IsCeil (amount.val * num.val) den.val r.val ∧
    r.val = (amount.val * num.val + den.val - 1) / den.val := by
  have ⟨ha, hn, hd⟩ := scale_amount_ok_implies_valid_operands env amount num den r .Ceil h
  unfold swap_agg_aeneas.math.scale_amount at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨o, ho, hunwrap⟩ := bind_eq_ok h
  have hOpt : o = some r := unwrap_or_else_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      swap_agg_aeneas.math.scale_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc)
    hunwrap
  subst hOpt
  have hs := checked_scale_nonneg_pos_spec env amount num den ha hn hd .Ceil
  simp only [scaleExact] at hs
  by_cases hfit : (amount.val * num.val + den.val - 1) / den.val < 2^127
  · obtain ⟨r', hr', hrv, hnn, _, hcl⟩ := hs.1 hfit
    rw [hr'] at ho
    simp only [ok.injEq, Option.some.injEq] at ho
    subst ho
    exact ⟨ha, hn, hd, hnn, hcl trivial, hrv⟩
  · have hnone := hs.2 (by omega)
    rw [hnone] at ho
    simp at ho

/-- `scale_amount` Floor is always at most `scale_amount` Ceil, and differs by at most 1. -/
theorem scale_amount_floor_le_ceil (env : aeneas_entrypoints_shim.Env)
    (amount num den rf rc : Std.I128)
    (hf : swap_agg_aeneas.math.scale_amount env amount num den .Floor = ok rf)
    (hc : swap_agg_aeneas.math.scale_amount env amount num den .Ceil = ok rc) :
    rf.val ≤ rc.val ∧ rc.val ≤ rf.val + 1 := by
  have ⟨_, _, hd, _, hfl, _⟩ := scale_amount_floor_spec env amount num den rf hf
  have ⟨_, _, _, _, hcl, _⟩ := scale_amount_ceil_spec env amount num den rc hc
  have hle : rf.val ≤ rc.val := IsFloor.le_IsCeil hd hfl hcl
  unfold IsFloor at hfl; unfold IsCeil at hcl
  rw [ite_eq_left hd] at hfl hcl
  have : rc.val ≤ rf.val + 1 := by
    by_contra hgt
    have : (rf.val + 2) * den.val ≤ rc.val * den.val :=
      mul_le_mul_of_nonneg_right (by omega) (by omega)
    nlinarith
  exact ⟨hle, this⟩

/-- `scale_amount` returns `ok 0` whenever `amount = 0` or `numerator = 0` (with valid signs). -/
theorem scale_amount_zero_operand (env : aeneas_entrypoints_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : 0 < den.val)
    (hz : amount.val = 0 ∨ num.val = 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = ok 0#i128 := by
  have hprod0 : amount.val * num.val = 0 := by rcases hz with h | h <;> simp [h]
  have hs := checked_scale_nonneg_pos_spec env amount num den ha hn hd rnd
  have hex0 : scaleExact rnd amount.val num.val den.val = 0 := by
    cases rnd <;> simp [scaleExact, hprod0]
    · exact Int.ediv_eq_zero_of_lt (by omega) (by omega)
  obtain ⟨r, hr, hrv, _⟩ := hs.1 (by omega)
  have hr0 : r = 0#i128 := IScalar.eq_of_val_eq (by rw [hrv, hex0]; decide)
  subst hr0
  unfold swap_agg_aeneas.math.scale_amount
  have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h2 : ¬ (num < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h3 : ¬ (den ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
  simp [massert, h1, h2, h3, hr, core.option.Option.unwrap_or_else]

/-- Universal negative/zero/`i128::MIN` rejection for `scale_amount`:
any negative `amount`, negative `numerator`, or non-positive `denominator`
(including `0` and `i128::MIN`) fails closed with `.assertionFailure`. -/
theorem scale_amount_rejects_invalid_or_i128_min (env : aeneas_entrypoints_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (hbad : amount.val < 0 ∨ num.val < 0 ∨ den.val ≤ 0) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .assertionFailure := by
  by_cases ha : amount.val < 0
  · exact scale_amount_rejects_neg_amount env amount num den rnd ha
  · by_cases hn : num.val < 0
    · exact scale_amount_rejects_neg_numerator env amount num den rnd (by omega) hn
    · exact scale_amount_rejects_nonpos_denominator env amount num den rnd (by omega) (by omega)
        (by omega)

/-- `scale_amount` fails closed with `.panic` whenever the exact rounded result
overflows `i128::MAX`. -/
theorem scale_amount_overflow_fails (env : aeneas_entrypoints_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding)
    (ha : 0 ≤ amount.val) (hn : 0 ≤ num.val) (hd : 0 < den.val)
    (hover : 2^127 ≤ match rnd with
      | .Floor => (amount.val * num.val) / den.val
      | .Ceil => (amount.val * num.val + den.val - 1) / den.val) :
    swap_agg_aeneas.math.scale_amount env amount num den rnd = fail .panic := by
  have hs := checked_scale_nonneg_pos_spec env amount num den ha hn hd rnd
  have hover' : 2^127 ≤ scaleExact rnd amount.val num.val den.val := by
    cases rnd <;> exact hover
  have hnone := hs.2 hover'
  unfold swap_agg_aeneas.math.scale_amount
  have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h2 : ¬ (num < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have h3 : ¬ (den ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
  simp [massert, h1, h2, h3, hnone, core.option.Option.unwrap_or_else,
    swap_agg_aeneas.math.scale_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-- Exact iff characterization of `scale_amount` success:
succeeds iff `0 ≤ amount`, `0 ≤ num`, `0 < den`, and the exact rounded quotient fits `< 2^127`. -/
theorem scale_amount_ok_iff (env : aeneas_entrypoints_shim.Env)
    (amount num den : Std.I128) (rnd : common.math.RatioRounding) :
    (∃ r, swap_agg_aeneas.math.scale_amount env amount num den rnd = ok r) ↔
      (0 ≤ amount.val ∧ 0 ≤ num.val ∧ 0 < den.val ∧
        (match rnd with
         | .Floor => (amount.val * num.val) / den.val
         | .Ceil => (amount.val * num.val + den.val - 1) / den.val) < 2^127) := by
  constructor
  · rintro ⟨r, hr⟩
    cases rnd with
    | Floor =>
      have ⟨ha, hn, hd, _, _, hrv⟩ := scale_amount_floor_spec env amount num den r hr
      exact ⟨ha, hn, hd, by rw [← hrv]; exact (i128_bounds r).2⟩
    | Ceil =>
      have ⟨ha, hn, hd, _, _, hrv⟩ := scale_amount_ceil_spec env amount num den r hr
      exact ⟨ha, hn, hd, by rw [← hrv]; exact (i128_bounds r).2⟩
  · rintro ⟨ha, hn, hd, hfit⟩
    have hfit' : scaleExact rnd amount.val num.val den.val < 2^127 := by
      cases rnd <;> exact hfit
    obtain ⟨r, hr, _⟩ := (checked_scale_nonneg_pos_spec env amount num den ha hn hd rnd).1 hfit'
    refine ⟨r, ?_⟩
    unfold swap_agg_aeneas.math.scale_amount
    have h1 : ¬ (amount < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
    have h2 : ¬ (num < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
    have h3 : ¬ (den ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
    simp [massert, h1, h2, h3, hr, core.option.Option.unwrap_or_else]

/-! ## 2. Storage Reserve Accounting & Monotonicity (`storage.rs`) -/

/-- Pure `DataKey → Option Std.I128` snapshot of `swap-aggregator` persistent storage. -/
structure FeeStorageState where
  get : swap_agg_aeneas.types.DataKey → Option Std.I128

namespace FeeStorageState

def empty : FeeStorageState := ⟨fun _ => none⟩

open Classical in
noncomputable def set (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) (v : Std.I128) :
    FeeStorageState :=
  ⟨fun k' => if k' = k then some v else s.get k'⟩

open Classical in
noncomputable def remove (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) :
    FeeStorageState :=
  ⟨fun k' => if k' = k then none else s.get k'⟩

def readVal (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) : Int :=
  match s.get k with
  | some v => v.val
  | none => 0

def readI128 (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) : Std.I128 :=
  (s.get k).getD 0#i128

theorem readI128_val (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) :
    (s.readI128 k).val = s.readVal k := by
  unfold readI128 readVal
  cases s.get k <;> simp

def adminFee (s : FeeStorageState) (tok : aeneas_entrypoints_shim.Address) : Int :=
  s.readVal (.AdminFee tok)

def referralFee (s : FeeStorageState) (id : Std.U64) (tok : aeneas_entrypoints_shim.Address) :
    Int :=
  s.readVal (.ReferralFee id tok)

def reservedTotal (s : FeeStorageState) (tok : aeneas_entrypoints_shim.Address) : Int :=
  s.readVal (.ReservedTotal tok)

noncomputable def totalReferralFee (s : FeeStorageState)
    (tok : aeneas_entrypoints_shim.Address) : Int :=
  ∑ᶠ id : Std.U64, s.referralFee id tok

theorem readVal_set_same (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) (v : Std.I128) :
    (s.set k v).readVal k = v.val := by
  simp [set, readVal]

theorem readVal_set_other (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (v : Std.I128) (hne : k' ≠ k) :
    (s.set k v).readVal k' = s.readVal k' := by
  simp [set, readVal, hne]

theorem readVal_remove_same (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) :
    (s.remove k).readVal k = 0 := by
  simp [remove, readVal]

theorem readVal_remove_other (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (hne : k' ≠ k) :
    (s.remove k).readVal k' = s.readVal k' := by
  simp [remove, readVal, hne]

theorem get_set_other (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (v : Std.I128) (hne : k' ≠ k) :
    (s.set k v).get k' = s.get k' := by
  simp [set, hne]

theorem get_remove_other (s : FeeStorageState) (k k' : swap_agg_aeneas.types.DataKey)
    (hne : k' ≠ k) :
    (s.remove k).get k' = s.get k' := by
  simp [remove, hne]

end FeeStorageState

/-- **Reserve-Accounting Invariant (`ReservedTotal(tok) = AdminFee(tok) + Σ_id ReferralFee(id, tok)`)**:
Also tracks finite referral-bucket support and non-negativity (`≥ 0`) of every fee bucket
and reserved total. -/
structure ReserveAccountingInv (s : FeeStorageState) : Prop where
  finiteSupport : ∀ tok, (Function.support (fun id => s.referralFee id tok)).Finite
  reservedNonneg : ∀ tok, 0 ≤ s.reservedTotal tok
  adminNonneg : ∀ tok, 0 ≤ s.adminFee tok
  referralNonneg : ∀ id tok, 0 ≤ s.referralFee id tok
  reserveEq : ∀ tok, s.reservedTotal tok = s.adminFee tok + s.totalReferralFee tok

theorem empty_satisfies_ReserveAccountingInv : ReserveAccountingInv FeeStorageState.empty where
  finiteSupport _ := by simp [FeeStorageState.empty, FeeStorageState.referralFee,
    FeeStorageState.readVal]
  reservedNonneg _ := by simp [FeeStorageState.empty, FeeStorageState.reservedTotal,
    FeeStorageState.readVal]
  adminNonneg _ := by simp [FeeStorageState.empty, FeeStorageState.adminFee,
    FeeStorageState.readVal]
  referralNonneg _ _ := by simp [FeeStorageState.empty, FeeStorageState.referralFee,
    FeeStorageState.readVal]
  reserveEq _ := by
    simp [FeeStorageState.empty, FeeStorageState.reservedTotal, FeeStorageState.adminFee,
      FeeStorageState.totalReferralFee, FeeStorageState.referralFee, FeeStorageState.readVal]

private theorem finsum_update_add {α : Type _} [DecidableEq α] (f : α → Int)
    (hfin : (Function.support f).Finite) (k : α) (newVal : Int) :
    (Function.support (Function.update f k newVal)).Finite ∧
    (∑ᶠ x : α, Function.update f k newVal x) = (∑ᶠ x : α, f x) - f k + newVal := by
  have hsub : Function.support (Function.update f k newVal) ⊆ insert k (Function.support f) := by
    intro x hx
    simp only [Function.mem_support, Function.update, ne_eq] at hx
    by_cases hxk : x = k
    · subst hxk; simp
    · simp only [hxk, ↓reduceDIte] at hx
      exact Set.mem_insert_of_mem k (by simpa [Function.mem_support] using hx)
  have hfin' : (Function.support (Function.update f k newVal)).Finite :=
    (hfin.insert k).subset hsub
  refine ⟨hfin', ?_⟩
  let S : Finset α := insert k hfin.toFinset
  have hS1 : Function.support f ⊆ (S : Set α) := by
    intro x hx; simp [S, hx]
  have hS2 : Function.support (Function.update f k newVal) ⊆ (S : Set α) := by
    intro x hx
    rcases hsub hx with rfl | hx'
    · simp [S]
    · simp [S, hx']
  rw [finsum_eq_sum_of_support_subset f hS1,
    finsum_eq_sum_of_support_subset (Function.update f k newVal) hS2]
  have hkS : k ∈ S := Finset.mem_insert_self k _
  rw [← Finset.add_sum_erase S f hkS, ← Finset.add_sum_erase S (Function.update f k newVal) hkS]
  have her : (∑ x ∈ S.erase k, Function.update f k newVal x) = ∑ x ∈ S.erase k, f x := by
    refine Finset.sum_congr rfl fun x hx => ?_
    have hne : x ≠ k := (Finset.mem_erase.mp hx).1
    simp [Function.update, hne]
  rw [her, Function.update_self]
  omega

private theorem single_le_finsum_of_nonneg {α : Type _} [DecidableEq α] (f : α → Int)
    (hfin : (Function.support f).Finite) (hnn : ∀ x, 0 ≤ f x) (k : α) :
    f k ≤ ∑ᶠ x : α, f x := by
  let S : Finset α := insert k hfin.toFinset
  have hS : Function.support f ⊆ (S : Set α) := fun x hx => by simp [S, hx]
  rw [finsum_eq_sum_of_support_subset f hS]
  exact Finset.single_le_sum (fun x _ => hnn x) (Finset.mem_insert_self k _)

/-- Predicate connecting the opaque Aeneas `hostPersistentGet` oracle to a concrete
`FeeStorageState`. -/
def HostMatchesFeeStorage (s : FeeStorageState) : Prop :=
  ∀ k, hostPersistentGet Std.I128 k = ok (s.get k)

private theorem unwrap_or_get_eq (s : FeeStorageState) (k : swap_agg_aeneas.types.DataKey) :
    core.option.Option.unwrap_or (s.get k) 0#i128 = s.readI128 k := by
  unfold FeeStorageState.readI128
  cases s.get k <;> rfl

private theorem extend_persistent_ok (env : aeneas_entrypoints_shim.Env)
    (key : swap_agg_aeneas.types.DataKey) :
    swap_agg_aeneas.storage.extend_persistent env key = ok () := by
  unfold swap_agg_aeneas.storage.extend_persistent
  have h1 : common.constants.shared.TTL_THRESHOLD_SHARED = ok 518400#u32 := by
    unfold common.constants.shared.TTL_THRESHOLD_SHARED
      common.constants.shared.TTL_THRESHOLD_SAFETY_DAYS common.constants.shared.ONE_DAY_LEDGERS
    exact u32_mul_ok _ _ _ (by decide)
  have h2 : common.constants.shared.TTL_BUMP_SHARED = ok 3110400#u32 := by
    unfold common.constants.shared.TTL_BUMP_SHARED common.constants.shared.TTL_BUMP_SHARED_DAYS
      common.constants.shared.ONE_DAY_LEDGERS
    exact u32_mul_ok _ _ _ (by decide)
  simp [aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.persistent,
    aeneas_entrypoints_shim.Persistent.extend_ttl, h1, h2]

/-- Pure projection of `storage::bucket_token`. -/
def bucketTokenPure (key : swap_agg_aeneas.types.DataKey) :
    Result aeneas_entrypoints_shim.Address :=
  match key with
  | .AdminFee tok => ok tok
  | .ReferralFee _ tok => ok tok
  | _ => fail .panic

theorem bucket_token_eq_pure (env : aeneas_entrypoints_shim.Env)
    (key : swap_agg_aeneas.types.DataKey) :
    swap_agg_aeneas.storage.bucket_token env key = bucketTokenPure key := by
  cases key <;>
    simp [swap_agg_aeneas.storage.bucket_token, bucketTokenPure,
      aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone]

/-- Stateful transition model of `storage::credit_bucket`. -/
noncomputable def creditBucketStep (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey)
    (amount : Std.I128) : Result FeeStorageState := do
  let cur := s.readI128 key
  let next ← swap_agg_aeneas.math.checked_add () cur amount
  ok (s.set key next)

/-- Stateful transition model of `storage::reserve`. -/
noncomputable def reserveStep (s : FeeStorageState) (tok : aeneas_entrypoints_shim.Address)
    (amount : Std.I128) : Result FeeStorageState := do
  massert (¬ (amount < 0#i128))
  if amount = 0#i128 then ok s
  else
    let cur := s.readI128 (.ReservedTotal tok)
    let next ← swap_agg_aeneas.math.checked_add () cur amount
    ok (s.set (.ReservedTotal tok) next)

/-- Stateful transition model of `storage::accumulate_swap_fees`. -/
noncomputable def accumulateSwapFeesStep (s : FeeStorageState)
    (tok : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (static_amount referral_amount : Std.I128) : Result FeeStorageState := do
  let p1 ←
    if static_amount > 0#i128 then
      let s' ← creditBucketStep s (.AdminFee tok) static_amount
      let r ← swap_agg_aeneas.math.checked_add () 0#i128 static_amount
      ok (s', r)
    else ok (s, 0#i128)
  let p2 ←
    if referral_amount > 0#i128 then
      let s' ← creditBucketStep p1.1 (.ReferralFee referral_id tok) referral_amount
      let r ← swap_agg_aeneas.math.checked_add () p1.2 referral_amount
      ok (s', r)
    else ok p1
  reserveStep p2.1 tok p2.2

/-- Stateful transition model of `storage::release`. -/
noncomputable def releaseStep (s : FeeStorageState) (tok : aeneas_entrypoints_shim.Address)
    (amount : Std.I128) : Result FeeStorageState := do
  let cur := s.readI128 (.ReservedTotal tok)
  massert (¬ (cur < amount))
  let next ← cur - amount
  if next = 0#i128 then ok (s.remove (.ReservedTotal tok))
  else ok (s.set (.ReservedTotal tok) next)

/-- Stateful transition model of `storage::take_fee_bucket`. -/
noncomputable def takeFeeBucketStep (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey) :
    Result (Std.I128 × FeeStorageState) := do
  let amount := s.readI128 key
  if amount > 0#i128 then
    let s1 := s.remove key
    let tok ← bucketTokenPure key
    let s2 ← releaseStep s1 tok amount
    ok (amount, s2)
  else ok (amount, s)

/-- Paired `storage::accumulate_fee` (`credit_bucket` + `reserve`). -/
noncomputable def accumulateFeeStep (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey)
    (amount : Std.I128) : Result FeeStorageState := do
  let tok ← bucketTokenPure key
  let s1 ← creditBucketStep s key amount
  reserveStep s1 tok amount

private def eraseResult {α : Type _} (r : Result α) : Result Unit :=
  do let _ ← r; ok ()

private def mapFst {α β : Type _} (r : Result (α × β)) : Result α :=
  do let p ← r; ok p.1

/-! ### Exact Correspondence Between Aeneas `swap_agg_aeneas.storage.*` and `FeeStorageState` -/

theorem credit_bucket_corresponds_of_key (s : FeeStorageState)
    (key : swap_agg_aeneas.types.DataKey) (amount : Std.I128)
    (hk : hostPersistentGet Std.I128 key = ok (s.get key)) :
    swap_agg_aeneas.storage.credit_bucket () key amount =
      eraseResult (creditBucketStep s key amount) := by
  unfold swap_agg_aeneas.storage.credit_bucket creditBucketStep eraseResult
  simp only [aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.persistent,
    aeneas_entrypoints_shim.Persistent.get, hk, bind_ok, unwrap_or_get_eq, lift,
    aeneas_entrypoints_shim.Persistent.set, extend_persistent_ok]
  rcases checked_add_cases () (s.readI128 key) amount with ⟨r, hr⟩ | hf
  · simp [hr]
  · simp [hf]

theorem reserve_corresponds_of_key (s : FeeStorageState)
    (tok : aeneas_entrypoints_shim.Address) (amount : Std.I128)
    (hk : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
      ok (s.get (.ReservedTotal tok))) :
    swap_agg_aeneas.storage.reserve () tok amount =
      eraseResult (reserveStep s tok amount) := by
  unfold swap_agg_aeneas.storage.reserve reserveStep eraseResult
  by_cases hneg : amount < 0#i128
  · simp [massert, hneg]
  · simp only [massert, hneg, not_false_eq_true, ↓reduceIte, bind_ok]
    by_cases hz : amount = 0#i128
    · simp [hz]
    · simp only [hz, ↓reduceIte, aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
        aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.persistent,
        aeneas_entrypoints_shim.Persistent.get, hk, bind_ok, unwrap_or_get_eq, lift,
        aeneas_entrypoints_shim.Persistent.set, extend_persistent_ok]
      rcases checked_add_cases () (s.readI128 (.ReservedTotal tok)) amount with ⟨r, hr⟩ | hf
      · simp [hr]
      · simp [hf]

theorem release_corresponds_of_key (s : FeeStorageState)
    (tok : aeneas_entrypoints_shim.Address) (amount : Std.I128)
    (hk : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
      ok (s.get (.ReservedTotal tok))) :
    swap_agg_aeneas.storage.release () tok amount =
      eraseResult (releaseStep s tok amount) := by
  unfold swap_agg_aeneas.storage.release releaseStep eraseResult
  simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
    aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.persistent,
    aeneas_entrypoints_shim.Persistent.get, hk, bind_ok, unwrap_or_get_eq, lift]
  by_cases hlt : s.readI128 (.ReservedTotal tok) < amount
  · simp [massert, hlt]
  · simp only [massert, hlt, not_false_eq_true, ↓reduceIte, bind_ok]
    rcases i128_sub_cases (s.readI128 (.ReservedTotal tok)) amount with ⟨next, hsub⟩ | hfail
    · by_cases hnz : next = 0#i128 <;>
        simp [hsub, hnz, aeneas_entrypoints_shim.Persistent.remove,
          aeneas_entrypoints_shim.Persistent.set, extend_persistent_ok]
    · simp [hfail]

theorem accumulate_swap_fees_corresponds (s : FeeStorageState) (hmatch : HostMatchesFeeStorage s)
    (tok : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (static_amount referral_amount : Std.I128) :
    swap_agg_aeneas.storage.accumulate_swap_fees () tok referral_id static_amount referral_amount =
      eraseResult (accumulateSwapFeesStep s tok referral_id static_amount referral_amount) := by
  have hc1 := credit_bucket_corresponds_of_key s (.AdminFee tok) static_amount
    (hmatch (.AdminFee tok))
  unfold swap_agg_aeneas.storage.accumulate_swap_fees accumulateSwapFeesStep eraseResult
  simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok]
  have hneAR : swap_agg_aeneas.types.DataKey.ReferralFee referral_id tok ≠
      swap_agg_aeneas.types.DataKey.AdminFee tok := by intro h; cases h
  have hneAT : swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠
      swap_agg_aeneas.types.DataKey.AdminFee tok := by intro h; cases h
  have hneRT : swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠
      swap_agg_aeneas.types.DataKey.ReferralFee referral_id tok := by intro h; cases h
  by_cases hs : static_amount > 0#i128
  · simp only [hs, ↓reduceIte]
    rw [hc1]
    unfold eraseResult creditBucketStep
    rcases checked_add_cases () (s.readI128 (.AdminFee tok)) static_amount with
      ⟨v1, hca1⟩ | hca1f
    · simp only [hca1, bind_ok]
      rcases checked_add_cases () 0#i128 static_amount with ⟨r1, hra1⟩ | hra1f
      · simp only [hra1, bind_ok]
        have hkRef1 : hostPersistentGet Std.I128
              (swap_agg_aeneas.types.DataKey.ReferralFee referral_id tok) =
            ok ((s.set (.AdminFee tok) v1).get (.ReferralFee referral_id tok)) := by
          rw [FeeStorageState.get_set_other _ _ _ _ hneAR, hmatch]
        have hc2 := credit_bucket_corresponds_of_key (s.set (.AdminFee tok) v1)
          (.ReferralFee referral_id tok) referral_amount hkRef1
        by_cases hr : referral_amount > 0#i128
        · simp only [hr, ↓reduceIte]
          rw [hc2]
          unfold eraseResult creditBucketStep
          rcases checked_add_cases ()
              ((s.set (.AdminFee tok) v1).readI128 (.ReferralFee referral_id tok)) referral_amount with
            ⟨v2, hca2⟩ | hca2f
          · simp only [hca2, bind_ok]
            rcases checked_add_cases () r1 referral_amount with ⟨r2, hra2⟩ | hra2f
            · simp only [hra2, bind_ok]
              have hkRes2 : hostPersistentGet Std.I128
                    (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
                  ok (((s.set (.AdminFee tok) v1).set (.ReferralFee referral_id tok) v2).get
                    (.ReservedTotal tok)) := by
                rw [FeeStorageState.get_set_other _ _ _ _ hneRT,
                  FeeStorageState.get_set_other _ _ _ _ hneAT, hmatch]
              exact reserve_corresponds_of_key _ tok r2 hkRes2
            · simp [hra2f]
          · simp [hca2f]
        · simp only [hr, ↓reduceIte, bind_ok]
          have hkRes1 : hostPersistentGet Std.I128
                (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
              ok ((s.set (.AdminFee tok) v1).get (.ReservedTotal tok)) := by
            rw [FeeStorageState.get_set_other _ _ _ _ hneAT, hmatch]
          exact reserve_corresponds_of_key _ tok r1 hkRes1
      · simp [hra1f]
    · simp [hca1f]
  · simp only [hs, ↓reduceIte, bind_ok]
    have hc2 := credit_bucket_corresponds_of_key s (.ReferralFee referral_id tok) referral_amount
      (hmatch (.ReferralFee referral_id tok))
    by_cases hr : referral_amount > 0#i128
    · simp only [hr, ↓reduceIte]
      rw [hc2]
      unfold eraseResult creditBucketStep
      rcases checked_add_cases ()
          (s.readI128 (.ReferralFee referral_id tok)) referral_amount with
        ⟨v2, hca2⟩ | hca2f
      · simp only [hca2, bind_ok]
        rcases checked_add_cases () 0#i128 referral_amount with ⟨r2, hra2⟩ | hra2f
        · simp only [hra2, bind_ok]
          have hkRes2 : hostPersistentGet Std.I128
                (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
              ok ((s.set (.ReferralFee referral_id tok) v2).get (.ReservedTotal tok)) := by
            rw [FeeStorageState.get_set_other _ _ _ _ hneRT, hmatch]
          exact reserve_corresponds_of_key _ tok r2 hkRes2
        · simp [hra2f]
      · simp [hca2f]
    · simp only [hr, ↓reduceIte, bind_ok]
      exact reserve_corresponds_of_key s tok 0#i128 (hmatch (.ReservedTotal tok))

theorem take_fee_bucket_corresponds (s : FeeStorageState) (hmatch : HostMatchesFeeStorage s)
    (key : swap_agg_aeneas.types.DataKey) :
    swap_agg_aeneas.storage.take_fee_bucket () key =
      mapFst (takeFeeBucketStep s key) := by
  unfold swap_agg_aeneas.storage.take_fee_bucket takeFeeBucketStep mapFst
  simp only [aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.persistent,
    aeneas_entrypoints_shim.Persistent.get, hmatch key, bind_ok, unwrap_or_get_eq, lift,
    aeneas_entrypoints_shim.Persistent.remove, bucket_token_eq_pure]
  by_cases hpos : s.readI128 key > 0#i128
  · simp only [hpos, ↓reduceIte]
    cases key with
    | StaticFeeBps => simp [bucketTokenPure]
    | ReferralCounter => simp [bucketTokenPure]
    | Referral _ => simp [bucketTokenPure]
    | WhitelistedTokens => simp [bucketTokenPure]
    | ReservedTotal _ => simp [bucketTokenPure]
    | AdminFee tok =>
      have hne : swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠
          swap_agg_aeneas.types.DataKey.AdminFee tok := by intro h; cases h
      have hk : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
          ok ((s.remove (.AdminFee tok)).get (.ReservedTotal tok)) := by
        rw [FeeStorageState.get_remove_other _ _ _ hne, hmatch]
      have hrel := release_corresponds_of_key (s.remove (.AdminFee tok)) tok
        (s.readI128 (.AdminFee tok)) hk
      simp only [bucketTokenPure, bind_ok]
      rw [hrel]
      unfold eraseResult releaseStep
      by_cases hlt : (s.remove (.AdminFee tok)).readI128 (.ReservedTotal tok) <
          s.readI128 (.AdminFee tok)
      · simp [massert, hlt]
      · simp only [massert, hlt, not_false_eq_true, ↓reduceIte, bind_ok]
        rcases i128_sub_cases ((s.remove (.AdminFee tok)).readI128 (.ReservedTotal tok))
            (s.readI128 (.AdminFee tok)) with ⟨next, hsub⟩ | hfail
        · by_cases hnz : next = 0#i128 <;> simp [hsub, hnz]
        · simp [hfail]
    | ReferralFee id tok =>
      have hne : swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠
          swap_agg_aeneas.types.DataKey.ReferralFee id tok := by intro h; cases h
      have hk : hostPersistentGet Std.I128 (swap_agg_aeneas.types.DataKey.ReservedTotal tok) =
          ok ((s.remove (.ReferralFee id tok)).get (.ReservedTotal tok)) := by
        rw [FeeStorageState.get_remove_other _ _ _ hne, hmatch]
      have hrel := release_corresponds_of_key (s.remove (.ReferralFee id tok)) tok
        (s.readI128 (.ReferralFee id tok)) hk
      simp only [bucketTokenPure, bind_ok]
      rw [hrel]
      unfold eraseResult releaseStep
      by_cases hlt : (s.remove (.ReferralFee id tok)).readI128 (.ReservedTotal tok) <
          s.readI128 (.ReferralFee id tok)
      · simp [massert, hlt]
      · simp only [massert, hlt, not_false_eq_true, ↓reduceIte, bind_ok]
        rcases i128_sub_cases ((s.remove (.ReferralFee id tok)).readI128 (.ReservedTotal tok))
            (s.readI128 (.ReferralFee id tok)) with ⟨next, hsub⟩ | hfail
        · by_cases hnz : next = 0#i128 <;> simp [hsub, hnz]
        · simp [hfail]
  · simp [hpos]

/-! ### Direct Aeneas Function Specs (`storage.rs`) & Stateful Invariant Preservation -/

/-- `storage::credit_bucket` reads `cur`, checks `cur + amount` for `i128` overflow
(failing closed with `.panic`), and returns `ok ()` iff the addition fits in `i128`. -/
theorem credit_bucket_ok_iff (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey)
    (amount : Std.I128) (hk : hostPersistentGet Std.I128 key = ok (s.get key)) :
    (swap_agg_aeneas.storage.credit_bucket () key amount = ok ()) ↔
      (-2^127 ≤ s.readVal key + amount.val ∧ s.readVal key + amount.val < 2^127) := by
  rw [credit_bucket_corresponds_of_key s key amount hk]
  unfold creditBucketStep eraseResult
  simp only [← FeeStorageState.readI128_val]
  constructor
  · intro h
    obtain ⟨v, hv, _⟩ := bind_eq_ok h
    obtain ⟨w, hadd, _⟩ := bind_eq_ok hv
    exact (checked_add_ok_iff () (s.readI128 key) amount).mp
      ⟨w, hadd, checked_add_eq_ok () _ _ w hadd⟩
  · intro hrange
    obtain ⟨r, hr, _⟩ := (checked_add_ok_iff () (s.readI128 key) amount).mpr hrange
    simp [hr]

/-- `storage::reserve` rejects negative amounts, leaves storage untouched on `0`,
and on `amt > 0` increases `ReservedTotal(tok)` monotonically (`cur ≤ next`) while
failing closed on `i128` overflow. -/
theorem reserveStep_spec {s s' : FeeStorageState} {tok : aeneas_entrypoints_shim.Address}
    {amt : Std.I128} (h : reserveStep s tok amt = ok s') :
    0 ≤ amt.val ∧
    s'.reservedTotal tok = s.reservedTotal tok + amt.val ∧
    s.reservedTotal tok ≤ s'.reservedTotal tok ∧
    (0 ≤ s.reservedTotal tok → 0 ≤ s'.reservedTotal tok) ∧
    (∀ k, k ≠ .ReservedTotal tok → s'.get k = s.get k) := by
  unfold reserveStep at h
  obtain ⟨_, hnn, h⟩ := bind_eq_ok h
  have hge0 : 0 ≤ amt.val := by
    have h' := massert_eq_ok hnn; rw [IScalar.lt_equiv] at h'; simp at h'; exact h'
  by_cases hz : amt = 0#i128
  · subst hz; simp only [↓reduceIte, ok.injEq] at h; subst h
    exact ⟨by decide, by simp, le_rfl, id, fun _ _ => rfl⟩
  · simp only [hz, ↓reduceIte] at h
    obtain ⟨next, hadd, hret⟩ := bind_eq_ok h
    simp only [ok.injEq] at hret
    subst hret
    have hnv := checked_add_eq_ok () (s.readI128 (.ReservedTotal tok)) amt next hadd
    rw [FeeStorageState.readI128_val] at hnv
    refine ⟨hge0, ?_, ?_, ?_, fun k hk => FeeStorageState.get_set_other s _ k next hk⟩
    · unfold FeeStorageState.reservedTotal
      rw [FeeStorageState.readVal_set_same, hnv]
    · unfold FeeStorageState.reservedTotal
      rw [FeeStorageState.readVal_set_same, hnv]; omega
    · intro hcur
      unfold FeeStorageState.reservedTotal at hcur ⊢
      rw [FeeStorageState.readVal_set_same, hnv]; omega

theorem reserveStep_rejects_negative (s : FeeStorageState) (tok : aeneas_entrypoints_shim.Address)
    (amt : Std.I128) (hneg : amt.val < 0) :
    reserveStep s tok amt = fail .assertionFailure := by
  unfold reserveStep
  have hlt : amt < 0#i128 := by rw [IScalar.lt_equiv]; simpa using hneg
  simp [massert, hlt]

/-- `storage::release` fails closed whenever `ReservedTotal(tok) < amt` (underflow)
or `cur - amt` overflows `i128`; on success it preserves non-negativity (`0 ≤ ReservedTotal'`)
and (for `amt ≥ 0`) decreases `ReservedTotal(tok)` monotonically. -/
theorem releaseStep_spec {s s' : FeeStorageState} {tok : aeneas_entrypoints_shim.Address}
    {amt : Std.I128} (h : releaseStep s tok amt = ok s') :
    amt.val ≤ s.reservedTotal tok ∧
    0 ≤ s.reservedTotal tok - amt.val ∧
    s'.reservedTotal tok = s.reservedTotal tok - amt.val ∧
    0 ≤ s'.reservedTotal tok ∧
    (0 ≤ amt.val → s'.reservedTotal tok ≤ s.reservedTotal tok) ∧
    (∀ k, k ≠ .ReservedTotal tok → s'.get k = s.get k) := by
  unfold releaseStep at h
  obtain ⟨_, hle, h⟩ := bind_eq_ok h
  have hle' : amt.val ≤ s.reservedTotal tok := by
    have ha := massert_eq_ok hle
    rw [IScalar.lt_equiv, FeeStorageState.readI128_val] at ha
    unfold FeeStorageState.reservedTotal
    omega
  obtain ⟨next, hsub, hret⟩ := bind_eq_ok h
  have hnv := i128_sub_eq_ok hsub
  rw [FeeStorageState.readI128_val] at hnv
  unfold FeeStorageState.reservedTotal at hle' ⊢
  by_cases hz : next = 0#i128
  · simp only [hz, ↓reduceIte, ok.injEq] at hret; subst hret
    have hn0 : next.val = 0 := by rw [hz]; rfl
    refine ⟨hle', by omega, ?_, ?_, ?_, fun k hk => FeeStorageState.get_remove_other s _ k hk⟩
    · rw [FeeStorageState.readVal_remove_same]; omega
    · rw [FeeStorageState.readVal_remove_same]
    · intro _; rw [FeeStorageState.readVal_remove_same]; omega
  · simp only [hz, ↓reduceIte, ok.injEq] at hret; subst hret
    refine ⟨hle', by omega, ?_, ?_, ?_, fun k hk => FeeStorageState.get_set_other s _ k next hk⟩
    · rw [FeeStorageState.readVal_set_same]; omega
    · rw [FeeStorageState.readVal_set_same]; omega
    · intro _; rw [FeeStorageState.readVal_set_same]; omega

theorem releaseStep_rejects_underflow (s : FeeStorageState) (tok : aeneas_entrypoints_shim.Address)
    (amt : Std.I128) (hunder : s.reservedTotal tok < amt.val) :
    releaseStep s tok amt = fail .assertionFailure := by
  unfold releaseStep
  have hlt : s.readI128 (.ReservedTotal tok) < amt := by
    rw [IScalar.lt_equiv, FeeStorageState.readI128_val]
    exact hunder
  simp [massert, hlt]

private theorem creditBucket_preserves_buckets_delta
    (s : FeeStorageState)
    (hfin : ∀ tok, (Function.support (fun id => s.referralFee id tok)).Finite)
    (hadm : ∀ tok, 0 ≤ s.adminFee tok)
    (href : ∀ id tok, 0 ≤ s.referralFee id tok)
    (key : swap_agg_aeneas.types.DataKey) (amt : Std.I128)
    (hamt : 0 ≤ amt.val) (s1 : FeeStorageState)
    (hcred : creditBucketStep s key amt = ok s1) :
    (∀ tok, (Function.support (fun id => s1.referralFee id tok)).Finite) ∧
    (∀ tok, 0 ≤ s1.adminFee tok) ∧
    (∀ id tok, 0 ≤ s1.referralFee id tok) ∧
    (match key with
     | .AdminFee t =>
       (∀ tok, s1.reservedTotal tok = s.reservedTotal tok) ∧
       s1.adminFee t = s.adminFee t + amt.val ∧
       (∀ tok, tok ≠ t → s1.adminFee tok = s.adminFee tok) ∧
       (∀ tok, s1.totalReferralFee tok = s.totalReferralFee tok) ∧
       (∀ id tok, s1.referralFee id tok = s.referralFee id tok)
     | .ReferralFee id0 t =>
       (∀ tok, s1.reservedTotal tok = s.reservedTotal tok) ∧
       (∀ tok, s1.adminFee tok = s.adminFee tok) ∧
       s1.referralFee id0 t = s.referralFee id0 t + amt.val ∧
       (∀ id tok, (id, tok) ≠ (id0, t) → s1.referralFee id tok = s.referralFee id tok) ∧
       s1.totalReferralFee t = s.totalReferralFee t + amt.val ∧
       (∀ tok, tok ≠ t → s1.totalReferralFee tok = s.totalReferralFee tok)
     | _ => True) := by
  unfold creditBucketStep at hcred
  obtain ⟨next, hadd, hret⟩ := bind_eq_ok hcred
  simp only [ok.injEq] at hret
  subst hret
  have hnv := checked_add_eq_ok () (s.readI128 key) amt next hadd
  rw [FeeStorageState.readI128_val] at hnv
  cases key with
  | StaticFeeBps =>
    have hneA : ∀ tok, swap_agg_aeneas.types.DataKey.AdminFee tok ≠ .StaticFeeBps := by
      intro _ h; cases h
    have hneR : ∀ id tok, swap_agg_aeneas.types.DataKey.ReferralFee id tok ≠ .StaticFeeBps := by
      intro _ _ h; cases h
    refine ⟨fun tok => ?_, fun tok => ?_, fun id tok => ?_, trivial⟩
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR _ tok)]
      exact hfin tok
    · simp only [FeeStorageState.adminFee, FeeStorageState.readVal_set_other _ _ _ _ (hneA tok)]
      exact hadm tok
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR id tok)]
      exact href id tok
  | ReferralCounter =>
    have hneA : ∀ tok, swap_agg_aeneas.types.DataKey.AdminFee tok ≠ .ReferralCounter := by
      intro _ h; cases h
    have hneR : ∀ id tok, swap_agg_aeneas.types.DataKey.ReferralFee id tok ≠ .ReferralCounter := by
      intro _ _ h; cases h
    refine ⟨fun tok => ?_, fun tok => ?_, fun id tok => ?_, trivial⟩
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR _ tok)]
      exact hfin tok
    · simp only [FeeStorageState.adminFee, FeeStorageState.readVal_set_other _ _ _ _ (hneA tok)]
      exact hadm tok
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR id tok)]
      exact href id tok
  | Referral r0 =>
    have hneA : ∀ tok, swap_agg_aeneas.types.DataKey.AdminFee tok ≠ .Referral r0 := by
      intro _ h; cases h
    have hneR : ∀ id tok, swap_agg_aeneas.types.DataKey.ReferralFee id tok ≠ .Referral r0 := by
      intro _ _ h; cases h
    refine ⟨fun tok => ?_, fun tok => ?_, fun id tok => ?_, trivial⟩
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR _ tok)]
      exact hfin tok
    · simp only [FeeStorageState.adminFee, FeeStorageState.readVal_set_other _ _ _ _ (hneA tok)]
      exact hadm tok
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR id tok)]
      exact href id tok
  | WhitelistedTokens =>
    have hneA : ∀ tok, swap_agg_aeneas.types.DataKey.AdminFee tok ≠ .WhitelistedTokens := by
      intro _ h; cases h
    have hneR : ∀ id tok, swap_agg_aeneas.types.DataKey.ReferralFee id tok ≠ .WhitelistedTokens := by
      intro _ _ h; cases h
    refine ⟨fun tok => ?_, fun tok => ?_, fun id tok => ?_, trivial⟩
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR _ tok)]
      exact hfin tok
    · simp only [FeeStorageState.adminFee, FeeStorageState.readVal_set_other _ _ _ _ (hneA tok)]
      exact hadm tok
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR id tok)]
      exact href id tok
  | ReservedTotal t0 =>
    have hneA : ∀ tok, swap_agg_aeneas.types.DataKey.AdminFee tok ≠ .ReservedTotal t0 := by
      intro _ h; cases h
    have hneR : ∀ id tok, swap_agg_aeneas.types.DataKey.ReferralFee id tok ≠ .ReservedTotal t0 := by
      intro _ _ h; cases h
    refine ⟨fun tok => ?_, fun tok => ?_, fun id tok => ?_, trivial⟩
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR _ tok)]
      exact hfin tok
    · simp only [FeeStorageState.adminFee, FeeStorageState.readVal_set_other _ _ _ _ (hneA tok)]
      exact hadm tok
    · simp only [FeeStorageState.referralFee, FeeStorageState.readVal_set_other _ _ _ _ (hneR id tok)]
      exact href id tok
  | AdminFee t0 =>
    have hneR : ∀ id tok, swap_agg_aeneas.types.DataKey.ReferralFee id tok ≠ .AdminFee t0 := by
      intro _ _ h; cases h
    have hneT : ∀ tok, swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠ .AdminFee t0 := by
      intro _ h; cases h
    have hRefEq : ∀ id tok,
        (s.set (.AdminFee t0) next).referralFee id tok = s.referralFee id tok := by
      intro id tok
      exact FeeStorageState.readVal_set_other _ _ _ _ (hneR id tok)
    refine ⟨fun tok => ?_, fun tok => ?_, fun id tok => ?_, fun tok => ?_, ?_, ?_, ?_, hRefEq⟩
    · simp only [hRefEq]; exact hfin tok
    · by_cases ht : tok = t0
      · subst ht; unfold FeeStorageState.adminFee
        rw [FeeStorageState.readVal_set_same, hnv]
        have := hadm tok; unfold FeeStorageState.adminFee at this; omega
      · have hne : swap_agg_aeneas.types.DataKey.AdminFee tok ≠ .AdminFee t0 := by
          intro h; cases h; exact ht rfl
        simp only [FeeStorageState.adminFee, FeeStorageState.readVal_set_other _ _ _ _ hne]
        exact hadm tok
    · rw [hRefEq]; exact href id tok
    · simp [FeeStorageState.reservedTotal, FeeStorageState.readVal_set_other _ _ _ _ (hneT tok)]
    · unfold FeeStorageState.adminFee; rw [FeeStorageState.readVal_set_same, hnv]
    · intro tok hne
      have hne' : swap_agg_aeneas.types.DataKey.AdminFee tok ≠ .AdminFee t0 := by
        intro h; cases h; exact hne rfl
      exact FeeStorageState.readVal_set_other _ _ _ _ hne'
    · intro tok; simp [FeeStorageState.totalReferralFee, hRefEq]
  | ReferralFee id0 t0 =>
    have hneA : ∀ tok, swap_agg_aeneas.types.DataKey.AdminFee tok ≠ .ReferralFee id0 t0 := by
      intro _ h; cases h
    have hneT : ∀ tok, swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠ .ReferralFee id0 t0 := by
      intro _ h; cases h
    have hUpd : (fun id => (s.set (.ReferralFee id0 t0) next).referralFee id t0) =
        Function.update (fun id => s.referralFee id t0) id0 (s.referralFee id0 t0 + amt.val) := by
      funext id
      by_cases hid : id = id0
      · subst hid
        simp only [Function.update_self, FeeStorageState.referralFee,
          FeeStorageState.readVal_set_same, hnv]
      · have hne : swap_agg_aeneas.types.DataKey.ReferralFee id t0 ≠ .ReferralFee id0 t0 := by
          intro h; cases h; exact hid rfl
        simp [Function.update, hid, FeeStorageState.referralFee,
          FeeStorageState.readVal_set_other _ _ _ _ hne]
    have hUpdAt : ∀ id, (s.set (.ReferralFee id0 t0) next).referralFee id t0 =
        Function.update (fun id => s.referralFee id t0) id0 (s.referralFee id0 t0 + amt.val) id :=
      congrFun hUpd
    have hFinsum := finsum_update_add (fun id => s.referralFee id t0)
      (hfin t0) id0 (s.referralFee id0 t0 + amt.val)
    have hRefOther : ∀ tok, tok ≠ t0 → ∀ id,
        (s.set (.ReferralFee id0 t0) next).referralFee id tok = s.referralFee id tok := by
      intro tok hne id
      have hne' : swap_agg_aeneas.types.DataKey.ReferralFee id tok ≠ .ReferralFee id0 t0 := by
        intro h; cases h; exact hne rfl
      exact FeeStorageState.readVal_set_other _ _ _ _ hne'
    refine ⟨fun tok => ?_, fun tok => ?_, fun id tok => ?_, fun tok => ?_, fun tok => ?_, ?_, ?_, ?_, ?_⟩
    · by_cases ht : tok = t0
      · subst ht; rw [hUpd]; exact hFinsum.1
      · simp only [hRefOther tok ht]; exact hfin tok
    · simp only [FeeStorageState.adminFee, FeeStorageState.readVal_set_other _ _ _ _ (hneA tok)]
      exact hadm tok
    · by_cases ht : tok = t0
      · subst ht; rw [hUpdAt]
        by_cases hid : id = id0
        · subst hid; simp [Function.update_self]; have := href id tok; omega
        · simp [Function.update, hid]; exact href id tok
      · rw [hRefOther tok ht id]; exact href id tok
    · simp [FeeStorageState.reservedTotal, FeeStorageState.readVal_set_other _ _ _ _ (hneT tok)]
    · exact FeeStorageState.readVal_set_other _ _ _ _ (hneA tok)
    · unfold FeeStorageState.referralFee; rw [FeeStorageState.readVal_set_same, hnv]
    · intro id tok hne
      have hne' : swap_agg_aeneas.types.DataKey.ReferralFee id tok ≠ .ReferralFee id0 t0 := by
        intro h; cases h; exact hne rfl
      exact FeeStorageState.readVal_set_other _ _ _ _ hne'
    · unfold FeeStorageState.totalReferralFee
      rw [hUpd, hFinsum.2]; omega
    · intro tok hne
      simp [FeeStorageState.totalReferralFee, hRefOther tok hne]

/-- **Invariant Preservation & Reserve Monotonicity (`accumulate_swap_fees`)**:
For arbitrary `(static_amount, referral_amount)` (including negative inputs, which are
ignored without underflowing or breaking accounting), `accumulateSwapFeesStep`
preserves `ReserveAccountingInv`, updates `AdminFee`, `ReferralFee`, and `ReservedTotal`
by the exact credited amounts, and monotonically increases `ReservedTotal(tok) ≥ 0`. -/
theorem accumulateSwapFeesStep_preserves_inv
    (s s' : FeeStorageState) (hinv : ReserveAccountingInv s)
    (tok : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (static_amount referral_amount : Std.I128)
    (h : accumulateSwapFeesStep s tok referral_id static_amount referral_amount = ok s') :
    ReserveAccountingInv s' ∧
    0 ≤ s'.reservedTotal tok ∧
    s.reservedTotal tok ≤ s'.reservedTotal tok ∧
    s'.reservedTotal tok = s.reservedTotal tok +
      (if 0 < static_amount.val then static_amount.val else 0) +
      (if 0 < referral_amount.val then referral_amount.val else 0) ∧
    s'.adminFee tok = s.adminFee tok + (if 0 < static_amount.val then static_amount.val else 0) ∧
    s'.referralFee referral_id tok =
      s.referralFee referral_id tok + (if 0 < referral_amount.val then referral_amount.val else 0) ∧
    (∀ t, t ≠ tok → s'.reservedTotal t = s.reservedTotal t) := by
  unfold accumulateSwapFeesStep at h
  obtain ⟨⟨s1, res1⟩, h1, h⟩ := bind_eq_ok h
  obtain ⟨⟨s2, res2⟩, h2, h3⟩ := bind_eq_ok h
  -- Step 1: optional AdminFee credit
  have ⟨h1_fin, h1_admNN, h1_refNN, h1_resEq, h1_adm, h1_admOth, h1_refTot,
      h1_refId, h1_resVal⟩ :
      (∀ t, (Function.support (fun id => s1.referralFee id t)).Finite) ∧
      (∀ t, 0 ≤ s1.adminFee t) ∧
      (∀ id t, 0 ≤ s1.referralFee id t) ∧
      (∀ t, s1.reservedTotal t = s.reservedTotal t) ∧
      s1.adminFee tok = s.adminFee tok + (if 0 < static_amount.val then static_amount.val else 0) ∧
      (∀ t, t ≠ tok → s1.adminFee t = s.adminFee t) ∧
      (∀ t, s1.totalReferralFee t = s.totalReferralFee t) ∧
      s1.referralFee referral_id tok = s.referralFee referral_id tok ∧
      res1.val = (if 0 < static_amount.val then static_amount.val else 0) := by
    by_cases hs : static_amount > 0#i128
    · have hs' : 0 < static_amount.val := by
        change 0#i128 < static_amount at hs; rw [IScalar.lt_equiv] at hs; simpa using hs
      simp only [hs, ↓reduceIte] at h1
      obtain ⟨sa, hsa, h1⟩ := bind_eq_ok h1
      obtain ⟨ra, hra, hret⟩ := bind_eq_ok h1
      simp only [ok.injEq, Prod.mk.injEq] at hret
      obtain ⟨rfl, rfl⟩ := hret
      have hrav := checked_add_eq_ok () 0#i128 static_amount ra hra
      have h0 : (0#i128 : Std.I128).val = 0 := by decide
      rw [h0, zero_add] at hrav
      have hc := creditBucket_preserves_buckets_delta s hinv.finiteSupport hinv.adminNonneg
        hinv.referralNonneg (.AdminFee tok) static_amount (by omega) sa hsa
      exact ⟨hc.1, hc.2.1, hc.2.2.1, hc.2.2.2.1,
        by simp [hs', hc.2.2.2.2.1], hc.2.2.2.2.2.1, hc.2.2.2.2.2.2.1,
        hc.2.2.2.2.2.2.2 referral_id tok, by simp [hs', hrav]⟩
    · have hs' : ¬ (0 < static_amount.val) := by
        change ¬ (0#i128 < static_amount) at hs; rw [IScalar.lt_equiv] at hs; simpa using hs
      simp only [hs, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h1
      obtain ⟨rfl, rfl⟩ := h1
      exact ⟨hinv.finiteSupport, hinv.adminNonneg, hinv.referralNonneg, fun _ => rfl,
        by simp [hs'], fun _ _ => rfl, fun _ => rfl, rfl, by simp [hs']⟩
  -- Step 2: optional ReferralFee credit
  have ⟨h2_fin, h2_admNN, h2_refNN, h2_resEq, h2_adm, h2_refId, h2_refTot, h2_refTotOth,
      h2_resVal⟩ :
      (∀ t, (Function.support (fun id => s2.referralFee id t)).Finite) ∧
      (∀ t, 0 ≤ s2.adminFee t) ∧
      (∀ id t, 0 ≤ s2.referralFee id t) ∧
      (∀ t, s2.reservedTotal t = s1.reservedTotal t) ∧
      (∀ t, s2.adminFee t = s1.adminFee t) ∧
      s2.referralFee referral_id tok =
        s1.referralFee referral_id tok + (if 0 < referral_amount.val then referral_amount.val else 0) ∧
      s2.totalReferralFee tok =
        s1.totalReferralFee tok + (if 0 < referral_amount.val then referral_amount.val else 0) ∧
      (∀ t, t ≠ tok → s2.totalReferralFee t = s1.totalReferralFee t) ∧
      res2.val = res1.val + (if 0 < referral_amount.val then referral_amount.val else 0) := by
    by_cases hr : referral_amount > 0#i128
    · have hr' : 0 < referral_amount.val := by
        change 0#i128 < referral_amount at hr; rw [IScalar.lt_equiv] at hr; simpa using hr
      simp only [hr, ↓reduceIte] at h2
      obtain ⟨sa, hsa, h2⟩ := bind_eq_ok h2
      obtain ⟨ra, hra, hret⟩ := bind_eq_ok h2
      simp only [ok.injEq, Prod.mk.injEq] at hret
      obtain ⟨rfl, rfl⟩ := hret
      have hrav := checked_add_eq_ok () res1 referral_amount ra hra
      have hc := creditBucket_preserves_buckets_delta s1 h1_fin h1_admNN h1_refNN
        (.ReferralFee referral_id tok) referral_amount (by omega) sa hsa
      exact ⟨hc.1, hc.2.1, hc.2.2.1, hc.2.2.2.1, hc.2.2.2.2.1,
        by simp [hr', hc.2.2.2.2.2.1], by simp [hr', hc.2.2.2.2.2.2.2.1],
        hc.2.2.2.2.2.2.2.2, by simp [hr', hrav]⟩
    · have hr' : ¬ (0 < referral_amount.val) := by
        change ¬ (0#i128 < referral_amount) at hr; rw [IScalar.lt_equiv] at hr; simpa using hr
      simp only [hr, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h2
      obtain ⟨rfl, rfl⟩ := h2
      exact ⟨h1_fin, h1_admNN, h1_refNN, fun _ => rfl, fun _ => rfl,
        by simp [hr'], by simp [hr'], fun _ _ => rfl, by simp [hr']⟩
  -- Step 3: reserve
  have ⟨h3_nn, h3_res, h3_mono, _, h3_oth⟩ := reserveStep_spec h3
  have hneAR_all : ∀ t, swap_agg_aeneas.types.DataKey.AdminFee t ≠ .ReservedTotal tok := by
    intro _ heq; cases heq
  have hneRR_all : ∀ id t, swap_agg_aeneas.types.DataKey.ReferralFee id t ≠ .ReservedTotal tok := by
    intro _ _ heq; cases heq
  have h3_adm : ∀ t, s'.adminFee t = s2.adminFee t := fun t => by
    unfold FeeStorageState.adminFee FeeStorageState.readVal
    rw [h3_oth _ (hneAR_all t)]
  have h3_ref : ∀ id t, s'.referralFee id t = s2.referralFee id t := fun id t => by
    unfold FeeStorageState.referralFee FeeStorageState.readVal
    rw [h3_oth _ (hneRR_all id t)]
  have h3_resOth : ∀ t, t ≠ tok → s'.reservedTotal t = s2.reservedTotal t := fun t ht => by
    have hne : swap_agg_aeneas.types.DataKey.ReservedTotal t ≠ .ReservedTotal tok := by
      intro heq; cases heq; exact ht rfl
    unfold FeeStorageState.reservedTotal FeeStorageState.readVal
    rw [h3_oth _ hne]
  have hinv' : ReserveAccountingInv s' := {
    finiteSupport := fun t => by simp only [h3_ref]; exact h2_fin t
    reservedNonneg := fun t => by
      by_cases ht : t = tok
      · rw [ht, h3_res, h2_resEq, h1_resEq]; have := hinv.reservedNonneg tok; omega
      · rw [h3_resOth t ht, h2_resEq, h1_resEq]; exact hinv.reservedNonneg t
    adminNonneg := fun t => by rw [h3_adm]; exact h2_admNN t
    referralNonneg := fun id t => by rw [h3_ref]; exact h2_refNN id t
    reserveEq := fun t => by
      simp only [FeeStorageState.totalReferralFee, h3_ref, h3_adm]
      change s'.reservedTotal t = s2.adminFee t + s2.totalReferralFee t
      by_cases ht : t = tok
      · rw [ht, h3_res, h2_resEq, h1_resEq, hinv.reserveEq tok, h2_adm, h1_adm, h2_refTot, h1_refTot,
          h2_resVal, h1_resVal]
        omega
      · rw [h3_resOth t ht, h2_resEq, h1_resEq, hinv.reserveEq t, h2_adm, h1_admOth t ht,
          h2_refTotOth t ht, h1_refTot]
  }
  have hmono' : s.reservedTotal tok ≤ s'.reservedTotal tok := by
    have h := h3_mono
    rw [h2_resEq, h1_resEq] at h
    exact h
  refine ⟨hinv', hinv'.reservedNonneg tok, hmono',
    ?_, ?_, ?_, ?_⟩
  · rw [h3_res, h2_resEq, h1_resEq, h2_resVal, h1_resVal]; omega
  · rw [h3_adm, h2_adm, h1_adm]
  · rw [h3_ref, h2_refId, h1_refId]
  · intro t ht; rw [h3_resOth t ht, h2_resEq, h1_resEq]

/-- **Invariant Preservation & Non-Negative Monotonicity (`take_fee_bucket`)**:
Whenever `takeFeeBucketStep s key = ok (amt, s')` starting from `ReserveAccountingInv s`:
- `ReserveAccountingInv s'` is preserved,
- for every token `t`, `0 ≤ s'.reservedTotal t ≤ s.reservedTotal t`,
- if `key` is a fee bucket (`AdminFee _` or `ReferralFee _ _`), `0 ≤ amt.val`. -/
theorem takeFeeBucketStep_preserves_inv
    (s s' : FeeStorageState) (hinv : ReserveAccountingInv s)
    (key : swap_agg_aeneas.types.DataKey) (amt : Std.I128)
    (h : takeFeeBucketStep s key = ok (amt, s')) :
    ReserveAccountingInv s' ∧
    (∀ t, 0 ≤ s'.reservedTotal t ∧ s'.reservedTotal t ≤ s.reservedTotal t) ∧
    ((∃ tok, key = .AdminFee tok ∨ ∃ id, key = .ReferralFee id tok) → 0 ≤ amt.val) := by
  unfold takeFeeBucketStep at h
  by_cases hpos : s.readI128 key > 0#i128
  · simp only [hpos, ↓reduceIte] at h
    obtain ⟨tok, hbt, h⟩ := bind_eq_ok h
    obtain ⟨s2, hrel, hret⟩ := bind_eq_ok h
    simp only [ok.injEq, Prod.mk.injEq] at hret
    obtain ⟨rfl, rfl⟩ := hret
    have hpos' : 0 < (s.readI128 key).val := by
      change 0#i128 < s.readI128 key at hpos
      rw [IScalar.lt_equiv] at hpos; simpa using hpos
    have ⟨hle_res, hsub_nn, hs2_res, hs2_nn, hs2_mono, hs2_oth⟩ := releaseStep_spec hrel
    cases key with
    | StaticFeeBps => simp [bucketTokenPure] at hbt
    | ReferralCounter => simp [bucketTokenPure] at hbt
    | Referral _ => simp [bucketTokenPure] at hbt
    | WhitelistedTokens => simp [bucketTokenPure] at hbt
    | ReservedTotal _ => simp [bucketTokenPure] at hbt
    | AdminFee t0 =>
      simp only [bucketTokenPure, ok.injEq] at hbt
      rcases hbt with rfl
      have hneRA : ∀ id t, swap_agg_aeneas.types.DataKey.ReferralFee id t ≠ .AdminFee t0 := by
        intro _ _ heq; cases heq
      have hneTA : ∀ t, swap_agg_aeneas.types.DataKey.ReservedTotal t ≠ .AdminFee t0 := by
        intro _ heq; cases heq
      have hneAT : ∀ t, swap_agg_aeneas.types.DataKey.AdminFee t ≠ .ReservedTotal t0 := by
        intro _ heq; cases heq
      have hneRT : ∀ id t, swap_agg_aeneas.types.DataKey.ReferralFee id t ≠ .ReservedTotal t0 := by
        intro _ _ heq; cases heq
      have hres1 : ∀ t, (s.remove (.AdminFee t0)).reservedTotal t = s.reservedTotal t := fun t =>
        FeeStorageState.readVal_remove_other _ _ _ (hneTA t)
      have hadm_s2 : ∀ t, s2.adminFee t = (if t = t0 then 0 else s.adminFee t) := fun t => by
        unfold FeeStorageState.adminFee FeeStorageState.readVal
        rw [hs2_oth _ (hneAT t)]
        by_cases ht : t = t0
        · simp [ht]; exact FeeStorageState.readVal_remove_same _ _
        · have hne : swap_agg_aeneas.types.DataKey.AdminFee t ≠ .AdminFee t0 := by
            intro heq; cases heq; exact ht rfl
          simp [ht]
          exact FeeStorageState.readVal_remove_other _ _ _ hne
      have href_s2 : ∀ id t, s2.referralFee id t = s.referralFee id t := fun id t => by
        unfold FeeStorageState.referralFee FeeStorageState.readVal
        rw [hs2_oth _ (hneRT id t)]
        exact FeeStorageState.readVal_remove_other _ _ _ (hneRA id t)
      have hres_s2_oth : ∀ t, t ≠ t0 → s2.reservedTotal t = s.reservedTotal t := fun t ht => by
        have hne : swap_agg_aeneas.types.DataKey.ReservedTotal t ≠ .ReservedTotal t0 := by
          intro heq; cases heq; exact ht rfl
        unfold FeeStorageState.reservedTotal FeeStorageState.readVal
        rw [hs2_oth _ hne]
        exact FeeStorageState.readVal_remove_other _ _ _ (hneTA t)
      have hinv2 : ReserveAccountingInv s2 := {
        finiteSupport := fun t => by simp only [href_s2]; exact hinv.finiteSupport t
        reservedNonneg := fun t => by
          by_cases ht : t = t0
          · rw [ht]; exact hs2_nn
          · rw [hres_s2_oth t ht]; exact hinv.reservedNonneg t
        adminNonneg := fun t => by
          rw [hadm_s2 t]; split_ifs
          · exact le_rfl
          · exact hinv.adminNonneg t
        referralNonneg := fun id t => by rw [href_s2 id t]; exact hinv.referralNonneg id t
        reserveEq := fun t => by
          simp only [FeeStorageState.totalReferralFee, href_s2, hadm_s2]
          change s2.reservedTotal t = (if t = t0 then 0 else s.adminFee t) + s.totalReferralFee t
          by_cases ht : t = t0
          · rw [ht, hs2_res, hres1 t0, hinv.reserveEq t0, FeeStorageState.readI128_val]
            simp only [↓reduceIte]; unfold FeeStorageState.adminFee; omega
          · rw [hres_s2_oth t ht, hinv.reserveEq t]; simp [ht]
      }
      refine ⟨hinv2, fun t => ?_, fun _ => by omega⟩
      by_cases ht : t = t0
      · rw [ht, ← hres1 t0]; exact ⟨hs2_nn, hs2_mono (by omega)⟩
      · rw [hres_s2_oth t ht]; exact ⟨hinv.reservedNonneg t, le_rfl⟩
    | ReferralFee id0 t0 =>
      simp only [bucketTokenPure, ok.injEq] at hbt
      rcases hbt with rfl
      have hneAR : ∀ t, swap_agg_aeneas.types.DataKey.AdminFee t ≠ .ReferralFee id0 t0 := by
        intro _ heq; cases heq
      have hneTR : ∀ t, swap_agg_aeneas.types.DataKey.ReservedTotal t ≠ .ReferralFee id0 t0 := by
        intro _ heq; cases heq
      have hneAT : ∀ t, swap_agg_aeneas.types.DataKey.AdminFee t ≠ .ReservedTotal t0 := by
        intro _ heq; cases heq
      have hneRT : ∀ id t, swap_agg_aeneas.types.DataKey.ReferralFee id t ≠ .ReservedTotal t0 := by
        intro _ _ heq; cases heq
      have hres1 : ∀ t, (s.remove (.ReferralFee id0 t0)).reservedTotal t = s.reservedTotal t := fun t =>
        FeeStorageState.readVal_remove_other _ _ _ (hneTR t)
      have hadm_s2 : ∀ t, s2.adminFee t = s.adminFee t := fun t => by
        unfold FeeStorageState.adminFee FeeStorageState.readVal
        rw [hs2_oth _ (hneAT t)]
        exact FeeStorageState.readVal_remove_other _ _ _ (hneAR t)
      have href_s2 : ∀ id t, s2.referralFee id t =
          (if (id, t) = (id0, t0) then 0 else s.referralFee id t) := fun id t => by
        unfold FeeStorageState.referralFee FeeStorageState.readVal
        rw [hs2_oth _ (hneRT id t)]
        by_cases heq : (id, t) = (id0, t0)
        · obtain ⟨rfl, rfl⟩ := Prod.mk.inj heq
          simp only [↓reduceIte]
          exact FeeStorageState.readVal_remove_same _ _
        · have hne : swap_agg_aeneas.types.DataKey.ReferralFee id t ≠ .ReferralFee id0 t0 := by
            intro hc; cases hc; exact heq rfl
          simp only [heq, ↓reduceIte]
          exact FeeStorageState.readVal_remove_other _ _ _ hne
      have hUpd : (fun id => s2.referralFee id t0) =
          Function.update (fun id => s.referralFee id t0) id0 0 := by
        funext id
        rw [href_s2 id t0]
        by_cases hid : id = id0
        · subst hid; simp [Function.update_self]
        · simp [Function.update, hid]
      have hFinsum := finsum_update_add (fun id => s.referralFee id t0)
        (hinv.finiteSupport t0) id0 0
      have hRefOth : ∀ t, t ≠ t0 → ∀ id, s2.referralFee id t = s.referralFee id t := by
        intro t ht id; rw [href_s2 id t]; simp [ht]
      have hres_s2_oth : ∀ t, t ≠ t0 → s2.reservedTotal t = s.reservedTotal t := fun t ht => by
        have hne : swap_agg_aeneas.types.DataKey.ReservedTotal t ≠ .ReservedTotal t0 := by
          intro heq; cases heq; exact ht rfl
        unfold FeeStorageState.reservedTotal FeeStorageState.readVal
        rw [hs2_oth _ hne]
        exact FeeStorageState.readVal_remove_other _ _ _ (hneTR t)
      have hinv2 : ReserveAccountingInv s2 := {
        finiteSupport := fun t => by
          by_cases ht : t = t0
          · rw [ht, hUpd]; exact hFinsum.1
          · simp only [hRefOth t ht]; exact hinv.finiteSupport t
        reservedNonneg := fun t => by
          by_cases ht : t = t0
          · rw [ht]; exact hs2_nn
          · rw [hres_s2_oth t ht]; exact hinv.reservedNonneg t
        adminNonneg := fun t => by rw [hadm_s2 t]; exact hinv.adminNonneg t
        referralNonneg := fun id t => by
          rw [href_s2 id t]; split_ifs
          · exact le_rfl
          · exact hinv.referralNonneg id t
        reserveEq := fun t => by
          rw [hadm_s2 t]
          by_cases ht : t = t0
          · rw [ht]
            unfold FeeStorageState.totalReferralFee
            rw [hUpd, hFinsum.2, hs2_res, hres1 t0, hinv.reserveEq t0, FeeStorageState.readI128_val]
            unfold FeeStorageState.totalReferralFee FeeStorageState.referralFee
            omega
          · rw [hres_s2_oth t ht, hinv.reserveEq t]
            simp [FeeStorageState.totalReferralFee, hRefOth t ht]
      }
      refine ⟨hinv2, fun t => ?_, fun _ => by omega⟩
      by_cases ht : t = t0
      · rw [ht, ← hres1 t0]; exact ⟨hs2_nn, hs2_mono (by omega)⟩
      · rw [hres_s2_oth t ht]; exact ⟨hinv.reservedNonneg t, le_rfl⟩
  · simp only [hpos, ↓reduceIte, ok.injEq, Prod.mk.injEq] at h
    obtain ⟨rfl, rfl⟩ := h
    refine ⟨hinv, fun t => ⟨hinv.reservedNonneg t, le_rfl⟩, ?_⟩
    rintro ⟨tok, rfl | ⟨id, rfl⟩⟩
    · have := hinv.adminNonneg tok; rw [FeeStorageState.readI128_val]; exact this
    · have := hinv.referralNonneg id tok; rw [FeeStorageState.readI128_val]; exact this

/-- **Non-Underflow Guarantee (`take_fee_bucket`)**:
Under `ReserveAccountingInv s`, for any fee bucket key (`AdminFee tok` or
`ReferralFee id tok`), `0 ≤ amt ≤ ReservedTotal(tok)`, so `takeFeeBucketStep s key`
ALWAYS succeeds (never hits `InternalInvariant` underflow). -/
theorem takeFeeBucketStep_never_underflows
    (s : FeeStorageState) (hinv : ReserveAccountingInv s)
    (key : swap_agg_aeneas.types.DataKey)
    (hb : ∃ tok, key = .AdminFee tok ∨ ∃ id, key = .ReferralFee id tok) :
    ∃ s', takeFeeBucketStep s key = ok (s.readI128 key, s') ∧
      ReserveAccountingInv s' ∧
      0 ≤ (s.readI128 key).val := by
  by_cases hpos : s.readI128 key > 0#i128
  · rcases hb with ⟨tok, rfl | ⟨id, rfl⟩⟩
    · have hle : s.adminFee tok ≤ s.reservedTotal tok := by
        rw [hinv.reserveEq tok]
        have htot_nn : 0 ≤ s.totalReferralFee tok := by
          have := single_le_finsum_of_nonneg (fun i => s.referralFee i tok)
            (hinv.finiteSupport tok) (fun i => hinv.referralNonneg i tok) 0#u64
          have h0 := hinv.referralNonneg 0#u64 tok
          unfold FeeStorageState.totalReferralFee; omega
        omega
      have hneTA : swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠ .AdminFee tok := by
        intro h; cases h
      have hres1 : (s.remove (.AdminFee tok)).readI128 (.ReservedTotal tok) =
          s.readI128 (.ReservedTotal tok) := by
        apply IScalar.eq_of_val_eq
        rw [FeeStorageState.readI128_val, FeeStorageState.readI128_val]
        exact FeeStorageState.readVal_remove_other _ _ _ hneTA
      have hcur_le : ¬ ((s.remove (.AdminFee tok)).readI128 (.ReservedTotal tok) <
          s.readI128 (.AdminFee tok)) := by
        rw [IScalar.lt_equiv, hres1, FeeStorageState.readI128_val, FeeStorageState.readI128_val]
        unfold FeeStorageState.adminFee FeeStorageState.reservedTotal at hle
        omega
      have hdiff_bounds :
          -2^127 ≤ ((s.remove (.AdminFee tok)).readI128 (.ReservedTotal tok)).val -
            (s.readI128 (.AdminFee tok)).val ∧
          ((s.remove (.AdminFee tok)).readI128 (.ReservedTotal tok)).val -
            (s.readI128 (.AdminFee tok)).val < 2^127 := by
        rw [hres1, FeeStorageState.readI128_val, FeeStorageState.readI128_val]
        have hcb := i128_bounds (s.readI128 (.ReservedTotal tok))
        rw [FeeStorageState.readI128_val] at hcb
        unfold FeeStorageState.adminFee FeeStorageState.reservedTotal at hle
        have := hinv.adminNonneg tok; unfold FeeStorageState.adminFee at this
        omega
      obtain ⟨next, hnextOpt, _⟩ :=
        SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds hdiff_bounds.1 hdiff_bounds.2
      have hsub : (s.remove (.AdminFee tok)).readI128 (.ReservedTotal tok) -
          s.readI128 (.AdminFee tok) = ok next := by
        change IScalar.tryMk .I128 _ = ok next
        simp [IScalar.tryMk, hnextOpt, Result.ofOption]
      have hrel : ∃ s2, releaseStep (s.remove (.AdminFee tok)) tok (s.readI128 (.AdminFee tok)) =
          ok s2 := by
        unfold releaseStep
        simp only [massert, hcur_le, not_false_eq_true, ↓reduceIte, bind_ok, hsub]
        by_cases hnz : next = 0#i128 <;> simp [hnz]
      obtain ⟨s2, hs2⟩ := hrel
      have htake : takeFeeBucketStep s (.AdminFee tok) = ok (s.readI128 (.AdminFee tok), s2) := by
        unfold takeFeeBucketStep
        simp [hpos, bucketTokenPure, hs2]
      have ⟨hinv2, _, hnn⟩ := takeFeeBucketStep_preserves_inv s s2 hinv (.AdminFee tok)
        (s.readI128 (.AdminFee tok)) htake
      exact ⟨s2, htake, hinv2, hnn ⟨tok, Or.inl rfl⟩⟩
    · have hle : s.referralFee id tok ≤ s.reservedTotal tok := by
        rw [hinv.reserveEq tok]
        have hsing := single_le_finsum_of_nonneg (fun i => s.referralFee i tok)
          (hinv.finiteSupport tok) (fun i => hinv.referralNonneg i tok) id
        have hadm := hinv.adminNonneg tok
        unfold FeeStorageState.totalReferralFee at hsing ⊢
        omega
      have hneTR : swap_agg_aeneas.types.DataKey.ReservedTotal tok ≠ .ReferralFee id tok := by
        intro h; cases h
      have hres1 : (s.remove (.ReferralFee id tok)).readI128 (.ReservedTotal tok) =
          s.readI128 (.ReservedTotal tok) := by
        apply IScalar.eq_of_val_eq
        rw [FeeStorageState.readI128_val, FeeStorageState.readI128_val]
        exact FeeStorageState.readVal_remove_other _ _ _ hneTR
      have hcur_le : ¬ ((s.remove (.ReferralFee id tok)).readI128 (.ReservedTotal tok) <
          s.readI128 (.ReferralFee id tok)) := by
        rw [IScalar.lt_equiv, hres1, FeeStorageState.readI128_val, FeeStorageState.readI128_val]
        unfold FeeStorageState.referralFee FeeStorageState.reservedTotal at hle
        omega
      have hdiff_bounds :
          -2^127 ≤ ((s.remove (.ReferralFee id tok)).readI128 (.ReservedTotal tok)).val -
            (s.readI128 (.ReferralFee id tok)).val ∧
          ((s.remove (.ReferralFee id tok)).readI128 (.ReservedTotal tok)).val -
            (s.readI128 (.ReferralFee id tok)).val < 2^127 := by
        rw [hres1, FeeStorageState.readI128_val, FeeStorageState.readI128_val]
        have hcb := i128_bounds (s.readI128 (.ReservedTotal tok))
        rw [FeeStorageState.readI128_val] at hcb
        unfold FeeStorageState.referralFee FeeStorageState.reservedTotal at hle
        have := hinv.referralNonneg id tok; unfold FeeStorageState.referralFee at this
        omega
      obtain ⟨next, hnextOpt, _⟩ :=
        SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds hdiff_bounds.1 hdiff_bounds.2
      have hsub : (s.remove (.ReferralFee id tok)).readI128 (.ReservedTotal tok) -
          s.readI128 (.ReferralFee id tok) = ok next := by
        change IScalar.tryMk .I128 _ = ok next
        simp [IScalar.tryMk, hnextOpt, Result.ofOption]
      have hrel : ∃ s2, releaseStep (s.remove (.ReferralFee id tok)) tok
          (s.readI128 (.ReferralFee id tok)) = ok s2 := by
        unfold releaseStep
        simp only [massert, hcur_le, not_false_eq_true, ↓reduceIte, bind_ok, hsub]
        by_cases hnz : next = 0#i128 <;> simp [hnz]
      obtain ⟨s2, hs2⟩ := hrel
      have htake : takeFeeBucketStep s (.ReferralFee id tok) =
          ok (s.readI128 (.ReferralFee id tok), s2) := by
        unfold takeFeeBucketStep
        simp [hpos, bucketTokenPure, hs2]
      have ⟨hinv2, _, hnn⟩ := takeFeeBucketStep_preserves_inv s s2 hinv (.ReferralFee id tok)
        (s.readI128 (.ReferralFee id tok)) htake
      exact ⟨s2, htake, hinv2, hnn ⟨tok, Or.inr ⟨id, rfl⟩⟩⟩
  · have htake : takeFeeBucketStep s key = ok (s.readI128 key, s) := by
      unfold takeFeeBucketStep
      simp [hpos]
    refine ⟨s, htake, hinv, ?_⟩
    rcases hb with ⟨tok, rfl | ⟨id, rfl⟩⟩
    · rw [FeeStorageState.readI128_val]; exact hinv.adminNonneg tok
    · rw [FeeStorageState.readI128_val]; exact hinv.referralNonneg id tok

/-- Paired `credit_bucket + reserve` (`accumulateFeeStep`) preserves `ReserveAccountingInv`
for every `amt ≥ 0` and increases `ReservedTotal(tok)` monotonically. -/
theorem accumulateFeeStep_preserves_inv
    (s s' : FeeStorageState) (hinv : ReserveAccountingInv s)
    (key : swap_agg_aeneas.types.DataKey) (amt : Std.I128)
    (hamt : 0 ≤ amt.val) (h : accumulateFeeStep s key amt = ok s') :
    ReserveAccountingInv s' ∧
    (∀ t, 0 ≤ s'.reservedTotal t ∧ s.reservedTotal t ≤ s'.reservedTotal t) := by
  unfold accumulateFeeStep at h
  obtain ⟨tok, hbt, h⟩ := bind_eq_ok h
  obtain ⟨s1, hcred, hres⟩ := bind_eq_ok h
  have hc := creditBucket_preserves_buckets_delta s hinv.finiteSupport hinv.adminNonneg
    hinv.referralNonneg key amt hamt s1 hcred
  have ⟨_, hs'_res, hs'_mono, _, hs'_oth⟩ := reserveStep_spec hres
  have hneAT : ∀ t, swap_agg_aeneas.types.DataKey.AdminFee t ≠ .ReservedTotal tok := by
    intro _ heq; cases heq
  have hneRT : ∀ id t, swap_agg_aeneas.types.DataKey.ReferralFee id t ≠ .ReservedTotal tok := by
    intro _ _ heq; cases heq
  have hadm' : ∀ t, s'.adminFee t = s1.adminFee t := fun t => by
    unfold FeeStorageState.adminFee FeeStorageState.readVal
    rw [hs'_oth _ (hneAT t)]
  have href' : ∀ id t, s'.referralFee id t = s1.referralFee id t := fun id t => by
    unfold FeeStorageState.referralFee FeeStorageState.readVal
    rw [hs'_oth _ (hneRT id t)]
  have hresOth : ∀ t, t ≠ tok → s'.reservedTotal t = s1.reservedTotal t := fun t ht => by
    have hne : swap_agg_aeneas.types.DataKey.ReservedTotal t ≠ .ReservedTotal tok := by
      intro heq; cases heq; exact ht rfl
    unfold FeeStorageState.reservedTotal FeeStorageState.readVal
    rw [hs'_oth _ hne]
  cases key with
  | StaticFeeBps => simp [bucketTokenPure] at hbt
  | ReferralCounter => simp [bucketTokenPure] at hbt
  | Referral _ => simp [bucketTokenPure] at hbt
  | WhitelistedTokens => simp [bucketTokenPure] at hbt
  | ReservedTotal _ => simp [bucketTokenPure] at hbt
  | AdminFee t0 =>
    simp only [bucketTokenPure, ok.injEq] at hbt; rcases hbt with rfl
    have hcA := hc.2.2.2
    have hinv' : ReserveAccountingInv s' := {
      finiteSupport := fun t => by simp only [href']; exact hc.1 t
      reservedNonneg := fun t => by
        by_cases ht : t = t0
        · rw [ht, hs'_res, hcA.1 t0]; have := hinv.reservedNonneg t0; omega
        · rw [hresOth t ht, hcA.1 t]; exact hinv.reservedNonneg t
      adminNonneg := fun t => by rw [hadm' t]; exact hc.2.1 t
      referralNonneg := fun id t => by rw [href' id t]; exact hc.2.2.1 id t
      reserveEq := fun t => by
        simp only [FeeStorageState.totalReferralFee, href', hadm']
        change s'.reservedTotal t = s1.adminFee t + s1.totalReferralFee t
        by_cases ht : t = t0
        · rw [ht, hs'_res, hcA.1 t0, hcA.2.1, hcA.2.2.2.1 t0, hinv.reserveEq t0]; omega
        · rw [hresOth t ht, hcA.1 t, hcA.2.2.1 t ht, hcA.2.2.2.1 t, hinv.reserveEq t]
    }
    refine ⟨hinv', fun t => ⟨hinv'.reservedNonneg t, ?_⟩⟩
    by_cases ht : t = t0
    · rw [ht, ← hcA.1 t0]; exact hs'_mono
    · rw [hresOth t ht, hcA.1 t]
  | ReferralFee id0 t0 =>
    simp only [bucketTokenPure, ok.injEq] at hbt; rcases hbt with rfl
    have hcR := hc.2.2.2
    have hinv' : ReserveAccountingInv s' := {
      finiteSupport := fun t => by simp only [href']; exact hc.1 t
      reservedNonneg := fun t => by
        by_cases ht : t = t0
        · rw [ht, hs'_res, hcR.1 t0]; have := hinv.reservedNonneg t0; omega
        · rw [hresOth t ht, hcR.1 t]; exact hinv.reservedNonneg t
      adminNonneg := fun t => by rw [hadm' t]; exact hc.2.1 t
      referralNonneg := fun id t => by rw [href' id t]; exact hc.2.2.1 id t
      reserveEq := fun t => by
        simp only [FeeStorageState.totalReferralFee, href', hadm']
        change s'.reservedTotal t = s1.adminFee t + s1.totalReferralFee t
        by_cases ht : t = t0
        · rw [ht, hs'_res, hcR.1 t0, hcR.2.1 t0, hcR.2.2.2.2.1, hinv.reserveEq t0]; omega
        · rw [hresOth t ht, hcR.1 t, hcR.2.1 t, hcR.2.2.2.2.2 t ht, hinv.reserveEq t]
    }
    refine ⟨hinv', fun t => ⟨hinv'.reservedNonneg t, ?_⟩⟩
    by_cases ht : t = t0
    · rw [ht, ← hcR.1 t0]; exact hs'_mono
    · rw [hresOth t ht, hcR.1 t]

/-- Arbitrarily-long trace operations preserving the router's fee reserve invariant. -/
inductive FeeStorageOp where
  | accumulateSwapFees (tok : aeneas_entrypoints_shim.Address) (referralId : Std.U64)
      (staticAmount referralAmount : Std.I128)
  | takeFeeBucket (key : swap_agg_aeneas.types.DataKey)
  | accumulateFee (key : swap_agg_aeneas.types.DataKey) (amount : Std.I128)
      (hnonneg : 0 ≤ amount.val)

noncomputable def runFeeStorageOp (s : FeeStorageState) : FeeStorageOp → Result FeeStorageState
  | .accumulateSwapFees tok id sf rf => accumulateSwapFeesStep s tok id sf rf
  | .takeFeeBucket key => do let (_, s') ← takeFeeBucketStep s key; ok s'
  | .accumulateFee key amt _ => accumulateFeeStep s key amt

noncomputable def runFeeStorageOps (s : FeeStorageState) : List FeeStorageOp → Result FeeStorageState
  | [] => ok s
  | op :: rest => do
    let s1 ← runFeeStorageOp s op
    runFeeStorageOps s1 rest

/-- **Master Multi-Step Reserve-Accounting Invariant**:
Starting from `FeeStorageState.empty` (or any state satisfying `ReserveAccountingInv`),
every finite sequence of `accumulate_swap_fees`, `take_fee_bucket`, and non-negative
`accumulate_fee` calls preserves `ReservedTotal(tok) = AdminFee(tok) + Σ_id ReferralFee(id, tok)`
and `ReservedTotal(tok) ≥ 0` for all tokens. -/
theorem runFeeStorageOps_preserves_inv (ops : List FeeStorageOp)
    (s s' : FeeStorageState) (hinv : ReserveAccountingInv s)
    (h : runFeeStorageOps s ops = ok s') :
    ReserveAccountingInv s' ∧ (∀ tok, 0 ≤ s'.reservedTotal tok) := by
  induction ops generalizing s with
  | nil =>
    simp only [runFeeStorageOps, ok.injEq] at h
    subst h
    exact ⟨hinv, hinv.reservedNonneg⟩
  | cons op rest ih =>
    unfold runFeeStorageOps at h
    obtain ⟨s1, hop, hrest⟩ := bind_eq_ok h
    have hinv1 : ReserveAccountingInv s1 := by
      unfold runFeeStorageOp at hop
      cases op with
      | accumulateSwapFees tok id sf rf =>
        exact (accumulateSwapFeesStep_preserves_inv s s1 hinv tok id sf rf hop).1
      | takeFeeBucket key =>
        obtain ⟨⟨amt, s2⟩, htake, hret⟩ := bind_eq_ok hop
        change ok s2 = ok s1 at hret
        simp only [ok.injEq] at hret; subst hret
        exact (takeFeeBucketStep_preserves_inv s s2 hinv key amt htake).1
      | accumulateFee key amt hamt =>
        exact (accumulateFeeStep_preserves_inv s s1 hinv key amt hamt hop).1
    exact ih s1 hinv1 hrest

theorem runFeeStorageOps_from_empty_preserves_inv (ops : List FeeStorageOp) (s' : FeeStorageState)
    (h : runFeeStorageOps FeeStorageState.empty ops = ok s') :
    ReserveAccountingInv s' ∧ (∀ tok, 0 ≤ s'.reservedTotal tok) :=
  runFeeStorageOps_preserves_inv ops FeeStorageState.empty s' empty_satisfies_ReserveAccountingInv h

/-! ## 3. Fee Caps, Negative/Extreme Input Rejection & Conservation (`fees.rs`) -/

/-- `set_static_fee` rejects any `fee_bps > 1000` (`FEE_CAP`, including `u32::MAX`)
with `.assertionFailure`. -/
theorem set_static_fee_rejects_above_cap (env : aeneas_entrypoints_shim.Env) (fee_bps : Std.U32)
    (hgt : 1000 < fee_bps.val) :
    swap_agg_aeneas.fees.set_static_fee env fee_bps = fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.set_static_fee swap_agg_aeneas.constants.FEE_CAP
  have hlt : 1000#u32 < fee_bps := by rw [UScalar.lt_equiv]; simp; omega
  simp [massert, hlt]

/-- `checked_protocol_fee_bps` with explicit `some p` rejects any `(referral_bps, p)`
whose true sum `referral_bps + p > 1000` (including `referral_bps > 1000`, `p > 1000`,
and `u32` wrap-around `referral_bps + p ≥ 2^32`, because it uses `saturating_add`). -/
theorem checked_protocol_fee_bps_rejects_some_above_cap
    (env : aeneas_entrypoints_shim.Env) (referral_bps p : Std.U32)
    (hgt : 1000 < referral_bps.val + p.val) :
    swap_agg_aeneas.fees.checked_protocol_fee_bps env referral_bps (some p) =
      fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.checked_protocol_fee_bps swap_agg_aeneas.constants.FEE_CAP
  simp only [core.option.Option.unwrap_or_else, bind_ok, lift]
  have hsat : 1000#u32 < core.num.U32.saturating_add referral_bps p := by
    rw [UScalar.lt_equiv]
    have hsatv : (core.num.U32.saturating_add referral_bps p).val =
        min (2^32 - 1) (referral_bps.val + p.val) := by
      simp only [core.num.U32.saturating_add, UScalar.saturating_add, UScalar.val,
        BitVec.toNat_ofNat, UScalar.max_UScalarTy_U32_eq, U32.max, U32.numBits, UScalarTy.numBits]
      exact Nat.mod_eq_of_lt (by omega)
    have h1000 : (1000#u32 : Std.U32).val = 1000 := by decide
    rw [hsatv, h1000]
    omega
  simp [massert, hsat]

/-- `checked_protocol_fee_bps` with `protocol_bps = none` falls back to
`StaticFeeBps` in instance storage and rejects whenever `referral_bps + static_bps > 1000`
(and unconditionally whenever `referral_bps > 1000`, regardless of stored `StaticFeeBps`). -/
theorem checked_protocol_fee_bps_rejects_none_above_cap
    (env : aeneas_entrypoints_shim.Env) (referral_bps : Std.U32) (o : Option Std.U32)
    (ho : hostInstanceGet Std.U32 swap_agg_aeneas.types.DataKey.StaticFeeBps = ok o)
    (hgt : 1000 < referral_bps.val + (o.getD 0#u32).val) :
    swap_agg_aeneas.fees.checked_protocol_fee_bps env referral_bps none =
      fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.checked_protocol_fee_bps swap_agg_aeneas.constants.FEE_CAP
  simp only [core.option.Option.unwrap_or_else,
    swap_agg_aeneas.fees.checked_protocol_fee_bps.closure.Insts.CoreOpsFunctionFnOnceTupleU32.call_once,
    swap_agg_aeneas.storage.static_fee_bps,
    aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.instance,
    aeneas_entrypoints_shim.Instance.get, ho, bind_ok, lift]
  have huw : core.option.Option.unwrap_or o 0#u32 = o.getD 0#u32 := by
    cases o <;> rfl
  rw [huw]
  have hsat : 1000#u32 < core.num.U32.saturating_add referral_bps (o.getD 0#u32) := by
    rw [UScalar.lt_equiv]
    have hsatv : (core.num.U32.saturating_add referral_bps (o.getD 0#u32)).val =
        min (2^32 - 1) (referral_bps.val + (o.getD 0#u32).val) := by
      simp only [core.num.U32.saturating_add, UScalar.saturating_add, UScalar.val,
        BitVec.toNat_ofNat, UScalar.max_UScalarTy_U32_eq, U32.max, U32.numBits, UScalarTy.numBits]
      exact Nat.mod_eq_of_lt (by omega)
    have h1000 : (1000#u32 : Std.U32).val = 1000 := by decide
    rw [hsatv, h1000]
    omega
  simp [massert, hsat]

/-- `fee_amount` returns `ok 0` on zero balance for any `fee_bps`. -/
theorem fee_amount_zero_balance (env : aeneas_entrypoints_shim.Env) (fee_bps : Std.U32) :
    swap_agg_aeneas.fees.fee_amount env 0#i128 fee_bps = ok 0#i128 := by
  unfold swap_agg_aeneas.fees.fee_amount swap_agg_aeneas.math.checked_mul
    common.constants.shared.BPS
  have hmul : I128.checked_mul 0#i128 (UScalar.hcast .I128 fee_bps) = some 0#i128 :=
    i128_checked_mul_some 0#i128 (UScalar.hcast .I128 fee_bps) 0#i128 (by simp)
  have hdiv : 0#i128 / 10000#i128 = ok 0#i128 :=
    i128_div_ok 0#i128 10000#i128 0#i128 (by decide) (by decide) (by decide)
  simp [lift, hmul, core.option.Option.unwrap_or_else, hdiv]

/-- `fee_amount` fails closed with `.panic` whenever `balance * fee_bps` overflows `i128`
(including `i128::MIN * fee_bps` for any `fee_bps ≥ 2` and `i128::MAX * fee_bps` for `fee_bps ≥ 2`). -/
theorem fee_amount_overflow_fails (env : aeneas_entrypoints_shim.Env)
    (balance : Std.I128) (fee_bps : Std.U32)
    (hout : balance.val * fee_bps.val < -2^127 ∨ 2^127 ≤ balance.val * fee_bps.val) :
    swap_agg_aeneas.fees.fee_amount env balance fee_bps = fail .panic := by
  unfold swap_agg_aeneas.fees.fee_amount
  have hcast : (UScalar.hcast .I128 fee_bps).val = (fee_bps.val : Int) := u32_hcast_i128_val fee_bps
  have hfail : swap_agg_aeneas.math.checked_mul env balance (UScalar.hcast .I128 fee_bps) =
      fail .panic := by
    apply checked_mul_overflow_fails
    simpa [hcast] using hout
  simp [lift, hfail]

/-- `fee_amount` never returns a positive fee on a non-positive balance (when it does not overflow). -/
theorem fee_amount_nonpos_balance (env : aeneas_entrypoints_shim.Env)
    (balance f : Std.I128) (fee_bps : Std.U32)
    (hnp : balance.val ≤ 0)
    (h : swap_agg_aeneas.fees.fee_amount env balance fee_bps = ok f) :
    f.val ≤ 0 := by
  unfold swap_agg_aeneas.fees.fee_amount common.constants.shared.BPS at h
  simp only [lift, bind_ok] at h
  obtain ⟨prod, hmul, hdiv⟩ := bind_eq_ok h
  have hprod : prod.val = balance.val * fee_bps.val := by
    rw [checked_mul_eq_ok env balance _ prod hmul, u32_hcast_i128_val]
  have hpnp : prod.val ≤ 0 := by
    rw [hprod]
    exact mul_nonpos_of_nonpos_of_nonneg hnp (Int.natCast_nonneg fee_bps.val)
  obtain ⟨q, hq, hqv, _⟩ := IScalar.div_bv_spec (x := prod) (y := 10000#i128)
    (by decide) (by have h10 : (10000#i128 : Std.I128).val = 10000 := rfl; omega)
  rw [hq] at hdiv
  simp only [ok.injEq] at hdiv
  subst hdiv
  have hqval : q.val = Int.tdiv prod.val 10000 := by simpa using hqv
  rw [hqval]
  have hneg := Int.neg_tdiv prod.val 10000
  have hediv := Int.tdiv_eq_ediv_of_nonneg (a := -prod.val) (b := 10000) (by omega)
  have hdiv_nn : 0 ≤ (-prod.val) / 10000 := Int.ediv_nonneg (by omega) (by decide)
  omega

/-- `fee_amounts` neutralizes every non-positive amount (all `< 0` and `i128::MIN`) to `(0, 0)`. -/
theorem fee_amounts_rejects_neg_and_i128_min (env : aeneas_entrypoints_shim.Env)
    (amount : Std.I128) (referral_id : Std.U64) (hle : amount.val ≤ 0) :
    swap_agg_aeneas.fees.fee_amounts env amount referral_id = ok (0#i128, 0#i128) :=
  fee_amounts_zero_when_nonpos env amount referral_id hle

/-- `fee_amounts` fails closed with `.assertionFailure` whenever an active referral has
combined fee bps exceeding `FEE_CAP` (`1000`). -/
theorem fee_amounts_rejects_cap_exceeded (env : aeneas_entrypoints_shim.Env)
    (amount : Std.I128) (referral_id : Std.U64)
    (cfg : swap_aggregator_interface.ReferralConfig)
    (hpos : 0 < amount.val) (hnz : referral_id ≠ 0#u64)
    (hload : swap_agg_aeneas.storage.try_load_referral env referral_id = ok (some cfg))
    (hact : cfg.active = true)
    (hcap : swap_agg_aeneas.fees.checked_protocol_fee_bps env cfg.fee_bps cfg.protocol_fee_bps =
      fail .assertionFailure) :
    swap_agg_aeneas.fees.fee_amounts env amount referral_id = fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.fee_amounts
  have hnle : ¬ (amount ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
  simp [hnz, hnle, hload, core.option.Option.filter,
    swap_agg_aeneas.fees.fee_amounts.closure.Insts.CoreOpsFunctionFnOnceTupleShared0ReferralConfigBool.call_once,
    hact, hcap]

/-- `fee_amounts` fails closed with `.panic` whenever computing either fee overflows `i128`. -/
theorem fee_amounts_rejects_overflow (env : aeneas_entrypoints_shim.Env)
    (amount : Std.I128) (referral_id : Std.U64)
    (cfg : swap_aggregator_interface.ReferralConfig) (sbps : Std.U32)
    (hpos : 0 < amount.val) (hnz : referral_id ≠ 0#u64)
    (hload : swap_agg_aeneas.storage.try_load_referral env referral_id = ok (some cfg))
    (hact : cfg.active = true)
    (hcap : swap_agg_aeneas.fees.checked_protocol_fee_bps env cfg.fee_bps cfg.protocol_fee_bps =
      ok sbps)
    (hover : 2^127 ≤ amount.val * sbps.val ∨ 2^127 ≤ amount.val * cfg.fee_bps.val) :
    swap_agg_aeneas.fees.fee_amounts env amount referral_id = fail .panic := by
  unfold swap_agg_aeneas.fees.fee_amounts
  have hnle : ¬ (amount ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
  simp only [hnz, ↓reduceIte, hnle, hload, bind_ok, core.option.Option.filter,
    swap_agg_aeneas.fees.fee_amounts.closure.Insts.CoreOpsFunctionFnOnceTupleShared0ReferralConfigBool.call_once,
    hact, hcap]
  rcases hover with hs_over | hr_over
  · have hfs : swap_agg_aeneas.fees.fee_amount env amount sbps = fail .panic :=
      fee_amount_overflow_fails env amount sbps (Or.inr hs_over)
    simp [hfs]
  · have hfr : swap_agg_aeneas.fees.fee_amount env amount cfg.fee_bps = fail .panic :=
      fee_amount_overflow_fails env amount cfg.fee_bps (Or.inr hr_over)
    rcases (by
        by_cases h1 : amount.val * sbps.val < 2^127
        · have h1' : -2^127 ≤ amount.val * sbps.val := by
            have : 0 ≤ amount.val * sbps.val := mul_nonneg (by omega) (Int.natCast_nonneg _)
            omega
          have ⟨p, hp, _⟩ := (checked_mul_ok_iff env amount (UScalar.hcast .I128 sbps)).mpr
            (by rw [u32_hcast_i128_val]; exact ⟨h1', h1⟩)
          have hpnn : 0 ≤ p.val := by
            have := checked_mul_eq_ok env amount _ p hp
            rw [u32_hcast_i128_val] at this
            have : 0 ≤ amount.val * sbps.val := mul_nonneg (by omega) (Int.natCast_nonneg _)
            omega
          obtain ⟨q, hq, _, _⟩ := IScalar.div_bv_spec (x := p) (y := 10000#i128)
            (by decide) (by have h10 : (10000#i128 : Std.I128).val = 10000 := rfl; omega)
          exact Or.inl ⟨q, by unfold swap_agg_aeneas.fees.fee_amount common.constants.shared.BPS; simp [lift, hp, hq]⟩
        · exact Or.inr (fee_amount_overflow_fails env amount sbps (Or.inr (by omega))) :
        (∃ q, swap_agg_aeneas.fees.fee_amount env amount sbps = ok q) ∨
        swap_agg_aeneas.fees.fee_amount env amount sbps = fail .panic) with ⟨q, hq⟩ | hfail
    · simp [hq, hfr]
    · simp [hfail]

/-- `apply_fees_on_token` is a complete no-op `(0, 0)` whenever the vault's token balance
is non-positive (including negative balances and `i128::MIN`). -/
theorem apply_fees_on_token_nonpos_vault_noop (env : aeneas_entrypoints_shim.Env)
    (vault : swap_agg_aeneas.vault.Vault) (token : aeneas_entrypoints_shim.Address)
    (referral_id : Std.U64) (hle : (vaultBal vault token).val ≤ 0) :
    swap_agg_aeneas.fees.apply_fees_on_token env vault token referral_id =
      ok ((0#i128, 0#i128), vault) := by
  unfold swap_agg_aeneas.fees.apply_fees_on_token
  have hadd0 : swap_agg_aeneas.math.checked_add env 0#i128 0#i128 = ok 0#i128 := by
    unfold swap_agg_aeneas.math.checked_add
    simp [lift, i128_checked_add_some 0#i128 0#i128 0#i128 (by decide),
      core.option.Option.unwrap_or_else]
  simp [vault_balance_of_eq, fee_amounts_zero_when_nonpos env _ referral_id hle, hadd0]

/-- **Total Fee ≤ 10% Conservation for `apply_fees_on_token`**:
Whenever `apply_fees_on_token env vault token referral_id = ok ((sf, rf), vault')` with
`0 ≤ vaultBal vault token`:
- `0 ≤ sf`, `0 ≤ rf`,
- `sf + rf ≤ (vaultBal vault token) / 10` (10% cap conservation!),
- `(vaultBal vault' token) + sf + rf = (vaultBal vault token)`,
- other token balances and all lifetime `credited` totals are preserved. -/
theorem apply_fees_on_token_ten_percent_conservation
    (env : aeneas_entrypoints_shim.Env)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (sf rf : Std.I128)
    (hgross : 0 ≤ (vaultBal vault token).val)
    (h : swap_agg_aeneas.fees.apply_fees_on_token env vault token referral_id =
      ok ((sf, rf), vault')) :
    0 ≤ sf.val ∧ 0 ≤ rf.val ∧
    sf.val + rf.val ≤ (vaultBal vault token).val / 10 ∧
    (vaultBal vault' token).val + sf.val + rf.val = (vaultBal vault token).val ∧
    (∀ t, t ≠ token → vaultBal vault' t = vaultBal vault t) ∧
    (∀ t, vaultCred vault' t = vaultCred vault t) := by
  have hcons := apply_fees_on_token_conserves_balance env vault vault' token referral_id sf rf hgross h
  unfold swap_agg_aeneas.fees.apply_fees_on_token at h
  simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨⟨sf', rf'⟩, hfa, h⟩ := bind_eq_ok h
  obtain ⟨tot, htot, h⟩ := bind_eq_ok h
  have ⟨hsf0, hrf0, hnp, hpos⟩ := fee_amounts_bounds env (vaultBal vault token) sf' rf' referral_id hfa
  have hsf_eq : sf = sf' ∧ rf = rf' := by
    by_cases hnz : tot = 0#i128
    · simp only [hnz, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, ok.injEq,
        Prod.mk.injEq] at h
      exact ⟨h.1.1.symm, h.1.2.symm⟩
    · simp only [bne_iff_ne.mpr hnz, ↓reduceIte] at h
      obtain ⟨v1, _, h⟩ := bind_eq_ok h
      obtain ⟨_, _, hret⟩ := bind_eq_ok h
      simp only [ok.injEq, Prod.mk.injEq] at hret
      exact ⟨hret.1.1.symm, hret.1.2.symm⟩
  obtain ⟨rfl, rfl⟩ := hsf_eq
  have hten : sf.val + rf.val ≤ (vaultBal vault token).val / 10 := by
    by_cases hp : 0 < (vaultBal vault token).val
    · exact (hpos hp).1
    · have := hnp (by omega); have h0 : (vaultBal vault token).val = 0 := by omega
      simp [h0, this]
  exact ⟨hcons.1, hcons.2.1, hten, hcons.2.2.2.1, hcons.2.2.2.2.1, hcons.2.2.2.2.2⟩

/-- `apply_fees_on_token` fails closed whenever `fee_amounts` fails (e.g. `FEE_CAP`
exceeded or multiplication overflow). -/
theorem apply_fees_on_token_fails_on_fee_error (env : aeneas_entrypoints_shim.Env)
    (vault : swap_agg_aeneas.vault.Vault) (token : aeneas_entrypoints_shim.Address)
    (referral_id : Std.U64) (e : Error)
    (hfail : swap_agg_aeneas.fees.fee_amounts env (vaultBal vault token) referral_id = fail e) :
    swap_agg_aeneas.fees.apply_fees_on_token env vault token referral_id = fail e := by
  unfold swap_agg_aeneas.fees.apply_fees_on_token
  simp [vault_balance_of_eq, hfail]

/-- **End-to-End Fee + Storage Reserve Preservation (`apply_fees_on_token`)**:
Whenever `apply_fees_on_token () vault token referral_id = ok ((sf, rf), vault')`
and `HostMatchesFeeStorage s` with `ReserveAccountingInv s`:
- the storage fee accumulation step `accumulateSwapFeesStep s token referral_id sf rf`
  succeeds with `s'` preserving `ReserveAccountingInv s'`,
- `s'.reservedTotal token = s.reservedTotal token + sf + rf ≥ s.reservedTotal token ≥ 0`,
- and `vaultBal vault' token + sf + rf = vaultBal vault token`. -/
theorem apply_fees_on_token_preserves_reserves
    (s : FeeStorageState) (hmatch : HostMatchesFeeStorage s) (hinv : ReserveAccountingInv s)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (sf rf : Std.I128)
    (hgross : 0 ≤ (vaultBal vault token).val)
    (h : swap_agg_aeneas.fees.apply_fees_on_token () vault token referral_id =
      ok ((sf, rf), vault')) :
    ∃ s',
      accumulateSwapFeesStep s token referral_id sf rf = ok s' ∧
      ReserveAccountingInv s' ∧
      s'.reservedTotal token = s.reservedTotal token + sf.val + rf.val ∧
      s.reservedTotal token ≤ s'.reservedTotal token ∧
      (vaultBal vault' token).val + sf.val + rf.val = (vaultBal vault token).val := by
  have hcons := apply_fees_on_token_ten_percent_conservation () vault vault' token referral_id
    sf rf hgross h
  unfold swap_agg_aeneas.fees.apply_fees_on_token at h
  simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨⟨sf', rf'⟩, hfa, h⟩ := bind_eq_ok h
  obtain ⟨tot, htot, h⟩ := bind_eq_ok h
  have htotv := checked_add_eq_ok () sf' rf' tot htot
  by_cases hnz : tot = 0#i128
  · simp only [hnz, bne_self_eq_false, Bool.false_eq_true, ↓reduceIte, ok.injEq,
      Prod.mk.injEq] at h
    obtain ⟨⟨hsf_eq, hrf_eq⟩, rfl⟩ := h
    subst hsf_eq; subst hrf_eq
    have hsf0 : sf' = 0#i128 := IScalar.eq_of_val_eq (by
      have : tot.val = 0 := by rw [hnz]; rfl
      have h0 : (0#i128 : Std.I128).val = 0 := by decide
      omega)
    have hrf0 : rf' = 0#i128 := IScalar.eq_of_val_eq (by
      have : tot.val = 0 := by rw [hnz]; rfl
      have h0 : (0#i128 : Std.I128).val = 0 := by decide
      omega)
    subst hsf0 hrf0
    have hstep0 : accumulateSwapFeesStep s token referral_id 0#i128 0#i128 = ok s := by
      unfold accumulateSwapFeesStep reserveStep
      simp [massert]
    refine ⟨s, hstep0, hinv, by simp, le_rfl, hcons.2.2.2.1⟩
  · simp only [bne_iff_ne.mpr hnz, ↓reduceIte] at h
    obtain ⟨v1, hwd, h⟩ := bind_eq_ok h
    obtain ⟨_, hacc, hret⟩ := bind_eq_ok h
    simp only [ok.injEq, Prod.mk.injEq] at hret
    obtain ⟨⟨hsf_eq, hrf_eq⟩, rfl⟩ := hret
    subst hsf_eq; subst hrf_eq
    rw [accumulate_swap_fees_corresponds s hmatch token referral_id sf' rf'] at hacc
    unfold eraseResult at hacc
    obtain ⟨s', hs', _⟩ := bind_eq_ok hacc
    obtain ⟨hinv', _, hmono, hres_eq, _, _, _⟩ :=
      accumulateSwapFeesStep_preserves_inv s s' hinv token referral_id sf' rf' hs'
    have hres_exact : s'.reservedTotal token = s.reservedTotal token + sf'.val + rf'.val := by
      rw [hres_eq]
      by_cases hsf0 : 0 < sf'.val <;> by_cases hrf0 : 0 < rf'.val <;>
        simp [hsf0, hrf0] <;> omega
    exact ⟨s', hs', hinv', hres_exact, hmono, hcons.2.2.2.1⟩

/-- `accrue_fixed_output_fees` fails closed with `.panic` whenever `static_fee + referral_fee`
overflows `i128` (including `i128::MIN + (-1)` and `i128::MAX + 1`). -/
theorem accrue_fixed_output_fees_rejects_overflow_fees
    (env : aeneas_entrypoints_shim.Env) (vault : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (payout sf rf : Std.I128)
    (hover : sf.val + rf.val < -2^127 ∨ 2^127 ≤ sf.val + rf.val) :
    swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) =
      fail .panic := by
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees
  simp [checked_add_overflow_fails env sf rf hover]

/-- `accrue_fixed_output_fees` fails closed with `.integerOverflow` whenever
`vaultBal vault token - payout` overflows `i128` (e.g. `payout = i128::MIN` on `vaultBal ≥ 0`). -/
theorem accrue_fixed_output_fees_rejects_sub_overflow
    (env : aeneas_entrypoints_shim.Env) (vault : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (payout sf rf cfg : Std.I128)
    (hcfg : swap_agg_aeneas.math.checked_add env sf rf = ok cfg)
    (hover : (vaultBal vault token).val - payout.val < -2^127 ∨
      2^127 ≤ (vaultBal vault token).val - payout.val) :
    swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) =
      fail .integerOverflow := by
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees
  have hsub : vaultBal vault token - payout = fail .integerOverflow := by
    have hopt := IScalar.tryMkOpt_eq .I128 ((vaultBal vault token).val - payout.val)
    cases ho : IScalar.tryMkOpt .I128 ((vaultBal vault token).val - payout.val) with
    | none =>
      change IScalar.tryMk .I128 ((vaultBal vault token).val - payout.val) = fail .integerOverflow
      simp [IScalar.tryMk, ho, Result.ofOption]
    | some z =>
      rw [ho] at hopt
      have hzb := i128_bounds z
      exfalso; omega
  change (do
      let configured_fees ← swap_agg_aeneas.math.checked_add env sf rf
      let i ← vault.balance_of token
      let revenue ← i - payout
      massert ¬revenue < configured_fees
      let protocol_revenue ← revenue - rf
      let vault1 ← vault.withdraw token revenue
      swap_agg_aeneas.storage.accumulate_swap_fees env token referral_id protocol_revenue rf
      ok ((protocol_revenue, rf), vault1)) = fail .integerOverflow
  simp [hcfg, vault_balance_of_eq, hsub]

/-- `accrue_fixed_output_fees` fails closed with `.assertionFailure` whenever
`revenue = vaultBal - payout < sf + rf` (slippage exceeded). -/
theorem accrue_fixed_output_fees_rejects_slippage
    (env : aeneas_entrypoints_shim.Env) (vault : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (payout sf rf cfg rev : Std.I128)
    (hcfg : swap_agg_aeneas.math.checked_add env sf rf = ok cfg)
    (hrev : vaultBal vault token - payout = ok rev)
    (hslip : rev.val < cfg.val) :
    swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) =
      fail .assertionFailure := by
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees
  have hnotle : ¬ (cfg.val ≤ rev.val) := by omega
  simp [hcfg, vault_balance_of_eq, hrev, massert, hnotle]

/-- `accrue_fixed_output_fees` can NEVER succeed when `vaultBal < payout`
(even if negative `(sf, rf)` were supplied, because `Vault.withdraw` rejects negative
`revenue = vaultBal - payout`). -/
theorem accrue_fixed_output_fees_rejects_neg_revenue
    (env : aeneas_entrypoints_shim.Env) (vault : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (payout sf rf : Std.I128)
    (hlt : (vaultBal vault token).val < payout.val) :
    ∀ res, swap_agg_aeneas.fees.accrue_fixed_output_fees env vault token referral_id payout (sf, rf) ≠
      ok res := by
  intro ⟨⟨prev, rfee⟩, v'⟩ h
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨rev, hrev, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨v1, hwd, _⟩ := bind_eq_ok h
  have hrv := i128_sub_eq_ok hrev
  have ⟨hrev0, _⟩ := vault_withdraw_spec vault v1 token rev hwd
  omega

/-- **End-to-End Fixed-Output Fee Conservation & Reserve Preservation**:
Whenever `accrue_fixed_output_fees () vault token referral_id payout (sf, rf)` succeeds
with non-negative configured fees `0 ≤ sf, 0 ≤ rf` and `HostMatchesFeeStorage s` +
`ReserveAccountingInv s`:
- `0 ≤ proto_rev`, `0 ≤ ref_fee`, `payout ≤ vaultBal`,
- `payout + proto_rev + ref_fee = vaultBal` and `vaultBal' = payout`,
- `accumulateSwapFeesStep s token referral_id proto_rev ref_fee` preserves
  `ReserveAccountingInv s'` with `s'.reservedTotal token = s.reservedTotal token + proto_rev + ref_fee`. -/
theorem accrue_fixed_output_fees_conservation_and_reserves
    (s : FeeStorageState) (hmatch : HostMatchesFeeStorage s) (hinv : ReserveAccountingInv s)
    (vault vault' : swap_agg_aeneas.vault.Vault)
    (token : aeneas_entrypoints_shim.Address) (referral_id : Std.U64)
    (payout sf rf proto_rev ref_fee : Std.I128)
    (hsf : 0 ≤ sf.val) (hrf : 0 ≤ rf.val)
    (h : swap_agg_aeneas.fees.accrue_fixed_output_fees () vault token referral_id payout (sf, rf) =
      ok ((proto_rev, ref_fee), vault')) :
    0 ≤ proto_rev.val ∧ 0 ≤ ref_fee.val ∧
    payout.val ≤ (vaultBal vault token).val ∧
    payout.val + proto_rev.val + ref_fee.val = (vaultBal vault token).val ∧
    (vaultBal vault' token).val = payout.val ∧
    ∃ s',
      accumulateSwapFeesStep s token referral_id proto_rev ref_fee = ok s' ∧
      ReserveAccountingInv s' ∧
      s'.reservedTotal token = s.reservedTotal token + proto_rev.val + ref_fee.val ∧
      s.reservedTotal token ≤ s'.reservedTotal token := by
  have hspec := accrue_fixed_output_fees_spec () vault vault' token referral_id
    payout sf rf proto_rev ref_fee h
  have hprev0 : 0 ≤ proto_rev.val := by omega
  have href0 : 0 ≤ ref_fee.val := by rw [hspec.1]; exact hrf
  have hpayout_le : payout.val ≤ (vaultBal vault token).val := by omega
  unfold swap_agg_aeneas.fees.accrue_fixed_output_fees at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  simp only [vault_balance_of_eq, bind_ok] at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨proto_rev', hacc, hret⟩ := bind_eq_ok h
  simp only [ok.injEq, Prod.mk.injEq] at hret
  obtain ⟨⟨hpr_eq, hrf_eq⟩, rfl⟩ := hret
  rw [hpr_eq, hrf_eq] at hacc
  rw [accumulate_swap_fees_corresponds s hmatch token referral_id proto_rev ref_fee] at hacc
  unfold eraseResult at hacc
  obtain ⟨s', hs', _⟩ := bind_eq_ok hacc
  obtain ⟨hinv', _, hmono, hres_eq, _, _, _⟩ :=
    accumulateSwapFeesStep_preserves_inv s s' hinv token referral_id proto_rev ref_fee hs'
  have hres_exact : s'.reservedTotal token = s.reservedTotal token + proto_rev.val + ref_fee.val := by
    rw [hres_eq]
    by_cases h1 : 0 < proto_rev.val <;> by_cases h2 : 0 < ref_fee.val <;>
      simp [h1, h2] <;> omega
  exact ⟨hprev0, href0, hpayout_le, hspec.2.2.2.1, hspec.2.2.2.2.1,
    s', hs', hinv', hres_exact, hmono⟩

/-! ## 4. Concrete Non-Vacuity Witnesses -/

/-- Concrete wide `I256`-fallback witness for `scale_amount`:
`(2^80) * (2^80) / (2^100 + 1)`: intermediate `i128` product `2^160` overflows `2^127`,
so `scale_amount` takes the `I256` fallback and returns exact floor `2^60 - 1` and
exact ceil `2^60`. -/
theorem scale_amount_wide_fallback_nonvacuous :
    let a : Std.I128 := 1208925819614629174706176#i128       -- 2^80
    let n : Std.I128 := 1208925819614629174706176#i128       -- 2^80
    let d : Std.I128 := 1267650600228229401496703205377#i128 -- 2^100 + 1
    swap_agg_aeneas.math.scale_amount () a n d .Floor =
      ok 1152921504606846975#i128 ∧  -- 2^60 - 1
    swap_agg_aeneas.math.scale_amount () a n d .Ceil =
      ok 1152921504606846976#i128    -- 2^60
    := by
  dsimp
  constructor
  · obtain ⟨r, hr⟩ := (scale_amount_ok_iff () 1208925819614629174706176#i128
      1208925819614629174706176#i128 1267650600228229401496703205377#i128 .Floor).mpr
      ⟨by decide, by decide, by decide, by decide⟩
    have ⟨_, _, _, _, _, hval⟩ := scale_amount_floor_spec () 1208925819614629174706176#i128
      1208925819614629174706176#i128 1267650600228229401496703205377#i128 r hr
    have hreq : r = 1152921504606846975#i128 := IScalar.eq_of_val_eq (by rw [hval]; decide)
    rwa [hreq] at hr
  · obtain ⟨r, hr⟩ := (scale_amount_ok_iff () 1208925819614629174706176#i128
      1208925819614629174706176#i128 1267650600228229401496703205377#i128 .Ceil).mpr
      ⟨by decide, by decide, by decide, by decide⟩
    have ⟨_, _, _, _, _, hval⟩ := scale_amount_ceil_spec () 1208925819614629174706176#i128
      1208925819614629174706176#i128 1267650600228229401496703205377#i128 r hr
    have hreq : r = 1152921504606846976#i128 := IScalar.eq_of_val_eq (by rw [hval]; decide)
    rwa [hreq] at hr

private theorem checked_add_val_ok (a b c : Std.I128) (h : a.val + b.val = c.val) :
    swap_agg_aeneas.math.checked_add () a b = ok c := by
  have hb := i128_bounds c
  obtain ⟨r, hr, hrv⟩ := (checked_add_ok_iff () a b).mpr (by omega)
  have hrc : r = c := IScalar.eq_of_val_eq (by omega)
  rwa [hrc] at hr

private theorem readI128_empty (k : swap_agg_aeneas.types.DataKey) :
    FeeStorageState.empty.readI128 k = 0#i128 := rfl

private theorem readI128_set_other (s : FeeStorageState)
    (k k' : swap_agg_aeneas.types.DataKey) (v : Std.I128) (hne : k' ≠ k) :
    (s.set k v).readI128 k' = s.readI128 k' := by
  simp [FeeStorageState.readI128, FeeStorageState.set, hne]

private theorem creditBucketStep_val_ok (s : FeeStorageState) (key : swap_agg_aeneas.types.DataKey)
    (cur amt next : Std.I128) (hcur : s.readI128 key = cur)
    (hadd : cur.val + amt.val = next.val) :
    creditBucketStep s key amt = ok (s.set key next) := by
  unfold creditBucketStep
  simp only [hcur, checked_add_val_ok cur amt next hadd, bind_ok]

private theorem reserveStep_pos_val_ok (s : FeeStorageState)
    (tok : aeneas_entrypoints_shim.Address) (cur amt next : Std.I128)
    (hpos : 0 < amt.val) (hcur : s.readI128 (.ReservedTotal tok) = cur)
    (hadd : cur.val + amt.val = next.val) :
    reserveStep s tok amt = ok (s.set (.ReservedTotal tok) next) := by
  unfold reserveStep
  have hnneg : ¬ (amt < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have hnz : amt ≠ 0#i128 := fun h => by
    have hv : amt.val = 0 := (by rw [h]; decide)
    omega
  simp only [massert, hnneg, not_false_eq_true, ↓reduceIte, bind_ok, hnz, hcur,
    checked_add_val_ok cur amt next hadd]

/-- Concrete multi-step witness for `FeeStorageState` + `ReserveAccountingInv`:
1. Swap 1 accrues `static = 30, referral(id=1) = 20` on token `7` (`ReservedTotal = 50`).
2. Swap 2 accrues `static = 15, referral(id=2) = 25` on token `7` (`ReservedTotal = 90`).
3. Claiming `AdminFee(7)` releases `45`, leaving `ReservedTotal(7) = 45 = 0 + (20 + 25)`. -/
theorem reserve_accounting_trace_nonvacuous :
    ∃ s1 s2 s3,
      accumulateSwapFeesStep FeeStorageState.empty 7 1#u64 30#i128 20#i128 = ok s1 ∧
      accumulateSwapFeesStep s1 7 2#u64 15#i128 25#i128 = ok s2 ∧
      takeFeeBucketStep s2 (.AdminFee 7) = ok (45#i128, s3) ∧
      ReserveAccountingInv s3 ∧
      s1.reservedTotal 7 = 50 ∧
      s2.reservedTotal 7 = 90 ∧
      s3.reservedTotal 7 = 45 := by
  have hneRA1 : swap_agg_aeneas.types.DataKey.ReferralFee 1#u64 7 ≠ .AdminFee 7 := by
    intro h; cases h
  have hneTA : swap_agg_aeneas.types.DataKey.ReservedTotal 7 ≠ .AdminFee 7 := by
    intro h; cases h
  have hneTR1 : swap_agg_aeneas.types.DataKey.ReservedTotal 7 ≠ .ReferralFee 1#u64 7 := by
    intro h; cases h
  have hneRA2 : swap_agg_aeneas.types.DataKey.ReferralFee 2#u64 7 ≠ .AdminFee 7 := by
    intro h; cases h
  have hneTR2 : swap_agg_aeneas.types.DataKey.ReservedTotal 7 ≠ .ReferralFee 2#u64 7 := by
    intro h; cases h
  have hneR2R1 : swap_agg_aeneas.types.DataKey.ReferralFee 2#u64 7 ≠ .ReferralFee 1#u64 7 := by
    intro h; cases h
  let s1a := FeeStorageState.empty.set (.AdminFee 7) 30#i128
  let s1b := s1a.set (.ReferralFee 1#u64 7) 20#i128
  let s1 : FeeStorageState := s1b.set (.ReservedTotal 7) 50#i128
  have h1_c1 : creditBucketStep FeeStorageState.empty (.AdminFee 7) 30#i128 = ok s1a :=
    creditBucketStep_val_ok FeeStorageState.empty (.AdminFee 7) 0#i128 30#i128 30#i128
      (readI128_empty _) (by decide)
  have h1_r1 : s1a.readI128 (.ReferralFee 1#u64 7) = 0#i128 := by
    rw [readI128_set_other _ _ _ _ hneRA1, readI128_empty]
  have h1_c2 : creditBucketStep s1a (.ReferralFee 1#u64 7) 20#i128 = ok s1b :=
    creditBucketStep_val_ok s1a (.ReferralFee 1#u64 7) 0#i128 20#i128 20#i128 h1_r1 (by decide)
  have h1_r2 : s1b.readI128 (.ReservedTotal 7) = 0#i128 := by
    rw [readI128_set_other _ _ _ _ hneTR1, readI128_set_other _ _ _ _ hneTA, readI128_empty]
  have h1_res : reserveStep s1b 7 50#i128 = ok s1 :=
    reserveStep_pos_val_ok s1b 7 0#i128 50#i128 50#i128 (by decide) h1_r2 (by decide)
  have hs1 : accumulateSwapFeesStep FeeStorageState.empty 7 1#u64 30#i128 20#i128 = ok s1 := by
    unfold accumulateSwapFeesStep
    simp only [show (30#i128 : Std.I128) > 0#i128 from by decide,
      show (20#i128 : Std.I128) > 0#i128 from by decide, ↓reduceIte,
      h1_c1, checked_add_val_ok 0#i128 30#i128 30#i128 (by decide),
      h1_c2, checked_add_val_ok 30#i128 20#i128 50#i128 (by decide),
      h1_res, bind_ok]
  let s2a := s1.set (.AdminFee 7) 45#i128
  let s2b := s2a.set (.ReferralFee 2#u64 7) 25#i128
  let s2 : FeeStorageState := s2b.set (.ReservedTotal 7) 90#i128
  have hs1_adm : s1.readI128 (.AdminFee 7) = 30#i128 := by
    simp [s1, s1b, s1a, FeeStorageState.readI128, FeeStorageState.set, hneRA1.symm, hneTA.symm]
  have hs1_ref2 : s1.readI128 (.ReferralFee 2#u64 7) = 0#i128 := by
    simp [s1, s1b, s1a, FeeStorageState.empty, FeeStorageState.readI128, FeeStorageState.set,
      hneR2R1, hneRA2]
  have hs1_res : s1.readI128 (.ReservedTotal 7) = 50#i128 := by
    simp [s1, FeeStorageState.readI128, FeeStorageState.set]
  have h2_c1 : creditBucketStep s1 (.AdminFee 7) 15#i128 = ok s2a :=
    creditBucketStep_val_ok s1 (.AdminFee 7) 30#i128 15#i128 45#i128 hs1_adm (by decide)
  have h2_r1 : s2a.readI128 (.ReferralFee 2#u64 7) = 0#i128 := by
    rw [readI128_set_other _ _ _ _ hneRA2, hs1_ref2]
  have h2_c2 : creditBucketStep s2a (.ReferralFee 2#u64 7) 25#i128 = ok s2b :=
    creditBucketStep_val_ok s2a (.ReferralFee 2#u64 7) 0#i128 25#i128 25#i128 h2_r1 (by decide)
  have h2_r2 : s2b.readI128 (.ReservedTotal 7) = 50#i128 := by
    rw [readI128_set_other _ _ _ _ hneTR2, readI128_set_other _ _ _ _ hneTA, hs1_res]
  have h2_res : reserveStep s2b 7 40#i128 = ok s2 :=
    reserveStep_pos_val_ok s2b 7 50#i128 40#i128 90#i128 (by decide) h2_r2 (by decide)
  have hs2 : accumulateSwapFeesStep s1 7 2#u64 15#i128 25#i128 = ok s2 := by
    unfold accumulateSwapFeesStep
    simp only [show (15#i128 : Std.I128) > 0#i128 from by decide,
      show (25#i128 : Std.I128) > 0#i128 from by decide, ↓reduceIte,
      h2_c1, checked_add_val_ok 0#i128 15#i128 15#i128 (by decide),
      h2_c2, checked_add_val_ok 15#i128 25#i128 40#i128 (by decide),
      h2_res, bind_ok]
  have ⟨hinv1, _, _, h1_res, _, _, _⟩ :=
    accumulateSwapFeesStep_preserves_inv FeeStorageState.empty s1
      empty_satisfies_ReserveAccountingInv 7 1#u64 30#i128 20#i128 hs1
  have ⟨hinv2, _, _, h2_res, h2_adm, _, _⟩ :=
    accumulateSwapFeesStep_preserves_inv s1 s2 hinv1 7 2#u64 15#i128 25#i128 hs2
  have hs2_adm45 : s2.readI128 (.AdminFee 7) = 45#i128 := by
    simp [s2, s2b, s2a, FeeStorageState.readI128, FeeStorageState.set, hneRA2.symm, hneTA.symm]
  obtain ⟨s3, hs3, hinv3, _⟩ := takeFeeBucketStep_never_underflows s2 hinv2 (.AdminFee 7)
    ⟨7, Or.inl rfl⟩
  rw [hs2_adm45] at hs3
  have hs1_res_val : s1.reservedTotal 7 = 50 := by
    rw [h1_res]; simp [FeeStorageState.empty, FeeStorageState.reservedTotal, FeeStorageState.readVal]
  have hs2_res_val : s2.reservedTotal 7 = 90 := by
    rw [h2_res, hs1_res_val]; simp
  have hs3_res_val : s3.reservedTotal 7 = 45 := by
    unfold takeFeeBucketStep at hs3
    simp only [hs2_adm45, show (45#i128 : Std.I128) > 0#i128 from by decide,
      ↓reduceIte, bucketTokenPure, bind_ok] at hs3
    obtain ⟨s3', hrel, hret⟩ := bind_eq_ok hs3
    simp only [ok.injEq, Prod.mk.injEq] at hret
    obtain ⟨_, rfl⟩ := hret
    have ⟨_, _, hrel_val, _⟩ := releaseStep_spec hrel
    have hrem : (s2.remove (.AdminFee 7)).reservedTotal 7 = 90 := by
      unfold FeeStorageState.reservedTotal
      rw [FeeStorageState.readVal_remove_other _ _ _ hneTA]
      exact hs2_res_val
    rw [hrel_val, hrem]
    decide
  exact ⟨s1, s2, s3, hs1, hs2, hs3, hinv3, hs1_res_val, hs2_res_val, hs3_res_val⟩

end EntrypointsAeneas.Proofs.SwapAggregatorReserves
