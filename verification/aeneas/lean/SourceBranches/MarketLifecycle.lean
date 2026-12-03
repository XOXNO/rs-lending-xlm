import PoolAeneas.Proofs.SupplyBatch
import SourceBranches.MarketAdmin
import SourceBranches.MarketLoad

open Aeneas Aeneas.Std Result
open pool_aeneas PoolAeneas.Proofs
open SourceBranches.MarketAdmin

namespace SourceBranches.MarketLifecycle

/-- Creation validates before consulting market presence, and rejects a
duplicate before using the timestamp. Effects are abstracted by the shim. -/
theorem create_outcome (env : aeneas_pool_shim.Env) (hub : U32)
    (params : types.pool.MarketParamsRaw) :
    ops.market.create env hub params = (do
      validationResult (firstRejection params)
      let existsAlready ← storage.market_exists env { hub_id := hub, asset := params.asset_id }
      massert (¬ existsAlready)
      let _ ← time.now_ms env
      ok ()) := by
  have checked := verify_params env params
  simp only [ops.market.create, renew_instance_eq, bind_ok, checked,
    aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, storage.write_params,
    ops.market.initial_state, storage.write_state, storage.renew_market, events.emit_market_params]

def createDuplicate : Prop :=
  ∀ env hub (params : types.pool.MarketParamsRaw),
    firstRejection params = none →
    storage.market_exists env { hub_id := hub, asset := params.asset_id } = ok true →
    ops.market.create env hub params = fail .assertionFailure

theorem create_duplicate : createDuplicate := by
  intro env hub params valid existsAlready
  simp [create_outcome, valid, existsAlready, validationResult, massert]

def createTimestampOverflow : Prop :=
  ∀ env hub (params : types.pool.MarketParamsRaw),
    firstRejection params = none →
    storage.market_exists env { hub_id := hub, asset := params.asset_id } = ok false →
    2^64 ≤ env.timestampSeconds.val * 1000 →
    ops.market.create env hub params = fail .integerOverflow

theorem create_timestamp_overflow : createTimestampOverflow := by
  intro env hub params valid vacant overflow
  simp [create_outcome, valid, vacant, validationResult, massert, MarketLoad.timestamp_conversion_overflow overflow]

def createInitializes : Prop :=
  ∀ env hub (params : types.pool.MarketParamsRaw) now,
    firstRejection params = none →
    storage.market_exists env { hub_id := hub, asset := params.asset_id } = ok false →
    time.now_ms env = ok now →
    ops.market.create env hub params = ok () ∧
    ∃ state, ops.market.initial_state now = ok state ∧
      state.supplied.val = 0 ∧ state.borrowed.val = 0 ∧ state.revenue.val = 0 ∧
      state.cash.val = 0 ∧ state.borrow_index.val = 10^27 ∧ state.supply_index.val = 10^27 ∧
      state.last_timestamp = now

theorem create_initializes : createInitializes := by
  intro env hub params now valid vacant timestamp
  refine ⟨by simp [create_outcome, valid, vacant, timestamp, validationResult, massert], ?_⟩
  refine ⟨_, rfl, ?_⟩
  simp [constants.shared.RAY]

/-- If the storage adapter returns the initial row, the generated loader
establishes the same accounting invariant used by the Pool mutation proofs. -/
theorem load_initial_state_inv {env key now state cache}
    (initial : ops.market.initial_state now = ok state)
    (stored : storage.read_state env key = ok state)
    (loaded : market_cache.Cache.load env key = ok cache) : PoolInv cache := by
  obtain ⟨supplied, borrowed, revenue, borrowIndex, supplyIndex, cash, _⟩ :=
    load_ok env key state cache stored loaded
  simp only [ops.market.initial_state, ok.injEq] at initial
  subst state
  refine ⟨?_, ?_, ?_, ?_, ?_, ?_⟩
  · simp [SharesInv, supplied, revenue, borrowed]
  · simp [cash]
  · norm_num [supplyIndex, constants.shared.RAY]
  · norm_num [supplyIndex, constants.shared.RAY]
  · norm_num [borrowIndex, constants.shared.RAY]
  · norm_num [borrowIndex, constants.shared.RAY]

