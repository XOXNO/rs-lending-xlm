import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.Model
import ControllerAeneas.Proofs.Value
import ControllerAeneas.Proofs.FloorCeilCore

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

namespace ControllerAeneas.Proofs

def VD (s i p : Int) : Prop :=
  0 ≤ s ∧ 0 ≤ i ∧ 0 ≤ p ∧ s * i + 10^27 ≤ 2^127 * 10^27 ∧
  (s * i + 2 * 10^27 * 10^9) * p + 10^18 * 10^27 * 10^9 ≤ 2^127 * (10^18 * 10^27 * 10^9)

def fv (s i p : Int) : Int := s * i / 10^27 / 10^9 * p / 10^18
def huD (n d : Int) : Int := (2 * n + d) / (2 * d)
def huv (s i p : Int) : Int := huD (huD (huD (s * i) (10^27)) (10^9) * p) (10^18)
def clD (n d : Int) : Int := (n + d - 1) / d
def cv (s i p : Int) : Int := clD (clD (clD (s * i) (10^27)) (10^9) * p) (10^18)

theorem isFloor_eq {n d q : Int} (hd : 0 < d) (h : IsFloor n d q) : q = n / d :=
  FixedPoint.Rounding.isFloor_eq_ediv hd h

theorem isHalfUp_eq {n d q : Int} (hd : 0 < d) (h : IsHalfUp n d q) : q = huD n d :=
  isFloor_eq (by omega) ((IsHalfUp.iff_isFloor hd).mp h)

theorem isCeil_eq {n d q : Int} (hd : 0 < d) (h : IsCeil n d q) : q = clD n d :=
  FixedPoint.Rounding.isCeil_eq_add_sub_one_ediv hd h

theorem cv_nonneg (s i p : Int) (hs : 0 ≤ s) (hi : 0 ≤ i) (hp : 0 ≤ p) : 0 ≤ cv s i p := by
  unfold cv clD
  have h1 : 0 ≤ (s * i + 10^27 - 1) / 10^27 := Int.ediv_nonneg (by nlinarith [mul_nonneg hs hi]) (by norm_num)
  have h2 : 0 ≤ ((s * i + 10^27 - 1) / 10^27 + 10^9 - 1) / 10^9 := Int.ediv_nonneg (by omega) (by norm_num)
  exact Int.ediv_nonneg (by nlinarith [mul_nonneg h2 hp]) (by norm_num)

theorem pvf_val (env : Env) (s i p : Std.I128) (h : VD s.val i.val p.val) :
    rates.value.position_value_floor env s i p ⦃ v => v.val = fv s.val i.val p.val ⦄ := by
  obtain ⟨hs, hi, hp, hA, hB⟩ := h
  apply WP.spec_mono (position_value_floor_spec env s i p hs hi hp hA hB)
  rintro v ⟨f1, f2, h1, h2, h3⟩; unfold fv
  rw [isFloor_eq (by norm_num) h3, isFloor_eq (by norm_num) h2, isFloor_eq (by norm_num) h1]

theorem pv_val (env : Env) (s i p : Std.I128) (h : VD s.val i.val p.val) :
    rates.value.position_value env s i p ⦃ v => v.val = huv s.val i.val p.val ⦄ := by
  obtain ⟨hs, hi, hp, hA, hB⟩ := h
  apply WP.spec_mono (position_value_spec env s i p hs hi hp hA hB)
  rintro v ⟨f1, f2, h1, h2, h3⟩; unfold huv
  rw [isHalfUp_eq (by norm_num) h3, isHalfUp_eq (by norm_num) h2, isHalfUp_eq (by norm_num) h1]

theorem pvc_val (env : Env) (s i p : Std.I128) (h : VD s.val i.val p.val) :
    rates.value.position_value_ceil env s i p ⦃ v => v.val = cv s.val i.val p.val ⦄ := by
  obtain ⟨hs, hi, hp, hA, hB⟩ := h
  apply WP.spec_mono (position_value_ceil_spec env s i p hs hi hp hA hB)
  rintro v ⟨f1, f2, h1, h2, h3⟩; unfold cv
  rw [isCeil_eq (by norm_num) h3, isCeil_eq (by norm_num) h2, isCeil_eq (by norm_num) h1]

theorem chains_bounds (s i p : Std.I128) (h : VD s.val i.val p.val) :
    0 ≤ fv s.val i.val p.val ∧ fv s.val i.val p.val ≤ huv s.val i.val p.val ∧
    huv s.val i.val p.val ≤ cv s.val i.val p.val ∧ cv s.val i.val p.val < 2^127 ∧
    fv s.val i.val p.val * (10^27 * 10^9 * 10^18) ≤ s.val * i.val * p.val ∧
    s.val * i.val * p.val ≤ cv s.val i.val p.val * (10^27 * 10^9 * 10^18) := by
  obtain ⟨hs, hi, hp, hA, hB⟩ := h
  obtain ⟨vf, v, vc, e1, e2, e3, l1, l2⟩ := position_value_bracket () s i p hs hi hp hA hB
  obtain ⟨vf', vc', e1', e3', x1, x2⟩ := position_value_floor_ceil_exact () s i p hs hi hp hA hB
  have hf := pvf_val () s i p ⟨hs, hi, hp, hA, hB⟩; rw [e1, WP.spec_ok] at hf
  have hh := pv_val () s i p ⟨hs, hi, hp, hA, hB⟩; rw [e2, WP.spec_ok] at hh
  have hc := pvc_val () s i p ⟨hs, hi, hp, hA, hB⟩; rw [e3, WP.spec_ok] at hc
  rw [e1, ok.injEq] at e1'; rw [e3, ok.injEq] at e3'; subst e1' e3'
  have hvc := SorobanLeanAeneas.ResultLemmas.i128_bounds vc
  have f0 : 0 ≤ fv s.val i.val p.val :=
    Int.ediv_nonneg (mul_nonneg (Int.ediv_nonneg (Int.ediv_nonneg (mul_nonneg hs hi) (by norm_num)) (by norm_num)) hp) (by norm_num)
  exact ⟨f0, by omega, by omega, by omega, hf ▸ x1, hc ▸ x2⟩

