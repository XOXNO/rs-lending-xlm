import NativeSupplyStorage

namespace LendingVerification.NativePoolSupplyAccounting

open Aeneas.Std SorobanLean.Host pool_aeneas
open NativeStorageProtocol28.NativeStorageHas
open PoolSupplyHost (Entry Key Mutation Snapshot SupplyError)
open NativeSupplyStorage

structure Context where
  ledger : GuestLedger.Context
  info : LedgerContext.Info
  address : Nat → RuntimeVal
  addressId : RuntimeVal → Option Nat
  costs : Budget.Schedule
  storageEffects : StorageAdmission.Effects
  admission : StorageAdmission.Admitted
  maxEntryTtl : U32
  depth : Nat
  compareRemaining : MapLookup.ScValComparison
  contract : MapLookup.ContractId
  conversions : PoolStorageConversions

abbrev State := CachedPoolEffects × Budget.Meter
abbrev Step := ExceptT SupplyError (StateM State)

private def effect (ctx : Context) (op : PoolSupplyHost.SupplyHostOp) : Step Unit :=
  ExceptT.mk fun (state, meter) =>
    let (result, charged) := cachedPoolStep ctx.ledger ctx.address ctx.costs ctx.storageEffects
      ctx.admission ctx.maxEntryTtl ctx.depth ctx.compareRemaining ctx.contract ctx.conversions
      state meter (.effect op)
    match result with
    | .error error => (.error (.boundary error), (state, charged))
    | .ok next => (.ok (), (next, charged))

private def read (ctx : Context) (key : RuntimeVal) (decode : RuntimeVal → Option α) : Step α :=
  ExceptT.mk fun (state, meter) =>
    let view := projectAdmittedPoolRead ctx.admission ctx.ledger.storage ctx.contract state.effects.accounting.store
    let (result, cache, charged) := runPoolReadWithDecodedEntry ctx.costs ctx.storageEffects view
      ctx.depth ctx.compareRemaining ctx.contract key state.cache meter
    let next : CachedPoolEffects := {state with cache}
    match result with
    | .error error => (.error (.boundary error), (next, charged))
    | .ok value =>
      let (converted, finalMeter) := ctx.conversions.read key value charged
      let decoded := converted.bind fun _ =>
        match decode value with
        | some observed => .ok observed
        | none => .error .typeMismatch
      (decoded.mapError .boundary, (next, finalMeter))

structure ObservedMarket where
  params : aeneas_pool_shim.MarketParams
  state : aeneas_pool_shim.MarketState

/-- Take both accounting inputs from the metered reads before renewing TTL. -/
def loadMarket (ctx : Context) (key : Key) : Step ObservedMarket := do
  let paramsKey := PoolSupplyHost.paramsKey ctx.address key
  let marketKey := PoolSupplyHost.marketKey ctx.address key
  let params ← read ctx paramsKey (PoolSupplyHost.decodeParams ctx.addressId)
  let state ← read ctx marketKey PoolSupplyHost.decodeState
  effect ctx (.renewPersistent paramsKey)
  effect ctx (.renewPersistent marketKey)
  return ⟨params, state⟩

/-- Supply's extracted read callbacks consume the observations for this
market. The remaining fields keep the invocation's existing projection. -/
def observedEnv (base : aeneas_pool_shim.Env) (key : Key) (market : ObservedMarket) :
    aeneas_pool_shim.Env :=
  { base with
    params := fun hub asset =>
      if hub = key.hub_id ∧ asset = key.asset then .ok market.params else base.params hub asset
    state := fun hub asset =>
      if hub = key.hub_id ∧ asset = key.asset then .ok market.state else base.state hub asset }

theorem observed_env_uses_market (base : aeneas_pool_shim.Env) (key : Key)
    (market : ObservedMarket) :
    (observedEnv base key market).params key.hub_id key.asset = .ok market.params ∧
      (observedEnv base key market).state key.hub_id key.asset = .ok market.state := by
  simp [observedEnv]

theorem observed_env_matches_ledger {base key market}
    (params : base.params key.hub_id key.asset = .ok market.params)
    (state : base.state key.hub_id key.asset = .ok market.state) :
    observedEnv base key market = base := by
  cases base
  simp only [observedEnv, aeneas_pool_shim.Env.mk.injEq, true_and, and_true]
  constructor <;> (funext hub asset; split <;> simp_all)

private def accounting (result : Result α) : Step α :=
  match result.match with
  | .ok value => pure value
  | .vis (.fail error) _ => throw (.accounting error)
  | .div => throw .diverged

private def supplyAccrual (env : aeneas_pool_shim.Env) (key : Key) :
    Result (market_cache.Cache × Bool) := do
  let initial ← market_cache.Cache.load env key
  PoolSupplyHost.syncWithCeiling env initial

/-- The event and storage projection of the reached accrual, independent
of the meter. -/
def stageSupplyAccrual (ctx : Context) (env : aeneas_pool_shim.Env) (key : Key) (state : State) : State :=
  let events := match (supplyAccrual env key).match with
    | .ok (synced, capped) => PoolSupplyHost.recordAccruedMarket ctx.ledger ctx.address
        state.1.effects.accounting.events synced capped (PoolAeneas.Proofs.snapOf synced) false
    | _ => state.1.effects.accounting.events
  ({ state.1 with effects := { state.1.effects with accounting :=
    { state.1.effects.accounting with events } } }, state.2)

@[simp] theorem stage_supply_accrual_store (ctx : Context) (env : aeneas_pool_shim.Env)
    (key : Key) (state : State) :
    (stageSupplyAccrual ctx env key state).1.effects.accounting.store =
      state.1.effects.accounting.store := rfl

@[simp] theorem stage_supply_accrual_cache (ctx : Context) (env : aeneas_pool_shim.Env)
    (key : Key) (state : State) :
    (stageSupplyAccrual ctx env key state).1.cache = state.1.cache := rfl

theorem stage_supply_accrual_events {ctx env key state initial synced capped}
    (loaded : market_cache.Cache.load env key = .ok initial)
    (accrued : PoolSupplyHost.syncWithCeiling env initial = .ok (synced, capped)) :
    (stageSupplyAccrual ctx env key state).1.effects.accounting.events =
      PoolSupplyHost.recordAccruedMarket ctx.ledger ctx.address state.1.effects.accounting.events
        synced capped (PoolAeneas.Proofs.snapOf synced) false := by
  simp [stageSupplyAccrual, supplyAccrual, loaded, accrued]

/-- Successful SDK and Host charges for a reached ceiling event stage
exactly the same payload as the Pool accrual projection. -/
theorem capped_supply_accrual_matches_metered_append {ctx : Context}
    {env key state initial synced reached}
    (loaded : market_cache.Cache.load env key = .ok initial)
    (accrued : PoolSupplyHost.syncWithCeiling env initial = .ok (synced, true))
    (charged : PoolSupplyHost.runSupplyHostTrace ctx.ledger ctx.address ctx.costs state.1.effects state.2
      NativeSupplyBudget.ceilingEventCharges = (.ok state.1.effects, reached)) :
    NativeSupplyBudget.runContractEventAppend ctx.ledger ctx.address ctx.costs state.1.effects state.2
      PoolSupplyHost.valueCeilingTopics (PoolSupplyHost.valueCeilingPayload ctx.address synced.hub_asset)
      NativeSupplyBudget.ceilingEventCharges =
      (.ok (), (stageSupplyAccrual ctx env key state).1.effects, reached) := by
  rw [NativeSupplyBudget.contract_event_append_matches charged]
  simp [stageSupplyAccrual, supplyAccrual, loaded, accrued, PoolSupplyHost.recordAccruedMarket]

/-- Meter SDK object construction and the Host append for the reached
ceiling event before backing validation and the market write. -/
def publishSupplyAccrual (ctx : Context) (env : aeneas_pool_shim.Env) (key : Key) : Step Unit :=
  ExceptT.mk fun state =>
    match (supplyAccrual env key).match with
    | .ok (synced, true) =>
      let (status, effects, reached) := NativeSupplyBudget.runContractEventAppend ctx.ledger ctx.address
        ctx.costs state.1.effects state.2 PoolSupplyHost.valueCeilingTopics
        (PoolSupplyHost.valueCeilingPayload ctx.address synced.hub_asset)
        NativeSupplyBudget.ceilingEventCharges
      (status.mapError .boundary, {state.1 with effects}, reached)
    | _ => (.ok (), state)

theorem publish_supply_accrual_projects {ctx env key before after}
    (ran : (publishSupplyAccrual ctx env key).run before = (.ok (), after)) :
    after.1 = (stageSupplyAccrual ctx env key before).1 := by
  cases accrued : (supplyAccrual env key).match with
  | ok pair =>
    obtain ⟨synced, capped⟩ := pair
    cases capped
    · simp [publishSupplyAccrual, ExceptT.run, ExceptT.mk, accrued] at ran
      cases ran
      simp [stageSupplyAccrual, accrued, PoolSupplyHost.recordAccruedMarket]
    · rcases charged : PoolSupplyHost.runSupplyHostTrace ctx.ledger ctx.address ctx.costs
        before.1.effects before.2 NativeSupplyBudget.ceilingEventCharges with ⟨result, reached⟩
      cases result with
      | error error =>
        simp [publishSupplyAccrual, ExceptT.run, ExceptT.mk, accrued,
          NativeSupplyBudget.runContractEventAppend, charged, Except.mapError] at ran
        cases ran
      | ok next =>
        have same := NativeSupplyBudget.ceiling_event_charges_preserve_effects charged
        subst next
        simp [publishSupplyAccrual, ExceptT.run, ExceptT.mk, accrued,
          NativeSupplyBudget.runContractEventAppend, charged, Except.mapError] at ran
        cases ran
        simp [stageSupplyAccrual, accrued, PoolSupplyHost.recordAccruedMarket]
  | div =>
    simp [publishSupplyAccrual, ExceptT.run, ExceptT.mk, accrued] at ran
    cases ran
    simp [stageSupplyAccrual, accrued]
  | vis effect continuation =>
    simp [publishSupplyAccrual, ExceptT.run, ExceptT.mk, accrued] at ran
    cases ran
    simp [stageSupplyAccrual, accrued]

/-- The source calculation caps accrual and the first rejected event charge
determines the exact leg error and meter. No ledger effect has been staged by
the event itself at that point. -/
def SupplyAccrualChargeRejection (ctx : Context) (env : aeneas_pool_shim.Env) (key : Key)
    (before : State) (error : SupplyError) (after : State) : Prop :=
  ∃ initial synced failure,
    market_cache.Cache.load env key = .ok initial ∧
    PoolSupplyHost.syncWithCeiling env initial = .ok (synced, true) ∧
    error = .boundary (PoolSupplyHost.budgetError failure) ∧ after.1 = before.1 ∧
    NativeSupplyBudget.CeilingEventChargeFailure ctx.ledger ctx.address ctx.costs
      before.1.effects before.2 failure after.2

theorem publish_supply_accrual_charge_rejection {ctx env key before error after}
    (rejected : SupplyAccrualChargeRejection ctx env key before error after) :
    (publishSupplyAccrual ctx env key).run before = (.error error, after) := by
  obtain ⟨initial, synced, failure, loaded, accrued, rfl, effects, atCharge⟩ := rejected
  have capped : (supplyAccrual env key).match = .ok (synced, true) := by
    simp [supplyAccrual, loaded, accrued]
  have denied := NativeSupplyBudget.ceiling_event_charge_failure_iff.mpr ⟨failure, rfl, atCharge⟩
  have append := NativeSupplyBudget.contract_event_append_failure_rolls_back
    (topics := PoolSupplyHost.valueCeilingTopics)
    (payload := PoolSupplyHost.valueCeilingPayload ctx.address synced.hub_asset) denied
  simp only [publishSupplyAccrual, ExceptT.run, ExceptT.mk, capped, append, Except.mapError]
  rw [← effects]

private def prepareSupply (env : aeneas_pool_shim.Env) (entry : Entry) :
    Step (market_cache.Cache × math.fp.Ray) :=
  ExceptT.mk fun state =>
    (match (ops.supply.prepare env entry).match with
    | .ok prepared => .ok prepared
    | .vis (.fail error) _ => .error (PoolSupplyHost.classifySupplyFailure env entry error)
    | .div => .error .diverged, state)

def ledgerEnv (ctx : Context) (store : GuestLedger.Store) : aeneas_pool_shim.Env :=
  PoolSupplyHost.ledgerEnv ctx.ledger.storage store ctx.info.timestamp ctx.address ctx.addressId

structure Leg where
  observed : ObservedMarket
  committed : market_cache.Cache
  result : Mutation × Snapshot

private def commitLeg (ctx : Context) (entry : Entry) (market : ObservedMarket)
    (cache : market_cache.Cache) (position : math.fp.Ray) : Step Leg := do
  effect ctx (.write (PoolSupplyHost.marketKey ctx.address cache.hub_asset)
    (PoolSupplyHost.stateVal (PoolAeneas.Proofs.supplyWritePayload cache)))
  let snapshot ← accounting (market_cache.report.Cache.snapshot cache)
  accounting (market_cache.report.Cache.position_mutation cache position entry.action.amount) >>=
    fun mutation => pure ⟨market, cache, mutation, snapshot⟩

/-- Execute the extracted prepare step on the reached read payloads. Storage
commits the exact prepared cache before the snapshot and mutation are built. -/
def runLeg (ctx : Context) (entry : Entry) : Step Leg := do
  if entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0 then
    throw (.boundary (.hostError 0 14))
  let key := entry.action.hub_asset
  let before ← get
  let market ← loadMarket ctx key
  let env := observedEnv (ledgerEnv ctx before.1.effects.accounting.store) key market
  match PoolSupplyHost.poolClock env with
  | .error error => throw (.boundary error)
  | .ok _ =>
    publishSupplyAccrual ctx env key
    let (cache, position) ← prepareSupply env entry
    commitLeg ctx entry market cache position

private theorem run_bind (first : Step α) (next : α → Step β) (before : State) :
    (first >>= next).run before =
      match first.run before with
      | (.ok value, reached) => (next value).run reached
      | (.error error, reached) => (.error error, reached) := by
  rcases done : first.run before with ⟨status, nextState⟩
  change first before = (status, nextState) at done
  cases status <;> simp [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk,
    StateT.bind, StateT.pure, Pure.pure, done]

private theorem run_accounting (result : Result α) (state : State) :
    (accounting result).run state =
      (match result.match with
      | .ok value => .ok value
      | .vis (.fail error) _ => .error (.accounting error)
      | .div => .error .diverged, state) := by
  unfold accounting
  split <;> rfl

private theorem run_prepare_supply (env : aeneas_pool_shim.Env) (entry : Entry) (state : State) :
    (prepareSupply env entry).run state =
      (match (ops.supply.prepare env entry).match with
      | .ok prepared => .ok prepared
      | .vis (.fail error) _ => .error (PoolSupplyHost.classifySupplyFailure env entry error)
      | .div => .error .diverged, state) := rfl

private theorem run_get (state : State) : (get : Step State).run state = (.ok state, state) := rfl

private theorem run_pure (value : α) (state : State) :
    (pure value : Step α).run state = (.ok value, state) := rfl

private theorem run_throw (error : SupplyError) (state : State) :
    (throw error : Step α).run state = (.error error, state) := rfl

/-- The native lookup found the row and its next operation is the failed
cold-entry XDR charge. The returned meter includes that attempt. -/
def ColdReadDeserFailure (ctx : Context) (key : RuntimeVal) (before : State)
    (failure : Budget.MeterError) (charged : Budget.Meter)
    (atCharge : ByteArray → Budget.Meter → Prop := fun _ _ => True) : Prop :=
  before.1.cache key = none ∧
  ∃ (entry : Bridge.Entry) (lookedUp : Budget.Meter),
    runPoolReadPrelude ctx.costs ctx.storageEffects
      (projectAdmittedPoolRead ctx.admission ctx.ledger.storage ctx.contract before.1.effects.accounting.store)
      ctx.depth ctx.compareRemaining ctx.contract (ScValEncode.encode key) before.2 =
      (.ok (some entry), lookedUp) ∧
    LazyEntry.decodeCharge ctx.costs entry.1 lookedUp = (.error failure, charged) ∧
    atCharge entry.1 lookedUp

private theorem read_deser_failure
    {failure : Budget.MeterError}
    (failed : ColdReadDeserFailure ctx key before failure charged atCharge) :
    (read ctx key decode).run before = (.error (.boundary (PoolSupplyHost.budgetError failure)), before.1, charged) := by
  obtain ⟨cold, _, _, lookup, denied, _⟩ := failed
  have stopped := cold_pool_read_deser_failure lookup cold denied
  rcases before with ⟨⟨effects, cache⟩, current⟩
  simp only [read, ExceptT.run, ExceptT.mk, stopped]

