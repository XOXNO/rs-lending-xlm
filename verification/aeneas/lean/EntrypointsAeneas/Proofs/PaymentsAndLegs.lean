/- Formal security proofs against Aeneas-extracted `contracts/controller/src/{payments.rs, strategies/legs.rs, strategies/mod.rs}`
   and `common/src/token.rs`. -/
import EntrypointsAeneas.Proofs.HostBridge
import EntrypointsAeneas.Proofs.ControllerStrategies
import EntrypointsAeneas.Proofs.SwapAggregator

open Aeneas Aeneas.Std Result
open SorobanLeanAeneas SorobanLeanAeneas.Tactics
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge EntrypointsAeneas.Proofs.ControllerStrategies
open EntrypointsAeneas.Proofs.SwapAggregator (map_get_set_same map_get_set_other)

namespace EntrypointsAeneas.Proofs.PaymentsAndLegs

/-! ## 1. Pure Map & List Helpers -/

private theorem hub_asset_key_clone_ok (k : common.types.pool.HubAssetKey) :
    common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone k = ok k := by
  cases k; simp [common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, lift]

noncomputable def keySum (k : common.types.pool.HubAssetKey)
    (ps : List (common.types.pool.HubAssetKey × Std.I128)) : Int :=
  open Classical in
  match ps with
  | [] => 0
  | (k', a) :: rest => (if k' = k then a.val else 0) + keySum k rest

private theorem keySum_append (k : common.types.pool.HubAssetKey)
    (l1 l2 : List (common.types.pool.HubAssetKey × Std.I128)) :
    keySum k (l1 ++ l2) = keySum k l1 + keySum k l2 := by
  induction l1 with
  | nil => simp [keySum]
  | cons hd tl ih => rcases hd with ⟨k', a⟩; simp [keySum, ih, Int.add_assoc]

