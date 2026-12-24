import SorobanLeanAeneas.Tactics
import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.Validate

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec controller_aeneas
open SorobanLeanAeneas.Tactics

set_option maxRecDepth 20000
set_option maxHeartbeats 4000000

namespace ControllerAeneas.Proofs

theorem require_positive_amount_ok_iff (env : Env) (amount : Std.I128) :
    validation.require_positive_amount env amount = ok () ↔ 0 < amount.val := by
  unfold validation.require_positive_amount
  by_cases h : 0 < amount.val <;> simp [massert, IScalar.lt_equiv, h] <;> omega

theorem require_positive_amount_nonpos_fail (env : Env) (amount : Std.I128) (h : amount.val ≤ 0) :
    ∀ r, validation.require_positive_amount env amount ≠ ok r :=
  fun _ hr => absurd ((require_positive_amount_ok_iff env amount).mp hr) (by omega)

theorem require_positive_amount_zero_fail (env : Env) :
    ∀ r, validation.require_positive_amount env 0#i128 ≠ ok r :=
  require_positive_amount_nonpos_fail env 0#i128 (by decide)

theorem require_positive_amount_i128_min_fail (env : Env) (amount : Std.I128)
    (hmin : amount.val = -2^127) :
    ∀ r, validation.require_positive_amount env amount ≠ ok r :=
  require_positive_amount_nonpos_fail env amount (by omega)

theorem require_non_empty_payments_nil_fail {T : Type _} (env : Env) :
    ∀ r, validation.require_non_empty_payments env ([] : controller_soroban_sdk_aeneas_shim.Vec T) ≠ ok r := by
  intro r hr
  simp [validation.require_non_empty_payments, controller_soroban_sdk_aeneas_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty, massert, Result.fail_eq_vis] at hr

theorem aggregate_payment_amount_nonpos_fail (env : Env) (previous : Option Std.I128)
    (amount : Std.I128) (h : amount.val ≤ 0) :
    ∀ r, payment_legs.aggregate_payment_amount env previous amount ≠ ok r := by
  intro r hr; unfold payment_legs.aggregate_payment_amount at hr; aeneas_unwrap
  exact require_positive_amount_nonpos_fail env amount h _ ‹_›

private theorem aggregate_payment_amount_checked_add_helper (env : Env)
    (prevVal amount r : Std.I128)
    (h : core.option.Option.unwrap_or_else
        payment_legs.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128
        (I128.checked_add prevVal amount) env = ok r) :
    r.val = prevVal.val + amount.val ∧ FitsI128 (prevVal.val + amount.val) := by
  have hv := SorobanLeanAeneas.ResultLemmas.unwrap_or_else_checked_add_eq_ok
    (fun _ => rfl)
    (fun _ => by simp [core.option.Option.unwrap_or_else,
      payment_legs.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once,
      Result.fail_eq_vis]) h
  have hb := SorobanLeanAeneas.ResultLemmas.i128_bounds r
  exact ⟨hv, by omega, by omega⟩

theorem aggregate_payment_amount_ok_spec (env : Env) (previous : Option Std.I128)
    (amount next : Std.I128)
    (h : payment_legs.aggregate_payment_amount env previous amount = ok next) :
    0 < amount.val ∧
    next.val = (previous.map (·.val)).getD 0 + amount.val ∧
    FitsI128 ((previous.map (·.val)).getD 0 + amount.val) := by
  unfold payment_legs.aggregate_payment_amount at h
  obtain ⟨_, hPos, h⟩ := pl_bind_ok h
  have hPosVal := (require_positive_amount_ok_iff env amount).mp hPos
  cases previous <;> simp only [core.option.Option.unwrap_or, lift, bind_ok] at h <;>
    obtain ⟨hEq, hFit⟩ := aggregate_payment_amount_checked_add_helper env _ amount next h <;>
    exact ⟨hPosVal, by simpa using hEq, by simpa using hFit⟩

theorem aggregate_payment_amount_overflow_fail (env : Env) (previous : Option Std.I128)
    (amount : Std.I128)
    (hOverflow : ¬ FitsI128 ((previous.map (·.val)).getD 0 + amount.val)) :
    ∀ r, payment_legs.aggregate_payment_amount env previous amount ≠ ok r :=
  fun _ hr => hOverflow (aggregate_payment_amount_ok_spec env previous amount _ hr).2.2

section Aggregation

open Classical

