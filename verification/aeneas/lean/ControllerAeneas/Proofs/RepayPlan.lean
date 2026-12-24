import ControllerAeneas.Proofs.RepayPlanUnit
import ControllerAeneas.Proofs.Estimate
open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
set_option maxRecDepth 20000
set_option maxHeartbeats 4000000
namespace ControllerAeneas.Proofs
theorem legUsd_le_tokUsd (ctx : context.Context) (acc : types.Account)
    (l : types.HubAssetKey × Std.I128) (h : RepayLegOK ctx acc l) :
    legUsd ctx acc l ≤ tokUsd (legPay ctx acc l) (decOf ctx l.1.asset) (priceOf ctx l.1.asset) := by
  obtain ⟨-, -, ⟨hs, hi, hp, -, -⟩, hdec, _, -⟩ := h
  unfold legUsd legPay; split
  · rename_i hD; rw [min_eq_right hD]
    set n := debtScaled acc l.1 * borrowIndexOf ctx l.1 with hn
    set S : Int := 10^(18 - decOf ctx l.1.asset) with hS
    have hS0 : 0 < S := by positivity
    have hd : (10:Int)^27 * 10^(27 - decOf ctx l.1.asset) = 10^36 * S := by
      rw [hS, ← pow_add, ← pow_add]; congr 1; omega
    have hDc : n ≤ debtTokens ctx acc l.1 * (10^36 * S) := by
      unfold debtTokens clD; rw [← hn, hd]
      linarith [Int.lt_ediv_add_one_mul_self (n + 10^36 * S - 1) (by positivity : (0:Int) < 10^36 * S)]
    have hX : n / 10^27 / 10^9 ≤ debtTokens ctx acc l.1 * S := by
      rw [Int.ediv_ediv_of_nonneg (by norm_num)]; exact Int.ediv_le_of_le_mul (by norm_num) (by nlinarith)
    unfold fv tokUsd; apply rp_huD_ge_of (by norm_num)
    rw [← hn]; linarith [Int.ediv_mul_le (n / 10^27 / 10^9 * priceOf ctx l.1.asset) (by norm_num : (10:Int)^18 ≠ 0),
      mul_le_mul_of_nonneg_right hX hp]
  · rename_i hD; rw [min_eq_left (by omega)]
theorem legUsd_zero_of_pay_nonpos (ctx : context.Context) (acc : types.Account)
    (l : types.HubAssetKey × Std.I128) (h : RepayLegOK ctx acc l) (hpay : legPay ctx acc l ≤ 0) :
    legUsd ctx acc l = 0 := by
  obtain ⟨-, -, ⟨hs, hi, _, -, -⟩, _, ha, -⟩ := h
  have hD0 := debtTokens_nonneg ctx acc l.1 hs hi
  unfold legPay at hpay
  have hDz : debtTokens ctx acc l.1 = 0 := by
    rcases le_total l.2.val (debtTokens ctx acc l.1) with h1 | h1
    · rw [min_eq_left h1] at hpay; omega
    · rw [min_eq_right h1] at hpay; omega
  set n := debtScaled acc l.1 * borrowIndexOf ctx l.1 with hn
  have hn0 : 0 ≤ n := mul_nonneg hs hi
  have hdpos : (0:Int) < 10^27 * 10^(27 - decOf ctx l.1.asset) := by positivity
  have hnz : n = 0 := by
    unfold debtTokens clD at hDz; rw [← hn] at hDz
    have := Int.lt_ediv_add_one_mul_self (n + 10^27 * 10^(27 - decOf ctx l.1.asset) - 1) hdpos
    rw [hDz] at this; linarith
  unfold legUsd; rw [ite_eq_left (by omega)]; unfold fv; rw [← hn, hnz]; simp
def RepayLegTrimOK (ctx : context.Context) (acc : types.Account) (l : types.HubAssetKey × Std.I128) : Prop :=
  0 < legPay ctx acc l → 0 < legUsd ctx acc l →
    0 < priceOf ctx l.1.asset ∧
    legUsd ctx acc l * 10^18 ≤ (2^127 - 1) * priceOf ctx l.1.asset ∧
    legPay ctx acc l * 10^(18 - decOf ctx l.1.asset) < 2^127 ∧
    tokUsd (legPay ctx acc l) (decOf ctx l.1.asset) (priceOf ctx l.1.asset) < 2^127
theorem entry_excess_ok (ctx : context.Context) (acc : types.Account)
    (l : types.HubAssetKey × Std.I128) (e : types.RepayEntry) (keep : Bool)
    (hl : RepayLegOK ctx acc l) (ht : RepayLegTrimOK ctx acc l) (he : RepayEntryOf ctx acc l e) :
    ExcessLegOK keep e := by
  obtain ⟨-, ha, hu, hp, hd, -⟩ := he
  refine ⟨by rw [hu]; exact legUsd_nonneg ctx acc l hl, fun h1 h2 => ?_⟩
  rw [ha] at h1; rw [hu] at h2; obtain ⟨t1, t2, t3, t4⟩ := ht h1 h2
  exact ⟨by rwa [hp], by rw [hd]; exact hl.2.2.2.1, by rwa [hu, hp], by rwa [ha, hd],
    by rwa [ha, hd, hp], fun _ => by rw [hu, ha, hd, hp]; exact legUsd_le_tokUsd ctx acc l hl⟩
