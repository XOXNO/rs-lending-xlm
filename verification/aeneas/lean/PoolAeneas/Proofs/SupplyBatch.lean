import PoolAeneas.Proofs.SupplyVertical

namespace PoolAeneas.Proofs

open Aeneas Aeneas.Std Result ControlFlow pool_aeneas

private abbrev Leg := ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation
private abbrev Mutation := types.pool.PoolPositionMutation
private abbrev Snapshot := types.pool.MarketStateSnapshot
private abbrev Key := types.pool.HubAssetKey

private def wasSeen (seen : List Key) (key : Key) : Result Bool :=
  aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
    types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen key

/-- Successful, ordered leg results with the actual duplicate check at each step. -/
inductive SupplyLegs (env : aeneas_pool_shim.Env) :
    List Key → List types.pool.PoolSupplyEntry → List (Mutation × Snapshot) → Prop
  | nil (seen) : SupplyLegs env seen [] []
  | cons {seen entry rest result tail}
      (applies : ops.supply.apply env entry = ok result)
      (fresh : wasSeen seen result.2.hub_asset = ok false)
      (later : SupplyLegs env (seen ++ [result.2.hub_asset]) rest tail) :
      SupplyLegs env seen (entry :: rest) (result :: tail)

private theorem clone_key (key : Key) :
    types.pool.HubAssetKey.Insts.CoreCloneClone.clone key = ok key := by
  cases key
  simp [types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, lift]