/-- The two places a market load can reach a cold XDR charge. Failure
on State retains any cache update and charges from reading Params. -/
inductive MarketDeserFailureAt (ctx : Context) (key : Key)
    (atCharge : ByteArray → Budget.Meter → Prop) :
    State → Budget.MeterError → State → Prop
  | params {failure : Budget.MeterError}
    (failed : ColdReadDeserFailure ctx (PoolSupplyHost.paramsKey ctx.address key) before failure charged atCharge) :
      MarketDeserFailureAt ctx key atCharge before failure (before.1, charged)
  | state {failure : Budget.MeterError}
    (params : (read ctx (PoolSupplyHost.paramsKey ctx.address key) (PoolSupplyHost.decodeParams ctx.addressId)).run
      before = (.ok value, middle))
    (failed : ColdReadDeserFailure ctx (PoolSupplyHost.marketKey ctx.address key) middle failure charged atCharge) :
      MarketDeserFailureAt ctx key atCharge before failure (middle.1, charged)

abbrev MarketDeserFailure (ctx : Context) (key : Key) :=
  MarketDeserFailureAt ctx key (fun _ _ => True)

theorem market_deser_rejection_at
    {failure : Budget.MeterError}
    (failed : MarketDeserFailureAt ctx key atCharge before failure after) :
    ∃ bytes start, LazyEntry.decodeCharge ctx.costs bytes start = (.error failure, after.2) ∧
      atCharge bytes start := by
  cases failed with
  | params denied | state _ denied =>
    obtain ⟨_, entry, meter, _, rejected, condition⟩ := denied
    exact ⟨entry.1, meter, rejected, condition⟩

theorem load_market_deser_failure
    {failure : Budget.MeterError}
    (failed : MarketDeserFailureAt ctx key atCharge before failure after) :
    (loadMarket ctx key).run before = (.error (.boundary (PoolSupplyHost.budgetError failure)), after) := by
  cases failed with
  | params denied => simp only [loadMarket, run_bind, read_deser_failure denied]
  | state params denied => simp only [loadMarket, run_bind, params, read_deser_failure denied]

private theorem rejected_market_load_stops_leg
    {entry : Entry}
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (failed : (loadMarket ctx entry.action.hub_asset).run before = (.error error, after)) :
    (runLeg ctx entry).run before = (.error error, after) := by
  have accepted : ¬ (entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) := by omega
  simp only [runLeg, ite_eq_right accepted, run_bind, run_get, failed]

private theorem accepted_read_observes_value
    (ran : (read ctx key decode).run before = (.ok value, after)) :
    ∃ (raw : RuntimeVal) (readMeter : Budget.Meter),
      runPoolReadWithDecodedEntry ctx.costs ctx.storageEffects
        (projectAdmittedPoolRead ctx.admission ctx.ledger.storage ctx.contract before.1.effects.accounting.store)
        ctx.depth ctx.compareRemaining ctx.contract key before.1.cache before.2 =
        (.ok raw, after.1.cache, readMeter) ∧
      decode raw = some value ∧ after.1.effects = before.1.effects := by
  rcases before with ⟨before, meter⟩
  let view := projectAdmittedPoolRead ctx.admission ctx.ledger.storage ctx.contract before.effects.accounting.store
  rcases observed : runPoolReadWithDecodedEntry ctx.costs ctx.storageEffects view ctx.depth
      ctx.compareRemaining ctx.contract key before.cache meter with ⟨result, cache, charged⟩
  have viewDef : view = projectAdmittedPoolRead ctx.admission ctx.ledger.storage ctx.contract
      before.effects.accounting.store := rfl
  dsimp only [read, ExceptT.run, ExceptT.mk] at ran
  rw [← viewDef, observed] at ran
  cases result with
  | error err => cases ran
  | ok raw =>
    let decodeValue : Unit → Except SorobanLean.Wasm.Trap _ := fun _ =>
      match decode raw with
      | some observed => .ok observed
      | none => .error .typeMismatch
    change (((ctx.conversions.read key raw charged).1.bind decodeValue).mapError SupplyError.boundary,
      ({before with cache}, (ctx.conversions.read key raw charged).2)) = _ at ran
    rcases converted : ctx.conversions.read key raw charged with ⟨result, reached⟩
    rw [converted] at ran
    cases result with
    | error err => cases ran
    | ok accepted =>
      cases accepted
      cases decoded : decode raw with
      | none =>
        simp only [decodeValue, Except.bind, decoded, Except.mapError] at ran
        cases ran
      | some observedValue =>
        simp only [decodeValue, Except.bind, decoded, Except.mapError] at ran
        cases ran
        exact ⟨raw, charged, rfl, decoded, rfl⟩

private theorem read_preserves_effects
    (ran : (read ctx key decode).run before = (.ok value, after)) :
    after.1.effects = before.1.effects :=
  let ⟨_, _, _, _, same⟩ := accepted_read_observes_value ran
  same

/-- Structural read premises at a reached storage key. They are shared
by reads of market params and state. -/
def ReadAdmitted (ctx : Context) (store : GuestLedger.Store) (key : RuntimeVal) : Prop :=
  SupplyRenewalAdmitted ctx.ledger.storage ctx.admission
    (ctx.storageEffects.withContractComparison ctx.costs ctx.depth ctx.compareRemaining).compare ctx.contract key ∧
  ∀ value, Storage.valueAt store (ctx.ledger.storage.slot .persistent key) = some value →
    AdmittedPoolValue ctx.admission ctx.contract key value

theorem read_admitted_from_native_value
    (covered : SupplyRenewalAdmitted ctx.ledger.storage ctx.admission
      (ctx.storageEffects.withContractComparison ctx.costs ctx.depth ctx.compareRemaining).compare ctx.contract key)
    (distinct : (ctx.admission.ledger.map Prod.fst).toList.Nodup)
    (projected : Storage.valueAt store (ctx.ledger.storage.slot .persistent key) =
      (admittedPoolStorageEntry ctx.admission ctx.contract key).map Storage.Entry.value) :
    ReadAdmitted ctx store key := by
  refine ⟨covered, ?_⟩
  intro value read
  cases projectedEntry : admittedPoolStorageEntry ctx.admission ctx.contract key with
  | none => rw [projected, projectedEntry] at read; cases read
  | some entry =>
    rw [projected, projectedEntry] at read
    cases read
    exact admitted_pool_value_of_entry distinct projectedEntry

private theorem admitted_read_agrees
    (covered : ReadAdmitted ctx before.1.effects.accounting.store key)
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache)
    (ran : (read ctx key decode).run before = (.ok value, after)) :
    ∃ raw, PoolSupplyHost.readPoolData ctx.ledger.storage before.1.effects.accounting.store key = .ok raw ∧
      decode raw = some value ∧
      PoolCacheValuesAgree ctx.ledger.storage after.1.effects.accounting.store after.1.cache ∧
      ∃ cached : ContractDataXdr.PersistentEntry,
        cached.value = raw ∧ after.1.cache = updatePoolCache before.1.cache key (some cached) := by
  obtain ⟨raw, _, actual, decoded, same⟩ := accepted_read_observes_value ran
  obtain ⟨ledger, next, cached⟩ := pool_decoded_read_agrees_with_ledger covered.1 covered.2 coherent actual
  exact ⟨raw, ledger, decoded, by rw [same]; exact next, cached⟩

private theorem renew_preserves_values_and_cache
    (ran : (effect ctx (.renewPersistent key)).run before = (.ok (), after)) :
    after.1.cache = before.1.cache ∧
      ∀ slot, Storage.valueAt after.1.effects.accounting.store slot =
        Storage.valueAt before.1.effects.accounting.store slot := by
  rcases before with ⟨state, meter⟩
  let layout := PersistentTtlLayout.fromAdmitted ctx.admission ctx.contract
  let clock : StorageMutation.TtlClock := ⟨⟨ctx.ledger.time.sequence.toBitVec⟩, ctx.maxEntryTtl⟩
  let op := nativePersistentTtlCheckpoint ctx.ledger ctx.costs ctx.storageEffects layout clock ctx.depth
    ctx.compareRemaining ctx.contract key
  rcases stepped : PoolSupplyHost.supplyHostStep ctx.ledger ctx.address ctx.costs state.effects meter op
    with ⟨result, charged⟩
  have projected : cachedPoolStep ctx.ledger ctx.address ctx.costs ctx.storageEffects ctx.admission
      ctx.maxEntryTtl ctx.depth ctx.compareRemaining ctx.contract ctx.conversions
      state meter (.effect (.renewPersistent key)) = (result.map (fun effects => {state with effects}), charged) := by
    change (match PoolSupplyHost.supplyHostStep ctx.ledger ctx.address ctx.costs state.effects meter op with
      | (outcome, metered) => (outcome.map (fun effects => {state with effects}), metered)) = _
    rw [stepped]
  simp only [effect, ExceptT.run, ExceptT.mk, projected] at ran
  cases result with
  | error err => cases ran
  | ok effects =>
    cases ran
    obtain ⟨_, _, _, _, ⟨entry, deadline, prior, _, updated⟩, unaffected⟩ :=
      native_persistent_ttl_success_changes_only_deadline ctx.ledger ctx.address ctx.costs
        ctx.storageEffects layout clock ctx.depth ctx.compareRemaining ctx.contract key state.effects
        effects meter charged stepped
    refine ⟨rfl, ?_⟩
    intro slot
    by_cases same : slot = ctx.ledger.storage.slot .persistent key
    · subst slot
      simp [Storage.valueAt, updated, prior]
    · simp [Storage.valueAt, unaffected slot same]

private theorem load_market_steps
    (ran : (loadMarket ctx key).run before = (.ok observed, after)) :
    ∃ afterParams afterState afterFirst,
      (read ctx (PoolSupplyHost.paramsKey ctx.address key) (PoolSupplyHost.decodeParams ctx.addressId)).run
        before = (.ok observed.params, afterParams) ∧
      (read ctx (PoolSupplyHost.marketKey ctx.address key) PoolSupplyHost.decodeState).run
        afterParams = (.ok observed.state, afterState) ∧
      (effect ctx (.renewPersistent (PoolSupplyHost.paramsKey ctx.address key))).run afterState =
        (.ok (), afterFirst) ∧
      (effect ctx (.renewPersistent (PoolSupplyHost.marketKey ctx.address key))).run afterFirst =
        (.ok (), after) := by
  simp only [loadMarket, run_bind] at ran
  rcases params : (read ctx (PoolSupplyHost.paramsKey ctx.address key)
      (PoolSupplyHost.decodeParams ctx.addressId)).run before with ⟨paramsResult, afterParams⟩
  rw [params] at ran
  cases paramsResult with
  | error err => cases ran
  | ok paramsVal =>
    dsimp only at ran
    rcases state : (read ctx (PoolSupplyHost.marketKey ctx.address key) PoolSupplyHost.decodeState).run
        afterParams with ⟨stateResult, afterState⟩
    rw [state] at ran
    cases stateResult with
    | error err => cases ran
    | ok stateVal =>
      dsimp only at ran
      rcases first : (effect ctx (.renewPersistent (PoolSupplyHost.paramsKey ctx.address key))).run
          afterState with ⟨firstResult, afterFirst⟩
      rw [first] at ran
      cases firstResult with
      | error err => cases ran
      | ok firstUnit =>
        dsimp only at ran
        rcases second : (effect ctx (.renewPersistent (PoolSupplyHost.marketKey ctx.address key))).run
            afterFirst with ⟨secondResult, afterSecond⟩
        rw [second] at ran
        cases secondResult with
        | error err => cases ran
        | ok secondUnit =>
          dsimp only at ran
          simp only [run_pure] at ran
          cases secondUnit
          cases firstUnit
          cases ran
          refine ⟨afterParams, afterState, afterFirst, ?_, ?_, ?_, ?_⟩ <;> first | rfl | assumption

/-- The native renewal uses the ledger and meter reached by this leg. -/
def marketRenewalReceipt (ctx : Context) (key : RuntimeVal) (state : State) :
    StorageMutation.MutationReceipt :=
  let layout := PersistentTtlLayout.fromAdmitted ctx.admission ctx.contract
  let clock : StorageMutation.TtlClock := ⟨⟨ctx.ledger.time.sequence.toBitVec⟩, ctx.maxEntryTtl⟩
  runPoolPersistentRenewal ctx.costs ctx.storageEffects
    (layout.project ctx.ledger.storage ctx.contract state.1.effects.accounting.store)
    clock ctx.depth ctx.compareRemaining ctx.contract (ScValEncode.encode key) state.2

private theorem rejected_renewal_effect
    (denied : (marketRenewalReceipt ctx key before).result = .error error) :
    (effect ctx (.renewPersistent key)).run before =
      (.error (.boundary (nativePresenceTrap error)), before.1,
        (marketRenewalReceipt ctx key before).meter) := by
  rcases before with ⟨state, meter⟩
  let op := nativePersistentTtlCheckpoint ctx.ledger ctx.costs ctx.storageEffects
    (PersistentTtlLayout.fromAdmitted ctx.admission ctx.contract)
    ⟨⟨ctx.ledger.time.sequence.toBitVec⟩, ctx.maxEntryTtl⟩ ctx.depth ctx.compareRemaining ctx.contract key
  have stopped : PoolSupplyHost.supplyHostStep ctx.ledger ctx.address ctx.costs state.effects meter op =
      (.error (nativePresenceTrap error), (marketRenewalReceipt ctx key (state, meter)).meter) := by
    unfold marketRenewalReceipt at denied ⊢
    simp [op, PoolSupplyHost.supplyHostStep, nativePersistentTtlCheckpoint, denied, Except.map]
  have projected : cachedPoolStep ctx.ledger ctx.address ctx.costs ctx.storageEffects ctx.admission
      ctx.maxEntryTtl ctx.depth ctx.compareRemaining ctx.contract ctx.conversions
      state meter (.effect (.renewPersistent key)) =
        (.error (nativePresenceTrap error), (marketRenewalReceipt ctx key (state, meter)).meter) := by
    change (match PoolSupplyHost.supplyHostStep ctx.ledger ctx.address ctx.costs state.effects meter op with
      | (outcome, charged) => (outcome.map (fun effects => {state with effects}), charged)) = _
    rw [stopped]
    rfl
  simp only [effect, ExceptT.run, ExceptT.mk, projected]

/-- Both native reads must succeed before a market TTL failure. State TTL
failure additionally carries the completed Params renewal in its prefix. -/
def MarketRenewalFailure (ctx : Context) (key : Key) (before : State)
    (error : Code.host.error.HostError) (after : State) : Prop :=
  ∃ params state afterParams afterState,
    (read ctx (PoolSupplyHost.paramsKey ctx.address key) (PoolSupplyHost.decodeParams ctx.addressId)).run
      before = (.ok params, afterParams) ∧
    (read ctx (PoolSupplyHost.marketKey ctx.address key) PoolSupplyHost.decodeState).run
      afterParams = (.ok state, afterState) ∧
    ((let renewal := marketRenewalReceipt ctx (PoolSupplyHost.paramsKey ctx.address key) afterState
      renewal.result = .error error ∧ after = (afterState.1, renewal.meter)) ∨
      ∃ afterFirst,
        (effect ctx (.renewPersistent (PoolSupplyHost.paramsKey ctx.address key))).run afterState =
          (.ok (), afterFirst) ∧
        let renewal := marketRenewalReceipt ctx (PoolSupplyHost.marketKey ctx.address key) afterFirst
        renewal.result = .error error ∧ after = (afterFirst.1, renewal.meter))

theorem load_market_renewal_failure
    (failed : MarketRenewalFailure ctx key before error after) :
    (loadMarket ctx key).run before = (.error (.boundary (nativePresenceTrap error)), after) := by
  obtain ⟨_, _, _, _, params, state, rejected⟩ := failed
  rcases rejected with ⟨denied, rfl⟩ | ⟨_, renewed, denied, rfl⟩
  · simp only [loadMarket, run_bind, params, state, rejected_renewal_effect denied]
  · simp only [loadMarket, run_bind, params, state, renewed, rejected_renewal_effect denied]

/-- The two metered reads and TTL renewals leave market values intact. -/
theorem load_market_preserves_values
    (ran : (loadMarket ctx key).run before = (.ok observed, after)) :
    ∀ slot, Storage.valueAt after.1.effects.accounting.store slot =
      Storage.valueAt before.1.effects.accounting.store slot := by
  obtain ⟨_, _, _, params, state, first, second⟩ := load_market_steps ran
  intro slot
  exact ((renew_preserves_values_and_cache second).2 slot).trans
    (((renew_preserves_values_and_cache first).2 slot).trans (by
      rw [read_preserves_effects state, read_preserves_effects params]))

private theorem renewal_preserves_cache_agreement
    (ran : (effect ctx (.renewPersistent key)).run before = (.ok (), after))
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache) :
    PoolCacheValuesAgree ctx.ledger.storage after.1.effects.accounting.store after.1.cache := by
  obtain ⟨cache, values⟩ := renew_preserves_values_and_cache ran
  intro other row found
  rw [cache] at found
  rw [values]
  exact coherent other row found