noncomputable def priceOf (ctx : context.Context) (a : controller_soroban_sdk_aeneas_shim.Address) : Int :=
  match mapLookup ctx.token_prices a with | some r => r.price_wad.val | none => 0

noncomputable def supplyIndexOf (ctx : context.Context) (k : types.HubAssetKey) : Int :=
  match mapLookup ctx.market_indexes k with | some r => r.supply_index.val | none => 0

noncomputable def borrowIndexOf (ctx : context.Context) (k : types.HubAssetKey) : Int :=
  match mapLookup ctx.market_indexes k with | some r => r.borrow_index.val | none => 0

noncomputable def collFloor (ctx : context.Context) (e : types.HubAssetKey × types.AccountPosition) : Int :=
  fv e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset)
noncomputable def collHU (ctx : context.Context) (e : types.HubAssetKey × types.AccountPosition) : Int :=
  huv e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset)
noncomputable def collCeil (ctx : context.Context) (e : types.HubAssetKey × types.AccountPosition) : Int :=
  cv e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset)
noncomputable def ltvWeighted (ctx : context.Context) (e : types.HubAssetKey × types.AccountPosition) : Int :=
  collFloor ctx e * min e.2.loan_to_value.val e.2.liquidation_threshold.val / 10^4
noncomputable def ltWeighted (ctx : context.Context) (e : types.HubAssetKey × types.AccountPosition) : Int :=
  collFloor ctx e * e.2.liquidation_threshold.val / 10^4
noncomputable def collExact (ctx : context.Context) (e : types.HubAssetKey × types.AccountPosition) : Int :=
  e.2.scaled_amount.val * supplyIndexOf ctx e.1 * priceOf ctx e.1.asset

def SupplyLegOK (ctx : context.Context) (e : types.HubAssetKey × types.AccountPosition) : Prop :=
  Serves ctx e.1 ∧ VD e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset) ∧
  0 ≤ e.2.liquidation_threshold.val ∧ e.2.liquidation_threshold.val ≤ 10^4 ∧
  0 ≤ e.2.loan_to_value.val ∧ e.2.loan_to_value.val ≤ 10^4

def lsum {α : Type} (f : α → Int) (l : List α) : Int := (l.map f).sum

@[simp] theorem lsum_nil {α : Type} (f : α → Int) : lsum f [] = 0 := rfl
@[simp] theorem lsum_cons {α : Type} (f : α → Int) (a : α) (l : List α) :
    lsum f (a :: l) = f a + lsum f l := by simp [lsum]

private theorem lsum_nonneg_of {α : Type} {f : α → Int} {l : List α} (h : ∀ e ∈ l, 0 ≤ f e) :
    0 ≤ lsum f l :=
  List.sum_nonneg fun _ hx => let ⟨y, hy, hfy⟩ := List.mem_map.mp hx; hfy ▸ h y hy

theorem cached_price_served (ctx : context.Context) (a : controller_soroban_sdk_aeneas_shim.Address)
    (h : ∃ p, mapLookup ctx.token_prices a = some p) :
    ∃ f, context.Context.cached_price ctx a = ok (f, ctx) ∧ f.price.val = priceOf ctx a :=
  let ⟨p, hp⟩ := h; ⟨_, cached_price_ok ctx a p hp, by simp [priceOf, hp]⟩

theorem cached_index_served (ctx : context.Context) (k : types.HubAssetKey)
    (h : ∃ i, mapLookup ctx.market_indexes k = some i) :
    ∃ m, context.Context.cached_market_index ctx k = ok (m, ctx) ∧
      m.supply_index.val = supplyIndexOf ctx k ∧ m.borrow_index.val = borrowIndexOf ctx k :=
  let ⟨i, hi⟩ := h; ⟨_, cached_market_index_ok ctx k i hi, by simp [supplyIndexOf, hi], by simp [borrowIndexOf, hi]⟩

@[simp] theorem bps_min (a b : math.fp.Bps) :
    core.cmp.Ord.min.trait_default math.fp.Bps.Insts.CoreCmpOrd a b
      = ok (if b.val < a.val then b else a) := by
  simp only [core.cmp.Ord.min.trait_default, core.cmp.Ord.min.default, core.cmp.Ord.min_body,
    core.cmp.PartialOrd.lt.default, core.cmp.PartialOrd.lt_body,
    math.fp.Bps.Insts.CoreCmpPartialOrdBps.partial_cmp, math.fp.Bps.Insts.CoreCmpOrd.cmp,
    core.cmp.impls.OrdI128.cmp, bind_ok]
  by_cases h : b.val < a.val
  · simp [compare_lt_iff_lt.mpr h]; omega
  · simp [compare_lt_iff_lt, h]

theorem apply_to_wad_floor_val (env : Env) (rate : math.fp.Bps) (v : math.fp.Wad)
    (hr : 0 ≤ rate.val) (hrB : rate.val ≤ 10^4) (hv : 0 ≤ v.val) :
    math.fp.Bps.apply_to_wad_floor rate env v ⦃ r => r.val = v.val * rate.val / 10^4 ⦄ :=
  WP.spec_mono (apply_to_wad_floor_spec env rate v hr hrB hv) fun _ => isFloor_eq (by norm_num)

/-- The extracted production BPS floor operation is monotone over all
nonnegative `i128` WAD inputs, including both native and widened arithmetic
paths. This provides a source-level proof when the corresponding Wasm rule is
too costly for Sunbeam's local solver. -/
theorem apply_to_wad_floor_monotone (env : Env) (rate : math.fp.Bps)
    (v1 v2 : math.fp.Wad) (hr : 0 ≤ rate.val) (hrB : rate.val ≤ 10^4)
    (hv1 : 0 ≤ v1.val) (hv12 : v1.val ≤ v2.val) :
    math.fp.Bps.apply_to_wad_floor rate env v1 ⦃ r1 =>
      math.fp.Bps.apply_to_wad_floor rate env v2 ⦃ r2 =>
        r1.val ≤ r2.val ⦄ ⦄ :=
  WP.spec_mono (apply_to_wad_floor_val env rate v1 hr hrB hv1) fun _ h1 =>
    WP.spec_mono (apply_to_wad_floor_val env rate v2 hr hrB (by omega)) fun _ h2 => by
      rw [h1, h2]
      exact Int.ediv_le_ediv (by norm_num)
        (mul_le_mul_of_nonneg_right hv12 hr)

