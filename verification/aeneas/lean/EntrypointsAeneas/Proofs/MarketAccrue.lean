import EntrypointsAeneas.Funs
import SorobanLeanAeneas.ResultLemmas

open Aeneas Aeneas.Std Result
open entrypoints_aeneas
open SorobanLeanAeneas.ResultLemmas

namespace EntrypointsAeneas.Proofs.MarketAccrue

/-- The exact raw pool-state payload assembled by the extracted production
`Cache.commit`. Its timestamp is the last accrual time, not the event time. -/
def commitRaw (cache : pool_ops_aeneas.market_cache.Cache) :
    common.types.pool.PoolStateRaw :=
  { supplied := cache.supplied, borrowed := cache.borrowed,
    revenue := cache.revenue, borrow_index := cache.borrow_index,
    supply_index := cache.supply_index, last_timestamp := cache.last_timestamp,
    cash := cache.cash }

/-- The extracted production state reader selects the persistent `State`
key for this market. Its generic SDK get remains an external read. -/
theorem read_state_of_persistent_get
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : common.types.pool.HubAssetKey)
    (raw : common.types.pool.PoolStateRaw)
    (hGet : hostPersistentGet common.types.pool.PoolStateRaw
      (common.types.pool.PoolKey.State key) = ok (some raw)) :
    pool_ops_aeneas.storage.read_state env key = ok raw := by
  simp [pool_ops_aeneas.storage.read_state,
    entrypoints_soroban_sdk_aeneas_shim.Env.storage,
    entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
    common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    core.clone.impls.CloneU32.clone, lift,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.get, hGet,
    core.option.Option.unwrap_or_else]

/-- The extracted production writer forwards the unchanged raw payload to
the persistent `State` key for this market. This equality does not interpret
the SDK set as a ledger mutation. -/
theorem write_state_routes_to_state_slot
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : common.types.pool.HubAssetKey)
    (raw : common.types.pool.PoolStateRaw) :
    pool_ops_aeneas.storage.write_state env key raw =
      entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set ⟨0#u64⟩
        (common.types.pool.PoolKey.State key) raw := by
  simp only [pool_ops_aeneas.storage.write_state,
    entrypoints_soroban_sdk_aeneas_shim.Env.storage,
    entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent,
    common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    core.clone.impls.CloneU32.clone, lift, bind_ok]

/-- Factor the generated commit into its raw storage payload and event
snapshot. The external write remains a separate effect to interpret. -/
theorem commit_eq_write_raw_then_snapshot
    (cache : pool_ops_aeneas.market_cache.Cache) :
    pool_ops_aeneas.market_cache.Cache.commit cache =
      (do
        pool_ops_aeneas.storage.write_state cache.env cache.hub_asset
          (commitRaw cache)
        pool_ops_aeneas.market_cache.report.Cache.snapshot cache) := by
  simp [pool_ops_aeneas.market_cache.Cache.commit, commitRaw,
    common.math.fp.Ray.raw, bind_ok]

/-- `Cache.commit` sends all seven accounting fields through the production
storage writer before constructing the event snapshot. -/
theorem commit_eq_persistent_set_then_snapshot
    (cache : pool_ops_aeneas.market_cache.Cache) :
    pool_ops_aeneas.market_cache.Cache.commit cache =
      (do
        entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set ⟨0#u64⟩
          (common.types.pool.PoolKey.State cache.hub_asset)
          (commitRaw cache)
        pool_ops_aeneas.market_cache.report.Cache.snapshot cache) := by
  rw [commit_eq_write_raw_then_snapshot,
    write_state_routes_to_state_slot]

/-- The state payload preserves every financial field of the cache. -/
theorem commitRaw_fields (cache : pool_ops_aeneas.market_cache.Cache) :
    (commitRaw cache).supplied = cache.supplied ∧
    (commitRaw cache).borrowed = cache.borrowed ∧
    (commitRaw cache).revenue = cache.revenue ∧
    (commitRaw cache).borrow_index = cache.borrow_index ∧
    (commitRaw cache).supply_index = cache.supply_index ∧
    (commitRaw cache).last_timestamp = cache.last_timestamp ∧
    (commitRaw cache).cash = cache.cash := by
  simp [commitRaw]