/-- Derive the two extracted reads and record both memoized rows across
the metered SDK load, including its renewals. -/
theorem load_market_reads_agree
    (paramsCovered : ReadAdmitted ctx before.1.effects.accounting.store (PoolSupplyHost.paramsKey ctx.address key))
    (stateCovered : ReadAdmitted ctx before.1.effects.accounting.store (PoolSupplyHost.marketKey ctx.address key))
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache)
    (ran : (loadMarket ctx key).run before = (.ok observed, after)) :
    let env := ledgerEnv ctx before.1.effects.accounting.store
    env.params key.hub_id key.asset = .ok observed.params ∧
      env.state key.hub_id key.asset = .ok observed.state ∧
      PoolCacheValuesAgree ctx.ledger.storage after.1.effects.accounting.store after.1.cache ∧
      ∃ params state : ContractDataXdr.PersistentEntry,
        PoolSupplyHost.decodeParams ctx.addressId params.value = some observed.params ∧
        PoolSupplyHost.decodeState state.value = some observed.state ∧
        after.1.cache = updatePoolCache
          (updatePoolCache before.1.cache (PoolSupplyHost.paramsKey ctx.address key) (some params))
          (PoolSupplyHost.marketKey ctx.address key) (some state) := by
  obtain ⟨afterParams, _, _, params, state, first, second⟩ := load_market_steps ran
  obtain ⟨p, readParams, decodedParams, next, cachedParams, rawParams, warmParams⟩ :=
    admitted_read_agrees paramsCovered coherent params
  have same := read_preserves_effects params
  have admittedState : ReadAdmitted ctx afterParams.1.effects.accounting.store
      (PoolSupplyHost.marketKey ctx.address key) := by
    rwa [same]
  obtain ⟨s, readState, decodedState, loaded, cachedState, rawState, warmState⟩ :=
    admitted_read_agrees admittedState next state
  rw [same] at readState
  refine ⟨PoolSupplyHost.ledger_env_params_of_read readParams decodedParams,
    PoolSupplyHost.ledger_env_state_of_read readState decodedState,
    renewal_preserves_cache_agreement second (renewal_preserves_cache_agreement first loaded),
    cachedParams, cachedState, by simpa only [rawParams] using decodedParams,
    by simpa only [rawState] using decodedState, ?_⟩
  rw [(renew_preserves_values_and_cache second).1, (renew_preserves_values_and_cache first).1,
    warmState, warmParams]

/-- The successful load supplies both the cached State and the proof that
the same value is still present after the two TTL renewals. -/
theorem load_market_establishes_cached_state
    (params : ReadAdmitted ctx before.1.effects.accounting.store (PoolSupplyHost.paramsKey ctx.address key))
    (state : ReadAdmitted ctx before.1.effects.accounting.store (PoolSupplyHost.marketKey ctx.address key))
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache)
    (ran : (loadMarket ctx key).run before = (.ok observed, after)) :
    ∃ row : ContractDataXdr.PersistentEntry,
      after.1.cache (PoolSupplyHost.marketKey ctx.address key) = some row ∧
      Storage.valueAt after.1.effects.accounting.store
        (ctx.ledger.storage.slot .persistent (PoolSupplyHost.marketKey ctx.address key)) = some row.value := by
  obtain ⟨_, _, agrees, _, cached, _, _, cache⟩ := load_market_reads_agree params state coherent ran
  have hit : after.1.cache (PoolSupplyHost.marketKey ctx.address key) = some cached := by
    rw [cache]
    simp [updatePoolCache]
  exact ⟨cached, hit, agrees _ _ hit⟩

/-- Every accepted step has a successful metered market read, the exact
extracted result, and a reached write of the extracted state payload. -/
theorem leg_uses_reached_market_and_commit
    (ran : (runLeg ctx entry).run before = (.ok leg, after)) :
    ∃ renewed staged,
      (loadMarket ctx entry.action.hub_asset).run before = (.ok leg.observed, renewed) ∧
      PoolSupplyHost.executeSupplyLeg
        (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
          entry.action.hub_asset leg.observed) entry = .ok (leg.committed, leg.result) ∧
      (publishSupplyAccrual ctx (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
        entry.action.hub_asset leg.observed) entry.action.hub_asset).run renewed = (.ok (), staged) ∧
      (effect ctx (.write (PoolSupplyHost.marketKey ctx.address leg.committed.hub_asset)
        (PoolSupplyHost.stateVal (PoolAeneas.Proofs.supplyWritePayload leg.committed)))).run staged =
        (.ok (), after) := by
  by_cases negative : entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0
  · simp only [runLeg, negative, ↓reduceIte] at ran
    cases ran
  simp only [runLeg, negative, ↓reduceIte, run_bind, run_get] at ran
  rcases loaded : (loadMarket ctx entry.action.hub_asset).run before with ⟨read, renewed⟩
  cases read with
  | error err =>
    rw [loaded] at ran
    cases ran
  | ok market =>
    rw [loaded] at ran
    dsimp only at ran
    let env := observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market
    have envDef : env = observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
        entry.action.hub_asset market := rfl
    rw [← envDef] at ran
    cases clock : PoolSupplyHost.poolClock env with
    | error err =>
      simp only [clock, run_throw] at ran
      cases ran
    | ok now =>
      simp only [clock, run_bind] at ran
      rcases published : (publishSupplyAccrual ctx env entry.action.hub_asset).run renewed with ⟨reply, staged⟩
      rw [published] at ran
      cases reply with
      | error error =>
        change (Except.error error, staged) = _ at ran
        cases ran
      | ok accepted =>
        cases accepted
        simp only [run_prepare_supply] at ran
        cases prepared : (ops.supply.prepare env entry).match with
        | div =>
          rw [prepared] at ran
          cases ran
        | vis failure continuation =>
          cases failure
          rw [prepared] at ran
          cases ran
        | ok pair =>
          obtain ⟨cache, position⟩ := pair
          have ready := Result.match.isOk.mp prepared
          simp only [prepared, commitLeg, run_bind] at ran
          rcases wrote : (effect ctx (.write (PoolSupplyHost.marketKey ctx.address cache.hub_asset)
              (PoolSupplyHost.stateVal (PoolAeneas.Proofs.supplyWritePayload cache)))).run staged
            with ⟨stored, written⟩
          cases stored with
          | error err =>
            rw [wrote] at ran
            cases ran
          | ok accepted =>
            cases accepted
            simp only [wrote, run_accounting] at ran
            have snapshot : market_cache.report.Cache.snapshot cache = .ok (PoolAeneas.Proofs.snapOf cache) := by
              simpa [market_cache.Cache.commit, storage.write_state, math.fp.Ray.raw]
                using PoolAeneas.Proofs.commit_eq cache
            simp only [snapshot, PoolAeneas.Proofs.position_mutation_eq, run_pure] at ran
            obtain ⟨rfl, rfl⟩ := ran
            exact ⟨renewed, staged, rfl, by
              rw [← envDef]
              simp [PoolSupplyHost.executeSupplyLeg, ready, PoolAeneas.Proofs.commit_eq,
                PoolAeneas.Proofs.position_mutation_eq], published, wrote⟩

private theorem accepted_write_updates_store_and_cache
    (ran : (effect ctx (.write key value)).run before = (.ok (), after)) :
    ∃ (ttl : Option UInt32) (row : ContractDataXdr.PersistentEntry),
      after.1.effects.accounting.store = Storage.updateSlot before.1.effects.accounting.store
        (ctx.ledger.storage.slot .persistent key) (some ⟨value, ttl⟩) ∧
      after.1.cache = updatePoolCache before.1.cache key (some row) ∧ row.value = value ∧
      after.1.effects.accounting.events = before.1.effects.accounting.events := by
  rcases before with ⟨state, meter⟩
  rcases wrote : runPoolWriteWithDecodedEntry ctx.ledger.storage ctx.costs ctx.storageEffects
      (PersistentTtlLayout.fromAdmitted ctx.admission ctx.contract) ctx.depth ctx.compareRemaining
      ctx.contract state.effects.accounting.store key value ctx.conversions.write (state.cache key) meter
    with ⟨receipt, cache⟩
  cases status : receipt.result with
  | error err =>
    simp [effect, cachedPoolStep, wrote, status, Except.mapError, Except.map, ExceptT.run, ExceptT.mk] at ran
    cases ran
  | ok accepted =>
    cases accepted
    obtain ⟨row, cached, payload⟩ := decoded_pool_write_success_remembers_value wrote status
    simp only [effect, cachedPoolStep, wrote, status, Except.mapError, Except.map, ExceptT.run, ExceptT.mk] at ran
    cases ran
    exact ⟨_, row, rfl, by rw [cached], payload, rfl⟩

/-- The accepted storage write retains the event staged by the generated
accrual. A capped chunk produces one market-key event in the leg's buffer. -/
theorem accepted_leg_accrual_events
    (ran : (runLeg ctx entry).run before = (.ok leg, after))
    (loaded : market_cache.Cache.load (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
      entry.action.hub_asset leg.observed) entry.action.hub_asset = .ok initial)
    (accrued : PoolSupplyHost.syncWithCeiling (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
      entry.action.hub_asset leg.observed) initial = .ok (synced, capped)) :
    ∃ renewed, (loadMarket ctx entry.action.hub_asset).run before = (.ok leg.observed, renewed) ∧
      after.1.effects.accounting.events =
        PoolSupplyHost.recordAccruedMarket ctx.ledger ctx.address renewed.1.effects.accounting.events
          synced capped (PoolAeneas.Proofs.snapOf synced) false := by
  obtain ⟨renewed, _, read, _, published, written⟩ := leg_uses_reached_market_and_commit ran
  obtain ⟨_, _, _, _, _, events⟩ := accepted_write_updates_store_and_cache written
  rw [events, publish_supply_accrual_projects published]
  exact ⟨renewed, read, stage_supply_accrual_events loaded accrued⟩

/-- The native write consumes the generated cache at the reached store and
meter. In particular its replacement payload is fixed by accounting. -/
def supplyWriteReceipt (ctx : Context) (cache : market_cache.Cache) (before : State) :
    StorageMutation.MutationReceipt :=
  let key := PoolSupplyHost.marketKey ctx.address cache.hub_asset
  let value := PoolSupplyHost.stateVal (PoolAeneas.Proofs.supplyWritePayload cache)
  let layout := PersistentTtlLayout.fromAdmitted ctx.admission ctx.contract
  (runPoolWriteWithDecodedEntry ctx.ledger.storage ctx.costs ctx.storageEffects layout ctx.depth
    ctx.compareRemaining ctx.contract before.1.effects.accounting.store key value ctx.conversions.write
    (before.1.cache key) before.2).1

private theorem rejected_supply_write_effect {ctx : Context} {cache : market_cache.Cache} {before : State}
    (denied : (supplyWriteReceipt ctx cache before).result = .error error) :
    (effect ctx (.write (PoolSupplyHost.marketKey ctx.address cache.hub_asset)
      (PoolSupplyHost.stateVal (PoolAeneas.Proofs.supplyWritePayload cache)))).run before =
        (.error (.boundary (nativePresenceTrap error)), before.1, (supplyWriteReceipt ctx cache before).meter) := by
  rcases before with ⟨state, meter⟩
  unfold supplyWriteReceipt at denied ⊢
  rcases wrote : runPoolWriteWithDecodedEntry ctx.ledger.storage ctx.costs ctx.storageEffects
      (PersistentTtlLayout.fromAdmitted ctx.admission ctx.contract) ctx.depth ctx.compareRemaining
      ctx.contract state.effects.accounting.store (PoolSupplyHost.marketKey ctx.address cache.hub_asset)
      (PoolSupplyHost.stateVal (PoolAeneas.Proofs.supplyWritePayload cache)) ctx.conversions.write
      (state.cache (PoolSupplyHost.marketKey ctx.address cache.hub_asset)) meter
    with ⟨receipt, decoded⟩
  have rejected : receipt.result = .error error := by simpa only [wrote] using denied
  simp only [effect, cachedPoolStep, wrote, rejected, Except.mapError, Except.map, ExceptT.run, ExceptT.mk]

/-- Once reads, renewal, clock and extracted preparation succeed, a rejected
state write returns its exact Host error and meter before building the
snapshot or position mutation. The write has no committed typed effects. -/
theorem supply_write_failure_stops_leg {ctx : Context} {entry : Entry} {before renewed : State}
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (loaded : (loadMarket ctx entry.action.hub_asset).run before = (.ok market, renewed))
    (clock : PoolSupplyHost.poolClock (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
      entry.action.hub_asset market) = .ok now)
    (published : (publishSupplyAccrual ctx
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market)
      entry.action.hub_asset).run renewed = (.ok (), staged))
    (prepared : ops.supply.prepare (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
      entry.action.hub_asset market) entry = .ok (cache, position))
    (denied : (supplyWriteReceipt ctx cache staged).result = .error error) :
    (runLeg ctx entry).run before = (.error (.boundary (nativePresenceTrap error)), staged.1,
      (supplyWriteReceipt ctx cache staged).meter) := by
  have accepted : ¬ (entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) := by omega
  have ready := Result.match.isOk.mpr prepared
  simp only [runLeg, ite_eq_right accepted, run_bind, run_get, loaded, clock, published,
    run_prepare_supply, ready, commitLeg, rejected_supply_write_effect denied]

private theorem failed_preparation_stops_leg {ctx : Context} {entry : Entry} {before renewed : State}
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (loaded : (loadMarket ctx entry.action.hub_asset).run before = (.ok market, renewed))
    (clock : PoolSupplyHost.poolClock (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
      entry.action.hub_asset market) = .ok now)
    (published : (publishSupplyAccrual ctx
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market)
      entry.action.hub_asset).run renewed = (.ok (), staged))
    (failed : ops.supply.prepare
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market) entry = .fail error) :
    (runLeg ctx entry).run before = (.error (PoolSupplyHost.classifySupplyFailure
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market) entry error),
      staged) := by
  have accepted : ¬ (entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) := by omega
  simp only [runLeg, ite_eq_right accepted, run_bind, run_get, loaded, clock, published,
    run_prepare_supply, failed, Result.match.fail]

/-- An ordered source rejection after market load, clock and accrual
publication. The witness retains the branch that determines the SDK code. -/
inductive SupplyAccountingRejection (env : aeneas_pool_shim.Env) (entry : Entry) : SupplyError → Prop
  | guard {guard : PoolSupplyHost.SupplyGuardError}
      (reached : PoolSupplyHost.ReachedSupplyGuard env entry guard) :
      SupplyAccountingRejection env entry (.boundary guard.trap)
  | addition {addition : PoolSupplyHost.SupplyAddition}
      (reached : PoolSupplyHost.ReachedSupplyAdditionOverflow env entry addition) :
      SupplyAccountingRejection env entry (.boundary (.hostError 0 33))
  | scaling {failure : PoolAeneas.Proofs.SupplyScalingFailure}
      (reached : PoolAeneas.Proofs.ReachedSupplyScalingFailure env entry failure) :
      SupplyAccountingRejection env entry (.boundary (PoolSupplyHost.supplyScalingTrap failure))

theorem supply_accounting_rejection_stops_leg {ctx : Context} {entry : Entry} {before renewed : State}
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (loaded : (loadMarket ctx entry.action.hub_asset).run before = (.ok market, renewed))
    (clock : PoolSupplyHost.poolClock (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
      entry.action.hub_asset market) = .ok now)
    (published : (publishSupplyAccrual ctx
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market)
      entry.action.hub_asset).run renewed = (.ok (), staged))
    (rejected : SupplyAccountingRejection
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market) entry error) :
    (runLeg ctx entry).run before = (.error error, staged) := by
  cases rejected with
  | guard reached =>
    simpa only [PoolSupplyHost.reached_supply_guard_classified reached] using
      failed_preparation_stops_leg nonnegative loaded clock published
        (PoolSupplyHost.reached_supply_guard_rejects_preparation reached)
  | addition reached =>
    simpa only [PoolSupplyHost.reached_supply_addition_classified reached] using
      failed_preparation_stops_leg nonnegative loaded clock published
        (PoolSupplyHost.reached_supply_addition_rejects_preparation reached)
  | scaling reached =>
    simpa only [PoolSupplyHost.reached_supply_scaling_classified reached] using
      failed_preparation_stops_leg nonnegative loaded clock published
        (PoolAeneas.Proofs.reached_supply_scaling_rejects reached)

