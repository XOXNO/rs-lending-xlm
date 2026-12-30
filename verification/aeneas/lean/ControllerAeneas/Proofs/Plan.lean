import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.SeizeBudget
import ControllerAeneas.Proofs.EstimateAbort

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas

set_option maxRecDepth 20000

namespace ControllerAeneas.Proofs

def Rets {α : Type} (m : Result α) (P : α → Prop) : Prop := ∀ r, m = ok r → P r

theorem pl_bind_ok {α β : Type} {m : Result α} {k : α → Result β} {r : β}
    (h : Std.bind m k = ok r) : ∃ v, m = ok v ∧ k v = ok r :=
  SorobanLeanAeneas.ResultLemmas.bind_eq_ok h

theorem pl_spec_ok {α : Type} {m : Result α} {P : α → Prop} (h : m ⦃ v => P v ⦄) {r : α}
    (hr : m = ok r) : P r := by
  obtain ⟨v, hv, hP⟩ := spec_imp_eq_ok h; rw [hr] at hv; simpa [ok.injEq.mp hv] using hP

theorem Rets.ok {α : Type} {a : α} {P : α → Prop} (h : P a) : Rets (ok a) P :=
  fun _ hr => ok.injEq.mp hr ▸ h

theorem Rets.bind {α β : Type} {m : Result α} {k : α → Result β} {P : β → Prop} (Q : α → Prop)
    (hm : Rets m Q) (hk : ∀ a, Q a → Rets (k a) P) : Rets (Std.bind m k) P :=
  fun r hr => let ⟨v, hv, hkv⟩ := pl_bind_ok hr; hk v (hm v hv) r hkv

theorem Rets.ite {α : Type} {c : Prop} [Decidable c] {a b : Result α} {P : α → Prop}
    (ha : c → Rets a P) (hb : ¬ c → Rets b P) : Rets (if c then a else b) P := by
  split <;> [exact ha ‹_›; exact hb ‹_›]

theorem Rets.bind_any {α β : Type} {m : Result α} {k : α → Result β} {P : β → Prop}
    (hk : ∀ a, Rets (k a) P) : Rets (Std.bind m k) P :=
  Rets.bind (fun _ => True) (fun _ _ => trivial) (fun a _ => hk a)