/-- Once external storage and time reads are interpreted, the generated
`Cache.load` builds its cache from those exact values. -/
theorem load_eq_of_external_reads
    (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : common.types.pool.HubAssetKey)
    (rawParams : common.types.pool.MarketParamsRaw)
    (rawState : common.types.pool.PoolStateRaw)
    (params : common.types.pool.MarketParams)
    (state : common.types.pool.PoolState) (now : Std.U64)
    (hParams : pool_ops_aeneas.storage.read_params env key = ok rawParams)
    (hState : pool_ops_aeneas.storage.read_state env key = ok rawState)
    (hParamsDecode :
      common.types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from
        rawParams = ok params)
    (hStateDecode :
      common.types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from
        rawState = ok state)
    (hTime : pool_ops_aeneas.time.now_ms env = ok now) :
    pool_ops_aeneas.market_cache.Cache.load env key = ok
      { env := env, hub_asset := key, params := params,
        last_timestamp := state.last_timestamp, current_timestamp := now,
        supplied := state.supplied, borrowed := state.borrowed,
        revenue := state.revenue, borrow_index := state.borrow_index,
        supply_index := state.supply_index, cash := state.cash } := by
  simp [pool_ops_aeneas.market_cache.Cache.load, hParams, hState,
    hParamsDecode, hStateDecode, hTime,
    pool_ops_aeneas.storage.renew_market,
    entrypoints_soroban_sdk_aeneas_shim.Env.Insts.CoreCloneClone.clone,
    common.types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
    entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    Aeneas.Std.lift]

/-- The production raw-state conversion used by `Cache.load` preserves all
stored amounts, indexes, cash, and the last accrual time. -/
def decodedPoolState (raw : common.types.pool.PoolStateRaw) :
    common.types.pool.PoolState :=
  { supplied := raw.supplied, borrowed := raw.borrowed,
    revenue := raw.revenue, borrow_index := raw.borrow_index,
    supply_index := raw.supply_index, last_timestamp := raw.last_timestamp,
    cash := raw.cash }

theorem decodePoolState_eq (raw : common.types.pool.PoolStateRaw) :
    common.types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from raw =
      ok (decodedPoolState raw) := by
  simp [common.types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from,
    decodedPoolState, common.math.fp.Ray.from]

/-- The exact accounting and event sequence in one generated `ops::market::accrue`
iteration. Storage and event effects retain their external interpretations. -/
def marketAccrueStep (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : common.types.pool.HubAssetKey) : Result Unit := do
  let cache ← pool_ops_aeneas.market_cache.Cache.load env key
  let synced ← pool_ops_aeneas.interest.global_sync env cache
  let snapshot ← pool_ops_aeneas.market_cache.Cache.commit synced
  pool_ops_aeneas.events.emit_market_state env snapshot

theorem accrue_loop_nil (env : entrypoints_soroban_sdk_aeneas_shim.Env) :
    pool_ops_aeneas.ops.market.accrue_loop [] env = ok () := by
  unfold pool_ops_aeneas.ops.market.accrue_loop
  rw [loop]
  simp [pool_ops_aeneas.ops.market.accrue_loop.body,
    entrypoints_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    SorobanLeanAeneas.SdkModels.Vec.iter_next]