private theorem find_map_upd_ne {K V : Type} (l : List (K × V)) (k k' : K) (v : V) (hne : k' ≠ k) :
    (l.map (fun e => if e.1 = k then (k, v) else e)).find? (fun e => decide (e.1 = k')) =
      l.find? (fun e => decide (e.1 = k')) := by
  induction l with
  | nil => rfl
  | cons y ys ih =>
    simp only [List.map_cons, List.find?_cons]
    by_cases hyk : y.1 = k
    · simp [hyk, Ne.symm hne, ih]
    · simp only [hyk, ↓reduceIte]; cases decide (y.1 = k') <;> simp [ih]

theorem mapLookup_set {K V : Type} (m : controller_soroban_sdk_aeneas_shim.Map K V) (k k' : K) (v : V)
    (m' : controller_soroban_sdk_aeneas_shim.Map K V)
    (hSet : controller_soroban_sdk_aeneas_shim.Map.set m k v = ok m') :
    mapLookup m' k' = if k' = k then some v else mapLookup m k' := by
  unfold controller_soroban_sdk_aeneas_shim.Map.set at hSet
  split at hSet <;> rename_i hAny <;> simp only [ok.injEq] at hSet <;> subst hSet <;> unfold mapLookup
  · by_cases hk'k : k' = k
    · subst hk'k
      induction m with
      | nil => simp at hAny
      | cons x xs ih =>
        simp only [List.any_cons, decide_eq_true_eq, Bool.or_eq_true] at hAny
        by_cases hxk : x.1 = k'
        · simp [hxk]
        · have := ih (hAny.resolve_left hxk)
          simp only [List.map_cons, List.find?_cons, hxk, ↓reduceIte, decide_false] at this ⊢
          exact this
    · simp [hk'k, find_map_upd_ne m k k' v hk'k]
  · have hNone : m.find? (fun e => decide (e.1 = k)) = none :=
      List.find?_eq_none.mpr fun e he hd => hAny (List.any_eq_true.mpr ⟨e, he, hd⟩)
    rw [List.find?_append]
    by_cases hk'k : k' = k
    · subst hk'k; simp [hNone]
    · simp only [hk'k, ↓reduceIte]; cases m.find? (fun e => decide (e.1 = k')) <;> simp [Ne.symm hk'k]

private theorem aggregate_loop0_cons (env : Env) (p : types.HubAssetKey × Std.I128)
    (rest : List (types.HubAssetKey × Std.I128)) (order : controller_soroban_sdk_aeneas_shim.Vec types.HubAssetKey)
    (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128) :
    payment_legs.aggregate_positive_payments_loop0 (p :: rest) env order totals = (do
      let previous ← controller_soroban_sdk_aeneas_shim.Map.get totals p.1
      let next ← payment_legs.aggregate_payment_amount env previous p.2
      let order1 ← if core.option.Option.is_none previous
        then controller_soroban_sdk_aeneas_shim.Vec.push_back order p.1 else ok order
      let totals1 ← controller_soroban_sdk_aeneas_shim.Map.set totals p.1 next
      payment_legs.aggregate_positive_payments_loop0 rest env order1 totals1) := by
  rcases p with ⟨hub_asset, amount⟩
  conv => lhs; unfold payment_legs.aggregate_positive_payments_loop0; rw [loop]
  dsimp only; rw [payment_legs.aggregate_positive_payments_loop0.body]
  simp [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    types.HubAssetKey.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneU32.clone,
    controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, Std.bind_assoc]
  rfl

private theorem aggregate_loop0_nil (env : Env) (order : controller_soroban_sdk_aeneas_shim.Vec types.HubAssetKey)
    (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128) :
    payment_legs.aggregate_positive_payments_loop0 [] env order totals = ok (order, totals) := by
  unfold payment_legs.aggregate_positive_payments_loop0; rw [loop]
  simp [payment_legs.aggregate_positive_payments_loop0.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]

noncomputable def keyPaymentSum (ps : List (types.HubAssetKey × Std.I128)) (k : types.HubAssetKey) : Int :=
  ((ps.filter (fun p => decide (p.1 = k))).map (fun p => p.2.val)).sum

theorem keyPaymentSum_cons (p : types.HubAssetKey × Std.I128)
    (rest : List (types.HubAssetKey × Std.I128)) (k : types.HubAssetKey) :
    keyPaymentSum (p :: rest) k = (if p.1 = k then p.2.val else 0) + keyPaymentSum rest k := by
  unfold keyPaymentSum; by_cases h : p.1 = k <;> simp [h]

private noncomputable def lkVal (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128)
    (k : types.HubAssetKey) : Int :=
  match mapLookup totals k with | some v => v.val | none => 0

private theorem loop0_val_inv (env : Env) :
    ∀ (ps : List (types.HubAssetKey × Std.I128)) (order : List types.HubAssetKey)
      (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128) {r},
      payment_legs.aggregate_positive_payments_loop0 ps env order totals = ok r →
      (∀ p ∈ ps, 0 < p.2.val) ∧ (∀ k, lkVal r.2 k = lkVal totals k + keyPaymentSum ps k) := by
  intro ps; induction ps with
  | nil =>
    intro order totals r hr; rw [aggregate_loop0_nil, ok.injEq] at hr; subst hr
    exact ⟨by simp, fun _ => by simp [keyPaymentSum]⟩
  | cons p rest ih =>
    intro order totals r hr; rw [aggregate_loop0_cons] at hr
    obtain ⟨prev, hprev, hr⟩ := pl_bind_ok hr
    rw [map_get_eq, ok.injEq] at hprev; subst hprev
    obtain ⟨next, hnext, hr⟩ := pl_bind_ok hr
    obtain ⟨hP2Pos, hNextVal, _⟩ := aggregate_payment_amount_ok_spec env (mapLookup totals p.1) p.2 next hnext
    obtain ⟨order1, _, hr⟩ := pl_bind_ok hr
    obtain ⟨totals1, hTot1, hr⟩ := pl_bind_ok hr
    obtain ⟨hRestPos, hSum'⟩ := ih order1 totals1 hr
    refine ⟨List.forall_mem_cons.mpr ⟨hP2Pos, hRestPos⟩, fun k => ?_⟩
    rw [hSum' k, lkVal, mapLookup_set totals p.1 k next totals1 hTot1, keyPaymentSum_cons]
    by_cases hEq : k = p.1
    · subst hEq; simp only [↓reduceIte, hNextVal, lkVal]; cases mapLookup totals p.1 <;> (simp; try ring)
    · simp [hEq, Ne.symm hEq, lkVal]

theorem aggregate_loop0_nonpos_fail (env : Env) :
    ∀ (ps : List (types.HubAssetKey × Std.I128))
      (order : controller_soroban_sdk_aeneas_shim.Vec types.HubAssetKey)
      (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128),
      (∃ p ∈ ps, p.2.val ≤ 0) →
      ∀ r, payment_legs.aggregate_positive_payments_loop0 ps env order totals ≠ ok r :=
  fun _ _ _ ⟨q, hq, hqle⟩ _ hr => absurd ((loop0_val_inv env _ _ _ hr).1 q hq) (by omega)

theorem aggregate_loop0_overflow_fail (env : Env) :
    ∀ (ps : List (types.HubAssetKey × Std.I128))
      (order : controller_soroban_sdk_aeneas_shim.Vec types.HubAssetKey)
      (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128),
      (∀ k v, mapLookup totals k = some v → 0 < v.val) →
      (∃ k, (match mapLookup totals k with | some v => v.val | none => 0) + keyPaymentSum ps k ≥ 2^127) →
      ∀ r, payment_legs.aggregate_positive_payments_loop0 ps env order totals ≠ ok r := by
  intro ps order totals _ ⟨k, hk⟩ r hr
  have hSum := (loop0_val_inv env ps order totals hr).2 k
  change lkVal totals k + keyPaymentSum ps k ≥ 2^127 at hk
  rw [← hSum] at hk; unfold lkVal at hk
  cases hLk : mapLookup r.2 k with
  | none => rw [hLk] at hk; norm_num at hk
  | some v => rw [hLk] at hk; dsimp only at hk; have := SorobanLeanAeneas.ResultLemmas.i128_bounds v; omega

theorem aggregate_positive_payments_nil_fail (env : Env) :
    ∀ r, payment_legs.aggregate_positive_payments env [] ≠ ok r := by
  intro r hr; unfold payment_legs.aggregate_positive_payments at hr; aeneas_unwrap
  exact require_non_empty_payments_nil_fail env _ ‹_›

theorem aggregate_positive_payments_nonpos_fail (env : Env)
    (payments : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (h : ∃ p ∈ (payments : List _), p.2.val ≤ 0) :
    ∀ r, payment_legs.aggregate_positive_payments env payments ≠ ok r := by
  intro r hr; unfold payment_legs.aggregate_positive_payments at hr; aeneas_unwrap
  simp only [ControllerShared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, SorobanLeanAeneas.SdkModels.Vec.iter] at *
  aeneas_unwrap; exact aggregate_loop0_nonpos_fail env payments _ _ h _ ‹_›

theorem aggregate_positive_payments_i128_min_fail (env : Env)
    (payments : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (hmin : ∃ p ∈ (payments : List _), p.2.val = -2^127) :
    ∀ r, payment_legs.aggregate_positive_payments env payments ≠ ok r :=
  aggregate_positive_payments_nonpos_fail env payments (let ⟨p, hp, hv⟩ := hmin; ⟨p, hp, by omega⟩)

theorem aggregate_positive_payments_overflow_fail (env : Env)
    (payments : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (hOverflow : ∃ k, keyPaymentSum payments k ≥ 2^127) :
    ∀ r, payment_legs.aggregate_positive_payments env payments ≠ ok r := by
  intro r hr; unfold payment_legs.aggregate_positive_payments at hr; aeneas_unwrap
  simp only [controller_soroban_sdk_aeneas_shim.Map.new, SorobanLeanAeneas.SdkModels.Map.new,
    ControllerShared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, SorobanLeanAeneas.SdkModels.Vec.iter] at *
  aeneas_unwrap
  obtain ⟨k, hk⟩ := hOverflow
  exact aggregate_loop0_overflow_fail env payments _ [] (fun _ _ hm => by simp [mapLookup] at hm)
    ⟨k, by simpa [mapLookup] using hk⟩ _ ‹_›

private theorem aggregate_loop1_cons (env : Env)
    (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128)
    (k : types.HubAssetKey) (rest : List types.HubAssetKey)
    (res : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) :
    payment_legs.aggregate_positive_payments_loop1 (k :: rest) env totals res = (do
      let o ← controller_soroban_sdk_aeneas_shim.Map.get totals k
      let amount ← validation.expect_invariant env o
      let res1 ← controller_soroban_sdk_aeneas_shim.Vec.push_back res (k, amount)
      payment_legs.aggregate_positive_payments_loop1 rest env totals res1) := by
  conv => lhs; unfold payment_legs.aggregate_positive_payments_loop1; rw [loop]
  dsimp only; rw [payment_legs.aggregate_positive_payments_loop1.body]
  simp [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    types.HubAssetKey.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneU32.clone,
    controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone, Std.bind_assoc]
  rfl

private theorem aggregate_loop1_nil (env : Env)
    (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128)
    (res : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) :
    payment_legs.aggregate_positive_payments_loop1 [] env totals res = ok res := by
  unfold payment_legs.aggregate_positive_payments_loop1; rw [loop]
  simp [payment_legs.aggregate_positive_payments_loop1.body,
    controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next]

private theorem aggregate_loop0_ok_inv (env : Env) :
    ∀ (ps : List (types.HubAssetKey × Std.I128))
      (order order' : List types.HubAssetKey)
      (totals totals' : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128),
      order.Nodup → (∀ k, k ∈ order ↔ (mapLookup totals k).isSome) →
      (∀ k v, mapLookup totals k = some v → 0 < v.val) →
      payment_legs.aggregate_positive_payments_loop0 ps env order totals = ok (order', totals') →
      order'.Nodup ∧ (∀ k, k ∈ order' ↔ (mapLookup totals' k).isSome) ∧
      (∀ k v, mapLookup totals' k = some v → 0 < v.val) := by
  intro ps; induction ps with
  | nil =>
    intro order order' totals totals' hNod hMem hPos hLoop
    rw [aggregate_loop0_nil, ok.injEq, Prod.mk.injEq] at hLoop; obtain ⟨rfl, rfl⟩ := hLoop
    exact ⟨hNod, hMem, hPos⟩
  | cons p rest ih =>
    intro order order' totals totals' hNod hMem hPos hLoop
    rw [aggregate_loop0_cons] at hLoop
    obtain ⟨prev, hprev, hLoop⟩ := pl_bind_ok hLoop
    rw [map_get_eq, ok.injEq] at hprev; subst hprev
    obtain ⟨next, hnext, hLoop⟩ := pl_bind_ok hLoop
    obtain ⟨hP2Pos, hNextVal, _⟩ := aggregate_payment_amount_ok_spec env (mapLookup totals p.1) p.2 next hnext
    obtain ⟨order1, hOrd1, hLoop⟩ := pl_bind_ok hLoop
    obtain ⟨totals1, hTot1, hLoop⟩ := pl_bind_ok hLoop
    have hOrdMem : order1.Nodup ∧ ∀ k, k ∈ order1 ↔ (mapLookup totals1 k).isSome := by
      cases hLk : mapLookup totals p.1 with
      | none =>
        simp only [show core.option.Option.is_none (mapLookup totals p.1) = true by simp [hLk],
          ↓reduceIte, controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back, ok.injEq] at hOrd1
        subst hOrd1; refine ⟨?_, fun k => ?_⟩
        · rw [List.nodup_append]; refine ⟨hNod, List.nodup_singleton _, fun x hx y hy => ?_⟩
          simp only [List.mem_singleton] at hy; subst hy
          intro hxy; have hSome := (hMem x).mp hx; rw [hxy, hLk] at hSome; simp at hSome
        · rw [mapLookup_set totals p.1 k next totals1 hTot1]; by_cases hEq : k = p.1 <;> simp [hEq, hMem k]
      | some _ =>
        simp only [show core.option.Option.is_none (mapLookup totals p.1) = false by simp [hLk],
          Bool.false_eq_true, ↓reduceIte, ok.injEq] at hOrd1
        subst hOrd1; refine ⟨hNod, fun k => ?_⟩
        rw [mapLookup_set totals p.1 k next totals1 hTot1]
        by_cases hEq : k = p.1
        · subst hEq; simp [(hMem p.1).mpr (by simp [hLk])]
        · simp [hEq, hMem k]
    have hPos1 : ∀ k v, mapLookup totals1 k = some v → 0 < v.val := fun k v hk => by
      rw [mapLookup_set totals p.1 k next totals1 hTot1] at hk
      split at hk
      · simp only [Option.some.injEq] at hk; subst hk; rw [hNextVal]
        cases hLk : mapLookup totals p.1 with
        | none => simpa using hP2Pos
        | some w => have := hPos p.1 w hLk; simp; omega
      · exact hPos k v hk
    exact ih order1 order' totals1 totals' hOrdMem.1 hOrdMem.2 hPos1 hLoop

private theorem aggregate_loop1_ok_inv (env : Env)
    (totals : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128) :
    ∀ (ks : List types.HubAssetKey) (res res' : List (types.HubAssetKey × Std.I128)),
      (∀ k ∈ ks, (mapLookup totals k).isSome) →
      payment_legs.aggregate_positive_payments_loop1 ks env totals res = ok res' →
      ∃ tail, res' = res ++ tail ∧ tail.map Prod.fst = ks ∧
        (∀ q ∈ tail, mapLookup totals q.1 = some q.2) := by
  intro ks; induction ks with
  | nil =>
    intro res res' _ hLoop; rw [aggregate_loop1_nil, ok.injEq] at hLoop; subst hLoop
    exact ⟨[], by simp, rfl, by simp⟩
  | cons k rest ih =>
    intro res res' hSome hLoop; rw [aggregate_loop1_cons] at hLoop
    obtain ⟨o, ho, hLoop⟩ := pl_bind_ok hLoop; rw [map_get_eq, ok.injEq] at ho; subst ho
    obtain ⟨amt, hamt, hLoop⟩ := pl_bind_ok hLoop
    have hAmtEq : mapLookup totals k = some amt := by
      cases hLk : mapLookup totals k with
      | none => simp [hLk, validation.expect_invariant, core.option.Option.unwrap_or_else,
          validation.expect_invariant.closure.Insts.CoreOpsFunctionFnOnceTupleT.call_once,
          Result.fail_eq_vis] at hamt
      | some v => simp [hLk, validation.expect_invariant, core.option.Option.unwrap_or_else] at hamt; subst hamt; rfl
    obtain ⟨res1, hres1, hLoop⟩ := pl_bind_ok hLoop
    simp only [controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back, ok.injEq] at hres1; subst hres1
    obtain ⟨tail, hTailEq, hMap, hMem⟩ :=
      ih (res ++ [(k, amt)]) res' (fun x hx => hSome x (by simp [hx])) hLoop
    exact ⟨(k, amt) :: tail, by simp [hTailEq], by simp [hMap],
      List.forall_mem_cons.mpr ⟨hAmtEq, hMem⟩⟩

private theorem nodup_filter_eq_singleton {l : List (types.HubAssetKey × Std.I128)}
    (hNod : (l.map Prod.fst).Nodup) {k : types.HubAssetKey} {v : Std.I128} (hMem : (k, v) ∈ l) :
    l.filter (fun p => decide (p.1 = k)) = [(k, v)] := by
  induction l with
  | nil => simp at hMem
  | cons hd tl ih =>
    rw [List.map_cons, List.nodup_cons] at hNod
    rcases List.mem_cons.mp hMem with rfl | htl
    · have hNil : tl.filter (fun p => decide (p.1 = k)) = [] :=
        List.filter_eq_nil_iff.mpr fun y hy hEq => hNod.1 (List.mem_map.mpr ⟨y, hy, of_decide_eq_true hEq⟩)
      simp [hNil]
    · simp [show hd.1 ≠ k from fun h => hNod.1 (h ▸ List.mem_map_of_mem htl), ih hNod.2 htl]

theorem aggregate_positive_payments_ok_spec (env : Env)
    (payments : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (res : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (h : payment_legs.aggregate_positive_payments env payments = ok res) :
    (payments : List _) ≠ [] ∧ (res : List _) ≠ [] ∧
    (∀ p ∈ (payments : List _), 0 < p.2.val) ∧
    (∀ q ∈ (res : List _), 0 < q.2.val) ∧
    ((res : List _).map Prod.fst).Nodup ∧
    (∀ k, keyPaymentSum res k = keyPaymentSum payments k) := by
  have hNe : (payments : List _) ≠ [] := fun hNil =>
    aggregate_positive_payments_nil_fail env res (hNil ▸ h)
  unfold payment_legs.aggregate_positive_payments at h
  obtain ⟨_, _, h⟩ := pl_bind_ok h
  obtain ⟨order, hord0, h⟩ := pl_bind_ok h
  obtain ⟨totals, htot0, h⟩ := pl_bind_ok h
  obtain ⟨iter, hiter, h⟩ := pl_bind_ok h
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new, controller_soroban_sdk_aeneas_shim.Map.new, SorobanLeanAeneas.SdkModels.Map.new,
    ControllerShared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, SorobanLeanAeneas.SdkModels.Vec.iter, ok.injEq] at hord0 htot0 hiter
  subst hord0 htot0 hiter
  obtain ⟨⟨order1, totals1⟩, hloop0, h⟩ := pl_bind_ok h
  obtain ⟨res0, hres0, h⟩ := pl_bind_ok h
  obtain ⟨iter1, hiter1, h⟩ := pl_bind_ok h
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new,
    controller_soroban_sdk_aeneas_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, SorobanLeanAeneas.SdkModels.Vec.iter, ok.injEq] at hres0 hiter1
  subst hres0 hiter1
  obtain ⟨hInPos, hSum⟩ := loop0_val_inv env payments [] [] hloop0
  obtain ⟨hNod, hMem, hPos⟩ := aggregate_loop0_ok_inv env payments [] order1 [] totals1
    List.nodup_nil (by simp [mapLookup]) (fun _ _ hm => by simp [mapLookup] at hm) hloop0
  obtain ⟨tail, hTailEq, hMap, hLk⟩ := aggregate_loop1_ok_inv env totals1 order1 [] res
    (fun k hk => (hMem k).mp hk) h
  simp only [List.nil_append] at hTailEq; subst hTailEq
  have hResNod : ((res : List _).map Prod.fst).Nodup := hMap.symm ▸ hNod
  have hSumCons : ∀ k, keyPaymentSum res k = keyPaymentSum payments k := fun k => by
    have hK := hSum k
    simp only [lkVal, show mapLookup ([] : controller_soroban_sdk_aeneas_shim.Map types.HubAssetKey Std.I128) k = none from rfl,
      zero_add] at hK
    rw [← hK]
    by_cases hkMem : k ∈ order1
    · have hSome := (hMem k).mp hkMem
      cases hVal : mapLookup totals1 k with
      | none => simp [hVal] at hSome
      | some v =>
        have hInRes : (k, v) ∈ (res : List _) := by
          rw [← hMap] at hkMem; obtain ⟨q, hq, hqk⟩ := List.mem_map.mp hkMem
          have hql := hLk q hq; rw [hqk, hVal, Option.some.injEq] at hql
          rcases q with ⟨qk, qv⟩; simp only at hqk hql; subst hqk hql; exact hq
        simp [keyPaymentSum, nodup_filter_eq_singleton hResNod hInRes]
    · have hNotInRes : k ∉ (res : List _).map Prod.fst := by rw [hMap]; exact hkMem
      have hFiltNil : (res : List _).filter (fun p => decide (p.1 = k)) = [] := by
        rw [List.filter_eq_nil_iff]; intro y hy hEq; simp only [decide_eq_true_eq] at hEq
        exact hNotInRes (List.mem_map.mpr ⟨y, hy, hEq⟩)
      have hNone : mapLookup totals1 k = none := by
        cases hVal : mapLookup totals1 k with
        | none => rfl
        | some _ => exact absurd ((hMem k).mpr (by simp [hVal])) hkMem
      simp [keyPaymentSum, hFiltNil, hNone]
  have hResNe : (res : List _) ≠ [] := fun hNil => by
    obtain ⟨p0, hp0⟩ := List.exists_mem_of_ne_nil payments hNe
    have hSumPos : 0 < keyPaymentSum payments p0.1 := by
      have hnn : ∀ x ∈ ((payments : List _).filter (fun p => decide (p.1 = p0.1))).map (fun p => p.2.val), 0 ≤ x := by
        simp only [List.mem_map, List.mem_filter, decide_eq_true_eq]
        rintro _ ⟨q, ⟨hq, _⟩, rfl⟩; exact (hInPos q hq).le
      have hle := List.single_le_sum hnn p0.2.val (List.mem_map.mpr ⟨p0, List.mem_filter.mpr ⟨hp0, by simp⟩, rfl⟩)
      unfold keyPaymentSum; linarith [hInPos p0 hp0]
    have hEq := hSumCons p0.1; rw [hNil] at hEq
    have h0 : keyPaymentSum ([] : List (types.HubAssetKey × Std.I128)) p0.1 = 0 := by simp [keyPaymentSum]
    linarith
  exact ⟨hNe, hResNe, hInPos, fun q hq => hPos q.1 q.2 (hLk q hq), hResNod, hSumCons⟩

private theorem calc_repay_agg_fail (env : Env)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (acc : types.Account) (refunds : controller_soroban_sdk_aeneas_shim.Vec types.PaymentTuple)
    (ctx : context.Context) (hFail : ∀ m, payment_legs.aggregate_positive_payments env raw ≠ ok m) :
    ∀ r, positions.liquidation.math.calculate_repayment_amounts env raw acc refunds ctx ≠ ok r := by
  intro r hr; unfold positions.liquidation.math.calculate_repayment_amounts at hr
  aeneas_unwrap; exact hFail _ ‹_›

private theorem norm_repay_agg_fail (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) (ctx : context.Context)
    (hFail : ∀ m, payment_legs.aggregate_positive_payments env raw ≠ ok m) :
    ∀ r, positions.liquidation.math.normalize_repayment_plan env acc raw snap bb curve ctx ≠ ok r := by
  intro r hr; unfold positions.liquidation.math.normalize_repayment_plan at hr
  aeneas_unwrap; exact calc_repay_agg_fail env raw acc _ ctx hFail _ ‹_›

private theorem build_plan_agg_fail (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (ctx : context.Context)
    (hFail : ∀ m, payment_legs.aggregate_positive_payments env raw ≠ ok m) :
    ∀ r, positions.liquidation.plan.build_liquidation_plan env acc raw ctx ≠ ok r := by
  intro r hr; unfold positions.liquidation.plan.build_liquidation_plan at hr
  iterate 10 (obtain ⟨_, _, hr⟩ := pl_bind_ok hr)
  obtain ⟨resNorm, hNorm, _⟩ := pl_bind_ok hr
  exact norm_repay_agg_fail env acc raw _ _ _ _ hFail resNorm hNorm

private theorem raw_empty_or_nonpos_agg_fail (env : Env)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (h : (raw : List _) = [] ∨ ∃ p ∈ (raw : List _), p.2.val ≤ 0) :
    ∀ m, payment_legs.aggregate_positive_payments env raw ≠ ok m :=
  h.elim (fun hNil => hNil ▸ aggregate_positive_payments_nil_fail env)
    (aggregate_positive_payments_nonpos_fail env raw)

theorem calculate_repayment_amounts_empty_or_nonpos_fail (env : Env)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (acc : types.Account) (refunds : controller_soroban_sdk_aeneas_shim.Vec types.PaymentTuple)
    (ctx : context.Context) (h : (raw : List _) = [] ∨ ∃ p ∈ (raw : List _), p.2.val ≤ 0) :
    ∀ r, positions.liquidation.math.calculate_repayment_amounts env raw acc refunds ctx ≠ ok r :=
  calc_repay_agg_fail env raw acc refunds ctx (raw_empty_or_nonpos_agg_fail env raw h)

theorem calculate_repayment_amounts_overflow_fail (env : Env)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (acc : types.Account) (refunds : controller_soroban_sdk_aeneas_shim.Vec types.PaymentTuple)
    (ctx : context.Context) (h : ∃ k, keyPaymentSum raw k ≥ 2^127) :
    ∀ r, positions.liquidation.math.calculate_repayment_amounts env raw acc refunds ctx ≠ ok r :=
  calc_repay_agg_fail env raw acc refunds ctx (aggregate_positive_payments_overflow_fail env raw h)

theorem normalize_repayment_plan_empty_or_nonpos_fail (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) (ctx : context.Context)
    (h : (raw : List _) = [] ∨ ∃ p ∈ (raw : List _), p.2.val ≤ 0) :
    ∀ r, positions.liquidation.math.normalize_repayment_plan env acc raw snap bb curve ctx ≠ ok r :=
  norm_repay_agg_fail env acc raw snap bb curve ctx (raw_empty_or_nonpos_agg_fail env raw h)

theorem normalize_repayment_plan_overflow_fail (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128))
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) (ctx : context.Context)
    (h : ∃ k, keyPaymentSum raw k ≥ 2^127) :
    ∀ r, positions.liquidation.math.normalize_repayment_plan env acc raw snap bb curve ctx ≠ ok r :=
  norm_repay_agg_fail env acc raw snap bb curve ctx (aggregate_positive_payments_overflow_fail env raw h)

theorem build_liquidation_plan_empty_debt_fail (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (ctx : context.Context)
    (hEmpty : (acc.borrow_positions : List _) = []) :
    ∀ r, positions.liquidation.plan.build_liquidation_plan env acc raw ctx ≠ ok r := by
  intro r hr; unfold positions.liquidation.plan.build_liquidation_plan at hr
  simp [controller_soroban_sdk_aeneas_shim.Map.is_empty, SorobanLeanAeneas.SdkModels.Map.is_empty, hEmpty, massert, Result.fail_eq_vis] at hr

theorem build_liquidation_plan_empty_or_nonpos_fail (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (ctx : context.Context)
    (h : (raw : List _) = [] ∨ ∃ p ∈ (raw : List _), p.2.val ≤ 0) :
    ∀ r, positions.liquidation.plan.build_liquidation_plan env acc raw ctx ≠ ok r :=
  build_plan_agg_fail env acc raw ctx (raw_empty_or_nonpos_agg_fail env raw h)

theorem build_liquidation_plan_overflow_fail (env : Env) (acc : types.Account)
    (raw : controller_soroban_sdk_aeneas_shim.Vec (types.HubAssetKey × Std.I128)) (ctx : context.Context)
    (h : ∃ k, keyPaymentSum raw k ≥ 2^127) :
    ∀ r, positions.liquidation.plan.build_liquidation_plan env acc raw ctx ≠ ok r :=
  build_plan_agg_fail env acc raw ctx (aggregate_positive_payments_overflow_fail env raw h)

end Aggregation

theorem transfer_amount_measured_nonpos_fail (env : Env) (asset src dst : controller_soroban_sdk_aeneas_shim.Address)
    (amount : Std.I128) (err : errors.ControllerGenericError) (h : amount.val ≤ 0) :
    payment_legs.transfer_amount_measured env asset src dst amount err = fail .panic := by
  unfold payment_legs.transfer_amount_measured; rw [ite_eq_right (by omega)]

theorem split_seized_shares_invalid_fail (env : Env) (seized_scaled bonus_scaled : math.fp.Ray)
    (fees : Std.U32)
    (hInv : seized_scaled.val < 0 ∨ bonus_scaled.val < 0 ∨
      seized_scaled.val < bonus_scaled.val ∨ 10^4 ≤ (fees.val : Int)) :
    ∀ r, positions.liquidation.math.split_seized_shares env seized_scaled bonus_scaled fees ≠ ok r := by
  intro r hr
  unfold positions.liquidation.math.split_seized_shares at hr
  simp only [math.fp.Bps.from, core.convert.IntoFrom.into] at hr
  obtain ⟨fVal, hfVal, hr⟩ := pl_bind_ok hr
  have hFValEq := pl_spec_ok (i128_from_u32_spec fees) hfVal
  have hz : (math.fp.Ray.ZERO : Std.I128).val = 0 := by unfold math.fp.Ray.ZERO; rfl
  have hone : (math.fp.Bps.ONE : Std.I128).val = 10^4 := by unfold math.fp.Bps.ONE; exact BPS_val
  simp only [ray_lt, ray_gt, bps_ge, hz, hone, core.convert.FromSame.from, bind_ok, hFValEq] at hr
  aeneas_unwrap; simp only [decide_eq_true_eq] at *; omega

theorem split_seized_shares_ok_conservation (env : Env)
    (seized_scaled bonus_scaled fee_scaled liq_scaled : math.fp.Ray) (fees : Std.U32)
    (h : positions.liquidation.math.split_seized_shares env seized_scaled bonus_scaled fees =
      ok (fee_scaled, liq_scaled)) :
    fee_scaled.val + liq_scaled.val = seized_scaled.val ∧
    0 ≤ fee_scaled.val ∧ fee_scaled.val ≤ seized_scaled.val ∧
    0 ≤ liq_scaled.val ∧ liq_scaled.val ≤ seized_scaled.val ∧
    0 ≤ bonus_scaled.val ∧ bonus_scaled.val ≤ seized_scaled.val ∧
    (fees.val : Int) < 10^4 := by
  have hDom : 0 ≤ bonus_scaled.val ∧ bonus_scaled.val ≤ seized_scaled.val ∧ (fees.val : Int) < 10^4 := by
    by_contra; exact split_seized_shares_invalid_fail env seized_scaled bonus_scaled fees (by omega) _ h
  have hSpec := pl_spec_ok (split_seized_shares_spec env seized_scaled bonus_scaled fees
    hDom.1 hDom.2.1 hDom.2.2) h
  dsimp only at hSpec
  exact ⟨hSpec.2.1, hSpec.2.2.1, by omega, hSpec.2.2.2.2.1, hSpec.2.2.2.2.2, hDom.1, hDom.2.1, hDom.2.2⟩

/-- A successful zero-fee split cannot create fee shares; the full seized
share amount goes to the receiver. This is derived from the extracted
controller arithmetic, rather than a host-model fee premise. -/
theorem split_seized_shares_zero_fee (env : Env)
    (seized_scaled bonus_scaled fee_scaled liq_scaled : math.fp.Ray)
    (fees : Std.U32) (hFees : fees.val = 0)
    (h : positions.liquidation.math.split_seized_shares env seized_scaled
      bonus_scaled fees = ok (fee_scaled, liq_scaled)) :
    fee_scaled.val = 0 ∧ liq_scaled.val = seized_scaled.val := by
  have hDom := split_seized_shares_ok_conservation env seized_scaled
    bonus_scaled fee_scaled liq_scaled fees h
  rcases hDom with ⟨hConservation, _, _, _, _, hb0, hbS, hf⟩
  have hSpec := pl_spec_ok (split_seized_shares_spec env seized_scaled
    bonus_scaled fees hb0 hbS hf) h
  have hCeil := (isCeil_pos (by norm_num : (0 : Int) < 10^4)).mp hSpec.1
  simp only [hFees] at hCeil
  constructor <;> omega

theorem split_seized_shares_positive_fee (env : Env)
    (seized_scaled bonus_scaled fee_scaled liq_scaled : math.fp.Ray)
    (fees : Std.U32) (hBonus : 0 < bonus_scaled.val)
    (hFees : 0 < fees.val)
    (h : positions.liquidation.math.split_seized_shares env seized_scaled
      bonus_scaled fees = ok (fee_scaled, liq_scaled)) :
    0 < fee_scaled.val := by
  have hDom := split_seized_shares_ok_conservation env seized_scaled
    bonus_scaled fee_scaled liq_scaled fees h
  rcases hDom with ⟨_, _, _, _, _, hb0, hbS, hf⟩
  have hSpec := pl_spec_ok (split_seized_shares_spec env seized_scaled
    bonus_scaled fees hb0 hbS hf) h
  have hCeil := (isCeil_pos (by norm_num : (0 : Int) < 10^4)).mp hSpec.1
  have hProduct : 0 < bonus_scaled.val * fees.val := mul_pos hBonus (by omega)
  nlinarith [hCeil.1]

/-- In the extracted credit loop, a successful zero-fee leg leaves the
accumulated pool fee-seizure entries unchanged. -/
theorem credit_loop_body_zero_fee_no_fee_entry (env : Env)
    (e : types.SeizeEntry) (rest : List types.SeizeEntry)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (fee_entries fee_entries1 : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hFees : e.liquidation_fees.val = 0)
    (hBody : positions.liquidation.apply.apply_liquidation_share_credit_loop.body
      env (e :: rest) account receiver cache fee_entries =
        ok (ControlFlow.cont (rest, account1, receiver1, cache1, fee_entries1))) :
    fee_entries1 = fee_entries := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit_loop.body at hBody
  simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    bind_ok] at hBody
  obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody
  simp only [ray_from_same, bind_ok] at hBody
  obtain ⟨⟨fee, credited⟩, hSplit, hBody⟩ := pl_bind_ok hBody
  have hZero := split_seized_shares_zero_fee env e.scaled_amount
    e.bonus_scaled fee credited e.liquidation_fees hFees hSplit
  iterate 8 (obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody)
  obtain ⟨⟨receiverAfter, cacheAfter⟩, _, hBody⟩ := pl_bind_ok hBody
  simp [ray_gt, math.fp.Ray.ZERO, hZero.1] at hBody
  exact hBody.2.2.2.symm

/-- A successful positive-fee credit leg appends exactly one pool seizure
entry whose scaled shares are the split fee; the calculated receiver credit
and fee shares sum to the debtor's seized shares. -/
theorem credit_loop_body_positive_fee_entry_accounted (env : Env)
    (e : types.SeizeEntry) (rest : List types.SeizeEntry)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (fee_entries fee_entries1 : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hBonus : 0 < e.bonus_scaled.val)
    (hFees : 0 < e.liquidation_fees.val)
    (hBody : positions.liquidation.apply.apply_liquidation_share_credit_loop.body
      env (e :: rest) account receiver cache fee_entries =
        ok (ControlFlow.cont (rest, account1, receiver1, cache1, fee_entries1))) :
    ∃ (credited : math.fp.Ray) (entry : types.PoolSeizeEntry),
      fee_entries1 = fee_entries ++ [entry] ∧
      entry.hub_asset = e.hub_asset ∧
      entry.side = types.ControllerAccountPositionType.Deposit ∧
      0 < entry.position.scaled_amount.val ∧
      entry.position.scaled_amount.val + credited.val = e.scaled_amount.val := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit_loop.body at hBody
  simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    bind_ok] at hBody
  obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody
  simp only [ray_from_same, bind_ok] at hBody
  obtain ⟨⟨fee, credited⟩, hSplit, hBody⟩ := pl_bind_ok hBody
  have hPositive := split_seized_shares_positive_fee env e.scaled_amount
    e.bonus_scaled fee credited e.liquidation_fees hBonus hFees hSplit
  have hConservation := (split_seized_shares_ok_conservation env
    e.scaled_amount e.bonus_scaled fee credited e.liquidation_fees hSplit).1
  iterate 8 (obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody)
  obtain ⟨⟨receiverAfter, cacheAfter⟩, _, hBody⟩ := pl_bind_ok hBody
  simp [ray_gt, math.fp.Ray.ZERO, hPositive] at hBody
  obtain ⟨cacheAfterExit, _, hBody⟩ := pl_bind_ok hBody
  obtain ⟨assetKey, hClone, hBody⟩ := pl_bind_ok hBody
  obtain ⟨feeRaw, hRaw, hBody⟩ := pl_bind_ok hBody
  obtain ⟨feeEntriesAfter, hPush, hBody⟩ := pl_bind_ok hBody
  simp only [ok.injEq, ControlFlow.cont.injEq, Prod.mk.injEq] at hBody
  simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
    core.clone.impls.CloneU32.clone,
    controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone] at hClone
  simp [math.fp.Ray.raw] at hRaw
  simp [controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back] at hPush
  refine ⟨credited, {
    hub_asset := assetKey,
    side := types.ControllerAccountPositionType.Deposit,
    position := { scaled_amount := feeRaw } }, ?_, ?_, rfl, ?_, ?_⟩
  · rw [← hBody.2.2.2.2, hPush]
  · exact hClone.symm
  · simpa only [hRaw] using hPositive
  · simpa only [hRaw] using hConservation

private theorem credit_loop_body_cons_shape (env : Env)
    (e : types.SeizeEntry) (rest : List types.SeizeEntry)
    (account receiver : types.Account) (cache : context.Context)
    (fee_entries : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (flow : ControlFlow _ _)
    (hBody : positions.liquidation.apply.apply_liquidation_share_credit_loop.body
      env (e :: rest) account receiver cache fee_entries = ok flow) :
    ∃ account1 receiver1 cache1 fee_entries1,
      flow = ControlFlow.cont (rest, account1, receiver1, cache1, fee_entries1) := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit_loop.body at hBody
  simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    bind_ok] at hBody
  obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody
  simp only [ray_from_same, bind_ok] at hBody
  obtain ⟨⟨fee, credited⟩, _, hBody⟩ := pl_bind_ok hBody
  iterate 8 (obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody)
  obtain ⟨⟨receiverAfter, cacheAfter⟩, _, hBody⟩ := pl_bind_ok hBody
  by_cases hPositive : 0 < fee.val
  · simp [ray_gt, math.fp.Ray.ZERO, hPositive] at hBody
    iterate 4 (obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody)
    simp only [ok.injEq] at hBody
    exact ⟨_, _, _, _, hBody.symm⟩
  · simp [ray_gt, math.fp.Ray.ZERO, hPositive, ok.injEq] at hBody
    exact ⟨_, _, _, _, hBody.symm⟩

def PositiveFeeEntryAccounts (seized : types.SeizeEntry)
    (feeEntry : types.PoolSeizeEntry) : Prop :=
  feeEntry.hub_asset = seized.hub_asset ∧
  feeEntry.side = types.ControllerAccountPositionType.Deposit ∧
  0 < feeEntry.position.scaled_amount.val ∧
  ∃ credited : math.fp.Ray,
    feeEntry.position.scaled_amount.val + credited.val =
      seized.scaled_amount.val

/-- One extracted credit leg either contributes no pool fee entry or one
deposit-side entry equal to its calculated fee. In both cases the calculated
receiver credit and fee account for all seized scaled shares. -/
inductive CreditFeeEntryChunk (env : Env) (seized : types.SeizeEntry) :
    List types.PoolSeizeEntry → Prop where
  | zero (fee credited : math.fp.Ray)
      (hSplit : positions.liquidation.math.split_seized_shares env
        seized.scaled_amount seized.bonus_scaled seized.liquidation_fees =
          ok (fee, credited))
      (hFee : fee.val = 0)
      (hCredited : 0 ≤ credited.val)
      (hConservation : fee.val + credited.val = seized.scaled_amount.val) :
      CreditFeeEntryChunk env seized []
  | positive (fee credited : math.fp.Ray) (entry : types.PoolSeizeEntry)
      (hSplit : positions.liquidation.math.split_seized_shares env
        seized.scaled_amount seized.bonus_scaled seized.liquidation_fees =
          ok (fee, credited))
      (hFee : 0 < fee.val)
      (hCredited : 0 ≤ credited.val)
      (hKey : entry.hub_asset = seized.hub_asset)
      (hSide : entry.side = types.ControllerAccountPositionType.Deposit)
      (hEntry : entry.position.scaled_amount.val = fee.val)
      (hConservation : fee.val + credited.val = seized.scaled_amount.val) :
      CreditFeeEntryChunk env seized [entry]

theorem credit_loop_body_fee_chunk_accounted (env : Env)
    (e : types.SeizeEntry) (rest : List types.SeizeEntry)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (fee_entries fee_entries1 : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hBody : positions.liquidation.apply.apply_liquidation_share_credit_loop.body
      env (e :: rest) account receiver cache fee_entries =
        ok (ControlFlow.cont (rest, account1, receiver1, cache1, fee_entries1))) :
    ∃ chunk : List types.PoolSeizeEntry,
      fee_entries1 = fee_entries ++ chunk ∧
      CreditFeeEntryChunk env e chunk := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit_loop.body at hBody
  simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    bind_ok] at hBody
  obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody
  simp only [ray_from_same, bind_ok] at hBody
  obtain ⟨⟨fee, credited⟩, hSplit, hBody⟩ := pl_bind_ok hBody
  have hCons := split_seized_shares_ok_conservation env e.scaled_amount
    e.bonus_scaled fee credited e.liquidation_fees hSplit
  rcases hCons with ⟨hConservation, hFeeNonneg, _, hCredited, _, _, _, _⟩
  iterate 8 (obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody)
  obtain ⟨⟨receiverAfter, cacheAfter⟩, _, hBody⟩ := pl_bind_ok hBody
  by_cases hPositive : 0 < fee.val
  · simp [ray_gt, math.fp.Ray.ZERO, hPositive] at hBody
    obtain ⟨cacheAfterExit, _, hBody⟩ := pl_bind_ok hBody
    obtain ⟨assetKey, hClone, hBody⟩ := pl_bind_ok hBody
    obtain ⟨feeRaw, hRaw, hBody⟩ := pl_bind_ok hBody
    obtain ⟨feeEntriesAfter, hPush, hBody⟩ := pl_bind_ok hBody
    simp only [ok.injEq, ControlFlow.cont.injEq, Prod.mk.injEq] at hBody
    simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
      core.clone.impls.CloneU32.clone,
      controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone] at hClone
    simp [math.fp.Ray.raw] at hRaw
    simp [controller_soroban_sdk_aeneas_shim.Vec.push_back, SorobanLeanAeneas.SdkModels.Vec.push_back] at hPush
    let entry : types.PoolSeizeEntry := {
      hub_asset := assetKey,
      side := types.ControllerAccountPositionType.Deposit,
      position := { scaled_amount := feeRaw } }
    refine ⟨[entry], ?_, .positive fee credited entry hSplit hPositive
      hCredited ?_ rfl ?_ hConservation⟩
    · rw [← hBody.2.2.2.2, hPush]
    · exact hClone.symm
    · simpa only [entry] using congrArg (fun x => x.val) hRaw.symm
  · have hZero : fee.val = 0 := by omega
    simp [ray_gt, math.fp.Ray.ZERO, hZero] at hBody
    refine ⟨[], ?_, .zero fee credited hSplit hZero hCredited
      hConservation⟩
    · simpa only [List.append_nil] using hBody.2.2.2.symm

/-- Successful batches with positive bonus shares and a positive fee rate
append one exact, accounted pool fee entry per seized leg, in source order. -/
theorem credit_loop_positive_fee_entries_accounted (env : Env)
    (L : List types.SeizeEntry) (account receiver : types.Account)
    (cache : context.Context)
    (fee_entries : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hPositive : ∀ e ∈ L,
      0 < e.bonus_scaled.val ∧ 0 < e.liquidation_fees.val) :
    ∀ account1 receiver1 cache1 fee_entries1,
      positions.liquidation.apply.apply_liquidation_share_credit_loop L env
        account receiver cache fee_entries =
          ok (account1, receiver1, cache1, fee_entries1) →
      ∃ appended : List types.PoolSeizeEntry,
        fee_entries1 = fee_entries ++ appended ∧
        List.Forall₂ PositiveFeeEntryAccounts L appended := by
  induction L generalizing account receiver cache fee_entries with
  | nil =>
      intro account1 receiver1 cache1 fee_entries1 hLoop
      unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
      rw [loop] at hLoop
      simp [positions.liquidation.apply.apply_liquidation_share_credit_loop.body,
        controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next] at hLoop
      exact ⟨[], by simpa using hLoop.2.2.2.symm, .nil⟩
  | cons e rest ih =>
      intro account1 receiver1 cache1 fee_entries1 hLoop
      unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
      rw [loop] at hLoop
      dsimp only at hLoop
      obtain ⟨flow, hBody, hLoop⟩ := pl_bind_ok hLoop
      obtain ⟨accountAfter, receiverAfter, cacheAfter, feesAfter, hShape⟩ :=
        credit_loop_body_cons_shape env e rest account receiver cache
          fee_entries flow hBody
      subst flow
      have hThis := credit_loop_body_positive_fee_entry_accounted env e rest
        account receiver accountAfter receiverAfter cache cacheAfter
        fee_entries feesAfter (hPositive e (by simp)).1
        (hPositive e (by simp)).2 hBody
      obtain ⟨credited, feeEntry, hAppend, hAsset, hSide, hFeePos,
        hConservation⟩ := hThis
      subst feesAfter
      have hTail : ∀ x ∈ rest,
          0 < x.bonus_scaled.val ∧ 0 < x.liquidation_fees.val :=
        fun x hx => hPositive x (by simp [hx])
      obtain ⟨appended, hFinal, hRelated⟩ := ih accountAfter receiverAfter
        cacheAfter (fee_entries ++ [feeEntry]) hTail account1 receiver1
        cache1 fee_entries1 hLoop
      refine ⟨feeEntry :: appended, ?_, ?_⟩
      · rw [hFinal]
        simp only [List.append_assoc, List.singleton_append]
      · exact .cons ⟨hAsset, hSide, hFeePos,
          ⟨credited, hConservation⟩⟩ hRelated

/-- Every successful extracted credit batch has a fee-entry vector formed
by concatenating zero- or one-entry chunks from each seizure leg, in source
order. This covers arbitrary mixtures of zero and positive split fees. -/
theorem credit_loop_mixed_fee_entries_accounted (env : Env)
    (L : List types.SeizeEntry) (account receiver : types.Account)
    (cache : context.Context)
    (fee_entries : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry) :
    ∀ account1 receiver1 cache1 fee_entries1,
      positions.liquidation.apply.apply_liquidation_share_credit_loop L env
        account receiver cache fee_entries =
          ok (account1, receiver1, cache1, fee_entries1) →
      ∃ chunks : List (List types.PoolSeizeEntry),
        fee_entries1 = fee_entries ++ chunks.flatten ∧
        List.Forall₂ (CreditFeeEntryChunk env) L chunks := by
  induction L generalizing account receiver cache fee_entries with
  | nil =>
      intro account1 receiver1 cache1 fee_entries1 hLoop
      unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
      rw [loop] at hLoop
      simp [positions.liquidation.apply.apply_liquidation_share_credit_loop.body,
        controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next] at hLoop
      exact ⟨[], by simpa using hLoop.2.2.2.symm, .nil⟩
  | cons e rest ih =>
      intro account1 receiver1 cache1 fee_entries1 hLoop
      unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
      rw [loop] at hLoop
      dsimp only at hLoop
      obtain ⟨flow, hBody, hLoop⟩ := pl_bind_ok hLoop
      obtain ⟨accountAfter, receiverAfter, cacheAfter, feesAfter, hShape⟩ :=
        credit_loop_body_cons_shape env e rest account receiver cache
          fee_entries flow hBody
      subst flow
      obtain ⟨chunk, hChunk, hAccounted⟩ :=
        credit_loop_body_fee_chunk_accounted env e rest account receiver
          accountAfter receiverAfter cache cacheAfter fee_entries feesAfter hBody
      subst feesAfter
      obtain ⟨tailChunks, hFinal, hRelated⟩ :=
        ih accountAfter receiverAfter cacheAfter (fee_entries ++ chunk)
          account1 receiver1 cache1 fee_entries1 hLoop
      refine ⟨chunk :: tailChunks, ?_, .cons hAccounted hRelated⟩
      rw [hFinal]
      simp only [List.flatten_cons, List.append_assoc]

/-- Summing the source-level split equations over a mixed batch accounts for
every seized scaled share as either a pool fee entry or calculated receiver
credit. -/
theorem CreditFeeEntryChunk.amount_reconciles (env : Env)
    (e : types.SeizeEntry) (chunk : List types.PoolSeizeEntry)
    (hChunk : CreditFeeEntryChunk env e chunk) :
    ∃ credit : Int, 0 ≤ credit ∧
      e.scaled_amount.val =
        (chunk.map (fun entry => entry.position.scaled_amount.val)).sum + credit := by
  cases hChunk with
  | zero fee credited hSplit hFee hCredited hConservation =>
      refine ⟨credited.val, hCredited, ?_⟩
      simp [hFee] at hConservation ⊢
      omega
  | positive fee credited entry hSplit hFee hCredited hKey hSide hEntry hConservation =>
      refine ⟨credited.val, hCredited, ?_⟩
      simp [hEntry]
      omega

theorem CreditFeeEntryChunk.batch_amount_reconciles (env : Env)
    (L : List types.SeizeEntry)
    (chunks : List (List types.PoolSeizeEntry))
    (hRelated : List.Forall₂ (CreditFeeEntryChunk env) L chunks) :
    ∃ totalCredit : Int, 0 ≤ totalCredit ∧
      (L.map (fun e => e.scaled_amount.val)).sum =
        (chunks.flatten.map
          (fun entry => entry.position.scaled_amount.val)).sum + totalCredit := by
  induction hRelated with
  | nil => exact ⟨0, by omega, by simp⟩
  | @cons e chunk rest tail hChunk hTail ih =>
      obtain ⟨credit, hCreditNonneg, hLeg⟩ :=
        CreditFeeEntryChunk.amount_reconciles env e chunk hChunk
      obtain ⟨tailCredit, hTailNonneg, hTail⟩ := ih
      refine ⟨credit + tailCredit, by omega, ?_⟩
      simp only [List.map_cons, List.sum_cons, List.flatten_cons,
        List.map_append, List.sum_append]
      omega

theorem credit_loop_zero_fee_no_fee_entries (env : Env)
    (L : List types.SeizeEntry) (account receiver : types.Account)
    (cache : context.Context)
    (fee_entries : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hFees : ∀ e ∈ L, e.liquidation_fees.val = 0) :
    ∀ account1 receiver1 cache1 fee_entries1,
      positions.liquidation.apply.apply_liquidation_share_credit_loop L env
        account receiver cache fee_entries =
          ok (account1, receiver1, cache1, fee_entries1) →
      fee_entries1 = fee_entries := by
  induction L generalizing account receiver cache fee_entries with
  | nil =>
      intro account1 receiver1 cache1 fee_entries1 hLoop
      unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
      rw [loop] at hLoop
      simp [positions.liquidation.apply.apply_liquidation_share_credit_loop.body,
        controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next] at hLoop
      exact hLoop.2.2.2.symm
  | cons e rest ih =>
      intro account1 receiver1 cache1 fee_entries1 hLoop
      unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
      rw [loop] at hLoop
      dsimp only at hLoop
      obtain ⟨flow, hBody, hLoop⟩ := pl_bind_ok hLoop
      obtain ⟨accountAfter, receiverAfter, cacheAfter, feesAfter, hShape⟩ :=
        credit_loop_body_cons_shape env e rest account receiver cache
          fee_entries flow hBody
      subst flow
      have hFeesAfter := credit_loop_body_zero_fee_no_fee_entry env e rest
        account receiver accountAfter receiverAfter cache cacheAfter
        fee_entries feesAfter (hFees e (by simp)) hBody
      subst feesAfter
      exact ih accountAfter receiverAfter cacheAfter fee_entries
        (fun x hx => hFees x (by simp [hx]))
        account1 receiver1 cache1 fee_entries1 hLoop

/-- When every seized leg has zero protocol fees, a successful extracted
credit loop finishes through the direct return branch. Its result does not
depend on the opaque pool fee-seizure call. -/
theorem apply_liquidation_share_credit_zero_fee_direct (env : Env)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec types.SeizeEntry)
    (fee_entries : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hFees : ∀ e ∈ (seized : List _), e.liquidation_fees.val = 0)
    (hLoop : positions.liquidation.apply.apply_liquidation_share_credit_loop
      (seized : List _) env account receiver cache [] =
        ok (account1, receiver1, cache1, fee_entries)) :
    positions.liquidation.apply.apply_liquidation_share_credit env account
      receiver seized cache = ok (account1, receiver1, cache1) := by
  have hEmpty := credit_loop_zero_fee_no_fee_entries env
    (seized : List types.SeizeEntry) account receiver cache [] hFees
    account1 receiver1 cache1 fee_entries hLoop
  subst fee_entries
  unfold positions.liquidation.apply.apply_liquidation_share_credit
  simp [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new, controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter,
    controller_soroban_sdk_aeneas_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty, hLoop]

/-- A successful extracted zero-fee credit result came from a loop with no
pool fee-seizure entries, and returns exactly that loop's account/cache maps. -/
theorem apply_liquidation_share_credit_zero_fee_observation (env : Env)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec types.SeizeEntry)
    (hFees : ∀ e ∈ (seized : List _), e.liquidation_fees.val = 0)
    (hApply : positions.liquidation.apply.apply_liquidation_share_credit env
      account receiver seized cache = ok (account1, receiver1, cache1)) :
    positions.liquidation.apply.apply_liquidation_share_credit_loop
      (seized : List _) env account receiver cache [] =
        ok (account1, receiver1, cache1, []) := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit at hApply
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new,
    controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, bind_ok] at hApply
  obtain ⟨⟨accountAfter, receiverAfter, cacheAfter, feeAfter⟩,
    hLoop, hApply⟩ := pl_bind_ok hApply
  have hEmpty := credit_loop_zero_fee_no_fee_entries env
    (seized : List types.SeizeEntry) account receiver cache [] hFees
    accountAfter receiverAfter cacheAfter feeAfter hLoop
  subst feeAfter
  simp [controller_soroban_sdk_aeneas_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty] at hApply
  rcases hApply with ⟨rfl, rfl, rfl⟩
  exact hLoop

/-- On a successful positive-fee controller call, the pool seizure hook
receives a nonempty vector paired in order with the seized legs. Every entry
contains the exact split fee, complementary to the calculated receiver credit. -/
theorem apply_liquidation_share_credit_positive_fee_observation (env : Env)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec types.SeizeEntry)
    (hNeEmpty : (seized : List _) ≠ [])
    (hPositive : ∀ e ∈ (seized : List _),
      0 < e.bonus_scaled.val ∧ 0 < e.liquidation_fees.val)
    (hApply : positions.liquidation.apply.apply_liquidation_share_credit env
      account receiver seized cache = ok (account1, receiver1, cache1)) :
    ∃ (feeEntries : List types.PoolSeizeEntry)
        (poolAddr : controller_soroban_sdk_aeneas_shim.Address),
      feeEntries ≠ [] ∧
      List.Forall₂ PositiveFeeEntryAccounts (seized : List _) feeEntries ∧
      external.pool.pool_seize_positions_call env poolAddr feeEntries = ok () := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit at hApply
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new,
    controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, bind_ok] at hApply
  obtain ⟨⟨accountAfter, receiverAfter, cacheAfter, feeAfter⟩,
    hLoop, hApply⟩ := pl_bind_ok hApply
  obtain ⟨appended, hAppended, hRelated⟩ :=
    credit_loop_positive_fee_entries_accounted env
      (seized : List types.SeizeEntry) account receiver cache [] hPositive
      accountAfter receiverAfter cacheAfter feeAfter hLoop
  have hNonempty : appended ≠ [] := by
    intro h
    subst appended
    cases hs : (seized : List types.SeizeEntry) with
    | nil => exact hNeEmpty hs
    | cons e rest => rw [hs] at hRelated; cases hRelated
  subst feeAfter
  simp [controller_soroban_sdk_aeneas_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty, hNonempty] at hApply
  obtain ⟨⟨poolAddr, cacheFinal⟩, hAddress, hApply⟩ := pl_bind_ok hApply
  obtain ⟨_, hCall, hApply⟩ := pl_bind_ok hApply
  exact ⟨appended, poolAddr, hNonempty, hRelated, hCall⟩

/-- Source-level dispatch for every successful credit batch, including mixed
zero- and positive-fee legs. The pool hook receives exactly the concatenated
positive fee chunks; when there are none the controller returns directly. -/
theorem apply_liquidation_share_credit_mixed_fee_observation (env : Env)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec types.SeizeEntry)
    (hApply : positions.liquidation.apply.apply_liquidation_share_credit env
      account receiver seized cache = ok (account1, receiver1, cache1)) :
    ∃ (chunks : List (List types.PoolSeizeEntry))
        (totalCredit : Int),
      List.Forall₂ (CreditFeeEntryChunk env) (seized : List _) chunks ∧
      0 ≤ totalCredit ∧
      ((seized : List types.SeizeEntry).map
        (fun e => e.scaled_amount.val)).sum =
        (chunks.flatten.map
          (fun entry => entry.position.scaled_amount.val)).sum +
          totalCredit ∧
      (chunks.flatten = [] →
        positions.liquidation.apply.apply_liquidation_share_credit_loop
          (seized : List _) env account receiver cache [] =
            ok (account1, receiver1, cache1, [])) ∧
      (chunks.flatten ≠ [] →
        ∃ poolAddr : controller_soroban_sdk_aeneas_shim.Address,
          external.pool.pool_seize_positions_call env poolAddr
            chunks.flatten = ok ()) := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit at hApply
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new,
    controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, bind_ok] at hApply
  obtain ⟨⟨accountAfter, receiverAfter, cacheAfter, feeAfter⟩,
    hLoop, hApply⟩ := pl_bind_ok hApply
  obtain ⟨chunks, hFee, hRelated⟩ :=
    credit_loop_mixed_fee_entries_accounted env
      (seized : List types.SeizeEntry) account receiver cache []
      accountAfter receiverAfter cacheAfter feeAfter hLoop
  simp only [List.nil_append] at hFee
  subst feeAfter
  obtain ⟨totalCredit, hCreditNonneg, hShareEquation⟩ :=
    CreditFeeEntryChunk.batch_amount_reconciles env
      (seized : List types.SeizeEntry) chunks hRelated
  refine ⟨chunks, totalCredit, hRelated, hCreditNonneg,
    hShareEquation, ?_, ?_⟩
  · intro hEmpty
    simp [controller_soroban_sdk_aeneas_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty, hEmpty] at hApply
    rcases hApply with ⟨rfl, rfl, rfl⟩
    simpa only [hEmpty] using hLoop
  · intro hNonempty
    simp [controller_soroban_sdk_aeneas_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty, hNonempty] at hApply
    obtain ⟨⟨poolAddr, cacheFinal⟩, hAddress, hApply⟩ := pl_bind_ok hApply
    obtain ⟨_, hCall, hApply⟩ := pl_bind_ok hApply
    exact ⟨poolAddr, hCall⟩

section ReceiverMap

open Classical

private theorem mapLookup_filter_removed {K V : Type} (m : List (K × V))
    (key other : K) :
    mapLookup (m.filter (fun entry => entry.1 ≠ key)) other =
      if other = key then none else mapLookup m other := by
  induction m with
  | nil => simp [mapLookup]
  | cons entry rest ih =>
      by_cases hKey : entry.1 = key
      · have hFilter : (entry :: rest).filter (fun x => x.1 ≠ key) =
            rest.filter (fun x => x.1 ≠ key) := by simp [hKey]
        rw [hFilter, ih]
        by_cases hOther : other = key
        · simp [hOther]
        · have hEntryOther : entry.1 ≠ other := by
            intro h
            exact hOther (h.symm.trans hKey)
          simp [hOther, mapLookup, List.find?_cons, hEntryOther]
      · have hFilter : (entry :: rest).filter (fun x => x.1 ≠ key) =
            entry :: rest.filter (fun x => x.1 ≠ key) := by simp [hKey]
        rw [hFilter]
        by_cases hOther : entry.1 = other
        · have hOtherKey : other ≠ key := by
            intro h
            exact hKey (hOther.trans h)
          simp [mapLookup, List.find?_cons, hOther, hOtherKey]
        · have hLeft : mapLookup
              (entry :: rest.filter (fun x => x.1 ≠ key)) other =
              mapLookup (rest.filter (fun x => x.1 ≠ key)) other := by
            simp [mapLookup, List.find?_cons, hOther]
          have hRight : mapLookup (entry :: rest) other =
              mapLookup rest other := by
            simp [mapLookup, List.find?_cons, hOther]
          rw [hLeft, ih, hRight]

/-- The modeled production update changes only the selected in-memory
supply map entry, preserves debt and account metadata, and writes the exact
scaled amount when it is nonzero. -/
theorem update_or_remove_supply_position_effect
    (account next : types.Account) (key : types.HubAssetKey)
    (position : types.AccountPosition)
    (hUpdate : account_store.update_or_remove_supply_position
      account key position = ok next) :
    next.owner = account.owner ∧
    next.spoke_id = account.spoke_id ∧
    next.borrow_positions = account.borrow_positions ∧
    (∀ other, other ≠ key →
      mapLookup next.supply_positions other =
        mapLookup account.supply_positions other) ∧
    (if position.scaled_amount.val = 0 then
      mapLookup next.supply_positions key = none
    else ∃ raw : types.AccountPositionRaw,
      mapLookup next.supply_positions key = some raw ∧
      raw.scaled_amount.val = position.scaled_amount.val) := by
  unfold account_store.update_or_remove_supply_position at hUpdate
  by_cases hZero : position.scaled_amount.val = 0
  · simp only [hZero, ↓reduceIte, ok.injEq] at hUpdate
    subst next
    refine ⟨rfl, rfl, rfl, ?_, ?_⟩
    · intro other hOther
      rw [mapLookup_filter_removed]
      simp [hOther]
    · simp only [hZero, ↓reduceIte]
      rw [mapLookup_filter_removed]
      simp
  · simp only [hZero, ↓reduceIte] at hUpdate
    obtain ⟨threshold, hThreshold, hUpdate⟩ := pl_bind_ok hUpdate
    obtain ⟨bonus, hBonus, hUpdate⟩ := pl_bind_ok hUpdate
    obtain ⟨ltv, hLtv, hUpdate⟩ := pl_bind_ok hUpdate
    obtain ⟨fees, hFees, hUpdate⟩ := pl_bind_ok hUpdate
    obtain ⟨positions, hSet, hUpdate⟩ := pl_bind_ok hUpdate
    simp only [ok.injEq] at hUpdate
    subst next
    refine ⟨rfl, rfl, rfl, ?_, ?_⟩
    · intro other hOther
      rw [mapLookup_set account.supply_positions key other _ positions hSet]
      simp [hOther]
    · simp only [hZero, ↓reduceIte]
      refine ⟨{
        scaled_amount := position.scaled_amount,
        liquidation_threshold := threshold,
        liquidation_bonus := bonus,
        loan_to_value := ltv,
        liquidation_fees := fees }, ?_, rfl⟩
      rw [mapLookup_set account.supply_positions key key _ positions hSet]
      simp

private theorem account_position_from_raw_scaled
    (raw : types.AccountPositionRaw) (position : types.AccountPosition)
    (hFrom : types.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw.from
      raw = ok position) :
    position.scaled_amount.val = raw.scaled_amount.val := by
  unfold types.AccountPosition.Insts.CoreConvertFromShared0AccountPositionRaw.from at hFrom
  simp only [ray_from_same, bind_ok] at hFrom
  iterate 8 (obtain ⟨_, _, hFrom⟩ := pl_bind_ok hFrom)
  simp only [ok.injEq] at hFrom
  subst position
  rfl

private theorem get_or_create_fresh_supply_scaled_zero
    (receiver : types.Account) (key : types.HubAssetKey)
    (config : types.AssetConfig) (position : types.AccountPosition)
    (hNone : mapLookup receiver.supply_positions key = none)
    (hGet : types.Account.get_or_create_supply_position receiver key config =
      ok position) :
    position.scaled_amount.val = 0 := by
  unfold types.Account.get_or_create_supply_position at hGet
  simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
    core.clone.impls.CloneU32.clone,
    controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    map_get_eq, hNone, core.option.Option.map,
    core.option.Option.unwrap_or, math.fp.Ray.ZERO] at hGet
  subst position
  rfl

/-- Source-level receiver credit preserves the receiver's debt map, account
identity, and every supply position other than the credited market. -/
theorem credit_supply_shares_frames_other_positions (env : Env)
    (receiver next : types.Account) (key : types.HubAssetKey)
    (scaled : math.fp.Ray) (cache nextCache : context.Context)
    (hCredit : positions.liquidation.apply.credit_supply_shares env
      receiver key scaled cache = ok (next, nextCache)) :
    next.owner = receiver.owner ∧
    next.spoke_id = receiver.spoke_id ∧
    next.borrow_positions = receiver.borrow_positions ∧
    ∀ other, other ≠ key →
      mapLookup next.supply_positions other =
        mapLookup receiver.supply_positions other := by
  unfold positions.liquidation.apply.credit_supply_shares at hCredit
  obtain ⟨isZero, hIsZero, hCredit⟩ := pl_bind_ok hCredit
  simp [math.fp.Ray.Insts.CoreCmpPartialEqRay.eq] at hIsZero
  subst isZero
  by_cases hZero : scaled = math.fp.Ray.ZERO
  · simp [hZero] at hCredit
    rcases hCredit with ⟨rfl, rfl⟩
    exact ⟨rfl, rfl, rfl, by intros; rfl⟩
  · simp [hZero] at hCredit
    obtain ⟨_, _, hCredit⟩ := pl_bind_ok hCredit
    obtain ⟨_, _, hCredit⟩ := pl_bind_ok hCredit
    obtain ⟨⟨_, position⟩, _, hCredit⟩ := pl_bind_ok hCredit
    obtain ⟨r, _, hCredit⟩ := pl_bind_ok hCredit
    obtain ⟨updated, hUpdate, hCredit⟩ := pl_bind_ok hCredit
    simp only [ok.injEq] at hCredit
    rcases hCredit with ⟨rfl, rfl⟩
    have hEffect := update_or_remove_supply_position_effect receiver
      next key { position with scaled_amount := r } hUpdate
    exact ⟨hEffect.1, hEffect.2.1, hEffect.2.2.1,
      hEffect.2.2.2.1⟩

/-- Crediting an existing receiver supply position adds the calculated
scaled shares to its persisted in-memory raw amount. -/
theorem credit_supply_shares_existing_position_delta (env : Env)
    (receiver next : types.Account) (key : types.HubAssetKey)
    (scaled : math.fp.Ray) (cache nextCache : context.Context)
    (oldRaw : types.AccountPositionRaw)
    (hExisting : mapLookup receiver.supply_positions key = some oldRaw)
    (hOldNonneg : 0 ≤ oldRaw.scaled_amount.val)
    (hScaledPos : 0 < scaled.val)
    (hCredit : positions.liquidation.apply.credit_supply_shares env
      receiver key scaled cache = ok (next, nextCache)) :
    ∃ newRaw : types.AccountPositionRaw,
      mapLookup next.supply_positions key = some newRaw ∧
      newRaw.scaled_amount.val = oldRaw.scaled_amount.val + scaled.val := by
  unfold positions.liquidation.apply.credit_supply_shares at hCredit
  obtain ⟨isZero, hIsZero, hCredit⟩ := pl_bind_ok hCredit
  simp [math.fp.Ray.Insts.CoreCmpPartialEqRay.eq] at hIsZero
  subst isZero
  have hNotZero : scaled ≠ math.fp.Ray.ZERO := by
    intro h
    have hv := congrArg (fun x => x.val) h
    simp [math.fp.Ray.ZERO] at hv
    omega
  simp [hNotZero] at hCredit
  obtain ⟨cloned, hClone, hCredit⟩ := pl_bind_ok hCredit
  have hCloneEq : cloned = key := by
    simpa [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
      core.clone.impls.CloneU32.clone,
      controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone] using hClone.symm
  subst cloned
  obtain ⟨oldOption, hGet, hCredit⟩ := pl_bind_ok hCredit
  rw [map_get_eq, hExisting] at hGet
  simp only [ok.injEq] at hGet
  subst oldOption
  obtain ⟨⟨cacheLoaded, position⟩, hLoad, hCredit⟩ := pl_bind_ok hCredit
  simp only [bind_ok] at hLoad
  obtain ⟨converted, hFrom, hLoad⟩ := pl_bind_ok hLoad
  simp only [ok.injEq, Prod.mk.injEq] at hLoad
  rcases hLoad with ⟨rfl, rfl⟩
  have hOldScaled := account_position_from_raw_scaled oldRaw converted hFrom
  obtain ⟨r, hAdd, hCredit⟩ := pl_bind_ok hCredit
  have hAddVal : r.val = converted.scaled_amount.val + scaled.val := by
    unfold math.fp.Ray.checked_add at hAdd
    obtain ⟨sum, hSum, hReturn⟩ := pl_bind_ok hAdd
    simp only [ok.injEq] at hReturn
    subst sum
    exact checked_add_raw_ok_val env converted.scaled_amount scaled r hSum
  obtain ⟨updated, hUpdate, hCredit⟩ := pl_bind_ok hCredit
  simp only [ok.injEq, Prod.mk.injEq] at hCredit
  have hEffect := update_or_remove_supply_position_effect receiver
    updated key { converted with scaled_amount := r } hUpdate
  have hRPositive : 0 < r.val := by omega
  have hSelected := hEffect.2.2.2.2
  simp [hRPositive.ne'] at hSelected
  obtain ⟨newRaw, hLookup, hRawScaled⟩ := hSelected
  refine ⟨newRaw, ?_, by omega⟩
  simpa only [← hCredit.1] using hLookup

/-- Crediting a receiver without a supply position creates a raw position
with exactly the calculated scaled credit. -/
theorem credit_supply_shares_fresh_position_delta (env : Env)
    (receiver next : types.Account) (key : types.HubAssetKey)
    (scaled : math.fp.Ray) (cache nextCache : context.Context)
    (hNone : mapLookup receiver.supply_positions key = none)
    (hScaledPos : 0 < scaled.val)
    (hCredit : positions.liquidation.apply.credit_supply_shares env
      receiver key scaled cache = ok (next, nextCache)) :
    ∃ newRaw : types.AccountPositionRaw,
      mapLookup next.supply_positions key = some newRaw ∧
      newRaw.scaled_amount.val = scaled.val := by
  unfold positions.liquidation.apply.credit_supply_shares at hCredit
  obtain ⟨isZero, hIsZero, hCredit⟩ := pl_bind_ok hCredit
  simp [math.fp.Ray.Insts.CoreCmpPartialEqRay.eq] at hIsZero
  subst isZero
  have hNotZero : scaled ≠ math.fp.Ray.ZERO := by
    intro h
    have hv := congrArg (fun x => x.val) h
    simp [math.fp.Ray.ZERO] at hv
    omega
  simp [hNotZero] at hCredit
  obtain ⟨cloned, hClone, hCredit⟩ := pl_bind_ok hCredit
  have hCloneEq : cloned = key := by
    simpa [types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
      core.clone.impls.CloneU32.clone,
      controller_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone] using hClone.symm
  subst cloned
  obtain ⟨oldOption, hGet, hCredit⟩ := pl_bind_ok hCredit
  rw [map_get_eq, hNone] at hGet
  simp only [ok.injEq] at hGet
  subst oldOption
  obtain ⟨⟨cacheLoaded, position⟩, hLoad, hCredit⟩ := pl_bind_ok hCredit
  obtain ⟨⟨config, cacheConfig⟩, hRequire, hLoad⟩ := pl_bind_ok hLoad
  obtain ⟨loaded, hGetCreate, hLoad⟩ := pl_bind_ok hLoad
  simp only [ok.injEq, Prod.mk.injEq] at hLoad
  rcases hLoad with ⟨rfl, rfl⟩
  have hOldZero := get_or_create_fresh_supply_scaled_zero receiver key
    config loaded hNone hGetCreate
  obtain ⟨r, hAdd, hCredit⟩ := pl_bind_ok hCredit
  have hAddVal : r.val = scaled.val := by
    unfold math.fp.Ray.checked_add at hAdd
    obtain ⟨sum, hSum, hReturn⟩ := pl_bind_ok hAdd
    simp only [ok.injEq] at hReturn
    subst sum
    have hSumVal := checked_add_raw_ok_val env loaded.scaled_amount
      scaled r hSum
    omega
  obtain ⟨updated, hUpdate, hCredit⟩ := pl_bind_ok hCredit
  simp only [ok.injEq, Prod.mk.injEq] at hCredit
  have hEffect := update_or_remove_supply_position_effect receiver
    updated key { loaded with scaled_amount := r } hUpdate
  have hRPositive : 0 < r.val := by omega
  have hSelected := hEffect.2.2.2.2
  simp [hRPositive.ne'] at hSelected
  obtain ⟨newRaw, hLookup, hRawScaled⟩ := hSelected
  refine ⟨newRaw, ?_, by omega⟩
  simpa only [← hCredit.1] using hLookup

theorem credit_supply_shares_selected_position_delta (env : Env)
    (receiver next : types.Account) (key : types.HubAssetKey)
    (scaled : math.fp.Ray) (cache nextCache : context.Context)
    (hOldNonneg : ∀ raw,
      mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val)
    (hScaledPos : 0 < scaled.val)
    (hCredit : positions.liquidation.apply.credit_supply_shares env
      receiver key scaled cache = ok (next, nextCache)) :
    ∃ newRaw : types.AccountPositionRaw,
      mapLookup next.supply_positions key = some newRaw ∧
      newRaw.scaled_amount.val =
        (match mapLookup receiver.supply_positions key with
         | none => 0
         | some raw => raw.scaled_amount.val) + scaled.val := by
  cases hOld : mapLookup receiver.supply_positions key with
  | none =>
      obtain ⟨newRaw, hLookup, hDelta⟩ :=
        credit_supply_shares_fresh_position_delta env receiver next key
          scaled cache nextCache hOld hScaledPos hCredit
      exact ⟨newRaw, hLookup, by simp [hOld, hDelta]⟩
  | some raw =>
      obtain ⟨newRaw, hLookup, hDelta⟩ :=
        credit_supply_shares_existing_position_delta env receiver next key
          scaled cache nextCache raw hOld (hOldNonneg raw hOld)
          hScaledPos hCredit
      exact ⟨newRaw, hLookup, by simp [hOld, hDelta]⟩

private theorem credit_supply_shares_zero_identity (env : Env)
    (receiver next : types.Account) (key : types.HubAssetKey)
    (scaled : math.fp.Ray) (cache nextCache : context.Context)
    (hZero : scaled.val = 0)
    (hCredit : positions.liquidation.apply.credit_supply_shares env
      receiver key scaled cache = ok (next, nextCache)) :
    next = receiver ∧ nextCache = cache := by
  have hScaledZero : scaled = math.fp.Ray.ZERO :=
    IScalar.eq_of_val_eq (by simpa [math.fp.Ray.ZERO] using hZero)
  unfold positions.liquidation.apply.credit_supply_shares at hCredit
  simp [math.fp.Ray.Insts.CoreCmpPartialEqRay.eq, hScaledZero] at hCredit
  exact ⟨hCredit.1.symm, hCredit.2.symm⟩

noncomputable def receiverSupplyScaled (receiver : types.Account)
    (key : types.HubAssetKey) : Int :=
  match mapLookup receiver.supply_positions key with
  | none => 0
  | some raw => raw.scaled_amount.val

/-- Every successful receiver-credit helper call preserves the exact
selected scaled-share balance, including zero credit and a fresh position. -/
theorem credit_supply_shares_selected_balance (env : Env)
    (receiver next : types.Account) (key : types.HubAssetKey)
    (scaled : math.fp.Ray) (cache nextCache : context.Context)
    (hOldNonneg : ∀ raw,
      mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val)
    (hScaledNonneg : 0 ≤ scaled.val)
    (hCredit : positions.liquidation.apply.credit_supply_shares env
      receiver key scaled cache = ok (next, nextCache)) :
    receiverSupplyScaled next key =
      receiverSupplyScaled receiver key + scaled.val := by
  by_cases hZero : scaled.val = 0
  · obtain ⟨hNext, _⟩ := credit_supply_shares_zero_identity env
      receiver next key scaled cache nextCache hZero hCredit
    subst next
    omega
  · have hPositive : 0 < scaled.val := by omega
    obtain ⟨newRaw, hLookup, hDelta⟩ :=
      credit_supply_shares_selected_position_delta env receiver next key
        scaled cache nextCache hOldNonneg hPositive hCredit
    simpa only [receiverSupplyScaled, hLookup] using hDelta

/-- A successful extracted credit-loop body credits precisely the split
liquidator shares to the receiver's selected in-memory supply position.
Other receiver supply positions are unchanged. -/
theorem credit_loop_body_receiver_map_effect (env : Env)
    (e : types.SeizeEntry) (rest : List types.SeizeEntry)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (fee_entries fee_entries1 : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hOldNonneg : ∀ raw,
      mapLookup receiver.supply_positions e.hub_asset = some raw →
        0 ≤ raw.scaled_amount.val)
    (hBody : positions.liquidation.apply.apply_liquidation_share_credit_loop.body
      env (e :: rest) account receiver cache fee_entries =
        ok (ControlFlow.cont (rest, account1, receiver1, cache1, fee_entries1))) :
    ∃ credited : math.fp.Ray,
      (∃ fee : math.fp.Ray,
        positions.liquidation.math.split_seized_shares env
          e.scaled_amount e.bonus_scaled e.liquidation_fees =
            ok (fee, credited) ∧
        fee.val + credited.val = e.scaled_amount.val) ∧
      receiverSupplyScaled receiver1 e.hub_asset =
        receiverSupplyScaled receiver e.hub_asset + credited.val ∧
      (∀ other, other ≠ e.hub_asset →
        mapLookup receiver1.supply_positions other =
          mapLookup receiver.supply_positions other) := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit_loop.body at hBody
  simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next,
    bind_ok] at hBody
  obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody
  simp only [ray_from_same, bind_ok] at hBody
  obtain ⟨⟨fee, credited⟩, hSplit, hBody⟩ := pl_bind_ok hBody
  have hCons := split_seized_shares_ok_conservation env e.scaled_amount
    e.bonus_scaled fee credited e.liquidation_fees hSplit
  rcases hCons with ⟨hConservation, _, _, hCredited, _, _, _, _⟩
  iterate 8 (obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody)
  obtain ⟨⟨receiverAfter, cacheAfter⟩, hCredit, hBody⟩ := pl_bind_ok hBody
  have hSelected := credit_supply_shares_selected_balance env
    receiver receiverAfter e.hub_asset credited _ cacheAfter
    hOldNonneg hCredited hCredit
  have hFrame := credit_supply_shares_frames_other_positions env
    receiver receiverAfter e.hub_asset credited _ cacheAfter hCredit
  have hFrameOther := hFrame.2.2.2
  by_cases hPositive : 0 < fee.val
  · simp [ray_gt, math.fp.Ray.ZERO, hPositive] at hBody
    iterate 4 (obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody)
    simp only [ok.injEq, ControlFlow.cont.injEq, Prod.mk.injEq] at hBody
    have hReceiver : receiverAfter = receiver1 := hBody.2.2.1
    subst receiver1
    refine ⟨credited, ⟨fee, hSplit, hConservation⟩, ?_, ?_⟩
    · exact hSelected
    · exact hFrameOther
  · simp [ray_gt, math.fp.Ray.ZERO, hPositive,
      ok.injEq, ControlFlow.cont.injEq, Prod.mk.injEq] at hBody
    have hReceiver : receiverAfter = receiver1 := hBody.2.1
    subst receiver1
    refine ⟨credited, ⟨fee, hSplit, hConservation⟩, ?_, ?_⟩
    · exact hSelected
    · exact hFrameOther

private theorem receiverSupplyScaled_nonnegative
    (receiver : types.Account)
    (hNonneg : ∀ key raw,
      mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val) (key : types.HubAssetKey) :
    0 ≤ receiverSupplyScaled receiver key := by
  unfold receiverSupplyScaled
  cases h : mapLookup receiver.supply_positions key with
  | none => simp
  | some raw => exact hNonneg key raw h

private theorem receiver_nonnegative_after_credit_body (env : Env)
    (e : types.SeizeEntry) (rest : List types.SeizeEntry)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (fee_entries fee_entries1 : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hNonneg : ∀ key raw,
      mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val)
    (hBody : positions.liquidation.apply.apply_liquidation_share_credit_loop.body
      env (e :: rest) account receiver cache fee_entries =
        ok (ControlFlow.cont (rest, account1, receiver1, cache1, fee_entries1))) :
    ∀ key raw, mapLookup receiver1.supply_positions key = some raw →
      0 ≤ raw.scaled_amount.val := by
  obtain ⟨credited, ⟨fee, hSplit, hConservation⟩, hBalance, hFrame⟩ :=
    credit_loop_body_receiver_map_effect env e rest account receiver
      account1 receiver1 cache cache1 fee_entries fee_entries1
      (hNonneg e.hub_asset) hBody
  have hCreditNonneg :=
    (split_seized_shares_ok_conservation env e.scaled_amount
      e.bonus_scaled fee credited e.liquidation_fees hSplit).2.2.2.1
  intro key raw hLookup
  by_cases hKey : key = e.hub_asset
  · subst key
    have hCurrent : receiverSupplyScaled receiver1 e.hub_asset =
        raw.scaled_amount.val := by
      simp [receiverSupplyScaled, hLookup]
    rw [← hCurrent, hBalance]
    have hOld := receiverSupplyScaled_nonnegative receiver hNonneg e.hub_asset
    omega
  · rw [hFrame key hKey] at hLookup
    exact hNonneg key raw hLookup

noncomputable def receiverCreditValue (env : Env)
    (entry : types.SeizeEntry) : Int :=
  if h : ∃ pair : math.fp.Ray × math.fp.Ray,
      positions.liquidation.math.split_seized_shares env
        entry.scaled_amount entry.bonus_scaled entry.liquidation_fees =
          ok pair then
    (Classical.choose h).2.val
  else 0

private theorem receiverCreditValue_eq (env : Env)
    (entry : types.SeizeEntry) (fee credited : math.fp.Ray)
    (hSplit : positions.liquidation.math.split_seized_shares env
      entry.scaled_amount entry.bonus_scaled entry.liquidation_fees =
        ok (fee, credited)) :
    receiverCreditValue env entry = credited.val := by
  have hExists : ∃ pair : math.fp.Ray × math.fp.Ray,
      positions.liquidation.math.split_seized_shares env
        entry.scaled_amount entry.bonus_scaled entry.liquidation_fees =
          ok pair := ⟨(fee, credited), hSplit⟩
  unfold receiverCreditValue
  simp only [dif_pos hExists]
  have hChosen := (Classical.choose_spec hExists).symm.trans hSplit
  simp only [ok.injEq] at hChosen
  rw [hChosen]

private theorem CreditFeeEntryChunk.amount_reconciles_receiver_value
    (env : Env) (entry : types.SeizeEntry)
    (chunk : List types.PoolSeizeEntry)
    (hChunk : CreditFeeEntryChunk env entry chunk) :
    entry.scaled_amount.val =
      (chunk.map (fun x => x.position.scaled_amount.val)).sum +
        receiverCreditValue env entry := by
  cases hChunk with
  | zero fee credited hSplit hFee _ hConservation =>
      rw [receiverCreditValue_eq env entry fee credited hSplit]
      simp at hFee ⊢
      omega
  | positive fee credited feeEntry hSplit hFee _ _ _ hEntry hConservation =>
      rw [receiverCreditValue_eq env entry fee credited hSplit]
      simp [hEntry]
      omega

private theorem credit_fee_chunks_account_for_receiver_values
    (env : Env) (entries : List types.SeizeEntry)
    (chunks : List (List types.PoolSeizeEntry))
    (hRelated : List.Forall₂ (CreditFeeEntryChunk env) entries chunks) :
    (entries.map (fun e => e.scaled_amount.val)).sum =
      (chunks.flatten.map (fun x => x.position.scaled_amount.val)).sum +
        (entries.map (receiverCreditValue env)).sum := by
  induction hRelated with
  | nil => simp
  | @cons entry chunk rest tail hChunk hTail ih =>
      have hOne := CreditFeeEntryChunk.amount_reconciles_receiver_value
        env entry chunk hChunk
      simp only [List.map_cons, List.sum_cons, List.flatten_cons,
        List.map_append, List.sum_append]
      omega

/-- A successful extracted credit batch adds the sum of its actual split
receiver credits to every queried receiver market. A repeated market key is
credited repeatedly; other markets are unchanged. -/
theorem credit_loop_receiver_map_balance (env : Env)
    (L : List types.SeizeEntry) (account receiver : types.Account)
    (cache : context.Context)
    (fee_entries : controller_soroban_sdk_aeneas_shim.Vec types.PoolSeizeEntry)
    (hNonneg : ∀ key raw,
      mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val) :
    ∀ account1 receiver1 cache1 fee_entries1,
      positions.liquidation.apply.apply_liquidation_share_credit_loop L env
        account receiver cache fee_entries =
          ok (account1, receiver1, cache1, fee_entries1) →
      ∀ key,
        receiverSupplyScaled receiver1 key =
          receiverSupplyScaled receiver key +
            ((L.filter (fun e => e.hub_asset = key)).map
              (receiverCreditValue env)).sum := by
  induction L generalizing account receiver cache fee_entries with
  | nil =>
      intro account1 receiver1 cache1 fee_entries1 hLoop key
      unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
      rw [loop] at hLoop
      simp [positions.liquidation.apply.apply_liquidation_share_credit_loop.body,
        controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next] at hLoop
      rcases hLoop with ⟨_, hReceiver, _, _⟩
      subst receiver1
      simp
  | cons e rest ih =>
      intro account1 receiver1 cache1 fee_entries1 hLoop key
      unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
      rw [loop] at hLoop
      dsimp only at hLoop
      obtain ⟨flow, hBody, hLoop⟩ := pl_bind_ok hLoop
      obtain ⟨accountAfter, receiverAfter, cacheAfter, feesAfter, hShape⟩ :=
        credit_loop_body_cons_shape env e rest account receiver cache
          fee_entries flow hBody
      subst flow
      obtain ⟨credited, ⟨fee, hSplit, _⟩, hBalance, hFrame⟩ :=
        credit_loop_body_receiver_map_effect env e rest account receiver
          accountAfter receiverAfter cache cacheAfter fee_entries feesAfter
          (hNonneg e.hub_asset) hBody
      have hNonnegAfter := receiver_nonnegative_after_credit_body env e rest
        account receiver accountAfter receiverAfter cache cacheAfter
        fee_entries feesAfter hNonneg hBody
      have hTail := ih accountAfter receiverAfter cacheAfter feesAfter
        hNonnegAfter account1 receiver1 cache1 fee_entries1 hLoop key
      have hCreditValue : receiverCreditValue env e = credited.val := by
        exact receiverCreditValue_eq env e fee credited hSplit
      by_cases hKey : e.hub_asset = key
      · subst key
        calc
          receiverSupplyScaled receiver1 e.hub_asset =
              receiverSupplyScaled receiverAfter e.hub_asset +
                ((rest.filter (fun x => x.hub_asset = e.hub_asset)).map
                  (receiverCreditValue env)).sum := hTail
          _ = receiverSupplyScaled receiver e.hub_asset + credited.val +
                ((rest.filter (fun x => x.hub_asset = e.hub_asset)).map
                  (receiverCreditValue env)).sum := by rw [hBalance]
          _ = receiverSupplyScaled receiver e.hub_asset +
                (((e :: rest).filter (fun x => x.hub_asset = e.hub_asset)).map
                  (receiverCreditValue env)).sum := by
              simp [hCreditValue, add_assoc]
      · have hUnchanged : receiverSupplyScaled receiverAfter key =
            receiverSupplyScaled receiver key := by
          simp [receiverSupplyScaled, hFrame key (Ne.symm hKey)]
        calc
          receiverSupplyScaled receiver1 key =
              receiverSupplyScaled receiverAfter key +
                ((rest.filter (fun x => x.hub_asset = key)).map
                  (receiverCreditValue env)).sum := hTail
          _ = receiverSupplyScaled receiver key +
                ((rest.filter (fun x => x.hub_asset = key)).map
                  (receiverCreditValue env)).sum := by rw [hUnchanged]
          _ = receiverSupplyScaled receiver key +
                (((e :: rest).filter (fun x => x.hub_asset = key)).map
                  (receiverCreditValue env)).sum := by
              simp [List.filter_cons, hKey]

/-- The complete extracted credit wrapper returns the loop's accounted
receiver map in both the no-fee and pool-fee-hook branches. -/
theorem apply_liquidation_share_credit_receiver_map_balance (env : Env)
    (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec types.SeizeEntry)
    (hNonneg : ∀ key raw,
      mapLookup receiver.supply_positions key = some raw →
        0 ≤ raw.scaled_amount.val)
    (hApply : positions.liquidation.apply.apply_liquidation_share_credit env
      account receiver seized cache = ok (account1, receiver1, cache1)) :
    ∀ key,
      receiverSupplyScaled receiver1 key =
        receiverSupplyScaled receiver key +
          (((seized : List types.SeizeEntry).filter
            (fun e => e.hub_asset = key)).map (receiverCreditValue env)).sum := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit at hApply
  simp only [controller_soroban_sdk_aeneas_shim.Vec.new, SorobanLeanAeneas.SdkModels.Vec.new,
    controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, bind_ok] at hApply
  obtain ⟨⟨accountAfter, receiverAfter, cacheAfter, feeAfter⟩,
    hLoop, hApply⟩ := pl_bind_ok hApply
  have hBalance := credit_loop_receiver_map_balance env
    (seized : List types.SeizeEntry) account receiver cache [] hNonneg
    accountAfter receiverAfter cacheAfter feeAfter hLoop
  by_cases hEmpty : feeAfter = []
  · simp [controller_soroban_sdk_aeneas_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty, hEmpty] at hApply
    rcases hApply with ⟨_, hReceiver, _⟩
    subst receiver1
    exact hBalance
  · simp [controller_soroban_sdk_aeneas_shim.Vec.is_empty, SorobanLeanAeneas.SdkModels.Vec.is_empty, hEmpty] at hApply
    obtain ⟨⟨poolAddr, cacheFinal⟩, hAddress, hApply⟩ := pl_bind_ok hApply
    obtain ⟨_, hCall, hApply⟩ := pl_bind_ok hApply
    simp only [ok.injEq, Prod.mk.injEq] at hApply
    have hReceiver : receiverAfter = receiver1 := hApply.2.1
    subst receiver1
    exact hBalance

/-- In a successful same-market credit liquidation batch, every seized
scaled share is present either in the ordered pool fee entries or in the
receiver's returned in-memory supply-map increase. -/
theorem apply_liquidation_share_credit_same_market_receiver_reconciles
    (env : Env) (account receiver account1 receiver1 : types.Account)
    (cache cache1 : context.Context)
    (seized : controller_soroban_sdk_aeneas_shim.Vec types.SeizeEntry)
    (key : types.HubAssetKey)
    (hSame : ∀ e ∈ (seized : List types.SeizeEntry), e.hub_asset = key)
    (hNonneg : ∀ market raw,
      mapLookup receiver.supply_positions market = some raw →
        0 ≤ raw.scaled_amount.val)
    (hApply : positions.liquidation.apply.apply_liquidation_share_credit env
      account receiver seized cache = ok (account1, receiver1, cache1)) :
    ∃ chunks : List (List types.PoolSeizeEntry),
      List.Forall₂ (CreditFeeEntryChunk env)
        (seized : List types.SeizeEntry) chunks ∧
      ((seized : List types.SeizeEntry).map
        (fun e => e.scaled_amount.val)).sum =
          (chunks.flatten.map
            (fun entry => entry.position.scaled_amount.val)).sum +
            (receiverSupplyScaled receiver1 key -
              receiverSupplyScaled receiver key) := by
  obtain ⟨chunks, _, hRelated, _, _, _, _⟩ :=
    apply_liquidation_share_credit_mixed_fee_observation env
      account receiver account1 receiver1 cache cache1 seized hApply
  have hExact := credit_fee_chunks_account_for_receiver_values env
    (seized : List types.SeizeEntry) chunks hRelated
  have hReceiver := apply_liquidation_share_credit_receiver_map_balance
    env account receiver account1 receiver1 cache cache1 seized
    hNonneg hApply key
  have hFilter : (seized : List types.SeizeEntry).filter
      (fun e => e.hub_asset = key) = (seized : List types.SeizeEntry) := by
    apply List.filter_eq_self.mpr
    intro e he
    simpa using hSame e he
  rw [hFilter] at hReceiver
  refine ⟨chunks, hRelated, ?_⟩
  omega

end ReceiverMap

theorem apply_liquidation_share_credit_spoke_mismatch_fail (env : Env)
    (account receiver : types.Account)
    (seized : controller_soroban_sdk_aeneas_shim.Vec types.SeizeEntry) (cache : context.Context)
    (hNeEmpty : (seized : List _) ≠ []) (hMismatch : receiver.spoke_id ≠ account.spoke_id) :
    ∀ r, positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver seized cache ≠ ok r := by
  intro r hr
  unfold positions.liquidation.apply.apply_liquidation_share_credit at hr
  obtain ⟨fee0, _, hr⟩ := pl_bind_ok hr
  obtain ⟨iter0, hiter0, hr⟩ := pl_bind_ok hr
  simp only [controller_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter, ok.injEq] at hiter0; subst hiter0
  obtain ⟨loopRes, hLoop, _⟩ := pl_bind_ok hr
  cases hs : (seized : List types.SeizeEntry) with
  | nil => exact hNeEmpty hs
  | cons e rest =>
    rw [hs] at hLoop
    unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
    rw [loop] at hLoop; dsimp only at hLoop
    obtain ⟨cf, hBody, _⟩ := pl_bind_ok hLoop
    unfold positions.liquidation.apply.apply_liquidation_share_credit_loop.body at hBody
    simp only [controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, SorobanLeanAeneas.SdkModels.Vec.iter_next, bind_ok] at hBody
    iterate 3 (obtain ⟨_, _, hBody⟩ := pl_bind_ok hBody)
    obtain ⟨⟨_, _⟩, _, hBody⟩ := pl_bind_ok hBody
    simp [massert, hMismatch, Result.fail_eq_vis] at hBody

theorem is_socializable_bad_debt_strict_gates (debt coll : math.fp.Wad) :
    (debt.val ≤ coll.val →
      positions.liquidation.curve.is_socializable_bad_debt debt coll = ok false) ∧
    (5 * 10^18 < coll.val →
      positions.liquidation.curve.is_socializable_bad_debt debt coll = ok false) ∧
    (positions.liquidation.curve.is_socializable_bad_debt debt coll = ok true ↔
      coll.val < debt.val ∧ coll.val ≤ 5 * 10^18) := by
  obtain ⟨b, hb, hIff⟩ := spec_imp_eq_ok (is_socializable_bad_debt_spec debt coll)
  rw [hb]
  refine ⟨fun _ => ?_, fun _ => ?_, ⟨fun heq => hIff.mp (ok.injEq.mp heq), fun hc => congrArg ok (hIff.mpr hc)⟩⟩ <;>
    (cases b; rfl; exfalso; have := hIff.mp rfl; omega)

end ControllerAeneas.Proofs