theorem supply_clock_overflow_stops_leg {ctx : Context} {entry : Entry} {before renewed : State}
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (loaded : (loadMarket ctx entry.action.hub_asset).run before = (.ok market, renewed))
    (overflow : ¬ UScalar.inBounds .U64 (ctx.info.timestamp.toNat * (1000#u64).val)) :
    (runLeg ctx entry).run before = (.error (.boundary (.hostError 0 33)), renewed) := by
  have accepted : ¬ (entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) := by omega
  let env := observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market
  have clock := (PoolSupplyHost.supply_clock_overflow env overflow).2
  dsimp only [env] at clock
  simp only [runLeg, ite_eq_right accepted, run_bind, run_get, loaded, clock, run_throw]

private theorem write_preserves_cache_agreement
    (ran : (effect ctx (.write key value)).run before = (.ok (), after))
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache) :
    PoolCacheValuesAgree ctx.ledger.storage after.1.effects.accounting.store after.1.cache := by
  obtain ⟨_, row, stored, cached, payload, _⟩ := accepted_write_updates_store_and_cache ran
  intro other entry found
  rw [cached] at found
  rw [stored]
  by_cases same : other = key
  · subst other
    simp [updatePoolCache] at found
    cases found
    simp [Storage.valueAt, payload]
  · have otherSlot : ctx.ledger.storage.slot .persistent other ≠ ctx.ledger.storage.slot .persistent key :=
      fun equal => same (congrArg Storage.Slot.key equal)
    rw [Storage.valueAt, Storage.update_slot_other _ _ _ _ otherSlot]
    exact coherent other entry (by simpa [updatePoolCache, same] using found)

/-- Accounting only changes the committed market value. Its two TTL
extensions may change deadlines, which do not enter the accounting state. -/
theorem accepted_leg_preserves_other_slot_values
    (ran : (runLeg ctx entry).run before = (.ok leg, after))
    (different : slot ≠ ctx.ledger.storage.slot .persistent
      (PoolSupplyHost.marketKey ctx.address leg.committed.hub_asset)) :
    Storage.valueAt after.1.effects.accounting.store slot =
      Storage.valueAt before.1.effects.accounting.store slot := by
  obtain ⟨_, _, loaded, _, published, written⟩ := leg_uses_reached_market_and_commit ran
  obtain ⟨_, _, stored, _, _, _⟩ := accepted_write_updates_store_and_cache written
  rw [Storage.valueAt, stored, Storage.update_slot_other _ _ _ _ different,
    publish_supply_accrual_projects published, stage_supply_accrual_store]
  exact load_market_preserves_values loaded slot

theorem accepted_leg_reads_agree_and_preserve_cache
    (params : ReadAdmitted ctx before.1.effects.accounting.store
      (PoolSupplyHost.paramsKey ctx.address entry.action.hub_asset))
    (state : ReadAdmitted ctx before.1.effects.accounting.store
      (PoolSupplyHost.marketKey ctx.address entry.action.hub_asset))
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache)
    (ran : (runLeg ctx entry).run before = (.ok leg, after)) :
    let env := ledgerEnv ctx before.1.effects.accounting.store
    let key := entry.action.hub_asset
    env.params key.hub_id key.asset = .ok leg.observed.params ∧
      env.state key.hub_id key.asset = .ok leg.observed.state ∧
      PoolCacheValuesAgree ctx.ledger.storage after.1.effects.accounting.store after.1.cache := by
  obtain ⟨_, _, loaded, _, published, written⟩ := leg_uses_reached_market_and_commit ran
  obtain ⟨p, s, consistent, _⟩ := load_market_reads_agree params state coherent loaded
  exact ⟨p, s, write_preserves_cache_agreement written (by
    rw [publish_supply_accrual_projects published, stage_supply_accrual_store, stage_supply_accrual_cache]
    exact consistent)⟩

theorem accepted_leg_accounting
    (ran : (runLeg ctx entry).run before = (.ok leg, after))
    (ready : PoolAeneas.Proofs.SupplyMarketReady
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
        entry.action.hub_asset leg.observed) entry) :
    PoolAeneas.Proofs.SupplyLegAccounting
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
        entry.action.hub_asset leg.observed) entry leg.result leg.committed := by
  let env := observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset leg.observed
  obtain ⟨_, _, _, exactLeg, _, _⟩ := leg_uses_reached_market_and_commit ran
  change PoolSupplyHost.executeSupplyLeg env entry = .ok (leg.committed, leg.result) at exactLeg
  have applied : ops.supply.apply env entry = .ok leg.result := by
    simpa [exactLeg] using (PoolSupplyHost.execute_supply_leg_projects env entry).symm
  obtain ⟨synced, loaded, invariant, decimals, key⟩ := ready
  obtain ⟨minted, expected, summary⟩ := PoolAeneas.Proofs.supply_accounting_vertical_spec env entry
    synced loaded invariant decimals leg.result applied
  have committed : expected = leg.committed := by
    have actual := exactLeg
    simp [PoolSupplyHost.executeSupplyLeg, summary.prepared, PoolAeneas.Proofs.commit_eq,
      PoolAeneas.Proofs.position_mutation_eq] at actual
    exact actual.1
  have reportedKey : leg.result.2.hub_asset = entry.action.hub_asset := by
    rw [summary.snapshotExact]
    change expected.hub_asset = _
    rw [summary.frame]
    exact key
  exact ⟨synced, minted, committed ▸ summary, reportedKey⟩

/-- The state selected by a successful extracted preparation is the row
memoized by the metered load. This holds before the write runs, so it
also supplies the cache evidence for a write that later fails. -/
theorem prepared_supply_write_uses_loaded_cache
    (params : ReadAdmitted ctx before.1.effects.accounting.store
      (PoolSupplyHost.paramsKey ctx.address entry.action.hub_asset))
    (state : ReadAdmitted ctx before.1.effects.accounting.store
      (PoolSupplyHost.marketKey ctx.address entry.action.hub_asset))
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache)
    (loaded : (loadMarket ctx entry.action.hub_asset).run before = (.ok market, renewed))
    (ready : PoolAeneas.Proofs.SupplyMarketReady
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market) entry)
    (prepared : ops.supply.prepare
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market) entry =
      .ok (committed, position)) :
    let writtenKey := PoolSupplyHost.marketKey ctx.address committed.hub_asset
    SupplyRenewalAdmitted ctx.ledger.storage ctx.admission
      (ctx.storageEffects.withContractComparison ctx.costs ctx.depth ctx.compareRemaining).compare
      ctx.contract writtenKey ∧
    ∃ cached : ContractDataXdr.PersistentEntry,
      renewed.1.cache writtenKey = some cached ∧
      Storage.valueAt renewed.1.effects.accounting.store
        (ctx.ledger.storage.slot .persistent writtenKey) = some cached.value := by
  let env := observedEnv (ledgerEnv ctx before.1.effects.accounting.store) entry.action.hub_asset market
  let result : Mutation × Snapshot :=
    (⟨⟨position⟩, PoolAeneas.Proofs.indexOf committed, entry.action.amount, committed.params.asset_decimals⟩,
      PoolAeneas.Proofs.snapOf committed)
  have applied : ops.supply.apply env entry = .ok result := by
    simp [ops.supply.apply, env, prepared, PoolAeneas.Proofs.commit_eq,
      PoolAeneas.Proofs.position_mutation_eq, result]
  obtain ⟨synced, sync, invariant, decimals, key⟩ := ready
  obtain ⟨_, expected, summary⟩ := PoolAeneas.Proofs.supply_accounting_vertical_spec env entry
    synced sync invariant decimals result applied
  have sameCommit : committed = expected := by
    have same := prepared.symm.trans summary.prepared
    have matched := congrArg (fun (outcome : Result (market_cache.Cache × math.fp.Ray)) => outcome.match) same
    simp at matched
    exact matched.1
  have sameMarket : committed.hub_asset = entry.action.hub_asset := by
    rw [sameCommit, summary.frame]
    exact key
  simpa only [sameMarket] using
    And.intro state.1 (load_market_establishes_cached_state params state coherent loaded)

/-- Match the reached reads with the stored invariant to discharge the
extracted accounting premise at that leg's input state. -/
theorem observed_market_ready_of_stored_invariant
    (healthy : PoolSupplyHost.StoredSupplyInvariant ctx.ledger.storage ctx.info.timestamp
      ctx.address ctx.addressId store entry.action.hub_asset)
    (params : (ledgerEnv ctx store).params entry.action.hub_asset.hub_id entry.action.hub_asset.asset =
      .ok market.params)
    (state : (ledgerEnv ctx store).state entry.action.hub_asset.hub_id entry.action.hub_asset.asset =
      .ok market.state) :
    PoolAeneas.Proofs.SupplyMarketReady
      (observedEnv (ledgerEnv ctx store) entry.action.hub_asset market) entry := by
  rw [observed_env_matches_ledger params state]
  obtain ⟨cache, loaded, invariant, model, decimals, _⟩ := healthy
  exact PoolSupplyHost.ledger_market_ready entry cache loaded invariant model decimals

/-- Once the metered reads and renewals reach a market with the stored
invariant, accrual and backing valuation return before minting. The
accrual flag and backing result come from the reached Params and State. -/
theorem reached_market_accrual_and_backing {key : Key}
    (healthy : PoolSupplyHost.StoredSupplyInvariant ctx.ledger.storage ctx.info.timestamp
      ctx.address ctx.addressId before.1.effects.accounting.store key)
    (params : ReadAdmitted ctx before.1.effects.accounting.store
      (PoolSupplyHost.paramsKey ctx.address key))
    (state : ReadAdmitted ctx before.1.effects.accounting.store
      (PoolSupplyHost.marketKey ctx.address key))
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache)
    (loaded : (loadMarket ctx key).run before = (.ok market, renewed)) :
    let env := observedEnv (ledgerEnv ctx before.1.effects.accounting.store) key market
    ∃ initial synced capped last,
      market_cache.Cache.load env key = .ok initial ∧
      PoolSupplyHost.syncWithCeiling env initial = .ok (synced, capped) ∧
      ops.synced_market env key = .ok synced ∧
      PoolAeneas.Proofs.AccrualProgress env
        (initial.current_timestamp.val - initial.last_timestamp.val) initial 0 last capped ∧
      PoolAeneas.Proofs.ChunkPost initial last ∧
      Aeneas.Std.WP.spec (guards.backing_shortfall synced) (fun shortfall => 0 ≤ shortfall.val) := by
  have ⟨paramsAgree, stateAgree, _, _⟩ := load_market_reads_agree params state coherent loaded
  dsimp only
  rw [observed_env_matches_ledger paramsAgree stateAgree]
  obtain ⟨initial, cacheLoad, invariant, model, decimals, ceiling⟩ := healthy
  let env := ledgerEnv ctx before.1.effects.accounting.store
  have loadedCache : market_cache.Cache.load env key = .ok initial := cacheLoad
  have domain := PoolAeneas.Proofs.AccrualDomain.of_poolInv invariant model
  obtain ⟨⟨synced, capped⟩, ran, last, progress, post, _⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
    (PoolSupplyHost.sync_with_ceiling_records_chunks env initial domain)
  have syncedRun : ops.synced_market env key = .ok synced := by
    rw [ops.synced_market, loadedCache, Aeneas.Std.bind_ok]
    exact PoolSupplyHost.sync_with_ceiling_projects ran
  obtain ⟨nextInv, _, sameParams, _, _, _⟩ := PoolAeneas.Proofs.spec_ok_eq
    (PoolAeneas.Proofs.synced_market_spec env _ initial cacheLoad invariant model) syncedRun
  have nextCeiling := PoolAeneas.Proofs.spec_ok_eq
    (PoolAeneas.Proofs.synced_market_keeps_ceiling env _ initial cacheLoad invariant model ceiling) syncedRun
  exact ⟨initial, synced, capped, last, cacheLoad, ran, syncedRun, progress, post,
    PoolAeneas.Proofs.backing_shortfall_returns synced nextInv nextCeiling
      (by rw [sameParams]; omega)⟩