theorem calc_tokens_conserved (ctx : context.Context) (acc : types.Account) :
    ∀ (P : List (types.HubAssetKey × Std.I128)) (es : List types.RepayEntry) (rs : List types.PaymentTuple),
      List.Forall₂ (RepayEntryOf ctx acc) P es → List.Forall₂ (RefundOf ctx acc) (overpaid ctx acc P) rs →
      amtSum es + refSum rs = lsum (fun l => l.2.val) P
  | [], _, _, .nil, .nil => by simp [amtSum, refSum]
  | l :: P, _ :: es', rs, .cons hel hes, hr => by
    have hpay := hel.2.1; unfold legPay at hpay
    by_cases hov : debtTokens ctx acc l.1 < l.2.val
    · rw [show overpaid ctx acc (l :: P) = l :: overpaid ctx acc P by simp [overpaid, hov]] at hr
      cases hr with | cons hrl hrs =>
      have := calc_tokens_conserved ctx acc P es' _ hes hrs; have hr2 := hrl.2
      rw [min_eq_right hov.le] at hpay
      simp only [amtSum, refSum, lsum, List.map_cons, List.sum_cons] at this ⊢; linarith
    · rw [show overpaid ctx acc (l :: P) = overpaid ctx acc P by simp [overpaid, hov]] at hr
      have := calc_tokens_conserved ctx acc P es' rs hes hr
      rw [min_eq_left (by omega)] at hpay
      simp only [amtSum, lsum, List.map_cons, List.sum_cons] at this ⊢; linarith
theorem rp_forall2_mem_right {α β : Type} {R : α → β → Prop} :
    ∀ {l₁ : List α} {l₂ : List β}, List.Forall₂ R l₁ l₂ → ∀ y ∈ l₂, ∃ x ∈ l₁, R x y
  | _, _, .nil, _, hy => by simp at hy
  | _, _, .cons hxy hrest, y, hy => by
    rcases List.mem_cons.mp hy with rfl | hm
    · exact ⟨_, by simp, hxy⟩
    · obtain ⟨x, hx, hr⟩ := rp_forall2_mem_right hrest y hm; exact ⟨x, by simp [hx], hr⟩
private theorem legLe_usd_nonneg {S es fin : List types.RepayEntry} (hS : S.Sublist es)
    (hf : List.Forall₂ LegLe S fin) (hnn : ∀ e ∈ es, 0 ≤ e.usd_wad.val) :
    ∀ x ∈ fin, 0 ≤ x.usd_wad.val := fun x hx => by
  obtain ⟨s, hs, rfl | ⟨_, _, rfl, -, -, hu, -⟩⟩ := rp_forall2_mem_right hf x hx
  · exact hnn x (hS.subset hs)
  · exact hu
theorem release_unbacked_repayment_spec (env : Env)
    (plan : positions.liquidation.math.NormalizedRepaymentPlan) (E : math.fp.Wad)
    (hlen : plan.repaid.length < 2^32) (hok : ∀ e ∈ plan.repaid, ExcessLegOK false e)
    (htot : usdSum plan.repaid < 2^127) : positions.liquidation.math.release_unbacked_repayment env plan E ⦃ p' =>
      (E.val ≤ 0 → p' = plan) ∧ (0 < E.val → ExcessPost plan.repaid plan.refunds E.val false (p'.repaid, p'.refunds) ∧
        p'.repay_usd.val = usdSum p'.repaid ∧ usdSum plan.repaid - E.val ≤ p'.repay_usd.val ∧
        p'.repay_usd.val ≤ usdSum plan.repaid ∧ p'.full_close = false ∧ p'.repays_all_debt = false ∧
        p'.bonus = plan.bonus ∧ p'.seize_all = plan.seize_all) ⦄ := by
  unfold positions.liquidation.math.release_unbacked_repayment
  simp only [wad_le, rp_zero_val]
  by_cases hE : E.val ≤ 0
  · simp only [hE, decide_true, bind_ok, ↓reduceIte]; rw [WP.spec_ok]; exact ⟨fun _ => rfl, fun _ => by omega⟩
  simp only [hE, decide_false, Bool.false_eq_true, bind_ok, ↓reduceIte]
  apply WP.spec_bind (process_excess_payment_spec env plan.repaid plan.refunds E false hlen (by omega) hok)
  rintro ⟨v, v1⟩ ⟨k, hsh, hle, hnk, -⟩
  obtain ⟨S, hS, hf⟩ := excess_sublist hsh
  step with sum_repaid_usd_nonneg env v (legLe_usd_nonneg hS hf fun e he => (hok e he).1)
    (by simp only at hle; linarith) as ⟨w, hw, _⟩
  exact ⟨fun h => h.elim, fun _ => ⟨⟨k, hsh, hle, hnk, fun h => by cases h⟩, hw, by rw [hw]; exact hnk rfl, by rwa [hw]⟩⟩
