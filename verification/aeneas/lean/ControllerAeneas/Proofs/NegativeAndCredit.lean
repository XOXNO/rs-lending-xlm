/-
Negative / zero / `i128::MIN` / overflow input rejection, `SeizeMode::Credit`
share conservation & spoke-mismatch fail-closed proofs, and strict bad-debt
socialization gate proofs over untouched Aeneas-extracted `ControllerAeneas` code.
-/
import ControllerAeneas.Proofs.Validate

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 4000000

namespace ControllerAeneas.Proofs

/-! ## 1. Payment Validation & Aggregation Negative / Zero / `i128::MIN` / Overflow Safety -/

/-- `require_positive_amount` succeeds iff `0 < amount.val`. -/
theorem require_positive_amount_ok_iff (env : Env) (amount : Std.I128) :
    validation.require_positive_amount env amount = ok () ↔ 0 < amount.val := by
  unfold validation.require_positive_amount
  by_cases h : 0 < amount.val
  · have hGt : (amount > 0#i128) = true := by simp [IScalar.lt_equiv]; omega
    simp [massert, hGt, h]
  · have hGt : ¬ ((amount > 0#i128) = true) := by simp [IScalar.lt_equiv]; omega
    simp [massert, h]

theorem require_positive_amount_nonpos_fail (env : Env) (amount : Std.I128)
    (h : amount.val ≤ 0) :
    ∀ r, validation.require_positive_amount env amount ≠ ok r := by
  intro r hr
  have : 0 < amount.val := (require_positive_amount_ok_iff env amount).mp hr
  omega

theorem require_positive_amount_zero_fail (env : Env) :
    ∀ r, validation.require_positive_amount env 0#i128 ≠ ok r :=
  require_positive_amount_nonpos_fail env 0#i128 (by decide)

theorem require_positive_amount_i128_min_fail (env : Env) (amount : Std.I128)
    (hmin : amount.val = -2^127) :
    ∀ r, validation.require_positive_amount env amount ≠ ok r :=
  require_positive_amount_nonpos_fail env amount (by omega)

/-- `require_non_empty_payments` rejects empty payment vectors. -/
theorem require_non_empty_payments_nil_fail {T : Type _} (env : Env) :
    ∀ r, validation.require_non_empty_payments env ([] : aeneas_soroban_shim.Vec T) ≠ ok r := by
  intro r hr
  simp [validation.require_non_empty_payments, aeneas_soroban_shim.Vec.is_empty,
    massert, Result.fail_eq_vis] at hr

/-- `aggregate_payment_amount` rejects any non-positive input (`≤ 0`, including `0` and `i128::MIN`). -/
theorem aggregate_payment_amount_nonpos_fail (env : Env) (previous : Option Std.I128)
    (amount : Std.I128) (h : amount.val ≤ 0) :
    ∀ r, payment_legs.aggregate_payment_amount env previous amount ≠ ok r := by
  intro r hr
  unfold payment_legs.aggregate_payment_amount at hr
  obtain ⟨v, hv, _⟩ := pl_bind_ok hr
  exact require_positive_amount_nonpos_fail env amount h v hv

private theorem aggregate_payment_amount_checked_add_helper (env : Env)
    (prevVal amount r : Std.I128)
    (h : core.option.Option.unwrap_or_else
        payment_legs.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128
        (I128.checked_add prevVal amount) env = ok r) :
    r.val = prevVal.val + amount.val ∧ FitsI128 (prevVal.val + amount.val) := by
  have hs := core.num.checked_add_IScalar_bv_spec prevVal amount
  rw [show I128.checked_add prevVal amount = core.num.checked_add_IScalar prevVal amount from rfl] at h
  cases hc : core.num.checked_add_IScalar prevVal amount with
  | none =>
    rw [hc] at h
    simp [core.option.Option.unwrap_or_else,
      payment_legs.aggregate_payment_amount.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once,
      Result.fail_eq_vis] at h
  | some c =>
    rw [hc] at hs h
    obtain ⟨_, _, hv, _⟩ := hs
    simp only [core.option.Option.unwrap_or_else, ok.injEq] at h
    subst h
    have hcBounds := c.hBounds
    simp only [IScalarTy.numBits] at hcBounds
    exact ⟨hv, by constructor <;> omega⟩

/-- `aggregate_payment_amount` rejects `i128` overflow on running per-key totals. -/
theorem aggregate_payment_amount_overflow_fail (env : Env) (previous : Option Std.I128)
    (amount : Std.I128)
    (hOverflow : ¬ FitsI128 ((previous.map (·.val)).getD 0 + amount.val)) :
    ∀ r, payment_legs.aggregate_payment_amount env previous amount ≠ ok r := by
  intro r hr
  unfold payment_legs.aggregate_payment_amount at hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  cases hPrev : previous with
  | none =>
    simp only [hPrev, core.option.Option.unwrap_or, lift, bind_ok] at hr
    have ⟨_, hFit⟩ := aggregate_payment_amount_checked_add_helper env 0#i128 amount r hr
    apply hOverflow
    simpa [hPrev] using hFit
  | some p =>
    simp only [hPrev, core.option.Option.unwrap_or, lift, bind_ok] at hr
    have ⟨_, hFit⟩ := aggregate_payment_amount_checked_add_helper env p amount r hr
    apply hOverflow
    simpa [hPrev] using hFit

/-- Exact specification of a successful `aggregate_payment_amount` call. -/
theorem aggregate_payment_amount_ok_spec (env : Env) (previous : Option Std.I128)
    (amount next : Std.I128)
    (h : payment_legs.aggregate_payment_amount env previous amount = ok next) :
    0 < amount.val ∧
    next.val = (previous.map (·.val)).getD 0 + amount.val ∧
    FitsI128 ((previous.map (·.val)).getD 0 + amount.val) := by
  unfold payment_legs.aggregate_payment_amount at h
  obtain ⟨_, hPos, h⟩ := pl_bind_ok h
  have hPosVal : 0 < amount.val := (require_positive_amount_ok_iff env amount).mp hPos
  cases hPrev : previous with
  | none =>
    simp only [hPrev, core.option.Option.unwrap_or, lift, bind_ok] at h
    have ⟨hEq, hFit⟩ := aggregate_payment_amount_checked_add_helper env 0#i128 amount next h
    exact ⟨hPosVal, by simpa [hPrev] using hEq, by simpa [hPrev] using hFit⟩
  | some p =>
    simp only [hPrev, core.option.Option.unwrap_or, lift, bind_ok] at h
    have ⟨hEq, hFit⟩ := aggregate_payment_amount_checked_add_helper env p amount next h
    exact ⟨hPosVal, by simpa [hPrev] using hEq, by simpa [hPrev] using hFit⟩

section Aggregation

open Classical

/-- `mapLookup` after `Map.set` updates the target key and leaves all other keys unchanged. -/
theorem mapLookup_set {K V : Type} (m : aeneas_soroban_shim.Map K V) (k k' : K) (v : V)
    (m' : aeneas_soroban_shim.Map K V)
    (hSet : aeneas_soroban_shim.Map.set m k v = ok m') :
    mapLookup m' k' = if k' = k then some v else mapLookup m k' := by
  unfold aeneas_soroban_shim.Map.set at hSet
  split at hSet
  · rename_i hAny
    simp only [ok.injEq] at hSet
    subst hSet
    unfold mapLookup
    have hFindMap : ∀ (l : List (K × V)),
        l.any (fun e => decide (e.1 = k)) = true →
        (l.map (fun e => if e.1 = k then (k, v) else e)).find? (fun e => decide (e.1 = k')) =
          if k' = k then some (k, v) else l.find? (fun e => decide (e.1 = k')) := by
      intro l hl
      induction l with
      | nil => simp at hl
      | cons x xs ih =>
        simp only [List.any_cons, decide_eq_true_eq, Bool.or_eq_true] at hl
        simp only [List.map_cons, List.find?_cons]
        by_cases hxk : x.1 = k
        · simp only [hxk, ↓reduceIte]
          by_cases hk'k : k' = k
          · simp [hk'k]
          · have hkk' : decide (k = k') = false := decide_eq_false (Ne.symm hk'k)
            have hxk' : decide (x.1 = k') = false := decide_eq_false (by rw [hxk]; exact Ne.symm hk'k)
            simp only [hk'k, ↓reduceIte, hkk']
            clear ih hl
            induction xs with
            | nil => simp
            | cons y ys ihy =>
              rw [List.map_cons, List.find?_cons, List.find?_cons]
              by_cases hyk : y.1 = k
              · have h1 : decide ((if y.1 = k then (k, v) else y).1 = k') = false :=
                  decide_eq_false (by simp [hyk, Ne.symm hk'k])
                have h2 : decide (y.1 = k') = false :=
                  decide_eq_false (by rw [hyk]; exact Ne.symm hk'k)
                rw [h1, h2]
                exact ihy
              · rw [ite_eq_right hyk]
                by_cases hyk' : y.1 = k'
                · have h2 : decide (y.1 = k') = true := decide_eq_true hyk'
                  rw [h2]
                · have h2 : decide (y.1 = k') = false := decide_eq_false hyk'
                  rw [h2]
                  exact ihy
        · have hlxs : xs.any (fun e => decide (e.1 = k)) = true := by
            rcases hl with h | h
            · exact absurd h hxk
            · exact h
          simp only [hxk, ↓reduceIte]
          by_cases hxk' : x.1 = k'
          · have hk'ne : k' ≠ k := by rw [← hxk']; exact hxk
            simp [hxk', hk'ne]
          · simp [hxk', ih hlxs]
    rw [hFindMap m hAny]
    split <;> simp
  · rename_i hAny
    simp only [ok.injEq] at hSet
    subst hSet
    unfold mapLookup
    have hNone : m.find? (fun e => decide (e.1 = k)) = none := by
      rw [List.find?_eq_none]
      intro e he hdec
      apply hAny
      rw [List.any_eq_true]
      exact ⟨e, he, hdec⟩
    rw [List.find?_append]
    by_cases hk'k : k' = k
    · subst hk'k; rw [hNone]; simp
    · simp only [hk'k, ↓reduceIte]
      cases hm : m.find? (fun e => decide (e.1 = k')) with
      | some e => simp
      | none => simp [Ne.symm hk'k]

private theorem aggregate_loop0_cons (env : Env)
    (p : types.HubAssetKey × Std.I128)
    (rest : List (types.HubAssetKey × Std.I128))
    (order : aeneas_soroban_shim.Vec types.HubAssetKey)
    (totals : aeneas_soroban_shim.Map types.HubAssetKey Std.I128) :
    payment_legs.aggregate_positive_payments_loop0 (p :: rest) env order totals = (do
      let previous ← aeneas_soroban_shim.Map.get totals p.1
      let next ← payment_legs.aggregate_payment_amount env previous p.2
      let order1 ←
        if core.option.Option.is_none previous
        then aeneas_soroban_shim.Vec.push_back order p.1
        else ok order
      let totals1 ← aeneas_soroban_shim.Map.set totals p.1 next
      payment_legs.aggregate_positive_payments_loop0 rest env order1 totals1) := by
  rcases p with ⟨hub_asset, amount⟩
  conv => lhs; unfold payment_legs.aggregate_positive_payments_loop0; rw [loop]
  dsimp only
  rw [payment_legs.aggregate_positive_payments_loop0.body]
  simp [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
    core.clone.impls.CloneU32.clone, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
    Std.bind_assoc]
  rfl

private theorem aggregate_loop0_nil (env : Env)
    (order : aeneas_soroban_shim.Vec types.HubAssetKey)
    (totals : aeneas_soroban_shim.Map types.HubAssetKey Std.I128) :
    payment_legs.aggregate_positive_payments_loop0 [] env order totals = ok (order, totals) := by
  unfold payment_legs.aggregate_positive_payments_loop0; rw [loop]
  simp [payment_legs.aggregate_positive_payments_loop0.body,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

/-- Per-key sum of offered amounts in a payment list. -/
noncomputable def keyPaymentSum (ps : List (types.HubAssetKey × Std.I128)) (k : types.HubAssetKey) : Int :=
  ((ps.filter (fun p => decide (p.1 = k))).map (fun p => p.2.val)).sum

theorem keyPaymentSum_cons (p : types.HubAssetKey × Std.I128)
    (rest : List (types.HubAssetKey × Std.I128)) (k : types.HubAssetKey) :
    keyPaymentSum (p :: rest) k =
      (if p.1 = k then p.2.val else 0) + keyPaymentSum rest k := by
  unfold keyPaymentSum
  by_cases h : p.1 = k
  · simp [h]
  · simp [h]

theorem aggregate_loop0_nonpos_fail (env : Env) :
    ∀ (ps : List (types.HubAssetKey × Std.I128))
      (order : aeneas_soroban_shim.Vec types.HubAssetKey)
      (totals : aeneas_soroban_shim.Map types.HubAssetKey Std.I128),
      (∃ p ∈ ps, p.2.val ≤ 0) →
      ∀ r, payment_legs.aggregate_positive_payments_loop0 ps env order totals ≠ ok r := by
  intro ps
  induction ps with
  | nil => intro _ _ ⟨_, hp, _⟩; simp at hp
  | cons p rest ih =>
    intro order totals ⟨q, hq, hqle⟩ r hr
    rw [aggregate_loop0_cons] at hr
    obtain ⟨prev, hprev, hr⟩ := pl_bind_ok hr
    obtain ⟨next, hnext, hr⟩ := pl_bind_ok hr
    obtain ⟨order1, _, hr⟩ := pl_bind_ok hr
    obtain ⟨totals1, _, hr⟩ := pl_bind_ok hr
    rcases List.mem_cons.mp hq with rfl | hrest
    · exact aggregate_payment_amount_nonpos_fail env prev q.2 hqle next hnext
    · exact ih order1 totals1 ⟨q, hrest, hqle⟩ r hr

theorem aggregate_loop0_overflow_fail (env : Env) :
    ∀ (ps : List (types.HubAssetKey × Std.I128))
      (order : aeneas_soroban_shim.Vec types.HubAssetKey)
      (totals : aeneas_soroban_shim.Map types.HubAssetKey Std.I128),
      (∀ k v, mapLookup totals k = some v → 0 < v.val) →
      (∃ k, (match mapLookup totals k with | some v => v.val | none => 0) + keyPaymentSum ps k ≥ 2^127) →
      ∀ r, payment_legs.aggregate_positive_payments_loop0 ps env order totals ≠ ok r := by
  intro ps
  induction ps with
  | nil =>
    intro order totals _ ⟨k, hk⟩ r _
    simp only [keyPaymentSum, List.filter_nil, List.map_nil, List.sum_nil, add_zero] at hk
    cases hLk : mapLookup totals k with
    | none => rw [hLk] at hk; dsimp only at hk; norm_num at hk
    | some v =>
      rw [hLk] at hk; dsimp only at hk
      have hv := v.hBounds
      simp only [IScalarTy.numBits] at hv
      omega
  | cons p rest ih =>
    intro order totals hPos ⟨k, hk⟩ r hr
    rw [aggregate_loop0_cons] at hr
    obtain ⟨prev, hprev, hr⟩ := pl_bind_ok hr
    rw [map_get_eq, ok.injEq] at hprev
    subst hprev
    obtain ⟨next, hnext, hr⟩ := pl_bind_ok hr
    obtain ⟨hP2Pos, hNextVal, _⟩ :=
      aggregate_payment_amount_ok_spec env (mapLookup totals p.1) p.2 next hnext
    obtain ⟨order1, _, hr⟩ := pl_bind_ok hr
    obtain ⟨totals1, hSet, hr⟩ := pl_bind_ok hr
    have hPos1 : ∀ k' v', mapLookup totals1 k' = some v' → 0 < v'.val := by
      intro k' v' hk'
      rw [mapLookup_set totals p.1 k' next totals1 hSet] at hk'
      split at hk'
      · simp only [Option.some.injEq] at hk'; subst hk'
        rw [hNextVal]
        cases hLk : mapLookup totals p.1 with
        | none => simp; exact hP2Pos
        | some w => have hw := hPos p.1 w hLk; simp; omega
      · exact hPos k' v' hk'
    have hSum1 : (match mapLookup totals1 k with | some v => v.val | none => 0) +
        keyPaymentSum rest k ≥ 2^127 := by
      rw [mapLookup_set totals p.1 k next totals1 hSet, keyPaymentSum_cons] at *
      by_cases hEq : k = p.1
      · subst hEq
        simp only [↓reduceIte] at hk ⊢
        rw [hNextVal]
        cases hLk : mapLookup totals p.1 <;> rw [hLk] at hk hNextVal <;> simp only [Option.map_none, Option.map_some, Option.getD_none, Option.getD_some, zero_add] at hk hNextVal ⊢ <;> omega
      · have hNe : ¬ (p.1 = k) := Ne.symm hEq
        simp only [hEq, ↓reduceIte]
        simp only [hNe, ↓reduceIte, zero_add] at hk
        exact hk
    exact ih order1 totals1 hPos1 ⟨k, hSum1⟩ r hr

/-- `aggregate_positive_payments` rejects empty payment vectors. -/
theorem aggregate_positive_payments_nil_fail (env : Env) :
    ∀ r, payment_legs.aggregate_positive_payments env [] ≠ ok r := by
  intro r hr
  unfold payment_legs.aggregate_positive_payments at hr
  obtain ⟨v, hv, _⟩ := pl_bind_ok hr
  exact require_non_empty_payments_nil_fail env v hv

/-- `aggregate_positive_payments` rejects any payment list containing a zero, negative, or
`i128::MIN` amount. -/
theorem aggregate_positive_payments_nonpos_fail (env : Env)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (h : ∃ p ∈ (payments : List _), p.2.val ≤ 0) :
    ∀ r, payment_legs.aggregate_positive_payments env payments ≠ ok r := by
  intro r hr
  unfold payment_legs.aggregate_positive_payments at hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨order, _, hr⟩ := pl_bind_ok hr
  obtain ⟨totals, _, hr⟩ := pl_bind_ok hr
  obtain ⟨iter, hiter, hr⟩ := pl_bind_ok hr
  simp only [Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, ok.injEq] at hiter
  subst hiter
  obtain ⟨res0, hloop0, _⟩ := pl_bind_ok hr
  exact aggregate_loop0_nonpos_fail env payments order totals h res0 hloop0

/-- `aggregate_positive_payments` rejects `i128::MIN` anywhere in `payments`. -/
theorem aggregate_positive_payments_i128_min_fail (env : Env)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (hmin : ∃ p ∈ (payments : List _), p.2.val = -2^127) :
    ∀ r, payment_legs.aggregate_positive_payments env payments ≠ ok r :=
  aggregate_positive_payments_nonpos_fail env payments
    (let ⟨p, hp, hval⟩ := hmin; ⟨p, hp, by omega⟩)

/-- `aggregate_positive_payments` rejects per-asset payment sums overflowing `i128` (`≥ 2^127`). -/
theorem aggregate_positive_payments_overflow_fail (env : Env)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (hOverflow : ∃ k, keyPaymentSum payments k ≥ 2^127) :
    ∀ r, payment_legs.aggregate_positive_payments env payments ≠ ok r := by
  intro r hr
  unfold payment_legs.aggregate_positive_payments at hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨order, hord, hr⟩ := pl_bind_ok hr
  obtain ⟨totals, htot, hr⟩ := pl_bind_ok hr
  obtain ⟨iter, hiter, hr⟩ := pl_bind_ok hr
  simp only [aeneas_soroban_shim.Map.new, ok.injEq] at htot
  simp only [Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, ok.injEq] at hiter
  subst htot hiter
  obtain ⟨res0, hloop0, _⟩ := pl_bind_ok hr
  obtain ⟨k, hk⟩ := hOverflow
  exact aggregate_loop0_overflow_fail env payments order []
    (fun _ _ h => by simp [mapLookup] at h)
    ⟨k, by simpa [mapLookup] using hk⟩ res0 hloop0

private theorem aggregate_loop1_cons (env : Env)
    (totals : aeneas_soroban_shim.Map types.HubAssetKey Std.I128)
    (k : types.HubAssetKey) (rest : List types.HubAssetKey)
    (res : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)) :
    payment_legs.aggregate_positive_payments_loop1 (k :: rest) env totals res = (do
      let o ← aeneas_soroban_shim.Map.get totals k
      let amount ← validation.expect_invariant env o
      let res1 ← aeneas_soroban_shim.Vec.push_back res (k, amount)
      payment_legs.aggregate_positive_payments_loop1 rest env totals res1) := by
  conv => lhs; unfold payment_legs.aggregate_positive_payments_loop1; rw [loop]
  dsimp only
  rw [payment_legs.aggregate_positive_payments_loop1.body]
  simp [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    types.HubAssetKey.Insts.CoreCloneClone.clone, lift,
    core.clone.impls.CloneU32.clone, aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone,
    Std.bind_assoc]
  rfl

private theorem aggregate_loop1_nil (env : Env)
    (totals : aeneas_soroban_shim.Map types.HubAssetKey Std.I128)
    (res : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)) :
    payment_legs.aggregate_positive_payments_loop1 [] env totals res = ok res := by
  unfold payment_legs.aggregate_positive_payments_loop1; rw [loop]
  simp [payment_legs.aggregate_positive_payments_loop1.body,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

private theorem aggregate_loop0_ok_inv (env : Env) :
    ∀ (ps : List (types.HubAssetKey × Std.I128))
      (order order' : List types.HubAssetKey)
      (totals totals' : aeneas_soroban_shim.Map types.HubAssetKey Std.I128),
      order.Nodup →
      (∀ k, k ∈ order ↔ (mapLookup totals k).isSome) →
      (∀ k v, mapLookup totals k = some v → 0 < v.val) →
      payment_legs.aggregate_positive_payments_loop0 ps env order totals = ok (order', totals') →
      (∀ p ∈ ps, 0 < p.2.val) ∧
      order'.Nodup ∧
      (∀ k, k ∈ order' ↔ (mapLookup totals' k).isSome) ∧
      (∀ k v, mapLookup totals' k = some v → 0 < v.val) ∧
      (∀ k, (match mapLookup totals' k with | some v => v.val | none => 0) =
        (match mapLookup totals k with | some v => v.val | none => 0) + keyPaymentSum ps k) := by
  intro ps
  induction ps with
  | nil =>
    intro order order' totals totals' hNod hMem hPos hLoop
    rw [aggregate_loop0_nil, ok.injEq, Prod.mk.injEq] at hLoop
    obtain ⟨rfl, rfl⟩ := hLoop
    exact ⟨fun _ hp => by simp at hp, hNod, hMem, hPos, fun k => by simp [keyPaymentSum]⟩
  | cons p rest ih =>
    intro order order' totals totals' hNod hMem hPos hLoop
    rw [aggregate_loop0_cons] at hLoop
    obtain ⟨prev, hprev, hLoop⟩ := pl_bind_ok hLoop
    rw [map_get_eq, ok.injEq] at hprev
    subst hprev
    obtain ⟨next, hnext, hLoop⟩ := pl_bind_ok hLoop
    obtain ⟨hP2Pos, hNextVal, _⟩ := aggregate_payment_amount_ok_spec env (mapLookup totals p.1) p.2 next hnext
    obtain ⟨order1, hOrd1, hLoop⟩ := pl_bind_ok hLoop
    obtain ⟨totals1, hTot1, hLoop⟩ := pl_bind_ok hLoop
    have hOrd1Nod : order1.Nodup := by
      cases hLk : mapLookup totals p.1 with
      | none =>
        have hNone : core.option.Option.is_none (mapLookup totals p.1) = true := by simp [hLk]
        simp only [hNone, ↓reduceIte, aeneas_soroban_shim.Vec.push_back, ok.injEq] at hOrd1
        subst hOrd1
        rw [List.nodup_append]
        refine ⟨hNod, List.nodup_singleton _, fun x hx y hy => ?_⟩
        simp only [List.mem_singleton] at hy; subst hy
        intro hxy
        have hSome := (hMem x).mp hx
        rw [hxy, hLk] at hSome
        simp at hSome
      | some _ =>
        have hSome : core.option.Option.is_none (mapLookup totals p.1) = false := by simp [hLk]
        simp only [hSome, Bool.false_eq_true, ↓reduceIte, ok.injEq] at hOrd1
        subst hOrd1; exact hNod
    have hMem1 : ∀ k, k ∈ order1 ↔ (mapLookup totals1 k).isSome := by
      intro k
      rw [mapLookup_set totals p.1 k next totals1 hTot1]
      cases hLk : mapLookup totals p.1 with
      | none =>
        have hNone : core.option.Option.is_none (mapLookup totals p.1) = true := by simp [hLk]
        simp only [hNone, ↓reduceIte, aeneas_soroban_shim.Vec.push_back, ok.injEq] at hOrd1
        subst hOrd1
        by_cases hEq : k = p.1
        · subst hEq; simp
        · simp [hEq, hMem k]
      | some _ =>
        have hSome : core.option.Option.is_none (mapLookup totals p.1) = false := by simp [hLk]
        simp only [hSome, Bool.false_eq_true, ↓reduceIte, ok.injEq] at hOrd1
        subst hOrd1
        by_cases hEq : k = p.1
        · subst hEq; simp [(hMem p.1).mpr (by simp [hLk])]
        · simp [hEq, hMem k]
    have hPos1 : ∀ k v, mapLookup totals1 k = some v → 0 < v.val := by
      intro k v hk
      rw [mapLookup_set totals p.1 k next totals1 hTot1] at hk
      split at hk
      · simp only [Option.some.injEq] at hk; subst hk
        rw [hNextVal]
        cases hLk : mapLookup totals p.1 with
        | none => simp; exact hP2Pos
        | some w => have hw := hPos p.1 w hLk; simp; omega
      · exact hPos k v hk
    obtain ⟨hRestPos, hNod', hMem', hPos', hSum'⟩ :=
      ih order1 order' totals1 totals' hOrd1Nod hMem1 hPos1 hLoop
    refine ⟨fun q hq => ?_, hNod', hMem', hPos', fun k => ?_⟩
    · rcases List.mem_cons.mp hq with rfl | hq'
      · exact hP2Pos
      · exact hRestPos q hq'
    · rw [hSum' k, mapLookup_set totals p.1 k next totals1 hTot1, keyPaymentSum_cons]
      by_cases hEq : k = p.1
      · subst hEq
        simp only [↓reduceIte, hNextVal]
        cases hLk : mapLookup totals p.1 <;> (simp; try ring)
      · have hNe : ¬ (p.1 = k) := Ne.symm hEq
        simp [hEq, hNe]

private theorem aggregate_loop1_ok_inv (env : Env)
    (totals : aeneas_soroban_shim.Map types.HubAssetKey Std.I128) :
    ∀ (ks : List types.HubAssetKey)
      (res res' : List (types.HubAssetKey × Std.I128)),
      (∀ k ∈ ks, (mapLookup totals k).isSome) →
      payment_legs.aggregate_positive_payments_loop1 ks env totals res = ok res' →
      ∃ tail, res' = res ++ tail ∧
        tail.map Prod.fst = ks ∧
        (∀ q ∈ tail, mapLookup totals q.1 = some q.2) := by
  intro ks
  induction ks with
  | nil =>
    intro res res' _ hLoop
    rw [aggregate_loop1_nil, ok.injEq] at hLoop
    subst hLoop
    exact ⟨[], by simp, rfl, fun _ h => by simp at h⟩
  | cons k rest ih =>
    intro res res' hSome hLoop
    rw [aggregate_loop1_cons] at hLoop
    obtain ⟨o, ho, hLoop⟩ := pl_bind_ok hLoop
    rw [map_get_eq, ok.injEq] at ho
    subst ho
    obtain ⟨amt, hamt, hLoop⟩ := pl_bind_ok hLoop
    have hAmtEq : mapLookup totals k = some amt := by
      cases hLk : mapLookup totals k with
      | none =>
        simp [hLk, validation.expect_invariant, core.option.Option.unwrap_or_else,
          validation.expect_invariant.closure.Insts.CoreOpsFunctionFnOnceTupleT.call_once,
          Result.fail_eq_vis] at hamt
      | some v =>
        simp [hLk, validation.expect_invariant, core.option.Option.unwrap_or_else] at hamt
        subst hamt; rfl
    obtain ⟨res1, hres1, hLoop⟩ := pl_bind_ok hLoop
    simp only [aeneas_soroban_shim.Vec.push_back, ok.injEq] at hres1
    subst hres1
    obtain ⟨tail, hTailEq, hMap, hMem⟩ :=
      ih (res ++ [(k, amt)]) res' (fun x hx => hSome x (by simp [hx])) hLoop
    refine ⟨(k, amt) :: tail, by rw [hTailEq]; simp, by simp [hMap], fun q hq => ?_⟩
    rcases List.mem_cons.mp hq with rfl | hq'
    · exact hAmtEq
    · exact hMem q hq'

/-- Whenever `aggregate_positive_payments` succeeds, `payments` and `res` are non-empty,
every input and output amount is strictly positive, output keys are duplicate-free, and
every asset key's total offered amount is conserved. -/
theorem aggregate_positive_payments_ok_spec (env : Env)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (res : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (h : payment_legs.aggregate_positive_payments env payments = ok res) :
    (payments : List _) ≠ [] ∧
    (res : List _) ≠ [] ∧
    (∀ p ∈ (payments : List _), 0 < p.2.val) ∧
    (∀ q ∈ (res : List _), 0 < q.2.val) ∧
    ((res : List _).map Prod.fst).Nodup ∧
    (∀ k, keyPaymentSum res k = keyPaymentSum payments k) := by
  have hNe : (payments : List _) ≠ [] := by
    intro hNil
    rw [hNil] at h
    exact aggregate_positive_payments_nil_fail env res h
  unfold payment_legs.aggregate_positive_payments at h
  obtain ⟨_, _, h⟩ := pl_bind_ok h
  obtain ⟨order, hord0, h⟩ := pl_bind_ok h
  obtain ⟨totals, htot0, h⟩ := pl_bind_ok h
  obtain ⟨iter, hiter, h⟩ := pl_bind_ok h
  simp only [aeneas_soroban_shim.Vec.new, ok.injEq] at hord0
  simp only [aeneas_soroban_shim.Map.new, ok.injEq] at htot0
  simp only [Shared0Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter, ok.injEq] at hiter
  subst hord0 htot0 hiter
  obtain ⟨⟨order1, totals1⟩, hloop0, h⟩ := pl_bind_ok h
  obtain ⟨res0, hres0, h⟩ := pl_bind_ok h
  obtain ⟨iter1, hiter1, h⟩ := pl_bind_ok h
  simp only [aeneas_soroban_shim.Vec.new, ok.injEq] at hres0
  simp only [aeneas_soroban_shim.Vec.Insts.CoreIterTraitsCollectIntoIteratorTVecIter.into_iter,
    ok.injEq] at hiter1
  subst hres0 hiter1
  obtain ⟨hInPos, hNod, hMem, hPos, hSum⟩ :=
    aggregate_loop0_ok_inv env payments [] order1 [] totals1
      List.nodup_nil (fun k => by simp [mapLookup]) (fun _ _ hm => by simp [mapLookup] at hm) hloop0
  obtain ⟨tail, hTailEq, hMap, hLk⟩ := aggregate_loop1_ok_inv env totals1 order1 [] res
    (fun k hk => (hMem k).mp hk) h
  simp only [List.nil_append] at hTailEq
  subst hTailEq
  have hResNod : ((res : List _).map Prod.fst).Nodup := by rw [hMap]; exact hNod
  have hResNe : (res : List _) ≠ [] := by
    intro hNil
    obtain ⟨p0, hp0⟩ := List.exists_mem_of_ne_nil payments hNe
    have hSumPos : 0 < keyPaymentSum payments p0.1 := by
      have hnn : ∀ x ∈ ((payments : List _).filter (fun p => decide (p.1 = p0.1))).map (fun p => p.2.val), 0 ≤ x := by
        simp only [List.mem_map, List.mem_filter, decide_eq_true_eq]
        rintro _ ⟨q, ⟨hq, _⟩, rfl⟩; exact (hInPos q hq).le
      have hmem : p0.2.val ∈ ((payments : List _).filter (fun p => decide (p.1 = p0.1))).map (fun p => p.2.val) :=
        List.mem_map.mpr ⟨p0, List.mem_filter.mpr ⟨hp0, by simp⟩, rfl⟩
      have hle := List.single_le_sum hnn p0.2.val hmem
      unfold keyPaymentSum
      linarith [hInPos p0 hp0]
    have hK := hSum p0.1
    have hNone0 : mapLookup ([] : aeneas_soroban_shim.Map types.HubAssetKey Std.I128) p0.1 = none := rfl
    rw [hNone0] at hK
    dsimp only at hK
    rw [zero_add] at hK
    have hSome : (mapLookup totals1 p0.1).isSome = true := by
      cases hf : mapLookup totals1 p0.1 with
      | none => rw [hf] at hK; dsimp only at hK; linarith
      | some _ => rfl
    have hMemOrd := (hMem p0.1).mpr hSome
    rw [← hMap, hNil] at hMemOrd
    simp at hMemOrd
  have hOutPos : ∀ q ∈ (res : List _), 0 < q.2.val := fun q hq => hPos q.1 q.2 (hLk q hq)
  have hSumCons : ∀ k, keyPaymentSum res k = keyPaymentSum payments k := by
    intro k
    have hK := hSum k
    have hNone0 : mapLookup ([] : aeneas_soroban_shim.Map types.HubAssetKey Std.I128) k = none := rfl
    rw [hNone0] at hK
    dsimp only at hK
    rw [zero_add] at hK
    rw [← hK]
    by_cases hkMem : k ∈ order1
    · have hSome := (hMem k).mp hkMem
      cases hVal : mapLookup totals1 k with
      | none => simp [hVal] at hSome
      | some v =>
        have hInRes : (k, v) ∈ (res : List _) := by
          rw [← hMap] at hkMem
          obtain ⟨q, hq, hqk⟩ := List.mem_map.mp hkMem
          have hql := hLk q hq
          rw [hqk, hVal, Option.some.injEq] at hql
          rcases q with ⟨qk, qv⟩; simp only at hqk hql; subst hqk hql; exact hq
        have hFilt : (res : List _).filter (fun p => decide (p.1 = k)) = [(k, v)] := by
          have hAux : ∀ (l : List (types.HubAssetKey × Std.I128)),
              (l.map Prod.fst).Nodup → (k, v) ∈ l →
              l.filter (fun p => decide (p.1 = k)) = [(k, v)] := by
            intro l hlNod hMemL
            induction l with
            | nil => simp at hMemL
            | cons hd tl ih =>
              rw [List.map_cons, List.nodup_cons] at hlNod
              rcases List.mem_cons.mp hMemL with rfl | htl
              · have hNil : tl.filter (fun p => decide (p.1 = k)) = [] := by
                  rw [List.filter_eq_nil_iff]
                  intro y hy hEq
                  simp only [decide_eq_true_eq] at hEq
                  exact hlNod.1 (List.mem_map.mpr ⟨y, hy, hEq⟩)
                simp [hNil]
              · have hNeHd : hd.1 ≠ k := fun h => hlNod.1 (h ▸ List.mem_map_of_mem htl)
                simp [hNeHd, ih hlNod.2 htl]
          exact hAux res hResNod hInRes
        unfold keyPaymentSum
        rw [hFilt]
        simp
    · have hNotInRes : k ∉ (res : List _).map Prod.fst := by rw [hMap]; exact hkMem
      have hFiltNil : (res : List _).filter (fun p => decide (p.1 = k)) = [] := by
        rw [List.filter_eq_nil_iff]
        intro y hy hEq
        simp only [decide_eq_true_eq] at hEq
        exact hNotInRes (List.mem_map.mpr ⟨y, hy, hEq⟩)
      have hNone : mapLookup totals1 k = none := by
        cases hVal : mapLookup totals1 k with
        | none => rfl
        | some v => exact absurd ((hMem k).mpr (by simp [hVal])) hkMem
      unfold keyPaymentSum
      rw [hFiltNil, hNone]
      simp
  exact ⟨hNe, hResNe, hInPos, hOutPos, hResNod, hSumCons⟩

/-! ## 2. Liquidation Planning & Execution Negative / Zero / `i128::MIN` Rejection -/

/-- `calculate_repayment_amounts` rejects empty, zero, negative, and `i128::MIN` payments. -/
theorem calculate_repayment_amounts_empty_or_nonpos_fail (env : Env)
    (raw : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (acc : types.Account) (refunds : aeneas_soroban_shim.Vec types.PaymentTuple)
    (ctx : context.Context)
    (h : (raw : List _) = [] ∨ ∃ p ∈ (raw : List _), p.2.val ≤ 0) :
    ∀ r, positions.liquidation.math.calculate_repayment_amounts env raw acc refunds ctx ≠ ok r := by
  intro r hr
  unfold positions.liquidation.math.calculate_repayment_amounts at hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨merged, hagg, _⟩ := pl_bind_ok hr
  rcases h with hNil | hNonpos
  · rw [hNil] at hagg; exact aggregate_positive_payments_nil_fail env merged hagg
  · exact aggregate_positive_payments_nonpos_fail env raw hNonpos merged hagg

/-- `calculate_repayment_amounts` rejects per-asset payment sums overflowing `i128`. -/
theorem calculate_repayment_amounts_overflow_fail (env : Env)
    (raw : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (acc : types.Account) (refunds : aeneas_soroban_shim.Vec types.PaymentTuple)
    (ctx : context.Context)
    (h : ∃ k, keyPaymentSum raw k ≥ 2^127) :
    ∀ r, positions.liquidation.math.calculate_repayment_amounts env raw acc refunds ctx ≠ ok r := by
  intro r hr
  unfold positions.liquidation.math.calculate_repayment_amounts at hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨merged, hagg, _⟩ := pl_bind_ok hr
  exact aggregate_positive_payments_overflow_fail env raw h merged hagg

/-- `normalize_repayment_plan` rejects empty, zero, negative, and `i128::MIN` payments. -/
theorem normalize_repayment_plan_empty_or_nonpos_fail (env : Env)
    (acc : types.Account)
    (raw : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) (ctx : context.Context)
    (h : (raw : List _) = [] ∨ ∃ p ∈ (raw : List _), p.2.val ≤ 0) :
    ∀ r, positions.liquidation.math.normalize_repayment_plan env acc raw snap bb curve ctx ≠ ok r := by
  intro r hr
  unfold positions.liquidation.math.normalize_repayment_plan at hr
  obtain ⟨rf, _, hr⟩ := pl_bind_ok hr
  obtain ⟨c, hcalc, _⟩ := pl_bind_ok hr
  exact calculate_repayment_amounts_empty_or_nonpos_fail env raw acc rf ctx h c hcalc

/-- `normalize_repayment_plan` rejects per-asset payment sums overflowing `i128`. -/
theorem normalize_repayment_plan_overflow_fail (env : Env)
    (acc : types.Account)
    (raw : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) (ctx : context.Context)
    (h : ∃ k, keyPaymentSum raw k ≥ 2^127) :
    ∀ r, positions.liquidation.math.normalize_repayment_plan env acc raw snap bb curve ctx ≠ ok r := by
  intro r hr
  unfold positions.liquidation.math.normalize_repayment_plan at hr
  obtain ⟨rf, _, hr⟩ := pl_bind_ok hr
  obtain ⟨c, hcalc, _⟩ := pl_bind_ok hr
  exact calculate_repayment_amounts_overflow_fail env raw acc rf ctx h c hcalc

/-- `build_liquidation_plan` rejects accounts with empty debt positions. -/
theorem build_liquidation_plan_empty_debt_fail (env : Env)
    (acc : types.Account)
    (raw : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (ctx : context.Context)
    (hEmpty : (acc.borrow_positions : List _) = []) :
    ∀ r, positions.liquidation.plan.build_liquidation_plan env acc raw ctx ≠ ok r := by
  intro r hr
  unfold positions.liquidation.plan.build_liquidation_plan at hr
  simp [aeneas_soroban_shim.Map.is_empty, hEmpty, massert, Result.fail_eq_vis] at hr

/-- `build_liquidation_plan` rejects empty, zero, negative, and `i128::MIN` payments. -/
theorem build_liquidation_plan_empty_or_nonpos_fail (env : Env)
    (acc : types.Account)
    (raw : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (ctx : context.Context)
    (h : (raw : List _) = [] ∨ ∃ p ∈ (raw : List _), p.2.val ≤ 0) :
    ∀ r, positions.liquidation.plan.build_liquidation_plan env acc raw ctx ≠ ok r := by
  intro r hr
  unfold positions.liquidation.plan.build_liquidation_plan at hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨resNorm, hNorm, _⟩ := pl_bind_ok hr
  exact normalize_repayment_plan_empty_or_nonpos_fail env acc raw _ _ _ _ h resNorm hNorm

/-- `build_liquidation_plan` rejects per-asset payment sums overflowing `i128`. -/
theorem build_liquidation_plan_overflow_fail (env : Env)
    (acc : types.Account)
    (raw : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (ctx : context.Context)
    (h : ∃ k, keyPaymentSum raw k ≥ 2^127) :
    ∀ r, positions.liquidation.plan.build_liquidation_plan env acc raw ctx ≠ ok r := by
  intro r hr
  unfold positions.liquidation.plan.build_liquidation_plan at hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨_, _, hr⟩ := pl_bind_ok hr
  obtain ⟨resNorm, hNorm, _⟩ := pl_bind_ok hr
  exact normalize_repayment_plan_overflow_fail env acc raw _ _ _ _ h resNorm hNorm

end Aggregation

/-- `transfer_amount_measured` fails cleanly on zero, negative, and `i128::MIN` transfer amounts. -/
theorem transfer_amount_measured_nonpos_fail (env : Env) (asset src dst : aeneas_soroban_shim.Address)
    (amount : Std.I128) (err : errors.GenericError) (h : amount.val ≤ 0) :
    payment_legs.transfer_amount_measured env asset src dst amount err = fail .panic := by
  unfold payment_legs.transfer_amount_measured
  rw [ite_eq_right (by omega)]

/-! ## 3. `SeizeMode::Credit` Share Conservation & Spoke-Mismatch Fail-Closed -/

/-- `split_seized_shares` rejects negative / `i128::MIN` shares, negative bonuses,
bonuses exceeding seized shares, and fee rates `≥ 100%` (`BPS`). -/
theorem split_seized_shares_invalid_fail (env : Env) (seized_scaled bonus_scaled : math.fp.Ray)
    (fees : Std.U32)
    (hInv : seized_scaled.val < 0 ∨ bonus_scaled.val < 0 ∨
      seized_scaled.val < bonus_scaled.val ∨ 10^4 ≤ (fees.val : Int)) :
    ∀ r, positions.liquidation.math.split_seized_shares env seized_scaled bonus_scaled fees ≠ ok r := by
  intro r hr
  unfold positions.liquidation.math.split_seized_shares at hr
  simp only [math.fp.Bps.from, core.convert.IntoFrom.into] at hr
  obtain ⟨fVal, hfVal, hr⟩ := pl_bind_ok hr
  have hFValEq : fVal.val = (fees.val : Int) :=
    pl_spec_ok (i128_from_u32_spec fees) hfVal
  have hz : (math.fp.Ray.ZERO : Std.I128).val = 0 := by unfold math.fp.Ray.ZERO; rfl
  have hone : (math.fp.Bps.ONE : Std.I128).val = 10^4 := by unfold math.fp.Bps.ONE; exact BPS_val
  simp only [ray_lt, ray_gt, bps_ge, hz, hone, core.convert.FromSame.from, bind_ok] at hr
  rw [hFValEq] at hr
  rcases hInv with h1 | h2 | h3 | h4
  · simp [massert, h1, Result.fail_eq_vis] at hr
  · obtain ⟨_, _, hr⟩ := pl_bind_ok hr
    simp [massert, h2, Result.fail_eq_vis] at hr
  · obtain ⟨_, _, hr⟩ := pl_bind_ok hr
    obtain ⟨_, _, hr⟩ := pl_bind_ok hr
    simp [massert, h3, Result.fail_eq_vis] at hr
  · obtain ⟨_, _, hr⟩ := pl_bind_ok hr
    obtain ⟨_, _, hr⟩ := pl_bind_ok hr
    obtain ⟨_, _, hr⟩ := pl_bind_ok hr
    have hNot : ¬ (fees.val < 10000) := by omega
    simp [massert, hNot, Result.fail_eq_vis] at hr

/-- Unconditional partial correctness of `split_seized_shares`: whenever it returns
`ok (fee, liq)`, shares are strictly conserved (`fee + liq = seized_scaled`), both parts are
non-negative and bounded by `seized_scaled`, and inputs satisfy `0 ≤ bonus_scaled ≤ seized_scaled`
and `fees < 10^4`. -/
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
    by_contra hNot
    have hInv : seized_scaled.val < 0 ∨ bonus_scaled.val < 0 ∨
        seized_scaled.val < bonus_scaled.val ∨ 10^4 ≤ (fees.val : Int) := by omega
    exact split_seized_shares_invalid_fail env seized_scaled bonus_scaled fees hInv
      (fee_scaled, liq_scaled) h
  have hSpec := pl_spec_ok (split_seized_shares_spec env seized_scaled bonus_scaled fees
    hDom.1 hDom.2.1 hDom.2.2) h
  dsimp only at hSpec
  exact ⟨hSpec.2.1, hSpec.2.2.1, by omega, hSpec.2.2.2.2.1, hSpec.2.2.2.2.2,
    hDom.1, hDom.2.1, hDom.2.2⟩

/-- `apply_liquidation_share_credit` rejects cross-spoke receivers whenever `seized` is non-empty. -/
theorem apply_liquidation_share_credit_spoke_mismatch_fail (env : Env)
    (account receiver : types.Account)
    (seized : aeneas_soroban_shim.Vec types.SeizeEntry) (cache : context.Context)
    (hNeEmpty : (seized : List _) ≠ [])
    (hMismatch : receiver.spoke_id ≠ account.spoke_id) :
    ∀ r, positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver seized cache ≠ ok r := by
  intro r hr
  unfold positions.liquidation.apply.apply_liquidation_share_credit at hr
  obtain ⟨fee0, _, hr⟩ := pl_bind_ok hr
  obtain ⟨iter0, hiter0, hr⟩ := pl_bind_ok hr
  simp only [aeneas_soroban_shim.Vec.iter, ok.injEq] at hiter0
  subst hiter0
  obtain ⟨loopRes, hLoop, _⟩ := pl_bind_ok hr
  cases hs : (seized : List types.SeizeEntry) with
  | nil => exact hNeEmpty hs
  | cons e rest =>
    rw [hs] at hLoop
    unfold positions.liquidation.apply.apply_liquidation_share_credit_loop at hLoop
    rw [loop] at hLoop
    dsimp only at hLoop
    obtain ⟨cf, hBody, _⟩ := pl_bind_ok hLoop
    unfold positions.liquidation.apply.apply_liquidation_share_credit_loop.body at hBody
    simp only [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, bind_ok] at hBody
    obtain ⟨c1, _, hBody⟩ := pl_bind_ok hBody
    obtain ⟨seized_sc, _, hBody⟩ := pl_bind_ok hBody
    obtain ⟨bonus_sc, _, hBody⟩ := pl_bind_ok hBody
    obtain ⟨⟨fee_sc, liq_sc⟩, _, hBody⟩ := pl_bind_ok hBody
    simp [massert, hMismatch, Result.fail_eq_vis] at hBody

/-! ## 4. Strict Bad-Debt Socialization Gate -/

/-- `is_socializable_bad_debt` strictly rejects solvent accounts (`total_debt ≤ total_collateral`)
and accounts above the `$5` collateral dust cap (`5 * 10^18 < total_collateral`). -/
theorem is_socializable_bad_debt_strict_gates (debt coll : math.fp.Wad) :
    (debt.val ≤ coll.val →
      positions.liquidation.curve.is_socializable_bad_debt debt coll = ok false) ∧
    (5 * 10^18 < coll.val →
      positions.liquidation.curve.is_socializable_bad_debt debt coll = ok false) ∧
    (positions.liquidation.curve.is_socializable_bad_debt debt coll = ok true ↔
      coll.val < debt.val ∧ coll.val ≤ 5 * 10^18) := by
  have hs := is_socializable_bad_debt_spec debt coll
  obtain ⟨b, hb, hIff⟩ := spec_imp_eq_ok hs
  refine ⟨fun hSol => ?_, fun hCap => ?_, ?_⟩
  · have hbF : b = false := by
      cases b with
      | false => rfl
      | true => exact absurd (hIff.mp rfl).1 (by omega)
    rw [hb, hbF]
  · have hbF : b = false := by
      cases b with
      | false => rfl
      | true => exact absurd (hIff.mp rfl).2 (by omega)
    rw [hb, hbF]
  · rw [hb]
    constructor
    · intro heq; simp only [ok.injEq] at heq; exact hIff.mp heq
    · intro hcond; simp only [ok.injEq]; exact hIff.mpr hcond

end ControllerAeneas.Proofs