private theorem lsum_collCeil_nonneg (ctx : context.Context)
    (L : List (types.HubAssetKey × types.AccountPosition))
    (h : ∀ e ∈ L, SupplyLegOK ctx e) : 0 ≤ lsum (collCeil ctx) L :=
  lsum_nonneg_of fun _ hy => let ⟨_, ⟨hs, hi, hp, _, _⟩, _⟩ := h _ hy; cv_nonneg _ _ _ hs hi hp

private theorem weighted_coll_step_spec (env : Env) (rate : math.fp.Bps) (g : math.fp.Wad)
    (hr : 0 ≤ rate.val) (hrB : rate.val ≤ 10^4) (hg : 0 ≤ g.val) :
    math.fp.Bps.apply_to_wad_floor rate env g ⦃ w =>
      w.val = g.val * rate.val / 10^4 ∧ 0 ≤ w.val ∧ w.val ≤ g.val ⦄ :=
  WP.spec_mono (apply_to_wad_floor_val env rate g hr hrB hg) fun _ hw =>
    ⟨hw, hw ▸ Int.ediv_nonneg (mul_nonneg hg hr) (by norm_num),
      hw ▸ Int.ediv_le_of_le_mul (by norm_num) (by nlinarith)⟩

private theorem min_lt_ltv_props (pos : types.AccountPosition)
    (hlt0 : 0 ≤ pos.liquidation_threshold.val) (hltB : pos.liquidation_threshold.val ≤ 10^4)
    (hltv0 : 0 ≤ pos.loan_to_value.val) (hltvB : pos.loan_to_value.val ≤ 10^4) :
    let r := if pos.liquidation_threshold.val < pos.loan_to_value.val
      then pos.liquidation_threshold else pos.loan_to_value
    0 ≤ r.val ∧ r.val ≤ 10^4 ∧ r.val = min pos.loan_to_value.val pos.liquidation_threshold.val := by
  dsimp only; split <;> omega

theorem totals_loop_nil (env : Env) (ctx : context.Context) (t l w : math.fp.Wad) :
    risk.totals.calculate_account_risk_totals_body_loop [] env ctx t l w = ok (ctx, t, l, w) := by
  unfold risk.totals.calculate_account_risk_totals_body_loop; rw [loop]
  simp [risk.totals.calculate_account_risk_totals_body_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]

theorem totals_loop_spec (env : Env) (ctx : context.Context) :
    ∀ (L : List (types.HubAssetKey × types.AccountPosition)) (t l w : math.fp.Wad),
      (∀ e ∈ L, SupplyLegOK ctx e) →
      0 ≤ t.val → 0 ≤ l.val → 0 ≤ w.val →
      t.val + lsum (collCeil ctx) L < 2^127 →
      l.val + lsum (collCeil ctx) L < 2^127 →
      w.val + lsum (collCeil ctx) L < 2^127 →
      risk.totals.calculate_account_risk_totals_body_loop L env ctx t l w ⦃ r =>
        r.1 = ctx ∧ r.2.1.val = t.val + lsum (collHU ctx) L ∧
        r.2.2.1.val = l.val + lsum (ltvWeighted ctx) L ∧
        r.2.2.2.val = w.val + lsum (ltWeighted ctx) L ⦄ := by
  intro L; induction L with
  | nil => intro t l w _ _ _ _ _ _ _; rw [totals_loop_nil]; simp
  | cons e L ih =>
    intro t l w hok ht hl hw bt bl bw; obtain ⟨k, pos⟩ := e
    obtain ⟨hserve, hvd, hlt0, hltB, hltv0, hltvB⟩ := hok (k, pos) (by simp)
    have hrest : ∀ x ∈ L, SupplyLegOK ctx x := fun x hx => hok x (by simp [hx])
    obtain ⟨feed, hfeed, hfp⟩ := cached_price_served ctx k.asset hserve.1
    obtain ⟨mi, hmi, hms, -⟩ := cached_index_served ctx k hserve.2
    have hvd' : VD pos.scaled_amount.val mi.supply_index.val feed.price.val := by rwa [hms, hfp]
    obtain ⟨f0, fh, hc, cM, -, -⟩ := chains_bounds pos.scaled_amount mi.supply_index feed.price hvd'
    have hsum0 := lsum_collCeil_nonneg ctx L hrest
    rw [lsum_cons, show collCeil ctx (k, pos) = cv pos.scaled_amount.val mi.supply_index.val feed.price.val
      by simp [collCeil, hms, hfp]] at bt bl bw
    unfold risk.totals.calculate_account_risk_totals_body_loop; rw [loop]; dsimp only
    rw [risk.totals.calculate_account_risk_totals_body_loop.body]
    simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok]
    simp [hfeed, hmi, math.fp.Wad.checked_add]
    step with pv_val env pos.scaled_amount mi.supply_index feed.price hvd' as ⟨v, hv⟩
    step with pvf_val env pos.scaled_amount mi.supply_index feed.price hvd' as ⟨g, hg⟩
    step with checked_add_raw_spec env t v (by omega) as ⟨t1, ht1⟩
    obtain ⟨hmin0, hminB, hminv⟩ := min_lt_ltv_props pos hlt0 hltB hltv0 hltvB
    step with weighted_coll_step_spec env _ g hmin0 hminB (by omega) as ⟨w0, hw0, hw00, hw0le⟩
    step with checked_add_raw_spec env l w0 (by omega) as ⟨l1, hl1⟩
    step with weighted_coll_step_spec env _ g hlt0 hltB (by omega) as ⟨w2, hw2, hw20, hw2le⟩
    step with checked_add_raw_spec env w w2 (by omega) as ⟨w1, hw1⟩
    have hrec := ih t1 l1 w1 hrest (by omega) (by omega) (by omega) (by omega) (by omega) (by omega)
    unfold risk.totals.calculate_account_risk_totals_body_loop at hrec
    apply WP.spec_mono hrec
    rintro ⟨c, a1, a2, a3⟩ ⟨hc1, hc2, hc3, hc4⟩
    exact ⟨hc1, by simp [hc2, ht1, hv, collHU, hms, hfp]; ring,
      by simp [hc3, hl1, hw0, hminv, ltvWeighted, collFloor, hms, hfp, hg]; ring,
      by simp [hc4, hw1, hw2, ltWeighted, collFloor, hms, hfp, hg]; ring⟩