theorem LegLe.legUnit {e x : types.RepayEntry} (h : LegLe e x) : legUnit x = legUnit e := by
  rcases h with rfl | ⟨_, _, rfl, -⟩ <;> rfl
theorem LegLe.feed {e x : types.RepayEntry} (h : LegLe e x) : x.feed = e.feed := by
  rcases h with rfl | ⟨_, _, rfl, -⟩ <;> rfl
theorem LegLe.market_index {e x : types.RepayEntry} (h : LegLe e x) : x.market_index = e.market_index := by
  rcases h with rfl | ⟨_, _, rfl, -⟩ <;> rfl
theorem rp_forall2_map_eq {S out : List types.RepayEntry} (h : List.Forall₂ LegLe S out)
    (f : types.RepayEntry → Int) (hf : ∀ e x, LegLe e x → f x = f e) : out.map f = S.map f := by
  induction h with | nil => rfl | cons hxy _ ih => simp [ih, hf _ _ hxy]
theorem rp_lsum_sublist_le {α : Type} {f : α → Int} {S L : List α} (h : S.Sublist L)
    (hf : ∀ x ∈ L, 0 ≤ f x) : lsum f S ≤ lsum f L :=
  (h.map f).sum_le_sum fun _ ha => by obtain ⟨x, hx, rfl⟩ := List.mem_map.mp ha; exact hf x hx
private theorem normalize_trim_spec (env : Env) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (es : List types.RepayEntry) (rs : List types.PaymentTuple) (tot I : math.fp.Wad)
    (hlen : es.length < 2^32) (htot : tot.val = usdSum es) (hI0 : 0 ≤ I.val)
    (hok : ∀ e ∈ es, ExcessLegOK (decide (snap.total_collateral.val < snap.total_debt.val)) e)
    (hzero : ∀ e ∈ es, e.amount.val ≤ 0 → e.usd_wad.val = 0) :
    (if decide (snap.total_debt.val ≤ I.val) = true then ok (rs, es)
      else if decide (I.val < tot.val) = true then do
        let excess_usd ← math.fp.Wad.checked_sub tot env I
        let (repaid_tokens1, refunds4) ←
          positions.liquidation.math.process_excess_payment env es rs excess_usd
            (decide (snap.total_collateral.val < snap.total_debt.val))
        ok (refunds4, repaid_tokens1)
      else ok (rs, es)) ⦃ out =>
      ∃ new, out.1 = rs ++ new ∧ (∃ S, S.Sublist es ∧ List.Forall₂ LegLe S out.2) ∧
        amtSum out.2 + refSum new = amtSum es ∧ usdSum out.2 ≤ usdSum es ∧
        (snap.total_debt.val ≤ I.val → out.2 = es ∧ new = []) ∧
        (¬ snap.total_debt.val ≤ I.val → snap.total_collateral.val < snap.total_debt.val →
          usdSum out.2 ≤ I.val) ∧
        (¬ snap.total_debt.val ≤ I.val → snap.total_debt.val ≤ snap.total_collateral.val →
          min (usdSum es) I.val ≤ usdSum out.2) ⦄ := by
  have hid : ∃ S, S.Sublist es ∧ List.Forall₂ LegLe S es :=
    ⟨es, .refl _, List.forall₂_same.mpr fun _ _ => Or.inl rfl⟩
  by_cases hfc : snap.total_debt.val ≤ I.val
  · rw [ite_eq_left (by simpa using hfc), WP.spec_ok]
    exact ⟨[], by simp, hid, by simp [refSum], le_refl _, fun _ => ⟨rfl, rfl⟩,
      fun h => absurd hfc h, fun h => absurd hfc h⟩
  rw [ite_eq_right (by simpa using hfc)]
  by_cases hgt : I.val < tot.val
  swap
  · rw [ite_eq_right (by simpa using hgt), WP.spec_ok]
    exact ⟨[], by simp, hid, by simp [refSum], le_refl _, fun h => absurd h hfc,
      fun _ _ => by rw [← htot]; omega, fun _ _ => min_le_left _ _⟩
  rw [ite_eq_left (by simpa using hgt)]; unfold math.fp.Wad.checked_sub
  step with checked_sub_nonneg_spec env tot I hI0 hgt.le as ⟨ex, hex⟩
  apply WP.spec_bind (process_excess_payment_spec env es rs ex
    (decide (snap.total_collateral.val < snap.total_debt.val)) hlen (by omega) hok)
  rintro ⟨v, v1⟩ ⟨k, hsh, hle, hnk, hk⟩
  apply (WP.spec_ok (v1, v)).mpr
  obtain ⟨new, hnew, hcons⟩ := excess_tokens_conserved hsh
  obtain ⟨S, hS, hf⟩ := excess_sublist hsh
  refine ⟨new, hnew, ⟨S, hS, hf⟩, hcons, hle, fun h => absurd h hfc, fun _ hins => ?_, fun _ hsol => ?_⟩
  · rcases hk (by simp [hins]) with h | ⟨-, hall⟩
    · simp only at h; rw [hex, htot] at h; linarith
    · suffices usdSum v = 0 by simp only; rw [this]; exact hI0
      refine List.sum_eq_zero fun y hy => ?_
      obtain ⟨x, hx, rfl⟩ := List.mem_map.mp hy
      obtain ⟨s, hs, hsx⟩ := rp_forall2_mem_right hf x hx
      rcases hall x hx with ha | hu
      · rcases hsx with rfl | ⟨_, _, rfl, ha', -⟩
        · exact hzero x (hS.subset hs) ha
        · simp at ha; omega
      · exact hu
  · have hnk' := hnk (by simp; omega); simp only at hnk' ⊢
    rw [hex, htot] at hnk'; exact le_trans (min_le_right _ _) (by linarith)
