/-
Formal security proofs directly against the Aeneas-extracted production
`contracts/pool/src/ops/{flash,market}.rs` and `common/src/types/pool.rs`:

- Exact half-up `I256`-backed fixed-point arithmetic (`mul_div_half_up`) bridged
  through `SorobanLeanAeneas.HostBridge.I256` (`SorobanLean.Host.Math.i256_*`).
- Flash-loan fee bounds (`0 ≤ fee ≤ amount`, 1-stroop floor when `fee_bps > 0`).
- Flash-loan `terms` exact balance reconciliation:
  `total_repayment = amount + fee`,
  `balance_after_payout = pre_balance - amount`,
  `balance_after_repayment = pre_balance + fee`,
  `balance_after_payout + total_repayment = balance_after_repayment`.
- Flash-loan `require_balance`, `collect_repayment` (allowance + post-repayment
  balance equality), `prepare` (`0 < amount`, `is_flashloanable`, `amount ≤ cash`),
  and end-to-end `ops::flash::apply` lifecycle invariants.
- `InterestRateModel::verify` and `MarketParamsRaw::verify` parameter bounds
  (`asset_decimals ≤ 18`, flashloanable decimals `≥ 3`, rate/slope caps,
  utilization monotonicity `0 < mid < optimal < RAY`, `optimal ≤ max ≤ RAY`,
  `reserve_factor < 10000`, `flashloan_fee ≤ 500`).
- `ops::market::create` (duplicate-market rejection + param verification) and
  `ops::market::replace_rate_model` (post-write verification).
-/
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.ControllerStrategies

open Aeneas Aeneas.Std Result
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge
open EntrypointsAeneas.Proofs.ControllerStrategies

namespace EntrypointsAeneas.Proofs.PoolFlashMarket

/-! ## 1. `mul_div_half_up` & `Bps::flash_loan_fee_on` via `HostBridge.I256` -/

theorem i128_from_u32_val (x : Std.U32) (y : Std.I128)
    (h : I128.Insts.CoreConvertFromU32.from x = ok y) :
    y.val = (x.val : Int) := by
  simp only [I128.Insts.CoreConvertFromU32.from, IScalar.tryMk] at h
  generalize hx : (x.val : Int) = xv at h ⊢
  have hspec := IScalar.tryMkOpt_eq IScalarTy.I128 xv
  cases ho : IScalar.tryMkOpt IScalarTy.I128 xv with
  | none => rw [ho] at h; simp [Result.ofOption] at h
  | some z =>
    rw [ho] at h hspec
    simp only [Result.ofOption, ok.injEq] at h
    subst h; exact hspec.1

