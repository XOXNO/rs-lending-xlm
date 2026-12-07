/-
Formal security proofs directly against the Aeneas-extracted production
`contracts/controller/src/{payments.rs, strategies/legs.rs, strategies/mod.rs}`
and `common/src/token.rs`:

- `ctrl_strat_aeneas.payments.aggregate_positive_payments`:
  - Rejects empty input (`payments = []`),
  - Rejects any non-positive entry (`amount ≤ 0`, including `i128::MIN`),
  - Rejects `i128` per-asset sum overflow (`> I128.MAX`),
  - On success, outputs duplicate-free `HubAssetKey`s in first-seen order
    conserving per-asset sums and total payment sum.
- `ctrl_strat_aeneas.payments.refund_controller_balance_delta`:
  - Skips transfer when controller balance did not exceed `balance_before`,
  - Transfers exact `max 0 (bal - balance_before)` when positive,
  - Preserves pre-existing controller balance (`bal' ≥ balance_before` whenever
    `bal ≥ balance_before`; `bal' = balance_before` after refund).
- `ctrl_strat_aeneas.strategies.legs` & `strategy_finalize`:
  - `repay_debt_from_controller`: rejects `debt_available ≤ 0` (including
    `i128::MIN`) via `transfer_amount_measured`, enforces measured transfer +
    `repay_prefunded_position` + delta-only controller refund,
  - `execute_withdraw_all`: withdraws all supply positions with
    `WITHDRAW_ALL_SENTINEL` and `PositionAction.CloseWd`, and is gated on
    zero debt (`borrow_positions = []`) in `process_repay_debt_with_collateral`,
  - `net_settle_collateral_against_debt`: enforces spoke asset flags
    (`AllowOnExit`), requires both supply and debt positions to exist, calls
    `pool_net_settle_call`, and merges both legs with `settled_amount` (while
    `process_repay_debt_with_collateral` rejects non-positive amounts and
    non-empty swap payloads before entering net settlement),
  - `withdraw_and_swap_from_supply`: requires existing supply position and
    validates swap output (`0 < actual_withdrawn`, `swap ≠ []` for distinct
    tokens; `swap = []` for same-token passthrough),
  - `strategy_finalize`: strictly enforces `enforce_post_pool_solvency` before
    finalizing, failing closed whenever solvency fails, and enforced at the end
    of `process_repay_debt_with_collateral`, `process_swap_collateral`, and
    `process_swap_debt`.
-/
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.ControllerStrategies

open Aeneas Aeneas.Std Result
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge
open EntrypointsAeneas.Proofs.ControllerStrategies

namespace EntrypointsAeneas.Proofs.PaymentsAndLegs

/-! ## 1. Pure Map & List Helpers -/

open Classical in
private theorem map_get_set_same {K V : Type _} (m : aeneas_entrypoints_shim.Map K V)
    (k : K) (v : V) :
    aeneas_entrypoints_shim.Map.get (mapSetAux k v m) k = ok (some v) := by
  unfold aeneas_entrypoints_shim.Map.get
  congr 1
  induction m with
  | nil => simp [mapSetAux]
  | cons hd tl ih =>
    rcases hd with ⟨k', v'⟩
    by_cases heq : k' = k <;> simp [mapSetAux, heq, ih]

open Classical in
private theorem map_get_set_other {K V : Type _} (m : aeneas_entrypoints_shim.Map K V)
    (k k2 : K) (v : V) (hne : k2 ≠ k) :
    aeneas_entrypoints_shim.Map.get (mapSetAux k v m) k2 =
      aeneas_entrypoints_shim.Map.get m k2 := by
  unfold aeneas_entrypoints_shim.Map.get
  congr 1
  induction m with
  | nil => simp [mapSetAux, hne.symm]
  | cons hd tl ih =>
    rcases hd with ⟨k', v'⟩
    simp only [mapSetAux]
    by_cases h1 : k' = k
    · subst h1; simp [hne.symm]
    · simp only [h1, ↓reduceIte, List.find?_cons]
      by_cases h2 : k' = k2 <;> simp [h2, ih]

private theorem hub_asset_key_clone_ok (k : common.types.pool.HubAssetKey) :
    common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone k = ok k := by
  cases k
  simp [common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone, lift]

/-- Per-asset integer sum of payment amounts in `ps` for key `k`. -/
noncomputable def keySum (k : common.types.pool.HubAssetKey)
    (ps : List (common.types.pool.HubAssetKey × Std.I128)) : Int :=
  open Classical in
  match ps with
  | [] => 0
  | (k', a) :: rest => (if k' = k then a.val else 0) + keySum k rest

private theorem keySum_nil (k : common.types.pool.HubAssetKey) :
    keySum k [] = 0 := rfl

private theorem keySum_append (k : common.types.pool.HubAssetKey)
    (l1 l2 : List (common.types.pool.HubAssetKey × Std.I128)) :
    keySum k (l1 ++ l2) = keySum k l1 + keySum k l2 := by
  induction l1 with
  | nil => simp [keySum]
  | cons hd tl ih =>
    rcases hd with ⟨k', a⟩
    simp [keySum, ih, Int.add_assoc]

private theorem keySum_zero_of_not_mem (k : common.types.pool.HubAssetKey)
    (ps : List (common.types.pool.HubAssetKey × Std.I128))
    (hnotin : ∀ p ∈ ps, p.1 ≠ k) :
    keySum k ps = 0 := by
  induction ps with
  | nil => rfl
  | cons hd tl ih =>
    rcases hd with ⟨k', a⟩
    have hne : k' ≠ k := hnotin (k', a) (by simp)
    have htl : ∀ p ∈ tl, p.1 ≠ k := fun p hp => hnotin p (by simp [hp])
    simp [keySum, hne, ih htl]

/-- Deduplicate keys preserving first-seen order (starting after `seen`). -/
noncomputable def dedupKeysAux (seen : List common.types.pool.HubAssetKey) :
    List common.types.pool.HubAssetKey → List common.types.pool.HubAssetKey
  | [] => []
  | k :: rest =>
    open Classical in
    if k ∈ seen then dedupKeysAux seen rest
    else k :: dedupKeysAux (seen ++ [k]) rest

noncomputable def dedupFirstSeen (ks : List common.types.pool.HubAssetKey) :
    List common.types.pool.HubAssetKey :=
  dedupKeysAux [] ks

/-! ## 2. `aggregate_positive_payments` (`payments.rs`) -/