theorem normalize_tail_spec (env : Env) (acc : types.Account)
    (snap : positions.liquidation.curve.LiquidationSnapshot) (es : List types.RepayEntry)
    (rs : List types.PaymentTuple) (tot I : math.fp.Wad) (bonus : math.fp.Bps) (c2 : context.Context)
    (hlen : es.length < 2^32) (htot : tot.val = usdSum es) (hI0 : 0 ≤ I.val)
    (hok : ∀ e ∈ es, ExcessLegOK (decide (snap.total_collateral.val < snap.total_debt.val)) e)
    (hfeed : ∀ e ∈ es, e.feed.asset_decimals.val ≤ 18 ∧ 0 ≤ e.feed.price_wad.val)
    (hzero : ∀ e ∈ es, e.amount.val ≤ 0 → e.usd_wad.val = 0) (hfit : usdSum es + lsum legUnit es < 2^127)
    (hrep : ∀ l c, ∃ r, positions.liquidation.math.repays_every_debt_leg env acc l c = ok r) :
    (do
      let (refunds3, final_repayment_tokens) ←
        if decide (snap.total_debt.val ≤ I.val) = true then ok (rs, es)
        else
          if decide (I.val < tot.val) = true then do
            let excess_usd ← math.fp.Wad.checked_sub tot env I
            let (repaid_tokens1, refunds4) ←
              positions.liquidation.math.process_excess_payment env es rs excess_usd
                (decide (snap.total_collateral.val < snap.total_debt.val))
            ok (refunds4, repaid_tokens1)
          else ok (rs, es)
      let repay_usd ← positions.liquidation.math.sum_repaid_usd env final_repayment_tokens
      let seize_all ←
        if decide (snap.total_collateral.val < snap.total_debt.val) = true then
          if decide ((math.fp.Wad.ZERO : Std.I128).val < repay_usd.val) = true then do
            let w ← positions.liquidation.math.one_unit_per_leg_usd env final_repayment_tokens
            let w1 ← math.fp.Wad.checked_add repay_usd env w
            ok (decide (I.val ≤ w1.val))
          else ok false
        else ok false
      if decide (snap.total_debt.val ≤ I.val) = true then do
        let (repays_all_debt, cache3) ←
          positions.liquidation.math.repays_every_debt_leg env acc final_repayment_tokens c2
        ok (({ repaid := final_repayment_tokens, refunds := refunds3, repay_usd := repay_usd,
               bonus := bonus, full_close := decide (snap.total_debt.val ≤ I.val),
               repays_all_debt := repays_all_debt, seize_all := seize_all } :
               positions.liquidation.math.NormalizedRepaymentPlan), cache3)
      else
        ok (({ repaid := final_repayment_tokens, refunds := refunds3, repay_usd := repay_usd,
               bonus := bonus, full_close := decide (snap.total_debt.val ≤ I.val),
               repays_all_debt := false, seize_all := seize_all } :
               positions.liquidation.math.NormalizedRepaymentPlan), c2)) ⦃ res =>
      ∃ new, res.1.refunds = rs ++ new ∧
        (∃ S, S.Sublist es ∧ List.Forall₂ LegLe S res.1.repaid) ∧
        amtSum res.1.repaid + refSum new = amtSum es ∧
        res.1.repay_usd.val = usdSum res.1.repaid ∧ res.1.repay_usd.val ≤ usdSum es ∧
        res.1.bonus = bonus ∧ res.1.full_close = decide (snap.total_debt.val ≤ I.val) ∧
        (res.1.full_close = true → res.1.repaid = es ∧ new = []) ∧
        (res.1.seize_all = true → snap.total_collateral.val < snap.total_debt.val) ∧
        (res.1.full_close = false → snap.total_collateral.val < snap.total_debt.val →
          res.1.repay_usd.val ≤ I.val) ∧
        (res.1.full_close = false → snap.total_debt.val ≤ snap.total_collateral.val →
          min (usdSum es) I.val ≤ res.1.repay_usd.val) ⦄ := by
  have hU0 : 0 ≤ lsum legUnit es := List.sum_nonneg fun x hx => by
    obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact unitUsd_nonneg _ _ (hfeed y hy).2
  apply WP.spec_bind (normalize_trim_spec env snap es rs tot I hlen htot hI0 hok hzero)
  rintro ⟨r3, fin⟩ ⟨new, hnew, ⟨S, hS, hf⟩, hcons, hle, hfull, hins_le, hsol_ge⟩
  simp only at hnew hf hcons hle hfull hins_le hsol_ge
  step with sum_repaid_usd_nonneg env fin (legLe_usd_nonneg hS hf fun e he => (hok e he).1)
    (by linarith) as ⟨w, hw, hw0⟩
  have hunit : lsum legUnit fin ≤ lsum legUnit es := by
    have : lsum legUnit fin = lsum legUnit S := by
      unfold lsum; rw [rp_forall2_map_eq hf legUnit fun _ _ h => h.legUnit]
    rw [this]; exact rp_lsum_sublist_le hS fun x hx => unitUsd_nonneg _ _ (hfeed x hx).2
  have hfin_feed : ∀ x ∈ fin, x.feed.asset_decimals.val ≤ 18 ∧ 0 ≤ x.feed.price_wad.val := fun x hx => by
    obtain ⟨s, hs, hsx⟩ := rp_forall2_mem_right hf x hx; rw [hsx.feed]; exact hfeed s (hS.subset hs)
  have hseize : (if decide (snap.total_collateral.val < snap.total_debt.val) = true then
        if decide ((math.fp.Wad.ZERO : Std.I128).val < w.val) = true then do
          let w2 ← positions.liquidation.math.one_unit_per_leg_usd env fin
          let w1 ← math.fp.Wad.checked_add w env w2
          ok (decide (I.val ≤ w1.val))
        else ok false
      else ok false) ⦃ sa => sa = true → snap.total_collateral.val < snap.total_debt.val ⦄ := by
    by_cases hins : snap.total_collateral.val < snap.total_debt.val
    · simp only [hins, decide_true, ↓reduceIte]; split
      · have hUf0 : 0 ≤ lsum legUnit fin := List.sum_nonneg fun x hx => by
          obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact unitUsd_nonneg _ _ (hfin_feed y hy).2
        step with one_unit_per_leg_usd_spec env fin hfin_feed (by linarith) as ⟨u, hu⟩
        unfold math.fp.Wad.checked_add
        step with checked_add_raw_spec env w u (by rw [hu, hw]; constructor <;> linarith) as ⟨t, ht⟩
        simp
      · simp
    · simp [hins]
  apply WP.spec_bind hseize; intro sa hsa
  by_cases hfc : snap.total_debt.val ≤ I.val
  · rw [ite_eq_left (by simpa using hfc)]
    obtain ⟨⟨rad, c3⟩, hr⟩ := hrep fin c2; rw [hr]; simp only [bind_ok]; apply (WP.spec_ok _).mpr
    exact ⟨new, hnew, ⟨S, hS, hf⟩, hcons, hw, by show w.val ≤ _; rwa [hw], rfl, rfl,
      fun _ => hfull hfc, hsa, fun h => absurd h (by simp [hfc]), fun h => absurd h (by simp [hfc])⟩
  · rw [ite_eq_right (by simpa using hfc)]; apply (WP.spec_ok _).mpr
    exact ⟨new, hnew, ⟨S, hS, hf⟩, hcons, hw, by show w.val ≤ _; rwa [hw], rfl, rfl,
      fun h => absurd h (by simp [hfc]), hsa,
      fun _ hins => by show w.val ≤ I.val; rw [hw]; exact hins_le hfc hins,
      fun _ hsol => by show _ ≤ w.val; rw [hw]; exact hsol_ge hfc hsol⟩
