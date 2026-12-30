/- Formal security proofs against Aeneas-extracted `contracts/pool/src/ops/{flash,market}.rs`
   and `common/src/types/pool.rs`. -/
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.ControllerStrategies

open Aeneas Aeneas.Std Result
open SorobanLeanAeneas SorobanLeanAeneas.Tactics
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge EntrypointsAeneas.Proofs.ControllerStrategies

namespace EntrypointsAeneas.Proofs.PoolFlashMarket

/-! ## 1. `mul_div_half_up` & `Bps::flash_loan_fee_on` via `SdkModels.I256` -/

theorem mul_div_half_up_eq_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env) (x y d r : Std.I128)
    (h : common.math.fp_core.mul_div_half_up env x y d = ok r) :
    0 ≤ x.val ∧ 0 ≤ y.val ∧ 0 < d.val ∧ r.val = (x.val * y.val + d.val / 2) / d.val := by
  unfold common.math.fp_core.mul_div_half_up at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hx0, h⟩ := bind_eq_ok h
  obtain ⟨_, hy0, h⟩ := bind_eq_ok h
  obtain ⟨_, hd0, h⟩ := bind_eq_ok h
  have hxnn : 0 ≤ x.val := by simpa [ge_iff_le, IScalar.le_equiv] using massert_eq_ok hx0
  have hynn : 0 ≤ y.val := by simpa [ge_iff_le, IScalar.le_equiv] using massert_eq_ok hy0
  have hdpos : 0 < d.val := by simpa [gt_iff_lt, IScalar.lt_equiv] using massert_eq_ok hd0
  obtain ⟨o, htry, hunwrap⟩ := bind_eq_ok h
  have hOpt : o = some r := unwrap_or_else_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      common.math.fp_core.mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) hunwrap
  subst hOpt
  unfold common.math.fp_core.try_mul_div_half_up at htry
  have hnx : ¬ (x < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have hny : ¬ (y < 0#i128) := by rw [IScalar.lt_equiv]; simp; omega
  have hnd : ¬ (d ≤ 0#i128) := by rw [IScalar.le_equiv]; simp; omega
  simp only [hnx, hny, hnd, ↓reduceIte] at htry
  obtain ⟨half, hhalf, htry⟩ := bind_eq_ok htry
  have hhalfVal : half.val = d.val / 2 := i128_div_eq_ok_of_nonneg_pos (by omega) (by decide) hhalf
  simp only [lift, bind_ok] at htry
  obtain ⟨o1, ho1, htry⟩ := bind_eq_ok htry
  cases o1 with
  | some biased =>
    obtain ⟨q, hq, hret⟩ := bind_eq_ok htry
    simp only [ok.injEq, Option.some.injEq] at hret; subst hret
    have hmulSpec := I128.checked_mul_bv_spec x y
    rw [show I128.checked_mul x y = core.num.checked_mul_IScalar x y from rfl] at ho1
    cases hm : core.num.checked_mul_IScalar x y with
    | none => rw [hm] at ho1; simp [core.option.Option.and_then] at ho1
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
        simp only [ok.injEq, Option.some.injEq] at ho1; subst ho1
        have hbiased : s.val = x.val * y.val + d.val / 2 := by rw [haddSpec.2.2.1, hmulSpec.2.2.1, hhalfVal]
        have hbnn : 0 ≤ s.val := by have := mul_nonneg hxnn hynn; omega
        exact ⟨hxnn, hynn, hdpos, by rw [i128_div_eq_ok_of_nonneg_pos hbnn hdpos hq, hbiased]⟩
  | none =>
    unfold common.math.fp_core.to_i256_operands at htry
    simp only [SdkModels.I256.from_i128, bind_ok] at htry
    obtain ⟨p256, hp256, htry⟩ := bind_eq_ok htry
    obtain ⟨s256, hs256, htry⟩ := bind_eq_ok htry
    obtain ⟨q256, hq256, hto⟩ := bind_eq_ok htry
    have hpv := ((SdkModels.I256.mul_ok_iff _ _ p256).mp hp256).2
    have hsv := ((SdkModels.I256.add_ok_iff _ _ s256).mp hs256).2
    have hqv := ((SdkModels.I256.div_ok_iff _ _ q256).mp hq256).2.2
    have hrv := (SdkModels.I256.to_i128_some_iff q256 r).mp hto
    have hnum : 0 ≤ x.val * y.val + half.val := by have := mul_nonneg hxnn hynn; omega
    exact ⟨hxnn, hynn, hdpos, by rw [hrv, hqv, hsv, hpv, Int.tdiv_eq_ediv_of_nonneg hnum, hhalfVal]⟩

theorem flash_loan_fee_on_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (bps : common.math.fp.Bps) (amount fee : Std.I128)
    (h : common.math.fp.Bps.flash_loan_fee_on bps env amount = ok fee) :
    0 ≤ amount.val ∧ 0 ≤ bps.val ∧ 0 ≤ fee.val ∧
    (bps.val = 0 → fee.val = 0) ∧
    (0 < bps.val → 1 ≤ fee.val) ∧
    (0 < amount.val → bps.val ≤ 500 → fee.val ≤ amount.val) := by
  unfold common.math.fp.Bps.flash_loan_fee_on common.math.fp.Bps.apply_to
    common.math.fp.Bps.raw common.constants.shared.BPS at h
  obtain ⟨fa, hfa, h⟩ := bind_eq_ok h
  have ⟨hann, hbnn, _, hfaVal⟩ := mul_div_half_up_eq_ok env amount bps 10000#i128 fa hfa
  rw [show (10000#i128 : Std.I128).val = 10000 by decide] at hfaVal
  simp only [bind_ok] at h
  by_cases hgt : bps > 0#i128
  · have hbpos : 0 < bps.val := by simpa [gt_iff_lt, IScalar.lt_equiv] using hgt
    simp only [hgt, ↓reduceIte] at h
    by_cases hfz : fa = 0#i128
    · simp only [hfz, ↓reduceIte, ok.injEq] at h; subst h
      exact ⟨hann, hbnn, by decide, fun _ => by omega, fun _ => by decide, fun _ _ => by simp; omega⟩
    · simp only [hfz, ↓reduceIte, ok.injEq] at h; subst h
      have hfa_pos : 0 < fa.val := by
        have hnn : 0 ≤ fa.val := by rw [hfaVal]; have := mul_nonneg hann hbnn; omega
        have hne : fa.val ≠ 0 := fun hz => hfz (IScalar.eq_of_val_eq (by simpa using hz))
        omega
      refine ⟨hann, hbnn, by omega, fun _ => by omega, fun _ => by omega, fun _ _ => ?_⟩
      rw [hfaVal]; have : amount.val * bps.val ≤ amount.val * 500 := by nlinarith
      omega
  · have hb0 : bps.val = 0 := by
      rw [gt_iff_lt, IScalar.lt_equiv] at hgt; simp at hgt; omega
    simp only [hgt, ↓reduceIte, ok.injEq] at h; subst h
    have hfa0 : fa.val = 0 := by rw [hfaVal, hb0]; simp
    exact ⟨hann, hbnn, by omega, fun _ => hfa0, fun _ => by omega, fun _ _ => by omega⟩

/-! ## 2. Flash-Loan Terms & Lifecycle Reconciliation (`ops/flash.rs`) -/

theorem flash_terms_reconciliation (env : entrypoints_soroban_sdk_aeneas_shim.Env)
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
  unfold pool_ops_aeneas.ops.flash.terms common.math.fp.Bps.from at h
  simp only [core.convert.IntoFrom.into, core.convert.FromSame.from, lift, bind_ok] at h
  obtain ⟨fb, hfb, h⟩ := bind_eq_ok h
  have hfbVal := i128_from_u32_eq_ok hfb
  obtain ⟨fee, hfee, h⟩ := bind_eq_ok h
  have ⟨_, _, hfeenn, _, hfeefloor, hfeecap⟩ := flash_loan_fee_on_spec env fb amount fee hfee
  obtain ⟨tot, htot, h⟩ := bind_eq_ok h
  obtain ⟨afterPay, hap, h⟩ := bind_eq_ok h
  obtain ⟨afterRepay, har, hret⟩ := bind_eq_ok h
  cases unwrap_ok_inj hret
  have htotV := unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      pool_ops_aeneas.ops.flash.terms.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) htot
  have hapV := unwrap_or_else_checked_sub_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      pool_ops_aeneas.ops.flash.terms.closure_1.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) hap
  have harV := unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
    (fun _ hc => by simp [core.option.Option.unwrap_or_else,
      pool_ops_aeneas.ops.flash.terms.closure_2.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc) har
  exact ⟨hfeenn, htotV, hapV, harV, by dsimp; omega, fun hfp => hfeefloor (by omega),
    fun hap0 hcap => hfeecap hap0 (by omega)⟩

theorem flash_require_balance_iff (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (asset : entrypoints_soroban_sdk_aeneas_shim.token.Client)
    (pool : entrypoints_soroban_sdk_aeneas_shim.Address) (expected : Std.I128) :
    pool_ops_aeneas.ops.flash.require_balance env asset pool expected = ok () ↔
      hostTokenBalance asset pool = ok expected := by
  unfold pool_ops_aeneas.ops.flash.require_balance
  simp only [entrypoints_soroban_sdk_aeneas_shim.token.Client.balance]
  refine ⟨fun h => ?_, fun h => by simp [h, massert]⟩
  obtain ⟨b, hb, hm⟩ := bind_eq_ok h; cases massert_eq_ok hm; exact hb

theorem flash_collect_repayment_enforces_allowance_and_balance
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (asset : entrypoints_soroban_sdk_aeneas_shim.token.Client)
    (pool receiver : entrypoints_soroban_sdk_aeneas_shim.Address) (terms : pool_ops_aeneas.ops.flash.FlashTerms)
    (h : pool_ops_aeneas.ops.flash.collect_repayment env asset pool receiver terms = ok ()) :
    (∃ allow, hostTokenAllowance asset receiver pool = ok allow ∧ terms.total_repayment.val ≤ allow.val) ∧
    hostTokenBalance asset pool = ok terms.balance_after_repayment := by
  unfold pool_ops_aeneas.ops.flash.collect_repayment at h
  simp only [entrypoints_soroban_sdk_aeneas_shim.token.Client.allowance] at h
  obtain ⟨allow, hallow, h⟩ := bind_eq_ok h
  obtain ⟨_, hge, h⟩ := bind_eq_ok h; obtain ⟨_, _, hbal⟩ := bind_eq_ok h
  exact ⟨⟨allow, hallow, by simpa [ge_iff_le, IScalar.le_equiv] using massert_eq_ok hge⟩,
    (flash_require_balance_iff env asset pool _).mp hbal⟩

theorem flash_prepare_enforces_gates (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (cache : pool_ops_aeneas.market_cache.Cache)
    (h : pool_ops_aeneas.ops.flash.prepare env hub_asset amount = ok cache) :
    0 < amount.val ∧ cache.params.is_flashloanable = true ∧ amount.val ≤ cache.cash.val := by
  unfold pool_ops_aeneas.ops.flash.prepare pool_ops_aeneas.market_cache.Cache.impl.params
    pool_ops_aeneas.market_cache.cash.Cache.require_reserves at h
  simp only [bind_ok] at h
  obtain ⟨_, hpos, h⟩ := bind_eq_ok h; obtain ⟨c, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hfl, h⟩ := bind_eq_ok h; obtain ⟨_, hres, hret⟩ := bind_eq_ok h
  cases unwrap_ok_inj hret
  exact ⟨(require_positive_amount_iff env amount).mp hpos, massert_eq_ok hfl,
    by simpa [ge_iff_le, IScalar.le_equiv] using massert_eq_ok hres⟩

/-- The extracted flash wrapper cannot complete a positive loan with this
stateless `hostTokenBalance` interpretation. The pre-transfer and post-payout
reads are the same function call, while the source requires a decrease by the
positive principal. Successful flash accounting must therefore be proved in
the stateful host bridge rather than inferred from a vacuous `apply = ok`.
-/
theorem flash_apply_no_success_in_stateless_balance_model
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) (data : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (fee : Std.I128)
    (hApply : pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver
      amount data = ok fee) : False := by
  unfold pool_ops_aeneas.ops.flash.apply at hApply
  obtain ⟨cache, hPrep, hApply⟩ := bind_eq_ok hApply
  have hPos := (flash_prepare_enforces_gates env hub_asset amount cache hPrep).1
  obtain ⟨_, _, hApply⟩ := bind_eq_ok hApply
  obtain ⟨pool, _, hApply⟩ := bind_eq_ok hApply
  obtain ⟨mp, _, hApply⟩ := bind_eq_ok hApply
  obtain ⟨asset, _, hApply⟩ := bind_eq_ok hApply
  obtain ⟨pre, hPre, hApply⟩ := bind_eq_ok hApply
  obtain ⟨terms, hTerms, hApply⟩ := bind_eq_ok hApply
  obtain ⟨_, _, hApply⟩ := bind_eq_ok hApply
  obtain ⟨_, hPayoutCheck, _⟩ := bind_eq_ok hApply
  have hPre' : hostTokenBalance asset pool = ok pre := by
    simpa [entrypoints_soroban_sdk_aeneas_shim.token.Client.balance] using hPre
  have hPost := (flash_require_balance_iff env asset
    pool terms.balance_after_payout).mp hPayoutCheck
  have hEq : pre = terms.balance_after_payout := by
    rw [hPre'] at hPost
    simpa only [ok.injEq] using hPost
  have hTermsSpec := flash_terms_reconciliation env amount pre
    mp.flashloan_fee terms hTerms
  rw [← hEq] at hTermsSpec
  omega

theorem flash_book_fee_spec
    (cache cache' : pool_ops_aeneas.market_cache.Cache) (fee : Std.I128)
    (h : pool_ops_aeneas.ops.flash.book_fee cache fee = ok cache') :
    0 ≤ fee.val ∧
    cache'.cash.val = cache.cash.val + fee.val ∧
    cache'.revenue.val - cache.revenue.val = cache'.supplied.val - cache.supplied.val ∧
    cache'.borrowed = cache.borrowed ∧
    cache'.supply_index = cache.supply_index ∧
    cache'.borrow_index = cache.borrow_index ∧
    cache'.params = cache.params := by
  unfold pool_ops_aeneas.ops.flash.book_fee pool_ops_aeneas.market_cache.Cache.impl.env
    pool_ops_aeneas.market_cache.Cache.impl.params at h
  simp only [bind_ok] at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨c1, hrev, hcred⟩ := bind_eq_ok h
  unfold pool_ops_aeneas.market_cache.cash.Cache.credit_cash at hcred
  obtain ⟨_, hnn, hcred⟩ := bind_eq_ok hcred
  simp only [lift, bind_ok] at hcred
  obtain ⟨newCash, hnc, hretC⟩ := bind_eq_ok hcred
  have hge0 := (require_nonneg_amount_iff () fee).mp hnn
  cases unwrap_ok_inj hretC
  have hncVal := unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
    (fun _ hc' => by simp [core.option.Option.unwrap_or_else,
      pool_ops_aeneas.market_cache.cash.Cache.credit_cash.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc') hnc
  unfold pool_ops_aeneas.interest.add_protocol_revenue at hrev
  obtain ⟨bz, _, hrev⟩ := bind_eq_ok hrev
  cases bz with
  | true =>
    simp only [↓reduceIte, ok.injEq] at hrev; subst hrev
    exact ⟨hge0, hncVal, by dsimp; omega, rfl, rfl, rfl, rfl⟩
  | false =>
    simp only [Bool.false_eq_true, ↓reduceIte, pool_ops_aeneas.market_cache.Cache.impl.env,
      pool_ops_aeneas.market_cache.Cache.impl.supply_index,
      pool_ops_aeneas.market_cache.Cache.impl.supplied, bind_ok] at hrev
    obtain ⟨fscaled, _, hacc⟩ := bind_eq_ok hrev
    unfold pool_ops_aeneas.market_cache.shares.Cache.accrue_revenue at hacc
    obtain ⟨rNew, hrNew, hacc⟩ := bind_eq_ok hacc; obtain ⟨sNew, hsNew, hretA⟩ := bind_eq_ok hacc
    cases unwrap_ok_inj hretA
    have hRayAdd : ∀ (a b c : common.math.fp.Ray),
        common.math.fp.Ray.checked_add a cache.env b = ok c → c.val = a.val + b.val := by
      intro a b c hadd
      unfold common.math.fp.Ray.checked_add common.math.fp.checked_add_raw at hadd
      simp only [lift, bind_ok] at hadd; obtain ⟨r, hr, hret⟩ := bind_eq_ok hadd
      cases unwrap_ok_inj hret
      exact unwrap_or_else_checked_add_eq_ok (fun _ => rfl)
        (fun _ hc' => by simp [core.option.Option.unwrap_or_else,
          common.math.fp.checked_add_raw.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once] at hc') hr
    have := hRayAdd cache.revenue fscaled rNew hrNew
    have := hRayAdd cache.supplied fscaled sNew hsNew
    exact ⟨hge0, hncVal, by dsimp; omega, rfl, rfl, rfl, rfl⟩

theorem flash_finalize_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (cache cache' : pool_ops_aeneas.market_cache.Cache) (fee : Std.I128)
    (h : pool_ops_aeneas.ops.flash.finalize env cache fee = ok cache') :
    0 ≤ fee.val ∧
    cache'.cash.val = cache.cash.val + fee.val ∧
    cache'.revenue.val - cache.revenue.val = cache'.supplied.val - cache.supplied.val ∧
    pool_ops_aeneas.guards.require_within_entry_ceiling env cache' = ok () := by
  unfold pool_ops_aeneas.ops.flash.finalize at h
  obtain ⟨c1, hbook, h⟩ := bind_eq_ok h; obtain ⟨_, hceil, h⟩ := bind_eq_ok h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, hret⟩ := bind_eq_ok h
  cases unwrap_ok_inj hret
  have ⟨hge0, hcash, hcons, _⟩ := flash_book_fee_spec cache cache' fee hbook
  exact ⟨hge0, hcash, hcons, hceil⟩

theorem flash_apply_rejects_nonpos_amount (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) (data : entrypoints_soroban_sdk_aeneas_shim.Bytes) (hle : amount.val ≤ 0) :
    pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver amount data =
      fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.flash.apply pool_ops_aeneas.ops.flash.prepare
    common.validation.require_positive_amount
  have hnot : ¬ (0 < amount.val) := by omega
  simp [massert, gt_iff_lt, IScalar.lt_equiv, hnot]

theorem flash_apply_rejects_non_flashloanable (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) (data : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (cache : pool_ops_aeneas.market_cache.Cache) (hpos : 0 < amount.val)
    (hmkt : pool_ops_aeneas.ops.renewed_market env hub_asset = ok cache)
    (hnofl : cache.params.is_flashloanable = false) :
    pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver amount data =
      fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.flash.apply pool_ops_aeneas.ops.flash.prepare
    pool_ops_aeneas.market_cache.Cache.impl.params
  simp [(require_positive_amount_iff env amount).mpr hpos, hmkt, hnofl, massert]

theorem flash_apply_rejects_insufficient_reserves (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) (data : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (cache : pool_ops_aeneas.market_cache.Cache) (hpos : 0 < amount.val)
    (hmkt : pool_ops_aeneas.ops.renewed_market env hub_asset = ok cache)
    (hfl : cache.params.is_flashloanable = true) (hlow : cache.cash.val < amount.val) :
    pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver amount data =
      fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.flash.apply pool_ops_aeneas.ops.flash.prepare
    pool_ops_aeneas.market_cache.Cache.impl.params pool_ops_aeneas.market_cache.cash.Cache.require_reserves
  have hnot : ¬ (amount.val ≤ cache.cash.val) := by omega
  simp [(require_positive_amount_iff env amount).mpr hpos, hmkt, hfl, massert, ge_iff_le,
    IScalar.le_equiv, hnot]

theorem flash_apply_rejects_non_wasm_receiver (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hub_asset : common.types.pool.HubAssetKey)
    (initiator receiver : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) (data : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (cache : pool_ops_aeneas.market_cache.Cache)
    (hprep : pool_ops_aeneas.ops.flash.prepare env hub_asset amount = ok cache)
    (hnowasm : hostAddressExecutable receiver = ok none ∨
               hostAddressExecutable receiver = ok (some .Account) ∨
               hostAddressExecutable receiver = ok (some .StellarAsset)) :
    pool_ops_aeneas.ops.flash.apply env hub_asset initiator receiver amount data =
      fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.flash.apply common.validation.require_wasm_receiver
  simp only [hprep, bind_ok, entrypoints_soroban_sdk_aeneas_shim.Address.executable]
  rcases hnowasm with h | h | h <;> simp [h, massert]

/-! ## 3. Market Lifecycle & Parameter Verification -/

theorem interest_rate_model_verify_bounds
    (m : common.types.pool.InterestRateModel) (env : entrypoints_soroban_sdk_aeneas_shim.Env)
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
    common.constants.pool.MAX_BORROW_RATE_RAY common.constants.shared.RAY
    common.constants.shared.BPS common.constants.shared.MAX_FLASHLOAN_FEE_BPS
    I128.Insts.CoreConvertFromU32.from at h
  aeneas_unwrap
  simp only [gt_iff_lt, ge_iff_le, IScalar.lt_equiv, IScalar.le_equiv,
    show (0#i128 : Std.I128).val = 0 by decide,
    show (2#i128 : Std.I128).val = 2 by decide,
    show (500#i128 : Std.I128).val = 500 by decide,
    show (10000#i128 : Std.I128).val = 10000 by decide,
    show (1000000000000000000000000000#i128 : Std.I128).val = (10 : Int) ^ 27 by decide] at *
  omega

theorem market_params_verify_bounds
    (p : common.types.pool.MarketParamsRaw) (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (h : common.types.pool.MarketParamsRaw.verify p env = ok ()) :
    p.asset_decimals.val ≤ 18 ∧
    (p.is_flashloanable = true → 3 ≤ p.asset_decimals.val) ∧
    0 ≤ p.base_borrow_rate.val ∧
    p.base_borrow_rate.val < p.max_borrow_rate.val ∧
    p.max_borrow_rate.val ≤ 2 * (10 : Int) ^ 27 ∧
    p.reserve_factor.val < 10000 ∧
    p.flashloan_fee.val ≤ 500 := by
  unfold common.types.pool.MarketParamsRaw.verify common.types.pool.MarketParamsRaw.rate_model_view
    common.constants.shared.WAD_DECIMALS common.constants.shared.MIN_BORROWABLE_ASSET_DECIMALS at h
  obtain ⟨_, hdec, h⟩ := bind_eq_ok h; obtain ⟨_, hfl, h⟩ := bind_eq_ok h
  simp only [bind_ok] at h
  have hdec' := massert_eq_ok hdec; rw [UScalar.le_equiv] at hdec'
  have hfl' := massert_eq_ok hfl
  have irm := interest_rate_model_verify_bounds _ env h
  refine ⟨by simpa using hdec', fun htrue => ?_, irm.1, irm.2.2.2.2.1, irm.2.2.2.2.2.1,
    irm.2.2.2.2.2.2.2.2.2.2.2.2.1, irm.2.2.2.2.2.2.2.2.2.2.2.2.2⟩
  rw [htrue] at hfl'; simpa [UScalar.le_equiv] using hfl'

theorem market_create_enforces_verify_and_uniqueness
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (hub_id : Std.U32)
    (params : common.types.pool.MarketParamsRaw)
    (h : pool_ops_aeneas.ops.market.create env hub_id params = ok ()) :
    common.types.pool.MarketParamsRaw.verify params env = ok () ∧
    pool_ops_aeneas.storage.market_exists env { hub_id, asset := params.asset_id } = ok false := by
  unfold pool_ops_aeneas.ops.market.create at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, hver, h⟩ := bind_eq_ok h
  simp only [entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, bind_ok] at h
  obtain ⟨ex, hex, h⟩ := bind_eq_ok h; obtain ⟨_, hnex, _⟩ := bind_eq_ok h
  cases ex with | true => exact absurd (massert_eq_ok hnex) (by decide) | false => exact ⟨hver, hex⟩

theorem market_create_rejects_duplicate
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (hub_id : Std.U32)
    (params : common.types.pool.MarketParamsRaw)
    (hver : common.types.pool.MarketParamsRaw.verify params env = ok ())
    (hex : pool_ops_aeneas.storage.market_exists env { hub_id, asset := params.asset_id } = ok true) :
    pool_ops_aeneas.ops.market.create env hub_id params = fail .assertionFailure := by
  unfold pool_ops_aeneas.ops.market.create
  simp [renew_instance_ok, hver, entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, hex, massert]

theorem market_replace_rate_model_enforces_verify
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (hub_asset : common.types.pool.HubAssetKey)
    (model : common.types.pool.InterestRateModel)
    (h : pool_ops_aeneas.ops.market.replace_rate_model env hub_asset model = ok ()) :
    ∃ params,
      pool_ops_aeneas.storage.write_rate_model env hub_asset model = ok params ∧
      common.types.pool.MarketParamsRaw.verify params env = ok () := by
  unfold pool_ops_aeneas.ops.market.replace_rate_model at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h; obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨params, hwrite, h⟩ := bind_eq_ok h; obtain ⟨_, hver, _⟩ := bind_eq_ok h
  exact ⟨params, hwrite, hver⟩

/-! ## 4. Concrete Non-Vacuity Witnesses -/

theorem flash_terms_nonvacuous :
    pool_ops_aeneas.ops.flash.terms () 100000#i128 9#u32 500000#i128 =
      ok { fee := 90#i128, total_repayment := 100090#i128,
           balance_after_payout := 400000#i128, balance_after_repayment := 500090#i128 } := by
  unfold pool_ops_aeneas.ops.flash.terms common.math.fp.Bps.from common.math.fp.Bps.flash_loan_fee_on
    common.math.fp.Bps.apply_to common.math.fp.Bps.raw common.math.fp_core.mul_div_half_up
    common.math.fp_core.require_nonzero_divisor common.math.fp_core.try_mul_div_half_up
    common.constants.shared.BPS
  have hfrom9 : I128.Insts.CoreConvertFromU32.from 9#u32 = ok 9#i128 := i128_from_u32_ok 9#u32 9#i128 (by decide)
  simp [hfrom9, core.convert.IntoFrom.into, core.convert.FromSame.from, massert,
    i128_div_ok 10000#i128 2#i128 5000#i128 (by decide) (by decide) (by decide), lift,
    i128_checked_mul_some 100000#i128 9#i128 900000#i128 (by decide), core.option.Option.and_then,
    common.math.fp_core.try_mul_div_half_up.closure.Insts.CoreOpsFunctionFnOnceTupleI128OptionI128.call_once,
    i128_checked_add_some 900000#i128 5000#i128 905000#i128 (by decide),
    i128_div_ok 905000#i128 10000#i128 90#i128 (by decide) (by decide) (by decide),
    core.option.Option.unwrap_or_else,
    i128_checked_add_some 100000#i128 90#i128 100090#i128 (by decide),
    i128_checked_sub_some 500000#i128 100000#i128 400000#i128 (by decide),
    i128_checked_add_some 500000#i128 90#i128 500090#i128 (by decide)]

theorem flash_book_fee_zero_nonvacuous (cache : pool_ops_aeneas.market_cache.Cache)
    (hdec : cache.params.asset_decimals = 27#u32) :
    pool_ops_aeneas.ops.flash.book_fee cache 0#i128 = ok cache := by
  have hzero : common.math.fp.Ray.from_asset () 0#i128 27#u32 = ok 0#i128 := by
    simp [common.math.fp.Ray.from_asset, common.math.fp_core.rescale_half_up,
      common.math.fp_core.rescale, common.constants.shared.RAY_DECIMALS]
  unfold pool_ops_aeneas.ops.flash.book_fee pool_ops_aeneas.market_cache.Cache.impl.env
    pool_ops_aeneas.market_cache.Cache.impl.params pool_ops_aeneas.interest.add_protocol_revenue
    pool_ops_aeneas.market_cache.cash.Cache.credit_cash common.validation.require_nonneg_amount
    common.math.fp.Ray.Insts.CoreCmpPartialEqRay.eq common.math.fp.Ray.ZERO
  simp [hdec, hzero, massert, lift, i128_checked_add_some cache.cash 0#i128 cache.cash (by simp),
    core.option.Option.unwrap_or_else]

end EntrypointsAeneas.Proofs.PoolFlashMarket
