import PoolAeneas.Proofs.SupplyBatch

open Aeneas Aeneas.Std Result ControlFlow pool_aeneas

namespace SourceBranches.PoolBatchBranches

abbrev Env := aeneas_pool_shim.Env
abbrev MarketKey := types.pool.HubAssetKey
abbrev Snapshot := types.pool.MarketStateSnapshot

private def seenMarket (seen : List MarketKey) (key : MarketKey) : Result Bool :=
  aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
    types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen key

private theorem clone_market_key (key : MarketKey) :
    types.pool.HubAssetKey.Insts.CoreCloneClone.clone key = ok key := by
  cases key
  simp [types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, lift]

/-- Successful steps of a unique-market batch. The real callback result
and its successor state fix the snapshot whose key the guard checks. -/
inductive AcceptedLegs {E R State : Type} (callback : ops.BatchLeg State E R) (env : Env) :
    State → List MarketKey → List E → State → List MarketKey → Prop
  | nil (state seen) : AcceptedLegs callback env state seen [] state seen
  | cons {state seen entry tail next result snapshot last finalSeen}
      (ran : callback.apply state env entry = ok ((result, snapshot), next))
      (fresh : seenMarket seen snapshot.hub_asset = ok false)
      (later : AcceptedLegs callback env next (seen ++ [snapshot.hub_asset]) tail last finalSeen) :
      AcceptedLegs callback env state seen (entry :: tail) last finalSeen

private theorem loop_accepts_one {E R State : Type} (clone : core.clone.Clone R)
    {callback : ops.BatchLeg State E R} {env state seen entry rest next result snapshot}
    (ran : callback.apply state env entry = ok ((result, snapshot), next))
    (fresh : seenMarket seen snapshot.hub_asset = ok false)
    (results : List R) (snapshots : List Snapshot) :
    ops.run_batch_with_loop clone callback (entry :: rest) env true state results snapshots seen =
      ops.run_batch_with_loop clone callback rest env true next (results ++ [result])
        (snapshots ++ [snapshot]) (seen ++ [snapshot.hub_asset]) := by
  have step : ops.run_batch_with_loop.body clone callback env true (entry :: rest) state
        results snapshots seen = ok (cont (rest, next, results ++ [result],
          snapshots ++ [snapshot], seen ++ [snapshot.hub_asset])) := by
    simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      ran, seenMarket] at fresh ⊢
    simp [fresh, massert, clone_market_key, aeneas_pool_shim.Vec.push_back]
  conv => lhs; unfold ops.run_batch_with_loop; rw [loop]
  simp only [step, bind_ok]
  rfl

private theorem loop_stops_after_prefix {E R State : Type} (clone : core.clone.Clone R)
    {callback : ops.BatchLeg State E R} {env state seen prefixEntries last finalSeen rest error}
    (accepted : AcceptedLegs callback env state seen prefixEntries last finalSeen)
    (stops : ∀ results snapshots,
      ops.run_batch_with_loop clone callback rest env true last results snapshots finalSeen = fail error)
    (results : List R) (snapshots : List Snapshot) :
    ops.run_batch_with_loop clone callback (prefixEntries ++ rest) env true state results snapshots seen = fail error := by
  induction accepted generalizing results snapshots with
  | nil => exact stops results snapshots
  | cons ran fresh _ ih =>
    rw [List.cons_append, loop_accepts_one clone ran fresh]
    exact ih stops _ _

/-- The generic production runner renews the instance and returns an empty
result vector for an empty batch, independently of its callback and duplicate
policy. The `[]` publication call is the input to the Rust empty-event guard. -/
def emptyBatch : Prop :=
  ∀ (E R State : Type) (cloneEntry : core.clone.Clone E) (cloneResult : core.clone.Clone R)
    (callback : ops.BatchLeg State E R) env unique state,
    ops.run_batch_with (aeneas_pool_shim.IntoValTEnvVal.Blanket _) (aeneas_pool_shim.TryFromValTEnvVal.Blanket _)
        cloneEntry (aeneas_pool_shim.IntoValTEnvVal.Blanket _) (aeneas_pool_shim.TryFromValTEnvVal.Blanket _)
        cloneResult callback env [] unique state = (do
      ttl.renew_instance env
      events.emit_market_state_batch env []
      ok [])

theorem empty_batch : emptyBatch := by
  intro E R State cloneEntry cloneResult callback env unique state
  have loopEmpty : ops.run_batch_with_loop cloneResult callback [] env unique state [] [] [] = ok ([], []) := by
    unfold ops.run_batch_with_loop
    rw [loop]
    simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  simp [ops.run_batch_with, aeneas_pool_shim.Vec.new, aeneas_pool_shim.Vec.iter, loopEmpty,
    PoolAeneas.Proofs.renew_instance_eq]

/-- After an accepted prefix, the unique runner rejects a repeated snapshot
key only after the repeated entry's callback returns successfully. -/
def duplicateMarket : Prop :=
  ∀ (E R State : Type) (cloneEntry : core.clone.Clone E) (cloneResult : core.clone.Clone R)
    (callback : ops.BatchLeg State E R) env state accepted entry tail last seen result snapshot next,
    AcceptedLegs callback env state [] accepted last seen →
    callback.apply last env entry = ok ((result, snapshot), next) →
    seenMarket seen snapshot.hub_asset = ok true →
    ops.run_batch_with (aeneas_pool_shim.IntoValTEnvVal.Blanket _) (aeneas_pool_shim.TryFromValTEnvVal.Blanket _)
        cloneEntry (aeneas_pool_shim.IntoValTEnvVal.Blanket _) (aeneas_pool_shim.TryFromValTEnvVal.Blanket _)
        cloneResult callback env (accepted ++ entry :: tail) true state = fail .assertionFailure

theorem duplicate_market : duplicateMarket := by
  intro E R State cloneEntry cloneResult callback env state prefixEntries entry tail last seen result snapshot next
    accepted ran repeated
  have stops (results : List R) (snapshots : List Snapshot) :
      ops.run_batch_with_loop cloneResult callback (entry :: tail) env true last results snapshots seen =
        fail .assertionFailure := by
    unfold ops.run_batch_with_loop
    rw [loop]
    simp only [seenMarket] at repeated
    simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      ran, repeated, massert]
  have rejected := loop_stops_after_prefix cloneResult accepted stops [] []
  simp [ops.run_batch_with, aeneas_pool_shim.Vec.new, aeneas_pool_shim.Vec.iter, rejected,
    PoolAeneas.Proofs.renew_instance_eq]

/-- The selected callback runs before the duplicate branch. Its failure is
propagated for any seen-key list and either duplicate policy. -/
theorem callback_failure_precedes_duplicate_check {E R State : Type} (clone : core.clone.Clone R)
    {callback : ops.BatchLeg State E R} {env unique state entry rest results snapshots seen error}
    (failed : callback.apply state env entry = fail error) :
    ops.run_batch_with_loop clone callback (entry :: rest) env unique state results snapshots seen =
      fail error := by
  unfold ops.run_batch_with_loop
  rw [loop]
  simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    failed]

end SourceBranches.PoolBatchBranches