noncomputable def legUnitP (ctx : context.Context) (l : types.HubAssetKey × Std.I128) : Int :=
  unitUsd (decOf ctx l.1.asset) (priceOf ctx l.1.asset)
theorem rp_forall2_lsum_eq {α β : Type} {R : α → β → Prop} {f : α → Int} {g : β → Int}
    (hfg : ∀ a b, R a b → g b = f a) : ∀ {l₁ : List α} {l₂ : List β}, List.Forall₂ R l₁ l₂ → lsum g l₂ = lsum f l₁
  | _, _, .nil => rfl
  | _, _, .cons hab hrest => by simp [lsum_cons, rp_forall2_lsum_eq hfg hrest, hfg _ _ hab]
theorem rp_usdSum_eq_lsum (l : List types.RepayEntry) : usdSum l = lsum (fun e => e.usd_wad.val) l := rfl
def NormSpec (ctx : context.Context) (acc : types.Account) (P : List (types.HubAssetKey × Std.I128))
    (env : Env) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds) (curve : positions.liquidation.curve.LiquidationCurve)
    (plan : positions.liquidation.math.NormalizedRepaymentPlan) : Prop :=
  ∃ es rs new,
    List.Forall₂ (RepayEntryOf ctx acc) P es ∧
    List.Forall₂ (RefundOf ctx acc) (overpaid ctx acc P) rs ∧
    plan.refunds = rs ++ new ∧
    (∃ S, S.Sublist es ∧ List.Forall₂ LegLe S plan.repaid) ∧
    amtSum plan.repaid + refSum new = amtSum es ∧
    plan.repay_usd.val = usdSum plan.repaid ∧
    plan.repay_usd.val ≤ lsum (legUsd ctx acc) P ∧
    (plan.full_close = true → plan.repaid = es ∧ new = []) ∧
    (plan.seize_all = true → snap.total_collateral.val < snap.total_debt.val) ∧
    ∃ q : math.fp.Wad,
      positions.liquidation.curve.estimate_liquidation_amount env snap bb curve = ok (q, plan.bonus) ∧
      0 ≤ q.val ∧ q.val ≤ snap.total_debt.val ∧ 0 ≤ plan.bonus.val ∧ plan.bonus.val ≤ bb.max.val ∧
      (snap.total_collateral.val < snap.total_debt.val →
        (plan.full_close = true ↔ snap.total_debt.val ≤ q.val) ∧
        (plan.full_close = false → plan.repay_usd.val ≤ q.val)) ∧
      (snap.total_debt.val ≤ snap.total_collateral.val → plan.full_close = false →
        ∃ I : Int, I < snap.total_debt.val ∧ min (lsum (legUsd ctx acc) P) I ≤ plan.repay_usd.val)