theorem totals_loop_nil' (env : Env) (ctx : context.Context) (a : math.fp.Wad) :
    risk.totals.calculate_ltv_collateral_wad_loop [] env ctx a = ok (a, ctx) := by
  unfold risk.totals.calculate_ltv_collateral_wad_loop; rw [loop]
  simp [risk.totals.calculate_ltv_collateral_wad_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]

theorem ltv_loop_spec (env : Env) (ctx : context.Context) :
    ∀ (L : List (types.HubAssetKey × types.AccountPosition)) (a : math.fp.Wad),
      (∀ e ∈ L, SupplyLegOK ctx e) → 0 ≤ a.val → a.val + lsum (collCeil ctx) L < 2^127 →
      risk.totals.calculate_ltv_collateral_wad_loop L env ctx a ⦃ r =>
        r.2 = ctx ∧ r.1.val = a.val + lsum (ltvWeighted ctx) L ⦄ := by
  intro L; induction L with
  | nil => intro a _ _ _; rw [totals_loop_nil']; simp
  | cons e L ih =>
    intro a hok ha ba; obtain ⟨k, pos⟩ := e
    obtain ⟨hserve, hvd, hlt0, hltB, hltv0, hltvB⟩ := hok (k, pos) (by simp)
    have hrest : ∀ x ∈ L, SupplyLegOK ctx x := fun x hx => hok x (by simp [hx])
    obtain ⟨feed, hfeed, hfp⟩ := cached_price_served ctx k.asset hserve.1
    obtain ⟨mi, hmi, hms, -⟩ := cached_index_served ctx k hserve.2
    have hvd' : VD pos.scaled_amount.val mi.supply_index.val feed.price.val := by rwa [hms, hfp]
    obtain ⟨f0, fh, hc, -, -, -⟩ := chains_bounds pos.scaled_amount mi.supply_index feed.price hvd'
    have hsum0 := lsum_collCeil_nonneg ctx L hrest
    rw [lsum_cons, show collCeil ctx (k, pos) = cv pos.scaled_amount.val mi.supply_index.val feed.price.val
      by simp [collCeil, hms, hfp]] at ba
    unfold risk.totals.calculate_ltv_collateral_wad_loop; rw [loop]; dsimp only
    rw [risk.totals.calculate_ltv_collateral_wad_loop.body]
    simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok]
    simp [hfeed, hmi, math.fp.Wad.checked_add]
    step with pvf_val env pos.scaled_amount mi.supply_index feed.price hvd' as ⟨g, hg⟩
    obtain ⟨hmin0, hminB, hminv⟩ := min_lt_ltv_props pos hlt0 hltB hltv0 hltvB
    step with weighted_coll_step_spec env _ g hmin0 hminB (by omega) as ⟨w0, hw0, hw00, hw0le⟩
    step with checked_add_raw_spec env a w0 (by omega) as ⟨a1, ha1⟩
    have hrec := ih a1 hrest (by omega) (by omega)
    unfold risk.totals.calculate_ltv_collateral_wad_loop at hrec
    apply WP.spec_mono hrec
    rintro ⟨r1, c⟩ ⟨hc1, hc2⟩
    exact ⟨hc1, by simp [hc2, ha1, hw0, hminv, ltvWeighted, collFloor, hms, hfp, hg]; ring⟩

def debtVal (v : risk.totals.DebtValue) (s i p : Int) : Int :=
  match v with | .HalfUp => huv s i p | .Ceil => cv s i p

noncomputable def debtLeg (v : risk.totals.DebtValue) (ctx : context.Context)
    (e : types.HubAssetKey × types.DebtPosition) : Int :=
  debtVal v e.2.scaled_amount.val (borrowIndexOf ctx e.1) (priceOf ctx e.1.asset)

noncomputable def debtExact (ctx : context.Context) (e : types.HubAssetKey × types.DebtPosition) : Int :=
  e.2.scaled_amount.val * borrowIndexOf ctx e.1 * priceOf ctx e.1.asset

def DebtLegOK (ctx : context.Context) (e : types.HubAssetKey × types.DebtPosition) : Prop :=
  Serves ctx e.1 ∧ VD e.2.scaled_amount.val (borrowIndexOf ctx e.1) (priceOf ctx e.1.asset)

theorem debtVal_spec (env : Env) (v : risk.totals.DebtValue) (s i p : Std.I128)
    (h : VD s.val i.val p.val) :
    risk.totals.DebtValue.apply v env s i p ⦃ r => r.val = debtVal v s.val i.val p.val ⦄ := by
  cases v <;> [exact pv_val env s i p h; exact pvc_val env s i p h]

theorem debt_loop_nil (env : Env) (ctx : context.Context) (v : risk.totals.DebtValue) (a : math.fp.Wad) :
    risk.totals.sum_debt_usd_loaded_loop [] env ctx v a = ok (a, ctx) := by
  unfold risk.totals.sum_debt_usd_loaded_loop; rw [loop]
  simp [risk.totals.sum_debt_usd_loaded_loop.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]