private theorem untouched_market_values
    (ran : (runLeg ctx entry).run before = (.ok leg, after))
    (ready : PoolAeneas.Proofs.SupplyMarketReady
      (observedEnv (ledgerEnv ctx before.1.effects.accounting.store)
        entry.action.hub_asset leg.observed) entry)
    (marketCodec : ctx.addressId (ctx.address market.asset) = some market.asset)
    (entryCodec : ctx.addressId (ctx.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset)
    (different : market ≠ entry.action.hub_asset) :
    let c := ctx.ledger.storage
    let store := before.1.effects.accounting.store
    let next := after.1.effects.accounting.store
    Storage.valueAt next (c.slot .persistent (PoolSupplyHost.paramsKey ctx.address market)) =
      Storage.valueAt store (c.slot .persistent (PoolSupplyHost.paramsKey ctx.address market)) ∧
    Storage.valueAt next (c.slot .persistent (PoolSupplyHost.marketKey ctx.address market)) =
      Storage.valueAt store (c.slot .persistent (PoolSupplyHost.marketKey ctx.address market)) := by
  obtain ⟨_, _, summary, reported⟩ := accepted_leg_accounting ran ready
  have commitKey : leg.committed.hub_asset = entry.action.hub_asset := by
    rw [summary.snapshotExact] at reported
    exact reported
  refine ⟨accepted_leg_preserves_other_slot_values ran
    (PoolSupplyHost.params_and_state_slots_distinct ctx.ledger.storage ctx.address market leg.committed.hub_asset), ?_⟩
  ·
    have separated := PoolSupplyHost.market_slots_distinct ctx.ledger.storage
      marketCodec entryCodec different
    exact accepted_leg_preserves_other_slot_values ran (by rwa [commitKey])

private theorem market_invariant_of_matching_values
    {ctx : Context} {before after : GuestLedger.Store} {market : Key}
    (params : Storage.valueAt after (ctx.ledger.storage.slot .persistent (PoolSupplyHost.paramsKey ctx.address market)) =
      Storage.valueAt before (ctx.ledger.storage.slot .persistent (PoolSupplyHost.paramsKey ctx.address market)))
    (state : Storage.valueAt after (ctx.ledger.storage.slot .persistent (PoolSupplyHost.marketKey ctx.address market)) =
      Storage.valueAt before (ctx.ledger.storage.slot .persistent (PoolSupplyHost.marketKey ctx.address market)))
    (healthy : PoolSupplyHost.StoredSupplyInvariant ctx.ledger.storage ctx.info.timestamp
      ctx.address ctx.addressId before market) :
    PoolSupplyHost.StoredSupplyInvariant ctx.ledger.storage ctx.info.timestamp
      ctx.address ctx.addressId after market := by
  apply PoolSupplyHost.stored_supply_invariant_of_same_reads _ _ healthy
  · rw [PoolSupplyHost.readPoolData, PoolSupplyHost.readPoolData,
      Storage.get_contract_data_spec, Storage.get_contract_data_spec, params]
  · rw [PoolSupplyHost.readPoolData, PoolSupplyHost.readPoolData,
      Storage.get_contract_data_spec, Storage.get_contract_data_spec, state]

private def runLegs (ctx : Context) (seen : List Key) : List RuntimeVal → Step (List Leg)
  | [] => pure []
  | value :: more => do
    let some entry := PoolSupplyHost.decodeEntry ctx.addressId value | throw (.boundary .typeMismatch)
    let leg ← runLeg ctx entry
    let key := leg.result.2.hub_asset
    let duplicate ← accounting (aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
      types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen key)
    if duplicate then throw (.boundary (.hostError 0 16))
    runLegs ctx (seen ++ [key]) more >>= fun later => pure (leg :: later)

/-- The SDK skips an empty batch event. For a nonempty batch the typed
topics and snapshots reach the metered Host append after all leg writes. -/
def publishBatchEvent (ctx : Context) (legs : List Leg) : Step Unit :=
  ExceptT.mk fun state =>
    if legs.isEmpty then (.ok (), state)
    else
      let (status, effects, reached) := NativeSupplyBudget.runContractEventAppend ctx.ledger ctx.address
        ctx.costs state.1.effects state.2 PoolSupplyHost.batchTopics
        (.vector (legs.map fun leg => PoolSupplyHost.snapshotVal ctx.address leg.result.2))
      (status.mapError .boundary, {state.1 with effects}, reached)

/-- Run the Pool batch after owner authorization and instance renewal. Inputs
are the contract-type values, with no supplied accounting or write witnesses. -/
def runBatch (ctx : Context) (values : List RuntimeVal) : Step (List Leg) := do
  let legs ← runLegs ctx [] values
  publishBatchEvent ctx legs >>= fun _ => pure legs

/-- Every accepted batch leg starts at the state and meter left by the
previous leg, and its reported market passed the extracted search. -/
inductive BatchExecution (ctx : Context) : List Key → State → List RuntimeVal →
    List Leg → State → Prop
  | nil : BatchExecution ctx seen state [] [] state
  | cons (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
      (executed : (runLeg ctx entry).run before = (.ok leg, middle))
      (fresh : aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
        types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen leg.result.2.hub_asset = .ok false)
      (tail : BatchExecution ctx (seen ++ [leg.result.2.hub_asset]) middle more legs after) :
      BatchExecution ctx seen before (value :: more) (leg :: legs) after

/-- A leg reached by decoding and executing a prefix of this batch. The
prefix carries the ledger, decoded cache and meter from the same execution. -/
inductive BatchReaches (ctx : Context) : List Key → State → List RuntimeVal →
    State → Entry → Leg → Prop
  | first (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
      (ran : (runLeg ctx entry).run before = (.ok leg, middle)) :
      BatchReaches ctx seen before (value :: more) before entry leg
  | later (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some head)
      (ran : (runLeg ctx head).run before = (.ok headLeg, middle))
      (fresh : aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
        types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen headLeg.result.2.hub_asset = .ok false)
      (reached : BatchReaches ctx (seen ++ [headLeg.result.2.hub_asset]) middle more reachedAt entry leg) :
      BatchReaches ctx seen before (value :: more) reachedAt entry leg

def BatchMarketsReady (ctx : Context) (seen : List Key) (start : State) (values : List RuntimeVal) : Prop :=
  ∀ reached entry leg, BatchReaches ctx seen start values reached entry leg →
    PoolAeneas.Proofs.SupplyMarketReady
      (observedEnv (ledgerEnv ctx reached.1.effects.accounting.store)
        entry.action.hub_asset leg.observed) entry

/-- Match each observation with the typed ledger at the reached state. -/
def BatchReadsAgree (ctx : Context) (seen : List Key) (start : State) (values : List RuntimeVal) : Prop :=
  ∀ reached entry leg, BatchReaches ctx seen start values reached entry leg →
    let env := ledgerEnv ctx reached.1.effects.accounting.store
    env.params entry.action.hub_asset.hub_id entry.action.hub_asset.asset = .ok leg.observed.params ∧
      env.state entry.action.hub_asset.hub_id entry.action.hub_asset.asset = .ok leg.observed.state

def BatchReadDomain (ctx : Context) (seen : List Key) (start : State) (values : List RuntimeVal) : Prop :=
  ∀ reached entry leg, BatchReaches ctx seen start values reached entry leg →
    ReadAdmitted ctx reached.1.effects.accounting.store (PoolSupplyHost.paramsKey ctx.address entry.action.hub_asset) ∧
      ReadAdmitted ctx reached.1.effects.accounting.store (PoolSupplyHost.marketKey ctx.address entry.action.hub_asset)

/-- Every reached leg reads the ledger values, starting from a coherent
cache. No subsequent cache state is supplied by the caller. -/
theorem batch_reads_agree_from_initial_cache
    (covered : BatchReadDomain ctx seen before values)
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache) :
    BatchReadsAgree ctx seen before values := by
  intro reached entry leg reachedBy
  induction reachedBy with
  | first decoded ran =>
    obtain ⟨params, state⟩ := covered _ _ _ (.first decoded ran)
    obtain ⟨p, s, _⟩ := accepted_leg_reads_agree_and_preserve_cache params state coherent ran
    exact ⟨p, s⟩
  | later decoded ran fresh _ ih =>
    obtain ⟨params, state⟩ := covered _ _ _ (.first decoded ran)
    obtain ⟨_, _, next⟩ := accepted_leg_reads_agree_and_preserve_cache params state coherent ran
    exact ih (fun reached entry leg trace => covered reached entry leg (.later decoded ran fresh trace)) next

/-- For a batch with distinct input markets, the initial ledger invariant
and read agreement suffice for every reached leg. Earlier legs cannot
change the market values used for a later leg. -/
theorem batch_markets_ready_from_initial
    {entries : List Entry}
    (agreement : BatchReadsAgree ctx seen before (entries.map (PoolSupplyHost.entryVal ctx.address)))
    (distinct : (entries.map (fun entry : Entry => entry.action.hub_asset)).Nodup)
    (codec : ∀ entry ∈ entries,
      ctx.addressId (ctx.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset)
    (initial : ∀ entry ∈ entries, PoolSupplyHost.StoredSupplyInvariant ctx.ledger.storage ctx.info.timestamp
      ctx.address ctx.addressId before.1.effects.accounting.store entry.action.hub_asset) :
    BatchMarketsReady ctx seen before (entries.map (PoolSupplyHost.entryVal ctx.address)) := by
  intro reached entry leg reachedBy
  generalize input : entries.map (PoolSupplyHost.entryVal ctx.address) = values at agreement reachedBy
  induction reachedBy generalizing entries with
  | first decoded ran =>
    cases entries with
    | nil => simp at input
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at input
      have canonical := PoolSupplyHost.decode_canonical_entry ctx.address ctx.addressId first (codec first (List.mem_cons_self ..))
      have matched := decoded
      rw [← input.1, canonical] at matched
      cases matched
      obtain ⟨params, state⟩ := agreement _ _ _ (.first decoded ran)
      exact observed_market_ready_of_stored_invariant (initial _ (by simp)) params state
  | later decoded ran fresh deeper ih =>
    cases entries with
    | nil => simp at input
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at input
      have headCodec := codec first (List.mem_cons_self ..)
      have canonical := PoolSupplyHost.decode_canonical_entry ctx.address ctx.addressId first headCodec
      have matched := decoded
      rw [← input.1, canonical] at matched
      cases matched
      obtain ⟨params, state⟩ := agreement _ _ _ (.first decoded ran)
      have ready := observed_market_ready_of_stored_invariant (initial _ (List.mem_cons_self ..)) params state
      obtain ⟨freshKey, otherKeys⟩ := List.nodup_cons.mp distinct
      have tailCodec : ∀ entry ∈ later,
          ctx.addressId (ctx.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset :=
        fun entry member => codec entry (List.mem_cons_of_mem _ member)
      apply ih otherKeys tailCodec _ input.2 (fun reached entry leg trace =>
        agreement reached entry leg (.later decoded ran fresh trace))
      intro next member
      obtain ⟨p, s⟩ := untouched_market_values ran ready (tailCodec next member) headCodec
        (fun same => freshKey (List.mem_map.mpr ⟨next, member, same⟩))
      exact market_invariant_of_matching_values p s (initial next (List.mem_cons_of_mem _ member))

/-- Ledger-side premises for one market at batch entry. -/
def MarketLedgerAdmitted (ctx : Context) (store : GuestLedger.Store) (key : Key) : Prop :=
  ((∃ raw, PoolSupplyHost.readPoolData ctx.ledger.storage store (PoolSupplyHost.paramsKey ctx.address key) = .ok raw) →
    PoolSupplyHost.StoredSupplyInvariant ctx.ledger.storage ctx.info.timestamp ctx.address ctx.addressId store key) ∧
    ReadAdmitted ctx store (PoolSupplyHost.paramsKey ctx.address key) ∧
    ReadAdmitted ctx store (PoolSupplyHost.marketKey ctx.address key)

theorem market_ledger_admitted_from_native_values
    {ctx : Context} {store : GuestLedger.Store} {key : Key}
    (healthy : PoolSupplyHost.StoredSupplyInvariant ctx.ledger.storage ctx.info.timestamp
      ctx.address ctx.addressId store key)
    (distinct : (ctx.admission.ledger.map Prod.fst).toList.Nodup)
    (covered : ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key],
      SupplyRenewalAdmitted ctx.ledger.storage ctx.admission
        (ctx.storageEffects.withContractComparison ctx.costs ctx.depth ctx.compareRemaining).compare ctx.contract slot)
    (projected : ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key],
      Storage.valueAt store (ctx.ledger.storage.slot .persistent slot) =
        (admittedPoolStorageEntry ctx.admission ctx.contract slot).map Storage.Entry.value) :
    MarketLedgerAdmitted ctx store key :=
  ⟨fun _ => healthy,
    read_admitted_from_native_value (covered _ (by simp)) distinct (projected _ (by simp)),
    read_admitted_from_native_value (covered _ (by simp)) distinct (projected _ (by simp))⟩

/-- Structural read admissibility comes from the native ledger. A
successful Params read supplies enrollment, so no market-specific
accounting or existence assumption is needed at transaction entry. -/
theorem market_ledger_admitted_from_stored_accounting
    {ctx : Context} {store : GuestLedger.Store} {key : Key} {tracked : Key → Prop}
    (covered : PoolSupplyHost.MarketParamsCovered (PoolSupplyHost.marketAccountingView ctx.ledger.storage)
      ctx.address tracked store)
    (healthy : ∀ market, tracked market →
      PoolSupplyHost.StoredSupplyInvariant (PoolSupplyHost.marketAccountingView ctx.ledger.storage)
        ctx.info.timestamp ctx.address ctx.addressId store market)
    (params : ReadAdmitted ctx store (PoolSupplyHost.paramsKey ctx.address key))
    (state : ReadAdmitted ctx store (PoolSupplyHost.marketKey ctx.address key)) :
    MarketLedgerAdmitted ctx store key := by
  refine ⟨?_, params, state⟩
  intro readable
  obtain ⟨raw, read⟩ := readable
  have inView := PoolSupplyHost.live_pool_read_matches_accounting_view read
  exact PoolSupplyHost.stored_supply_invariant_rebase_same_clock (healthy key (covered key raw inView))
    (PoolSupplyHost.read_pool_data_same_access rfl
      (params.1.1.trans (PoolSupplyHost.market_accounting_access _ _).symm))
    (PoolSupplyHost.read_pool_data_same_access rfl
      (state.1.1.trans (PoolSupplyHost.market_accounting_access _ _).symm))

/-- The native admission must identify the actual persistent entries for
the Params and State keys. These premises contain no accounting facts. -/
def MarketNativeRows (ctx : Context) (store : GuestLedger.Store) (key : Key) : Prop :=
  ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key],
    SupplyRenewalAdmitted ctx.ledger.storage ctx.admission
      (ctx.storageEffects.withContractComparison ctx.costs ctx.depth ctx.compareRemaining).compare ctx.contract slot ∧
    store (ctx.ledger.storage.slot .persistent slot) =
      admittedPoolStorageEntry ctx.admission ctx.contract slot

theorem market_native_rows_admit_reads {ctx store key}
    (distinct : (ctx.admission.ledger.map Prod.fst).toList.Nodup)
    (native : MarketNativeRows ctx store key) :
    ReadAdmitted ctx store (PoolSupplyHost.paramsKey ctx.address key) ∧
      ReadAdmitted ctx store (PoolSupplyHost.marketKey ctx.address key) := by
  have admitted slot member :=
    read_admitted_from_native_value (native slot member).1 distinct
      (congrArg (Option.map Storage.Entry.value) (native slot member).2)
  exact ⟨admitted _ (by simp), admitted _ (by simp)⟩

/-- The SDK's market key encodes a variant symbol followed by the
asset and hub ID map. The map fields have the same encoded order as Rust. -/
private theorem market_key_reads (tag : String) (small : tag.toUTF8.size ≤ 32)
    (market : Key) (address : RuntimeVal) {depth : Nat} (room : 12 ≤ depth)
    (asset : ScValDecode.ReadsEncoding (depth - 8) address) :
    let slot := RuntimeVal.vector [.symbol tag.toUTF8, .map
      [(.symbol "asset".toUTF8, address), (.symbol "hub_id".toUTF8, .u32 (BitVec.ofNat 32 market.hub_id.val))]]
    ScValDecode.ReadsEncoding (depth + 1) slot := by
  dsimp only
  apply ScValDecode.reads_encoding_vector _ (by omega) (by change 2 < 2 ^ 32; decide)
  intro item member
  simp only [List.mem_cons, List.mem_nil_iff, or_false] at member
  rcases member with rfl | rfl
  · exact ScValDecode.reads_encoding_symbol _ (by omega) small
  · rw [show depth - 3 = depth - 4 + 1 by omega]
    apply ScValDecode.reads_encoding_map _ (by omega) (by change 2 < 2 ^ 32; decide)
    rw [show depth - 4 - 4 = depth - 8 by omega]
    intro row member
    simp only [List.mem_cons, List.mem_nil_iff, or_false] at member
    rcases member with rfl | rfl
    · exact ⟨ScValDecode.reads_encoding_symbol _ (by omega) (by decide), asset⟩
    · exact ⟨ScValDecode.reads_encoding_symbol _ (by omega) (by decide),
        ScValDecode.reads_encoding_u32 _ (by omega)⟩

/-- The state payload used by the Pool's storage writes is readable at
the ledger-entry value cursor. -/
theorem pool_state_entry_reads (state : types.pool.PoolStateRaw) :
    ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) (PoolSupplyHost.stateVal state) := by
  unfold PoolSupplyHost.stateVal
  apply ScValDecode.reads_encoding_map (depth := ScValDecode.xdrDepthLimit - 4) _
    (by decide) (by change 7 < 2 ^ 32; decide)
  intro row member
  simp only [List.mem_cons, List.mem_nil_iff, or_false] at member
  rcases member with rfl | rfl | rfl | rfl | rfl | rfl | rfl
  all_goals
    refine ⟨ScValDecode.reads_encoding_symbol _ (by decide) (by decide), ?_⟩
    first
    | exact ScValDecode.reads_encoding_int128 _ _ (by decide)
    | exact ScValDecode.reads_encoding_u64 _ (by decide)

/-- Every parameter field decodes from its storage encoding. The asset
address is read at the same depth as the other fields. -/
theorem pool_params_entry_reads (address : Nat → RuntimeVal) (params : types.pool.MarketParamsRaw)
    (assetReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 8) (address params.asset_id)) :
    ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) (PoolSupplyHost.marketParamsVal address params) := by
  unfold PoolSupplyHost.marketParamsVal
  apply ScValDecode.reads_encoding_map (depth := ScValDecode.xdrDepthLimit - 4) _
    (by decide) (by change 13 < 2 ^ 32; decide)
  intro row member
  simp only [List.mem_cons, List.mem_nil_iff, or_false] at member
  rcases member with rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl | rfl
  all_goals
    refine ⟨ScValDecode.reads_encoding_symbol _ (by decide) (by decide), ?_⟩
    first
    | exact assetReads
    | exact ScValDecode.reads_encoding_int128 _ _ (by decide)
    | exact ScValDecode.reads_encoding_u32 _ (by decide)
    | exact ScValDecode.reads_encoding_bool _ (by decide)

/-- The selected market declares its two keys and submits the typed ledger
slots with their native entry bytes and separate TTL metadata. -/
def MarketInputFootprint (ctx : Context) (store : GuestLedger.Store)
    (declared : List Code.stellar_xdr.generated.ledger_key.LedgerKey)
    (inputs : List StorageAdmission.LedgerInput) (key : Key) : Prop :=
  (∀ depth, 6 ≤ depth → ScValDecode.ReadsEncoding depth (ctx.address key.asset)) ∧
  ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key],
    let nativeKey := Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot) .Persistent
    let stored := store (ctx.ledger.storage.slot .persistent slot)
    nativeKey ∈ declared ∧
    (∀ entry, stored = some entry → ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) entry.value) ∧
    ∀ submitted, (nativeKey, submitted) ∈ declared.zip inputs →
      ∃ lastModified extension rentSize,
        submitted = encodePoolLedgerInput ctx.contract slot stored lastModified extension rentSize

private theorem pool_access_from_declared_row {ctx : Context} {key : RuntimeVal}
    (member : (Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode key) .Persistent,
      writable) ∈ ctx.admission.footprint) :
    ∃ access, admittedPoolAccess ctx.admission ctx.contract key = some access := by
  let selects := fun (row : Code.stellar_xdr.generated.ledger_key.LedgerKey × Bool) =>
    isPersistentKey ctx.contract (ScValEncode.encode key) row.1
  cases selected : ctx.admission.footprint.find? selects with
  | none =>
    have missing := Array.find?_eq_none.mp selected _ member
    exact (missing (is_persistent_key_canonical ctx.contract (ScValEncode.encode key))).elim
  | some row =>
    exact ⟨if row.2 then .readWrite else .readOnly, by simp [admittedPoolAccess, selects, selected]⟩

private theorem pool_market_slot_reads {ctx : Context} {depth : Nat}
    (room : 12 ≤ depth) (asset : ScValDecode.ReadsEncoding (depth - 8) (ctx.address key.asset))
    (member : slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key]) :
    ScValDecode.ReadsEncoding (depth + 1) slot := by
  simp only [List.mem_cons, List.mem_nil_iff, or_false] at member
  rcases member with rfl | rfl
  · exact market_key_reads "Params" (by decide) key (ctx.address key.asset) room asset
  · exact market_key_reads "State" (by decide) key (ctx.address key.asset) room asset