/-- The modeled instance renewal succeeds with the configured ledger counts. -/
theorem renew_instance_eq (env : aeneas_pool_shim.Env) : ttl.renew_instance env = ok () := by
  simp only [ttl.renew_instance, aeneas_pool_shim.Env.storage, bind_ok,
    aeneas_pool_shim.Storage.instance, aeneas_pool_shim.Instance.extend_ttl,
    constants.shared.TTL_THRESHOLD_INSTANCE, constants.shared.TTL_BUMP_INSTANCE,
    constants.shared.ONE_DAY_LEDGERS, constants.shared.TTL_THRESHOLD_SAFETY_DAYS,
    constants.shared.TTL_BUMP_INSTANCE_DAYS]
  obtain ⟨_, threshold, _⟩ := spec_imp_eq_ok (U32.mul_spec (x := 17280#u32) (y := 30#u32) (by scalar_tac))
  obtain ⟨_, bump, _⟩ := spec_imp_eq_ok (U32.mul_spec (x := 17280#u32) (y := 180#u32) (by scalar_tac))
  simp [threshold, bump]

private theorem supply_loop_cons {env seen entry rest result}
    (applies : ops.supply.apply env entry = ok result)
    (fresh : wasSeen seen result.2.hub_asset = ok false)
    (results : List Mutation) (snapshots : List Snapshot) :
    ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
        (entry :: rest) env true () results snapshots seen =
      ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
        rest env true () (results ++ [result.1]) (snapshots ++ [result.2])
        (seen ++ [result.2.hub_asset]) := by
  rcases result with ⟨mutation, snapshot⟩
  simp only [wasSeen] at fresh
  have step :
      ops.run_batch_with_loop.body types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
        env true (entry :: rest) () results snapshots seen =
        ok (cont (rest, (), results ++ [mutation], snapshots ++ [snapshot],
          seen ++ [snapshot.hub_asset])) := by
    simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation.apply,
      applies, fresh, massert, clone_key, aeneas_pool_shim.Vec.push_back]
  conv => lhs; unfold ops.run_batch_with_loop; rw [loop]
  simp only [step, bind_ok]
  rfl

/-- The actual extracted loop accumulates the ordered mutations and snapshots. -/
theorem supply_batch_loop {env seen entries legs}
    (steps : SupplyLegs env seen entries legs) (results : List Mutation)
    (snapshots : List Snapshot) :
    ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
        entries env true () results snapshots seen =
      ok (results ++ legs.map Prod.fst, snapshots ++ legs.map Prod.snd) := by
  induction steps generalizing results snapshots with
  | nil =>
    unfold ops.run_batch_with_loop
    rw [loop]
    simp [ops.run_batch_with_loop.body,
      aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  | @cons seen entry rest result tail applies fresh _ ih =>
    rw [supply_loop_cons applies fresh]
    simpa [List.append_assoc] using ih (results ++ [result.1]) (snapshots ++ [result.2])

/-- Expose the production batch's event call and return in input order. -/
theorem supply_batch_emits_then_returns {env entries legs} (steps : SupplyLegs env [] entries legs) :
    ops.supply.apply_batch env entries = (do
      events.emit_market_state_batch env (legs.map Prod.snd)
      ok (legs.map Prod.fst)) := by
  unfold ops.supply.apply_batch ops.run_batch_with
  have runs := supply_batch_loop steps [] []
  simp [renew_instance_eq, aeneas_pool_shim.Vec.new, aeneas_pool_shim.Vec.iter, runs]

/-- Recover the leg witnesses from a successful generated loop run. -/
private theorem supply_batch_loop_invert {env entries seen results snapshots output}
    (returned : ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
      entries env true () results snapshots seen = ok output) :
    ∃ legs, SupplyLegs env seen entries legs ∧
      output = (results ++ legs.map Prod.fst, snapshots ++ legs.map Prod.snd) := by
  induction entries generalizing seen results snapshots with
  | nil =>
    have runs := supply_batch_loop (SupplyLegs.nil (env := env) seen) results snapshots
    rw [runs] at returned
    exact ⟨[], .nil seen, (Result.ok_injective returned).symm⟩
  | cons entry rest ih =>
    have oneStep := returned
    conv at oneStep => lhs; unfold ops.run_batch_with_loop; rw [loop]
    simp only [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      bind_ok, Std.bind_assoc, ↓reduceIte,
      ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation.apply] at oneStep
    conv at oneStep => lhs; arg 1; change Std.bind (ops.supply.apply env entry) _
    rw [Std.bind_assoc] at oneStep
    obtain ⟨result, applies, checked⟩ := bind_eq_ok oneStep
    rcases result with ⟨mutation, snapshot⟩
    conv at checked => lhs; arg 1; change Std.bind (wasSeen seen snapshot.hub_asset) _
    rw [Std.bind_assoc] at checked
    obtain ⟨repeated, tested, continued⟩ := bind_eq_ok checked
    cases repeated
    · have fresh : wasSeen seen snapshot.hub_asset = ok false := tested
      rw [supply_loop_cons applies fresh] at returned
      obtain ⟨legs, later, exactOutput⟩ := ih returned
      exact ⟨(mutation, snapshot) :: legs, .cons applies fresh later,
        by simpa [List.append_assoc] using exactOutput⟩
    · simp [massert] at continued

/-- A successful exported batch determines its own leg and snapshot witnesses. -/
theorem supply_batch_invert {env entries mutations}
    (returned : ops.supply.apply_batch env entries = ok mutations) :
    ∃ legs, SupplyLegs env [] entries legs ∧ mutations = legs.map Prod.fst := by
  unfold ops.supply.apply_batch ops.run_batch_with at returned
  simp only [renew_instance_eq, aeneas_pool_shim.Vec.new, aeneas_pool_shim.Vec.iter, bind_ok] at returned
  obtain ⟨output, ran, emitted⟩ := bind_eq_ok returned
  obtain ⟨legs, steps, exactOutput⟩ := supply_batch_loop_invert ran
  simp only [List.nil_append] at exactOutput
  refine ⟨legs, steps, ?_⟩
  rw [exactOutput] at emitted
  simp only [events.emit_market_state_batch, bind_ok] at emitted
  exact (Result.ok_injective emitted).symm

/-- The generated loop aborts on a repeat after any successful prefix.
The repeated leg is evaluated before the duplicate check, as in Rust. -/
theorem supply_batch_rejects_repeated_market {env seen acceptedEntries legs entry rest result}
    (steps : SupplyLegs env seen acceptedEntries legs)
    (applies : ops.supply.apply env entry = ok result)
    (repeated : wasSeen (seen ++ legs.map (fun leg => leg.2.hub_asset))
      result.2.hub_asset = ok true)
    (results : List Mutation) (snapshots : List Snapshot) :
    ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
        (acceptedEntries ++ entry :: rest) env true () results snapshots seen =
      fail .assertionFailure := by
  induction steps generalizing results snapshots with
  | nil seenAtFailure =>
    simp only [List.map_nil, List.append_nil, wasSeen] at repeated
    rcases result with ⟨mutation, snapshot⟩
    have rejected :
        ops.run_batch_with_loop.body types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
          env true (entry :: rest) () results snapshots seenAtFailure = fail .assertionFailure := by
      simp [ops.run_batch_with_loop.body,
        aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation.apply,
        applies, repeated, massert]
    simp only [List.nil_append]
    unfold ops.run_batch_with_loop
    rw [loop]
    simp [rejected]
  | cons accepted fresh _ ih =>
    simp only [List.cons_append]
    rw [supply_loop_cons accepted fresh]
    apply ih
    simpa [List.append_assoc] using repeated

/-- The synchronized market facts used by the single-leg accounting theorem. -/
def SupplyMarketReady (env : aeneas_pool_shim.Env) (entry : types.pool.PoolSupplyEntry) : Prop :=
  ∃ cache, ops.synced_market env entry.action.hub_asset = ok cache ∧
    PoolInv cache ∧ cache.params.asset_decimals.val ≤ 18 ∧ cache.hub_asset = entry.action.hub_asset

/-- The synchronized cache and the exact accounting for one committed write. -/
def SupplyLegAccounting (env : aeneas_pool_shim.Env)
    (entry : types.pool.PoolSupplyEntry) (result : Mutation × Snapshot)
    (committed : market_cache.Cache) : Prop :=
  ∃ before minted, SupplyAccountingSummary env entry before committed result minted ∧
    result.2.hub_asset = entry.action.hub_asset

theorem supply_batch_accounting {env seen entries legs}
    (steps : SupplyLegs env seen entries legs)
    (ready : ∀ entry ∈ entries, SupplyMarketReady env entry) :
    ∃ writes : List market_cache.Cache,
      List.Forall₂ (fun (entry, result) cache => SupplyLegAccounting env entry result cache)
        (entries.zip legs) writes := by
  induction steps with
  | nil => exact ⟨[], .nil⟩
  | @cons seen entry rest result tail applies _ _ ih =>
    obtain ⟨before, synced, invariant, decimals, key⟩ := ready entry (by simp)
    obtain ⟨minted, committed, exactAccounting⟩ :=
      supply_accounting_vertical_spec env entry before synced invariant decimals result applies
    obtain ⟨laterWrites, laterAccounting⟩ :=
      ih fun next member => ready next (List.mem_cons_of_mem _ member)
    have reported : result.2.hub_asset = entry.action.hub_asset := by
      rw [exactAccounting.snapshotExact]
      change committed.hub_asset = _
      rw [exactAccounting.frame]
      exact key
    exact ⟨committed :: laterWrites, .cons ⟨before, minted, exactAccounting, reported⟩ laterAccounting⟩

/-- The storage payload used by the extracted commit call. The event snapshot
uses the current observation time, while storage records the last accrual time. -/
def supplyWritePayload (cache : market_cache.Cache) : types.pool.PoolStateRaw :=
  { supplied := cache.supplied, borrowed := cache.borrowed, revenue := cache.revenue,
    borrow_index := cache.borrow_index, supply_index := cache.supply_index,
    last_timestamp := cache.last_timestamp, cash := cache.cash }

theorem supply_commit_writes_then_snapshots (cache : market_cache.Cache) :
    market_cache.Cache.commit cache = (do
      storage.write_state cache.env cache.hub_asset (supplyWritePayload cache)
      ok (snapOf cache)) := by
  simp only [market_cache.Cache.commit, math.fp.Ray.raw, bind_ok, supplyWritePayload]
  have snapshot : market_cache.report.Cache.snapshot cache = ok (snapOf cache) := by
    simp [market_cache.report.Cache.snapshot, math.fp.Ray.raw, clone_key, snapOf]
  rw [snapshot]

/-- Observable state at the modeled transaction boundary. TTL and the
interest ceiling diagnostic are outside this accounting projection. -/
structure SupplyLedger where
  markets : Key → Option types.pool.PoolStateRaw
  batches : List (List Snapshot)

/-- The state after applying the ordered writes for one market. -/
def applySupplyWrites (before : Key → Option types.pool.PoolStateRaw)
    (writes : List (Key × types.pool.PoolStateRaw)) (key : Key) :
    Option types.pool.PoolStateRaw :=
  writes.foldl
    (fun value write =>
      if key.hub_id = write.1.hub_id ∧ key.asset = write.1.asset then some write.2 else value)
    (before key)

/-- Interpret a completed accounting transaction atomically. A nonempty
snapshot list represents a single market batch event. -/
def commitSupplyBatch (before : SupplyLedger)
    (outcome : Result (List (Key × types.pool.PoolStateRaw) × List Snapshot)) : SupplyLedger :=
  match outcome.match with
  | .ok (writes, snapshots) =>
    { markets := applySupplyWrites before.markets writes
      batches := if snapshots.isEmpty then before.batches else before.batches ++ [snapshots] }
  | _ => before

/-- Run the extracted batch and publish its accounting effects at the source
model boundary. The commit caches are supplied by the accounting witness. -/
def supplyBatchLedger (before : SupplyLedger) (env : aeneas_pool_shim.Env)
    (entries : List types.pool.PoolSupplyEntry) (writes : List market_cache.Cache)
    (snapshots : List Snapshot) : SupplyLedger :=
  commitSupplyBatch before (do
    let _ ← ops.supply.apply_batch env entries
    ok (writes.map (fun cache => (cache.hub_asset, supplyWritePayload cache)), snapshots))

/-- The full source batch carries the single-leg accounting contracts,
returns the ordered position mutations, and publishes one nonempty batch. -/
theorem supply_batch_spec {env entries legs} (before : SupplyLedger)
    (steps : SupplyLegs env [] entries legs)
    (ready : ∀ entry ∈ entries, SupplyMarketReady env entry) :
    ∃ writes : List market_cache.Cache,
      List.Forall₂ (fun (entry, result) cache => SupplyLegAccounting env entry result cache)
        (entries.zip legs) writes ∧
      ops.supply.apply_batch env entries = ok (legs.map Prod.fst) ∧
      (supplyBatchLedger before env entries writes (legs.map Prod.snd)).markets =
        applySupplyWrites before.markets
          (writes.map fun cache => (cache.hub_asset, supplyWritePayload cache)) ∧
      (supplyBatchLedger before env entries writes (legs.map Prod.snd)).batches =
        (if legs.isEmpty then before.batches else before.batches ++ [legs.map Prod.snd]) := by
  obtain ⟨writes, accounting⟩ := supply_batch_accounting steps ready
  have returned : ops.supply.apply_batch env entries = ok (legs.map Prod.fst) := by
    simpa [events.emit_market_state_batch] using supply_batch_emits_then_returns steps
  exact ⟨writes, accounting, returned, by simp [supplyBatchLedger, commitSupplyBatch, returned],
    by simp [supplyBatchLedger, commitSupplyBatch, returned]⟩

/-- The modeled transaction discards the whole accounting projection on an
extracted failure, including when a later leg fails after earlier writes. -/
theorem supply_failure_rolls_back {env entries error}
    (before : SupplyLedger)
    (rejected : ops.supply.apply_batch env entries = fail error) :
    ∀ writes snapshots, supplyBatchLedger before env entries writes snapshots = before :=
  fun _ _ => by simp [supplyBatchLedger, rejected, commitSupplyBatch]

/-- A rejected generated batch retains the original market states and
published market batch events in the atomic source model. -/
theorem repeated_supply_rolls_back {env acceptedEntries legs entry rest result}
    (before : SupplyLedger)
    (steps : SupplyLegs env [] acceptedEntries legs)
    (applies : ops.supply.apply env entry = ok result)
    (repeated : wasSeen (legs.map (fun leg => leg.2.hub_asset)) result.2.hub_asset = ok true) :
    ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail .assertionFailure ∧
      ∀ writes snapshots,
        supplyBatchLedger before env (acceptedEntries ++ entry :: rest) writes snapshots = before := by
  have runs := supply_batch_rejects_repeated_market (rest := rest) steps applies
    (by simpa using repeated) [] []
  have rejected : ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail .assertionFailure := by
    unfold ops.supply.apply_batch ops.run_batch_with
    simp [renew_instance_eq, aeneas_pool_shim.Vec.new, aeneas_pool_shim.Vec.iter, runs]
  exact ⟨rejected, supply_failure_rolls_back before rejected⟩

/-- A leg error after any successful prefix stops the generated batch before
its final event. The accounting projection restores the pre-batch ledger. -/
theorem supply_batch_leg_failure {env acceptedEntries legs entry rest error}
    (before : SupplyLedger)
    (steps : SupplyLegs env [] acceptedEntries legs)
    (failed : ops.supply.apply env entry = fail error) :
    ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail error ∧
      ∀ writes snapshots,
        supplyBatchLedger before env (acceptedEntries ++ entry :: rest) writes snapshots = before := by
  have failsAfterPrefix {seen accepted legs} (prefixSteps : SupplyLegs env seen accepted legs)
      (results : List Mutation) (snapshots : List Snapshot) :
      ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
        (accepted ++ entry :: rest) env true () results snapshots seen = fail error := by
    induction prefixSteps generalizing results snapshots with
    | nil =>
      simp only [List.nil_append]
      unfold ops.run_batch_with_loop
      rw [loop]
      simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation.apply, failed]
    | cons applies fresh _ ih =>
      simp only [List.cons_append]
      rw [supply_loop_cons applies fresh]
      exact ih _ _
  have rejected : ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail error := by
    unfold ops.supply.apply_batch ops.run_batch_with
    simp [renew_instance_eq, aeneas_pool_shim.Vec.new, aeneas_pool_shim.Vec.iter,
      failsAfterPrefix steps [] []]
  exact ⟨rejected, supply_failure_rolls_back before rejected⟩

/-- Candidate source branch specification for both zero and positive credit.
The leg correspondence contains the accounting, rounding and frame facts for
each input, in order, and the ledger is the source accounting projection. -/
def supplyBatchCredit : Prop :=
  ∀ env entries mutations (before : SupplyLedger),
    (∀ entry ∈ entries, SupplyMarketReady env entry) →
    ops.supply.apply_batch env entries = ok mutations →
    ∃ legs writes,
      SupplyLegs env [] entries legs ∧ mutations = legs.map Prod.fst ∧
      List.Forall₂ (fun (entry, result) cache => SupplyLegAccounting env entry result cache)
        (entries.zip legs) writes ∧
      (supplyBatchLedger before env entries writes (legs.map Prod.snd)).markets =
        applySupplyWrites before.markets
          (writes.map fun cache => (cache.hub_asset, supplyWritePayload cache)) ∧
      (supplyBatchLedger before env entries writes (legs.map Prod.snd)).batches =
        (if legs.isEmpty then before.batches else before.batches ++ [legs.map Prod.snd])

theorem supply_batch_credit : supplyBatchCredit := by
  intro env entries mutations before ready returned
  obtain ⟨legs, steps, exactMutations⟩ := supply_batch_invert returned
  obtain ⟨writes, accounting, _, markets, batches⟩ := supply_batch_spec before steps ready
  exact ⟨legs, writes, steps, exactMutations, accounting, markets, batches⟩

def supplyBatchEmpty : Prop :=
  ∀ env (before : SupplyLedger),
    ops.supply.apply_batch env [] = ok [] ∧ supplyBatchLedger before env [] [] [] = before

theorem supply_batch_empty : supplyBatchEmpty := by
  intro env before
  have returned : ops.supply.apply_batch env [] = ok [] := by
    simpa [events.emit_market_state_batch] using
      supply_batch_emits_then_returns (SupplyLegs.nil (env := env) [])
  exact ⟨returned, by cases before; simp [supplyBatchLedger, commitSupplyBatch, returned]; rfl⟩

def supplyBatchRepeat : Prop :=
  ∀ env (before : SupplyLedger) acceptedEntries legs entry rest result,
    SupplyLegs env [] acceptedEntries legs →
    ops.supply.apply env entry = ok result →
    wasSeen (legs.map (fun leg => leg.2.hub_asset)) result.2.hub_asset = ok true →
    ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail .assertionFailure ∧
      ∀ writes snapshots,
        supplyBatchLedger before env (acceptedEntries ++ entry :: rest) writes snapshots = before

theorem supply_batch_repeat : supplyBatchRepeat := by
  intro env before acceptedEntries legs entry rest result accepted applied repeated
  exact repeated_supply_rolls_back before accepted applied repeated

def supplyBatchMintGuard : Prop :=
  ∀ env (before : SupplyLedger) acceptedEntries legs entry rest cache position minted,
    SupplyLegs env [] acceptedEntries legs →
    ops.load_leg env entry.action = ok (cache, position) →
    guards.require_backed_market env cache = ok () →
    market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = ok minted →
    0 < entry.action.amount.val →
    (minted.val ≤ 0 →
      ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail .assertionFailure ∧
      ∀ writes snapshots,
        supplyBatchLedger before env (acceptedEntries ++ entry :: rest) writes snapshots = before) ∧
    (PoolInv cache → cache.params.asset_decimals.val ≤ 18 → 0 < minted.val)

theorem supply_batch_mint_guard : supplyBatchMintGuard := by
  intro env before acceptedEntries legs entry rest cache position minted steps loaded backed scaled positive
  obtain ⟨rejects, unreachable⟩ :=
    supply_mint_guard env entry cache position minted loaded backed scaled positive
  exact ⟨fun nonpositive => supply_batch_leg_failure before steps (rejects nonpositive), unreachable⟩

def supplyBatchCeiling : Prop :=
  ∀ env (before : SupplyLedger) acceptedEntries legs entry rest,
    SupplyLegs env [] acceptedEntries legs →
    SupplyCeilingRejection env entry →
    ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail .assertionFailure ∧
      ∀ writes snapshots,
        supplyBatchLedger before env (acceptedEntries ++ entry :: rest) writes snapshots = before

theorem supply_batch_ceiling : supplyBatchCeiling := by
  intro env before acceptedEntries legs entry rest steps rejected
  obtain ⟨_, _, _, _, _, loaded, backed, scaled, mintAllowed, added, total, invariant, exceeds⟩ := rejected
  have failure : ops.supply.apply env entry = fail .assertionFailure := by
    simp [ops.supply.apply, supply_prepare_after_mint loaded backed scaled mintAllowed added total,
      supply_entry_ceiling_rejects (env := env) invariant exceeds]
  exact supply_batch_leg_failure before steps failure

/-- Either reached scaling error stops the generated batch after its
successful prefix and restores the source accounting projection. -/
theorem supply_batch_scaling_failure {env acceptedEntries legs entry rest failure}
    (before : SupplyLedger)
    (steps : SupplyLegs env [] acceptedEntries legs)
    (reached : ReachedSupplyScalingFailure env entry failure) :
    ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail failure.sourceError ∧
      ∀ writes snapshots,
        supplyBatchLedger before env (acceptedEntries ++ entry :: rest) writes snapshots = before :=
  supply_batch_leg_failure before steps (by
    simp [ops.supply.apply, reached_supply_scaling_rejects reached])

private theorem supply_zero_index_impossible_after_sync {env entry cache}
    (synced : ops.synced_market env entry.action.hub_asset = ok cache)
    (positive : 0 < cache.supply_index.val) : ¬ ReachedSupplyScalingFailure env entry .zeroIndex := by
  intro rejected
  obtain ⟨loadedCache, _, loaded, _, _, _, zero⟩ := rejected
  unfold ops.load_leg at loaded
  obtain ⟨_, _, remaining⟩ := bind_eq_ok loaded
  obtain ⟨_, _, remaining⟩ := bind_eq_ok remaining
  rw [synced, bind_ok] at remaining
  simp only [ray_from_same, bind_ok, ok.injEq, Prod.mk.injEq] at remaining
  rw [remaining.1, zero] at positive
  simp at positive

/-- On a synchronized market satisfying the accounting invariant, the
mint divisor is positive. The loaded leg uses that same cache. -/
theorem supply_zero_index_unreachable {env entry}
    (ready : SupplyMarketReady env entry) :
    ¬ ReachedSupplyScalingFailure env entry .zeroIndex := by
  obtain ⟨_, synced, invariant, _, _⟩ := ready
  exact supply_zero_index_impossible_after_sync synced invariant.si_pos

/-- Starting with the cache actually loaded by Supply, accrual succeeds and
the mint divisor remains positive throughout every permitted elapsed time. -/
theorem supply_zero_index_impossible_from_market_load {env entry initial}
    (loaded : market_cache.Cache.load env entry.action.hub_asset = ok initial)
    (valid : AccrualDomain initial) : ¬ ReachedSupplyScalingFailure env entry .zeroIndex := by
  obtain ⟨synced, ran, preserved⟩ := spec_imp_eq_ok (global_sync_spec env initial valid)
  have read : ops.synced_market env entry.action.hub_asset = ok synced := by
    simp [ops.synced_market, loaded, ran]
  apply supply_zero_index_impossible_after_sync read
  rcases preserved with ⟨_, rfl⟩ | ⟨_, _, after, _, domain, rfl⟩
  · exact valid.si_pos
  · exact domain.si_pos

def supplyBatchZeroIndex : Prop :=
  ∀ env (before : SupplyLedger) acceptedEntries legs entry rest,
    SupplyLegs env [] acceptedEntries legs →
    (ReachedSupplyScalingFailure env entry .zeroIndex →
      ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail .assertionFailure ∧
      ∀ writes snapshots,
        supplyBatchLedger before env (acceptedEntries ++ entry :: rest) writes snapshots = before) ∧
    (∀ initial, market_cache.Cache.load env entry.action.hub_asset = ok initial →
      AccrualDomain initial → ¬ ReachedSupplyScalingFailure env entry .zeroIndex)

theorem supply_batch_zero_index : supplyBatchZeroIndex := by
  intro env before acceptedEntries legs entry rest accepted
  exact ⟨supply_batch_scaling_failure before accepted,
    fun _ loaded valid => supply_zero_index_impossible_from_market_load loaded valid⟩

end PoolAeneas.Proofs
