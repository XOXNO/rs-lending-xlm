import ControllerAeneas.Proofs.Totals
import ControllerAeneas.Proofs.Scaling
import ControllerAeneas.Proofs.HalfUp
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
set_option maxRecDepth 20000
set_option maxHeartbeats 2000000
namespace ControllerAeneas.Proofs
theorem from_token_spec (env : Env) (a : Std.I128) (dec : Std.U32) (hdec : dec.val ≤ 18)
    (hfit : -2^127 ≤ a.val * 10^(18 - dec.val) ∧ a.val * 10^(18 - dec.val) < 2^127) :
    math.fp.Wad.from_token env a dec ⦃ w => w.val = a.val * 10^(18 - dec.val) ⦄ := by
  unfold math.fp.Wad.from_token math.fp_core.rescale_half_up; rw [WAD_DECIMALS_eq]
  by_cases h18 : dec.val = 18
  · rw [show dec = 18#u32 from UScalar.eq_of_val_eq (by simp [h18]),
      rescale_eq _ env a 18#u32 18#u32 env rfl]; simp
  · step with rescale_up_spec
      math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128
      env a dec 18#u32 env (by simp; omega) (by simp; omega) (by simpa using hfit) as ⟨r, hr⟩
    simpa using hr
def tokUsd (a : Int) (dec : Nat) (p : Int) : Int := huD (a * 10^(18 - dec) * p) (10^18)
theorem usd_value_wad_spec (env : Env) (f : types.PriceFeed) (a : Std.I128)
    (ha : 0 ≤ a.val) (hp : 0 ≤ f.price.val) (hdec : f.asset_decimals.val ≤ 18)
    (h1 : a.val * 10^(18 - f.asset_decimals.val) < 2^127)
    (h2 : tokUsd a.val f.asset_decimals.val f.price.val < 2^127) :
    types.PriceFeed.usd_value_wad f env a ⦃ u => u.val = tokUsd a.val f.asset_decimals.val f.price.val ⦄ := by
  unfold types.PriceFeed.usd_value_wad
  have hpow : (0 : Int) < 10^(18 - f.asset_decimals.val) := by positivity
  step with from_token_spec env a f.asset_decimals hdec ⟨by nlinarith, h1⟩ as ⟨w, hw⟩
  unfold math.fp.Wad.mul
  have hw0 : 0 ≤ w.val := by rw [hw]; positivity
  obtain ⟨q, hq⟩ := IsHalfUp.exists (w.val * f.price.val) (10^18) (by norm_num)
  have hqe : q = tokUsd a.val f.asset_decimals.val f.price.val := by
    rw [isHalfUp_eq (by norm_num) hq, hw]; rfl
  step with mul_div_half_up_spec env w f.price constants.production.shared.WAD hw0 hp
    (by rw [WAD_val]; norm_num) ⟨q, by rw [WAD_val]; exact hq, by rwa [hqe]⟩ as ⟨u, hu⟩
  rw [WAD_val] at hu; rw [← hqe]; exact IsHalfUp.unique (by norm_num) hu hq
noncomputable def debtScaled (acc : types.Account) (k : types.HubAssetKey) : Int :=
  match mapLookup acc.borrow_positions k with | some d => d.scaled_amount.val | none => 0
noncomputable def decOf (ctx : context.Context) (a : controller_soroban_sdk_aeneas_shim.Address) : Nat :=
  match mapLookup ctx.token_prices a with | some r => r.asset_decimals.val | none => 0
noncomputable def debtTokens (ctx : context.Context) (acc : types.Account) (k : types.HubAssetKey) : Int :=
  clD (debtScaled acc k * borrowIndexOf ctx k) (10^27 * 10^(27 - decOf ctx k.asset))
noncomputable def legPay (ctx : context.Context) (acc : types.Account) (l : types.HubAssetKey × Std.I128) : Int :=
  min l.2.val (debtTokens ctx acc l.1)
noncomputable def legUsd (ctx : context.Context) (acc : types.Account) (l : types.HubAssetKey × Std.I128) : Int :=
  if debtTokens ctx acc l.1 ≤ l.2.val then
    fv (debtScaled acc l.1) (borrowIndexOf ctx l.1) (priceOf ctx l.1.asset)
  else tokUsd l.2.val (decOf ctx l.1.asset) (priceOf ctx l.1.asset)
def RepayLegOK (ctx : context.Context) (acc : types.Account) (l : types.HubAssetKey × Std.I128) : Prop :=
  Serves ctx l.1 ∧ (∃ d, mapLookup acc.borrow_positions l.1 = some d) ∧
  VD (debtScaled acc l.1) (borrowIndexOf ctx l.1) (priceOf ctx l.1.asset) ∧
  decOf ctx l.1.asset ≤ 18 ∧ 0 < l.2.val ∧
  (l.2.val < debtTokens ctx acc l.1 →
    l.2.val * 10^(18 - decOf ctx l.1.asset) < 2^127 ∧
    tokUsd l.2.val (decOf ctx l.1.asset) (priceOf ctx l.1.asset) < 2^127)
def RepayEntryOf (ctx : context.Context) (acc : types.Account) (l : types.HubAssetKey × Std.I128)
    (e : types.RepayEntry) : Prop :=
  e.hub_asset = l.1 ∧ e.amount.val = legPay ctx acc l ∧ e.usd_wad.val = legUsd ctx acc l ∧
  e.feed.price_wad.val = priceOf ctx l.1.asset ∧ e.feed.asset_decimals.val = decOf ctx l.1.asset ∧
  e.market_index.borrow_index.val = borrowIndexOf ctx l.1
def RefundOf (ctx : context.Context) (acc : types.Account) (l : types.HubAssetKey × Std.I128)
    (r : types.PaymentTuple) : Prop :=
  r.asset = l.1.asset ∧ r.amount.val = l.2.val - debtTokens ctx acc l.1
noncomputable def overpaid (ctx : context.Context) (acc : types.Account)
    (P : List (types.HubAssetKey × Std.I128)) : List (types.HubAssetKey × Std.I128) :=
  P.filter (fun l => decide (debtTokens ctx acc l.1 < l.2.val))
theorem legUsd_nonneg (ctx : context.Context) (acc : types.Account) (l : types.HubAssetKey × Std.I128)
    (h : RepayLegOK ctx acc l) : 0 ≤ legUsd ctx acc l := by
  obtain ⟨-, -, ⟨hs, hi, hp, -, -⟩, -, ha, -⟩ := h; unfold legUsd; split
  · unfold fv; exact Int.ediv_nonneg (mul_nonneg
      (Int.ediv_nonneg (Int.ediv_nonneg (mul_nonneg hs hi) (by norm_num)) (by norm_num)) hp) (by norm_num)
  · unfold tokUsd huD; apply Int.ediv_nonneg _ (by norm_num)
    have := mul_nonneg (mul_nonneg ha.le (by positivity : (0 : Int) ≤ 10 ^ (18 - decOf ctx l.1.asset))) hp
    omega
theorem debtTokens_nonneg (ctx : context.Context) (acc : types.Account) (k : types.HubAssetKey)
    (hs : 0 ≤ debtScaled acc k) (hi : 0 ≤ borrowIndexOf ctx k) : 0 ≤ debtTokens ctx acc k := by
  unfold debtTokens clD; apply Int.ediv_nonneg _ (by positivity)
  have := mul_nonneg hs hi
  have : (1 : Int) ≤ 10^(27 - decOf ctx k.asset) := one_le_pow₀ (by norm_num)
  nlinarith
theorem repay_loop_nil (env : Env) (acc : types.Account) (refunds : List types.PaymentTuple)
    (ctx : context.Context) (t : math.fp.Wad) (rep : List types.RepayEntry) :
    positions.liquidation.math.calculate_repayment_amounts_loop [] env acc refunds ctx t rep =
      ok (refunds, ctx, t, rep) := by
  unfold positions.liquidation.math.calculate_repayment_amounts_loop; rw [loop]
  simp [positions.liquidation.math.calculate_repayment_amounts_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]
theorem repay_loop_spec (env : Env) (acc : types.Account) (ctx : context.Context) :
    ∀ (P : List (types.HubAssetKey × Std.I128)) (refunds : List types.PaymentTuple)
      (t : math.fp.Wad) (rep : List types.RepayEntry),
      (∀ l ∈ P, RepayLegOK ctx acc l) → 0 ≤ t.val → t.val + lsum (legUsd ctx acc) P < 2^127 →
      positions.liquidation.math.calculate_repayment_amounts_loop P env acc refunds ctx t rep ⦃ r =>
        r.2.1 = ctx ∧ r.2.2.1.val = t.val + lsum (legUsd ctx acc) P ∧
        (∃ rs, r.1 = refunds ++ rs ∧ List.Forall₂ (RefundOf ctx acc) (overpaid ctx acc P) rs) ∧
        (∃ es, r.2.2.2 = rep ++ es ∧ List.Forall₂ (RepayEntryOf ctx acc) P es) ⦄
  | [], refunds, t, rep, _, _, _ => by rw [repay_loop_nil]; simp [overpaid]
  | (k, a) :: P, refunds, t, rep, hok, ht, hfit => by
    have hl := hok (k, a) (by simp)
    have hrest : ∀ x ∈ P, RepayLegOK ctx acc x := fun x hx => hok x (by simp [hx])
    obtain ⟨⟨⟨pr, hpr⟩, ⟨ix, hix⟩⟩, ⟨dpr, hdpr⟩, hvd, hdec, ha, hpart⟩ := hl
    simp only at hvd hdec ha hpart
    have hS : debtScaled acc k = dpr.scaled_amount.val := by simp [debtScaled, hdpr]
    have hB : borrowIndexOf ctx k = ix.borrow_index.val := by simp [borrowIndexOf, hix]
    have hP : priceOf ctx k.asset = pr.price_wad.val := by simp [priceOf, hpr]
    have hD : decOf ctx k.asset = pr.asset_decimals.val := by simp [decOf, hpr]
    rw [hS, hB, hP] at hvd; rw [hD] at hdec
    have hvdF := hvd; obtain ⟨hs0, hi0, hp0, hA, -⟩ := hvd
    have hu0 := legUsd_nonneg ctx acc (k, a) (hok (k, a) (by simp))
    have hsum0 : 0 ≤ lsum (legUsd ctx acc) P := List.sum_nonneg fun x hx => by
      obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact legUsd_nonneg ctx acc y (hrest y hy)
    rw [lsum_cons] at hfit
    obtain ⟨c1, hc1⟩ := isCeil_exists (dpr.scaled_amount.val * ix.borrow_index.val) (10^27) (by norm_num)
    have hc1' := (isCeil_pos (by norm_num)).mp hc1
    have hsi0 := mul_nonneg hs0 hi0
    unfold positions.liquidation.math.calculate_repayment_amounts_loop; rw [loop]; dsimp only
    rw [positions.liquidation.math.calculate_repayment_amounts_loop.body]
    simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok]
    simp [cached_price_ok ctx k.asset pr hpr, cached_market_index_ok ctx k ix hix,
      types.HubAssetKey.Insts.CoreCloneClone.clone, controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
      lift, core.clone.impls.CloneU32.clone, map_get_eq, hdpr, core.option.Option.unwrap_or_else,
      core.convert.IntoFrom.into, types.DebtPosition.Insts.CoreConvertFromShared0DebtPositionRaw.from]
    step with unscale_borrow_ceil_spec env dpr.scaled_amount ix.borrow_index pr.asset_decimals
      (by omega) ⟨c1, hc1, by nlinarith, by nlinarith⟩ as ⟨D, hDc⟩
    have hDeq : D.val = debtTokens ctx acc k := by
      rw [isCeil_eq (by positivity) hDc]; unfold debtTokens; rw [hS, hB, hD]
    have hD0 : 0 ≤ D.val := by rw [hDeq]; apply debtTokens_nonneg <;> omega
    have hfvB := chains_bounds dpr.scaled_amount ix.borrow_index pr.price_wad hvdF
    have hfeedP : (types.PriceFeedRaw.Insts.CoreConvertFromShared0PriceFeed.from
        { price := pr.price_wad, asset_decimals := pr.asset_decimals, timestamp := pr.timestamp }) = ok pr := by
      simp [types.PriceFeedRaw.Insts.CoreConvertFromShared0PriceFeed.from, math.fp.Wad.raw]
    have hmiP : (types.MarketIndexRaw.Insts.CoreConvertFromShared0MarketIndex.from
        { borrow_index := ix.borrow_index, supply_index := ix.supply_index }) = ok ix := by
      simp [types.MarketIndexRaw.Insts.CoreConvertFromShared0MarketIndex.from, math.fp.Ray.raw]
    have finish : ∀ (rf1 : List types.PaymentTuple) (amt : Std.I128) (v : math.fp.Wad),
        amt.val = legPay ctx acc (k, a) → v.val = legUsd ctx acc (k, a) →
        (∀ rs, List.Forall₂ (RefundOf ctx acc) (overpaid ctx acc P) rs →
          ∃ rs', rf1 ++ rs = refunds ++ rs' ∧ List.Forall₂ (RefundOf ctx acc) (overpaid ctx acc ((k, a) :: P)) rs') →
        (do let t1 ← math.fp.checked_add_raw env t v
            positions.liquidation.math.calculate_repayment_amounts_loop P env acc rf1 ctx t1
              (rep ++ [{ hub_asset := k, amount := amt, usd_wad := v, feed := pr, market_index := ix }])) ⦃ r =>
          r.2.1 = ctx ∧ r.2.2.1.val = t.val + (legUsd ctx acc (k, a) + lsum (legUsd ctx acc) P) ∧
          (∃ rs, r.1 = refunds ++ rs ∧ List.Forall₂ (RefundOf ctx acc) (overpaid ctx acc ((k, a) :: P)) rs) ∧
          (∃ es, r.2.2.2 = rep ++ es ∧ List.Forall₂ (RepayEntryOf ctx acc) ((k, a) :: P) es) ⦄ := by
      intro rf1 amt v hamt hv hrf1
      step with checked_add_raw_spec env t v (by rw [hv]; omega) as ⟨t1, ht1⟩
      refine WP.spec_mono (repay_loop_spec env acc ctx P rf1 t1
        (rep ++ [{ hub_asset := k, amount := amt, usd_wad := v, feed := pr, market_index := ix }])
        hrest (by omega) (by omega)) ?_
      rintro ⟨rf, c, tt, rp⟩ ⟨hc, htt, ⟨rs, hrs, hrf⟩, ⟨es, hes, hef⟩⟩
      obtain ⟨rs', hrs', hrf'⟩ := hrf1 rs hrf
      exact ⟨hc, by rw [htt, ht1, hv]; ring, ⟨rs', by rw [hrs, hrs'], hrf'⟩,
        ⟨{ hub_asset := k, amount := amt, usd_wad := v, feed := pr, market_index := ix } :: es,
          by simpa using hes, List.Forall₂.cons ⟨rfl, hamt, hv, hP.symm, hD.symm, hB.symm⟩ hef⟩⟩
    by_cases hlt : D.val < a.val
    · simp only [hlt, ↓reduceIte]
      step as ⟨ex, hex⟩
      simp only [controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back, ↓reduceIte, hfeedP, hmiP,
        math.fp.Wad.checked_add, math.fp.Wad.raw, bind_ok]
      have hU : legUsd ctx acc (k, a) = fv dpr.scaled_amount.val ix.borrow_index.val pr.price_wad.val := by
        simp only [legUsd]; rw [ite_eq_left (by omega), hS, hB, hP]
      step with pvf_val env dpr.scaled_amount ix.borrow_index pr.price_wad hvdF as ⟨v, hv⟩
      have hov : overpaid ctx acc ((k, a) :: P) = (k, a) :: overpaid ctx acc P := by
        simp [overpaid, ← hDeq, hlt]
      simpa [positions.liquidation.math.calculate_repayment_amounts_loop] using
        finish (refunds ++ [{ asset := k.asset, amount := ex }]) D v
          (by simp [legPay, ← hDeq]; omega) (by rw [hv, hU])
          fun rs hrf => ⟨{ asset := k.asset, amount := ex } :: rs, by simp,
            by rw [hov]; exact List.Forall₂.cons ⟨rfl, by rw [hex, hDeq]⟩ hrf⟩
    · simp only [hlt, ↓reduceIte, bind_ok]
      have hnot : overpaid ctx acc ((k, a) :: P) = overpaid ctx acc P := by simp [overpaid, ← hDeq, hlt]
      have hpay : a.val = legPay ctx acc (k, a) := by simp [legPay, ← hDeq]; omega
      by_cases heq : a = D
      · subst heq; simp [hfeedP, hmiP, math.fp.Wad.checked_add, math.fp.Wad.raw,
          controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back]
        have hU : legUsd ctx acc (k, a) = fv dpr.scaled_amount.val ix.borrow_index.val pr.price_wad.val := by
          simp only [legUsd]; rw [ite_eq_left (by rw [← hDeq]), hS, hB, hP]
        step with pvf_val env dpr.scaled_amount ix.borrow_index pr.price_wad hvdF as ⟨v, hv⟩
        simpa [positions.liquidation.math.calculate_repayment_amounts_loop] using
          finish refunds a v hpay (by rw [hv, hU]) fun rs hrf => ⟨rs, rfl, by rwa [hnot]⟩
      · have hlt2 : a.val < D.val := by
          have : a.val ≠ D.val := fun h => heq (IScalar.eq_of_val_eq h); omega
        simp [heq, hfeedP, hmiP, math.fp.Wad.checked_add, math.fp.Wad.raw,
          controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back]
        have hU : legUsd ctx acc (k, a) = tokUsd a.val pr.asset_decimals.val pr.price_wad.val := by
          simp only [legUsd]; rw [ite_eq_right (by omega), hD, hP]
        obtain ⟨hf1, hf2⟩ := hpart (by rwa [← hDeq])
        rw [hD] at hf1; rw [hD, hP] at hf2
        step with usd_value_wad_spec env
          { price := pr.price_wad, asset_decimals := pr.asset_decimals, timestamp := pr.timestamp }
          a ha.le hp0 hdec hf1 hf2 as ⟨v, hv⟩
        simpa [positions.liquidation.math.calculate_repayment_amounts_loop] using
          finish refunds a v hpay (by rw [hv, hU]) fun rs hrf => ⟨rs, rfl, by rwa [hnot]⟩