theorem normalize_repayment_plan_spec (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (snap : positions.liquidation.curve.LiquidationSnapshot) (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) (ctx : context.Context)
    (P : List (types.HubAssetKey × Std.I128)) (hagg : payment_legs.aggregate_positive_payments env raw = ok P)
    (hok : ∀ l ∈ P, RepayLegOK ctx acc l) (htrim : ∀ l ∈ P, RepayLegTrimOK ctx acc l) (hlen : P.length < 2^32)
    (hfit : lsum (legUsd ctx acc) P + lsum (legUnitP ctx) P < 2^127) (hd : EstDomain snap bb curve)
    (hwu : ∀ (q : math.fp.Wad) (b : math.fp.Bps), 0 ≤ q.val → q.val < snap.total_debt.val →
      snap.total_debt.val ≤ snap.total_collateral.val → 0 ≤ b.val → b.val ≤ bb.max.val →
      ∃ r : math.fp.Wad × context.Context,
        positions.liquidation.math.whole_unit_repayment env acc snap q b ctx = ok r ∧ 0 ≤ r.1.val)
    (hrep : ∀ l c, ∃ r, positions.liquidation.math.repays_every_debt_leg env acc l c = ok r) :
    positions.liquidation.math.normalize_repayment_plan env acc raw snap bb curve ctx ⦃ res =>
      NormSpec ctx acc P env snap bb curve res.1 ⦄ := by
  have hU0 : 0 ≤ lsum (legUnitP ctx) P := List.sum_nonneg fun x hx => by
    obtain ⟨y, hy, rfl⟩ := List.mem_map.mp hx; exact unitUsd_nonneg _ _ (hok y hy).2.2.1.2.2.1
  obtain ⟨⟨⟨tot, es⟩, rs0, c1⟩, hcalc, hc1, htot, ⟨rs, hrs, hrf⟩, hes⟩ :=
    spec_imp_eq_ok (calculate_repayment_amounts_spec env raw acc [] ctx P hagg hok (by linarith))
  obtain ⟨⟨q, bonus⟩, hest, hq0, hqD, hb0, hbm, -, -⟩ :=
    spec_imp_eq_ok (estimate_liquidation_amount_contract env snap bb curve hd)
  simp only [List.nil_append] at hc1 htot hrs hes hq0 hqD hb0 hbm; subst c1 rs0
  have hlen' : es.length < 2^32 := by rwa [← hes.length_eq]
  have hsum : usdSum es = lsum (legUsd ctx acc) P :=
    rp_forall2_lsum_eq (fun l e (h : RepayEntryOf ctx acc l e) => h.2.2.1) hes
  have hunits : lsum legUnit es = lsum (legUnitP ctx) P :=
    rp_forall2_lsum_eq (fun l e (h : RepayEntryOf ctx acc l e) => by
      unfold legUnit legUnitP; rw [h.2.2.2.2.1, h.2.2.2.1]) hes
  have htot' : tot.val = usdSum es := by rwa [hsum]
  have hok' : ∀ (b : Bool), ∀ e ∈ es, ExcessLegOK b e := fun b e he => by
    obtain ⟨l, hl, hle⟩ := rp_forall2_mem_right hes e he
    exact entry_excess_ok ctx acc l e b (hok l hl) (htrim l hl) hle
  have hfeed : ∀ e ∈ es, e.feed.asset_decimals.val ≤ 18 ∧ 0 ≤ e.feed.price_wad.val := fun e he => by
    obtain ⟨l, hl, hle⟩ := rp_forall2_mem_right hes e he
    rw [hle.2.2.2.2.1, hle.2.2.2.1]; exact ⟨(hok l hl).2.2.2.1, (hok l hl).2.2.1.2.2.1⟩
  have hzero : ∀ e ∈ es, e.amount.val ≤ 0 → e.usd_wad.val = 0 := fun e he ha => by
    obtain ⟨l, hl, hle⟩ := rp_forall2_mem_right hes e he
    rw [hle.2.2.1]; rw [hle.2.1] at ha; exact legUsd_zero_of_pay_nonpos ctx acc l (hok l hl) ha
  have hfit' : usdSum es + lsum legUnit es < 2^127 := by rwa [hsum, hunits]
  let go (I : math.fp.Wad) (c' : context.Context) (hI0 : 0 ≤ I.val)
      (hIq : snap.total_collateral.val < snap.total_debt.val → I = q) :=
    WP.spec_mono (normalize_tail_spec env acc snap es rs tot I bonus c' hlen' htot' hI0
      (hok' _) hfeed hzero hfit' hrep)
      fun res ⟨new, hnew, hsub, hcons, hrepay, hle, hbon, hfc, hfull, hsa, hins, hsol⟩ =>
        (⟨es, rs, new, hes, hrf, hnew, hsub, hcons, hrepay, by rwa [← hsum], hfull, hsa, q,
          by rwa [hbon], hq0, hqD, by rwa [hbon], by rwa [hbon],
          fun hC => by have hIeq := hIq hC; subst hIeq; exact ⟨by simp [hfc], fun hf => hins hf hC⟩,
          fun hC hf => ⟨I.val, by rw [hfc] at hf; simpa using hf, by rw [← hsum]; exact hsol hf hC⟩⟩ :
          NormSpec ctx acc P env snap bb curve res.1)
  unfold positions.liquidation.math.normalize_repayment_plan
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new, bind_ok, hcalc, hest, wad_lt, wad_ge, wad_gt, Std.uncurry_apply_pair]
  by_cases hins : snap.total_collateral.val < snap.total_debt.val
  · rw [ite_eq_left (by simpa using hins)]; simp only [bind_ok, Std.uncurry_apply_pair]
    exact go q ctx hq0 fun _ => rfl
  · rw [ite_eq_right (by simpa using hins)]
    by_cases hqD' : snap.total_debt.val ≤ q.val
    · rw [ite_eq_left (by simpa using hqD')]; simp only [bind_ok, Std.uncurry_apply_pair]
      exact go q ctx hq0 fun h => absurd h hins
    · rw [ite_eq_right (by simpa using hqD')]
      obtain ⟨⟨r, c3⟩, hr, hr0⟩ := hwu q bonus hq0 (by omega) (by omega) hb0 hbm
      rw [hr]; simp only [bind_ok, Std.uncurry_apply_pair]
      exact go r c3 hr0 fun h => absurd h hins
theorem legPay_nonneg (ctx : context.Context) (acc : types.Account)
    (l : types.HubAssetKey × Std.I128) (h : RepayLegOK ctx acc l) : 0 ≤ legPay ctx acc l := by
  obtain ⟨-, -, ⟨hs, hi, -, -, -⟩, -, ha, -⟩ := h
  exact le_min ha.le (debtTokens_nonneg ctx acc l.1 hs hi)
theorem repayment_plan_spec (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (snap : positions.liquidation.curve.LiquidationSnapshot) (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) (ctx : context.Context)
    (P : List (types.HubAssetKey × Std.I128)) (hagg : payment_legs.aggregate_positive_payments env raw = ok P)
    (hok : ∀ l ∈ P, RepayLegOK ctx acc l) (htrim : ∀ l ∈ P, RepayLegTrimOK ctx acc l) (hlen : P.length < 2^32)
    (hfit : lsum (legUsd ctx acc) P + lsum (legUnitP ctx) P < 2^127) (hd : EstDomain snap bb curve)
    (hwu : ∀ (q : math.fp.Wad) (b : math.fp.Bps), 0 ≤ q.val → q.val < snap.total_debt.val →
      snap.total_debt.val ≤ snap.total_collateral.val → 0 ≤ b.val → b.val ≤ bb.max.val →
      ∃ r : math.fp.Wad × context.Context,
        positions.liquidation.math.whole_unit_repayment env acc snap q b ctx = ok r ∧ 0 ≤ r.1.val)
    (hrep : ∀ l c, ∃ r, positions.liquidation.math.repays_every_debt_leg env acc l c = ok r) :
    positions.liquidation.math.normalize_repayment_plan env acc raw snap bb curve ctx ⦃ res =>
      (∀ x ∈ res.1.repaid, ∃ l ∈ P, x.hub_asset = l.1 ∧
        0 ≤ x.amount.val ∧ x.amount.val ≤ debtTokens ctx acc l.1 ∧ x.amount.val ≤ l.2.val ∧
        0 ≤ x.usd_wad.val ∧ x.usd_wad.val ≤ legUsd ctx acc l ∧ x.feed.price_wad.val = priceOf ctx l.1.asset ∧
        x.feed.asset_decimals.val = decOf ctx l.1.asset ∧ x.market_index.borrow_index.val = borrowIndexOf ctx l.1) ∧
      amtSum res.1.repaid + refSum res.1.refunds = lsum (fun l => l.2.val) P ∧
      res.1.repay_usd.val = usdSum res.1.repaid ∧
      0 ≤ res.1.repay_usd.val ∧ res.1.repay_usd.val ≤ lsum (legUsd ctx acc) P ∧ res.1.repaid.length ≤ P.length ∧
      NormSpec ctx acc P env snap bb curve res.1 ⦄ := by
  refine WP.spec_mono (normalize_repayment_plan_spec env acc raw snap bb curve ctx P hagg hok htrim
    hlen hfit hd hwu hrep) fun res hn => ?_
  have hn' := hn
  obtain ⟨es, rs, new, hes, hrf, hrefs, ⟨S, hS, hf⟩, hcons, hrepay, hle, -, -, -⟩ := hn
  have hes_nn : ∀ e ∈ es, 0 ≤ e.usd_wad.val := fun e he => by
    obtain ⟨l, hl, hle⟩ := rp_forall2_mem_right hes e he; rw [hle.2.2.1]; exact legUsd_nonneg ctx acc l (hok l hl)
  refine ⟨fun x hx => ?_, ?_, hrepay, ?_, hle, by rw [← hf.length_eq, hes.length_eq]; exact hS.length_le, hn'⟩
  · obtain ⟨s, hs, hsx⟩ := rp_forall2_mem_right hf x hx
    obtain ⟨l, hl, h1, h2, h3, h4, h5, h6⟩ := rp_forall2_mem_right hes s (hS.subset hs)
    have hlok := hok l hl
    have hdeb := repay_entry_le_debt ctx acc l s ⟨h1, h2, h3, h4, h5, h6⟩
    refine ⟨l, hl, by rw [hsx.hub_asset, h1], ?_, le_trans hsx.amount_le hdeb.1,
      le_trans hsx.amount_le hdeb.2, legLe_usd_nonneg hS hf hes_nn x hx, by rw [← h3]; exact hsx.usd_le,
      by rw [hsx.feed, h4], by rw [hsx.feed, h5], by rw [hsx.market_index, h6]⟩
    rcases hsx with rfl | ⟨_, _, rfl, ha, -⟩
    · rw [h2]; exact legPay_nonneg ctx acc l hlok
    · exact ha.le
  · have hcalc := calc_tokens_conserved ctx acc P es rs hes hrf
    rw [hrefs]; simp only [refSum, List.map_append, List.sum_append] at hcons hcalc ⊢; linarith
  · rw [hrepay]; simpa using (usdSum_take_bounds res.1.repaid (legLe_usd_nonneg hS hf hes_nn) res.1.repaid.length).1
structure WholeUnitAcctDom (ctx : context.Context) (acc : types.Account)
    (snap : positions.liquidation.curve.LiquidationSnapshot) : Prop where
  Dmax : snap.total_debt.val ≤ 10^33
  slen : (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).length < 2^32
  supply : ∀ e ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
    ∃ pr ix, mapLookup ctx.token_prices e.1.asset = some pr ∧
      mapLookup ctx.market_indexes e.1 = some ix ∧
      pr.asset_decimals.val ≤ 18 ∧ 0 ≤ pr.price_wad.val ∧ pr.price_wad.val ≤ 10^36 ∧
      0 ≤ e.2.scaled_amount.val ∧ 0 ≤ ix.supply_index.val ∧
      e.2.scaled_amount.val * ix.supply_index.val ≤ 2^126 * 10^27
  borrow : ∀ k ∈ (acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst,
    UnitKeyOK ctx k
  ufit : snap.total_debt.val +
    lsum (keyUnit ctx) ((acc.borrow_positions : List (types.HubAssetKey × types.DebtPositionRaw)).map Prod.fst) < 2^127
theorem whole_unit_returns (env : Env) (acc : types.Account) (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds) (ctx : context.Context)
    (hd : WholeUnitAcctDom ctx acc snap) (hmax : bb.max.val ≤ 10^4 * (10^4 - 1)) :
    ∀ (q : math.fp.Wad) (b : math.fp.Bps), 0 ≤ q.val → q.val < snap.total_debt.val →
      snap.total_debt.val ≤ snap.total_collateral.val → 0 ≤ b.val → b.val ≤ bb.max.val →
      ∃ r : math.fp.Wad × context.Context,
        positions.liquidation.math.whole_unit_repayment env acc snap q b ctx = ok r ∧ 0 ≤ r.1.val := by
  intro q b hq0 hqD _ hb0 hbm
  obtain ⟨hDmax, hslen, hsup, hbor, hufit⟩ := hd
  obtain ⟨r, hr, hpost⟩ := spec_imp_eq_ok (whole_unit_repayment_spec env acc snap q b ctx
    ⟨hq0, hqD, by linarith, hb0, by linarith, hslen, hsup, hbor, by nlinarith, hufit⟩)
  exact ⟨r, hr, le_trans hq0 hpost.2.1⟩
end ControllerAeneas.Proofs