theorem accrue_loop_cons (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : common.types.pool.HubAssetKey)
    (rest : List common.types.pool.HubAssetKey) :
    pool_ops_aeneas.ops.market.accrue_loop (key :: rest) env =
      (do
        let _ ← marketAccrueStep env key
        pool_ops_aeneas.ops.market.accrue_loop rest env) := by
  change loop (fun iter1 => pool_ops_aeneas.ops.market.accrue_loop.body env iter1)
    (key :: rest) = _
  have hBody : pool_ops_aeneas.ops.market.accrue_loop.body env (key :: rest) =
      (do
        let _ ← marketAccrueStep env key
        ok (ControlFlow.cont rest)) := by
    simp [pool_ops_aeneas.ops.market.accrue_loop.body, marketAccrueStep,
      entrypoints_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      SorobanLeanAeneas.SdkModels.Vec.iter_next, Std.bind_assoc]
  rw [loop]
  rw [hBody]
  simp only [Std.bind_assoc, bind_ok]
  rfl

def runMarketAccrue (env : entrypoints_soroban_sdk_aeneas_shim.Env) :
    List common.types.pool.HubAssetKey → Result Unit
  | [] => ok ()
  | key :: rest => do
      let _ ← marketAccrueStep env key
      runMarketAccrue env rest

theorem accrue_loop_eq_runMarketAccrue (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (keys : List common.types.pool.HubAssetKey) :
    pool_ops_aeneas.ops.market.accrue_loop keys env = runMarketAccrue env keys := by
  induction keys with
  | nil => simp [accrue_loop_nil, runMarketAccrue]
  | cons key rest ih => rw [accrue_loop_cons, runMarketAccrue, ih]

/-- A successful source iteration obtained a cache, synchronized it, committed
the resulting snapshot, and emitted the market event in that order. -/
theorem marketAccrueStep_success (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (key : common.types.pool.HubAssetKey)
    (h : marketAccrueStep env key = ok ()) :
    ∃ cache synced snapshot,
      pool_ops_aeneas.market_cache.Cache.load env key = ok cache ∧
      pool_ops_aeneas.interest.global_sync env cache = ok synced ∧
      pool_ops_aeneas.market_cache.Cache.commit synced = ok snapshot ∧
      pool_ops_aeneas.events.emit_market_state env snapshot = ok () := by
  unfold marketAccrueStep at h
  obtain ⟨cache, hLoad, h⟩ := bind_eq_ok h
  obtain ⟨synced, hSync, h⟩ := bind_eq_ok h
  obtain ⟨snapshot, hCommit, hEvent⟩ := bind_eq_ok h
  exact ⟨cache, synced, snapshot, hLoad, hSync, hCommit, hEvent⟩

theorem runMarketAccrue_success_each (env : entrypoints_soroban_sdk_aeneas_shim.Env) :
    ∀ (keys : List common.types.pool.HubAssetKey),
      runMarketAccrue env keys = ok () →
      ∀ key ∈ keys, marketAccrueStep env key = ok () := by
  intro keys
  induction keys with
  | nil => simp
  | cons first rest ih =>
    intro h key hMem
    simp only [runMarketAccrue] at h
    obtain ⟨u, hFirst, hRest⟩ := bind_eq_ok h
    cases u
    rcases List.mem_cons.mp hMem with rfl | hIn
    · exact hFirst
    · exact ih hRest key hIn

/-- Successful execution of the extracted production `ops::market::accrue`
loop processes every requested key, including repeated keys. The external
storage model does not itself carry inter-iteration host state. -/
theorem market_accrue_success_each (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (keys : List common.types.pool.HubAssetKey)
    (h : pool_ops_aeneas.ops.market.accrue env keys = ok ()) :
    ∀ key ∈ keys, marketAccrueStep env key = ok () := by
  unfold pool_ops_aeneas.ops.market.accrue at h
  obtain ⟨u, _, hTail⟩ := bind_eq_ok h
  cases u
  simp only [entrypoints_soroban_sdk_aeneas_shim.Vec.iter, SorobanLeanAeneas.SdkModels.Vec.iter,
    bind_ok] at hTail
  rw [accrue_loop_eq_runMarketAccrue] at hTail
  exact runMarketAccrue_success_each env keys hTail

end EntrypointsAeneas.Proofs.MarketAccrue