theorem debt_loop_spec (env : Env) (ctx : context.Context) (v : risk.totals.DebtValue) :
    ∀ (L : List (types.HubAssetKey × types.DebtPosition)) (a : math.fp.Wad),
      (∀ e ∈ L, DebtLegOK ctx e) → 0 ≤ a.val → a.val + lsum (debtLeg .Ceil ctx) L < 2^127 →
      risk.totals.sum_debt_usd_loaded_loop L env ctx v a ⦃ r =>
        r.2 = ctx ∧ r.1.val = a.val + lsum (debtLeg v ctx) L ⦄ := by
  intro L; induction L with
  | nil => intro a _ _ _; rw [debt_loop_nil]; simp
  | cons e L ih =>
    intro a hok ha ba; obtain ⟨k, pos⟩ := e
    obtain ⟨hserve, hvd⟩ := hok (k, pos) (by simp)
    have hrest : ∀ x ∈ L, DebtLegOK ctx x := fun x hx => hok x (by simp [hx])
    obtain ⟨feed, hfeed, hfp⟩ := cached_price_served ctx k.asset hserve.1
    obtain ⟨mi, hmi, -, hmb⟩ := cached_index_served ctx k hserve.2
    have hvd' : VD pos.scaled_amount.val mi.borrow_index.val feed.price.val := by rwa [hmb, hfp]
    obtain ⟨f0, fh, hc, -, -, -⟩ := chains_bounds pos.scaled_amount mi.borrow_index feed.price hvd'
    have hsum0 : 0 ≤ lsum (debtLeg .Ceil ctx) L :=
      lsum_nonneg_of fun _ hy => let ⟨_, hs, hi, hp, _, _⟩ := hrest _ hy; cv_nonneg _ _ _ hs hi hp
    have hvb : 0 ≤ debtVal v pos.scaled_amount.val mi.borrow_index.val feed.price.val ∧
        debtVal v pos.scaled_amount.val mi.borrow_index.val feed.price.val ≤
          cv pos.scaled_amount.val mi.borrow_index.val feed.price.val := by
      cases v <;> simp only [debtVal] <;> omega
    rw [lsum_cons, show debtLeg .Ceil ctx (k, pos) = cv pos.scaled_amount.val mi.borrow_index.val feed.price.val
      by simp [debtLeg, debtVal, hmb, hfp]] at ba
    unfold risk.totals.sum_debt_usd_loaded_loop; rw [loop]; dsimp only
    rw [risk.totals.sum_debt_usd_loaded_loop.body]
    simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok]
    simp [hfeed, hmi, math.fp.Wad.checked_add]
    step with debtVal_spec env v pos.scaled_amount mi.borrow_index feed.price hvd' as ⟨d, hd⟩
    step with checked_add_raw_spec env a d (by omega) as ⟨a1, ha1⟩
    have hrec := ih a1 hrest (by omega) (by omega)
    unfold risk.totals.sum_debt_usd_loaded_loop at hrec
    apply WP.spec_mono hrec
    rintro ⟨r1, c⟩ ⟨hc1, hc2⟩
    exact ⟨hc1, by simp [hc2, ha1, hd, debtLeg, hmb, hfp]; ring⟩