/-- The first sync of a newly initialized market preserves the accounting
invariant at any later ledger for which the modeled load succeeds. -/
theorem sync_initial_market {env key now raw state cache}
    (verified : raw.verify env = ok ())
    (initial : ops.market.initial_state now = ok state)
    (storedParams : storage.read_params env key = ok raw)
    (storedState : storage.read_state env key = ok state)
    (loaded : market_cache.Cache.load env key = ok cache) :
    ops.synced_market env key ⦃ next => PoolInv next ∧ next.cash = cache.cash ∧
      next.params = cache.params ⦄ := by
  have invariant := load_initial_state_inv initial storedState loaded
  obtain ⟨params, converted, valid, _, _⟩ := verified_params_admit_accrual verified
  have loadedParams : cache.params = params := by
    unfold market_cache.Cache.load at loaded
    simp only [storedParams, storedState, storage.renew_market, bind_ok] at loaded
    obtain ⟨_, _, decoded⟩ := bind_eq_ok loaded
    simp only [converted, bind_ok] at decoded
    obtain ⟨_, _, timestamp⟩ := bind_eq_ok decoded
    obtain ⟨_, _, clonedEnv⟩ := bind_eq_ok timestamp
    obtain ⟨_, _, built⟩ := bind_eq_ok clonedEnv
    exact congrArg market_cache.Cache.params (Result.ok_injective built).symm
  have validLoaded : PoolAeneas.RatesProofs.ValidRateModel cache.params := by
    rw [loadedParams]
    exact valid
  apply WP.spec_mono (synced_market_spec env key cache loaded invariant validLoaded)
  rintro next ⟨nextInv, cash, params, _, _, _⟩
  exact ⟨nextInv, cash, params⟩

/-- Accrual under the old model precedes replacing and validating the rate
fields. The source write and event stubs have no persistent effects. -/
def replaceOutcome : Prop :=
  ∀ env key cache (previous : types.pool.MarketParamsRaw) (model : types.pool.InterestRateModel),
    ops.synced_market env key = ok cache → storage.read_params env key = ok previous →
    ∃ updated, ops.market.apply_rate_model previous model = ok updated ∧
      updated.asset_id = previous.asset_id ∧ updated.asset_decimals = previous.asset_decimals ∧
      updated.rate_model_view = ok model ∧
      ops.market.replace_rate_model env key model = validationResult (firstRejection updated)

theorem replace_outcome : replaceOutcome := by
  intro env key cache previous model synced read
  obtain ⟨updated, applied⟩ : ∃ updated, ops.market.apply_rate_model previous model = ok updated := ⟨_, rfl⟩
  have fields : updated.asset_id = previous.asset_id ∧ updated.asset_decimals = previous.asset_decimals ∧
      updated.rate_model_view = ok model := by
    unfold ops.market.apply_rate_model at applied
    have equal := Result.ok_injective applied
    subst updated
    exact ⟨rfl, rfl, by cases model; rfl⟩
  refine ⟨updated, applied, fields.1, fields.2.1, fields.2.2, ?_⟩
  have checked := verify_params env updated
  simp only [ops.market.replace_rate_model, ops.renewed_market, renew_instance_eq, bind_ok, synced,
    commit_eq, read, applied, storage.write_params, checked, events.emit_market_params]
  cases firstRejection updated <;> simp [validationResult]