/-- The accepted Params or State key must consume the exact XDR encoding
of its variant, asset address and hub ID in SDK order. -/
theorem pool_market_slot_consumes_encoding {ctx : Context} {key : Key}
    (contractAsset : ∃ hash, ctx.address key.asset = .contractAddress hash)
    (member : slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key]) :
    ScValDecode.ConsumesEncoding (ScValDecode.xdrDepthLimit - 3) slot := by
  have marketKey (tag : String) :
      ScValDecode.ConsumesEncoding (ScValDecode.xdrDepthLimit - 3)
        (.vector [.symbol tag.toUTF8, .map [(.symbol "asset".toUTF8, ctx.address key.asset),
          (.symbol "hub_id".toUTF8, .u32 (BitVec.ofNat 32 key.hub_id.val))]]) := by
    obtain ⟨hash, asset⟩ := contractAsset
    rw [asset]
    apply ScValDecode.consumes_encoding_vector
    intro item present
    simp only [List.mem_cons, List.mem_nil_iff, or_false] at present
    rcases present with rfl | rfl
    · exact ScValDecode.consumes_encoding_symbol _ _
    · apply ScValDecode.consumes_encoding_map
      intro row present
      simp only [List.mem_cons, List.mem_nil_iff, or_false] at present
      rcases present with rfl | rfl
      · exact ⟨ScValDecode.consumes_encoding_symbol _ _, ScValDecode.consumes_encoding_contract_address _ _⟩
      · exact ⟨ScValDecode.consumes_encoding_symbol _ _, ScValDecode.consumes_encoding_u32 _ _⟩
  simp only [List.mem_cons, List.mem_nil_iff, or_false] at member
  rcases member with rfl | rfl
  · exact marketKey "Params"
  · exact marketKey "State"

/-- A reached cold Params or State read certifies the original envelope
without a separate canonical-header premise for the queried market key. -/
theorem cold_pool_market_read_certifies_envelope
    {ctx : Context} {key : Key} {store : GuestLedger.Store} {meter : Budget.Meter}
    (contractAsset : ∃ hash, ctx.address key.asset = .contractAddress hash)
    (member : slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key])
    (distinct : (ctx.admission.ledger.map Prod.fst).toList.Nodup)
    (original : (Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot) .Persistent,
      some (bytes, ttl)) ∈ ctx.admission.ledger)
    (footprintCanonical : ∀ probe ∈ ctx.admission.footprint.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (ledgerCanonical : ∀ probe ∈ (projectAdmittedPoolRead ctx.admission ctx.ledger.storage ctx.contract store).ledger.map
      Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (cold : cache slot = none)
    (ran : runPoolReadWithDecodedEntry ctx.costs ctx.storageEffects
      (projectAdmittedPoolRead ctx.admission ctx.ledger.storage ctx.contract store)
      ctx.depth ctx.compareRemaining ctx.contract slot cache meter = (.ok value, next, charged)) :
    ∃ envelope, admittedPoolEnvelope ctx.contract slot (some (bytes, ttl)) = some envelope := by
  have assetReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 9) (ctx.address key.asset) := by
    obtain ⟨hash, asset⟩ := contractAsset
    rw [asset]
    exact ScValDecode.reads_encoding_contract_address hash (by decide)
  have query := ScValDecode.decode_of_reads_encoding
    (pool_market_slot_reads (depth := ScValDecode.xdrDepthLimit - 1) (by decide) assetReads member)
  exact cold_pool_read_certifies_original_envelope distinct query original
    (pool_market_slot_consumes_encoding contractAsset member) footprintCanonical ledgerCanonical cold ran

private theorem projected_read_keys_canonical {ctx : Context} {store : GuestLedger.Store}
    (ledgerCanonical : ∀ probe ∈ ctx.admission.ledger.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    : ∀ probe ∈ (projectAdmittedPoolRead ctx.admission ctx.ledger.storage ctx.contract store).ledger.map Prod.fst,
      ScValCompare.CanonicalLedgerKey probe := by
  intro probe member
  obtain ⟨row, present, rfl⟩ := Array.mem_map.mp member
  obtain ⟨index, inBounds, rfl⟩ := Array.mem_iff_getElem.mp present
  have fits : index < ctx.admission.ledger.size := by
    simpa [projectAdmittedPoolRead] using inBounds
  rw [project_admitted_pool_read_key ctx.admission ctx.ledger.storage ctx.contract _ index fits]
  exact ledgerCanonical _ (Array.mem_map.mpr ⟨_, Array.mem_iff_getElem.mpr ⟨index, fits, rfl⟩, rfl⟩)

private theorem accepted_read_key_in_footprint
    {ctx : Context}
    (footprintCanonical : ∀ probe ∈ ctx.admission.footprint.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (ledgerCanonical : ∀ probe ∈ ctx.admission.ledger.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (query : ScValDecode.decode (ScValEncode.encode slot) = .ok slot)
    (ran : (read ctx slot decode).run before = (.ok value, after)) :
    Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot) .Persistent ∈
      ctx.admission.footprint.map Prod.fst := by
  obtain ⟨_, _, native, _, _⟩ := accepted_read_observes_value ran
  exact (successful_pool_read_selects_declared_row query footprintCanonical
    (projected_read_keys_canonical ledgerCanonical) native).1

/-- Every successful metered market load looked up its exact Params and
State keys in the enforcing footprint, including on a warm-cache read. -/
theorem loaded_market_keys_declared
    {ctx : Context} {key : Key}
    (footprintCanonical : ∀ probe ∈ ctx.admission.footprint.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (ledgerCanonical : ∀ probe ∈ ctx.admission.ledger.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (assetReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 9) (ctx.address key.asset))
    (ran : (loadMarket ctx key).run before = (.ok observed, after)) :
    ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key],
      Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot) .Persistent ∈
        ctx.admission.footprint.map Prod.fst := by
  intro slot member
  have reads : ScValDecode.ReadsEncoding ScValDecode.xdrDepthLimit slot :=
    pool_market_slot_reads (depth := ScValDecode.xdrDepthLimit - 1) (by decide) assetReads member
  have query := ScValDecode.decode_of_reads_encoding reads
  obtain ⟨_, _, _, params, state, _, _⟩ := load_market_steps ran
  simp only [List.mem_cons, List.mem_nil_iff, or_false] at member
  rcases member with rfl | rfl
  · exact accepted_read_key_in_footprint footprintCanonical ledgerCanonical query params
  · exact accepted_read_key_in_footprint footprintCanonical ledgerCanonical query state

/-- Collect the native footprint declarations from the loads actually
executed by the batch. The caller supplies encoding for its own entries. -/
theorem accepted_batch_market_keys_declared
    {ctx : Context} {entries : List Entry}
    (footprintCanonical : ∀ probe ∈ ctx.admission.footprint.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (ledgerCanonical : ∀ probe ∈ ctx.admission.ledger.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (executed : BatchExecution ctx seen before values legs after)
    (input : entries.map (PoolSupplyHost.entryVal ctx.address) = values)
    (codec : ∀ entry ∈ entries, ctx.addressId (ctx.address entry.action.hub_asset.asset) =
      some entry.action.hub_asset.asset)
    (assetReads : ∀ entry ∈ entries,
      ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 9) (ctx.address entry.action.hub_asset.asset)) :
    ∀ entry ∈ entries, ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address entry.action.hub_asset,
      PoolSupplyHost.marketKey ctx.address entry.action.hub_asset],
      Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot) .Persistent ∈
        ctx.admission.footprint.map Prod.fst := by
  induction executed generalizing entries with
  | nil =>
    cases entries with
    | nil => simp
    | cons first later => simp at input
  | cons decoded ran _ _ ih =>
    cases entries with
    | nil => simp at input
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at input
      have firstReads := assetReads first (List.mem_cons_self ..)
      rw [← input.1, PoolSupplyHost.decode_canonical_entry ctx.address ctx.addressId first
        (codec first (List.mem_cons_self ..))] at decoded
      cases decoded
      obtain ⟨_, _, loaded, _, _, _⟩ := leg_uses_reached_market_and_commit ran
      intro entry present
      rcases List.mem_cons.mp present with rfl | laterEntry
      · exact loaded_market_keys_declared footprintCanonical ledgerCanonical firstReads loaded
      · exact ih input.2 (fun entry member => codec entry (List.mem_cons_of_mem _ member))
          (fun entry member => assetReads entry (List.mem_cons_of_mem _ member)) entry laterEntry

private def useAdmittedPoolSlot (ctx : Context) (slot : Storage.Slot Auth.ContractId RuntimeVal) : Prop :=
  slot.contract = ctx.ledger.storage.currentContract ∧ slot.durability = .persistent ∧
    (admittedPoolAccess ctx.admission ctx.contract slot.key).isSome

private instance (ctx : Context) (slot : Storage.Slot Auth.ContractId RuntimeVal) :
    Decidable (useAdmittedPoolSlot ctx slot) := by
  unfold useAdmittedPoolSlot
  infer_instance

/-- Use admitted XDR as the authoritative value of the declared Pool slots.
The existing store supplies the rest of the transaction's ledger. -/
def withAdmittedPoolStore (ctx : Context) (store : GuestLedger.Store) : GuestLedger.Store := fun slot =>
  if useAdmittedPoolSlot ctx slot then admittedPoolStorageEntry ctx.admission ctx.contract slot.key
  else store slot

theorem admitted_pool_store_keeps_other_contract {ctx : Context} {store : GuestLedger.Store}
    {slot : Storage.Slot Auth.ContractId RuntimeVal}
    (outside : slot.contract ≠ ctx.ledger.storage.currentContract) :
    withAdmittedPoolStore ctx store slot = store slot := by
  simp [withAdmittedPoolStore, useAdmittedPoolSlot, outside]

/-- Only declared Pool persistent slots are reopened from native XDR. -/
def withAdmittedPoolFrame (ctx : Context) (frame : GuestLedger.FrameStore) : GuestLedger.FrameStore := fun slot =>
  if useAdmittedPoolSlot ctx slot then
    GuestLedger.startStorageFrame (fun query => admittedPoolStorageEntry ctx.admission ctx.contract query.key) slot
  else frame slot

@[simp] theorem commit_admitted_pool_frame (ctx : Context) (frame : GuestLedger.FrameStore) :
    GuestLedger.commitStorageFrame (withAdmittedPoolFrame ctx frame) =
      withAdmittedPoolStore ctx (GuestLedger.commitStorageFrame frame) := by
  funext slot
  unfold GuestLedger.commitStorageFrame withAdmittedPoolFrame withAdmittedPoolStore
  split
  · exact congrFun (GuestLedger.commit_untouched_storage _) slot
  · rfl

private theorem market_native_rows_of_slots {ctx : Context} {store key}
    {base : GuestLedger.StorageContext}
    (layout : NativeAdmissionLayout ctx.admission
      (ctx.storageEffects.withContractComparison ctx.costs ctx.depth ctx.compareRemaining).compare)
    (footprint : ctx.ledger.storage = withAdmittedPoolFootprint base ctx.admission ctx.contract)
    (assetReads : ∀ depth, 6 ≤ depth → ScValDecode.ReadsEncoding depth (ctx.address key.asset))
    (slotEvidence : ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key],
      (∃ access, admittedPoolAccess ctx.admission ctx.contract slot = some access) ∧
      (∀ payload, (Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot)
          .Persistent, payload) ∈ ctx.admission.ledger →
        ∃ envelope, admittedPoolEnvelope ctx.contract slot payload = some envelope) ∧
      store (ctx.ledger.storage.slot .persistent slot) =
        admittedPoolStorageEntry ctx.admission ctx.contract slot) :
    MarketNativeRows ctx store key := by
  intro slot member
  obtain ⟨⟨access, granted⟩, envelopes, stored⟩ := slotEvidence slot member
  have keyReads : ScValDecode.ReadsEncoding ScValDecode.xdrDepthLimit slot :=
    pool_market_slot_reads (depth := ScValDecode.xdrDepthLimit - 1) (by decide)
      (assetReads _ (by decide)) member
  refine ⟨?_, stored⟩
  rw [footprint]
  exact renewal_admitted_from_native_maps layout ⟨ScValDecode.decode_of_reads_encoding keyReads, envelopes⟩ granted

/-- Every original admitted row at this slot has a valid lazy envelope. -/
def EntryEnvelopeCertified (ctx : Context) (slot : RuntimeVal) : Prop :=
  ∀ payload, (Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot) .Persistent,
    payload) ∈ ctx.admission.ledger →
  ∃ envelope, admittedPoolEnvelope ctx.contract slot payload = some envelope

/-- A warm slot keeps the certificate for its original admitted entry, even
if the execution has since written a new value at the same key. -/
def CacheEnvelopesCertified (ctx : Context) (cache : PoolDecodedCache) : Prop :=
  ∀ slot row, cache slot = some row → EntryEnvelopeCertified ctx slot

theorem empty_cache_envelopes_certified (ctx : Context) :
    CacheEnvelopesCertified ctx (fun _ => none) := by
  intro slot row absent
  cases absent

private theorem cached_envelopes_after_update {ctx : Context} {cache : PoolDecodedCache}
    (existing : CacheEnvelopesCertified ctx cache)
    (certified : EntryEnvelopeCertified ctx slot) :
    CacheEnvelopesCertified ctx (updatePoolCache cache slot (some row)) := by
  intro other cached found
  by_cases same : other = slot
  · subst other
    exact certified
  · exact existing other cached (by simpa [updatePoolCache, same] using found)

/-- The asset address used to encode the selected Pool market keys. -/
def MarketAssetIsContract (ctx : Context) (key : Key) : Prop :=
  ∃ id, ctx.address key.asset = .contractAddress id

theorem MarketAssetIsContract.address_reads {ctx : Context} {key : Key}
    (domain : MarketAssetIsContract ctx key) {depth : Nat} (room : 5 ≤ depth) :
    ScValDecode.ReadsEncoding depth (ctx.address key.asset) := by
  obtain ⟨id, asset⟩ := domain
  rw [asset]
  exact ScValDecode.reads_encoding_contract_address id room

/-- Each original lazy row at a selected market key has a valid envelope.
The contract address is the value used by the SDK to build both keys. -/
def MarketEntryEncodings (ctx : Context) (key : Key) : Prop :=
  MarketAssetIsContract ctx key ∧
  ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key],
    EntryEnvelopeCertified ctx slot

theorem MarketEntryEncodings.address_reads {ctx : Context} {key : Key}
    (encoding : MarketEntryEncodings ctx key) {depth : Nat} (room : 5 ≤ depth) :
    ScValDecode.ReadsEncoding depth (ctx.address key.asset) :=
  encoding.1.address_reads room

/-- Canonical native admission supplies one order and one payload per key. -/
structure CanonicalPoolAdmission (ctx : Context) : Prop where
  distinct : (ctx.admission.ledger.map Prod.fst).toList.Nodup
  footprint : ∀ probe ∈ ctx.admission.footprint.map Prod.fst, ScValCompare.CanonicalLedgerKey probe
  ledger : ∀ probe ∈ ctx.admission.ledger.map Prod.fst, ScValCompare.CanonicalLedgerKey probe

private theorem accepted_market_read_certifies_envelope
    {ctx : Context} {key : Key}
    (admission : CanonicalPoolAdmission ctx)
    (domain : MarketAssetIsContract ctx key)
    (member : slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key])
    (cached : CacheEnvelopesCertified ctx before.1.cache)
    (ran : (read ctx slot decode).run before = (.ok value, after)) :
    EntryEnvelopeCertified ctx slot ∧ CacheEnvelopesCertified ctx after.1.cache := by
  obtain ⟨_, _, native, _, _⟩ := accepted_read_observes_value ran
  have query := ScValDecode.decode_of_reads_encoding
    (pool_market_slot_reads (depth := ScValDecode.xdrDepthLimit - 1) (by decide)
      (domain.address_reads (by decide)) member)
  obtain ⟨_, _, _, _, row, _, _, _, updated⟩ := successful_pool_read_selects_declared_row
    query admission.footprint (projected_read_keys_canonical admission.ledger) native
  have certified : EntryEnvelopeCertified ctx slot := by
    cases warm : before.1.cache slot with
    | some row => exact cached slot row warm
    | none =>
      intro payload original
      cases payload with
      | none => exact ⟨_, rfl⟩
      | some payload =>
        obtain ⟨bytes, ttl⟩ := payload
        exact cold_pool_market_read_certifies_envelope domain member admission.distinct original
          admission.footprint
          (projected_read_keys_canonical admission.ledger) warm native
  exact ⟨certified, updated.symm ▸ cached_envelopes_after_update (row := row) cached certified⟩