noncomputable def rFloor (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  fv e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset)
noncomputable def rHU (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  huv e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset)
noncomputable def rCeil (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  cv e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset)
noncomputable def rExact (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  e.2.scaled_amount.val * supplyIndexOf ctx e.1 * priceOf ctx e.1.asset
def rLT (e : types.HubAssetKey × types.AccountPositionRaw) : Int := e.2.liquidation_threshold.val
def rEffLTV (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  min (e.2.loan_to_value.val : Int) e.2.liquidation_threshold.val
noncomputable def rLtv (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  rFloor ctx e * rEffLTV e / 10^4
noncomputable def rLt (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw) : Int :=
  rFloor ctx e * rLT e / 10^4

def RawSupplyOK (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw) : Prop :=
  Serves ctx e.1 ∧ VD e.2.scaled_amount.val (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset) ∧
  (e.2.liquidation_threshold.val : Int) ≤ 10^4 ∧ (e.2.loan_to_value.val : Int) ≤ 10^4

noncomputable def rDebt (v : risk.totals.DebtValue) (ctx : context.Context)
    (e : types.HubAssetKey × types.DebtPositionRaw) : Int :=
  debtVal v e.2.scaled_amount.val (borrowIndexOf ctx e.1) (priceOf ctx e.1.asset)
noncomputable def rDebtExact (ctx : context.Context) (e : types.HubAssetKey × types.DebtPositionRaw) : Int :=
  e.2.scaled_amount.val * borrowIndexOf ctx e.1 * priceOf ctx e.1.asset
def RawDebtOK (ctx : context.Context) (e : types.HubAssetKey × types.DebtPositionRaw) : Prop :=
  Serves ctx e.1 ∧ VD e.2.scaled_amount.val (borrowIndexOf ctx e.1) (priceOf ctx e.1.asset)

theorem forall2_lsum {f : types.HubAssetKey × types.AccountPosition → Int}
    {g : types.HubAssetKey × types.AccountPositionRaw → Int}
    (h : ∀ e t, TypedOf e t → f t = g e) :
    ∀ {m L}, List.Forall₂ TypedOf m L → lsum f L = lsum g m := by
  intro m L hf; induction hf with
  | nil => rfl
  | cons hr _ ih => simp [lsum_cons, ih, h _ _ hr]

theorem forall2_ok {ctx : context.Context} :
    ∀ {m L}, List.Forall₂ TypedOf m L → (∀ e ∈ m, RawSupplyOK ctx e) →
      ∀ t ∈ L, SupplyLegOK ctx t := by
  intro m L hf; induction hf with
  | nil => intro _ t ht; simp at ht
  | @cons e t m L hr _ ih =>
    intro hok x hx
    rcases List.mem_cons.mp hx with rfl | hx
    · obtain ⟨h1, h2, h3, -, h5, -⟩ := hr; obtain ⟨o1, o2, o3, o4⟩ := hok e (by simp)
      exact ⟨h1 ▸ o1, by rwa [h1, h2], by rw [h3]; positivity, h3 ▸ o3, by rw [h5]; positivity, h5 ▸ o4⟩
    · exact ih (fun y hy => hok y (by simp [hy])) x hx

theorem typed_sums {ctx : context.Context} {m L} (hf : List.Forall₂ TypedOf m L) :
    lsum (collHU ctx) L = lsum (rHU ctx) m ∧ lsum (collCeil ctx) L = lsum (rCeil ctx) m ∧
    lsum (ltvWeighted ctx) L = lsum (rLtv ctx) m ∧ lsum (ltWeighted ctx) L = lsum (rLt ctx) m := by
  refine ⟨forall2_lsum ?_ hf, forall2_lsum ?_ hf, forall2_lsum ?_ hf, forall2_lsum ?_ hf⟩ <;>
  · rintro ⟨k, r⟩ ⟨k', p⟩ ⟨h1, h2, h3, -, h5, -⟩; simp only at h1 h2 h3 h5; subst h1
    simp [collHU, rHU, collCeil, rCeil, ltvWeighted, rLtv, ltWeighted, rLt, collFloor, rFloor, rLT, rEffLTV, h2, h3, h5]

theorem debt_sums (v : risk.totals.DebtValue) (ctx : context.Context)
    (m : List (types.HubAssetKey × types.DebtPositionRaw)) :
    lsum (debtLeg v ctx) (m.map (fun e => (e.1, ({ scaled_amount := e.2.scaled_amount } : types.DebtPosition))))
      = lsum (rDebt v ctx) m := by
  simp only [lsum, List.map_map]; rfl

theorem raw_debt_ok {ctx : context.Context} {m : List (types.HubAssetKey × types.DebtPositionRaw)}
    (h : ∀ e ∈ m, RawDebtOK ctx e) :
    ∀ t ∈ m.map (fun e => (e.1, ({ scaled_amount := e.2.scaled_amount } : types.DebtPosition))),
      DebtLegOK ctx t := by
  intro t ht; obtain ⟨e, he, rfl⟩ := List.mem_map.mp ht; exact h e he

theorem div_floor_saturating_val (env : Env) (a b : math.fp.Wad) (ha : 0 ≤ a.val) (hb : 0 < b.val) :
    math.fp.Wad.div_floor_saturating a env b ⦃ r => r.val = min (2^127 - 1) (a.val * 10^18 / b.val) ⦄ := by
  unfold math.fp.Wad.div_floor_saturating
  step with mul_div_floor_saturating_spec env a constants.production.shared.WAD b (by omega) as ⟨r, hr⟩
  have hq : IsFloor (a.val * (constants.production.shared.WAD : Std.I128).val) b.val (a.val * 10^18 / b.val) := by
    rw [WAD_val, isFloor_pos hb]
    exact ⟨Int.ediv_mul_le _ (by omega), by linarith [Int.lt_ediv_add_one_mul_self (a.val * 10^18) hb]⟩
  have h0 : 0 ≤ a.val * 10^18 / b.val := Int.ediv_nonneg (by positivity) (by omega)
  rw [hr _ hq]; omega

theorem mem_keys_serves {α : Type} {ctx : context.Context} {m : List (types.HubAssetKey × α)}
    {P : types.HubAssetKey × α → Prop} (h : ∀ e ∈ m, P e) (hP : ∀ e, P e → Serves ctx e.1) :
    ∀ k ∈ m.map Prod.fst, Serves ctx k :=
  fun _ hk => let ⟨e, he, hke⟩ := List.mem_map.mp hk; hke ▸ hP e (h e he)

theorem rCeil_sum_nonneg (ctx : context.Context) (m : List (types.HubAssetKey × types.AccountPositionRaw))
    (h : ∀ e ∈ m, RawSupplyOK ctx e) : 0 ≤ lsum (rCeil ctx) m :=
  lsum_nonneg_of fun _ hy => let ⟨_, ⟨hs, hi, hp, _, _⟩, _⟩ := h _ hy; cv_nonneg _ _ _ hs hi hp

theorem rDebt_sum_nonneg (ctx : context.Context) (m : List (types.HubAssetKey × types.DebtPositionRaw))
    (h : ∀ e ∈ m, RawDebtOK ctx e) : 0 ≤ lsum (rDebt .Ceil ctx) m :=
  lsum_nonneg_of fun _ hy => let ⟨_, hs, hi, hp, _, _⟩ := h _ hy; cv_nonneg _ _ _ hs hi hp

theorem lsum_le {α : Type} {f g : α → Int} {l : List α} (h : ∀ e ∈ l, f e ≤ g e) :
    lsum f l ≤ lsum g l := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [lsum_cons]; linarith [h a (by simp), ih fun e he => h e (by simp [he])]

theorem lsum_mul_right {α : Type} (f : α → Int) (c : Int) (l : List α) :
    lsum f l * c = lsum (fun e => f e * c) l := by
  induction l with
  | nil => simp
  | cons a l ih => simp only [lsum_cons]; rw [← ih]; ring

theorem served_vals (ctx : context.Context) (k : types.HubAssetKey) (h : Serves ctx k) :
    ∃ i p : Std.I128, supplyIndexOf ctx k = i.val ∧ priceOf ctx k.asset = p.val ∧
      ∃ b : Std.I128, borrowIndexOf ctx k = b.val :=
  let ⟨⟨pr, hp⟩, ⟨ix, hi⟩⟩ := h
  ⟨ix.supply_index, pr.price_wad, by simp [supplyIndexOf, hi], by simp [priceOf, hp],
    ix.borrow_index, by simp [borrowIndexOf, hi]⟩

theorem supply_leg_bounds (ctx : context.Context) (e : types.HubAssetKey × types.AccountPositionRaw)
    (h : RawSupplyOK ctx e) :
    0 ≤ rFloor ctx e ∧ rFloor ctx e ≤ rHU ctx e ∧ rHU ctx e ≤ rCeil ctx e ∧
    rLt ctx e * (10^4 * (10^27 * 10^9 * 10^18)) ≤ rLT e * rExact ctx e ∧
    rLtv ctx e * (10^4 * (10^27 * 10^9 * 10^18)) ≤ rEffLTV e * rExact ctx e ∧
    rLtv ctx e ≤ rLt ctx e ∧ rLt ctx e ≤ rFloor ctx e := by
  obtain ⟨hserve, hvd, hlt, hltv⟩ := h
  obtain ⟨i, p, hi, hp, -⟩ := served_vals ctx e.1 hserve
  rw [hi, hp] at hvd
  obtain ⟨f0, fh, hc, -, fx, -⟩ := chains_bounds e.2.scaled_amount i p hvd
  have hF : rFloor ctx e = fv e.2.scaled_amount.val i.val p.val := by simp [rFloor, hi, hp]
  have hH : rHU ctx e = huv e.2.scaled_amount.val i.val p.val := by simp [rHU, hi, hp]
  have hC : rCeil ctx e = cv e.2.scaled_amount.val i.val p.val := by simp [rCeil, hi, hp]
  have hX : rExact ctx e = e.2.scaled_amount.val * i.val * p.val := by simp [rExact, hi, hp]
  have hlt0 : (0 : Int) ≤ rLT e := by unfold rLT; positivity
  have hltB : rLT e ≤ 10^4 := hlt
  have he0 : (0 : Int) ≤ rEffLTV e := by unfold rEffLTV; positivity
  have heLT : rEffLTV e ≤ rLT e := min_le_right _ _
  have hF0 : 0 ≤ rFloor ctx e := hF ▸ f0
  have hFx : rFloor ctx e * (10^27 * 10^9 * 10^18) ≤ rExact ctx e := by rwa [hF, hX]
  have k1 : rLt ctx e * 10^4 ≤ rFloor ctx e * rLT e := Int.ediv_mul_le _ (by norm_num)
  have k2 : rLtv ctx e * 10^4 ≤ rFloor ctx e * rEffLTV e := Int.ediv_mul_le _ (by norm_num)
  refine ⟨hF0, by rwa [hF, hH], by rwa [hH, hC], ?_, ?_,
    Int.ediv_le_ediv (by norm_num) (mul_le_mul_of_nonneg_left heLT hF0),
    Int.ediv_le_of_le_mul (by norm_num) (by nlinarith)⟩
  · have : rLt ctx e * (10^4 * (10^27 * 10^9 * 10^18)) ≤ rFloor ctx e * rLT e * (10^27 * 10^9 * 10^18) := by nlinarith
    nlinarith
  · have : rLtv ctx e * (10^4 * (10^27 * 10^9 * 10^18)) ≤ rFloor ctx e * rEffLTV e * (10^27 * 10^9 * 10^18) := by nlinarith
    nlinarith

theorem debt_leg_bounds (ctx : context.Context) (e : types.HubAssetKey × types.DebtPositionRaw)
    (h : RawDebtOK ctx e) :
    rDebtExact ctx e ≤ rDebt .Ceil ctx e * (10^27 * 10^9 * 10^18) ∧
    0 ≤ rDebt .HalfUp ctx e ∧ rDebt .HalfUp ctx e ≤ rDebt .Ceil ctx e := by
  obtain ⟨hserve, hvd⟩ := h
  obtain ⟨-, p, -, hp, b, hb⟩ := served_vals ctx e.1 hserve
  rw [hb, hp] at hvd
  obtain ⟨f0, fh, hc, -, -, cx⟩ := chains_bounds e.2.scaled_amount b p hvd
  simp only [rDebtExact, rDebt, debtVal, hb, hp]; exact ⟨cx, by omega, hc⟩

theorem calculate_account_risk_totals_spec (env : Env) (ctx : context.Context)
    (supply : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.AccountPositionRaw)
    (borrow : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.DebtPositionRaw)
    (hs : ∀ e ∈ supply, RawSupplyOK ctx e) (hb : ∀ e ∈ borrow, RawDebtOK ctx e)
    (hsfit : lsum (rCeil ctx) supply < 2^127) (hbfit : lsum (rDebt .Ceil ctx) borrow < 2^127) :
    risk.totals.calculate_account_risk_totals env ctx supply borrow ⦃ r =>
      r.2 = ctx ∧
      r.1.total_collateral.val = lsum (rHU ctx) supply ∧
      r.1.ltv_collateral.val = lsum (rLtv ctx) supply ∧
      r.1.weighted_collateral.val = lsum (rLt ctx) supply ∧
      r.1.total_debt.val = lsum (rDebt .Ceil ctx) borrow ∧
      r.1.health_factor.val = (if lsum (rDebt .Ceil ctx) borrow = 0 then 2^127 - 1
        else min (2^127 - 1) (lsum (rLt ctx) supply * 10^18 / lsum (rDebt .Ceil ctx) borrow)) ⦄ := by
  unfold risk.totals.calculate_account_risk_totals risk.totals.calculate_account_risk_totals_body
  simp only [controller_soroban_sdk_aeneas_shim.Map.keys, SorobanLeanAeneas.SdkModels.Map.keys, risk.totals.portfolio_hub_keys,
    controller_soroban_sdk_aeneas_shim.Vec.append, SorobanLeanAeneas.SdkModels.Vec.append, bind_ok]
  rw [load_markets_cached ctx _ fun k hk => (List.mem_append.mp hk).elim
    (mem_keys_serves hs (fun _ h => h.1) k) (mem_keys_serves hb (fun _ h => h.1) k)]
  simp only [bind_ok]
  step with iter_typed_positions_spec supply as ⟨L, hL⟩
  obtain ⟨e1, e2, e3, e4⟩ := typed_sums (ctx := ctx) hL
  have h0 : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  have hc0 := rCeil_sum_nonneg ctx supply hs
  apply WP.spec_bind (totals_loop_spec env ctx L math.fp.Wad.ZERO math.fp.Wad.ZERO math.fp.Wad.ZERO
    (forall2_ok hL hs) (by omega) (by omega) (by omega) (by rw [h0, e2]; omega)
    (by rw [h0, e2]; omega) (by rw [h0, e2]; omega))
  rintro ⟨c, tc, lc, wc⟩ ⟨hc, htc, hlc, hwc⟩; simp only at hc htc hlc hwc; subst c
  unfold risk.totals.sum_debt_usd_loaded
  step with iter_debt_positions_spec borrow as ⟨D, hD⟩; subst hD
  have hd0 := rDebt_sum_nonneg ctx borrow hb
  apply WP.spec_bind (debt_loop_spec env ctx .Ceil _ math.fp.Wad.ZERO (raw_debt_ok hb) (by omega)
    (by rw [h0, debt_sums]; omega))
  rintro ⟨td, c'⟩ ⟨hc', htd⟩; simp only at hc' htd; subst c'
  rw [h0, debt_sums, zero_add] at htd; rw [h0, e1, zero_add] at htc
  rw [h0, e3, zero_add] at hlc; rw [h0, e4, zero_add] at hwc
  by_cases hz : lsum (rDebt .Ceil ctx) borrow = 0
  · obtain rfl : td = math.fp.Wad.ZERO := IScalar.eq_of_val_eq (by rw [htd, h0, hz])
    simp [math.fp.Wad.Insts.CoreCmpPartialEqWad.eq, hz, htc, hlc, hwc, htd, I128.rMax]
  · have htdNe : ¬ td = math.fp.Wad.ZERO := fun h => hz (by rw [← htd, h, h0])
    have hw0 : 0 ≤ wc.val := hwc ▸ lsum_nonneg_of fun e he =>
      have ⟨hF0, _, _, _, _, _, _⟩ := supply_leg_bounds ctx e (hs e he)
      Int.ediv_nonneg (mul_nonneg hF0 (by unfold rLT; positivity)) (by norm_num)
    simp [math.fp.Wad.Insts.CoreCmpPartialEqWad.eq, htdNe]
    step with div_floor_saturating_val env wc td hw0 (by omega) as ⟨hf, hhf⟩
    exact ⟨htc, hlc, hwc, htd, by rw [ite_eq_right hz, hhf, hwc, htd]; norm_num⟩

theorem calculate_account_risk_totals_conservative (env : Env) (ctx : context.Context)
    (supply : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.AccountPositionRaw)
    (borrow : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.DebtPositionRaw)
    (hs : ∀ e ∈ supply, RawSupplyOK ctx e) (hb : ∀ e ∈ borrow, RawDebtOK ctx e)
    (hsfit : lsum (rCeil ctx) supply < 2^127) (hbfit : lsum (rDebt .Ceil ctx) borrow < 2^127) :
    risk.totals.calculate_account_risk_totals env ctx supply borrow ⦃ r =>
      r.1.weighted_collateral.val * (10^4 * (10^27 * 10^9 * 10^18)) ≤
        lsum (fun e => rLT e * rExact ctx e) supply ∧
      r.1.ltv_collateral.val * (10^4 * (10^27 * 10^9 * 10^18)) ≤
        lsum (fun e => rEffLTV e * rExact ctx e) supply ∧
      r.1.ltv_collateral.val ≤ r.1.weighted_collateral.val ∧
      r.1.weighted_collateral.val ≤ r.1.total_collateral.val ∧
      lsum (rFloor ctx) supply ≤ r.1.total_collateral.val ∧
      r.1.total_collateral.val ≤ lsum (rCeil ctx) supply ∧
      lsum (rDebtExact ctx) borrow ≤ r.1.total_debt.val * (10^27 * 10^9 * 10^18) ⦄ := by
  apply WP.spec_mono (calculate_account_risk_totals_spec env ctx supply borrow hs hb hsfit hbfit)
  rintro r ⟨-, htc, hlc, hwc, htd, -⟩
  have B := fun e he => supply_leg_bounds ctx e (hs e he)
  have D := fun e he => debt_leg_bounds ctx e (hb e he)
  exact ⟨by rw [hwc, lsum_mul_right]; exact lsum_le fun e he => (B e he).2.2.2.1,
    by rw [hlc, lsum_mul_right]; exact lsum_le fun e he => (B e he).2.2.2.2.1,
    by rw [hlc, hwc]; exact lsum_le fun e he => (B e he).2.2.2.2.2.1,
    by rw [hwc, htc]; exact lsum_le fun e he => le_trans (B e he).2.2.2.2.2.2 (B e he).2.1,
    by rw [htc]; exact lsum_le fun e he => (B e he).2.1,
    by rw [htc]; exact lsum_le fun e he => (B e he).2.2.1,
    by rw [htd, lsum_mul_right]; exact lsum_le fun e he => (D e he).1⟩

theorem calculate_ltv_collateral_wad_spec (env : Env) (ctx : context.Context)
    (supply : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.AccountPositionRaw)
    (hs : ∀ e ∈ supply, RawSupplyOK ctx e) (hsfit : lsum (rCeil ctx) supply < 2^127) :
    risk.totals.calculate_ltv_collateral_wad env ctx supply ⦃ r =>
      r.2 = ctx ∧ r.1.val = lsum (rLtv ctx) supply ⦄ := by
  unfold risk.totals.calculate_ltv_collateral_wad
  simp only [controller_soroban_sdk_aeneas_shim.Map.keys, SorobanLeanAeneas.SdkModels.Map.keys, bind_ok]
  rw [load_markets_cached ctx _ (mem_keys_serves hs (fun _ h => h.1))]; simp only [bind_ok]
  step with iter_typed_positions_spec supply as ⟨L, hL⟩
  obtain ⟨-, e2, e3, -⟩ := typed_sums (ctx := ctx) hL
  have h0 : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  have hc0 := rCeil_sum_nonneg ctx supply hs
  apply WP.spec_mono (ltv_loop_spec env ctx L math.fp.Wad.ZERO (forall2_ok hL hs) (by omega) (by rw [h0, e2]; omega))
  rintro ⟨a, c⟩ ⟨hc, ha⟩; exact ⟨hc, by rw [ha, h0, e3, zero_add]⟩

theorem sum_debt_usd_spec (env : Env) (ctx : context.Context)
    (borrow : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey types.DebtPositionRaw)
    (hb : ∀ e ∈ borrow, RawDebtOK ctx e) (hbfit : lsum (rDebt .Ceil ctx) borrow < 2^127) :
    risk.totals.sum_debt_usd env ctx borrow ⦃ r =>
      r.2 = ctx ∧ r.1.val = lsum (rDebt .HalfUp ctx) borrow ∧
      r.1.val ≤ lsum (rDebt .Ceil ctx) borrow ⦄ := by
  unfold risk.totals.sum_debt_usd
  simp only [controller_soroban_sdk_aeneas_shim.Map.keys, SorobanLeanAeneas.SdkModels.Map.keys, bind_ok]
  rw [load_markets_cached ctx _ (mem_keys_serves hb (fun _ h => h.1))]; simp only [bind_ok]
  unfold risk.totals.sum_debt_usd_loaded
  step with iter_debt_positions_spec borrow as ⟨D, hD⟩; subst hD
  have h0 : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  have hd0 := rDebt_sum_nonneg ctx borrow hb
  apply WP.spec_mono (debt_loop_spec env ctx .HalfUp _ math.fp.Wad.ZERO (raw_debt_ok hb) (by omega)
    (by rw [h0, debt_sums]; omega))
  rintro ⟨a, c⟩ ⟨hc, ha⟩; rw [h0, debt_sums, zero_add] at ha
  exact ⟨hc, ha, ha ▸ lsum_le fun e he => (debt_leg_bounds ctx e (hb e he)).2.2⟩

end ControllerAeneas.Proofs