/-- The extracted loop commits and emits the reached market before
continuing in input order. Even a repeated key receives its own load. The
adapter abstracts persistent writes, TTL renewal and publication. -/
theorem accrue_cons_of_synced (env : aeneas_pool_shim.Env)
    (key : types.pool.HubAssetKey) (rest : List types.pool.HubAssetKey)
    {loaded synced : market_cache.Cache}
    (read : market_cache.Cache.load env key = ok loaded)
    (sync : interest.global_sync env loaded = ok synced) :
    ops.market.accrue env (key :: rest) = (do
      events.emit_market_state env (snapOf synced)
      ops.market.accrue env rest) := by
  have oneStep :
      ops.market.accrue_loop.body env (key :: rest) = ok (ControlFlow.cont rest) := by
    simp [ops.market.accrue_loop.body,
      aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      read, sync, commit_eq, events.emit_market_state]
  simp only [ops.market.accrue, renew_instance_eq, bind_ok, aeneas_pool_shim.Vec.iter,
    events.emit_market_state]
  conv => lhs; unfold ops.market.accrue_loop; rw [loop]
  simp only [oneStep, bind_ok]
  rfl

def accrueEmpty : Prop :=
  ∀ env, ops.market.accrue env [] = ok ()

theorem accrue_empty : accrueEmpty := by
  intro env
  simp only [ops.market.accrue, renew_instance_eq, bind_ok, aeneas_pool_shim.Vec.iter]
  unfold ops.market.accrue_loop
  rw [loop]
  simp [ops.market.accrue_loop.body,
    aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

def accrueUnchangedTimestamp : Prop :=
  ∀ env key rest (loaded : market_cache.Cache),
    market_cache.Cache.load env key = ok loaded →
    loaded.current_timestamp.val ≤ loaded.last_timestamp.val →
    ops.market.accrue env (key :: rest) = (do
      events.emit_market_state env (snapOf loaded)
      ops.market.accrue env rest)

theorem accrue_unchanged_timestamp : accrueUnchangedTimestamp := by
  intro env key rest loaded read noElapsed
  exact accrue_cons_of_synced env key rest read (global_sync_noop env loaded noElapsed)

private theorem sync_after_chunks (env : aeneas_pool_shim.Env)
    {initial last : market_cache.Cache} {capped : Bool}
    (elapsed : initial.last_timestamp.val < initial.current_timestamp.val)
    (chunks : interest.global_sync_loop
      (core.num.U64.saturating_sub initial.current_timestamp initial.last_timestamp)
      env initial false = ok (last, capped)) :
    interest.global_sync env initial = (do
      if capped then events.emit_market_value_ceiling env last.hub_asset else ok ()
      ok { last with last_timestamp := last.current_timestamp }) := by
  unfold interest.global_sync market_cache.Cache.needs_accrual
  have nonzero : (core.num.U64.saturating_sub initial.current_timestamp initial.last_timestamp).val ≠ 0 := by
    rw [sat_sub_u64_val]
    omega
  cases capped <;> simp [elapsed_val, nonzero, chunks, market_cache.Cache.mark_accrued,
    market_cache.Cache.impl.hub_asset, events.emit_market_value_ceiling]

def accruePositive : Prop :=
  ∀ env key rest (loaded : market_cache.Cache),
    market_cache.Cache.load env key = ok loaded → AccrualDomain loaded →
    loaded.last_timestamp.val < loaded.current_timestamp.val →
    ∃ (last : market_cache.Cache) (capped : Bool),
      AccrualProgress env (loaded.current_timestamp.val - loaded.last_timestamp.val) loaded 0 last capped ∧
      ChunkPost loaded last ∧ AccrualDomain last ∧
      (let synced := { last with last_timestamp := last.current_timestamp }
       synced.last_timestamp = loaded.current_timestamp ∧
       ops.market.accrue env (key :: rest) = (do
         if capped then events.emit_market_value_ceiling env last.hub_asset else ok ()
         events.emit_market_state env (snapOf synced)
         ops.market.accrue env rest))

theorem accrue_positive : accruePositive := by
  intro env key rest loaded read domain elapsed
  obtain ⟨⟨last, capped⟩, ran, progress, post, admitted⟩ := spec_imp_eq_ok
    (global_sync_loop_records_chunks env loaded
      (core.num.U64.saturating_sub loaded.current_timestamp loaded.last_timestamp) domain)
  refine ⟨last, capped, ?_, post, admitted, ?_, ?_⟩
  · simpa only [sat_sub_u64_val] using progress
  · obtain ⟨_, _, _, _, _, _, _, _, _, frame⟩ := post
    simpa using congrArg market_cache.Cache.current_timestamp frame
  · have synced : interest.global_sync env loaded = ok { last with last_timestamp := last.current_timestamp } := by
      rw [sync_after_chunks env elapsed ran]
      cases capped <;> simp [events.emit_market_value_ceiling]
    rw [accrue_cons_of_synced env key rest read synced]
    cases capped <;> simp [events.emit_market_value_ceiling]

def accrueValueCapped : Prop :=
  ∀ env key rest (loaded last : market_cache.Cache),
    market_cache.Cache.load env key = ok loaded →
    loaded.last_timestamp.val < loaded.current_timestamp.val →
    interest.global_sync_loop
      (core.num.U64.saturating_sub loaded.current_timestamp loaded.last_timestamp)
      env loaded false = ok (last, true) →
    ops.market.accrue env (key :: rest) = (do
      events.emit_market_value_ceiling env last.hub_asset
      events.emit_market_state env (snapOf { last with last_timestamp := last.current_timestamp })
      ops.market.accrue env rest)

theorem accrue_value_capped : accrueValueCapped := by
  intro env key rest loaded last read elapsed capped
  have synced : interest.global_sync env loaded = ok { last with last_timestamp := last.current_timestamp } := by
    simp [sync_after_chunks env elapsed capped, events.emit_market_value_ceiling]
  rw [accrue_cons_of_synced env key rest read synced]
  simp [events.emit_market_value_ceiling]

/-- On the admitted domain, the generated batch terminates for every
ordered input with successful loads, including repeated markets.
This excludes arithmetic overflow and division by zero after loading. -/
def accrueLoadedTotal : Prop :=
  ∀ env (keys : List types.pool.HubAssetKey),
    (∀ key ∈ keys, ∃ cache, market_cache.Cache.load env key = ok cache ∧ AccrualDomain cache) →
    ops.market.accrue env keys = ok ()

theorem accrue_loaded_total : accrueLoadedTotal := by
  intro env keys loaded
  induction keys with
  | nil => exact accrue_empty env
  | cons key rest continued =>
    obtain ⟨cache, read, admitted⟩ := loaded key (by simp)
    obtain ⟨synced, sync, _⟩ := spec_imp_eq_ok (global_sync_spec env cache admitted)
    rw [accrue_cons_of_synced env key rest read sync]
    simpa [events.emit_market_state] using
      continued (fun next present => loaded next (List.mem_cons_of_mem _ present))

/-- Once the old market loads in its accrual domain, the generated parameter
replacement can either succeed or reject at a validation assertion. This
excludes overflow and division by zero in both accrual and validation. -/
def replaceNoArithmeticFailure : Prop :=
  ∀ env key (model : types.pool.InterestRateModel) cache,
    market_cache.Cache.load env key = ok cache → AccrualDomain cache →
    ops.market.replace_rate_model env key model = ok () ∨
      ops.market.replace_rate_model env key model = fail .assertionFailure

theorem replace_no_arithmetic_failure : replaceNoArithmeticFailure := by
  intro env key model cache loaded admitted
  obtain ⟨synced, synchronized, _⟩ := spec_imp_eq_ok (global_sync_spec env cache admitted)
  have sync : ops.synced_market env key = ok synced := by
    simp [ops.synced_market, loaded, synchronized]
  unfold market_cache.Cache.load at loaded
  obtain ⟨prior, read, _⟩ := bind_eq_ok loaded
  obtain ⟨updated, _, _, _, _, outcome⟩ := replace_outcome env key synced prior model sync read
  rw [outcome]
  cases firstRejection updated <;> simp [validationResult]

end SourceBranches.MarketLifecycle