/-- Each successful market load certifies both original envelopes. Cold
reads derive the certificates and warm reads use those already in the cache. -/
theorem market_load_certifies_entry_encodings
    {ctx : Context} {key : Key}
    (admission : CanonicalPoolAdmission ctx)
    (domain : MarketAssetIsContract ctx key)
    (cached : CacheEnvelopesCertified ctx before.1.cache)
    (ran : (loadMarket ctx key).run before = (.ok observed, after)) :
    MarketEntryEncodings ctx key ∧ CacheEnvelopesCertified ctx after.1.cache := by
  obtain ⟨_, _, _, params, state, first, second⟩ := load_market_steps ran
  obtain ⟨paramsEnvelope, paramsCache⟩ := accepted_market_read_certifies_envelope admission domain (by simp)
    cached params
  obtain ⟨stateEnvelope, stateCache⟩ := accepted_market_read_certifies_envelope admission domain (by simp)
    paramsCache state
  rw [(renew_preserves_values_and_cache second).1, (renew_preserves_values_and_cache first).1]
  refine ⟨⟨domain, ?_⟩, stateCache⟩
  intro slot member
  simp only [List.mem_cons, List.mem_nil_iff, or_false] at member
  rcases member with rfl | rfl
  · exact paramsEnvelope
  · exact stateEnvelope

private theorem executed_supply_leg_keeps_market {env entry prepared result}
    (ran : PoolSupplyHost.executeSupplyLeg env entry = .ok (prepared, result)) :
    prepared.hub_asset = entry.action.hub_asset := by
  unfold PoolSupplyHost.executeSupplyLeg at ran
  obtain ⟨⟨final, position⟩, accounted, ran⟩ := PoolAeneas.Proofs.bind_eq_ok ran
  simp only [PoolAeneas.Proofs.commit_eq, PoolAeneas.Proofs.position_mutation_eq, bind_ok] at ran
  have same := (Prod.mk.inj (Result.ok_injective ran)).1
  rw [← same]
  unfold ops.supply.prepare at accounted
  obtain ⟨⟨market, old⟩, loaded, accounted⟩ := PoolAeneas.Proofs.bind_eq_ok accounted
  obtain ⟨_, _, synced, _⟩ := PoolAeneas.Proofs.load_leg_ok env entry.action market old loaded
  obtain ⟨_, _, accounted⟩ := PoolAeneas.Proofs.bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := PoolAeneas.Proofs.bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := PoolAeneas.Proofs.bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := PoolAeneas.Proofs.bind_eq_ok accounted
  obtain ⟨booked, minted, accounted⟩ := PoolAeneas.Proofs.bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := PoolAeneas.Proofs.bind_eq_ok accounted
  obtain ⟨credited, deposited, accounted⟩ := PoolAeneas.Proofs.bind_eq_ok accounted
  have finalKey := (Prod.mk.inj (Result.ok_injective accounted)).1
  unfold market_cache.shares.Cache.mint_supply at minted
  obtain ⟨_, _, minted⟩ := PoolAeneas.Proofs.bind_eq_ok minted
  unfold market_cache.cash.Cache.credit_cash at deposited
  obtain ⟨_, _, deposited⟩ := PoolAeneas.Proofs.bind_eq_ok deposited
  obtain ⟨_, _, deposited⟩ := PoolAeneas.Proofs.bind_eq_ok deposited
  obtain ⟨_, _, deposited⟩ := PoolAeneas.Proofs.bind_eq_ok deposited
  rw [← finalKey, ← Result.ok_injective deposited, ← Result.ok_injective minted]
  unfold ops.synced_market at synced
  obtain ⟨initial, initialized, synced⟩ := PoolAeneas.Proofs.bind_eq_ok synced
  change market.hub_asset = entry.action.hub_asset
  rw [PoolAeneas.Proofs.global_sync_keeps_market synced]
  unfold market_cache.Cache.load at initialized
  obtain ⟨_, _, initialized⟩ := PoolAeneas.Proofs.bind_eq_ok initialized
  obtain ⟨_, _, initialized⟩ := PoolAeneas.Proofs.bind_eq_ok initialized
  obtain ⟨_, _, initialized⟩ := PoolAeneas.Proofs.bind_eq_ok initialized
  obtain ⟨_, _, initialized⟩ := PoolAeneas.Proofs.bind_eq_ok initialized
  obtain ⟨_, _, initialized⟩ := PoolAeneas.Proofs.bind_eq_ok initialized
  obtain ⟨_, _, initialized⟩ := PoolAeneas.Proofs.bind_eq_ok initialized
  obtain ⟨_, _, initialized⟩ := PoolAeneas.Proofs.bind_eq_ok initialized
  have clone (key : Key) : types.pool.HubAssetKey.Insts.CoreCloneClone.clone key = .ok key := by
    cases key
    simp [types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
      aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, lift]
  rw [clone, bind_ok] at initialized
  rw [← Result.ok_injective initialized]

private theorem market_leg_certifies_entry_encodings
    {ctx : Context} {entry : Entry}
    (admission : CanonicalPoolAdmission ctx)
    (domain : MarketAssetIsContract ctx entry.action.hub_asset)
    (cached : CacheEnvelopesCertified ctx before.1.cache)
    (ran : (runLeg ctx entry).run before = (.ok leg, after)) :
    MarketEntryEncodings ctx entry.action.hub_asset ∧ CacheEnvelopesCertified ctx after.1.cache := by
  obtain ⟨_, _, loaded, accounting, published, written⟩ := leg_uses_reached_market_and_commit ran
  obtain ⟨encoded, reachedCache⟩ := market_load_certifies_entry_encodings admission domain cached loaded
  obtain ⟨_, row, _, updated, _, _⟩ := accepted_write_updates_store_and_cache written
  have committed := executed_supply_leg_keeps_market accounting
  rw [updated, committed, publish_supply_accrual_projects published, stage_supply_accrual_cache]
  exact ⟨encoded, cached_envelopes_after_update (row := row) reachedCache (encoded.2 _ (by simp))⟩

/-- Every funded leg certifies the original entries it used and carries the
certificates forward across earlier accounting writes. -/
theorem accepted_batch_certifies_entry_encodings
    {entries : List Entry}
    (admission : CanonicalPoolAdmission ctx)
    (executed : BatchExecution ctx seen before values legs after)
    (input : entries.map (PoolSupplyHost.entryVal ctx.address) = values)
    (codec : ∀ entry ∈ entries, ctx.addressId (ctx.address entry.action.hub_asset.asset) =
      some entry.action.hub_asset.asset)
    (domains : ∀ entry ∈ entries, MarketAssetIsContract ctx entry.action.hub_asset)
    (cached : CacheEnvelopesCertified ctx before.1.cache) :
    ∀ entry ∈ entries, MarketEntryEncodings ctx entry.action.hub_asset := by
  induction executed generalizing entries with
  | nil =>
    cases entries with
    | nil => simp
    | cons first later => simp at input
  | cons decoded ran _ _ ih =>
    cases entries with
    | nil => simp at input
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at input
      have domain := domains first (List.mem_cons_self ..)
      rw [← input.1, PoolSupplyHost.decode_canonical_entry ctx.address ctx.addressId first
        (codec first (List.mem_cons_self ..))] at decoded
      cases decoded
      obtain ⟨head, next⟩ := market_leg_certifies_entry_encodings admission domain cached ran
      intro entry present
      rcases List.mem_cons.mp present with rfl | laterEntry
      · exact head
      · exact ih input.2 (fun entry member => codec entry (List.mem_cons_of_mem _ member))
          (fun entry member => domains entry (List.mem_cons_of_mem _ member)) next entry laterEntry

/-- Raw admission and successful lazy envelope checks suffice. In particular,
this statement has no premise that the submitted bytes are the serialization
of a value in a separately supplied typed ledger. -/
theorem market_native_rows_from_decoded_admission {ctx : Context} {store key}
    {base : GuestLedger.StorageContext}
    (layout : NativeAdmissionLayout ctx.admission
      (ctx.storageEffects.withContractComparison ctx.costs ctx.depth ctx.compareRemaining).compare)
    (footprint : ctx.ledger.storage = withAdmittedPoolFootprint base ctx.admission ctx.contract)
    (declaredKeys : ∀ slot ∈ [PoolSupplyHost.paramsKey ctx.address key, PoolSupplyHost.marketKey ctx.address key],
      Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot) .Persistent ∈
        ctx.admission.footprint.map Prod.fst)
    (selected : MarketEntryEncodings ctx key) :
    MarketNativeRows ctx (withAdmittedPoolStore ctx store) key := by
  apply market_native_rows_of_slots layout footprint
  · intro depth room
    exact selected.address_reads (by omega)
  · intro slot member
    have envelopes := selected.2 slot member
    obtain ⟨footRow, ftMember, sameKey⟩ := Array.mem_map.mp (declaredKeys slot member)
    have exactRow : footRow = (_, footRow.2) := Prod.ext sameKey rfl
    obtain ⟨access, granted⟩ := pool_access_from_declared_row (exactRow ▸ ftMember)
    exact ⟨⟨access, granted⟩, envelopes, by simp [withAdmittedPoolStore, useAdmittedPoolSlot, Storage.Context.slot, granted]⟩

/-- Project the two selected keys from the shared native admission maps.
The same projection supplies access, entry identity, value and lookup rank. -/
theorem market_native_rows_from_admitted_maps {ctx : Context} {store key}
    {base : GuestLedger.StorageContext}
    (layout : NativeAdmissionLayout ctx.admission
      (ctx.storageEffects.withContractComparison ctx.costs ctx.depth ctx.compareRemaining).compare)
    (footprint : ctx.ledger.storage = withAdmittedPoolFootprint base ctx.admission ctx.contract)
    (declaredKeys : ∀ key ∈ declared, key ∈ ctx.admission.footprint.map Prod.fst)
    (origins : ∀ row ∈ ctx.admission.ledger, ∃ submitted : StorageAdmission.LedgerInput,
      (row.1, submitted) ∈ declared.zip inputs ∧ StorageAdmission.admitEntry row.1 ledgerNum submitted = .ok row.2)
    (selected : MarketInputFootprint ctx store declared inputs key) :
    MarketNativeRows ctx store key := by
  apply market_native_rows_of_slots layout footprint selected.1
  intro slot member
  let nativeKey := Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode slot) .Persistent
  obtain ⟨declared, readable, encoded⟩ := selected.2 slot member
  have entryKeyReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) slot :=
    pool_market_slot_reads (depth := ScValDecode.xdrDepthLimit - 4) (by decide)
      (selected.1 _ (by decide)) member
  have sourced : ∀ payload, (nativeKey, payload) ∈ ctx.admission.ledger →
      AdmittedPoolEntryEncoding ctx.contract slot payload ∧
      admittedPoolStorageEntry ctx.admission ctx.contract slot = store (ctx.ledger.storage.slot .persistent slot) := by
    intro payload row
    obtain ⟨submitted, paired, accepted⟩ := origins _ row
    obtain ⟨seq, ext, rent, serialized⟩ := encoded submitted paired
    change StorageAdmission.admitEntry nativeKey ledgerNum submitted = .ok payload at accepted
    rw [serialized] at accepted
    exact submitted_pool_row_matches_typed layout.distinct seq ext rent entryKeyReads readable row accepted
  obtain ⟨footRow, ftMember, sameKey⟩ := Array.mem_map.mp (declaredKeys _ declared)
  have exactRow : footRow = (nativeKey, footRow.2) := Prod.ext sameKey rfl
  obtain ⟨access, granted⟩ := pool_access_from_declared_row (exactRow ▸ ftMember)
  obtain ⟨payload, row⟩ := layout.covers footRow ftMember
  change footRow.1 = nativeKey at sameKey
  rw [sameKey] at row
  exact ⟨⟨access, granted⟩,
    fun input row => pool_envelope_from_entry_encoding entryKeyReads (sourced input row).1,
    (sourced payload row).2.symm⟩