theorem calculate_repayment_amounts_spec (env : Env)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (acc : types.Account)
    (refunds : controller_soroban_sdk_aeneas_shim.Vec types.PaymentTuple) (ctx : context.Context)
    (P : List (types.HubAssetKey × Std.I128)) (hagg : payment_legs.aggregate_positive_payments env raw = ok P)
    (hok : ∀ l ∈ P, RepayLegOK ctx acc l) (hfit : lsum (legUsd ctx acc) P < 2^127) :
    positions.liquidation.math.calculate_repayment_amounts env raw acc refunds ctx ⦃ r =>
      r.2.2 = ctx ∧ r.1.1.val = lsum (legUsd ctx acc) P ∧
      (∃ rs, r.2.1 = (refunds : List _) ++ rs ∧ List.Forall₂ (RefundOf ctx acc) (overpaid ctx acc P) rs) ∧
      List.Forall₂ (RepayEntryOf ctx acc) P r.1.2 ⦄ := by
  unfold positions.liquidation.math.calculate_repayment_amounts
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new, hagg, bind_ok,
    controller_soroban_sdk_aeneas_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, SorobanLeanAeneas.SdkModels.Vec.iter]
  have h0 : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  refine WP.spec_bind (repay_loop_spec env acc ctx P refunds math.fp.Wad.ZERO [] hok (by omega)
    (by rw [h0]; omega)) ?_
  rintro ⟨rf, c, t, es⟩ ⟨hc, ht, hrf, ⟨es', hes, hef⟩⟩
  simp only [List.nil_append] at hc ht hrf hes; subst hes; simp [hc, ht, h0, hrf, hef]
theorem repay_entry_le_debt (ctx : context.Context) (acc : types.Account)
    (l : types.HubAssetKey × Std.I128) (e : types.RepayEntry) (h : RepayEntryOf ctx acc l e) :
    e.amount.val ≤ debtTokens ctx acc l.1 ∧ e.amount.val ≤ l.2.val := by
  rw [h.2.1]; exact ⟨min_le_right _ _, min_le_left _ _⟩
theorem repay_kept_plus_refund (ctx : context.Context) (acc : types.Account)
    (l : types.HubAssetKey × Std.I128) (e : types.RepayEntry) (h : RepayEntryOf ctx acc l e) :
    (debtTokens ctx acc l.1 < l.2.val → ∀ r, RefundOf ctx acc l r → e.amount.val + r.amount.val = l.2.val) ∧
    (l.2.val ≤ debtTokens ctx acc l.1 → e.amount.val = l.2.val) := by
  rw [h.2.1]; unfold legPay
  exact ⟨fun hlt r hr => by rw [hr.2, min_eq_right hlt.le]; ring, min_eq_left⟩
end ControllerAeneas.Proofs