macro "rets_all " t:tacticSeq : tactic =>
  `(tactic| repeat' (first | $t | refine Rets.bind_any (fun _ => ?_) | refine Rets.ite (fun _ => ?_) (fun _ => ?_) | split))

theorem pl_ray_mul_ok (env : Env) (a b A : math.fp.Ray) (h : math.fp.Ray.mul a env b = ok A) :
    0 ≤ a.val ∧ 0 ≤ b.val ∧ A.val = huD (a.val * b.val) (10^27) := by
  have h1 : math.fp_core.mul_div_half_up env a b constants.production.shared.RAY ⦃ _ => True ⦄ := by
    unfold math.fp.Ray.mul at h; obtain ⟨v, hv, _⟩ := pl_bind_ok h; rw [hv]; exact (WP.spec_ok _).mpr trivial
  obtain ⟨ha, hb, _, q, hq, hlt⟩ := (mul_div_half_up_returns_iff env a b _).mp h1
  rw [RAY_val] at hq
  exact ⟨ha, hb, pl_spec_ok (sz_ray_mul_val env a b ha hb (by rwa [← isHalfUp_eq (by norm_num) hq])) h⟩

def Within {α : Type} (key : α → types.HubAssetKey) (held : α → Int) (e : α)
    (x : types.SeizeEntry) : Prop :=
  x.hub_asset = key e ∧ 0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ held e

theorem pl_body_rets (env : Env) (tc opb tsu : math.fp.Wad) (rad sa : Bool)
    (k : types.HubAssetKey) (pos : types.AccountPosition)
    (rest : List (types.HubAssetKey × types.AccountPosition)) (ctx : context.Context)
    (seized : List types.SeizeEntry) (uns : math.fp.Wad) :
    Rets (positions.liquidation.math.calculate_seized_collateral_loop.body env tc rad sa opb tsu
        ((k, pos) :: rest) ctx seized uns)
      (fun r => ∃ ctx' seized' uns', r = ControlFlow.cont (rest, ctx', seized', uns') ∧
        (seized' = seized ∨ ∃ x, seized' = seized ++ [x] ∧
          Within Prod.fst (fun e => e.2.scaled_amount.val) (k, pos) x)) := by
  unfold positions.liquidation.math.calculate_seized_collateral_loop.body
  simp only [sz_next_cons, bind_ok]
  refine Rets.bind_any fun ⟨feed, c1⟩ => Rets.bind_any fun ⟨mi, c2⟩ => ?_
  refine Rets.bind (fun A => 0 ≤ pos.scaled_amount.val ∧ 0 ≤ mi.supply_index.val ∧
    A.val = huD (pos.scaled_amount.val * mi.supply_index.val) (10^27))
    (fun A hA => pl_ray_mul_ok _ _ _ _ hA) ?_
  rintro A ⟨hs0, hi0, hAv⟩
  iterate 5 (refine Rets.bind_any fun _ => ?_)
  refine Rets.bind (fun t => t.2.2.1 = rest) (by rets_all (exact Rets.ok rfl)) ?_
  rintro ⟨c3, u1, it2, a1, s1⟩ ht; simp only at ht; subst ht
  simp only [sz_ray_le, sz_ray_zero_val, sz_ray_eq, bind_ok, decide_eq_true_eq]
  refine Rets.ite (fun _ => Rets.ok ⟨_, _, _, rfl, Or.inl rfl⟩) (fun _ => ?_)
  refine Rets.bind (fun cap : math.fp.Ray => cap.val ≤ A.val)
    (Rets.ite (fun _ => Rets.ok le_rfl) (fun _ => by rw [sz_ray_min]; refine Rets.ok ?_; split <;> omega)) ?_
  intro cap hcap
  refine Rets.ite (fun _ => Rets.ok ⟨_, _, _, rfl, Or.inl rfl⟩) (fun hcap0 => ?_)
  iterate 5 (refine Rets.bind_any fun _ => ?_)
  refine Rets.bind (fun ss : math.fp.Ray => ss.val ≤ pos.scaled_amount.val) ?_ ?_
  · refine Rets.ite (fun _ => Rets.ok le_rfl) (fun hne x hx => ?_)
    have hA2 := (sz_huD_bounds (pos.scaled_amount.val * mi.supply_index.val) (10^27) (by norm_num)).1
    rw [← hAv] at hA2
    have hi : 0 < mi.supply_index.val := by
      rcases hi0.lt_or_eq with h | h
      · exact h
      · exfalso; rw [show pos.scaled_amount.val * mi.supply_index.val = 0 by rw [← h]; ring] at hA2; omega
    have hF0 : 0 ≤ cap.val * 10^27 / mi.supply_index.val :=
      sz_div_nonneg _ _ hi (mul_nonneg (by omega) (by norm_num))
    have hFs : cap.val * 10^27 / mi.supply_index.val ≤ pos.scaled_amount.val :=
      sz_div_le_of _ _ _ hi (by omega)
    have hb := SorobanLeanAeneas.ResultLemmas.i128_bounds pos.scaled_amount
    rw [pl_spec_ok (sz_ray_div_floor_val env cap mi.supply_index hi ⟨by omega, by omega⟩) hx]
    exact hFs
  intro ss hss
  iterate 2 (refine Rets.bind_any fun _ => ?_)
  refine Rets.ite (fun _ => Rets.ok ⟨_, _, _, rfl, Or.inl rfl⟩) (fun hss0 => ?_)
  simp only [math.fp.Ray.raw, controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back, bind_ok]
  have hpos : 0 < ss.val := by omega
  rets_all first
    | exact Rets.ok ⟨_, _, _, rfl, Or.inl rfl⟩
    | exact Rets.ok ⟨_, _, _, rfl, Or.inr ⟨_, rfl, rfl, hpos, hss⟩⟩

def SeizedFrom {α : Type} (key : α → types.HubAssetKey) (held : α → Int) :
    List α → List types.SeizeEntry → Prop
  | [], out => out = []
  | e :: l, out => SeizedFrom key held l out ∨
      ∃ x out', out = x :: out' ∧ Within key held e x ∧ SeizedFrom key held l out'

theorem SeizedFrom.nil {α : Type} {key : α → types.HubAssetKey} {held : α → Int} :
    ∀ l : List α, SeizedFrom key held l []
  | [] => rfl
  | _ :: l => Or.inl (SeizedFrom.nil l)

theorem SeizedFrom.mem {α : Type} {key : α → types.HubAssetKey} {held : α → Int} :
    ∀ {l : List α} {out : List types.SeizeEntry}, SeizedFrom key held l out →
      ∀ x ∈ out, ∃ e ∈ l, Within key held e x := by
  intro l; induction l with
  | nil => intro out h x hx; rw [show out = [] from h] at hx; simp at hx
  | cons e l ih =>
    intro out h x hx
    rcases h with h | ⟨y, out', rfl, hy, h⟩
    · obtain ⟨e', he', hw⟩ := ih h x hx; exact ⟨e', by simp [he'], hw⟩
    · rcases List.mem_cons.mp hx with rfl | hx
      · exact ⟨e, by simp, hy⟩
      · obtain ⟨e', he', hw⟩ := ih h x hx; exact ⟨e', by simp [he'], hw⟩

theorem SeizedFrom.keys_sublist {α : Type} {key : α → types.HubAssetKey} {held : α → Int} :
    ∀ {l : List α} {out : List types.SeizeEntry}, SeizedFrom key held l out →
      (out.map (fun x => x.hub_asset)).Sublist (l.map key) := by
  intro l; induction l with
  | nil => intro out h; rw [show out = [] from h]; exact List.Sublist.slnil
  | cons e l ih =>
    intro out h
    rcases h with h | ⟨y, out', rfl, hy, h⟩
    · exact (ih h).cons _
    · simp only [List.map_cons, hy.1]; exact (ih h).cons_cons _

theorem SeizedFrom.transport {α β : Type} {key : α → types.HubAssetKey} {held : α → Int}
    {key' : β → types.HubAssetKey} {held' : β → Int} {R : β → α → Prop}
    (hR : ∀ b a, R b a → key a = key' b ∧ held a = held' b) :
    ∀ {m : List β} {l : List α}, List.Forall₂ R m l →
      ∀ out, SeizedFrom key held l out → SeizedFrom key' held' m out := by
  intro m l hf; induction hf with
  | nil => exact fun _ h => h
  | @cons b a m l hba _ ih =>
    intro out h; obtain ⟨e1, e2⟩ := hR b a hba
    rcases h with h | ⟨y, out', rfl, ⟨h1, h2, h3⟩, h⟩
    · exact Or.inl (ih out h)
    · exact Or.inr ⟨y, out', rfl, ⟨by rw [h1, e1], h2, by rwa [← e2]⟩, ih out' h⟩

theorem pl_loop_rets (env : Env) (tc opb tsu : math.fp.Wad) (rad sa : Bool) :
    ∀ (L : List (types.HubAssetKey × types.AccountPosition)) (ctx : context.Context)
      (seized : List types.SeizeEntry) (uns : math.fp.Wad),
      Rets (positions.liquidation.math.calculate_seized_collateral_loop L env tc rad sa ctx seized
          opb tsu uns)
        (fun r => ∃ out, r.2.1 = seized ++ out ∧
          SeizedFrom Prod.fst (fun e => e.2.scaled_amount.val) L out) := by
  intro L; induction L with
  | nil => intro ctx seized uns; rw [sz_loop_nil]; exact Rets.ok ⟨[], by simp, rfl⟩
  | cons e L ih =>
    intro ctx seized uns; obtain ⟨k, pos⟩ := e
    unfold positions.liquidation.math.calculate_seized_collateral_loop; rw [loop]; dsimp only
    refine Rets.bind _ (pl_body_rets env tc opb tsu rad sa k pos L ctx seized uns) ?_
    rintro r ⟨ctx', seized', uns', rfl, hstep⟩ res hres
    have hrec := ih ctx' seized' uns'
    unfold positions.liquidation.math.calculate_seized_collateral_loop at hrec
    obtain ⟨out, hs, hout⟩ := hrec res hres
    rcases hstep with rfl | ⟨x, rfl, hx⟩
    · exact ⟨out, hs, Or.inl hout⟩
    · exact ⟨x :: out, by simp [hs], Or.inr ⟨x, out, rfl, hx, hout⟩⟩

def heldRaw (e : types.HubAssetKey × types.AccountPositionRaw) : Int := e.2.scaled_amount.val

theorem calculate_seized_collateral_seized_le_held (env : Env) (acc : types.Account)
    (tc : math.fp.Wad) (rep : positions.liquidation.math.NormalizedRepaymentPlan)
    (ctx : context.Context) :
    Rets (positions.liquidation.math.calculate_seized_collateral env acc tc rep ctx)
      (fun r => SeizedFrom Prod.fst heldRaw
        (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)) r.1.1) := by
  unfold positions.liquidation.math.calculate_seized_collateral
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new, wad_le, bind_ok, decide_eq_true_eq]
  refine Rets.ite (fun _ => Rets.ok (SeizedFrom.nil _)) (fun _ => ?_)
  refine Rets.bind_any fun _ => Rets.bind_any fun o => Rets.bind_any fun t => ?_
  refine Rets.bind (fun L => List.Forall₂ TypedOf acc.supply_positions L)
    (fun L hL => pl_spec_ok (iter_typed_positions_spec acc.supply_positions) hL) fun L hL => ?_
  refine Rets.bind _ (pl_loop_rets env tc o t rep.repays_all_debt rep.seize_all L ctx [] math.fp.Wad.ZERO) ?_
  rintro ⟨c1, s1, u⟩ ⟨out, hs, hout⟩
  refine Rets.bind_any fun _ => Rets.ok ?_
  simp only [List.nil_append] at hs; show SeizedFrom Prod.fst heldRaw _ s1; rw [hs]
  exact SeizedFrom.transport (R := TypedOf) (fun b a h => ⟨h.1, by simp [heldRaw, h.2.1]⟩) hL out hout

theorem build_liquidation_plan_seized_computed (env : Env) (acc : types.Account)
    (pays : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (ctx : context.Context) :
    Rets (positions.liquidation.plan.build_liquidation_plan env acc pays ctx)
      (fun r => ∃ (totals : risk.totals.AccountRiskTotals) (c1 c2 : context.Context)
          (rep : positions.liquidation.math.NormalizedRepaymentPlan) (c : context.Context)
          (unb : math.fp.Wad) (c' : context.Context),
        risk.totals.calculate_account_risk_totals env c1 acc.supply_positions
          acc.borrow_positions = ok (totals, c2) ∧
        positions.liquidation.math.calculate_seized_collateral env acc totals.total_collateral
          rep c = ok ((r.1.seized, unb), c')) := by
  unfold positions.liquidation.plan.build_liquidation_plan
  iterate 3 (refine Rets.bind_any fun _ => ?_)
  refine Rets.bind_any fun cache1 => ?_
  refine Rets.bind (fun v => risk.totals.calculate_account_risk_totals env cache1
    acc.supply_positions acc.borrow_positions = ok v) (fun _ hv => hv) ?_
  rintro ⟨totals, cache2⟩ htot
  refine Rets.bind_any fun _ => Rets.bind_any fun _ => Rets.bind_any fun ⟨⟨_, _⟩, _⟩ =>
    Rets.bind_any fun ⟨_, _⟩ => Rets.bind_any fun _ => Rets.bind_any fun ⟨repayment, cache5⟩ => ?_
  refine Rets.bind (fun v => positions.liquidation.math.calculate_seized_collateral env acc
    totals.total_collateral repayment cache5 = ok v) (fun _ hv => hv) ?_
  rintro ⟨⟨seized, unb⟩, cache6⟩ hsz
  rets_all (exact Rets.ok ⟨_, _, _, _, _, _, _, htot, hsz⟩)

theorem pl_build_rets (env : Env) (acc : types.Account)
    (pays : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (ctx : context.Context) :
    Rets (positions.liquidation.plan.build_liquidation_plan env acc pays ctx)
      (fun r => SeizedFrom Prod.fst heldRaw
        (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw))
        (r.1.seized : List types.SeizeEntry)) := fun r hr =>
  let ⟨totals, _, _, rep, c, _, _, _, h⟩ := build_liquidation_plan_seized_computed env acc pays ctx r hr
  calculate_seized_collateral_seized_le_held env acc totals.total_collateral rep c _ h

theorem mapLookup_of_mem {K V : Type} {m : List (K × V)} (hm : (m.map Prod.fst).Nodup)
    {e : K × V} (he : e ∈ m) : mapLookup m e.1 = some e.2 := by
  induction m with
  | nil => simp at he
  | cons a m ih =>
    rw [List.map_cons, List.nodup_cons] at hm
    rcases List.mem_cons.mp he with rfl | he'
    · simp [mapLookup]
    · have hne : ¬ a.1 = e.1 := fun h => hm.1 (h ▸ List.mem_map_of_mem he')
      have h1 := ih hm.2 he'
      unfold mapLookup at h1 ⊢; rwa [List.find?_cons_of_neg (by simpa using hne)]

theorem build_liquidation_plan_seized_within (env : Env) (acc : types.Account)
    (pays : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (ctx ctx' : context.Context)
    (plan : positions.liquidation.math.LiquidationPlan)
    (hret : positions.liquidation.plan.build_liquidation_plan env acc pays ctx = ok (plan, ctx')) :
    ∀ x ∈ (plan.seized : List types.SeizeEntry),
      ∃ e ∈ (acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
        x.hub_asset = e.1 ∧ 0 < x.scaled_amount.val ∧
        x.scaled_amount.val ≤ e.2.scaled_amount.val :=
  fun x hx => SeizedFrom.mem (pl_build_rets env acc pays ctx (plan, ctx') hret) x hx

theorem build_liquidation_plan_seized_le_held (env : Env) (acc : types.Account)
    (pays : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (ctx ctx' : context.Context)
    (plan : positions.liquidation.math.LiquidationPlan)
    (hkeys : ((acc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup)
    (hret : positions.liquidation.plan.build_liquidation_plan env acc pays ctx = ok (plan, ctx')) :
    (∀ x ∈ (plan.seized : List types.SeizeEntry), ∃ pos : types.AccountPositionRaw,
        mapLookup acc.supply_positions x.hub_asset = some pos ∧
        0 < x.scaled_amount.val ∧ x.scaled_amount.val ≤ pos.scaled_amount.val) ∧
    ((plan.seized : List types.SeizeEntry).map (fun x => x.hub_asset)).Nodup := by
  have h := pl_build_rets env acc pays ctx (plan, ctx') hret
  refine ⟨fun x hx => ?_, (SeizedFrom.keys_sublist h).nodup hkeys⟩
  obtain ⟨e, he, hk, h0, hle⟩ := SeizedFrom.mem h x hx
  exact ⟨e.2, hk ▸ mapLookup_of_mem hkeys he, h0, hle⟩

def exKey : types.HubAssetKey := { hub_id := 0#u32, asset := (7 : Nat) }
def exPos : types.AccountPositionRaw :=
  { scaled_amount := 1000000000000000000000000000000#i128, liquidation_threshold := 8000#u32,
    liquidation_bonus := 500#u32, loan_to_value := 7500#u32, liquidation_fees := 1000#u32 }
def exAcc : types.Account :=
  { owner := (1 : Nat), spoke_id := 1#u32, supply_positions := [(exKey, exPos)], borrow_positions := [] }
def exFeed : types.PriceFeedRaw :=
  { price_wad := 1000000000000000000#i128, asset_decimals := 7#u32, timestamp := 0#u64 }
def exIndex : types.MarketIndexRaw :=
  { borrow_index := 1000000000000000000000000000#i128, supply_index := 1000000000000000000000000000#i128 }
def exCtx : context.Context :=
  { env := (), token_prices := [((7 : Nat), exFeed)], market_indexes := [(exKey, exIndex)] }
def exRep : positions.liquidation.math.NormalizedRepaymentPlan :=
  { repaid := [], refunds := [], repay_usd := 100000000000000000000#i128, bonus := 500#i128,
    full_close := false, repays_all_debt := false, seize_all := false }
def exTc : math.fp.Wad := 1000000000000000000000#i128
def exLeg : SzLeg :=
  ⟨10^30, 10^27, 10^18, 7, 1000, 10^21, szBudget (10^20) 500, szOpb 500, false, false⟩

theorem exLeg_eq : planLeg exCtx exTc.val exRep (exKey, exPos) = exLeg := by
  simp [planLeg, legOfRaw, exLeg, supplyIndexOf, priceOf, decOf, mapLookup, exCtx, exKey, exPos,
    exRep, exTc, exFeed, exIndex]

theorem exLeg_ok : SzLegOK exLeg := by
  constructor <;> simp only [exLeg, SzLeg.V, VD, huv, huD, szBudget, szOpb] <;> norm_num

theorem exLeg_emit : exLeg.Emit := by
  simp only [exLeg, SzLeg.Emit, SzLeg.Seized, SzLeg.Capped, SzLeg.S1, SzLeg.WU, SzLeg.S0,
    SzLeg.Q, SzLeg.L, SzLeg.Sh, SzLeg.V, SzLeg.A, SzLeg.Amt, SzLeg.Dd, szBudget, szOpb, huv, huD]
  norm_num

theorem exLeg_seized : exLeg.Seized = 105 * 10^27 := by
  simp only [exLeg, SzLeg.Seized, SzLeg.Capped, SzLeg.S1, SzLeg.WU, SzLeg.S0, SzLeg.Q,
    SzLeg.L, SzLeg.Sh, SzLeg.V, SzLeg.A, szBudget, szOpb, huv, huD]
  norm_num

theorem exLeg_uns : exLeg.Uns = 0 := by simp only [exLeg, SzLeg.Uns, SzLeg.WU]; norm_num

theorem seized_le_held_nonvacuous :
    ((exAcc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup ∧
    ∃ r, positions.liquidation.math.calculate_seized_collateral () exAcc exTc exRep exCtx = ok r ∧
      ∃ x, r.1.1 = [x] ∧ x.hub_asset = exKey ∧ x.scaled_amount.val = 105 * 10^27 ∧
        heldRaw (exKey, exPos) = 10^30 := by
  refine ⟨by simp [exAcc], ?_⟩
  have hlegs : ∀ e ∈ (exAcc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)),
      Serves exCtx e.1 ∧ SzLegOK (planLeg exCtx exTc.val exRep e) := fun e he => by
    obtain rfl : e = (exKey, exPos) := by simpa [exAcc] using he
    exact ⟨⟨⟨exFeed, by simp [mapLookup, exCtx, exKey]⟩, ⟨exIndex, by simp [mapLookup, exCtx]⟩⟩,
      exLeg_eq ▸ exLeg_ok⟩
  have huns : lsum (fun e => (planLeg exCtx exTc.val exRep e).Uns)
      (exAcc.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)) < 2^127 := by
    simp only [exAcc, lsum, List.map_cons, List.map_nil, List.sum_cons, List.sum_nil, exLeg_eq, exLeg_uns]
    norm_num
  obtain ⟨r, hr, -, hout, -⟩ := spec_imp_eq_ok
    (calculate_seized_collateral_spec () exAcc exTc exRep exCtx (by simp [exTc])
      (by simp [exRep]) (by simp [exRep]) (by simp [exRep])
      (by simp only [exRep, szBudget, szOpb, huD]; norm_num) hlegs huns)
  have hout' : SzOut (planLeg exCtx exTc.val exRep) Prod.fst exCtx [(exKey, exPos)] r.1.1 := hout
  unfold SzOut at hout'; rw [exLeg_eq, ite_eq_left exLeg_emit] at hout'
  obtain ⟨x, out', hx, hent, hnil⟩ := hout'
  obtain rfl : out' = [] := hnil
  exact ⟨r, hr, x, hx, hent.1, by rw [hent.2.2.2.1, exLeg_seized], by simp [heldRaw, exPos]⟩

end ControllerAeneas.Proofs