/-- Exact integer semantics of `common::math::fp_core::mul_div_half_up`,
bridging both the fast `i128` path and the `I256` overflow fallback directly
onto `SorobanLeanAeneas.HostBridge.I256`. -/
theorem mul_div_half_up_eq_ok (env : aeneas_entrypoints_shim.Env)
    (x y d r : Std.I128)
    (h : common.math.fp_core.mul_div_half_up env x y d = ok r) :
    0 ≤ x.val ∧ 0 ≤ y.val ∧ 0 < d.val ∧
    r.val = (x.val * y.val + d.val / 2) / d.val := by
  unfold common.math.fp_core.mul_div_half_up at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hx0, h⟩ := bind_eq_ok h
  obtain ⟨_, hy0, h⟩ := bind_eq_ok h
  obtain ⟨_, hd0, h⟩ := bind_eq_ok h
  have hxnn : 0 ≤ x.val := by
    have h' := massert_eq_ok hx0; change 0#i128 ≤ x at h'
    rw [IScalar.le_equiv] at h'; simpa using h'
  have hynn : 0 ≤ y.val := by
    have h' := massert_eq_ok hy0; change 0#i128 ≤ y at h'
    rw [IScalar.le_equiv] at h'; simpa using h'
  have hdpos : 0 < d.val := by
    have h' := massert_eq_ok hd0; change 0#i128 < d at h'
    rw [IScalar.lt_equiv] at h'; simpa using h'
  obtain ⟨o, htry, hunwrap⟩ := bind_eq_ok h
  cases o with
  | none =>
    simp [core.option.Option.unwrap_or_else,
      common.math.fp_core.mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hunwrap
  | some res =>
    simp only [core.option.Option.unwrap_or_else, ok.injEq] at hunwrap
    subst hunwrap
    unfold common.math.fp_core.try_mul_div_half_up at htry
    have hnx : ¬ (x < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
    have hny : ¬ (y < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
    have hnd : ¬ (d ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
    simp only [hnx, hny, hnd, ↓reduceIte] at htry
    obtain ⟨half, hhalf, htry⟩ := bind_eq_ok htry
    have hhalfVal : half.val = d.val / 2 :=
      i128_div_eq_ok_of_nonneg_pos (by omega) (by decide) hhalf
    simp only [lift, bind_ok] at htry
    obtain ⟨o1, ho1, htry⟩ := bind_eq_ok htry
    cases o1 with
    | some biased =>
      -- Fast path: `x * y` and `(x * y) + half` fit in `i128`
      obtain ⟨q, hq, hret⟩ := bind_eq_ok htry
      simp only [ok.injEq, Option.some.injEq] at hret
      subst hret
      have hmulSpec := I128.checked_mul_bv_spec x y
      rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl] at ho1
      cases hm : core.num.checked_mul_IScalar x y with
      | none =>
        rw [hm] at ho1
        simp [core.option.Option.and_then] at ho1
      | some prod =>
        rw [hm] at ho1 hmulSpec
        simp only [core.option.Option.and_then,
          common.math.fp_core.try_mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once] at ho1
        have haddSpec := I128.checked_add_bv_spec prod half
        rw [show I128.checked_add prod half = core.num.checked_add_IScalar prod half from rfl] at ho1
        cases ha : core.num.checked_add_IScalar prod half with
        | none => rw [ha] at ho1; simp at ho1
        | some s =>
          rw [ha] at ho1 haddSpec
          simp only [ok.injEq, Option.some.injEq] at ho1
          subst ho1
          have hbiased : s.val = x.val * y.val + d.val / 2 := by
            rw [haddSpec.2.2.1, hmulSpec.2.2.1, hhalfVal]
          have hbnn : 0 ≤ s.val := by
            rw [hbiased]
            have : 0 ≤ x.val * y.val := mul_nonneg hxnn hynn
            omega
          have hqv := i128_div_eq_ok_of_nonneg_pos hbnn hdpos hq
          exact ⟨hxnn, hynn, hdpos, by rw [hqv, hbiased]⟩
    | none =>
      -- Fallback `I256` path bridged onto `SorobanLeanAeneas.HostBridge.I256`
      unfold common.math.fp_core.to_i256_operands at htry
      simp only [aeneas_entrypoints_shim.I256.from_i128, bind_ok] at htry
      obtain ⟨p256, hp256, htry⟩ := bind_eq_ok htry
      obtain ⟨s256, hs256, htry⟩ := bind_eq_ok htry
      obtain ⟨q256, hq256, hto⟩ := bind_eq_ok htry
      simp only [aeneas_entrypoints_shim.I256.mul, aeneas_entrypoints_shim.I256.checked] at hp256
      split at hp256 <;> simp at hp256
      subst hp256
      simp only [aeneas_entrypoints_shim.I256.add, aeneas_entrypoints_shim.I256.checked] at hs256
      split at hs256 <;> simp at hs256
      subst hs256
      simp only [aeneas_entrypoints_shim.I256.div, aeneas_entrypoints_shim.I256.checked] at hq256
      split at hq256
      · simp at hq256
      · split at hq256
        · simp only [ok.injEq] at hq256
          subst hq256
          simp only [aeneas_entrypoints_shim.I256.to_i128] at hto
          have hspec := IScalar.tryMkOpt_eq IScalarTy.I128 (Int.tdiv (x.val * y.val + half.val) d.val)
          cases hopt : IScalar.tryMkOpt IScalarTy.I128 (Int.tdiv (x.val * y.val + half.val) d.val) with
          | none => rw [hopt] at hto; simp at hto
          | some z =>
            rw [hopt] at hto hspec
            simp only [ok.injEq, Option.some.injEq] at hto
            subst hto
            have hnum : 0 ≤ x.val * y.val + half.val := by
              have : 0 ≤ x.val * y.val := mul_nonneg hxnn hynn
              omega
            refine ⟨hxnn, hynn, hdpos, ?_⟩
            rw [hspec.1, Int.tdiv_eq_ediv_of_nonneg hnum, hhalfVal]
        · simp at hq256

/-- Exact bounds for `Bps::flash_loan_fee_on`:
- When `bps = 0`, `fee = 0`.
- When `0 < bps`, `1 ≤ fee` (minimum 1-stroop non-zero fee floor).
- Whenever `0 < amount` and `bps ≤ 500` (5% `MAX_FLASHLOAN_FEE_BPS`), `0 ≤ fee ≤ amount`. -/
theorem flash_loan_fee_on_spec (env : aeneas_entrypoints_shim.Env)
    (bps : common.math.fp.Bps) (amount fee : Std.I128)
    (h : common.math.fp.Bps.flash_loan_fee_on bps env amount = ok fee) :
    0 ≤ amount.val ∧ 0 ≤ bps.val ∧ 0 ≤ fee.val ∧
    (bps.val = 0 → fee.val = 0) ∧
    (0 < bps.val → 1 ≤ fee.val) ∧
    (0 < amount.val → bps.val ≤ 500 → fee.val ≤ amount.val) := by
  unfold common.math.fp.Bps.flash_loan_fee_on
    common.math.fp.Bps.apply_to
    common.math.fp.Bps.raw
    common.constants.shared.BPS at h
  obtain ⟨fa, hfa, h⟩ := bind_eq_ok h
  have ⟨hann, hbnn, _, hfaVal⟩ := mul_div_half_up_eq_ok env amount bps 10000#i128 fa hfa
  have h10k : (10000#i128 : Std.I128).val = 10000 := by decide
  rw [h10k] at hfaVal
  simp only [bind_ok] at h
  by_cases hgt : bps > 0#i128
  · have hbpos : 0 < bps.val := by
      change 0#i128 < bps at hgt; rw [IScalar.lt_equiv] at hgt; simpa using hgt
    simp only [hgt, ↓reduceIte] at h
    by_cases hfz : fa = 0#i128
    · simp only [hfz, ↓reduceIte, ok.injEq] at h
      subst h
      refine ⟨hann, hbnn, by decide, fun hz => by omega, fun _ => by decide,
        fun hap _ => by simp; omega⟩
    · simp only [hfz, ↓reduceIte, ok.injEq] at h
      subst h
      have hfa_pos : 0 < fa.val := by
        have hnn : 0 ≤ fa.val := by
          rw [hfaVal]
          have : 0 ≤ amount.val * bps.val := mul_nonneg hann hbnn
          omega
        have hne : fa.val ≠ 0 := by
          intro hz
          apply hfz
          exact IScalar.eq_of_val_eq (by simpa using hz)
        omega
      refine ⟨hann, hbnn, by omega, fun hz => by omega, fun _ => by omega,
        fun hap hcap => ?_⟩
      rw [hfaVal]
      have : amount.val * bps.val ≤ amount.val * 500 := by nlinarith
      omega
  · have hb0 : bps.val = 0 := by
      change ¬ (0#i128 < bps) at hgt; rw [IScalar.lt_equiv] at hgt; simp at hgt; omega
    simp only [hgt, ↓reduceIte, ok.injEq] at h
    subst h
    have hfa0 : fa.val = 0 := by rw [hfaVal, hb0]; simp
    refine ⟨hann, hbnn, by omega, fun _ => hfa0, fun hp => by omega, fun _ _ => by omega⟩

/-! ## 2. Flash-Loan Terms & Lifecycle Reconciliation (`ops/flash.rs`) -/

/-- **Flash-Loan Terms Balance Reconciliation (`ops::flash::terms`)**:
Whenever `terms env amount fee_bps pre_balance = ok t`:
- `t.total_repayment = amount + t.fee`
- `t.balance_after_payout = pre_balance - amount`
- `t.balance_after_repayment = pre_balance + t.fee`
- **Exact balance conservation**: `t.balance_after_payout + t.total_repayment = t.balance_after_repayment`
- `0 ≤ t.fee`, `(fee_bps > 0 → 1 ≤ t.fee)`, and `(0 < amount → fee_bps ≤ 500 → t.fee ≤ amount)`. -/
theorem flash_terms_reconciliation (env : aeneas_entrypoints_shim.Env)
    (amount pre_balance : Std.I128) (fee_bps : Std.U32)
    (t : pool_ops_aeneas.ops.flash.FlashTerms)
    (h : pool_ops_aeneas.ops.flash.terms env amount fee_bps pre_balance = ok t) :
    0 ≤ t.fee.val ∧
    t.total_repayment.val = amount.val + t.fee.val ∧
    t.balance_after_payout.val = pre_balance.val - amount.val ∧
    t.balance_after_repayment.val = pre_balance.val + t.fee.val ∧
    t.balance_after_payout.val + t.total_repayment.val = t.balance_after_repayment.val ∧
    (0 < fee_bps.val → 1 ≤ t.fee.val) ∧
    (0 < amount.val → fee_bps.val ≤ 500 → t.fee.val ≤ amount.val) := by
  unfold pool_ops_aeneas.ops.flash.terms at h
  obtain ⟨fb, hfb, h⟩ := bind_eq_ok h
  have hfbVal : fb.val = (fee_bps.val : Int) := i128_from_u32_val fee_bps fb hfb
  obtain ⟨bps, hbps, h⟩ := bind_eq_ok h
  unfold common.math.fp.Bps.from at hbps
  simp only [core.convert.IntoFrom.into, core.convert.FromSame.from, bind_ok, ok.injEq] at hbps
  subst hbps
  obtain ⟨fee, hfee, h⟩ := bind_eq_ok h
  have ⟨_, _, hfeenn, _, hfeefloor, hfeecap⟩ := flash_loan_fee_on_spec env fb amount fee hfee
  simp only [lift, bind_ok] at h
  have hadd1 := I128.checked_add_bv_spec amount fee
  rw [show I128.checked_add amount fee = core.num.checked_add_IScalar amount fee from rfl] at h
  cases hc1 : core.num.checked_add_IScalar amount fee with
  | none =>
    rw [hc1] at h
    simp [core.option.Option.unwrap_or_else,
      pool_ops_aeneas.ops.flash.terms.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
  | some tot =>
    rw [hc1] at h hadd1
    simp only [core.option.Option.unwrap_or_else, bind_ok] at h
    have hsub := I128.checked_sub_bv_spec pre_balance amount
    rw [show I128.checked_sub pre_balance amount =
        core.num.checked_sub_IScalar pre_balance amount from rfl] at h
    cases hc2 : core.num.checked_sub_IScalar pre_balance amount with
    | none =>
      rw [hc2] at h
      simp [pool_ops_aeneas.ops.flash.terms.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
    | some afterPay =>
      rw [hc2] at h hsub
      simp only [bind_ok] at h
      have hadd2 := I128.checked_add_bv_spec pre_balance fee
      rw [show I128.checked_add pre_balance fee =
          core.num.checked_add_IScalar pre_balance fee from rfl] at h
      cases hc3 : core.num.checked_add_IScalar pre_balance fee with
      | none =>
        rw [hc3] at h
        simp [pool_ops_aeneas.ops.flash.terms.closure_2.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at h
      | some afterRepay =>
        rw [hc3] at h hadd2
        simp only [bind_ok, ok.injEq] at h
        subst h
        dsimp
        refine ⟨hfeenn, hadd1.2.2.1, hsub.2.2.1, hadd2.2.2.1, by omega,
          fun hfp => hfeefloor (by omega),
          fun hap hcap => hfeecap hap (by omega)⟩

theorem flash_require_balance_iff (env : aeneas_entrypoints_shim.Env)
    (asset : aeneas_entrypoints_shim.token.Client)
    (pool : aeneas_entrypoints_shim.Address) (expected : Std.I128) :
    pool_ops_aeneas.ops.flash.require_balance env asset pool expected = ok () ↔
      hostTokenBalance asset pool = ok expected := by
  unfold pool_ops_aeneas.ops.flash.require_balance
  simp only [aeneas_entrypoints_shim.token.Client.balance]
  constructor
  · intro h
    obtain ⟨b, hb, hm⟩ := bind_eq_ok h
    have heq := massert_eq_ok hm
    subst heq; exact hb
  · intro h
    simp [h, massert]

theorem flash_collect_repayment_enforces_allowance_and_balance
    (env : aeneas_entrypoints_shim.Env)
    (asset : aeneas_entrypoints_shim.token.Client)
    (pool receiver : aeneas_entrypoints_shim.Address)
    (terms : pool_ops_aeneas.ops.flash.FlashTerms)
    (h : pool_ops_aeneas.ops.flash.collect_repayment env asset pool receiver terms = ok ()) :
    (∃ allow, hostTokenAllowance asset receiver pool = ok allow ∧
      terms.total_repayment.val ≤ allow.val) ∧
    hostTokenBalance asset pool = ok terms.balance_after_repayment := by
  unfold pool_ops_aeneas.ops.flash.collect_repayment at h
  simp only [aeneas_entrypoints_shim.token.Client.allowance,
    aeneas_entrypoints_shim.token.Client.transfer_from] at h
  obtain ⟨allow, hallow, h⟩ := bind_eq_ok h
  obtain ⟨_, hge, h⟩ := bind_eq_ok h
  obtain ⟨_, _, hbal⟩ := bind_eq_ok h
  have hge' := massert_eq_ok hge
  change terms.total_repayment ≤ allow at hge'
  rw [IScalar.le_equiv] at hge'
  exact ⟨⟨allow, hallow, hge'⟩, (flash_require_balance_iff env asset pool _).mp hbal⟩

theorem flash_prepare_enforces_gates (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (cache : pool_ops_aeneas.market_cache.Cache)
    (h : pool_ops_aeneas.ops.flash.prepare env hub_asset amount = ok cache) :
    0 < amount.val ∧
    cache.params.is_flashloanable = true ∧
    amount.val ≤ cache.cash.val := by
  unfold pool_ops_aeneas.ops.flash.prepare at h
  obtain ⟨_, hpos, h⟩ := bind_eq_ok h
  obtain ⟨c, _, h⟩ := bind_eq_ok h
  unfold pool_ops_aeneas.market_cache.Cache.impl.params
    pool_ops_aeneas.market_cache.cash.Cache.require_reserves at h
  simp only [bind_ok] at h
  obtain ⟨_, hfl, h⟩ := bind_eq_ok h
  obtain ⟨_, hres, hret⟩ := bind_eq_ok h
  simp only [ok.injEq] at hret
  subst hret
  have hfl' := massert_eq_ok hfl
  have hres' := massert_eq_ok hres
  change amount ≤ c.cash at hres'
  rw [IScalar.le_equiv] at hres'
  exact ⟨(require_positive_amount_iff env amount).mp hpos, hfl', hres'⟩

/-- **End-to-End Pool Flash-Loan Lifecycle (`ops::flash::apply`)**:
Whenever `ops::flash::apply env hub_asset initiator receiver amount data = ok fee`:
1. `0 < amount`,
2. Receiver is a deployed WASM contract (`Executable.Wasm`),
3. The synced market has `is_flashloanable = true` and `amount ≤ cash`,
4. There exist reconciled `FlashTerms` with `t.fee = fee`,
   `total_repayment = amount + fee`,
   `balance_after_payout + total_repayment = balance_after_repayment`,
   receiver allowance `≥ total_repayment`, and exact balance checks verified. -/
theorem flash_apply_enforces_full_lifecycle
    (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver : aeneas_entrypoints_shim.Address)
    (amount fee : Std.I128) (data : aeneas_entrypoints_shim.Bytes)
    (h : pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver amount data = ok fee) :
    0 < amount.val ∧
    (∃ hash, hostAddressExecutable receiver = ok (some (.Wasm hash))) ∧
    ∃ (cache : pool_ops_aeneas.market_cache.Cache) (pre allow : Std.I128)
      (t : pool_ops_aeneas.ops.flash.FlashTerms),
      cache.params.is_flashloanable = true ∧
      amount.val ≤ cache.cash.val ∧
      t.fee = fee ∧
      0 ≤ fee.val ∧
      t.total_repayment.val = amount.val + fee.val ∧
      t.balance_after_payout.val = pre.val - amount.val ∧
      t.balance_after_repayment.val = pre.val + fee.val ∧
      t.balance_after_payout.val + t.total_repayment.val = t.balance_after_repayment.val ∧
      t.total_repayment.val ≤ allow.val := by
  unfold pool_ops_aeneas.ops.flash.apply at h
  obtain ⟨cache, hprep, h⟩ := bind_eq_ok h
  obtain ⟨_, hwasm, h⟩ := bind_eq_ok h
  obtain ⟨pool, _, h⟩ := bind_eq_ok h
  unfold pool_ops_aeneas.market_cache.Cache.impl.params at h
  simp only [aeneas_entrypoints_shim.token.Client.new,
    aeneas_entrypoints_shim.token.Client.balance, bind_ok] at h
  obtain ⟨pre, _, h⟩ := bind_eq_ok h
  obtain ⟨t, hterms, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hcollect, h⟩ := bind_eq_ok h
  obtain ⟨_, _, hret⟩ := bind_eq_ok h
  simp only [ok.injEq] at hret
  subst hret
  have ⟨hpos, hfl, hcash⟩ := flash_prepare_enforces_gates env hub_asset amount cache hprep
  have ⟨hfeenn, htot, hpay, hrep, hcons, _, _⟩ :=
    flash_terms_reconciliation env amount pre cache.params.flashloan_fee t hterms
  have ⟨⟨allow, _, hallow⟩, _⟩ :=
    flash_collect_repayment_enforces_allowance_and_balance env cache.params.asset_id pool receiver t hcollect
  exact ⟨hpos, (require_wasm_receiver_iff env receiver).mp hwasm,
    cache, pre, allow, t, hfl, hcash, rfl, hfeenn, htot, hpay, hrep, hcons, hallow⟩

/-! ## 3. Market Lifecycle & Parameter Verification (`ops/market.rs`, `common/src/types/pool.rs`) -/

/-- `InterestRateModel::verify` enforces every rate, slope, utilization,
reserve-factor, and flash-loan fee bound on market parameters. -/
theorem interest_rate_model_verify_bounds
    (m : common.types.pool.InterestRateModel) (env : aeneas_entrypoints_shim.Env)
    (h : common.types.pool.InterestRateModel.verify m env = ok ()) :
    0 ≤ m.base_borrow_rate.val ∧
    0 ≤ m.slope1.val ∧ 0 ≤ m.slope2.val ∧ 0 ≤ m.slope3.val ∧
    m.base_borrow_rate.val < m.max_borrow_rate.val ∧
    m.max_borrow_rate.val ≤ 2 * (10 : Int) ^ 27 ∧
    m.base_borrow_rate.val + m.slope1.val + m.slope2.val + m.slope3.val ≤ m.max_borrow_rate.val ∧
    0 < m.mid_utilization.val ∧
    m.mid_utilization.val < m.optimal_utilization.val ∧
    m.optimal_utilization.val < (10 : Int) ^ 27 ∧
    m.optimal_utilization.val ≤ m.max_utilization.val ∧
    m.max_utilization.val ≤ (10 : Int) ^ 27 ∧
    m.reserve_factor.val < 10000 ∧
    m.flashloan_fee.val ≤ 500 := by
  unfold common.types.pool.InterestRateModel.verify
    common.constants.pool.MAX_BORROW_RATE_RAY
    common.constants.shared.RAY
    common.constants.shared.BPS
    common.constants.shared.MAX_FLASHLOAN_FEE_BPS at h
  obtain ⟨_, h1, h⟩ := bind_eq_ok h
  obtain ⟨_, h2, h⟩ := bind_eq_ok h
  obtain ⟨_, h3, h⟩ := bind_eq_ok h
  obtain ⟨_, h4, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, h8, h⟩ := bind_eq_ok h
  obtain ⟨maxR, hmaxR, h⟩ := bind_eq_ok h
  obtain ⟨_, h9, h⟩ := bind_eq_ok h
  obtain ⟨s1, hs1, h⟩ := bind_eq_ok h
  obtain ⟨s2, hs2, h⟩ := bind_eq_ok h
  obtain ⟨s3, hs3, h⟩ := bind_eq_ok h
  obtain ⟨_, h10, h⟩ := bind_eq_ok h
  obtain ⟨_, h11, h⟩ := bind_eq_ok h
  obtain ⟨_, h12, h⟩ := bind_eq_ok h
  obtain ⟨_, h13, h⟩ := bind_eq_ok h
  obtain ⟨_, h14, h⟩ := bind_eq_ok h
  obtain ⟨_, h15, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨rf, hrf, h⟩ := bind_eq_ok h
  obtain ⟨_, h16, h⟩ := bind_eq_ok h
  obtain ⟨ff, hff, h17⟩ := bind_eq_ok h
  have h1' := massert_eq_ok h1; change 0#i128 ≤ m.base_borrow_rate at h1'; rw [IScalar.le_equiv] at h1'
  have h2' := massert_eq_ok h2; rw [IScalar.lt_equiv] at h2'
  have h3' := massert_eq_ok h3; rw [IScalar.lt_equiv] at h3'
  have h4' := massert_eq_ok h4; rw [IScalar.lt_equiv] at h4'
  have h8' := massert_eq_ok h8; change m.base_borrow_rate < m.max_borrow_rate at h8'; rw [IScalar.lt_equiv] at h8'
  have h9' := massert_eq_ok h9; rw [IScalar.le_equiv] at h9'
  have h10' := massert_eq_ok h10; rw [IScalar.le_equiv] at h10'
  have h11' := massert_eq_ok h11; change 0#i128 < m.mid_utilization at h11'; rw [IScalar.lt_equiv] at h11'
  have h12' := massert_eq_ok h12; change m.mid_utilization < m.optimal_utilization at h12'; rw [IScalar.lt_equiv] at h12'
  have h13' := massert_eq_ok h13; rw [IScalar.lt_equiv] at h13'
  have h14' := massert_eq_ok h14; rw [IScalar.lt_equiv] at h14'
  have h15' := massert_eq_ok h15; change ¬ (1000000000000000000000000000#i128 < m.max_utilization) at h15'; rw [IScalar.lt_equiv] at h15'
  have h16' := massert_eq_ok h16; rw [IScalar.lt_equiv] at h16'
  have h17' := massert_eq_ok h17; rw [IScalar.le_equiv] at h17'
  have hs1v := i128_add_eq_ok hs1
  have hs2v := i128_add_eq_ok hs2
  have hs3v := i128_add_eq_ok hs3
  have hrfv := i128_from_u32_val m.reserve_factor rf hrf
  have hffv := i128_from_u32_val m.flashloan_fee ff hff
  have hmaxRv : maxR.val = 2 * (10 : Int) ^ 27 := by
    have hm := i128_mul_eq_ok hmaxR
    have h2 : (2#i128 : Std.I128).val = 2 := by decide
    have hr : (1000000000000000000000000000#i128 : Std.I128).val = (10 : Int) ^ 27 := by decide
    rw [h2, hr] at hm
    exact hm
  have hrayv : (1000000000000000000000000000#i128 : Std.I128).val = (10 : Int) ^ 27 := by decide
  have hbpsv : (10000#i128 : Std.I128).val = 10000 := by decide
  have hflfv : (500#i128 : Std.I128).val = 500 := by decide
  have h0v : (0#i128 : Std.I128).val = 0 := by decide
  omega

/-- `MarketParamsRaw::verify` enforces decimal bounds (`asset_decimals ≤ 18`,
`is_flashloanable → 3 ≤ asset_decimals`) AND every `InterestRateModel::verify`
invariant. -/
theorem market_params_verify_bounds
    (p : common.types.pool.MarketParamsRaw) (env : aeneas_entrypoints_shim.Env)
    (h : common.types.pool.MarketParamsRaw.verify p env = ok ()) :
    p.asset_decimals.val ≤ 18 ∧
    (p.is_flashloanable = true → 3 ≤ p.asset_decimals.val) ∧
    0 ≤ p.base_borrow_rate.val ∧
    p.base_borrow_rate.val < p.max_borrow_rate.val ∧
    p.max_borrow_rate.val ≤ 2 * (10 : Int) ^ 27 ∧
    p.reserve_factor.val < 10000 ∧
    p.flashloan_fee.val ≤ 500 := by
  unfold common.types.pool.MarketParamsRaw.verify
    common.types.pool.MarketParamsRaw.rate_model_view
    common.constants.shared.WAD_DECIMALS
    common.constants.shared.MIN_BORROWABLE_ASSET_DECIMALS at h
  obtain ⟨_, hdec, h⟩ := bind_eq_ok h
  obtain ⟨_, hfl, h⟩ := bind_eq_ok h
  simp only [bind_ok] at h
  have hdec' := massert_eq_ok hdec
  rw [UScalar.le_equiv] at hdec'
  have h18 : (18#u32 : Std.U32).val = 18 := by decide
  have hfl' := massert_eq_ok hfl
  have hflDec : p.is_flashloanable = true → 3 ≤ p.asset_decimals.val := by
    intro htrue
    rw [htrue] at hfl'
    have hge : 3#u32 ≤ p.asset_decimals := by simpa using hfl'
    rw [UScalar.le_equiv] at hge
    have h3 : (3#u32 : Std.U32).val = 3 := by decide
    omega
  have irm := interest_rate_model_verify_bounds _ env h
  refine ⟨by omega, hflDec, irm.1, irm.2.2.2.2.1, irm.2.2.2.2.2.1,
    irm.2.2.2.2.2.2.2.2.2.2.2.2.1, irm.2.2.2.2.2.2.2.2.2.2.2.2.2⟩

/-- `ops::market::create` enforces full `MarketParamsRaw::verify` AND rejects
duplicate markets (`market_exists = ok false`). -/
theorem market_create_enforces_verify_and_uniqueness
    (env : aeneas_entrypoints_shim.Env) (hub_id : Std.U32)
    (params : common.types.pool.MarketParamsRaw)
    (h : pool_ops_aeneas.ops.market.create env hub_id params = ok ()) :
    common.types.pool.MarketParamsRaw.verify params env = ok () ∧
    pool_ops_aeneas.storage.market_exists env { hub_id, asset := params.asset_id } = ok false := by
  unfold pool_ops_aeneas.ops.market.create at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hver, h⟩ := bind_eq_ok h
  simp only [aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at h
  obtain ⟨ex, hex, h⟩ := bind_eq_ok h
  obtain ⟨_, hnex, _⟩ := bind_eq_ok h
  have hnex' := massert_eq_ok hnex
  cases ex with
  | true => simp at hnex'
  | false => exact ⟨hver, hex⟩

/-- `ops::market::create` fails closed whenever the market already exists. -/
theorem market_create_rejects_duplicate
    (env : aeneas_entrypoints_shim.Env) (hub_id : Std.U32)
    (params : common.types.pool.MarketParamsRaw)
    (hver : common.types.pool.MarketParamsRaw.verify params env = ok ())
    (hex : pool_ops_aeneas.storage.market_exists env { hub_id, asset := params.asset_id } = ok true) :
    pool_ops_aeneas.ops.market.create env hub_id params = fail .assertionFailure := by
  have hth : common.constants.shared.TTL_THRESHOLD_INSTANCE = ok 518400#u32 := by
    unfold common.constants.shared.TTL_THRESHOLD_INSTANCE
      common.constants.shared.TTL_THRESHOLD_SAFETY_DAYS
      common.constants.shared.ONE_DAY_LEDGERS
    exact u32_mul_ok _ _ _ (by decide)
  have hbu : common.constants.shared.TTL_BUMP_INSTANCE = ok 3110400#u32 := by
    unfold common.constants.shared.TTL_BUMP_INSTANCE
      common.constants.shared.TTL_BUMP_INSTANCE_DAYS
      common.constants.shared.ONE_DAY_LEDGERS
    exact u32_mul_ok _ _ _ (by decide)
  unfold pool_ops_aeneas.ops.market.create common.ttl.renew_instance
  simp [aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.instance,
    aeneas_entrypoints_shim.Instance.extend_ttl, hth, hbu, hver,
    aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, hex, massert]

/-- `ops::market::replace_rate_model` verifies the updated `MarketParamsRaw`
before emitting market-parameter events (preventing invalid rate models or
flash-loan fee caps from ever being committed). -/
theorem market_replace_rate_model_enforces_verify
    (env : aeneas_entrypoints_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (model : common.types.pool.InterestRateModel)
    (h : pool_ops_aeneas.ops.market.replace_rate_model env hub_asset model = ok ()) :
    ∃ params,
      pool_ops_aeneas.storage.write_rate_model env hub_asset model = ok params ∧
      common.types.pool.MarketParamsRaw.verify params env = ok () := by
  unfold pool_ops_aeneas.ops.market.replace_rate_model at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨params, hwrite, h⟩ := bind_eq_ok h
  obtain ⟨_, hver, _⟩ := bind_eq_ok h
  exact ⟨params, hwrite, hver⟩

end EntrypointsAeneas.Proofs.PoolFlashMarket