private theorem keySum_zero_of_not_mem (k : common.types.pool.HubAssetKey)
    (ps : List (common.types.pool.HubAssetKey × Std.I128)) (hnotin : ∀ p ∈ ps, p.1 ≠ k) :
    keySum k ps = 0 := by
  induction ps with
  | nil => rfl
  | cons hd tl ih =>
    rcases hd with ⟨k', a⟩
    simp [keySum, hnotin (k', a) (by simp), ih (fun p hp => hnotin p (by simp [hp]))]

noncomputable def dedupKeysAux (seen : List common.types.pool.HubAssetKey) :
    List common.types.pool.HubAssetKey → List common.types.pool.HubAssetKey
  | [] => []
  | k :: rest =>
    open Classical in
    if k ∈ seen then dedupKeysAux seen rest else k :: dedupKeysAux (seen ++ [k]) rest

noncomputable def dedupFirstSeen (ks : List common.types.pool.HubAssetKey) :
    List common.types.pool.HubAssetKey :=
  dedupKeysAux [] ks

/-! ## 2. `aggregate_positive_payments` (`payments.rs`) -/

private theorem loop0_nil (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (order : entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.HubAssetKey)
    (totals : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 [] env order totals = ok (order, totals) := by
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0
  rw [loop]; simp [ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0.body, SdkModels.Vec.iter_next]

private theorem loop0_cons (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (k : common.types.pool.HubAssetKey) (a : Std.I128)
    (rest : List (common.types.pool.HubAssetKey × Std.I128))
    (order : entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.HubAssetKey)
    (totals : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 ((k, a) :: rest) env order totals =
      (do
        let previous ← entrypoints_soroban_sdk_aeneas_shim.Map.get totals k
        let next ← ctrl_strat_aeneas.payments.aggregate_payment_amount env previous a
        let order1 ← if previous.isNone then entrypoints_soroban_sdk_aeneas_shim.Vec.push_back order k else ok order
        let totals1 ← entrypoints_soroban_sdk_aeneas_shim.Map.set totals k next
        ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rest env order1 totals1) := by
  conv => lhs; unfold ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0; rw [loop]
  simp [ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0.body,
    SdkModels.Vec.iter_next, hub_asset_key_clone_ok,
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0]

private theorem loop0_append (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (rem1 rem2 : List (common.types.pool.HubAssetKey × Std.I128))
    (ord ord1 : entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.HubAssetKey)
    (tot tot1 : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128)
    (h1 : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rem1 env ord tot = ok (ord1, tot1)) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 (rem1 ++ rem2) env ord tot =
      ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rem2 env ord1 tot1 := by
  induction rem1 generalizing ord tot with
  | nil => rw [loop0_nil] at h1; obtain ⟨rfl, rfl⟩ := Prod.mk.inj (unwrap_ok_inj h1); rfl
  | cons hd tl ih =>
    rcases hd with ⟨kh, ah⟩
    simp only [List.cons_append, loop0_cons] at h1 ⊢
    obtain ⟨prev, hget, h1⟩ := bind_eq_ok h1; obtain ⟨nxt, hagg, h1⟩ := bind_eq_ok h1
    obtain ⟨ord', hpush, h1⟩ := bind_eq_ok h1; obtain ⟨tot', hset, h1⟩ := bind_eq_ok h1
    rw [hget, bind_ok, hagg, bind_ok, hpush, bind_ok, hset, bind_ok]; exact ih _ _ h1

private theorem loop1_nil (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (totals : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128)
    (result : entrypoints_soroban_sdk_aeneas_shim.Vec (common.types.pool.HubAssetKey × Std.I128)) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 [] env totals result = ok result := by
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1
  rw [loop]; simp [ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1.body, SdkModels.Vec.iter_next]

private theorem loop1_cons (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (totals : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128)
    (k : common.types.pool.HubAssetKey) (rest : List common.types.pool.HubAssetKey)
    (result : entrypoints_soroban_sdk_aeneas_shim.Vec (common.types.pool.HubAssetKey × Std.I128)) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 (k :: rest) env totals result =
      (do
        let o1 ← entrypoints_soroban_sdk_aeneas_shim.Map.get totals k
        let amount ← common.validation.expect_invariant env o1
        let result1 ← entrypoints_soroban_sdk_aeneas_shim.Vec.push_back result (k, amount)
        ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 rest env totals result1) := by
  conv => lhs; unfold ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1; rw [loop]
  simp [ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1.body,
    SdkModels.Vec.iter_next, hub_asset_key_clone_ok,
    ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1]

private def Loop0Inv
    (prefixList : List (common.types.pool.HubAssetKey × Std.I128))
    (order : List common.types.pool.HubAssetKey)
    (totals : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128) : Prop :=
  order.Nodup ∧
  order = dedupFirstSeen (prefixList.map Prod.fst) ∧
  (∀ k, k ∈ order ↔ ∃ p ∈ prefixList, p.1 = k) ∧
  (∀ k, (entrypoints_soroban_sdk_aeneas_shim.Map.get totals k = ok none ↔ k ∉ order) ∧
        (k ∈ order → ∃ v : Std.I128,
          entrypoints_soroban_sdk_aeneas_shim.Map.get totals k = ok (some v) ∧
          v.val = keySum k prefixList ∧ 0 < v.val))

private theorem loop0Inv_init : Loop0Inv [] [] [] :=
  ⟨List.nodup_nil, rfl, fun _ => by simp, fun _ => ⟨by simp [SdkModels.Map.get], fun h => by simp at h⟩⟩

private theorem dedupFirstSeen_mem_iff (ks : List common.types.pool.HubAssetKey)
    (k : common.types.pool.HubAssetKey) : k ∈ dedupFirstSeen ks ↔ k ∈ ks := by
  have hgen : ∀ (seen ks : List common.types.pool.HubAssetKey),
      k ∉ seen → (k ∈ dedupKeysAux seen ks ↔ k ∈ ks) := fun seen ks => by
    induction ks generalizing seen with
    | nil => intro _; simp [dedupKeysAux]
    | cons hd tl ih =>
      intro hns; unfold dedupKeysAux
      by_cases hhd : hd ∈ seen
      · simp only [hhd, ↓reduceIte]; simpa [show k ≠ hd from fun heq => hns (heq ▸ hhd)] using ih seen hns
      · simp only [hhd, ↓reduceIte]
        by_cases heq : k = hd
        · subst heq; simp
        · simp [heq, ih (seen ++ [hd]) (by simp [hns, heq])]
  exact hgen [] ks (by simp)

open Classical in
private theorem dedupFirstSeen_concat (l : List common.types.pool.HubAssetKey)
    (k : common.types.pool.HubAssetKey) :
    dedupFirstSeen (l ++ [k]) =
      if k ∈ dedupFirstSeen l then dedupFirstSeen l else dedupFirstSeen l ++ [k] := by
  have hgen : ∀ (seen l : List common.types.pool.HubAssetKey),
      dedupKeysAux seen (l ++ [k]) =
        if k ∈ seen ∨ k ∈ l then dedupKeysAux seen l else dedupKeysAux seen l ++ [k] := by
    intro seen l; induction l generalizing seen with
    | nil => unfold dedupKeysAux; by_cases hk : k ∈ seen <;> simp [hk, dedupKeysAux]
    | cons hd tl ih =>
      simp only [List.cons_append]; unfold dedupKeysAux
      by_cases hhd : hd ∈ seen
      · simp only [hhd, ↓reduceIte, ih seen]
        by_cases hk : k = hd
        · subst hk; simp [hhd]
        · by_cases hm : k ∈ seen ∨ k ∈ tl <;> simp [hm, hk]
      · simp only [hhd, ↓reduceIte, ih (seen ++ [hd])]
        by_cases hk : k = hd
        · subst hk; simp
        · by_cases hm : k ∈ seen ∨ k ∈ tl <;> simp [hm, hk]
  have h0 := hgen [] l; simp only [List.not_mem_nil, false_or] at h0
  unfold dedupFirstSeen; rw [h0]
  by_cases hm : k ∈ dedupFirstSeen l
  · have hm' := (dedupFirstSeen_mem_iff l k).mp hm
    have hm'' : k ∈ dedupKeysAux [] l := by simpa [dedupFirstSeen] using hm
    simp [hm'', hm']
  · have hm' : k ∉ l := fun h => hm ((dedupFirstSeen_mem_iff l k).mpr h)
    have hm'' : k ∉ dedupKeysAux [] l := by simpa [dedupFirstSeen] using hm
    simp [hm'', hm']

private theorem loop0_invariant_step (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (pref : List (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey) (a nxt : Std.I128)
    (order : entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.HubAssetKey)
    (totals : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128)
    (hinv : Loop0Inv pref order totals) (prev : Option Std.I128)
    (hget : entrypoints_soroban_sdk_aeneas_shim.Map.get totals k = ok prev)
    (hagg : ctrl_strat_aeneas.payments.aggregate_payment_amount env prev a = ok nxt) :
    Loop0Inv (pref ++ [(k, a)]) (if prev.isNone then order ++ [k] else order) (mapSetAux k nxt totals) := by
  obtain ⟨hnodup, hdedup, hmem, hmap⟩ := hinv
  have ⟨hapos, hnxtVal⟩ := aggregate_payment_amount_spec env prev a nxt hagg
  have hprev_iff : prev = none ↔ k ∉ order := by have h1 := (hmap k).1; rw [hget] at h1; simpa using h1
  have hprev_some_mem : ∀ v, prev = some v → k ∈ order := fun v hp => by
    by_contra hno; have := hprev_iff.mpr hno; simp [hp] at this
  have ⟨hprev_eq, hprev_nn⟩ : (prev.getD 0#i128).val = keySum k pref ∧ 0 ≤ (prev.getD 0#i128).val := by
    cases prev with
    | none =>
      have hno := hprev_iff.mp rfl
      rw [keySum_zero_of_not_mem k pref (fun p hp heq => hno ((hmem k).mpr ⟨p, hp, heq⟩))]
      exact ⟨rfl, by decide⟩
    | some v =>
      obtain ⟨v', hv', hvval, hvpos⟩ := (hmap k).2 (hprev_some_mem v rfl)
      rw [hget] at hv'; simp only [ok.injEq, Option.some.injEq] at hv'; subst hv'
      simp only [Option.getD_some]; exact ⟨hvval, by omega⟩
  have hnxt_sum : nxt.val = keySum k (pref ++ [(k, a)]) := by
    rw [hnxtVal, hprev_eq, keySum_append]; simp [keySum]
  have hnxt_pos : 0 < nxt.val := by omega
  have hdedup_eq : (if prev.isNone then order ++ [k] else order) =
      dedupFirstSeen ((pref ++ [(k, a)]).map Prod.fst) := by
    rw [List.map_append, List.map_cons, List.map_nil, dedupFirstSeen_concat, ← hdedup]
    cases prev with
    | none => simp [hprev_iff.mp rfl]
    | some v => simp [hprev_some_mem v rfl]
  refine ⟨?_, hdedup_eq, ?_, ?_⟩
  · cases prev with
    | none => simpa using List.Nodup.append hnodup (List.nodup_singleton k) (by simpa using hprev_iff.mp rfl)
    | some _ => simpa using hnodup
  · intro x
    cases prev with
    | none =>
      simp only [Option.isNone_none, ↓reduceIte, List.mem_append, List.mem_singleton, hmem x]
      refine ⟨?_, ?_⟩
      · rintro (⟨p, hp, hpx⟩ | rfl); exacts [⟨p, Or.inl hp, hpx⟩, ⟨(x, a), Or.inr rfl, rfl⟩]
      · rintro ⟨p, hp | rfl, hpx⟩; exacts [Or.inl ⟨p, hp, hpx⟩, Or.inr hpx.symm]
    | some v =>
      have hk := hprev_some_mem v rfl
      simp only [Option.isNone_some, Bool.false_eq_true, ↓reduceIte, hmem x]
      refine ⟨fun ⟨p, hp, hpx⟩ => ⟨p, by simp [hp], hpx⟩, fun ⟨p, hp, hpx⟩ => ?_⟩
      rcases List.mem_append.mp hp with hp | hpeq
      · exact ⟨p, hp, hpx⟩
      · simp only [List.mem_singleton] at hpeq; rw [hpeq] at hpx; rw [← hpx]; exact (hmem k).mp hk
  · intro x
    by_cases hxk : x = k
    · subst hxk
      have hmemx : x ∈ (if prev.isNone then order ++ [x] else order) := by
        cases prev with | none => simp | some v => exact hprev_some_mem v rfl
      exact ⟨by rw [map_get_set_same]; exact Iff.intro (fun h => by cases unwrap_ok_inj h) (fun h => absurd hmemx h),
        fun _ => ⟨nxt, map_get_set_same totals x nxt, hnxt_sum, hnxt_pos⟩⟩
    · have hmemx : (x ∈ if prev.isNone then order ++ [k] else order) ↔ x ∈ order := by
        cases prev <;> simp [hxk]
      rw [map_get_set_other totals k x nxt hxk]
      have hks : keySum x (pref ++ [(k, a)]) = keySum x pref := by
        rw [keySum_append]; simp [keySum, Ne.symm hxk]
      exact ⟨by rw [hmemx]; exact (hmap x).1, fun hx => by
        obtain ⟨v, hv, hvval, hvpos⟩ := (hmap x).2 (hmemx.mp hx)
        exact ⟨v, hv, by rw [hks]; exact hvval, hvpos⟩⟩

private theorem loop0_spec_aux (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (rem pref : List (common.types.pool.HubAssetKey × Std.I128))
    (order orderOut : entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.HubAssetKey)
    (totals totalsOut : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128)
    (hinv : Loop0Inv pref order totals)
    (hloop : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 rem env order totals =
      ok (orderOut, totalsOut)) :
    (∀ p ∈ rem, 0 < p.2.val) ∧ Loop0Inv (pref ++ rem) orderOut totalsOut := by
  induction rem generalizing pref order totals with
  | nil =>
    rw [loop0_nil] at hloop; obtain ⟨rfl, rfl⟩ := Prod.mk.inj (unwrap_ok_inj hloop)
    exact ⟨fun _ hp => by simp at hp, by simpa using hinv⟩
  | cons hd tl ih =>
    rcases hd with ⟨k, a⟩; rw [loop0_cons] at hloop
    obtain ⟨prev, hget, hloop⟩ := bind_eq_ok hloop; obtain ⟨nxt, hagg, hloop⟩ := bind_eq_ok hloop
    obtain ⟨order1, hord, hloop⟩ := bind_eq_ok hloop; obtain ⟨totals1, htot, hloop⟩ := bind_eq_ok hloop
    have hordEq : order1 = if prev.isNone then order ++ [k] else order := by
      cases prev <;> simp [SdkModels.Vec.push_back] at hord <;> exact hord.symm
    have htotEq : totals1 = mapSetAux k nxt totals := by
      simp [SdkModels.Map.set] at htot; exact htot.symm
    subst hordEq; subst htotEq
    have ⟨hapos, _⟩ := aggregate_payment_amount_spec env prev a nxt hagg
    obtain ⟨htlpos, hinv2⟩ := ih (pref ++ [(k, a)]) _ _
      (loop0_invariant_step env pref k a nxt order totals hinv prev hget hagg) hloop
    exact ⟨fun p hp => by rcases List.mem_cons.mp hp with rfl | hp; exacts [hapos, htlpos p hp],
      by simpa [List.append_assoc] using hinv2⟩

private theorem loop1_spec_aux (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (totals : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128)
    (keys : List common.types.pool.HubAssetKey)
    (acc res : entrypoints_soroban_sdk_aeneas_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (hall : ∀ k ∈ keys, ∃ v : Std.I128, entrypoints_soroban_sdk_aeneas_shim.Map.get totals k = ok (some v))
    (hloop : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 keys env totals acc = ok res) :
    ∃ suffix : List (common.types.pool.HubAssetKey × Std.I128),
      res = acc ++ suffix ∧ suffix.map Prod.fst = keys ∧
      ∀ k v, (k, v) ∈ suffix → entrypoints_soroban_sdk_aeneas_shim.Map.get totals k = ok (some v) := by
  induction keys generalizing acc with
  | nil =>
    rw [loop1_nil] at hloop; cases unwrap_ok_inj hloop
    exact ⟨[], by simp, rfl, fun _ _ h => by simp at h⟩
  | cons hd tl ih =>
    rw [loop1_cons] at hloop
    obtain ⟨o1, ho1, hloop⟩ := bind_eq_ok hloop; obtain ⟨amt, hamt, hloop⟩ := bind_eq_ok hloop
    obtain ⟨acc1, hpush, hloop⟩ := bind_eq_ok hloop
    simp only [SdkModels.Vec.push_back, ok.injEq] at hpush
    obtain ⟨v0, hv0⟩ := hall hd (by simp)
    rw [hv0] at ho1; cases unwrap_ok_inj ho1
    have hamtEq : amt = v0 := by
      unfold common.validation.expect_invariant at hamt
      simp [core.option.Option.unwrap_or_else] at hamt; exact hamt.symm
    subst amt; cases hpush
    obtain ⟨suf, hsuf, hmap, hvals⟩ := ih (acc ++ [(hd, v0)]) (fun k hk => hall k (by simp [hk])) hloop
    refine ⟨(hd, v0) :: suf, by simpa [List.append_assoc] using hsuf, by simp [hmap], fun k v hmem => ?_⟩
    rcases List.mem_cons.mp hmem with h1 | hmem
    · obtain ⟨rfl, rfl⟩ := Prod.mk.inj h1; exact hv0
    · exact hvals k v hmem

theorem aggregate_positive_payments_rejects_empty (env : entrypoints_soroban_sdk_aeneas_shim.Env) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments env [] = fail .assertionFailure :=
  ControllerStrategies.aggregate_positive_payments_rejects_empty env

theorem aggregate_positive_payments_rejects_nonpositive_entry
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (payments : entrypoints_soroban_sdk_aeneas_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey) (a : Std.I128)
    (hmem : (k, a) ∈ payments) (hle : a.val ≤ 0) :
    ∀ res, ctrl_strat_aeneas.payments.aggregate_positive_payments env payments ≠ ok res := by
  intro res hok
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments at hok
  obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  simp only [SdkModels.Vec.new, SdkModels.Map.new, SdkModels.Vec.iter, bind_ok] at hok
  obtain ⟨⟨order1, totals1⟩, hloop0, _⟩ := bind_eq_ok hok
  have hp := (loop0_spec_aux env payments [] [] order1 [] totals1 loop0Inv_init hloop0).1 (k, a) hmem
  dsimp at hp; omega

theorem aggregate_positive_payments_rejects_i128_min
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (payments : entrypoints_soroban_sdk_aeneas_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey)
    (hmem : (k, core.num.I128.MIN) ∈ payments) :
    ∀ res, ctrl_strat_aeneas.payments.aggregate_positive_payments env payments ≠ ok res :=
  aggregate_positive_payments_rejects_nonpositive_entry env payments k core.num.I128.MIN hmem (by decide)

theorem aggregate_positive_payments_rejects_first_nonpos
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (pref rest : List (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey) (a : Std.I128)
    (order1 : entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.HubAssetKey)
    (totals1 : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128)
    (hpref : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 pref env [] [] =
      ok (order1, totals1))
    (hle : a.val ≤ 0) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments env (pref ++ (k, a) :: rest) =
      fail .assertionFailure := by
  have hneOk : common.validation.require_non_empty_payments env (pref ++ (k, a) :: rest) = ok () :=
    (require_non_empty_payments_iff env _).mpr (by cases pref <;> simp)
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments
  simp only [hneOk, SdkModels.Vec.new, SdkModels.Map.new, SdkModels.Vec.iter, bind_ok]
  rw [loop0_append env pref ((k, a) :: rest) [] order1 [] totals1 hpref, loop0_cons]
  obtain ⟨prev, hget⟩ : ∃ prev, entrypoints_soroban_sdk_aeneas_shim.Map.get totals1 k = ok prev := ⟨_, rfl⟩
  have hnot : ¬ (0 < a.val) := by omega
  simp [hget, ctrl_strat_aeneas.payments.aggregate_payment_amount,
    common.validation.require_positive_amount, massert, gt_iff_lt, IScalar.lt_equiv, hnot]

theorem aggregate_positive_payments_rejects_overflow
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (pref rest : List (common.types.pool.HubAssetKey × Std.I128))
    (k : common.types.pool.HubAssetKey) (a : Std.I128)
    (order1 : entrypoints_soroban_sdk_aeneas_shim.Vec common.types.pool.HubAssetKey)
    (totals1 : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey Std.I128)
    (hpref : ctrl_strat_aeneas.payments.aggregate_positive_payments_loop0 pref env [] [] =
      ok (order1, totals1))
    (hpos : 0 < a.val) (hov : core.num.I128.MAX.val < keySum k pref + a.val) :
    ctrl_strat_aeneas.payments.aggregate_positive_payments env (pref ++ (k, a) :: rest) =
      fail .panic := by
  have hneOk : common.validation.require_non_empty_payments env (pref ++ (k, a) :: rest) = ok () :=
    (require_non_empty_payments_iff env _).mpr (by cases pref <;> simp)
  have ⟨_, hinv⟩ := loop0_spec_aux env pref [] [] order1 [] totals1 loop0Inv_init hpref
  simp only [List.nil_append] at hinv
  obtain ⟨_, _, hmem, hmap⟩ := hinv
  obtain ⟨prev, hget⟩ : ∃ prev, entrypoints_soroban_sdk_aeneas_shim.Map.get totals1 k = ok prev := ⟨_, rfl⟩
  have hprevVal : (prev.getD 0#i128).val = keySum k pref := by
    cases prev with
    | none =>
      have hno := (hmap k).1.mp hget
      rw [keySum_zero_of_not_mem k pref (fun p hp heq => hno ((hmem k).mpr ⟨p, hp, heq⟩))]; rfl
    | some v =>
      have hk : k ∈ order1 := by by_contra hno; have := (hmap k).1.mpr hno; rw [hget] at this; simp at this
      obtain ⟨v', hv', hvval, _⟩ := (hmap k).2 hk
      rw [hget] at hv'; simp only [ok.injEq, Option.some.injEq] at hv'; subst hv'; exact hvval
  have hnone : I128.checked_add (prev.getD 0#i128) a = none := by
    have hspec := I128.checked_add_bv_spec (prev.getD 0#i128) a
    rw [show I128.checked_add (prev.getD 0#i128) a = core.num.checked_add_IScalar (prev.getD 0#i128) a from rfl]
    cases hc : core.num.checked_add_IScalar (prev.getD 0#i128) a with
    | none => rfl
    | some s =>
      rw [hc] at hspec; have hmax : core.num.I128.MAX.val = 2^127 - 1 := by decide
      have := i128_bounds s; omega
  have hbase : core.option.Option.unwrap_or prev 0#i128 = prev.getD 0#i128 := by cases prev <;> rfl
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments
  simp only [hneOk, SdkModels.Vec.new, SdkModels.Map.new, SdkModels.Vec.iter, bind_ok]
  rw [loop0_append env pref ((k, a) :: rest) [] order1 [] totals1 hpref, loop0_cons, hget, bind_ok]
  simp [ctrl_strat_aeneas.payments.aggregate_payment_amount, (require_positive_amount_iff env a).mpr hpos,
    lift, hbase, hnone, core.option.Option.unwrap_or_else,
    ctrl_strat_aeneas.payments.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

open Classical in
private theorem sum_map_eq_sum_keys (ks : List common.types.pool.HubAssetKey) (hnodup : ks.Nodup)
    (res : List (common.types.pool.HubAssetKey × Std.I128)) (hmap : res.map Prod.fst = ks)
    (ps : List (common.types.pool.HubAssetKey × Std.I128))
    (hres : ∀ k v, (k, v) ∈ res → v.val = keySum k ps) (hcover : ∀ p ∈ ps, p.1 ∈ ks) :
    (res.map (fun p => p.2.val)).sum = (ps.map (fun p => p.2.val)).sum := by
  induction ks generalizing res ps with
  | nil =>
    cases res with
    | nil => cases ps with | nil => simp | cons p _ => exact absurd (hcover p (by simp)) (by simp)
    | cons _ _ => simp at hmap
  | cons hk tl ih =>
    cases res with
    | nil => simp at hmap
    | cons rhd rtl =>
      rcases rhd with ⟨rk, rv⟩
      obtain ⟨rfl, hrtl⟩ := List.cons.inj hmap
      have ⟨hnotin, hnd_tl⟩ := List.nodup_cons.mp hnodup
      have hrv : rv.val = keySum rk ps := hres rk rv (by simp)
      let ps_rk := ps.filter (fun p => @decide (p.1 = rk) (Classical.propDecidable _))
      let ps_other := ps.filter (fun p => !@decide (p.1 = rk) (Classical.propDecidable _))
      have hpart_sum : (ps.map (fun p => p.2.val)).sum =
          (ps_rk.map (fun p => p.2.val)).sum + (ps_other.map (fun p => p.2.val)).sum := by
        clear hrv ih hres hcover hrtl hnodup hnd_tl hnotin
        induction ps with
        | nil => simp [ps_rk, ps_other]
        | cons p pt ihp => rcases p with ⟨pk, pa⟩; by_cases heq : pk = rk <;> simp [ps_rk, ps_other, heq, ihp] <;> omega
      have hkey_eq : keySum rk ps = (ps_rk.map (fun p => p.2.val)).sum := by
        clear ih hres hcover hrtl hnodup hnd_tl hnotin hpart_sum hrv
        induction ps with
        | nil => simp [ps_rk, keySum]
        | cons p pt ihp => rcases p with ⟨pk, pa⟩; by_cases heq : pk = rk <;> simp [ps_rk, keySum, heq, ihp]
      have hother_key : ∀ k, k ≠ rk → keySum k ps = keySum k ps_other := fun k hne => by
        clear ih hres hcover hrtl hnodup hnd_tl hnotin hpart_sum hrv hkey_eq
        induction ps with
        | nil => simp [ps_other, keySum]
        | cons p pt ihp =>
          rcases p with ⟨pk, pa⟩
          by_cases heq : pk = rk
          · subst heq; simp [ps_other, keySum, Ne.symm hne, ihp]
          · simp [ps_other, keySum, heq, ihp]
      have ihSum := ih hnd_tl rtl hrtl ps_other
        (fun k v hmem => by
          have hk_tl : k ∈ tl := hrtl ▸ List.mem_map.mpr ⟨(k, v), hmem, rfl⟩
          rw [← hother_key k (fun heq => hnotin (heq ▸ hk_tl))]; exact hres k v (by simp [hmem]))
        (fun p hp => by
          have ⟨hmem_ps, hne⟩ := List.mem_filter.mp hp
          rcases List.mem_cons.mp (hcover p hmem_ps) with heq | htl
          · exact absurd heq (by simpa using hne)
          · exact htl)
      simp only [List.map_cons, List.sum_cons]; omega

theorem aggregate_positive_payments_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (payments res : entrypoints_soroban_sdk_aeneas_shim.Vec (common.types.pool.HubAssetKey × Std.I128))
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
  have hpayNe := (require_non_empty_payments_iff env payments).mp hne
  simp only [SdkModels.Vec.new, SdkModels.Map.new, SdkModels.Vec.iter, bind_ok] at h
  obtain ⟨⟨order1, totals1⟩, hloop0, h⟩ := bind_eq_ok h
  have ⟨hpos_in, hinv⟩ := loop0_spec_aux env payments [] [] order1 [] totals1 loop0Inv_init hloop0
  simp only [List.nil_append] at hinv
  obtain ⟨hnodup, hdedup, hmem, hmap⟩ := hinv
  obtain ⟨suf, hsuf, hmapFst, hvals⟩ := loop1_spec_aux env totals1 order1 [] res
    (fun k hk => let ⟨v, hv, _⟩ := (hmap k).2 hk; ⟨v, hv⟩) h
  simp only [List.nil_append] at hsuf; subst hsuf
  have hresNe : res ≠ [] := fun hnil => by
    rw [hnil, List.map_nil] at hmapFst
    cases payments with
    | nil => exact hpayNe rfl
    | cons hd _ => have hk := (hmem hd.1).mpr ⟨hd, by simp, rfl⟩; rw [← hmapFst] at hk; simp at hk
  have hper_asset : ∀ k total, (k, total) ∈ res → total.val = keySum k payments := fun k total hm => by
    obtain ⟨v, hv, hvsum, _⟩ := (hmap k).2 (hmapFst ▸ List.mem_map.mpr ⟨(k, total), hm, rfl⟩)
    have hv' := hvals k total hm; rw [hv] at hv'; simp only [ok.injEq, Option.some.injEq] at hv'
    subst hv'; exact hvsum
  have hpos_out : ∀ r ∈ res, 0 < r.2.val ∧ r.2.val ≤ core.num.I128.MAX.val := by
    rintro ⟨k, total⟩ hm
    obtain ⟨v, hv, _, hvpos⟩ := (hmap k).2 (hmapFst ▸ List.mem_map.mpr ⟨(k, total), hm, rfl⟩)
    have hv' := hvals k total hm; rw [hv] at hv'; simp only [ok.injEq, Option.some.injEq] at hv'
    subst hv'; have := i128_bounds v; have : core.num.I128.MAX.val = 2^127 - 1 := by decide
    exact ⟨hvpos, by dsimp; omega⟩
  have hzero_out : ∀ k, k ∉ res.map Prod.fst → keySum k payments = 0 := fun k hnotin => by
    rw [hmapFst] at hnotin
    exact keySum_zero_of_not_mem k payments (fun p hp heq => hnotin ((hmem k).mpr ⟨p, hp, heq⟩))
  exact ⟨hpayNe, hresNe, hpos_in, hpos_out, by rwa [hmapFst], by rwa [hmapFst], hper_asset, hzero_out,
    sum_map_eq_sum_keys order1 hnodup res hmapFst payments hper_asset
      (fun p hp => (hmem p.1).mpr ⟨p, hp, rfl⟩)⟩

theorem aggregate_positive_payments_nonvacuous :
    let k1 : common.types.pool.HubAssetKey := { hub_id := 1#u32, asset := 10 }
    let k2 : common.types.pool.HubAssetKey := { hub_id := 1#u32, asset := 20 }
    ctrl_strat_aeneas.payments.aggregate_positive_payments ()
      [(k1, 100#i128), (k2, 200#i128), (k1, 50#i128)] =
      ok [(k1, 150#i128), (k2, 200#i128)] := by
  dsimp only
  generalize hk1 : ({ hub_id := 1#u32, asset := 10 } : common.types.pool.HubAssetKey) = k1
  generalize hk2 : ({ hub_id := 1#u32, asset := 20 } : common.types.pool.HubAssetKey) = k2
  have hne' : k1 ≠ k2 := by subst hk1 hk2; intro h; cases h
  clear hk1 hk2
  unfold ctrl_strat_aeneas.payments.aggregate_positive_payments
  simp only [(require_non_empty_payments_iff () _).mpr (List.cons_ne_nil _ _),
    SdkModels.Vec.new, SdkModels.Map.new, SdkModels.Vec.iter, bind_ok]
  iterate 3 (
    rw [loop0_cons]
    simp only [SdkModels.Map.get, SdkModels.Map.set, SdkModels.Map.setAux, SdkModels.Vec.push_back,
      ctrl_strat_aeneas.payments.aggregate_payment_amount,
      (require_positive_amount_iff () 100#i128).mpr (by decide),
      (require_positive_amount_iff () 200#i128).mpr (by decide),
      (require_positive_amount_iff () 50#i128).mpr (by decide),
      i128_checked_add_some 0#i128 100#i128 100#i128 (by decide),
      i128_checked_add_some 0#i128 200#i128 200#i128 (by decide),
      i128_checked_add_some 100#i128 50#i128 150#i128 (by decide),
      core.option.Option.unwrap_or, core.option.Option.unwrap_or_else,
      hne', decide_false, decide_true, List.find?_cons, List.find?_nil, Option.map,
      Option.isNone_none, Option.isNone_some, Bool.false_eq_true, ↓reduceIte,
      List.nil_append, List.cons_append, lift, bind_ok])
  rw [loop0_nil, bind_ok]
  change ctrl_strat_aeneas.payments.aggregate_positive_payments_loop1 [k1, k2] () _ [] = _
  iterate 2 (
    rw [loop1_cons]
    simp only [SdkModels.Map.get, SdkModels.Vec.push_back,
      common.validation.expect_invariant, core.option.Option.unwrap_or_else,
      hne', decide_false, decide_true, List.find?_cons, Option.map,
      List.nil_append, List.cons_append, bind_ok])
  exact loop1_nil () _ _

/-! ## 3. Delta-Only Controller Balance Refund (`payments.rs`) -/

def postRefundControllerBalance (bal before : Int) : Int :=
  bal - max 0 (bal - before)

theorem postRefundControllerBalance_ge_before {bal before : Int} (h : before ≤ bal) :
    postRefundControllerBalance bal before = before ∧
    before ≤ postRefundControllerBalance bal before := by
  unfold postRefundControllerBalance; rw [max_eq_right (by omega)]; omega

theorem postRefundControllerBalance_no_transfer_of_le {bal before : Int} (h : bal ≤ before) :
    max 0 (bal - before) = 0 ∧ postRefundControllerBalance bal before = bal := by
  unfold postRefundControllerBalance; rw [max_eq_left (by omega)]; omega

theorem refund_controller_balance_delta_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (asset : entrypoints_soroban_sdk_aeneas_shim.Address) (balance_before : Std.I128)
    (refund_to : entrypoints_soroban_sdk_aeneas_shim.Address)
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
        hostTokenTransfer asset ctrl refund_to excess = ok ()) := by
  unfold ctrl_strat_aeneas.payments.refund_controller_balance_delta at h
  simp only [entrypoints_soroban_sdk_aeneas_shim.Env.current_contract_address] at h
  obtain ⟨ctrl, hctrl, h⟩ := bind_eq_ok h
  obtain ⟨excess, hdelta, hbranch⟩ := bind_eq_ok h
  obtain ⟨bal, hbal, hexVal⟩ := balance_delta_since_eq_ok env asset ctrl balance_before excess hdelta
  refine ⟨ctrl, bal, excess, hctrl, hbal, hexVal, fun _ => by omega, fun hlt => ?_⟩
  have hgt : excess > 0#i128 := by change 0#i128 < excess; rw [IScalar.lt_equiv]; simp; omega
  simp only [hgt, ↓reduceIte, entrypoints_soroban_sdk_aeneas_shim.token.Client.new, bind_ok,
    entrypoints_soroban_sdk_aeneas_shim.token.Client.transfer_address] at hbranch
  exact ⟨by omega, by omega, hbranch⟩

theorem refund_controller_balance_delta_skips_nonpositive (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (asset : entrypoints_soroban_sdk_aeneas_shim.Address) (balance_before bal : Std.I128)
    (refund_to ctrl : entrypoints_soroban_sdk_aeneas_shim.Address)
    (hctrl : hostCurrentContractAddress = ok ctrl)
    (hbal : hostTokenBalance asset ctrl = ok bal)
    (hle : bal.val ≤ balance_before.val)
    (hfit : core.num.I128.MIN.val ≤ bal.val - balance_before.val) :
    ctrl_strat_aeneas.payments.refund_controller_balance_delta env asset balance_before refund_to = ok () := by
  have hmin : core.num.I128.MIN.val = -2^127 := by decide
  obtain ⟨diff, _, hdv⟩ := ResultLemmas.tryMkOpt_i128_of_bounds (by omega)
    (by have := i128_bounds bal; have := i128_bounds balance_before; omega : bal.val - balance_before.val < 2^127)
  have hdiffEq := i128_checked_sub_some bal balance_before diff hdv.symm
  have hnot : ¬ (0 < diff.val) := by omega
  unfold ctrl_strat_aeneas.payments.refund_controller_balance_delta
    ctrl_strat_aeneas.payments.balance_delta_since
  simp [entrypoints_soroban_sdk_aeneas_shim.Env.current_contract_address, hctrl,
    entrypoints_soroban_sdk_aeneas_shim.token.Client.new, entrypoints_soroban_sdk_aeneas_shim.token.Client.balance,
    hbal, lift, hdiffEq, core.option.Option.unwrap_or_else, gt_iff_lt, IScalar.lt_equiv, hnot]

theorem refund_controller_balance_delta_rejects_underflow (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (asset : entrypoints_soroban_sdk_aeneas_shim.Address) (balance_before bal : Std.I128)
    (refund_to ctrl : entrypoints_soroban_sdk_aeneas_shim.Address)
    (hctrl : hostCurrentContractAddress = ok ctrl)
    (hbal : hostTokenBalance asset ctrl = ok bal)
    (hunder : bal.val - balance_before.val < core.num.I128.MIN.val) :
    ctrl_strat_aeneas.payments.refund_controller_balance_delta
      env asset balance_before refund_to = fail .panic := by
  have hmin : core.num.I128.MIN.val = -2^127 := by decide
  have hnone : I128.checked_sub bal balance_before = none := by
    have hspec := I128.checked_sub_bv_spec bal balance_before
    rw [show I128.checked_sub bal balance_before = core.num.checked_sub_IScalar bal balance_before from rfl]
    cases hc : core.num.checked_sub_IScalar bal balance_before with
    | none => rfl
    | some d => rw [hc] at hspec; have := i128_bounds d; omega
  unfold ctrl_strat_aeneas.payments.refund_controller_balance_delta
    ctrl_strat_aeneas.payments.balance_delta_since
  simp [entrypoints_soroban_sdk_aeneas_shim.Env.current_contract_address, hctrl,
    entrypoints_soroban_sdk_aeneas_shim.token.Client.new, entrypoints_soroban_sdk_aeneas_shim.token.Client.balance,
    hbal, lift, hnone, core.option.Option.unwrap_or_else,
    ctrl_strat_aeneas.payments.balance_delta_since.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-! ## 4. Strategy Legs (`strategies/legs.rs`) & `strategy_finalize` (`strategies/mod.rs`) -/

theorem transfer_amount_measured_rejects_nonpos (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (asset fromAddr toAddr : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) (err : common.errors.GenericError) (hle : amount.val ≤ 0) :
    common.token.transfer_amount_measured env asset fromAddr toAddr amount err = fail .assertionFailure := by
  unfold common.token.transfer_amount_measured
  have hnot : ¬ (0 < amount.val) := by omega
  simp [massert, gt_iff_lt, IScalar.lt_equiv, hnot]

theorem transfer_amount_measured_pos_of_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (asset fromAddr toAddr : entrypoints_soroban_sdk_aeneas_shim.Address)
    (amount received : Std.I128) (err : common.errors.GenericError)
    (h : common.token.transfer_amount_measured env asset fromAddr toAddr amount err = ok received) :
    0 < amount.val := by
  unfold common.token.transfer_amount_measured at h
  obtain ⟨_, hpos, _⟩ := bind_eq_ok h
  simpa [gt_iff_lt, IScalar.lt_equiv] using massert_eq_ok hpos

theorem repay_debt_from_controller_rejects_nonpos (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (cache c1 : ctrl_strat_aeneas.context.Context)
    (caller poolAddr ctrl : entrypoints_soroban_sdk_aeneas_shim.Address)
    (req : ctrl_strat_aeneas.strategies.legs.StrategyRepay)
    (hpool : ctrl_strat_aeneas.context.Context.cached_pool_address cache = ok (poolAddr, c1))
    (hctrl : hostCurrentContractAddress = ok ctrl)
    (hle : req.debt_available.val ≤ 0) :
    ctrl_strat_aeneas.strategies.legs.repay_debt_from_controller
      env account cache caller req = fail .assertionFailure := by
  unfold ctrl_strat_aeneas.strategies.legs.repay_debt_from_controller
  simp [hpool, entrypoints_soroban_sdk_aeneas_shim.token.Client.new,
    entrypoints_soroban_sdk_aeneas_shim.Env.current_contract_address, hctrl,
    transfer_amount_measured_rejects_nonpos _ _ _ _ _ _ hle]

theorem repay_debt_from_controller_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account account1 : common.types.controller.Account)
    (cache cache2 : ctrl_strat_aeneas.context.Context)
    (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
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
  simp only [entrypoints_soroban_sdk_aeneas_shim.token.Client.new,
    entrypoints_soroban_sdk_aeneas_shim.Env.current_contract_address,
    entrypoints_soroban_sdk_aeneas_shim.token.Client.balance, bind_ok] at h
  obtain ⟨ctrl, hctrl, h⟩ := bind_eq_ok h; obtain ⟨received, hmeas, h⟩ := bind_eq_ok h
  obtain ⟨balBefore, hbal, h⟩ := bind_eq_ok h; obtain ⟨⟨posMut, acc1', c2'⟩, hrep, h⟩ := bind_eq_ok h
  obtain ⟨_, href, hret⟩ := bind_eq_ok h
  have hacc1 := (Prod.mk.inj (unwrap_ok_inj hret)).1; subst hacc1
  cases cache2; cases c2'
  exact ⟨transfer_amount_measured_pos_of_ok env _ _ _ _ _ _ hmeas,
    poolAddr, ctrl, c1, received, balBefore, posMut, hpool, hctrl, hmeas, hbal, hrep, href⟩

theorem execute_withdraw_all_loop_nil (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account) (destination : entrypoints_soroban_sdk_aeneas_shim.Address)
    (cache : ctrl_strat_aeneas.context.Context) :
    ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop [] env account destination cache =
      ok (account, cache) := by
  unfold ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop
  rw [loop]; simp [ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop.body, SdkModels.Vec.iter_next]

theorem execute_withdraw_all_loop_cons (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (k : common.types.pool.HubAssetKey) (rest : List common.types.pool.HubAssetKey)
    (account : common.types.controller.Account) (destination : entrypoints_soroban_sdk_aeneas_shim.Address)
    (cache : ctrl_strat_aeneas.context.Context) :
    ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop
      (k :: rest) env account destination cache =
      (do
        let o1 ← entrypoints_soroban_sdk_aeneas_shim.Map.get account.supply_positions k
        match o1 with
        | none =>
          ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop rest env account destination cache
        | some pos =>
          let pos1 ←
            core.convert.IntoFrom.into
              common.types.pool.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw
              pos
          let (_, account1, cache1) ←
            ctrl_strat_aeneas.positions.execute_withdrawal env account destination
              ctrl_strat_aeneas.events.PositionAction.CloseWd
              { hub_asset := k, amount := ctrl_strat_aeneas.constants.WITHDRAW_ALL_SENTINEL,
                position := pos1 } cache
          ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop rest env account1 destination cache1) := by
  conv => lhs; unfold ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop; rw [loop]
  simp [ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop.body,
    SdkModels.Vec.iter_next, hub_asset_key_clone_ok]
  congr 1; funext o1; cases o1 with
  | none =>
    simp [ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop,
      ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop.body, hub_asset_key_clone_ok]
  | some pos =>
    simp only [Std.bind_assoc]; congr 1; funext pos1; congr 1; funext ⟨_, acc1, c1⟩
    simp [ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop,
      ctrl_strat_aeneas.strategies.legs.execute_withdraw_all_loop.body, hub_asset_key_clone_ok]

section
open Classical

theorem process_repay_debt_with_collateral_rejects_close_with_debt
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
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
        let b1 ← entrypoints_soroban_sdk_aeneas_shim.Bytes.is_empty params.swap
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
  obtain ⟨b, hb⟩ : ∃ b, common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq
      params.collateral params.debt = ok b := by
    unfold common.types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq
      entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCmpPartialEqAddress.eq
    split <;> exact ⟨_, rfl⟩
  have hbeq := hub_asset_key_eq_true_iff _ _ b hb
  have hbranch' : (if b then do
        let b1 ← entrypoints_soroban_sdk_aeneas_shim.Bytes.is_empty params.swap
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
    | true => split_ifs at hbranch with hif; exacts [hbranch, absurd (hbeq.mp rfl) hif]
    | false => split_ifs at hbranch with hif; exacts [(by cases hbeq.mpr hif), hbranch]
  have hneEmpty : SdkModels.Map.is_empty account1.borrow_positions = ok false := by
    simp [SdkModels.Map.is_empty, List.isEmpty_eq_false_iff.mpr hdebt]
  unfold ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
  simp only [hauth, (require_positive_amount_iff env params.collateral_amount).mpr hpos,
    hhub1, hhub2, hacc, hdel, ctrl_strat_aeneas.context.Context.new, SdkModels.Vec.new,
    entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, SdkModels.Vec.push_back,
    List.nil_append, List.cons_append, bind_ok]
  rw [hpref, bind_ok, hb, bind_ok, hbranch', bind_ok, hcl]
  simp [hneEmpty, massert]

end

theorem process_repay_debt_with_collateral_close_requires_zero_debt
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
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
  iterate 4 obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  obtain ⟨account, hacc, hok⟩ := bind_eq_ok hok
  iterate 9 obtain ⟨_, _, hok⟩ := bind_eq_ok hok
  obtain ⟨⟨acc1, c2⟩, _, hok⟩ := bind_eq_ok hok
  rw [hcl] at hok; simp only [↓reduceIte] at hok
  obtain ⟨⟨acc2, c3⟩, hcls, hok⟩ := bind_eq_ok hok
  simp only [SdkModels.Map.is_empty, bind_ok] at hcls
  obtain ⟨_, hempty, hwd⟩ := bind_eq_ok hcls
  obtain ⟨⟨accFin, cFin⟩, hfin, _⟩ := bind_eq_ok hok
  exact ⟨account, acc1, c2, acc2, c3, accFin, cFin, hacc,
    List.isEmpty_iff.mp (massert_eq_ok hempty), hwd, hfin⟩

/-- The extracted same-market branch loads the account, passes it to net
settlement, and finalizes that settlement's updated account when close is false. -/
theorem same_market_settlement_finalizes_returned_account
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (params : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.RepayWithCollateralParams)
    (hMarket : params.collateral = params.debt) (hClose : params.close_position = false)
    (h : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
      env caller params = ok ()) :
    ∃ account updated committed : common.types.controller.Account,
      ∃ readCache settledCache finalCache : ctrl_strat_aeneas.context.Context,
      ∃ amount : Std.I128,
      ctrl_strat_aeneas.storage.get_account env params.account_id = ok account ∧
      ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
        env account readCache params.collateral params.collateral_amount
        ctrl_strat_aeneas.events.PositionAction.RpColNet = ok (amount, updated, settledCache) ∧
      ctrl_strat_aeneas.strategies.strategy_finalize
        env params.account_id updated settledCache = ok (committed, finalCache) := by
  unfold ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral at h
  iterate 4 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨account, hAccount, h⟩ := bind_eq_ok h
  iterate 7 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨cache, _, h⟩ := bind_eq_ok h
  obtain ⟨sameMarket, hCmp, h⟩ := bind_eq_ok h
  have hSame := (hub_asset_key_eq_true_iff _ _ sameMarket hCmp).mpr hMarket
  subst sameMarket
  simp only [↓reduceIte] at h
  obtain ⟨⟨updated, settledCache⟩, hBranch, h⟩ := bind_eq_ok h
  obtain ⟨_, _, hBranch⟩ := bind_eq_ok hBranch
  obtain ⟨_, _, hBranch⟩ := bind_eq_ok hBranch
  obtain ⟨⟨amount, account1, cache1⟩, hSettle, hBranch⟩ := bind_eq_ok hBranch
  change ok (account1, cache1) = ok (updated, settledCache) at hBranch
  simp only [ok.injEq, Prod.mk.injEq] at hBranch
  obtain ⟨hAcc, _⟩ := hBranch
  rw [hAcc] at hSettle
  simp only [hClose, Bool.false_eq_true, ↓reduceIte, bind_ok] at h
  obtain ⟨⟨committed, finalCache⟩, hFinalize, _⟩ := bind_eq_ok h
  exact ⟨account, updated, committed, cache, settledCache, finalCache, amount, hAccount, hSettle, hFinalize⟩

theorem net_settle_collateral_against_debt_spec
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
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
        { hub_asset := hub_asset, amount := amount,
          supply_position := { scaled_amount := supply_pos.scaled_amount },
          debt_position := { scaled_amount := debt_pos.scaled_amount } } = ok res ∧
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
  obtain ⟨c1, hc1, h⟩ := bind_eq_ok h; obtain ⟨sup, hsup, h⟩ := bind_eq_ok h
  obtain ⟨deb, hdeb, h⟩ := bind_eq_ok h; obtain ⟨⟨paddr, c2⟩, hpool, h⟩ := bind_eq_ok h
  simp only [hub_asset_key_clone_ok, common.math.fp.Ray.raw, bind_ok] at h
  obtain ⟨res, hres, h⟩ := bind_eq_ok h
  have hmir : common.types.pool.MarketIndexRaw.Insts.CoreCloneClone.clone res.market_index =
      ok res.market_index := by
    cases res.market_index; simp [common.types.pool.MarketIndexRaw.Insts.CoreCloneClone.clone,
      core.clone.impls.CloneI128.clone, lift]
  simp only [common.math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from,
    hmir, bind_ok] at h
  obtain ⟨⟨acc1, c3⟩, hm1, h⟩ := bind_eq_ok h
  obtain ⟨⟨acc2, c4⟩, hm2, hret⟩ := bind_eq_ok h
  simp at hret; obtain ⟨hs1, hs2⟩ := hret; subst hs1; subst hs2
  cases cache4; cases c4
  exact ⟨c1, c2, c3, paddr, sup, deb, res, acc1, hc1, hsup, hdeb, hpool, hres, rfl, hm1, hm2⟩

theorem net_settle_rejects_missing_supply (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (cache c1 : ctrl_strat_aeneas.context.Context)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (hflags : ctrl_strat_aeneas.positions.enforce_spoke_asset_flags env cache
      account.spoke_id hub_asset ctrl_strat_aeneas.positions.FreezePolicy.AllowOnExit = ok c1)
    (hnone : entrypoints_soroban_sdk_aeneas_shim.Map.get account.supply_positions hub_asset = ok none) :
    ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
      env account cache hub_asset amount action = fail .panic := by
  unfold ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
    ctrl_strat_aeneas.positions.get_supply_position_or_panic
  have hnone' : SdkModels.Map.get account.supply_positions hub_asset = ok none := hnone
  simp [hflags, hub_asset_key_clone_ok, hnone', core.option.Option.unwrap_or_else,
    ctrl_strat_aeneas.positions.get_supply_position_or_panic.closure.Insts.CoreOpsFunctionFnOnceTupleAccountPositionRaw.call_once]

theorem net_settle_rejects_missing_debt (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (cache c1 : ctrl_strat_aeneas.context.Context)
    (hub_asset : common.types.pool.HubAssetKey) (amount : Std.I128)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (sup : common.types.pool.AccountPosition)
    (hflags : ctrl_strat_aeneas.positions.enforce_spoke_asset_flags env cache
      account.spoke_id hub_asset ctrl_strat_aeneas.positions.FreezePolicy.AllowOnExit = ok c1)
    (hsup : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account hub_asset = ok sup)
    (hnone : entrypoints_soroban_sdk_aeneas_shim.Map.get account.borrow_positions hub_asset = ok none) :
    ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
      env account cache hub_asset amount action = fail .panic := by
  unfold ctrl_strat_aeneas.strategies.legs.net_settle_collateral_against_debt
    ctrl_strat_aeneas.positions.get_debt_position_or_panic
  have hnone' : SdkModels.Map.get account.borrow_positions hub_asset = ok none := hnone
  simp [hflags, hsup, hub_asset_key_clone_ok, hnone', core.option.Option.unwrap_or_else,
    ctrl_strat_aeneas.positions.get_debt_position_or_panic.closure.Insts.CoreOpsFunctionFnOnceTupleDebtPositionRaw.call_once]

theorem withdraw_and_swap_from_supply_spec (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account account1 : common.types.controller.Account)
    (cache cache1 : ctrl_strat_aeneas.context.Context)
    (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    («from» : common.types.pool.HubAssetKey) (amount out : Std.I128)
    (token_out : entrypoints_soroban_sdk_aeneas_shim.Address) (swap : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (h : ctrl_strat_aeneas.strategies.legs.withdraw_and_swap_from_supply
      env account cache caller «from» amount token_out swap action = ok (out, account1, cache1)) :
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
  obtain ⟨ho1, ho2, _⟩ := hret; subst ho1; subst ho2; cases cache1; cases c1
  refine ⟨sup, act, hsup, hwd, fun heq => ?_, fun hne => ?_⟩
  · subst heq
    have hs := swap_tokens_or_passthrough_same_token env caller «from».asset act swap
    cases hs_eq : swap with
    | nil => rw [hs.1 hs_eq] at ho; exact ⟨rfl, (unwrap_ok_inj ho).symm⟩
    | cons _ _ => rw [hs.2 (by rw [hs_eq]; exact List.cons_ne_nil _ _)] at ho; simp at ho
  · by_cases hpos : 0 < act.val
    · by_cases hsw : swap = []
      · subst hsw
        rw [swap_tokens_or_passthrough_diff_token_rejects_empty_swap env caller «from».asset token_out hne act hpos] at ho
        simp at ho
      · exact ⟨hpos, hsw⟩
    · rw [swap_tokens_or_passthrough_diff_token_rejects_nonpos_amount env caller «from».asset token_out hne act swap (by omega)] at ho
      simp at ho

theorem withdraw_and_swap_from_supply_rejects_nonpos_withdrawn
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account account1 : common.types.controller.Account)
    (cache cache1 : ctrl_strat_aeneas.context.Context)
    (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    («from» : common.types.pool.HubAssetKey) (amount actual_withdrawn : Std.I128)
    (token_out : entrypoints_soroban_sdk_aeneas_shim.Address) (swap : entrypoints_soroban_sdk_aeneas_shim.Bytes)
    (action : ctrl_strat_aeneas.events.PositionAction)
    (sup : common.types.pool.AccountPosition) (hne : «from».asset ≠ token_out)
    (hsup : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account «from» = ok sup)
    (hwd : ctrl_strat_aeneas.strategies.legs.withdraw_collateral_to_controller env account cache
      { hub_asset := «from», amount := amount, position := sup, action := action } =
      ok (actual_withdrawn, account1, cache1))
    (hle : actual_withdrawn.val ≤ 0) :
    ctrl_strat_aeneas.strategies.legs.withdraw_and_swap_from_supply
      env account cache caller «from» amount token_out swap action = fail .assertionFailure := by
  unfold ctrl_strat_aeneas.strategies.legs.withdraw_and_swap_from_supply
  simp [hsup, hwd, swap_tokens_or_passthrough_diff_token_rejects_nonpos_amount
    env caller «from».asset token_out hne actual_withdrawn swap hle]

/-- The extracted production action constructor copies the supply position's
scaled amount into the pool request without changing its market or amount. -/
theorem make_pool_action_supply_scaled
    (position : common.types.pool.AccountPosition) (amount : Std.I128)
    (key : common.types.pool.HubAssetKey) :
    ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition)
      position amount key =
      ok { position := { scaled_amount := position.scaled_amount },
           amount := amount, hub_asset := key } := by
  simp [ctrl_strat_aeneas.positions.make_pool_action,
    common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from,
    common.math.fp.Ray.raw]

/-- The extracted production action constructor copies the debt position's
scaled amount into the pool request without changing its market or amount. -/
theorem make_pool_action_debt_scaled
    (position : common.types.pool.DebtPosition) (amount : Std.I128)
    (key : common.types.pool.HubAssetKey) :
    ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition)
      position amount key =
      ok { position := { scaled_amount := position.scaled_amount },
           amount := amount, hub_asset := key } := by
  simp [ctrl_strat_aeneas.positions.make_pool_action,
    common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition.from,
    common.math.fp.Ray.raw]

/-- A successful supply-position lookup preserves the raw stored share amount
through the extracted raw-to-typed conversion. -/
theorem get_supply_position_scaled_of_raw
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (raw : common.types.pool.AccountPositionRaw)
    (position : common.types.pool.AccountPosition)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.supply_positions key = ok (some raw))
    (hCall : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account key =
      ok position) :
    position.scaled_amount = raw.scaled_amount := by
  unfold ctrl_strat_aeneas.positions.get_supply_position_or_panic at hCall
  simp [hub_asset_key_clone_ok, hGet, core.option.Option.unwrap_or_else,
    common.types.pool.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw.from,
    common.math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from] at hCall
  obtain ⟨_, _, hCall⟩ := bind_eq_ok hCall
  obtain ⟨_, _, hCall⟩ := bind_eq_ok hCall
  obtain ⟨_, _, hCall⟩ := bind_eq_ok hCall
  obtain ⟨_, _, hCall⟩ := bind_eq_ok hCall
  obtain ⟨_, _, hCall⟩ := bind_eq_ok hCall
  obtain ⟨_, _, hCall⟩ := bind_eq_ok hCall
  obtain ⟨_, _, hCall⟩ := bind_eq_ok hCall
  obtain ⟨_, _, hCall⟩ := bind_eq_ok hCall
  simp only [ok.injEq] at hCall
  exact congrArg common.types.pool.AccountPosition.scaled_amount hCall.symm

/-- A successful debt-position lookup preserves the raw stored share amount
through the extracted raw-to-typed conversion. -/
theorem get_debt_position_scaled_of_raw
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (raw : common.types.pool.DebtPositionRaw)
    (position : common.types.pool.DebtPosition)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.borrow_positions key = ok (some raw))
    (hCall : ctrl_strat_aeneas.positions.get_debt_position_or_panic env account key =
      ok position) :
    position.scaled_amount = raw.scaled_amount := by
  unfold ctrl_strat_aeneas.positions.get_debt_position_or_panic at hCall
  simp [hub_asset_key_clone_ok, hGet, core.option.Option.unwrap_or_else,
    common.types.pool.DebtPosition.Insts.CoreConvertFromShared0DebtPositionRaw.from,
    common.math.fp.Ray.from, core.convert.IntoFrom.into, core.convert.FromSame.from] at hCall
  cases hCall
  rfl

/-- Composing the extracted storage lookup, typed conversion, and production
action constructor yields the stored supply share in the pool request. -/
theorem supply_action_uses_stored_raw_share
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (raw : common.types.pool.AccountPositionRaw)
    (position : common.types.pool.AccountPosition)
    (amount : Std.I128) (action : common.types.pool.PoolAction)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.supply_positions key = ok (some raw))
    (hPosition : ctrl_strat_aeneas.positions.get_supply_position_or_panic env account key =
      ok position)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition)
      position amount key = ok action) :
    action.position.scaled_amount = raw.scaled_amount ∧
    action.amount = amount ∧ action.hub_asset = key := by
  rw [make_pool_action_supply_scaled] at hAction
  simp only [ok.injEq] at hAction
  subst action
  exact ⟨get_supply_position_scaled_of_raw env account key raw position hGet hPosition,
    rfl, rfl⟩

/-- The debt action submitted to the pool carries the scaled share read from
the selected account's stored debt map. -/
theorem debt_action_uses_stored_raw_share
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account : common.types.controller.Account)
    (key : common.types.pool.HubAssetKey)
    (raw : common.types.pool.DebtPositionRaw)
    (position : common.types.pool.DebtPosition)
    (amount : Std.I128) (action : common.types.pool.PoolAction)
    (hGet : entrypoints_soroban_sdk_aeneas_shim.Map.get account.borrow_positions key = ok (some raw))
    (hPosition : ctrl_strat_aeneas.positions.get_debt_position_or_panic env account key =
      ok position)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition)
      position amount key = ok action) :
    action.position.scaled_amount = raw.scaled_amount ∧
    action.amount = amount ∧ action.hub_asset = key := by
  rw [make_pool_action_debt_scaled] at hAction
  simp only [ok.injEq] at hAction
  subst action
  exact ⟨get_debt_position_scaled_of_raw env account key raw position hGet hPosition,
    rfl, rfl⟩

/-- Converting a typed supply position back to its controller raw record
retains the exact scaled share. -/
theorem supply_typed_to_raw_preserves_scaled
    (position : common.types.pool.AccountPosition)
    (raw : common.types.pool.AccountPositionRaw)
    (h : common.types.pool.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
      position = ok raw) :
    raw.scaled_amount = position.scaled_amount := by
  unfold common.types.pool.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from at h
  simp only [common.math.fp.Ray.raw, bind_ok] at h
  iterate 8 obtain ⟨_, _, h⟩ := bind_eq_ok h
  simp only [ok.injEq] at h
  cases h
  rfl

/-- Converting a typed debt position back to its controller raw record
retains the exact scaled share. -/
theorem debt_typed_to_raw_preserves_scaled
    (position : common.types.pool.DebtPosition)
    (raw : common.types.pool.DebtPositionRaw)
    (h : common.types.pool.DebtPositionRaw.Insts.CoreConvertFromShared0DebtPosition.from
      position = ok raw) :
    raw.scaled_amount = position.scaled_amount := by
  simp [common.types.pool.DebtPositionRaw.Insts.CoreConvertFromShared0DebtPosition.from,
    common.math.fp.Ray.raw] at h
  cases h
  rfl

theorem supply_action_and_raw_record_same_scaled
    (position : common.types.pool.AccountPosition)
    (amount : Std.I128) (key : common.types.pool.HubAssetKey)
    (action : common.types.pool.PoolAction)
    (raw : common.types.pool.AccountPositionRaw)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0AccountPosition)
      position amount key = ok action)
    (hRaw : common.types.pool.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
      position = ok raw) :
    raw.scaled_amount = action.position.scaled_amount := by
  rw [make_pool_action_supply_scaled] at hAction
  simp only [ok.injEq] at hAction
  subst action
  exact supply_typed_to_raw_preserves_scaled position raw hRaw

theorem debt_action_and_raw_record_same_scaled
    (position : common.types.pool.DebtPosition)
    (amount : Std.I128) (key : common.types.pool.HubAssetKey)
    (action : common.types.pool.PoolAction)
    (raw : common.types.pool.DebtPositionRaw)
    (hAction : ctrl_strat_aeneas.positions.make_pool_action
      (core.convert.IntoFrom
        common.types.pool.ScaledPositionRaw.Insts.CoreConvertFromShared0DebtPosition)
      position amount key = ok action)
    (hRaw : common.types.pool.DebtPositionRaw.Insts.CoreConvertFromShared0DebtPosition.from
      position = ok raw) :
    raw.scaled_amount = action.position.scaled_amount := by
  rw [make_pool_action_debt_scaled] at hAction
  simp only [ok.injEq] at hAction
  subst action
  exact debt_typed_to_raw_preserves_scaled position raw hRaw

theorem write_side_map_empty_routes_to_remove (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : common.types.controller.ControllerKey) {V : Type _} :
    ctrl_strat_aeneas.storage.write_side_map env key
      ([] : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V) =
      entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.remove ⟨0#u64⟩ key := by
  simp [ctrl_strat_aeneas.storage.write_side_map, entrypoints_soroban_sdk_aeneas_shim.Map.is_empty,
    SdkModels.Map.is_empty, entrypoints_soroban_sdk_aeneas_shim.Env.storage,
    entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent]

theorem write_side_map_nonempty_routes_to_set (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : common.types.controller.ControllerKey) {V : Type _}
    (head : common.types.pool.HubAssetKey × V)
    (tail : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V) :
    ctrl_strat_aeneas.storage.write_side_map env key (head :: tail) =
      entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set ⟨0#u64⟩ key (head :: tail) := by
  simp [ctrl_strat_aeneas.storage.write_side_map, entrypoints_soroban_sdk_aeneas_shim.Map.is_empty,
    SdkModels.Map.is_empty, entrypoints_soroban_sdk_aeneas_shim.Env.storage,
    entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent]

theorem set_supply_positions_empty_removes_slot (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account_id : Std.U64) :
    ctrl_strat_aeneas.storage.set_supply_positions env account_id [] =
      entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.remove ⟨0#u64⟩
        (common.types.controller.ControllerKey.SupplyPositions account_id) := by
  exact write_side_map_empty_routes_to_remove env _

theorem set_debt_positions_empty_removes_slot (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account_id : Std.U64) :
    ctrl_strat_aeneas.storage.set_debt_positions env account_id [] =
      entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.remove ⟨0#u64⟩
        (common.types.controller.ControllerKey.BorrowPositions account_id) := by
  exact write_side_map_empty_routes_to_remove env _

theorem set_supply_positions_nonempty_writes_slot (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account_id : Std.U64)
    (head : common.types.pool.HubAssetKey × common.types.pool.AccountPositionRaw)
    (tail : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey common.types.pool.AccountPositionRaw) :
    ctrl_strat_aeneas.storage.set_supply_positions env account_id (head :: tail) =
      entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set ⟨0#u64⟩
        (common.types.controller.ControllerKey.SupplyPositions account_id) (head :: tail) := by
  exact write_side_map_nonempty_routes_to_set env _ head tail

theorem set_debt_positions_nonempty_writes_slot (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account_id : Std.U64)
    (head : common.types.pool.HubAssetKey × common.types.pool.DebtPositionRaw)
    (tail : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey common.types.pool.DebtPositionRaw) :
    ctrl_strat_aeneas.storage.set_debt_positions env account_id (head :: tail) =
      entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set ⟨0#u64⟩
        (common.types.controller.ControllerKey.BorrowPositions account_id) (head :: tail) := by
  exact write_side_map_nonempty_routes_to_set env _ head tail

theorem persist_both_writes (env : entrypoints_soroban_sdk_aeneas_shim.Env) (account_id : Std.U64)
    (account : common.types.controller.Account) (remove_if_empty : Bool)
    (h : ctrl_strat_aeneas.positions.persist_account_positions env account_id account
      .Both remove_if_empty = ok ()) :
    ctrl_strat_aeneas.storage.set_supply_positions env account_id account.supply_positions = ok () ∧
    ctrl_strat_aeneas.storage.set_debt_positions env account_id account.borrow_positions = ok () := by
  unfold ctrl_strat_aeneas.positions.persist_account_positions at h
  simp [core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    ctrl_strat_aeneas.positions.PositionSides.read_discriminant,
    ctrl_strat_aeneas.positions.PositionSides.Insts.CoreCmpPartialEqPositionSides.eq] at h
  obtain ⟨_, hsupply, h⟩ := bind_eq_ok h
  obtain ⟨_, hdebt, _⟩ := bind_eq_ok h
  exact ⟨hsupply, hdebt⟩

/-- The extracted one-sided supply finalizer writes the supply map and renews
the account; the debt-map setter is absent from this branch. -/
theorem persist_supply_routes_one_side (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account_id : Std.U64) (account : common.types.controller.Account)
    (remove_if_empty : Bool) :
    ctrl_strat_aeneas.positions.persist_account_positions env account_id account
      .Supply remove_if_empty =
      (do
        ctrl_strat_aeneas.storage.set_supply_positions env account_id account.supply_positions
        ctrl_strat_aeneas.storage.renew_user_account env account_id
        if remove_if_empty then
          ctrl_strat_aeneas.account.cleanup_account_if_empty env account account_id
        else ok ()) := by
  simp [ctrl_strat_aeneas.positions.persist_account_positions,
    core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    ctrl_strat_aeneas.positions.PositionSides.read_discriminant,
    ctrl_strat_aeneas.positions.PositionSides.Insts.CoreCmpPartialEqPositionSides.eq]

/-- The extracted one-sided debt finalizer writes the debt map and renews the
account; the supply-map setter is absent from this branch. -/
theorem persist_debt_routes_one_side (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account_id : Std.U64) (account : common.types.controller.Account)
    (remove_if_empty : Bool) :
    ctrl_strat_aeneas.positions.persist_account_positions env account_id account
      .Debt remove_if_empty =
      (do
        ctrl_strat_aeneas.storage.set_debt_positions env account_id account.borrow_positions
        ctrl_strat_aeneas.storage.renew_user_account env account_id
        if remove_if_empty then
          ctrl_strat_aeneas.account.cleanup_account_if_empty env account account_id
        else ok ()) := by
  simp [ctrl_strat_aeneas.positions.persist_account_positions,
    core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    ctrl_strat_aeneas.positions.PositionSides.read_discriminant,
    ctrl_strat_aeneas.positions.PositionSides.Insts.CoreCmpPartialEqPositionSides.eq]

/-- A successful supply-side finalizer necessarily completed the raw supply
map setter. The same branch does not invoke the debt-map setter. -/
theorem finalize_supply_writes_returned_map
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (account_id : Std.U64)
    (account : common.types.controller.Account)
    (cache cache2 : ctrl_strat_aeneas.context.Context)
    (remove_if_empty : Bool)
    (h : ctrl_strat_aeneas.positions.finalize_position_flow env account_id account cache
      .Supply remove_if_empty = ok cache2) :
    ctrl_strat_aeneas.storage.set_supply_positions env account_id
      account.supply_positions = ok () := by
  unfold ctrl_strat_aeneas.positions.finalize_position_flow at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hPersist, _⟩ := bind_eq_ok h
  rw [persist_supply_routes_one_side] at hPersist
  obtain ⟨_, hSet, _⟩ := bind_eq_ok hPersist
  exact hSet

/-- A successful debt-side finalizer necessarily completed the raw debt
map setter. The same branch does not invoke the supply-map setter. -/
theorem finalize_debt_writes_returned_map
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (account_id : Std.U64)
    (account : common.types.controller.Account)
    (cache cache2 : ctrl_strat_aeneas.context.Context)
    (remove_if_empty : Bool)
    (h : ctrl_strat_aeneas.positions.finalize_position_flow env account_id account cache
      .Debt remove_if_empty = ok cache2) :
    ctrl_strat_aeneas.storage.set_debt_positions env account_id
      account.borrow_positions = ok () := by
  unfold ctrl_strat_aeneas.positions.finalize_position_flow at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hPersist, _⟩ := bind_eq_ok h
  rw [persist_debt_routes_one_side] at hPersist
  obtain ⟨_, hSet, _⟩ := bind_eq_ok hPersist
  exact hSet

/-- The extracted generic controller updater stores the exact nonzero raw
record at the selected market key. -/
theorem upsert_raw_position_reads_written_value
    {V : Type _}
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key : common.types.pool.HubAssetKey) (value : V) :
    (do
      let updated ← ctrl_strat_aeneas.account.upsert_or_remove_position m key (some value)
      entrypoints_soroban_sdk_aeneas_shim.Map.get updated key) = ok (some value) := by
  simp [ctrl_strat_aeneas.account.upsert_or_remove_position,
    hub_asset_key_clone_ok, entrypoints_soroban_sdk_aeneas_shim.Map.set,
    entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.get_set_same]

/-- The zero-share branch of the extracted generic updater deletes the
selected market entry, whether it was present or absent before. -/
theorem remove_raw_position_reads_none
    {V : Type _}
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key : common.types.pool.HubAssetKey) :
    (do
      let updated ← ctrl_strat_aeneas.account.upsert_or_remove_position m key none
      entrypoints_soroban_sdk_aeneas_shim.Map.get updated key) = ok none := by
  classical
  have hFilter : ((m.filter (fun e => !decide (e.1 = key))).find?
      (fun e => decide (e.1 = key))) = none := by
    induction m with
    | nil => rfl
    | cons hd tl ih =>
      rcases hd with ⟨k, v⟩
      by_cases hk : k = key
      · simp [hk, ih]
      · simp [hk, ih]
  have hAbsent (xs : List (common.types.pool.HubAssetKey × V)) :
      (∀ p ∈ xs, p.1 ≠ key) →
      xs.find? (fun e => decide (e.1 = key)) = none := by
    intro h
    induction xs with
    | nil => rfl
    | cons hd tl ih =>
      rcases hd with ⟨k, v⟩
      have hk : k ≠ key := h (k, v) (by simp)
      simp [hk, ih (by
        intro p hp
        exact h p (by simp [hp]))]
  by_cases h : ∃ x, (key, x) ∈ m
  · simp [ctrl_strat_aeneas.account.upsert_or_remove_position,
      hub_asset_key_clone_ok, entrypoints_soroban_sdk_aeneas_shim.Map.remove,
      entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.remove, h,
      SdkModels.Map.get, hFilter]
  · have hNone : m.find? (fun e => decide (e.1 = key)) = none :=
      hAbsent m (by
        intro p hp heq
        rcases p with ⟨k, v⟩
        simp only at heq
        rw [heq] at hp
        exact h ⟨v, hp⟩)
    simp [ctrl_strat_aeneas.account.upsert_or_remove_position,
      hub_asset_key_clone_ok, entrypoints_soroban_sdk_aeneas_shim.Map.remove,
      entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.remove, h,
      SdkModels.Map.get, hNone]

/-- Updating one raw position preserves every distinct market entry in the
controller's in-memory map. -/
theorem upsert_raw_position_frames_other
    {V : Type _}
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key other : common.types.pool.HubAssetKey) (value : V)
    (hNe : other ≠ key) :
    (do
      let updated ← ctrl_strat_aeneas.account.upsert_or_remove_position m key (some value)
      entrypoints_soroban_sdk_aeneas_shim.Map.get updated other) =
      entrypoints_soroban_sdk_aeneas_shim.Map.get m other := by
  simpa [ctrl_strat_aeneas.account.upsert_or_remove_position,
    hub_asset_key_clone_ok, entrypoints_soroban_sdk_aeneas_shim.Map.set,
    entrypoints_soroban_sdk_aeneas_shim.Map.get] using
    (SdkModels.Map.get_set_ne m key other value hNe)

/-- Removing one raw position also preserves every distinct market entry. -/
theorem remove_raw_position_frames_other
    {V : Type _}
    (m : entrypoints_soroban_sdk_aeneas_shim.Map common.types.pool.HubAssetKey V)
    (key other : common.types.pool.HubAssetKey) (hNe : other ≠ key) :
    (do
      let updated ← ctrl_strat_aeneas.account.upsert_or_remove_position m key none
      entrypoints_soroban_sdk_aeneas_shim.Map.get updated other) =
      entrypoints_soroban_sdk_aeneas_shim.Map.get m other := by
  classical
  have hFilter : ((m.filter (fun e => !decide (e.1 = key))).find?
      (fun e => decide (e.1 = other))) =
      m.find? (fun e => decide (e.1 = other)) := by
    induction m with
    | nil => rfl
    | cons hd tl ih =>
      rcases hd with ⟨k, v⟩
      by_cases hk : k = key
      · subst k
        have hNe' : key ≠ other := Ne.symm hNe
        simp [List.find?, hNe', ih]
      · by_cases hOther : k = other
        · subst k
          simp [List.find?, hk]
        · simp [List.find?, hk, hOther, ih]
  by_cases h : ∃ x, (key, x) ∈ m
  · simp [ctrl_strat_aeneas.account.upsert_or_remove_position,
      hub_asset_key_clone_ok, entrypoints_soroban_sdk_aeneas_shim.Map.remove,
      entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.remove, h,
      SdkModels.Map.get, hFilter]
  · simp [ctrl_strat_aeneas.account.upsert_or_remove_position,
      hub_asset_key_clone_ok, entrypoints_soroban_sdk_aeneas_shim.Map.remove,
      entrypoints_soroban_sdk_aeneas_shim.Map.get, SdkModels.Map.remove, h]

theorem finalize_both_writes (env : entrypoints_soroban_sdk_aeneas_shim.Env) (account_id : Std.U64)
    (account : common.types.controller.Account) (cache cache2 : ctrl_strat_aeneas.context.Context)
    (h : ctrl_strat_aeneas.positions.finalize_position_flow env account_id account cache
      .Both true = ok cache2) :
    ctrl_strat_aeneas.storage.set_supply_positions env account_id account.supply_positions = ok () ∧
    ctrl_strat_aeneas.storage.set_debt_positions env account_id account.borrow_positions = ok () := by
  unfold ctrl_strat_aeneas.positions.finalize_position_flow at h
  obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨_, hpositions, _⟩ := bind_eq_ok h
  exact persist_both_writes env account_id account true hpositions

theorem strategy_finalize_success_requires_solvency (env : entrypoints_soroban_sdk_aeneas_shim.Env) (account_id : Std.U64)
    (account account1 : common.types.controller.Account)
    (cache cache2 : ctrl_strat_aeneas.context.Context) :
    ctrl_strat_aeneas.strategies.strategy_finalize env account_id account cache = ok (account1, cache2) →
      ∃ b cache1, ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache account =
        ok (b, cache1, account1) ∧
        ctrl_strat_aeneas.positions.finalize_position_flow env account_id account1 cache1
          .Both true = ok cache2 := by
  unfold ctrl_strat_aeneas.strategies.strategy_finalize
  intro h
  obtain ⟨⟨b, c1, a1⟩, hsol, h⟩ := bind_eq_ok h
  obtain ⟨c2, hfinal, hret⟩ := bind_eq_ok h
  simp only [ok.injEq, Prod.mk.injEq] at hret
  obtain ⟨ha, hc⟩ := hret
  subst a1
  cases hc
  exact ⟨b, c1, hsol, hfinal⟩

theorem strategy_finalize_success_writes_both (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account_id : Std.U64) (account account1 : common.types.controller.Account)
    (cache cache2 : ctrl_strat_aeneas.context.Context)
    (h : ctrl_strat_aeneas.strategies.strategy_finalize env account_id account cache =
      ok (account1, cache2)) :
    ctrl_strat_aeneas.storage.set_supply_positions env account_id account1.supply_positions = ok () ∧
    ctrl_strat_aeneas.storage.set_debt_positions env account_id account1.borrow_positions = ok () := by
  obtain ⟨_, cache1, _, hfinal⟩ :=
    strategy_finalize_success_requires_solvency env account_id account account1 cache cache2 h
  exact finalize_both_writes env account_id account1 cache1 cache2 hfinal

theorem same_market_settlement_writes_returned_positions
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (params : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.RepayWithCollateralParams)
    (hMarket : params.collateral = params.debt) (hClose : params.close_position = false)
    (h : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
      env caller params = ok ()) :
    ∃ committed : common.types.controller.Account,
      ctrl_strat_aeneas.storage.set_supply_positions env params.account_id committed.supply_positions = ok () ∧
      ctrl_strat_aeneas.storage.set_debt_positions env params.account_id committed.borrow_positions = ok () := by
  obtain ⟨_, updated, committed, _, settledCache, finalCache, _, _, _, hfin⟩ :=
    same_market_settlement_finalizes_returned_account env caller params hMarket hClose h
  exact ⟨committed,
    strategy_finalize_success_writes_both env params.account_id updated committed
      settledCache finalCache hfin⟩

theorem strategy_finalize_fails_of_solvency_fail (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (account_id : Std.U64) (account : common.types.controller.Account)
    (cache : ctrl_strat_aeneas.context.Context) (e : Error)
    (hfail : ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache account = fail e) :
    ctrl_strat_aeneas.strategies.strategy_finalize env account_id account cache = fail e := by
  unfold ctrl_strat_aeneas.strategies.strategy_finalize; simp [hfail]

theorem process_repay_debt_with_collateral_enforces_solvency
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (params : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.RepayWithCollateralParams)
    (h : ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral
      env caller params = ok ()) :
    ∃ account2 cache3 b accountFinal cacheFinal,
      ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache3 account2 =
        ok (b, cacheFinal, accountFinal) := by
  unfold ctrl_strat_aeneas.strategies.repay_debt_with_collateral.process_repay_debt_with_collateral at h
  iterate 16 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨⟨accFin, cFin⟩, hfin, _⟩ := bind_eq_ok h
  obtain ⟨b, cacheFinal, hsol, _⟩ := strategy_finalize_success_requires_solvency env params.account_id _ accFin _ cFin hfin
  exact ⟨_, _, b, accFin, cacheFinal, hsol⟩

theorem process_swap_collateral_enforces_solvency
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (params : ctrl_strat_aeneas.strategies.swap_collateral.SwapCollateralParams)
    (h : ctrl_strat_aeneas.strategies.swap_collateral.process_swap_collateral env caller params = ok ()) :
    ∃ account2 cache4 b accountFinal cacheFinal,
      ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache4 account2 =
        ok (b, cacheFinal, accountFinal) := by
  unfold ctrl_strat_aeneas.strategies.swap_collateral.process_swap_collateral at h
  iterate 21 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨⟨accFin, cFin⟩, hfin, _⟩ := bind_eq_ok h
  obtain ⟨b, cacheFinal, hsol, _⟩ := strategy_finalize_success_requires_solvency env params.account_id _ accFin _ cFin hfin
  exact ⟨_, _, b, accFin, cacheFinal, hsol⟩

theorem process_swap_debt_enforces_solvency
    (env : entrypoints_soroban_sdk_aeneas_shim.Env) (caller : entrypoints_soroban_sdk_aeneas_shim.Address)
    (params : ctrl_strat_aeneas.strategies.swap_debt.SwapDebtParams)
    (h : ctrl_strat_aeneas.strategies.swap_debt.process_swap_debt env caller params = ok ()) :
    ∃ account2 cache3 b accountFinal cacheFinal,
      ctrl_strat_aeneas.positions.enforce_post_pool_solvency env cache3 account2 =
        ok (b, cacheFinal, accountFinal) := by
  unfold ctrl_strat_aeneas.strategies.swap_debt.process_swap_debt at h
  iterate 18 obtain ⟨_, _, h⟩ := bind_eq_ok h
  obtain ⟨⟨accFin, cFin⟩, hfin, _⟩ := bind_eq_ok h
  obtain ⟨b, cacheFinal, hsol, _⟩ := strategy_finalize_success_requires_solvency env params.account_id _ accFin _ cFin hfin
  exact ⟨_, _, b, accFin, cacheFinal, hsol⟩

end EntrypointsAeneas.Proofs.PaymentsAndLegs