/-- Distinct input markets preserve the initial read domains and accounting
invariants until their respective legs are reached. The modeled cache
is derived from one coherent initial cache throughout the batch. -/
theorem batch_ready_from_admitted_initial_ledger
    {entries : List Entry}
    (distinct : (entries.map (fun entry : Entry => entry.action.hub_asset)).Nodup)
    (codec : ∀ entry ∈ entries,
      ctx.addressId (ctx.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset)
    (initial : ∀ entry ∈ entries, MarketLedgerAdmitted ctx before.1.effects.accounting.store entry.action.hub_asset)
    (coherent : PoolCacheValuesAgree ctx.ledger.storage before.1.effects.accounting.store before.1.cache) :
    BatchMarketsReady ctx seen before (entries.map (PoolSupplyHost.entryVal ctx.address)) := by
  intro reached entry leg reachedBy
  generalize input : entries.map (PoolSupplyHost.entryVal ctx.address) = values at reachedBy
  induction reachedBy generalizing entries with
  | first decoded ran =>
    cases entries with
    | nil => simp at input
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at input
      have canonical := PoolSupplyHost.decode_canonical_entry ctx.address ctx.addressId first (codec first (List.mem_cons_self ..))
      have matched := decoded
      rw [← input.1, canonical] at matched
      cases matched
      obtain ⟨healthy, params, state⟩ := initial _ (List.mem_cons_self ..)
      obtain ⟨p, s, _⟩ := accepted_leg_reads_agree_and_preserve_cache params state coherent ran
      exact observed_market_ready_of_stored_invariant (healthy (PoolSupplyHost.ledger_env_params_reads_pool_data p)) p s
  | later decoded ran _ _ ih =>
    cases entries with
    | nil => simp at input
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at input
      have headCodec := codec first (List.mem_cons_self ..)
      have canonical := PoolSupplyHost.decode_canonical_entry ctx.address ctx.addressId first headCodec
      have matched := decoded
      rw [← input.1, canonical] at matched
      cases matched
      obtain ⟨healthy, params, state⟩ := initial _ (List.mem_cons_self ..)
      obtain ⟨p, s, nextCache⟩ := accepted_leg_reads_agree_and_preserve_cache params state coherent ran
      have ready := observed_market_ready_of_stored_invariant
        (healthy (PoolSupplyHost.ledger_env_params_reads_pool_data p)) p s
      obtain ⟨freshKey, otherKeys⟩ := List.nodup_cons.mp distinct
      have tailCodec : ∀ entry ∈ later,
          ctx.addressId (ctx.address entry.action.hub_asset.asset) = some entry.action.hub_asset.asset :=
        fun entry member => codec entry (List.mem_cons_of_mem _ member)
      apply ih otherKeys tailCodec _ nextCache input.2
      intro next member
      obtain ⟨old, oldParams, oldState⟩ := initial next (List.mem_cons_of_mem _ member)
      obtain ⟨newParams, newState⟩ := untouched_market_values ran ready (tailCodec next member) headCodec
        (fun same => freshKey (List.mem_map.mpr ⟨next, member, same⟩))
      refine ⟨?_,
        ⟨oldParams.1, fun value present => oldParams.2 value (newParams.symm.trans present)⟩,
        ⟨oldState.1, fun value present => oldState.2 value (newState.symm.trans present)⟩⟩
      rintro ⟨raw, read⟩
      apply market_invariant_of_matching_values newParams newState
      apply old
      refine ⟨raw, ?_⟩
      unfold PoolSupplyHost.readPoolData at read ⊢
      rwa [Storage.get_contract_data_spec, newParams, ← Storage.get_contract_data_spec] at read

/-- The accepted duplicate check establishes distinct snapshot keys, with
no assumptions about the market values used for the accounting. -/
theorem batch_execution_has_distinct_markets
    (execution : BatchExecution ctx seen before values legs after) :
    (legs.map (fun leg => leg.result.2.hub_asset)).Nodup ∧
      ∀ leg ∈ legs, leg.result.2.hub_asset ∉ seen := by
  induction execution with
  | nil => simp
  | cons _ _ fresh _ ih =>
    obtain ⟨distinct, disjoint⟩ := ih
    have headFresh := PoolSupplyHost.checked_supply_market_not_seen fresh
    refine ⟨List.nodup_cons.mpr ⟨?_, distinct⟩, ?_⟩
    · intro member
      obtain ⟨later, included, same⟩ := List.mem_map.mp member
      exact disjoint later included (by simp [same])
    · intro leg member
      rcases List.mem_cons.mp member with rfl | later
      · exact headFresh
      · exact fun present => disjoint leg later (List.mem_append_left _ present)

/-- Pair the actual batch results with their original funded entries. The
same execution supplies the reached store for each extracted mint proof. -/
theorem batch_execution_accounts_for_entries
    (execution : BatchExecution ctx seen before values legs after)
    (inputs : entries.map (PoolSupplyHost.entryVal ctx.address) = values)
    (codec : ∀ entry ∈ entries, ctx.addressId (ctx.address entry.action.hub_asset.asset) =
      some entry.action.hub_asset.asset)
    (ready : BatchMarketsReady ctx seen before values) :
    legs.map (fun leg => leg.result.2.hub_asset) = entries.map (fun entry => entry.action.hub_asset) ∧
      List.Forall₂ (fun entry leg => ∃ minted, PoolSupplyHost.SupplyMint entry leg minted)
        entries (legs.map Leg.result) := by
  induction execution generalizing entries with
  | nil =>
    cases entries with
    | nil => exact ⟨rfl, .nil⟩
    | cons first later => simp at inputs
  | cons decoded ran fresh _ ih =>
    cases entries with
    | nil => simp at inputs
    | cons first later =>
      simp only [List.map_cons, List.cons.injEq] at inputs
      have canonical := PoolSupplyHost.decode_canonical_entry ctx.address ctx.addressId first
        (codec first (by simp))
      have matched := decoded
      rw [← inputs.1, canonical] at matched
      cases matched
      obtain ⟨_, minted, accounting, market⟩ :=
        accepted_leg_accounting ran (ready _ _ _ (.first decoded ran))
      obtain ⟨markets, tail⟩ := ih inputs.2
        (fun entry member => codec entry (List.mem_cons_of_mem _ member))
        (fun start entry leg later => ready start entry leg (.later decoded ran fresh later))
      exact ⟨by simp only [List.map_cons, market, markets], .cons ⟨minted, _, _, _, accounting⟩ tail⟩

private theorem run_legs_record_execution
    (ran : (runLegs ctx seen values).run before = (.ok legs, after)) :
    BatchExecution ctx seen before values legs after := by
  induction values generalizing before legs after seen with
  | nil =>
    simp only [runLegs, run_pure] at ran
    cases ran
    exact .nil
  | cons value more ih =>
    cases decoded : PoolSupplyHost.decodeEntry ctx.addressId value with
    | none =>
      simp only [runLegs, decoded, run_throw] at ran
      cases ran
    | some entry =>
      simp only [runLegs, decoded, run_bind] at ran
      rcases executed : (runLeg ctx entry).run before with ⟨step, middle⟩
      cases step with
      | error error =>
        rw [executed] at ran
        cases ran
      | ok leg =>
        simp only [executed, run_accounting] at ran
        let search := aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
          types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen leg.result.2.hub_asset
        have searchDef : search = aeneas_pool_shim.Vec.contains
          types.pool.HubAssetKey.Insts.CoreCloneClone
          types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey seen leg.result.2.hub_asset := rfl
        rw [← searchDef] at ran
        cases checked : search.match with
        | div =>
          rw [checked] at ran
          cases ran
        | vis failure continuation =>
          cases failure
          rw [checked] at ran
          cases ran
        | ok duplicate =>
          cases duplicate
          · simp only [checked, Bool.false_eq_true, ↓reduceIte, run_bind] at ran
            rcases later : (runLegs ctx (seen ++ [leg.result.2.hub_asset]) more).run middle
              with ⟨outcome, reached⟩
            cases outcome with
            | error error =>
              rw [later] at ran
              cases ran
            | ok tail =>
              simp only [later, run_pure] at ran
              cases ran
              exact .cons decoded executed (Result.match.isOk.mp checked) (ih later)
          · simp only [checked, ↓reduceIte, run_bind, run_throw] at ran
            cases ran

theorem accepted_batch_records_execution_and_publication
    (ran : (runBatch ctx values).run before = (.ok legs, after)) :
    ∃ written, BatchExecution ctx [] before values legs written ∧
      (publishBatchEvent ctx legs).run written = (.ok (), after) := by
  simp only [runBatch, run_bind] at ran
  rcases execution : (runLegs ctx [] values).run before with ⟨result, written⟩
  cases result with
  | error error =>
    rw [execution] at ran
    cases ran
  | ok reached =>
    simp only [execution] at ran
    rcases published : (publishBatchEvent ctx reached).run written
      with ⟨outcome, final⟩
    cases outcome with
    | error error =>
      rw [published] at ran
      cases ran
    | ok accepted =>
      cases accepted
      simp only [published, run_pure] at ran
      cases ran
      exact ⟨written, run_legs_record_execution execution, published⟩

theorem accepted_batch_event
    (ran : (runBatch ctx values).run before = (.ok legs, after)) :
    ∃ written,
      BatchExecution ctx [] before values legs written ∧
      after.1.effects.accounting.store = written.1.effects.accounting.store ∧
      after.1.effects.accounting.events =
        (if legs.isEmpty then written.1.effects.accounting.events else
          GuestEvents.record written.1.effects.accounting.events ctx.ledger.contractId
            PoolSupplyHost.batchTopics
            (.vector (legs.map fun leg => PoolSupplyHost.snapshotVal ctx.address leg.result.2))) ∧
      (if legs.isEmpty then after.2 = written.2 else
        PoolSupplyHost.runSupplyHostTrace ctx.ledger ctx.address ctx.costs written.1.effects written.2
          NativeSupplyBudget.contractEventAppendCharges = (.ok written.1.effects, after.2)) := by
  obtain ⟨written, execution, published⟩ := accepted_batch_records_execution_and_publication ran
  by_cases empty : legs.isEmpty = true
  · simp only [publishBatchEvent, ExceptT.run, ExceptT.mk, empty, ↓reduceIte] at published
    cases published
    exact ⟨after, execution, rfl, by simp [empty], by simp [empty]⟩
  · have nonempty : legs.isEmpty = false := by cases same : legs.isEmpty <;> simp_all
    rcases charged : PoolSupplyHost.runSupplyHostTrace ctx.ledger ctx.address ctx.costs written.1.effects
        written.2 NativeSupplyBudget.contractEventAppendCharges with ⟨outcome, metered⟩
    cases outcome with
    | error error =>
      simp [publishBatchEvent, ExceptT.run, ExceptT.mk, nonempty,
        NativeSupplyBudget.runContractEventAppend, charged, Except.mapError] at published
      cases published
    | ok effects =>
      have unchanged := NativeSupplyBudget.contract_event_append_charges_preserve_effects charged
      subst effects
      let events := GuestEvents.record written.1.effects.accounting.events ctx.ledger.contractId
        PoolSupplyHost.batchTopics (.vector (legs.map fun leg => PoolSupplyHost.snapshotVal ctx.address leg.result.2))
      let appended : CachedPoolEffects := {written.1 with effects := {written.1.effects with
        accounting := {written.1.effects.accounting with events}}}
      have final : (appended, metered) = after := by
        simp [publishBatchEvent, ExceptT.run, ExceptT.mk, nonempty,
          NativeSupplyBudget.runContractEventAppend, charged, Except.mapError] at published
        exact congrArg Prod.snd published
      rw [← final]
      exact ⟨written, execution, rfl, by simp [appended, events, nonempty], by simpa [nonempty] using charged⟩

private theorem batch_execution_runs_legs
    (executed : BatchExecution ctx seen before values legs after) :
    (runLegs ctx seen values).run before = (.ok legs, after) := by
  induction executed with
  | nil => simp only [runLegs, run_pure]
  | cons decoded ran fresh _ ih =>
    simp only [runLegs, decoded, run_bind, ran, run_accounting, Result.match.isOk.mpr fresh,
      Bool.false_eq_true, ↓reduceIte, ih, run_pure]

def runBatchTransaction (ctx : Context) (values : List RuntimeVal)
    (before : CachedPoolEffects) (meter : Budget.Meter) :
    Except SupplyError (List Mutation) × PoolSupplyHost.MeteredEffects × Budget.Meter :=
  match (runBatch ctx values).run (before, meter) with
  | (.error error, _, charged) => (.error error, before.effects, charged)
  | (.ok legs, after, charged) => (.ok (legs.map fun leg => leg.result.1), after.effects, charged)

theorem batch_failure_rolls_back
    (failed : (runBatch ctx values).run (before, meter) = (.error error, reached, charged)) :
    runBatchTransaction ctx values before meter = (.error error, before.effects, charged) := by
  simp [runBatchTransaction, failed]

/-- A failed Host append charge comes after all Pool writes and before
publication. The batch discards the writes, TTLs and pending events. -/
theorem batch_event_append_charge_failure_rolls_back
    {failure : Budget.MeterError}
    (executed : BatchExecution ctx [] (before, meter) values legs written)
    (nonempty : legs.isEmpty = false)
    (denied : NativeSupplyBudget.ContractEventAppendChargeFailure ctx.ledger ctx.address ctx.costs
      written.1.effects written.2 failure charged) :
    (runBatch ctx values).run (before, meter) =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), written.1, charged) ∧
    runBatchTransaction ctx values before meter =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), before.effects, charged) := by
  have reached := NativeSupplyBudget.contract_event_append_charge_failure_iff.mpr ⟨failure, rfl, denied⟩
  have rejected := NativeSupplyBudget.contract_event_append_failure_rolls_back
    (topics := PoolSupplyHost.batchTopics)
    (payload := .vector (legs.map fun leg => PoolSupplyHost.snapshotVal ctx.address leg.result.2)) reached
  have appendFailed : (publishBatchEvent ctx legs).run written =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), written.1, charged) := by
    rcases written with ⟨⟨effects, cache⟩, meter⟩
    simp [publishBatchEvent, ExceptT.run, ExceptT.mk, nonempty, rejected, Except.mapError]
  have stopped : (runBatch ctx values).run (before, meter) =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), written.1, charged) := by
    simp only [runBatch, run_bind, batch_execution_runs_legs executed, appendFailed]
  exact ⟨stopped, batch_failure_rolls_back stopped⟩

private theorem run_legs_failure_after_prefix
    (executed : BatchExecution ctx seen before earlier legs middle)
    (failed : (runLegs ctx (seen ++ legs.map (fun leg => leg.result.2.hub_asset)) later).run middle =
      (.error error, after)) :
    (runLegs ctx seen (earlier ++ later)).run before = (.error error, after) := by
  induction executed with
  | nil => simpa using failed
  | cons decoded ran fresh _ ih =>
    have tailFailed := ih (by simpa only [List.map_cons, List.append_assoc, List.singleton_append] using failed)
    have checked := Result.match.isOk.mpr fresh
    simp only [List.cons_append, runLegs, decoded, run_bind, ran, run_accounting, checked,
      Bool.false_eq_true, ↓reduceIte, tailFailed]

theorem batch_leg_failure_stops_publication
    (earlierRan : BatchExecution ctx [] before earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
    (failed : (runLeg ctx entry).run middle = (.error error, after)) :
    (runBatch ctx (earlier ++ value :: later)).run before = (.error error, after) := by
  have suffix : (runLegs ctx ([] ++ legs.map fun leg => leg.result.2.hub_asset) (value :: later)).run middle =
      (.error error, after) := by
    simp only [runLegs, decoded, run_bind, failed]
  have stopped := run_legs_failure_after_prefix earlierRan suffix
  simp only [runBatch, run_bind, stopped]

theorem batch_market_load_failure_stops_publication
    (earlierRan : BatchExecution ctx [] before earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (failed : (loadMarket ctx entry.action.hub_asset).run middle = (.error error, after)) :
    (runBatch ctx (earlier ++ value :: later)).run before = (.error error, after) :=
  batch_leg_failure_stops_publication earlierRan decoded (rejected_market_load_stops_leg nonnegative failed)

/-- A rejected SDK publication charge stops before backing, the market write and the
batch snapshot. Restore the batch's original effects with the reached meter. -/
theorem batch_supply_accrual_append_failure
    (earlierRan : BatchExecution ctx [] (before, meter) earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (loaded : (loadMarket ctx entry.action.hub_asset).run middle = (.ok market, renewed))
    (clock : PoolSupplyHost.poolClock (observedEnv (ledgerEnv ctx middle.1.effects.accounting.store)
      entry.action.hub_asset market) = .ok now)
    (denied : SupplyAccrualChargeRejection ctx
      (observedEnv (ledgerEnv ctx middle.1.effects.accounting.store) entry.action.hub_asset market)
      entry.action.hub_asset renewed error after) :
    (runBatch ctx (earlier ++ value :: later)).run (before, meter) = (.error error, after) ∧
    runBatchTransaction ctx (earlier ++ value :: later) before meter =
      (.error error, before.effects, after.2) := by
  have accepted : ¬ (entry.action.amount.val < 0 ∨ entry.action.position.scaled_amount.val < 0) := by omega
  have rejected := publish_supply_accrual_charge_rejection denied
  have stopped : (runLeg ctx entry).run middle = (.error error, after) := by
    simp only [runLeg, ite_eq_right accepted, run_bind, run_get, loaded, clock, rejected]
  have batch := batch_leg_failure_stops_publication (later := later) earlierRan decoded stopped
  exact ⟨batch, batch_failure_rolls_back batch⟩

/-- A write rejection after a successful batch prefix restores every Pool
slot, TTL and event to the batch savepoint and retains the actual meter. -/
theorem batch_supply_write_failure_rolls_back
    (earlierRan : BatchExecution ctx [] (before, meter) earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (loaded : (loadMarket ctx entry.action.hub_asset).run middle = (.ok market, renewed))
    (clock : PoolSupplyHost.poolClock (observedEnv (ledgerEnv ctx middle.1.effects.accounting.store)
      entry.action.hub_asset market) = .ok now)
    (published : (publishSupplyAccrual ctx
      (observedEnv (ledgerEnv ctx middle.1.effects.accounting.store) entry.action.hub_asset market)
      entry.action.hub_asset).run renewed = (.ok (), staged))
    (prepared : ops.supply.prepare (observedEnv (ledgerEnv ctx middle.1.effects.accounting.store)
      entry.action.hub_asset market) entry = .ok (cache, position))
    (denied : (supplyWriteReceipt ctx cache staged).result = .error error) :
    runBatchTransaction ctx (earlier ++ value :: later) before meter =
      (.error (.boundary (nativePresenceTrap error)), before.effects, (supplyWriteReceipt ctx cache staged).meter) :=
  batch_failure_rolls_back (batch_leg_failure_stops_publication earlierRan decoded
    (supply_write_failure_stops_leg nonnegative loaded clock published prepared denied))

/-- After any successful batch prefix, a reached accounting rejection
stops before the market write and batch snapshot. The batch savepoint is
restored and the meter reached by the rejected leg is retained. -/
theorem batch_supply_accounting_rejection_rolls_back
    (earlierRan : BatchExecution ctx [] (before, meter) earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (loaded : (loadMarket ctx entry.action.hub_asset).run middle = (.ok market, renewed))
    (clock : PoolSupplyHost.poolClock (observedEnv (ledgerEnv ctx middle.1.effects.accounting.store)
      entry.action.hub_asset market) = .ok now)
    (published : (publishSupplyAccrual ctx
      (observedEnv (ledgerEnv ctx middle.1.effects.accounting.store) entry.action.hub_asset market)
      entry.action.hub_asset).run renewed = (.ok (), staged))
    (rejected : SupplyAccountingRejection
      (observedEnv (ledgerEnv ctx middle.1.effects.accounting.store) entry.action.hub_asset market) entry error) :
    (runBatch ctx (earlier ++ value :: later)).run (before, meter) = (.error error, staged) ∧
    runBatchTransaction ctx (earlier ++ value :: later) before meter =
      (.error error, before.effects, staged.2) := by
  have ran := batch_leg_failure_stops_publication (later := later) earlierRan decoded
    (supply_accounting_rejection_stops_leg nonnegative loaded clock published rejected)
  exact ⟨ran, batch_failure_rolls_back ran⟩

theorem batch_deser_failure_stops_publication
    {failure : Budget.MeterError}
    (earlierRan : BatchExecution ctx [] before earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (failed : MarketDeserFailure ctx entry.action.hub_asset middle failure after) :
    (runBatch ctx (earlier ++ value :: later)).run before =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), after) :=
  batch_market_load_failure_stops_publication earlierRan decoded nonnegative
    (load_market_deser_failure failed)

/-- A renewal rejection in any reached leg discards the successful batch
prefix and prevents later legs or batch event publication. -/
theorem batch_market_renewal_failure_rolls_back
    (earlierRan : BatchExecution ctx [] (before, meter) earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (failed : MarketRenewalFailure ctx entry.action.hub_asset middle error after) :
    runBatchTransaction ctx (earlier ++ value :: later) before meter =
      (.error (.boundary (nativePresenceTrap error)), before.effects, after.2) := by
  rcases after with ⟨_, _⟩
  exact batch_failure_rolls_back
    (batch_market_load_failure_stops_publication earlierRan decoded nonnegative
      (load_market_renewal_failure failed))

/-- A cold decode failure in any Pool leg rolls back the full batch,
including all earlier writes and TTL changes. The failed charge's meter
is retained. -/
theorem batch_deser_failure_rolls_back
    {failure : Budget.MeterError}
    (earlierRan : BatchExecution ctx [] (before, meter) earlier legs middle)
    (decoded : PoolSupplyHost.decodeEntry ctx.addressId value = some entry)
    (nonnegative : 0 ≤ entry.action.amount.val ∧ 0 ≤ entry.action.position.scaled_amount.val)
    (failed : MarketDeserFailure ctx entry.action.hub_asset middle failure after) :
    runBatchTransaction ctx (earlier ++ value :: later) before meter =
      (.error (.boundary (PoolSupplyHost.budgetError failure)), before.effects, after.2) := by
  rcases after with ⟨_, _⟩
  exact batch_failure_rolls_back (batch_deser_failure_stops_publication earlierRan decoded nonnegative failed)

end LendingVerification.NativePoolSupplyAccounting