private theorem loop0_nil (env : aeneas_entrypoints_shim.Env)
    (order : aeneas_entrypoints_shim.Vec common.types.pool.HubAssetKey)
    (totals : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 [] env order totals =
      ok (order, totals) := by
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0
  rw [loop]
  simp [ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0.body,
    aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

private theorem loop0_cons (env : aeneas_entrypoints_shim.Env)
    (k : common.types.pool.HubAssetKey) (a : Std.I128)
    (rest : List (common.types.pool.HubAssetKey × Std.I128))
    (order : aeneas_entrypoints_shim.Vec common.types.pool.HubAssetKey)
    (totals : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 ((k, a) :: rest) env order totals =
      (do
        let previous ← aeneas_entrypoints_shim.Map.get totals k
        let next ← ctrl_strat_aeneas.payments.aggregate_payment_amount env previous a
        let order1 ←
          if previous.isNone then aeneas_entrypoints_shim.Vec.push_back order k else ok order
        let totals1 ← aeneas_entrypoints_shim.Map.set totals k next
        ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rest env order1 totals1) := by
  conv =>
    lhs
    unfold ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0
    rw [loop]
  simp [ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0.body,
    aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    hub_asset_key_clone_ok,
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0]

private theorem loop1_nil (env : aeneas_entrypoints_shim.Env)
    (totals : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128)
    (result : aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128)) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 [] env totals result =
      ok result := by
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1
  rw [loop]
  simp [ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1.body,
    aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

private theorem loop1_cons (env : aeneas_entrypoints_shim.Env)
    (totals : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128)
    (k : common.types.pool.HubAssetKey)
    (rest : List common.types.pool.HubAssetKey)
    (result : aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128)) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 (k :: rest) env totals result =
      (do
        let o1 ← aeneas_entrypoints_shim.Map.get totals k
        let amount ← common.validation.expect_invariant env o1
        let result1 ← aeneas_entrypoints_shim.Vec.push_back result (k, amount)
        ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 rest env totals result1) := by
  conv =>
    lhs
    unfold ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1
    rw [loop]
  simp [ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1.body,
    aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    hub_asset_key_clone_ok,
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1]

/-- Loop-0 invariant connecting accumulated `prefix` payments with `(order, totals)`. -/
private def Loop0Inv
    (prefixList : List (common.types.pool.HubAssetKey × Std.I128))
    (order : List common.types.pool.HubAssetKey)
    (totals : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128) : Prop :=
  order.Nodup ∧
  order = dedupFirstSeen (prefixList.map Prod.fst) ∧
  (∀ k, k ∈ order ↔ ∃ p ∈ prefixList, p.1 = k) ∧
  (∀ k, (aeneas_entrypoints_shim.Map.get totals k = ok none ↔ k ∉ order) ∧
        (k ∈ order → ∃ v : Std.I128,
          aeneas_entrypoints_shim.Map.get totals k = ok (some v) ∧
          v.val = keySum k prefixList ∧
          0 < v.val))

private theorem loop0Inv_init : Loop0Inv [] [] [] := by
  refine ⟨List.nodup_nil, rfl, ?_, ?_⟩
  · intro k; simp
  · intro k
    constructor
    · simp [aeneas_entrypoints_shim.Map.get]
    · intro h; simp at h

private theorem dedupFirstSeen_mem_iff (ks : List common.types.pool.HubAssetKey)
    (k : common.types.pool.HubAssetKey) :
    k ∈ dedupFirstSeen ks ↔ k ∈ ks := by
  have hgen : ∀ (seen ks : List common.types.pool.HubAssetKey),
      k ∉ seen → (k ∈ dedupKeysAux seen ks ↔ k ∈ ks) := by
    intro seen ks
    induction ks generalizing seen with
    | nil => intro _; simp [dedupKeysAux]
    | cons hd tl ih =>
      intro hns
      unfold dedupKeysAux
      by_cases hhd : hd ∈ seen
      · simp only [hhd, ↓reduceIte]
        have hne : k ≠ hd := fun heq => hns (heq ▸ hhd)
        simpa [hne] using ih seen hns
      · simp only [hhd, ↓reduceIte]
        by_cases heq : k = hd
        · subst heq; simp
        · have hns' : k ∉ seen ++ [hd] := by simp [hns, heq]
          simp [heq, ih (seen ++ [hd]) hns']
  exact hgen [] ks (by simp)

open Classical in
private theorem dedupFirstSeen_concat (l : List common.types.pool.HubAssetKey)
    (k : common.types.pool.HubAssetKey) :
    dedupFirstSeen (l ++ [k]) =
      if k ∈ dedupFirstSeen l then dedupFirstSeen l else dedupFirstSeen l ++ [k] := by
  have ite_congr : ∀ {P Q : Prop} [Decidable P] [Decidable Q] {α : Type _}
      (h : P ↔ Q) {a b : α}, (if P then a else b) = (if Q then a else b) := by
    intro P Q _ _ α h a b
    by_cases hp : P
    · simp [hp, h.mp hp]
    · simp [hp, h.not.mp hp]
  have hgen : ∀ (seen l : List common.types.pool.HubAssetKey),
      dedupKeysAux seen (l ++ [k]) =
        if k ∈ seen ∨ k ∈ l then dedupKeysAux seen l else dedupKeysAux seen l ++ [k] := by
    intro seen l
    induction l generalizing seen with
    | nil =>
      simp only [List.nil_append, List.not_mem_nil, or_false]
      unfold dedupKeysAux
      by_cases hk : k ∈ seen <;> simp [hk, dedupKeysAux]
    | cons hd tl ih =>
      simp only [List.cons_append]
      unfold dedupKeysAux
      by_cases hhd : hd ∈ seen
      · simp only [hhd, ↓reduceIte]
        rw [ih seen]
        by_cases hk : k = hd
        · subst hk; simp [hhd]
        · exact ite_congr (by simp [List.mem_cons, hk])
      · simp only [hhd, ↓reduceIte]
        rw [ih (seen ++ [hd])]
        by_cases hk : k = hd
        · subst hk
          simp [List.mem_append, List.mem_cons]
        · by_cases hmem : k ∈ seen ∨ k ∈ tl <;>
            simp [hmem, hk, List.mem_append, List.mem_cons]
  have h0 := hgen [] l
  simp only [List.not_mem_nil, false_or] at h0
  unfold dedupFirstSeen
  rw [h0]
  by_cases hm : k ∈ dedupFirstSeen l
  · have hm' : k ∈ l := (dedupFirstSeen_mem_iff l k).mp hm
    have hm'' : k ∈ dedupKeysAux [] l := by simpa [dedupFirstSeen] using hm
    simp [hm'', hm']
  · have hm' : k ∉ l := fun h => hm ((dedupFirstSeen_mem_iff l k).mpr h)
    have hm'' : k ∉ dedupKeysAux [] l := by simpa [dedupFirstSeen] using hm
    simp [hm'', hm']

private theorem loop0_step_rejects_nonpos
    (env : aeneas_entrypoints_shim.Env)
    (prev : Option Std.I128) (a : Std.I128)
    (ha : a.val ≤ 0) :
    ctrl_strat_aeneas.payments.aggregate_payment_amount env prev a = fail .assertionFailure := by
  unfold ctrl_strat_aeneas.payments.aggregate_payment_amount common.validation.require_positive_amount
  have hnot : ¬ (a > 0#i128) := by
    change ¬ (0#i128 < a); rw [IScalar.lt_equiv]; simp; omega
  simp [massert, hnot]

private theorem loop0_step_overflow_fails
    (env : aeneas_entrypoints_shim.Env)
    (prev : Option Std.I128) (a : Std.I128)
    (hpos : 0 < a.val)
    (hov : core.num.I128.MAX.val < (prev.getD 0#i128).val + a.val) :
    ctrl_strat_aeneas.payments.aggregate_payment_amount env prev a = fail .panic := by
  unfold ctrl_strat_aeneas.payments.aggregate_payment_amount
  have hp := (require_positive_amount_iff env a).mpr hpos
  have hbase : core.option.Option.unwrap_or prev 0#i128 = prev.getD 0#i128 := by
    cases prev <;> rfl
  have hnone : I128.checked_add (prev.getD 0#i128) a = none := by
    have hspec := I128.checked_add_bv_spec (prev.getD 0#i128) a
    rw [show I128.checked_add (prev.getD 0#i128) a =
      core.num.checked_add_IScalar (prev.getD 0#i128) a from rfl]
    cases hc : core.num.checked_add_IScalar (prev.getD 0#i128) a with
    | none => rfl
    | some s =>
      rw [hc] at hspec
      have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
      have hbd := i128_bounds s
      omega
  simp [hp, lift, hbase, hnone, core.option.Option.unwrap_or_else,
    ctrl_strat_aeneas.payments.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

private theorem loop0_invariant_step
    (env : aeneas_entrypoints_shim.Env)
    (pref : List (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey) (a nxt : Std.I128)
    (order : aeneas_entrypoints_shim.Vec common.types.pool.HubAssetKey)
    (totals : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128)
    (hinv : Loop0Inv pref order totals)
    (prev : Option Std.I128)
    (hget : aeneas_entrypoints_shim.Map.get totals k = ok prev)
    (hagg : ctrl_strat_aeneas.payments.aggregate_payment_amount env prev a = ok nxt) :
    Loop0Inv (pref ++ [(k, a)])
      (if prev.isNone then order ++ [k] else order)
      (mapSetAux k nxt totals) := by
  obtain ⟨hnodup, hdedup, hmem, hmap⟩ := hinv
  have ⟨hapos, hnxtVal⟩ := aggregate_payment_amount_spec env prev a nxt hagg
  have hmem_k : k ∈ order ↔ ∃ p ∈ pref, p.1 = k := hmem k
  have hprev_iff : prev = none ↔ k ∉ order := by
    have h1 := (hmap k).1
    rw [hget] at h1
    simpa using h1
  have hprev_val : (prev.getD 0#i128).val = keySum k pref := by
    cases prev with
    | none =>
      have hno : k ∉ order := hprev_iff.mp rfl
      have hnp : ∀ p ∈ pref, p.1 ≠ k := fun p hp heq => hno (hmem_k.mpr ⟨p, hp, heq⟩)
      rw [keySum_zero_of_not_mem k pref hnp]; rfl
    | some v =>
      have hk : k ∈ order := by
        by_contra hno
        have := hprev_iff.mpr hno
        simp at this
      obtain ⟨v', hv', hvval, _⟩ := (hmap k).2 hk
      rw [hget] at hv'
      simp only [ok.injEq, Option.some.injEq] at hv'
      subst hv'
      exact hvval
  have hnxt_sum : nxt.val = keySum k (pref ++ [(k, a)]) := by
    rw [hnxtVal, hprev_val, keySum_append]
    simp [keySum]
  have hnxt_pos : 0 < nxt.val := by
    cases prev with
    | none =>
      simp only [Option.getD_none] at hnxtVal
      have h0v : (0#i128 : Std.I128).val = 0 := by decide
      rw [h0v] at hnxtVal
      omega
    | some v =>
      have hk : k ∈ order := by
        by_contra hno
        have := hprev_iff.mpr hno
        simp at this
      obtain ⟨v', hv', _, hvpos⟩ := (hmap k).2 hk
      rw [hget] at hv'
      simp only [ok.injEq, Option.some.injEq] at hv'
      subst hv'
      simp only [Option.getD_some] at hnxtVal
      omega
  have hdedup_eq : (if prev.isNone then order ++ [k] else order) =
      dedupFirstSeen ((pref ++ [(k, a)]).map Prod.fst) := by
    rw [List.map_append, List.map_cons, List.map_nil, dedupFirstSeen_concat, ← hdedup]
    cases prev with
    | none =>
      have hno : k ∉ order := hprev_iff.mp rfl
      simp [hno]
    | some _ =>
      have hk : k ∈ order := by
        by_contra hno
        have := hprev_iff.mpr hno
        simp at this
      simp [hk]
  refine ⟨?_, hdedup_eq, ?_, ?_⟩
  · cases prev with
    | none =>
      have hno : k ∉ order := hprev_iff.mp rfl
      simpa using List.Nodup.append hnodup (List.nodup_singleton k) (by simpa using hno)
    | some _ => simpa using hnodup
  · intro x
    cases prev with
    | none =>
      simp only [Option.isNone_none, ↓reduceIte, List.mem_append, List.mem_singleton, hmem x]
      constructor
      · rintro (hx | rfl)
        · obtain ⟨p, hp, hpx⟩ := hx; exact ⟨p, by simp [hp], hpx⟩
        · exact ⟨(x, a), by simp, rfl⟩
      · rintro ⟨p, hp, hpx⟩
        rcases hp with hp | hpeq
        · exact Or.inl ⟨p, hp, hpx⟩
        · rw [hpeq] at hpx; exact Or.inr hpx.symm
    | some _ =>
      have hk : k ∈ order := by
        by_contra hno
        have := hprev_iff.mpr hno
        simp at this
      simp only [Option.isNone_some, Bool.false_eq_true, ↓reduceIte, hmem x]
      constructor
      · intro hx; obtain ⟨p, hp, hpx⟩ := hx; exact ⟨p, by simp [hp], hpx⟩
      · rintro ⟨p, hp, hpx⟩
        simp only [List.mem_append, List.mem_singleton] at hp
        rcases hp with hp | rfl
        · exact ⟨p, hp, hpx⟩
        · rw [← hpx]; exact (hmem k).mp hk
  · intro x
    by_cases hxk : x = k
    · subst hxk
      have hmemx : x ∈ (if prev.isNone then order ++ [x] else order) := by
        cases prev with
        | none => simp
        | some _ =>
          have hk : x ∈ order := by
            by_contra hno
            have := hprev_iff.mpr hno
            simp at this
          exact hk
      have hmemx' : x ∈ (if prev = none then order ++ [x] else order) := by
        cases prev
        · simp only [Option.isNone_none, ↓reduceIte] at hmemx; simp [hmemx]
        · simp only [Option.isNone_some, Bool.false_eq_true, ↓reduceIte] at hmemx; simp [hmemx]
      constructor
      · rw [map_get_set_same]; simp [hmemx']
      · intro _
        exact ⟨nxt, map_get_set_same totals x nxt, hnxt_sum, hnxt_pos⟩
    · have hmemx : (x ∈ if prev.isNone then order ++ [k] else order) ↔ x ∈ order := by
        cases prev <;> simp [hxk]
      rw [map_get_set_other totals k x nxt hxk]
      have hks : keySum x (pref ++ [(k, a)]) = keySum x pref := by
        rw [keySum_append]; simp [keySum, Ne.symm hxk]
      constructor
      · rw [hmemx]; exact (hmap x).1
      · intro hx
        obtain ⟨v, hv, hvval, hvpos⟩ := (hmap x).2 (hmemx.mp hx)
        exact ⟨v, hv, by rw [hks]; exact hvval, hvpos⟩

private theorem loop0_spec_aux
    (env : aeneas_entrypoints_shim.Env)
    (rem pref : List (common.types.pool.HubAssetKey × Std.I128))
    (order orderOut : aeneas_entrypoints_shim.Vec common.types.pool.HubAssetKey)
    (totals totalsOut : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128)
    (hinv : Loop0Inv pref order totals)
    (hloop : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rem env order totals =
      ok (orderOut, totalsOut)) :
    (∀ p ∈ rem, 0 < p.2.val) ∧
    Loop0Inv (pref ++ rem) orderOut totalsOut := by
  induction rem generalizing pref order totals with
  | nil =>
    rw [loop0_nil] at hloop
    simp only [ok.injEq, Prod.mk.injEq] at hloop
    obtain ⟨rfl, rfl⟩ := hloop
    exact ⟨fun _ hp => by simp at hp, by simpa using hinv⟩
  | cons hd tl ih =>
    rcases hd with ⟨k, a⟩
    rw [loop0_cons] at hloop
    obtain ⟨prev, hget, hloop⟩ := bind_eq_ok hloop
    obtain ⟨nxt, hagg, hloop⟩ := bind_eq_ok hloop
    obtain ⟨order1, hord, hloop⟩ := bind_eq_ok hloop
    obtain ⟨totals1, htot, hloop⟩ := bind_eq_ok hloop
    have hordEq : order1 = if prev.isNone then order ++ [k] else order := by
      cases prev <;> simp [aeneas_entrypoints_shim.Vec.push_back] at hord <;> exact hord.symm
    have htotEq : totals1 = mapSetAux k nxt totals := by
      simp [aeneas_entrypoints_shim.Map.set] at htot; exact htot.symm
    subst hordEq; subst htotEq
    have ⟨hapos, _⟩ := aggregate_payment_amount_spec env prev a nxt hagg
    have hinv1 := loop0_invariant_step env pref k a nxt order totals hinv prev hget hagg
    obtain ⟨htlpos, hinv2⟩ := ih (pref ++ [(k, a)]) _ _ hinv1 hloop
    refine ⟨?_, ?_⟩
    · intro p hp
      simp only [List.mem_cons] at hp
      rcases hp with rfl | hp
      · exact hapos
      · exact htlpos p hp
    · simpa [List.append_assoc] using hinv2

private theorem loop1_spec_aux
    (env : aeneas_entrypoints_shim.Env)
    (totals : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128)
    (keys : List common.types.pool.HubAssetKey)
    (acc res : aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (hall : ∀ k ∈ keys, ∃ v : Std.I128, aeneas_entrypoints_shim.Map.get totals k = ok (some v))
    (hloop : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 keys env totals acc = ok res) :
    ∃ suffix : List (common.types.pool.HubAssetKey × Std.I128),
      res = acc ++ suffix ∧
      suffix.map Prod.fst = keys ∧
      ∀ k v, (k, v) ∈ suffix → aeneas_entrypoints_shim.Map.get totals k = ok (some v) := by
  induction keys generalizing acc with
  | nil =>
    rw [loop1_nil] at hloop
    simp only [ok.injEq] at hloop
    subst hloop
    exact ⟨[], by simp, rfl, fun _ _ h => by simp at h⟩
  | cons hd tl ih =>
    rw [loop1_cons] at hloop
    obtain ⟨o1, ho1, hloop⟩ := bind_eq_ok hloop
    obtain ⟨amt, hamt, hloop⟩ := bind_eq_ok hloop
    obtain ⟨acc1, hpush, hloop⟩ := bind_eq_ok hloop
    simp only [aeneas_entrypoints_shim.Vec.push_back, ok.injEq] at hpush
    obtain ⟨v0, hv0⟩ := hall hd (by simp)
    rw [hv0] at ho1
    simp only [ok.injEq] at ho1
    have hamtEq : amt = v0 := by
      rw [← ho1] at hamt
      unfold common.validation.expect_invariant at hamt
      simp [core.option.Option.unwrap_or_else] at hamt
      exact hamt.symm
    rw [← hpush, hamtEq] at hloop
    obtain ⟨suf, hsuf, hmap, hvals⟩ :=
      ih (acc ++ [(hd, v0)]) (fun k hk => hall k (by simp [hk])) hloop
    refine ⟨(hd, v0) :: suf, by simpa [List.append_assoc] using hsuf,
      by simp [hmap], ?_⟩
    intro k v hmem
    simp only [List.mem_cons, Prod.mk.injEq] at hmem
    rcases hmem with ⟨rfl, rfl⟩ | hmem
    · exact hv0
    · exact hvals k v hmem

/-- **Empty payments rejection (`aggregate_positive_payments`)**:
Rejects empty input vector with `fail .assertionFailure`. -/
theorem aggregate_positive_payments_rejects_empty (env : aeneas_entrypoints_shim.Env) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments env [] = fail .assertionFailure :=
  ControllerStrategies.aggregate_positive_payments_rejects_empty env

/-- **Non-positive payment rejection (`aggregate_positive_payments`)**:
No payment list containing an entry with `amount ≤ 0` (including `0`, negative
amounts, or `i128::MIN`) can ever succeed. -/
theorem aggregate_positive_payments_rejects_nonpositive_entry
    (env : aeneas_entrypoints_shim.Env)
    (payments : aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey) (a : Std.I128)
    (hmem : (k, a) ∈ payments) (hle : a.val ≤ 0) :
    ∀ res, ctrl_strat_aeneas.payments.aggregate_positive_payments env payments ≠ ok res := by
  intro res hok
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments at hok
  obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  simp only [aeneas_entrypoints_shim.Vec.new, aeneas_entrypoints_shim.Map.new,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, bind_ok] at hok
  obtain ⟨⟨order1, totals1⟩, hloop0, _⟩ := bind_eq_ok hok
  have ⟨hpos, _⟩ := loop0_spec_aux env payments [] [] order1 [] totals1 loop0Inv_init hloop0
  have hp := hpos (k, a) hmem
  dsimp at hp
  omega

/-- **`i128::MIN` rejection (`aggregate_positive_payments`)**:
Any payment list containing `core.num.I128.MIN` is rejected. -/
theorem aggregate_positive_payments_rejects_i128_min
    (env : aeneas_entrypoints_shim.Env)
    (payments : aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey)
    (hmem : (k, core.num.I128.MIN) ∈ payments) :
    ∀ res, ctrl_strat_aeneas.payments.aggregate_positive_payments env payments ≠ ok res :=
  aggregate_positive_payments_rejects_nonpositive_entry env payments k core.num.I128.MIN
    hmem (by decide)

/-- **Direct first non-positive rejection (`aggregate_positive_payments`)**:
If every entry in `pref` is valid (no overflow in `loop0`), and the next entry
has `a ≤ 0`, `aggregate_positive_payments` immediately fails with
`fail .assertionFailure`. -/
theorem aggregate_positive_payments_rejects_first_nonpos
    (env : aeneas_entrypoints_shim.Env)
    (pref rest : List (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey) (a : Std.I128)
    (order1 : aeneas_entrypoints_shim.Vec common.types.pool.HubAssetKey)
    (totals1 : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128)
    (hpref : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 pref env [] [] =
      ok (order1, totals1))
    (hle : a.val ≤ 0) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments env (pref ++ (k, a) :: rest) =
      fail .assertionFailure := by
  have hne : pref ++ (k, a) :: rest ≠ [] := by
    cases pref <;> simp
  have hneOk : common.validation.require_non_empty_payments env (pref ++ (k, a) :: rest) = ok () :=
    (require_non_empty_payments_iff env _).mpr hne
  have hsplit : ∀ rem1 rem2 ord tot ord1 tot1,
      ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rem1 env ord tot = ok (ord1, tot1) →
      ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 (rem1 ++ rem2) env ord tot =
        ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rem2 env ord1 tot1 := by
    intro rem1 rem2
    induction rem1 with
    | nil =>
      intro ord tot ord1 tot1 h1
      rw [loop0_nil] at h1
      simp only [ok.injEq, Prod.mk.injEq] at h1
      obtain ⟨rfl, rfl⟩ := h1
      rfl
    | cons hd tl ih =>
      rcases hd with ⟨kh, ah⟩
      intro ord tot ord1 tot1 h1
      simp only [List.cons_append, loop0_cons] at h1 ⊢
      obtain ⟨prev, hget, h1⟩ := bind_eq_ok h1
      obtain ⟨nxt, hagg, h1⟩ := bind_eq_ok h1
      obtain ⟨ord', hpush, h1⟩ := bind_eq_ok h1
      obtain ⟨tot', hset, h1⟩ := bind_eq_ok h1
      rw [hget, bind_ok, hagg, bind_ok, hpush, bind_ok, hset, bind_ok]
      exact ih _ _ _ _ h1
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments
  simp only [hneOk, aeneas_entrypoints_shim.Vec.new, aeneas_entrypoints_shim.Map.new,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, bind_ok]
  rw [hsplit pref ((k, a) :: rest) [] [] order1 totals1 hpref, loop0_cons]
  obtain ⟨prev, hget⟩ : ∃ prev, aeneas_entrypoints_shim.Map.get totals1 k = ok prev :=
    ⟨_, rfl⟩
  simp [hget, loop0_step_rejects_nonpos env prev a hle]

/-- **Per-asset `i128` sum overflow rejection (`aggregate_positive_payments`)**:
If `pref` succeeds in `loop0`, and the next entry `(k, a)` has `0 < a.val` but
pushes `keySum k pref + a.val > I128.MAX`, `aggregate_positive_payments` fails
with `fail .panic`. -/
theorem aggregate_positive_payments_rejects_overflow
    (env : aeneas_entrypoints_shim.Env)
    (pref rest : List (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey) (a : Std.I128)
    (order1 : aeneas_entrypoints_shim.Vec common.types.pool.HubAssetKey)
    (totals1 : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128)
    (hpref : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 pref env [] [] =
      ok (order1, totals1))
    (hpos : 0 < a.val)
    (hov : core.num.I128.MAX.val < keySum k pref + a.val) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments env (pref ++ (k, a) :: rest) =
      fail .panic := by
  have hne : pref ++ (k, a) :: rest ≠ [] := by cases pref <;> simp
  have hneOk : common.validation.require_non_empty_payments env (pref ++ (k, a) :: rest) = ok () :=
    (require_non_empty_payments_iff env _).mpr hne
  have hsplit : ∀ rem1 rem2 ord tot ord1 tot1,
      ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rem1 env ord tot = ok (ord1, tot1) →
      ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 (rem1 ++ rem2) env ord tot =
        ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rem2 env ord1 tot1 := by
    intro rem1 rem2
    induction rem1 with
    | nil =>
      intro ord tot ord1 tot1 h1
      rw [loop0_nil] at h1
      simp only [ok.injEq, Prod.mk.injEq] at h1
      obtain ⟨rfl, rfl⟩ := h1
      rfl
    | cons hd tl ih =>
      rcases hd with ⟨kh, ah⟩
      intro ord tot ord1 tot1 h1
      simp only [List.cons_append, loop0_cons] at h1 ⊢
      obtain ⟨prev, hget, h1⟩ := bind_eq_ok h1
      obtain ⟨nxt, hagg, h1⟩ := bind_eq_ok h1
      obtain ⟨ord', hpush, h1⟩ := bind_eq_ok h1
      obtain ⟨tot', hset, h1⟩ := bind_eq_ok h1
      rw [hget, bind_ok, hagg, bind_ok, hpush, bind_ok, hset, bind_ok]
      exact ih _ _ _ _ h1
  have ⟨_, hinv⟩ := loop0_spec_aux env pref [] [] order1 [] totals1 loop0Inv_init hpref
  simp only [List.nil_append] at hinv
  obtain ⟨_, _, hmem, hmap⟩ := hinv
  obtain ⟨prev, hget⟩ : ∃ prev, aeneas_entrypoints_shim.Map.get totals1 k = ok prev := ⟨_, rfl⟩
  have hprevVal : (prev.getD 0#i128).val = keySum k pref := by
    cases prev with
    | none =>
      have hno : k ∉ order1 := (hmap k).1.mp hget
      have hnp : ∀ p ∈ pref, p.1 ≠ k := fun p hp heq => hno ((hmem k).mpr ⟨p, hp, heq⟩)
      rw [keySum_zero_of_not_mem k pref hnp]; rfl
    | some v =>
      have hk : k ∈ order1 := by
        by_contra hno
        have := (hmap k).1.mpr hno
        rw [hget] at this; simp at this
      obtain ⟨v', hv', hvval, _⟩ := (hmap k).2 hk
      rw [hget] at hv'; simp only [ok.injEq, Option.some.injEq] at hv'; subst hv'; exact hvval
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments
  simp only [hneOk, aeneas_entrypoints_shim.Vec.new, aeneas_entrypoints_shim.Map.new,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, bind_ok]
  rw [hsplit pref ((k, a) :: rest) [] [] order1 totals1 hpref, loop0_cons, hget, bind_ok]
  rw [loop0_step_overflow_fails env prev a hpos (by omega)]
  simp

open Classical in
private theorem sum_map_eq_sum_keys
    (ks : List common.types.pool.HubAssetKey)
    (hnodup : ks.Nodup)
    (res : List (common.types.pool.HubAssetKey × Std.I128))
    (hmap : res.map Prod.fst = ks)
    (ps : List (common.types.pool.HubAssetKey × Std.I128))
    (hres : ∀ k v, (k, v) ∈ res → v.val = keySum k ps)
    (hcover : ∀ p ∈ ps, p.1 ∈ ks) :
    (res.map (fun p => p.2.val)).sum = (ps.map (fun p => p.2.val)).sum := by
  induction ks generalizing res ps with
  | nil =>
    cases res with
    | nil =>
      cases ps with
      | nil => simp
      | cons p pt => exfalso; exact absurd (hcover p (by simp)) (by simp)
    | cons _ _ => simp at hmap
  | cons hk tl ih =>
    cases res with
    | nil => simp at hmap
    | cons rhd rtl =>
      rcases rhd with ⟨rk, rv⟩
      simp only [List.map_cons, List.cons.injEq] at hmap
      obtain ⟨rfl, hrtl⟩ := hmap
      have hnd_tl : tl.Nodup := (List.nodup_cons.mp hnodup).2
      have hnotin : rk ∉ tl := (List.nodup_cons.mp hnodup).1
      have hrv : rv.val = keySum rk ps := hres rk rv (by simp)
      let ps_rk := ps.filter (fun p => @decide (p.1 = rk) (Classical.propDecidable _))
      let ps_other := ps.filter (fun p => !@decide (p.1 = rk) (Classical.propDecidable _))
      have hpart_sum : (ps.map (fun p => p.2.val)).sum =
          (ps_rk.map (fun p => p.2.val)).sum + (ps_other.map (fun p => p.2.val)).sum := by
        clear hrv ih hres hcover hrtl hnodup hnd_tl hnotin
        induction ps with
        | nil => simp [ps_rk, ps_other]
        | cons p pt ihp =>
          rcases p with ⟨pk, pa⟩
          by_cases heq : pk = rk <;> simp [ps_rk, ps_other, heq, ihp] <;> omega
      have hkey_eq : keySum rk ps = (ps_rk.map (fun p => p.2.val)).sum := by
        clear ih hres hcover hrtl hnodup hnd_tl hnotin hpart_sum hrv
        induction ps with
        | nil => simp [ps_rk, keySum]
        | cons p pt ihp =>
          rcases p with ⟨pk, pa⟩
          by_cases heq : pk = rk <;> simp [ps_rk, keySum, heq, ihp]
      have hother_key : ∀ k, k ≠ rk → keySum k ps = keySum k ps_other := by
        intro k hne
        clear ih hres hcover hrtl hnodup hnd_tl hnotin hpart_sum hrv hkey_eq
        induction ps with
        | nil => simp [ps_other, keySum]
        | cons p pt ihp =>
          rcases p with ⟨pk, pa⟩
          by_cases heq : pk = rk
          · subst heq; simp [ps_other, keySum, Ne.symm hne, ihp]
          · simp [ps_other, keySum, heq, ihp]
      have htl_res : ∀ k v, (k, v) ∈ rtl → v.val = keySum k ps_other := by
        intro k v hmem
        have hk_tl : k ∈ tl := hrtl ▸ List.mem_map.mpr ⟨(k, v), hmem, rfl⟩
        have hne : k ≠ rk := fun heq => hnotin (heq ▸ hk_tl)
        rw [← hother_key k hne]
        exact hres k v (by simp [hmem])
      have htl_cov : ∀ p ∈ ps_other, p.1 ∈ tl := by
        intro p hp
        have hmem_ps : p ∈ ps := (List.mem_filter.mp hp).1
        have hne : p.1 ≠ rk := by
          have := (List.mem_filter.mp hp).2
          simpa using this
        have hmem_ks := hcover p hmem_ps
        simp only [List.mem_cons] at hmem_ks
        rcases hmem_ks with heq | htl
        · exact absurd heq hne
        · exact htl
      have ihSum := ih hnd_tl rtl hrtl ps_other htl_res htl_cov
      simp only [List.map_cons, List.sum_cons]
      omega

/-- **Full specification of `aggregate_positive_payments`**:
Whenever `aggregate_positive_payments env payments = ok res`:
1. `payments ≠ []` and `res ≠ []`,
2. Every input `(k, a) ∈ payments` satisfies `0 < a.val`,
3. Every output `(k, total) ∈ res` satisfies `0 < total.val ≤ I128.MAX`,
4. Output `HubAssetKey`s are duplicate-free (`(res.map Prod.fst).Nodup`) and
   equal `dedupFirstSeen (payments.map Prod.fst)`,
5. Per-asset sum conservation: every output `(k, total) ∈ res` satisfies
   `total.val = keySum k payments` (and unrepresented keys have `keySum k payments = 0`),
6. Total sum conservation: `(res.map (·.2.val)).sum = (payments.map (·.2.val)).sum`. -/
theorem aggregate_positive_payments_spec
    (env : aeneas_entrypoints_shim.Env)
    (payments res : aeneas_entrypoints_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (h : ctrl_strat_aeneas.payments.aggregate_positive_payments env payments = ok res) :
    payments ≠ [] ∧
    res ≠ [] ∧
    (∀ p ∈ payments, 0 < p.2.val) ∧
    (∀ r ∈ res, 0 < r.2.val ∧ r.2.val ≤ core.num.I128.MAX.val) ∧
    (res.map Prod.fst).Nodup ∧
    res.map Prod.fst = dedupFirstSeen (payments.map Prod.fst) ∧
    (∀ k total, (k, total) ∈ res → total.val = keySum k payments) ∧
    (∀ k, k ∉ res.map Prod.fst → keySum k payments = 0) ∧
    (res.map (fun p => p.2.val)).sum = (payments.map (fun p => p.2.val)).sum := by
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments at h
  obtain ⟨_, hne, h⟩ := bind_eq_ok h
  have hpayNe : payments ≠ [] := (require_non_empty_payments_iff env payments).mp hne
  simp only [aeneas_entrypoints_shim.Vec.new, aeneas_entrypoints_shim.Map.new,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, bind_ok] at h
  obtain ⟨⟨order1, totals1⟩, hloop0, h⟩ := bind_eq_ok h
  simp only [aeneas_entrypoints_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
    bind_ok] at h
  have ⟨hpos_in, hinv⟩ := loop0_spec_aux env payments [] [] order1 [] totals1 loop0Inv_init hloop0
  simp only [List.nil_append] at hinv
  obtain ⟨hnodup, hdedup, hmem, hmap⟩ := hinv
  have hall : ∀ k ∈ order1, ∃ v : Std.I128,
      aeneas_entrypoints_shim.Map.get totals1 k = ok (some v) := by
    intro k hk; obtain ⟨v, hv, _⟩ := (hmap k).2 hk; exact ⟨v, hv⟩
  obtain ⟨suf, hsuf, hmapFst, hvals⟩ := loop1_spec_aux env totals1 order1 [] res hall h
  simp only [List.nil_append] at hsuf
  have hresNe : res ≠ [] := by
    intro hnil
    rw [hnil, List.nil_eq] at hsuf
    rw [hsuf] at hmapFst
    simp only [List.map_nil] at hmapFst
    cases payments with
    | nil => exact hpayNe rfl
    | cons hd tl =>
      have hk := (hmem hd.1).mpr ⟨hd, by simp, rfl⟩
      rw [← hmapFst] at hk; simp at hk
  have hper_asset : ∀ k total, (k, total) ∈ res → total.val = keySum k payments := by
    intro k total hmem_res
    rw [hsuf] at hmem_res
    have hk_ord : k ∈ order1 := hmapFst ▸ List.mem_map.mpr ⟨(k, total), hmem_res, rfl⟩
    obtain ⟨v, hv, hvsum, _⟩ := (hmap k).2 hk_ord
    have hv' := hvals k total hmem_res
    rw [hv] at hv'; simp only [ok.injEq, Option.some.injEq] at hv'
    subst hv'; exact hvsum
  have hpos_out : ∀ r ∈ res, 0 < r.2.val ∧ r.2.val ≤ core.num.I128.MAX.val := by
    rintro ⟨k, total⟩ hmem_res
    rw [hsuf] at hmem_res
    have hk_ord : k ∈ order1 := hmapFst ▸ List.mem_map.mpr ⟨(k, total), hmem_res, rfl⟩
    obtain ⟨v, hv, _, hvpos⟩ := (hmap k).2 hk_ord
    have hv' := hvals k total hmem_res
    rw [hv] at hv'; simp only [ok.injEq, Option.some.injEq] at hv'
    subst hv'
    have hbd := i128_bounds v
    have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
    dsimp; exact ⟨hvpos, by omega⟩
  have hzero_out : ∀ k, k ∉ res.map Prod.fst → keySum k payments = 0 := by
    intro k hnotin
    rw [hsuf, hmapFst] at hnotin
    apply keySum_zero_of_not_mem
    intro p hp heq
    exact hnotin ((hmem k).mpr ⟨p, hp, heq⟩)
  have hcov : ∀ p ∈ payments, p.1 ∈ order1 := fun p hp => (hmem p.1).mpr ⟨p, hp, rfl⟩
  have htotal_sum : (res.map (fun p => p.2.val)).sum = (payments.map (fun p => p.2.val)).sum := by
    rw [hsuf]
    exact sum_map_eq_sum_keys order1 hnodup suf hmapFst payments
      (fun k v hm => hper_asset k v (hsuf ▸ hm)) hcov
  exact ⟨hpayNe, hresNe, hpos_in, hpos_out, by rw [hsuf, hmapFst]; exact hnodup,
    by rw [hsuf, hmapFst]; exact hdedup, hper_asset, hzero_out, htotal_sum⟩

/-- Non-vacuity witness for `aggregate_positive_payments`: aggregates duplicate
keys `(k1, 100), (k2, 200), (k1, 50)` into `[(k1, 150), (k2, 200)]` preserving
first-seen order and per-asset sums. -/
theorem aggregate_positive_payments_nonvacuous :
    let k1 : common.types.pool.HubAssetKey := { hub_id := 1#u32, asset := 10 }
    let k2 : common.types.pool.HubAssetKey := { hub_id := 1#u32, asset := 20 }
    ctrl_strat_aeneas.payments.aggregate_positive_payments ()
      [(k1, 100#i128), (k2, 200#i128), (k1, 50#i128)] =
      ok [(k1, 150#i128), (k2, 200#i128)] := by
  dsimp
  have hne : ({ hub_id := 1#u32, asset := 20 } : common.types.pool.HubAssetKey) ≠
      { hub_id := 1#u32, asset := 10 } := by intro heq; cases heq
  have hne' : ({ hub_id := 1#u32, asset := 10 } : common.types.pool.HubAssetKey) ≠
      { hub_id := 1#u32, asset := 20 } := hne.symm
  have hp100 := (require_positive_amount_iff () 100#i128).mpr (by decide)
  have hp200 := (require_positive_amount_iff () 200#i128).mpr (by decide)
  have hp50 := (require_positive_amount_iff () 50#i128).mpr (by decide)
  have ha100 := i128_checked_add_some 0#i128 100#i128 100#i128 (by decide)
  have ha200 := i128_checked_add_some 0#i128 200#i128 200#i128 (by decide)
  have ha150 := i128_checked_add_some 100#i128 50#i128 150#i128 (by decide)
  have hagg1 : ctrl_strat_aeneas.payments.aggregate_payment_amount () none 100#i128 = ok 100#i128 := by
    unfold ctrl_strat_aeneas.payments.aggregate_payment_amount
    simp [hp100, lift, core.option.Option.unwrap_or, ha100, core.option.Option.unwrap_or_else]
  have hagg2 : ctrl_strat_aeneas.payments.aggregate_payment_amount () none 200#i128 = ok 200#i128 := by
    unfold ctrl_strat_aeneas.payments.aggregate_payment_amount
    simp [hp200, lift, core.option.Option.unwrap_or, ha200, core.option.Option.unwrap_or_else]
  have hagg3 : ctrl_strat_aeneas.payments.aggregate_payment_amount () (some 100#i128) 50#i128 = ok 150#i128 := by
    unfold ctrl_strat_aeneas.payments.aggregate_payment_amount
    simp [hp50, lift, core.option.Option.unwrap_or, ha150, core.option.Option.unwrap_or_else]
  let emp : aeneas_entrypoints_shim.Map common.types.pool.HubAssetKey Std.I128 := []
  have hg0 : aeneas_entrypoints_shim.Map.get emp
      { hub_id := 1#u32, asset := 10 } = ok none := by
    simp [aeneas_entrypoints_shim.Map.get, emp]
  have hg1 : aeneas_entrypoints_shim.Map.get
      (mapSetAux ({ hub_id := 1#u32, asset := 10 } : common.types.pool.HubAssetKey) 100#i128 emp)
      { hub_id := 1#u32, asset := 20 } = ok none := by
    rw [map_get_set_other _ _ _ _ hne]; simp [aeneas_entrypoints_shim.Map.get, emp]
  have hg2 : aeneas_entrypoints_shim.Map.get
      (mapSetAux ({ hub_id := 1#u32, asset := 20 } : common.types.pool.HubAssetKey) 200#i128
        (mapSetAux ({ hub_id := 1#u32, asset := 10 } : common.types.pool.HubAssetKey) 100#i128 emp))
      { hub_id := 1#u32, asset := 10 } = ok (some 100#i128) := by
    rw [map_get_set_other _ _ _ _ hne', map_get_set_same]
  have hf1 : aeneas_entrypoints_shim.Map.get
      (mapSetAux ({ hub_id := 1#u32, asset := 10 } : common.types.pool.HubAssetKey) 150#i128
        (mapSetAux ({ hub_id := 1#u32, asset := 20 } : common.types.pool.HubAssetKey) 200#i128
          (mapSetAux ({ hub_id := 1#u32, asset := 10 } : common.types.pool.HubAssetKey) 100#i128 emp)))
      { hub_id := 1#u32, asset := 10 } = ok (some 150#i128) := map_get_set_same _ _ _
  have hf2 : aeneas_entrypoints_shim.Map.get
      (mapSetAux ({ hub_id := 1#u32, asset := 10 } : common.types.pool.HubAssetKey) 150#i128
        (mapSetAux ({ hub_id := 1#u32, asset := 20 } : common.types.pool.HubAssetKey) 200#i128
          (mapSetAux ({ hub_id := 1#u32, asset := 10 } : common.types.pool.HubAssetKey) 100#i128 emp)))
      { hub_id := 1#u32, asset := 20 } = ok (some 200#i128) := by
    rw [map_get_set_other _ _ _ _ hne, map_get_set_same]
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments
  simp only [
    (require_non_empty_payments_iff () _).mpr (List.cons_ne_nil _ _),
    aeneas_entrypoints_shim.Vec.new, aeneas_entrypoints_shim.Map.new,
    Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
    aeneas_entrypoints_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
    bind_ok]
  rw [loop0_cons, hg0, bind_ok, hagg1, bind_ok]
  simp only [Option.isNone_none, ↓reduceIte, aeneas_entrypoints_shim.Vec.push_back,
    aeneas_entrypoints_shim.Map.set, List.nil_append, bind_ok]
  rw [loop0_cons, hg1, bind_ok, hagg2, bind_ok]
  simp only [Option.isNone_none, ↓reduceIte, aeneas_entrypoints_shim.Vec.push_back,
    aeneas_entrypoints_shim.Map.set, List.cons_append, List.nil_append, bind_ok]
  rw [loop0_cons, hg2, bind_ok, hagg3, bind_ok]
  simp only [Option.isNone_some, Bool.false_eq_true, ↓reduceIte,
    aeneas_entrypoints_shim.Map.set, bind_ok, loop0_nil, bind_ok]
  change ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1
    [{ hub_id := 1#u32, asset := 10 }, { hub_id := 1#u32, asset := 20 }] () _ [] = _
  rw [loop1_cons, hf1, bind_ok]
  simp only [common.validation.expect_invariant, core.option.Option.unwrap_or_else,
    aeneas_entrypoints_shim.Vec.push_back, List.nil_append, bind_ok]
  rw [loop1_cons, hf2, bind_ok]
  simp only [common.validation.expect_invariant, core.option.Option.unwrap_or_else,
    aeneas_entrypoints_shim.Vec.push_back, List.cons_append, List.nil_append, bind_ok, loop1_nil]

/-! ## 3. Delta-Only Controller Balance Refund (`payments.rs`) -/

/-- Pure post-refund controller balance model: refunds `max 0 (bal - before)`,
leaving `before` untouched whenever `bal ≥ before` and performing no transfer
whenever `bal ≤ before`. -/
def postRefundControllerBalance (bal before : Int) : Int :=
  bal - max 0 (bal - before)

theorem postRefundControllerBalance_ge_before {bal before : Int} (h : before ≤ bal) :
    postRefundControllerBalance bal before = before ∧
    before ≤ postRefundControllerBalance bal before := by
  unfold postRefundControllerBalance
  have hmax : max 0 (bal - before) = bal - before := max_eq_right (by omega)
  rw [hmax]
  omega

theorem postRefundControllerBalance_no_transfer_of_le {bal before : Int} (h : bal ≤ before) :
    max 0 (bal - before) = 0 ∧ postRefundControllerBalance bal before = bal := by
  unfold postRefundControllerBalance
  have hmax : max 0 (bal - before) = 0 := max_eq_left (by omega)
  rw [hmax]
  omega

/-- Exact specification of `refund_controller_balance_delta`:
1. Reads `ctrl ← Env.current_contract_address` and `bal ← token.balance(ctrl)`.
2. Computes `excess = bal - balance_before` (via checked subtraction).
3. If `bal ≤ balance_before`, skips the token transfer completely (`excess ≤ 0`).
4. If `balance_before < bal`, transfers `excess = max 0 (bal - balance_before)`
   leaving `bal - excess = balance_before` (pre-existing balance untouched). -/
theorem refund_controller_balance_delta_spec
    (env : aeneas_entrypoints_shim.Env)
    (asset : aeneas_entrypoints_shim.Address)
    (balance_before : Std.I128)
    (refund_to : aeneas_entrypoints_shim.Address)
    (h : ctrl_strat_aeneas.payments.refund_controller_balance_delta
      env asset balance_before refund_to = ok ()) :
    ∃ ctrl bal excess,
      hostCurrentContractAddress = ok ctrl ∧
      hostTokenBalance asset ctrl = ok bal ∧
      excess.val = bal.val - balance_before.val ∧
      (bal.val ≤ balance_before.val → excess.val ≤ 0) ∧
      (balance_before.val < bal.val →
        excess.val = max 0 (bal.val - balance_before.val) ∧
        bal.val - excess.val = balance_before.val ∧
        aeneas_entrypoints_shim.token.Client.transfer asset ctrl refund_to excess = ok ()) := by
  unfold ctrl_strat_aeneas.payments.refund_controller_balance_delta at h
  simp only [aeneas_entrypoints_shim.Env.current_contract_address] at h
  obtain ⟨ctrl, hctrl, h⟩ := bind_eq_ok h
  obtain ⟨excess, hdelta, hbranch⟩ := bind_eq_ok h
  obtain ⟨bal, hbal, hexVal⟩ := balance_delta_since_eq_ok env asset ctrl balance_before excess hdelta
  refine ⟨ctrl, bal, excess, hctrl, hbal, hexVal, fun hle => by omega, fun hlt => ?_⟩
  have hgt : excess > 0#i128 := by
    change 0#i128 < excess; rw [IScalar.lt_equiv]; simp; omega
  simp only [hgt, ↓reduceIte, aeneas_entrypoints_shim.token.Client.new, bind_ok] at hbranch
  exact ⟨by omega, by omega, hbranch⟩

/-- When controller balance did not grow (`bal ≤ balance_before` and `bal - before`
fits in `i128`), `refund_controller_balance_delta` skips the transfer and
returns `ok ()` regardless of `Client.transfer`. -/
theorem refund_controller_balance_delta_skips_nonpositive
    (env : aeneas_entrypoints_shim.Env)
    (asset : aeneas_entrypoints_shim.Address)
    (balance_before bal : Std.I128)
    (refund_to ctrl : aeneas_entrypoints_shim.Address)
    (hctrl : hostCurrentContractAddress = ok ctrl)
    (hbal : hostTokenBalance asset ctrl = ok bal)
    (hle : bal.val ≤ balance_before.val)
    (hfit : core.num.I128.MIN.val ≤ bal.val - balance_before.val) :
    ctrl_strat_aeneas.payments.refund_controller_balance_delta
      env asset balance_before refund_to = ok () := by
  have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
  have hmin : core.num.I128.MIN.val = -2^127 := by decide
  have hmaxI := I128.max_eq
  have hminI := I128.min_eq
  have hb1 := i128_bounds bal
  have hb2 := i128_bounds balance_before
  obtain ⟨diff, hdiffEq, hdiffVal⟩ : ∃ diff : Std.I128,
      I128.checked_sub bal balance_before = some diff ∧ diff.val = bal.val - balance_before.val := by
    have hspec := I128.checked_sub_bv_spec bal balance_before
    rw [show I128.checked_sub bal balance_before =
      core.num.checked_sub_IScalar bal balance_before from rfl]
    cases hc : core.num.checked_sub_IScalar bal balance_before with
    | none =>
      rw [hc] at hspec
      exfalso; apply hspec
      constructor <;> omega
    | some d =>
      rw [hc] at hspec
      exact ⟨d, rfl, hspec.2.2.1⟩
  have hnot : ¬ (0 < diff.val) := by omega
  unfold ctrl_strat_aeneas.payments.refund_controller_balance_delta
    ctrl_strat_aeneas.payments.balance_delta_since
  simp [aeneas_entrypoints_shim.Env.current_contract_address, hctrl,
    aeneas_entrypoints_shim.token.Client.new, aeneas_entrypoints_shim.token.Client.balance,
    hbal, lift, hdiffEq, core.option.Option.unwrap_or_else, hnot]

/-- Underflow in `balance_delta_since` inside `refund_controller_balance_delta`
fails closed (`fail .panic`). -/
theorem refund_controller_balance_delta_rejects_underflow
    (env : aeneas_entrypoints_shim.Env)
    (asset : aeneas_entrypoints_shim.Address)
    (balance_before bal : Std.I128)
    (refund_to ctrl : aeneas_entrypoints_shim.Address)
    (hctrl : hostCurrentContractAddress = ok ctrl)
    (hbal : hostTokenBalance asset ctrl = ok bal)
    (hunder : bal.val - balance_before.val < core.num.I128.MIN.val) :
    ctrl_strat_aeneas.payments.refund_controller_balance_delta
      env asset balance_before refund_to = fail .panic := by
  have hmin : core.num.I128.MIN.val = -2^127 := by decide
  have hnone : I128.checked_sub bal balance_before = none := by
    have hspec := I128.checked_sub_bv_spec bal balance_before
    rw [show I128.checked_sub bal balance_before =
      core.num.checked_sub_IScalar bal balance_before from rfl]
    cases hc : core.num.checked_sub_IScalar bal balance_before with
    | none => rfl
    | some d =>
      rw [hc] at hspec
      have hbd := i128_bounds d
      omega
  unfold ctrl_strat_aeneas.payments.refund_controller_balance_delta
    ctrl_strat_aeneas.payments.balance_delta_since
  simp [aeneas_entrypoints_shim.Env.current_contract_address, hctrl,
    aeneas_entrypoints_shim.token.Client.new, aeneas_entrypoints_shim.token.Client.balance,
    hbal, lift, hnone, core.option.Option.unwrap_or_else,
    ctrl_strat_aeneas.payments.balance_delta_since.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-! ## 4. Strategy Legs (`strategies/legs.rs`) & `strategy_finalize` (`strategies/mod.rs`) -/

/-- `common::token::transfer_amount_measured` rejects non-positive transfer
amounts (`amount ≤ 0`, including `i128::MIN`) with `fail .assertionFailure`. -/
theorem transfer_amount_measured_rejects_nonpos
    (env : aeneas_entrypoints_shim.Env)
    (asset fromAddr toAddr : aeneas_entrypoints_shim.Address)
    (amount : Std.I128) (err : common.errors.GenericError)
    (hle : amount.val ≤ 0) :
    common.token.transfer_amount_measured env asset fromAddr toAddr amount err =
      fail .assertionFailure := by
  unfold common.token.transfer_amount_measured
  have hnot : ¬ (amount > 0#i128) := by
    change ¬ (0#i128 < amount); rw [IScalar.lt_equiv]; simp; omega
  simp [massert, hnot]

theorem transfer_amount_measured_pos_of_ok
    (env : aeneas_entrypoints_shim.Env)
    (asset fromAddr toAddr : aeneas_entrypoints_shim.Address)
    (amount received : Std.I128) (err : common.errors.GenericError)
    (h : common.token.transfer_amount_measured env asset fromAddr toAddr amount err = ok received) :
    0 < amount.val := by
  unfold common.token.transfer_amount_measured at h
  obtain ⟨_, hpos, _⟩ := bind_eq_ok h
  have hpos' := massert_eq_ok hpos
  change 0#i128 < amount at hpos'
  rw [IScalar.lt_equiv] at hpos'
  simpa using hpos'

/-- **`repay_debt_from_controller` rejects non-positive `debt_available`**:
Whenever `cached_pool_address` and `current_contract_address` succeed, passing
`req.debt_available ≤ 0` (including `0`, negative values, and `i128::MIN`) fails
closed with `fail .assertionFailure`. -/
theorem repay_debt_from_controller_rejects_nonpos
    (env : aeneas_entrypoints_shim.Env)
    (account : common.types.controller.Account)
    (cache c1 : ctrl_strat_aeneas.context.Context)
    (caller poolAddr ctrl : aeneas_entrypoints_shim.Address)
    (req : ctrl_strat_aeneas.strategies.legs.StrategyRepay)
    (hpool : ctrl_strat_aeneas.context.Context.cached_pool_address cache = ok (poolAddr, c1))
    (hctrl : hostCurrentContractAddress = ok ctrl)
    (hle : req.debt_available.val ≤ 0) :
    ctrl_strat_aeneas.strategies.legs.repay_debt_from_controller
      env account cache caller req = fail .assertionFailure := by
  unfold ctrl_strat_aeneas.strategies.legs.repay_debt_from_controller
  simp [hpool, aeneas_entrypoints_shim.token.Client.new,
    aeneas_entrypoints_shim.Env.current_contract_address, hctrl,
    transfer_amount_measured_rejects_nonpos _ _ _ _ _ _ hle]

/-- **`repay_debt_from_controller` specification**:
On success (`ok (account1, cache2)`), `0 < req.debt_available.val`, prefunded
repayment succeeded against controller custody, AND
`refund_controller_balance_delta` ran against `controller_balance_before_repay`
and succeeded (preserving pre-existing controller balance). -/
theorem repay_debt_from_controller_spec
    (env : aeneas_entrypoints_shim.Env)
    (account account1 : common.types.controller.Account)
    (cache cache2 : ctrl_strat_aeneas.context.Context)
    (caller : aeneas_entrypoints_shim.Address)
    (req : ctrl_strat_aeneas.strategies.legs.StrategyRepay)
    (h : ctrl_strat_aeneas.strategies.legs.repay_debt_from_controller
      env account cache caller req = ok (account1, cache2)) :
    0 < req.debt_available.val ∧
    ∃ poolAddr ctrl c1 received balBefore posMut,
      ctrl_strat_aeneas.context.Context.cached_pool_address cache = ok (poolAddr, c1) ∧
      hostCurrentContractAddress = ok ctrl ∧
      common.token.transfer_amount_measured env req.debt.asset ctrl poolAddr
        req.debt_available common.errors.GenericError.InternalError = ok received ∧
      hostTokenBalance req.debt.asset ctrl = ok balBefore ∧
      ctrl_strat_aeneas.positions.repay_prefunded_position env account ctrl req.action
        { hub_asset := req.debt, position := req.debt_pos, amount := received } c1 =
        ok (posMut, account1, cache2) ∧
      ctrl_strat_aeneas.payments.refund_controller_balance_delta
        env req.debt.asset balBefore caller = ok () := by
  unfold ctrl_strat_aeneas.strategies.legs.repay_debt_from_controller at h
  obtain ⟨⟨poolAddr, c1⟩, hpool, h⟩ := bind_eq_ok h
  simp only [aeneas_entrypoints_shim.token.Client.new,
    aeneas_entrypoints_shim.Env.current_contract_address, bind_ok] at h
  obtain ⟨ctrl, hctrl, h⟩ := bind_eq_ok h
  obtain ⟨received, hmeas, h⟩ := bind_eq_ok h
  simp only [aeneas_entrypoints_shim.token.Client.balance] at h
  obtain ⟨balBefore, hbal, h⟩ := bind_eq_ok h
  obtain ⟨⟨posMut, acc1', c2'⟩, hrep, h⟩ := bind_eq_ok h
  obtain ⟨_, href, hret⟩ := bind_eq_ok h
  simp only [ok.injEq, Prod.mk.injEq] at hret
  obtain ⟨rfl, _⟩ := hret
  cases cache2; cases c2'
  exact ⟨transfer_amount_measured_pos_of_ok env _ _ _ _ _ _ hmeas,
    poolAddr, ctrl, c1, received, balBefore, posMut, hpool, hctrl, hmeas, hbal, hrep, href⟩

/-- `execute_withdraw_all_loop` on an empty iterator returns `(account, cache)` unchanged. -/
theorem execute_withdraw_all_loop_nil
    (env : aeneas_entrypoints_shim.Env)
    (account : common.types.controller.Account)
    (destination : aeneas_entrypoints_shim.Address)
    (cache : ctrl_strat_aeneas.context.Context) :
    ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop
      [] env account destination cache = ok (account, cache) := by
  unfold ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop
  rw [loop]
  simp [ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop.body,
    aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

/-- `execute_withdraw_all_loop` step lemma: for each `hub_asset`, if present in
`account.supply_positions`, executes withdrawal with `WITHDRAW_ALL_SENTINEL` and
`PositionAction.CloseWd` before continuing. -/
theorem execute_withdraw_all_loop_cons
    (env : aeneas_entrypoints_shim.Env)
    (k : common.types.pool.HubAssetKey)
    (rest : List common.types.pool.HubAssetKey)
    (account : common.types.controller.Account)
    (destination : aeneas_entrypoints_shim.Address)
    (cache : ctrl_strat_aeneas.context.Context) :
    ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop
      (k :: rest) env account destination cache =
      (do
        let o1 ← aeneas_entrypoints_shim.Map.get account.supply_positions k
        match o1 with
        | none =>
          ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop
            rest env account destination cache
        | some pos =>
          let pos1 ←
            core.convert.IntoFrom.into
              common.types.pool.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw
              pos
          let (_, account1, cache1) ←
            ctrl_strat_aeneas.positions.execute_withdrawal env account destination
              ctrl_strat_aeneas.events.PositionAction.CloseWd
              {
                hub_asset := k,
                amount := ctrl_strat_aeneas.constants.WITHDRAW_ALL_SENTINEL,
                position := pos1
              } cache
          ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop
            rest env account1 destination cache1) := by
  conv =>
    lhs
    unfold ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop
    rw [loop]
  simp [ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop.body,
    aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    hub_asset_key_clone_ok]
  congr 1; funext o1
  cases o1 with
  | none =>
    simp [ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop,
      ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop.body,
      aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      hub_asset_key_clone_ok]
  | some pos =>
    simp only [Std.bind_assoc]
    congr 1; funext pos1
    congr 1; funext res
    rcases res with ⟨_, acc1, c1⟩
    simp [ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop,
      ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop.body,
      aeneas_entrypoints_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      hub_asset_key_clone_ok]

section
open Classical

/-- **Zero-debt gate guarding `execute_withdraw_all` (fail-closed rejection)**:
In `process_repay_debt_with_collateral`, if `params.close_position = true` and the
post-repay account `account1` returned by the settlement branch still holds
non-empty debt (`account1.borrow_positions ≠ []`), the call fails with
`fail .assertionFailure` BEFORE `execute_withdraw_all` is invoked. -/
theorem process_repay_debt_with_collateral_rejects_close_with_debt
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (params : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.RepayWithCollateralParams)
    (account account1 : common.types.controller.Account)
    (cache1 cache2 : ctrl_strat_aeneas.context.Context)
    (hauth : ctrl_strat_aeneas.risk.validation.require_authorized_caller env caller = ok ())
    (hpos : 0 < params.collateral_amount.val)
    (hhub1 : ctrl_strat_aeneas.config.require_hub_active env params.collateral.hub_id = ok ())
    (hhub2 : ctrl_strat_aeneas.config.require_hub_active env params.debt.hub_id = ok ())
    (hacc : ctrl_strat_aeneas.storage.get_account env params.account_id = ok account)
    (hdel : ctrl_strat_aeneas.account.require_owner_or_delegate env params.account_id caller account.owner = ok ())
    (hpref : ctrl_strat_aeneas.strategies.prefetch_strategy_prices () account
      [params.collateral.asset, params.debt.asset] = ok cache1)
    (hbranch : (if params.collateral = params.debt then do
        let b1 ← aeneas_entrypoints_shim.Bytes.is_empty params.swap
        massert b1
        let (_, account2, cache3) ←
          ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
            env account cache1 params.collateral params.collateral_amount
            ctrl_strat_aeneas.events.PositionAction.RpColNet
        ok (account2, cache3)
      else
        ctrl_strat_aeneas.strategies.repay_debt_with_collateral.repay_via_collateral_swap
          env caller account cache1 params.collateral params.collateral_amount
          params.debt params.swap) = ok (account1, cache2))
    (hcl : params.close_position = true)
    (hdebt : account1.borrow_positions ≠ []) :
    ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
      env caller params = fail .assertionFailure := by
  have hp := (require_positive_amount_iff env params.collateral_amount).mpr hpos
  obtain ⟨b, hb⟩ : ∃ b, common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq
      params.collateral params.debt = ok b := by
    unfold common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq
      aeneas_entrypoints_shim.Address.Insts.CoreCmpPartialEqAddress.eq
    split <;> exact ⟨_, rfl⟩
  have hbeq : b = true ↔ params.collateral = params.debt :=
    hub_asset_key_eq_true_iff _ _ b hb
  have hbranch' : (if b then do
        let b1 ← aeneas_entrypoints_shim.Bytes.is_empty params.swap
        massert b1
        let (_, account2, cache3) ←
          ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
            env account cache1 params.collateral params.collateral_amount
            ctrl_strat_aeneas.events.PositionAction.RpColNet
        ok (account2, cache3)
      else
        ctrl_strat_aeneas.strategies.repay_debt_with_collateral.repay_via_collateral_swap
          env caller account cache1 params.collateral params.collateral_amount
          params.debt params.swap) = ok (account1, cache2) := by
    cases b with
    | true =>
      split_ifs at hbranch with hif
      · exact hbranch
      · exact absurd (hbeq.mp rfl) hif
    | false =>
      split_ifs at hbranch with hif
      · have := hbeq.mpr hif; cases this
      · exact hbranch
  have hneEmpty : aeneas_entrypoints_shim.Map.is_empty account1.borrow_positions = ok false := by
    simp only [aeneas_entrypoints_shim.Map.is_empty]
    cases hbpos : account1.borrow_positions with
    | nil => exact absurd hbpos hdebt
    | cons _ _ => rfl
  unfold ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
  simp only [hauth, hp, hhub1, hhub2, hacc, hdel, ctrl_strat_aeneas.context.Context.new,
    aeneas_entrypoints_shim.Vec.new, aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
    aeneas_entrypoints_shim.Vec.push_back, List.nil_append, List.cons_append, bind_ok]
  rw [hpref, bind_ok, hb, bind_ok, hbranch', bind_ok, hcl]
  simp [hneEmpty, massert]

end

/-- **Zero-debt gate guarding `execute_withdraw_all` (success path)**:
Whenever `process_repay_debt_with_collateral` succeeds with `close_position = true`,
the post-repay account `account1` has `account1.borrow_positions = []` (zero debt),
`execute_withdraw_all` executed on `account1`, and `strategy_finalize` succeeded
on the withdrawn account. -/
theorem process_repay_debt_with_collateral_close_requires_zero_debt
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (params : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.RepayWithCollateralParams)
    (hcl : params.close_position = true)
    (hok : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
      env caller params = ok ()) :
    ∃ account account1 : common.types.controller.Account,
      ∃ cache2 account2 cache3 accountFinal,
      ∃ cacheFinal : ctrl_strat_aeneas.context.Context,
      ctrl_strat_aeneas.storage.get_account env params.account_id = ok account ∧
      account1.borrow_positions = [] ∧
      ctrl_strat_aeneas.strategies.legs.execute_withdraw_all
        env account1 caller cache2 params.collateral = ok (account2, cache3) ∧
      ctrl_strat_aeneas.strategies.strategy_finalize
        env params.account_id account2 cache3 = ok (accountFinal, cacheFinal) := by
  unfold ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral at hok
  obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  obtain ⟨account, hacc, hok⟩ := bind_eq_ok hok
  iterate 7 obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  obtain ⟨cache1, _, hok⟩ := bind_eq_ok hok
  obtain ⟨b, _, hok⟩ := bind_eq_ok hok
  obtain ⟨⟨acc1, c2⟩, _, hok⟩ := bind_eq_ok hok
  rw [hcl] at hok
  simp only [↓reduceIte] at hok
  obtain ⟨⟨acc2, c3⟩, hcls, hok⟩ := bind_eq_ok hok
  simp only [aeneas_entrypoints_shim.Map.is_empty, bind_ok] at hcls
  obtain ⟨_, hempty, hwd⟩ := bind_eq_ok hcls
  have hempty' := massert_eq_ok hempty
  have hbp : acc1.borrow_positions = [] := by
    cases hb : acc1.borrow_positions
    · rfl
    · rw [hb] at hempty'; simp at hempty'
  obtain ⟨⟨accFin, cFin⟩, hfin, _⟩ := bind_eq_ok hok
  exact ⟨account, acc1, c2, acc2, c3, accFin, cFin, hacc, hbp, hwd, hfin⟩

/-- **`net_settle_collateral_against_debt` specification**:
On success (`ok (settled, account2, cache4)`):
1. `enforce_spoke_asset_flags` ran with `FreezePolicy.AllowOnExit`,
2. Both a supply position and a debt position existed for `hub_asset` in `account`,
3. `pool_net_settle_call` ran on `supply_position.scaled_amount` and `debt_position.scaled_amount`,
4. Both `merge_withdraw_leg` (`WithdrawKind.Normal`) and `merge_debt_leg` (`LegDirection.Exit`)
   received the exact `settled = result.settled_amount` and `result.market_index`. -/
theorem net_settle_collateral_against_debt_spec
    (env : aeneas_entrypoints_shim.Env)
    (account account2 : common.types.controller.Account)
    (cache cache4 : ctrl_strat_aeneas.context.Context)
    (hub_asset : common.types.pool.HubAssetKey)
    (amount settled : Std.I128)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (h : ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
      env account cache hub_asset amount action = ok (settled, account2, cache4)) :
    ∃ cache1 cache2 cache3 poolAddr supply_pos debt_pos res account1,
      ctrl_strat_aeneas.positions.enforce_spoke_asset_flags env cache
        account.spoke_id hub_asset ctrl_strat_aeneas.positions.FreezePolicy.AllowOnExit = ok cache1 ∧
      ctrl_strat_aeneas.positions.get_supply_position_or_panic env account hub_asset = ok supply_pos ∧
      ctrl_strat_aeneas.positions.get_debt_position_or_panic env account hub_asset = ok debt_pos ∧
      ctrl_strat_aeneas.context.Context.cached_pool_address cache1 = ok (poolAddr, cache2) ∧
      ctrl_strat_aeneas.external.pool.pool_net_settle_call env poolAddr
        {
          hub_asset := hub_asset,
          amount := amount,
          supply_position := { scaled_amount := supply_pos.scaled_amount },
          debt_position := { scaled_amount := debt_pos.scaled_amount }
        } = ok res ∧
      settled = res.settled_amount ∧
      ctrl_strat_aeneas.positions.merge_withdraw_leg env account action hub_asset
        ctrl_strat_aeneas.positions.WithdrawKind.Normal
        { new_scaled := res.supply_position.scaled_amount,
          market_index := res.market_index,
          amount := res.settled_amount } cache2 = ok (account1, cache3) ∧
      ctrl_strat_aeneas.positions.merge_debt_leg env account1 action hub_asset
        ctrl_strat_aeneas.positions.LegDirection.Exit
        { new_scaled := res.debt_position.scaled_amount,
          market_index := res.market_index,
          amount := res.settled_amount } cache3 = ok (account2, cache4) := by
  unfold ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt at h
  obtain ⟨c1, hc1, h⟩ := bind_eq_ok h
  obtain ⟨sup, hsup, h⟩ := bind_eq_ok h
  obtain ⟨deb, hdeb, h⟩ := bind_eq_ok h
  obtain ⟨⟨paddr, c2⟩, hpool, h⟩ := bind_eq_ok h
  simp only [hub_asset_key_clone_ok, common.math.fp.Ray.raw, bind_ok] at h
  obtain ⟨res, hres, h⟩ := bind_eq_ok h
  have hrf1 : common.math.fp.Ray.from (core.convert.IntoFrom (core.convert.FromSame Std.I128))
      res.supply_position.scaled_amount = ok res.supply_position.scaled_amount := by
    simp [common.math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from]
  have hmir : common.types.pool.MarketIndexRaw.Insts.CoreCloneClone.clone res.market_index =
      ok res.market_index := by
    cases res.market_index
    simp [common.types.pool.MarketIndexRaw.Insts.CoreCloneClone.clone,
      core.clone.impls.CloneI128.clone, lift]
  have hrf2 : common.math.fp.Ray.from (core.convert.IntoFrom (core.convert.FromSame Std.I128))
      res.debt_position.scaled_amount = ok res.debt_position.scaled_amount := by
    simp [common.math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from]
  simp only [hrf1, hmir, bind_ok] at h
  obtain ⟨⟨acc1, c3⟩, hm1, h⟩ := bind_eq_ok h
  simp only [hrf2, bind_ok] at h
  obtain ⟨⟨acc2, c4⟩, hm2, hret⟩ := bind_eq_ok h
  simp at hret
  obtain ⟨hs1, hs2⟩ := hret
  subst hs1; subst hs2
  have hc : c4 = cache4 := Subsingleton.elim _ _
  subst hc
  exact ⟨c1, c2, c3, paddr, sup, deb, res, acc1, hc1, hsup, hdeb, hpool, hres, rfl, hm1, hm2⟩

/-- `net_settle_collateral_against_debt` fails closed (`fail .panic`) if the
supply position for `hub_asset` is missing. -/
theorem net_settle_rejects_missing_supply
    (env : aeneas_entrypoints_shim.Env)
    (account : common.types.controller.Account)
    (cache c1 : ctrl_strat_aeneas.context.Context)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (hflags : ctrl_strat_aeneas.positions.enforce_spoke_asset_flags env cache
      account.spoke_id hub_asset ctrl_strat_aeneas.positions.FreezePolicy.AllowOnExit = ok c1)
    (hnone : aeneas_entrypoints_shim.Map.get account.supply_positions hub_asset = ok none) :
    ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
      env account cache hub_asset amount action = fail .panic := by
  unfold ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
    ctrl_strat_aeneas.positions.get_supply_position_or_panic
  simp [hflags, hub_asset_key_clone_ok, hnone, core.option.Option.unwrap_or_else,
    ctrl_strat_aeneas.positions.get_supply_position_or_panic.closure.Insts.CoreOpsFunctionFnOnceTupleAccountPositionRaw.call_once]

/-- `net_settle_collateral_against_debt` fails closed (`fail .panic`) if the
debt position for `hub_asset` is missing. -/
theorem net_settle_rejects_missing_debt
    (env : aeneas_entrypoints_shim.Env)
    (account : common.types.controller.Account)
    (cache c1 : ctrl_strat_aeneas.context.Context)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (sup : common.types.pool.AccountPosition)
    (hflags : ctrl_strat_aeneas.positions.enforce_spoke_asset_flags env cache
      account.spoke_id hub_asset ctrl_strat_aeneas.positions.FreezePolicy.AllowOnExit = ok c1)
    (hsup : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account hub_asset = ok sup)
    (hnone : aeneas_entrypoints_shim.Map.get account.borrow_positions hub_asset = ok none) :
    ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
      env account cache hub_asset amount action = fail .panic := by
  unfold ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
    ctrl_strat_aeneas.positions.get_debt_position_or_panic
  simp [hflags, hsup, hub_asset_key_clone_ok, hnone, core.option.Option.unwrap_or_else,
    ctrl_strat_aeneas.positions.get_debt_position_or_panic.closure.Insts.CoreOpsFunctionFnOnceTupleDebtPositionRaw.call_once]

/-- **`withdraw_and_swap_from_supply` specification & negative/zero rejection**:
On success (`ok (out, account1, cache1)`):
- `from` must exist in `account.supply_positions`,
- `withdraw_collateral_to_controller` yields `actual_withdrawn`,
- If `from.asset = token_out`, `swap = []` and `out = actual_withdrawn`,
- If `from.asset ≠ token_out`, `0 < actual_withdrawn.val`, `swap ≠ []`, and
  `swap_tokens` returned `out`.
Furthermore, whenever `from.asset ≠ token_out` and `actual_withdrawn ≤ 0`,
`withdraw_and_swap_from_supply` fails closed (`fail .assertionFailure`). -/
theorem withdraw_and_swap_from_supply_spec
    (env : aeneas_entrypoints_shim.Env)
    (account account1 : common.types.controller.Account)
    (cache cache1 : ctrl_strat_aeneas.context.Context)
    (caller : aeneas_entrypoints_shim.Address)
    («from» : common.types.pool.HubAssetKey)
    (amount out : Std.I128)
    (token_out : aeneas_entrypoints_shim.Address)
    (swap : aeneas_entrypoints_shim.Bytes)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (h : ctrl_strat_aeneas.strategies.legs.withdraw_and_swap_from_supply
      env account cache caller «from» amount token_out swap action =
      ok (out, account1, cache1)) :
    ∃ supply_pos actual_withdrawn,
      ctrl_strat_aeneas.positions.get_supply_position_or_panic env account «from» = ok supply_pos ∧
      ctrl_strat_aeneas.strategies.legs.withdraw_collateral_to_controller env account cache
        { hub_asset := «from», amount := amount, position := supply_pos, action := action } =
        ok (actual_withdrawn, account1, cache1) ∧
      («from».asset = token_out → swap = [] ∧ out = actual_withdrawn) ∧
      («from».asset ≠ token_out → 0 < actual_withdrawn.val ∧ swap ≠ []) := by
  unfold ctrl_strat_aeneas.strategies.legs.withdraw_and_swap_from_supply at h
  obtain ⟨sup, hsup, h⟩ := bind_eq_ok h
  obtain ⟨⟨act, acc1, c1⟩, hwd, h⟩ := bind_eq_ok h
  obtain ⟨o, ho, hret⟩ := bind_eq_ok h
  simp only [ok.injEq, Prod.mk.injEq] at hret
  obtain ⟨ho1, ho2, _⟩ := hret
  subst ho1; subst ho2; cases cache1; cases c1
  refine ⟨sup, act, hsup, hwd, ?_, ?_⟩
  · intro heq
    subst heq
    have hs := (swap_tokens_or_passthrough_same_token env caller «from».asset act swap)
    cases hs_eq : swap with
    | nil =>
      rw [hs.1 hs_eq] at ho
      simp only [ok.injEq] at ho
      exact ⟨rfl, ho.symm⟩
    | cons _ _ =>
      rw [hs.2 (by rw [hs_eq]; exact List.cons_ne_nil _ _)] at ho
      simp at ho
  · intro hne
    by_cases hpos : 0 < act.val
    · by_cases hsw : swap = []
      · subst hsw
        rw [swap_tokens_or_passthrough_diff_token_rejects_empty_swap env caller «from».asset
          token_out hne act hpos] at ho
        simp at ho
      · exact ⟨hpos, hsw⟩
    · have hle : act.val ≤ 0 := by omega
      rw [swap_tokens_or_passthrough_diff_token_rejects_nonpos_amount env caller «from».asset
        token_out hne act swap hle] at ho
      simp at ho

theorem withdraw_and_swap_from_supply_rejects_nonpos_withdrawn
    (env : aeneas_entrypoints_shim.Env)
    (account account1 : common.types.controller.Account)
    (cache cache1 : ctrl_strat_aeneas.context.Context)
    (caller : aeneas_entrypoints_shim.Address)
    («from» : common.types.pool.HubAssetKey)
    (amount actual_withdrawn : Std.I128)
    (token_out : aeneas_entrypoints_shim.Address)
    (swap : aeneas_entrypoints_shim.Bytes)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (sup : common.types.pool.AccountPosition)
    (hne : «from».asset ≠ token_out)
    (hsup : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account «from» = ok sup)
    (hwd : ctrl_strat_aeneas.strategies.legs.withdraw_collateral_to_controller env account cache
      { hub_asset := «from», amount := amount, position := sup, action := action } =
      ok (actual_withdrawn, account1, cache1))
    (hle : actual_withdrawn.val ≤ 0) :
    ctrl_strat_aeneas.strategies.legs.withdraw_and_swap_from_supply
      env account cache caller «from» amount token_out swap action =
      fail .assertionFailure := by
  unfold ctrl_strat_aeneas.strategies.legs.withdraw_and_swap_from_supply
  simp [hsup, hwd,
    swap_tokens_or_passthrough_diff_token_rejects_nonpos_amount
      env caller «from».asset token_out hne actual_withdrawn swap hle]

/-- **`strategy_finalize` solvency characterization**:
`strategy_finalize` succeeds iff `enforce_post_pool_solvency` succeeds on
`(cache, account)`. -/
theorem strategy_finalize_iff
    (env : aeneas_entrypoints_shim.Env)
    (account_id : Std.U64)
    (account account1 : common.types.controller.Account)
    (cache cache2 : ctrl_strat_aeneas.context.Context) :
    ctrl_strat_aeneas.strategies.strategy_finalize env account_id account cache =
      ok (account1, cache2) ↔
      ∃ b, ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache account =
        ok (b, cache2, account1) := by
  unfold ctrl_strat_aeneas.strategies.strategy_finalize
  constructor
  · intro h
    obtain ⟨⟨b, c1, a1⟩, hsol, h⟩ := bind_eq_ok h
    unfold ctrl_strat_aeneas.positions.finalize_position_flow at h
    simp at h
    subst h
    have hc : c1 = cache2 := Subsingleton.elim _ _
    subst hc
    exact ⟨b, hsol⟩
  · rintro ⟨b, hsol⟩
    simp [hsol, ctrl_strat_aeneas.positions.finalize_position_flow]

/-- **`strategy_finalize` fails closed when post-pool solvency fails**:
Any failure from `enforce_post_pool_solvency` propagates immediately and aborts
`strategy_finalize`. -/
theorem strategy_finalize_fails_of_solvency_fail
    (env : aeneas_entrypoints_shim.Env)
    (account_id : Std.U64)
    (account : common.types.controller.Account)
    (cache : ctrl_strat_aeneas.context.Context)
    (e : Error)
    (hfail : ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache account = fail e) :
    ctrl_strat_aeneas.strategies.strategy_finalize env account_id account cache = fail e := by
  unfold ctrl_strat_aeneas.strategies.strategy_finalize
  simp [hfail]

/-- **Solvency enforcement across outer strategies**:
All three mutating strategy entrypoints (`process_repay_debt_with_collateral`,
`process_swap_collateral`, `process_swap_debt`) enforce `strategy_finalize`
(hence `enforce_post_pool_solvency`) on their final `(account, cache)`. -/
theorem process_repay_debt_with_collateral_enforces_solvency
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (params : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.RepayWithCollateralParams)
    (h : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
      env caller params = ok ()) :
    ∃ account2 cache3 b accountFinal cacheFinal,
      ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache3 account2 =
        ok (b, cacheFinal, accountFinal) := by
  unfold ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral at h
  iterate 16 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨⟨accFin, cFin⟩, hfin, _⟩ := bind_eq_ok h
  obtain ⟨b, hsol⟩ := (strategy_finalize_iff env params.account_id _ accFin _ cFin).mp hfin
  exact ⟨_, _, b, accFin, cFin, hsol⟩

theorem process_swap_collateral_enforces_solvency
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (params : ctrl_strat_aeneas.strategies.swap_collateral.SwapCollateralParams)
    (h : ctrl_strat_aeneas.strategies.swap_collateral.process_swap_collateral
      env caller params = ok ()) :
    ∃ account2 cache4 b accountFinal cacheFinal,
      ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache4 account2 =
        ok (b, cacheFinal, accountFinal) := by
  unfold ctrl_strat_aeneas.strategies.swap_collateral.process_swap_collateral at h
  iterate 21 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨⟨accFin, cFin⟩, hfin, _⟩ := bind_eq_ok h
  obtain ⟨b, hsol⟩ := (strategy_finalize_iff env params.account_id _ accFin _ cFin).mp hfin
  exact ⟨_, _, b, accFin, cFin, hsol⟩

theorem process_swap_debt_enforces_solvency
    (env : aeneas_entrypoints_shim.Env)
    (caller : aeneas_entrypoints_shim.Address)
    (params : ctrl_strat_aeneas.strategies.swap_debt.SwapDebtParams)
    (h : ctrl_strat_aeneas.strategies.swap_debt.process_swap_debt
      env caller params = ok ()) :
    ∃ account2 cache3 b accountFinal cacheFinal,
      ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache3 account2 =
        ok (b, cacheFinal, accountFinal) := by
  unfold ctrl_strat_aeneas.strategies.swap_debt.process_swap_debt at h
  iterate 18 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨⟨accFin, cFin⟩, hfin, _⟩ := bind_eq_ok h
  obtain ⟨b, hsol⟩ := (strategy_finalize_iff env params.account_id _ accFin _ cFin).mp hfin
  exact ⟨_, _, b, accFin, cFin, hsol⟩

end EntrypointsAeneas.Proofs.PaymentsAndLegs

