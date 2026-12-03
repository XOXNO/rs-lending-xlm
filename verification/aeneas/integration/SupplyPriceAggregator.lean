import OracleAeneas.Proofs.Fp
import PoolSupplyHost

namespace LendingVerification.SupplyPriceAggregator

open Aeneas.Std SorobanLean.Host
open SorobanLean.Wasm (Trap)
open PoolSupplyHost (PoolRowsPreserved LinkedCallPreservesPoolRows exceptSucceeded exceptUnmap except_foldlM_preserves)

abbrev LinkedCall := GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State)

inductive ReflectorReadMode where
  | spot
  | twap (records : U32)

structure ReflectorFeed where
  provider : BitVec 256
  asset : RuntimeVal
  mode : ReflectorReadMode
  decimals : U32
  maxAge : U64

structure ReflectorConfig where
  primary : ReflectorFeed
  anchor : Option (ReflectorFeed × U32)
  assetDecimals : U32
  oracleMaxAge : U64
  minimum : I128
  maximum : I128

private def field (value : RuntimeVal) (label : String) : Option RuntimeVal := do
  let .map fields := value | none
  (fields.find? fun entry => entry.1 == .symbol label.toUTF8).map Prod.snd

private def tag (value : RuntimeVal) (label : String) : Option RuntimeVal := do
  let .vector [.symbol marker, inner] := value | none
  if marker == label.toUTF8 then some inner else none

private def decodeReflectorFeed (source : RuntimeVal) : Option ReflectorFeed := do
  let feed ← tag source "Feed"
  let provider ← field feed "provider"
  let reflector ← tag provider "Reflector"
  let .contractAddress target ← field reflector "contract" | none
  let asset ← field reflector "asset"
  let reflectorAsset ← match asset with
    | .vector [.symbol marker, inner] =>
      if marker == "Stellar".toUTF8 then some (.vector [.symbol marker, inner])
      else if marker == "Symbol".toUTF8 then some (.vector [.symbol "Other".toUTF8, inner])
      else none
    | _ => none
  let rawMode ← field reflector "read_mode"
  let mode ← match rawMode with
    | .vector [.symbol marker] => if marker == "Spot".toUTF8 then some .spot else none
    | _ => do
      let .u32 records ← tag rawMode "Twap" | none
      some (.twap ⟨records⟩)
  let .u32 decimals ← field feed "decimals" | none
  let .u64 maxAge ← field feed "max_stale_seconds" | none
  return ⟨target, reflectorAsset, mode, ⟨decimals⟩, ⟨maxAge⟩⟩

/-- Recognize canonical direct Reflector feeds and Reflector pairs. -/
def decodeReflector (value : RuntimeVal) : Option ReflectorConfig := do
  let .vector sources ← field value "sources" | none
  let feeds : ReflectorFeed × Option (ReflectorFeed × U32) ← match sources with
    | [first] => (decodeReflectorFeed first).map fun feed => (feed, none)
    | [first, second] => do
      let tolerance ← field value "tolerance"
      let .u32 upper ← field tolerance "upper_ratio_bps" | none
      let primary ← decodeReflectorFeed first
      let anchor ← decodeReflectorFeed second
      pure (primary, some (anchor, ⟨upper⟩))
    | _ => none
  let .u32 assetDecimals ← field value "asset_decimals" | none
  let .u64 oracleMaxAge ← field value "max_price_stale_seconds" | none
  let .int128 .signed minimum ← field value "min_sanity_price_wad" | none
  let .int128 .signed maximum ← field value "max_sanity_price_wad" | none
  return ⟨feeds.1, feeds.2, ⟨assetDecimals⟩, ⟨oracleMaxAge⟩, ⟨minimum⟩, ⟨maximum⟩⟩

private def oracleKey (key : RuntimeVal) : RuntimeVal :=
  .vector [.symbol "Oracle".toUTF8, key]

private def readConfig (ctx : GuestLedger.Context) (state : GuestLedger.State) (key : RuntimeVal) :
    Except Trap (Option RuntimeVal × GuestLedger.State) := do
  let store := GuestLedger.commitStorageFrame state.store
  match Storage.getContractData ctx.storage store .persistent (oracleKey key) with
  | .error .missingValue => return (none, state)
  | .error error => throw (GuestStorage.errorTrap error)
  | .ok value =>
    let next ← (Storage.extendContractDataTtl ctx.storage store ctx.time
      .persistent (oracleKey key) 518400 3110400).mapError GuestStorage.errorTrap
    return (some value, { state with store := GuestLedger.startStorageFrame next })

private def renewInstance (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    Except Trap GuestLedger.State := do
  let refs := GuestExecutableStorage.effectiveReferences state.store state.contractTtl
  let ttl ← (ContractTtl.extendBoth ctx.ttlContext refs ctx.time ctx.contractId
    518400 3110400).mapError GuestContractTtl.errorTrap
  return { state with
    contractTtl := ttl
    store := GuestExecutableStorage.projectStorage ttl state.store }

private def sample (value : RuntimeVal) : Option (I128 × U64) := do
  let .int128 .signed price ← field value "price" | none
  let .u64 time ← field value "timestamp" | none
  return (⟨price⟩, ⟨time⟩)

private def extracted (result : Aeneas.Std.Result α) : Option α :=
  match result.match with
  | .ok value => some value
  | _ => none

/-- The used prefix is validated newest first. The last timestamp is the
one attached to the TWAP and used for both freshness checks. -/
private def oldestTimestamp (now : U64) (resolution : U32) :
    List (I128 × U64) → Option U64 → Option U64
  | [], previous => previous
  | (_, time) :: rest, previous => do
    if ← extracted (oracle_aeneas.oracle.observation.is_future_at now time) then none else
    if let some newer := previous then
      if !(← extracted (oracle_aeneas.oracle.twap.twap_spacing_valid newer time resolution)) then none
      else oldestTimestamp now resolution rest (some time)
    else oldestTimestamp now resolution rest (some time)

structure Observation where
  price : I128
  oldest : U64
  newest : U64

def twapObservation (now : U64) (decimals : U32) (records resolution : U32)
    (samples : List (I128 × U64)) : Option Observation := do
  let used := samples.take records.val
  let (_, newest) :: _ := used | none
  let oldest ← oldestTimestamp now resolution used none
  let required ← extracted (oracle_aeneas.oracle.twap.twap_required_span records resolution)
  if newest.val - oldest.val < required.val then none else
  let sum ← used.foldlM (fun acc (price, _) =>
    (extracted (oracle_aeneas.oracle.twap.try_add_twap_price acc price)).join) 0#i128
  let len : U32 := ⟨BitVec.ofNat 32 used.length⟩
  let mean ← (extracted (oracle_aeneas.oracle.twap.finish_twap_mean sum len)).join
  let normalized ← (extracted (oracle_aeneas.oracle.observation.try_normalize_positive_price
    mean decimals)).join
  return ⟨normalized, oldest, newest⟩

private def observationStale (now : U64) (config : ReflectorConfig) (feed : ReflectorFeed)
    (observation : Observation) : Except Trap Bool := do
  let some feedStale := extracted (oracle_aeneas.oracle.observation.is_stale now observation.oldest feed.maxAge)
    | throw (.hostError 0 34)
  let some oracleStale := extracted (oracle_aeneas.oracle.observation.is_stale now observation.oldest config.oracleMaxAge)
    | throw (.hostError 0 34)
  return (feedStale || oracleStale)

private def finishPrice (config : ReflectorConfig) (price : I128) (timestamp : U64)
    (stale deviation : Bool) : Except Trap RuntimeVal :=
  if stale then .error (.hostError 0 206)
  else if deviation then .error (.hostError 0 205)
  else if price.val ≤ 0 then .error (.hostError 0 217)
  else if price.val < config.minimum.val ∨ config.maximum.val < price.val then .error (.hostError 0 223)
  else .ok (.map [(.symbol "asset_decimals".toUTF8, .u32 config.assetDecimals.bv),
    (.symbol "price_wad".toUTF8, .int128 .signed price.bv),
    (.symbol "timestamp".toUTF8, .u64 timestamp.bv)])

def checkSinglePrice (now : U64) (config : ReflectorConfig) (observation : Option Observation) :
    Except Trap RuntimeVal := do
  let some quote := observation | throw (.hostError 0 210)
  let stale ← observationStale now config config.primary quote
  finishPrice config quote.price quote.oldest stale false

private def rejectPartial (now : U64) (config : ReflectorConfig) (feed : ReflectorFeed)
    (quote : Observation) : Except Trap RuntimeVal := do
  let stale ← observationStale now config feed quote
  finishPrice config 0#i128 quote.oldest stale true

def checkBlendedPrice (now : U64) (config : ReflectorConfig) (anchor : ReflectorFeed)
    (upper : U32) (primary second : Option Observation) : Except Trap RuntimeVal := do
  match primary, second with
  | none, none => .error (.hostError 0 210)
  | some quote, none => rejectPartial now config config.primary quote
  | none, some quote => rejectPartial now config anchor quote
  | some left, some right =>
    let leftStale ← observationStale now config config.primary left
    let rightStale ← observationStale now config anchor right
    let spread := max left.newest.val right.newest.val - min left.newest.val right.newest.val
    let some acceptable := extracted (oracle_aeneas.oracle.tolerance.within_tolerance_band
      () right.price left.price upper) | throw (.hostError 0 34)
    let some midpoint := extracted (oracle_aeneas.oracle.tolerance.midpoint_price_or_zero right.price left.price)
      | throw (.hostError 0 34)
    finishPrice config midpoint (min left.oldest right.oldest)
      (leftStale || rightStale || decide (3600 < spread)) (!acceptable)

theorem extracted_staleness_exact (now oldest limit : U64) :
    oracle_aeneas.oracle.observation.is_stale now oldest limit =
      .ok (decide (limit.val < now.val - oldest.val)) := by
  unfold oracle_aeneas.oracle.observation.is_stale
  by_cases later : oldest.val < now.val
  · have newer : now > oldest := by simpa [UScalar.lt_equiv] using later
    obtain ⟨age, calculated, exactAge, _⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
      (UScalar.sub_spec (x := now) (y := oldest) later.le)
    simp [newer, calculated, UScalar.lt_equiv, exactAge, Aeneas.Std.bind_ok]
  · have noAge : ¬ now > oldest := by simpa [UScalar.lt_equiv] using later
    simp [noAge, Nat.sub_eq_zero_of_le (Nat.le_of_not_gt later)]

abbrev exceedsAge (now : U64) (config : ReflectorConfig) (feed : ReflectorFeed)
    (quote : Observation) : Prop :=
  feed.maxAge.val < now.val - quote.oldest.val ∨ config.oracleMaxAge.val < now.val - quote.oldest.val

private theorem observation_stale_exact (now : U64) (config : ReflectorConfig) (feed : ReflectorFeed)
    (quote : Observation) :
    observationStale now config feed quote = .ok (decide (exceedsAge now config feed quote)) := by
  simp [observationStale, exceedsAge, extracted_staleness_exact, extracted, Pure.pure, Except.pure]

/-- A partially readable pair rejects a stale surviving leg as stale.
Otherwise it reports deviation. With neither leg readable it reports no price. -/
theorem partial_pair_errors (now : U64) (config : ReflectorConfig) (anchor : ReflectorFeed)
    (upper : U32) (quote : Observation) :
    checkBlendedPrice now config anchor upper none none = .error (.hostError 0 210) ∧
    checkBlendedPrice now config anchor upper (some quote) none =
      (if exceedsAge now config config.primary quote then .error (.hostError 0 206) else .error (.hostError 0 205)) ∧
    checkBlendedPrice now config anchor upper none (some quote) =
      (if exceedsAge now config anchor quote then .error (.hostError 0 206) else .error (.hostError 0 205)) := by
  simp [checkBlendedPrice, rejectPartial, observation_stale_exact, finishPrice, Bind.bind, Except.bind]

/-- Two readable legs use the extracted blend and compare the newest
timestamps for spread. The returned timestamp is the older of the oldest
samples. Staleness, deviation, and sanity are applied in that order. -/
theorem complete_pair_result {now config anchor upper left right within midpoint}
    (ratio : oracle_aeneas.oracle.tolerance.within_tolerance_band () right.price left.price upper = .ok within)
    (mean : oracle_aeneas.oracle.tolerance.midpoint_price_or_zero right.price left.price = .ok midpoint) :
    checkBlendedPrice now config anchor upper (some left) (some right) =
      if exceedsAge now config config.primary left ∨ exceedsAge now config anchor right ∨
          3600 < max left.newest.val right.newest.val - min left.newest.val right.newest.val then
        .error (.hostError 0 206)
      else if !within then .error (.hostError 0 205)
      else if midpoint.val ≤ 0 then .error (.hostError 0 217)
      else if midpoint.val < config.minimum.val ∨ config.maximum.val < midpoint.val then
        .error (.hostError 0 223)
      else .ok (.map [(.symbol "asset_decimals".toUTF8, .u32 config.assetDecimals.bv),
        (.symbol "price_wad".toUTF8, .int128 .signed midpoint.bv),
        (.symbol "timestamp".toUTF8, .u64 (min left.oldest right.oldest).bv)]) := by
  simp [checkBlendedPrice, observation_stale_exact, ratio, mean, extracted, finishPrice,
    Bind.bind, Except.bind, or_assoc]

theorem extracted_future_exact (now time : U64) :
    oracle_aeneas.oracle.observation.is_future_at now time =
      .ok (decide (now.val + 60 < time.val)) := by
  unfold oracle_aeneas.oracle.observation.is_future_at
    oracle_aeneas.oracle.observation.MAX_FUTURE_SKEW_SECONDS
  have added := U64.checked_add_bv_spec now 60#u64
  cases sum : U64.checked_add now 60#u64 with
  | none =>
    rw [sum] at added
    have noFuture : ¬ now.val + 60 < time.val := by
      have bounded := U64.lt_succ_max time
      change U64.max < now.val + (60#u64 : U64).val at added
      simp [U64.max_eq] at added
      omega
    simp [Aeneas.Std.lift, Aeneas.Std.bind_ok, noFuture]
  | some limit =>
    rw [sum] at added
    obtain ⟨_, value, _⟩ := added
    simp [Aeneas.Std.lift, Aeneas.Std.bind_ok, UScalar.lt_equiv, value]

/-- The SDK's optional spot response is decoded before the generated
timestamp and normalization checks. Void and malformed data are unreadable. -/
def spotObservation (now : U64) (decimals : U32) (payload : RuntimeVal) : Option Observation := do
  let (price, timestamp) ← sample payload
  if ← extracted (oracle_aeneas.oracle.observation.is_future_at now timestamp) then none else
    let normalized ← (extracted (oracle_aeneas.oracle.observation.try_normalize_positive_price
      price decimals)).join
    return ⟨normalized, timestamp, timestamp⟩

/-- An accepted spot response keeps its original timestamp and scales
the positive integer price exactly to WAD. -/
theorem spot_observation_exact {now decimals payload quoted timestamp newest}
    (ran : spotObservation now decimals payload = some ⟨quoted, timestamp, newest⟩) :
    ∃ raw, sample payload = some (raw, timestamp) ∧ timestamp = newest ∧ timestamp.val ≤ now.val + 60 ∧
      0 < raw.val ∧ decimals.val ≤ 18 ∧ quoted.val = raw.val * 10^(18 - decimals.val) := by
  unfold spotObservation at ran
  cases decoded : sample payload with
  | none => simp [decoded, Bind.bind, Option.bind] at ran
  | some pair =>
    obtain ⟨raw, time⟩ := pair
    by_cases future : now.val + 60 < time.val
    · simp [decoded, Bind.bind, Option.bind, extracted_future_exact, extracted, future] at ran
    · simp [decoded, Bind.bind, Option.bind, extracted_future_exact, extracted, future] at ran
      have current := Nat.le_of_not_gt future
      unfold oracle_aeneas.oracle.observation.try_normalize_positive_price at ran
      by_cases positive : raw ≤ 0#i128
      · simp [positive] at ran
      by_cases validDecimals : decimals > oracle_aeneas.constants.production.shared.WAD_DECIMALS
      · simp [positive, validDecimals] at ran
      simp only [ite_eq_right positive, ite_eq_right validDecimals] at ran
      obtain ⟨wad, converted, spec⟩ := PoolAeneas.Proofs.spec_imp_eq_ok
        (OracleAeneas.Proofs.Wad_try_from_token_upscale_spec raw decimals)
      rw [converted] at ran
      cases wad with
      | none => simp [Aeneas.Std.bind_ok, core.option.Option.map_none] at ran
      | some value =>
        simp [Aeneas.Std.bind_ok, core.option.Option.map_some,
          oracle_aeneas.P.Insts.CoreOpsFunctionFnOnceTupleWadI128,
          oracle_aeneas.P.Insts.CoreOpsFunctionFnOnceTupleWadI128.call_once,
          oracle_aeneas.math.fp.Wad.raw, Observation.mk.injEq] at ran
        have amount : value.val = quoted.val := congrArg IScalar.val ran.1
        rcases ran with ⟨_, rfl, rfl⟩
        exact ⟨raw, rfl, rfl, current, by simpa [not_le, IScalar.lt_equiv] using positive,
          spec.2.1, amount.symm.trans spec.2.2⟩

/-- The SDK client can return an absent quote after a recoverable
`try_call` error. A fatal Host error escapes the call before the SDK
can inspect or decode a response. -/
private def tryRead (call : LinkedCall) (request : GuestCall.Request) (before : GuestLedger.State) :
    Except Trap (Option RuntimeVal × GuestLedger.State) :=
  match GuestCall.runRequest call request before with
  | .error trap =>
    match GuestCall.recoveryCode trap with
    | none => .error trap
    | some _ => .ok (none, before)
  | .ok (payload, next) => .ok (some payload, next)

def readReflectorFeed (call : LinkedCall) (now : U64) (feed : ReflectorFeed)
    (before : GuestLedger.State) : Except Trap (Option Observation × GuestLedger.State) := do
  match feed.mode with
  | .spot =>
    let (payload, next) ← tryRead call ⟨feed.provider, "lastprice", [feed.asset]⟩ before
    return (payload >>= spotObservation now feed.decimals, next)
  | .twap records =>
    if records.val = 0 then throw (.hostError 0 219)
    if 12 < records.val then throw (.hostError 0 228)
    let (history, historyRead) ← tryRead call ⟨feed.provider, "prices", [feed.asset, .u32 records.bv]⟩ before
    let some (.vector (first :: rest)) := history | return (none, historyRead)
    let (resolution, next) ← tryRead call ⟨feed.provider, "resolution", []⟩ historyRead
    let some (.u32 resolution) := resolution | return (none, next)
    if resolution.toNat < 60 then return (none, next)
    let samples := ((first :: rest).take records.val).mapM sample
    return (samples >>= twapObservation now feed.decimals records ⟨resolution⟩, next)

theorem spot_fatal_provider_error {call now feed before failure}
    (mode : feed.mode = .spot)
    (denied : GuestCall.runRequest call ⟨feed.provider, "lastprice", [feed.asset]⟩ before = .error failure)
    (fatal : GuestCall.recoveryCode failure = none) :
    readReflectorFeed call now feed before = .error failure := by
  simp [readReflectorFeed, mode, tryRead, denied, fatal, Bind.bind, Except.bind]

theorem spot_recovers_provider_error {call now feed before failure error}
    (mode : feed.mode = .spot)
    (denied : GuestCall.runRequest call ⟨feed.provider, "lastprice", [feed.asset]⟩ before = .error failure)
    (recoverable : GuestCall.recoveryCode failure = some error) :
    readReflectorFeed call now feed before = .ok (none, before) := by
  simp [readReflectorFeed, mode, tryRead, denied, recoverable, Bind.bind, Except.bind,
    Pure.pure, Except.pure]

theorem twap_fatal_history_error {call now feed records before failure}
    (mode : feed.mode = .twap records) (nonzero : records.val ≠ 0) (bounded : records.val ≤ 12)
    (denied : GuestCall.runRequest call ⟨feed.provider, "prices", [feed.asset, .u32 records.bv]⟩ before = .error failure)
    (fatal : GuestCall.recoveryCode failure = none) :
    readReflectorFeed call now feed before = .error failure := by
  simp [readReflectorFeed, mode, nonzero, Nat.not_lt_of_ge bounded, tryRead, denied,
    fatal, Bind.bind, Except.bind]

theorem twap_fatal_resolution_error {call now feed records before first rest after failure}
    (mode : feed.mode = .twap records) (nonzero : records.val ≠ 0) (bounded : records.val ≤ 12)
    (history : GuestCall.runRequest call ⟨feed.provider, "prices", [feed.asset, .u32 records.bv]⟩ before =
      .ok (.vector (first :: rest), after))
    (denied : GuestCall.runRequest call ⟨feed.provider, "resolution", []⟩ after = .error failure)
    (fatal : GuestCall.recoveryCode failure = none) :
    readReflectorFeed call now feed before = .error failure := by
  simp [readReflectorFeed, mode, nonzero, Nat.not_lt_of_ge bounded, tryRead, history, denied,
    fatal, Bind.bind, Except.bind]

def readReflector (call : LinkedCall) (now : U64) (config : ReflectorConfig)
    (before : GuestLedger.State) : Except Trap (RuntimeVal × GuestLedger.State) := do
  let (primary, next) ← readReflectorFeed call now config.primary before
  match config.anchor with
  | none =>
    let price ← checkSinglePrice now config primary
    return (price, next)
  | some (anchor, upper) =>
    let (second, after) ← readReflectorFeed call now anchor next
    let price ← checkBlendedPrice now config anchor upper primary second
    return (price, after)

private def warmReflectorKey (ctx : GuestLedger.Context)
    (visited : List RuntimeVal × GuestLedger.State) (key : RuntimeVal) :
    Except Trap (List RuntimeVal × GuestLedger.State) := do
  if visited.1.contains key then return visited
  let (_, next) ← readConfig ctx visited.2 key
  return (key :: visited.1, next)

def invokeReflectorPrices (ctx : GuestLedger.Context) (info : LedgerContext.Info)
    (call : LinkedCall) (keys : List RuntimeVal) (before : GuestLedger.State) :
    Except Trap (RuntimeVal × GuestLedger.State) := do
  let renewed ← renewInstance ctx before
  -- Warming reads the registered rows before resolving any prices. This
  -- route has no dependency traversal or bulk multi-feed providers.
  let (_, warmed) ← keys.foldlM (warmReflectorKey ctx) ([], renewed)
  let (out, after) ← keys.foldlM (fun (out, state) key => do
    let vectorKey : GuestObjects.VectorEntry := ⟨key, none⟩
    if ← (MapModel.has GuestMap.compareKey out vectorKey).mapError GuestObjects.mapError then
      return (out, state)
    let (value, configured) ← readConfig ctx state key
    let some value := value | throw (.hostError 0 216)
    let some config := decodeReflector value | throw .typeMismatch
    let (price, next) ← readReflector call ⟨info.timestamp⟩ config configured
    let written ← (MapModel.put GuestMap.compareKey out vectorKey ⟨price, none⟩).mapError GuestObjects.mapError
    return (written, next)) (([] : GuestMap.Entries), warmed)
  return (.map (out.map fun (key, value) => (key.value, value.value)), after)

/-- Select the in-Lean aggregator only for canonical direct Reflector requests.
Other provider and composition configurations use the linked registry. -/
def linkReflectorPrices (info : LedgerContext.Info) (oracleAt : BitVec 256 → Option GuestLedger.Context)
    (call : LinkedCall) : LinkedCall := fun request before =>
  if request.functionName = "prices" then
    match oracleAt request.contractId, request.args with
    | some ctx, [.vector keys] =>
      let store := GuestLedger.commitStorageFrame before.store
      if ctx.contractId = request.contractId && keys.all (fun key =>
        match key with
        | .vector [.symbol marker, .contractAddress _] =>
          marker == "Token".toUTF8 && (Storage.valueAt store (ctx.storage.slot .persistent (oracleKey key))).all
            (fun config => (decodeReflector config).isSome)
        | _ => false) then
        invokeReflectorPrices ctx info call keys before
      else call request before
    | _, _ => call request before
  else call request before

private theorem oracle_config_keeps_fields
    {ctx before key value after}
    (read : readConfig ctx before key = .ok (value, after)) :
    after.signedAuthorization = before.signedAuthorization ∧
    ∀ slot, Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  unfold readConfig at read
  dsimp only at read
  split at read
  · cases read
    exact ⟨rfl, fun _ => rfl⟩
  · contradiction
  · obtain ⟨_, renewed, done⟩ := exceptSucceeded read
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2]
    refine ⟨rfl, ?_⟩
    intro slot
    rw [GuestLedger.commit_untouched_storage]
    exact Storage.extend_contract_data_ttl_preserves_value _ _ _ _ _ _ _ _ (exceptUnmap renewed) slot

private theorem oracle_instance_keeps_fields
    {ctx before after} (renewal : renewInstance ctx before = .ok after) :
    after.signedAuthorization = before.signedAuthorization ∧
    ∀ slot, GuestExecutableStorage.refOfSlot slot = none →
      Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
        Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot := by
  unfold renewInstance at renewal
  obtain ⟨ttl, _, done⟩ := exceptSucceeded renewal
  simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
  subst after
  refine ⟨rfl, ?_⟩
  intro slot ordinary
  simp only [GuestLedger.commitStorageFrame, Storage.valueAt,
    GuestExecutableStorage.storage_projection_ordinary ttl before.store slot ordinary]

/-- The modeled price route delegates provider and fallback calls through
these three entry points. A caller can track any relation on ledger states. -/
def PriceRoutePreserves (call : LinkedCall) (relation : GuestLedger.State → GuestLedger.State → Prop) : Prop :=
  ∀ request before value after, (request.functionName = "prices" ∨ request.functionName = "resolution" ∨
    request.functionName = "lastprice") →
    call request before = .ok (value, after) → relation before after

private abbrev PreservesOrdinaryValues (before after : GuestLedger.State) : Prop :=
  ∀ slot, GuestExecutableStorage.refOfSlot slot = none →
    Storage.valueAt (GuestLedger.commitStorageFrame after.store) slot =
      Storage.valueAt (GuestLedger.commitStorageFrame before.store) slot

private theorem try_read_preserves {call request before payload after relation}
    (refl : ∀ state, relation state state)
    (linked : PriceRoutePreserves call relation)
    (method : request.functionName = "prices" ∨ request.functionName = "resolution" ∨
      request.functionName = "lastprice")
    (read : tryRead call request before = .ok (payload, after)) :
    relation before after := by
  unfold tryRead at read
  split at read
  · split at read
    · contradiction
    · cases read
      exact refl _
  · rename_i result next called
    simp only [Except.ok.injEq, Prod.mk.injEq] at read
    rw [← read.2]
    unfold GuestCall.runRequest at called
    split at called
    · contradiction
    · obtain ⟨⟨raw, last⟩, child, called⟩ := exceptSucceeded called
      obtain ⟨_, _, done⟩ := exceptSucceeded called
      simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
      rw [← done.2]
      exact linked _ _ _ _ method child

private theorem reflector_feed_preserves {call now feed before quote after relation}
    (refl : ∀ state, relation state state)
    (trans : ∀ {a b c}, relation a b → relation b c → relation a c)
    (linked : PriceRoutePreserves call relation)
    (read : readReflectorFeed call now feed before = .ok (quote, after)) :
    relation before after := by
  unfold readReflectorFeed at read
  split at read
  · obtain ⟨⟨_, next⟩, called, read⟩ := exceptSucceeded read
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at read
    rw [← read.2]
    exact try_read_preserves refl linked (Or.inr (Or.inr rfl)) called
  · rename_i records _
    by_cases zero : records.val = 0
    · simp [zero, Bind.bind, Except.bind, throw] at read
    by_cases many : 12 < records.val
    · simp [zero, many, Bind.bind, Except.bind, throw] at read
    simp only [ite_eq_right zero, ite_eq_right many] at read
    obtain ⟨⟨history, historyRead⟩, called, read⟩ := exceptSucceeded read
    have warmFrame := try_read_preserves refl linked (Or.inl rfl) called
    dsimp only at read
    split at read
    · obtain ⟨⟨_, next⟩, resolved, read⟩ := exceptSucceeded read
      have resolutionFrame := try_read_preserves refl linked (Or.inr (Or.inl rfl)) resolved
      dsimp only at read
      split at read
      · split at read <;>
          simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at read <;>
          rw [← read.2] <;> exact trans warmFrame resolutionFrame
      · simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at read
        rw [← read.2]
        exact trans warmFrame resolutionFrame
    · simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at read
      rw [← read.2]
      exact warmFrame

private theorem reflector_reads_preserve {call now config before quote after relation}
    (refl : ∀ state, relation state state)
    (trans : ∀ {a b c}, relation a b → relation b c → relation a c)
    (linked : PriceRoutePreserves call relation)
    (read : readReflector call now config before = .ok (quote, after)) :
    relation before after := by
  unfold readReflector at read
  obtain ⟨⟨primary, next⟩, first, read⟩ := exceptSucceeded read
  have frame := reflector_feed_preserves refl trans linked first
  cases configEq : config.anchor with
  | none =>
    rw [configEq] at read
    obtain ⟨_, _, done⟩ := exceptSucceeded read
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2]
    exact frame
  | some pair =>
    obtain ⟨anchor, upper⟩ := pair
    rw [configEq] at read
    obtain ⟨⟨second, afterSecond⟩, received, read⟩ := exceptSucceeded read
    obtain ⟨_, _, done⟩ := exceptSucceeded read
    simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
    rw [← done.2]
    exact trans frame (reflector_feed_preserves refl trans linked received)

private theorem reflector_prices_preserve {ctx info call keys before value after relation}
    (refl : ∀ state, relation state state)
    (trans : ∀ {a b c}, relation a b → relation b c → relation a c)
    (ordinary : ∀ before after, PreservesOrdinaryValues before after →
      after.signedAuthorization = before.signedAuthorization → relation before after)
    (linked : PriceRoutePreserves call relation)
    (ran : invokeReflectorPrices ctx info call keys before = .ok (value, after)) :
    relation before after := by
  unfold invokeReflectorPrices at ran
  obtain ⟨renewed, renewal, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨visited, warmed⟩, warming, ran⟩ := exceptSucceeded ran
  obtain ⟨⟨quotes, final⟩, priced, done⟩ := exceptSucceeded ran
  simp only [Pure.pure, Except.pure, Except.ok.injEq, Prod.mk.injEq] at done
  rw [← done.2]
  have warmFrame := except_foldlM_preserves
    (relation := fun (a b : List RuntimeVal × GuestLedger.State) => relation a.2 b.2)
    (fun state => refl state.2) trans (by
      intro state key next read
      unfold warmReflectorKey at read
      split at read
      · cases read
        exact refl _
      · obtain ⟨⟨_, live⟩, configured, done⟩ := exceptSucceeded read
        simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
        subst next
        obtain ⟨signed, values⟩ := oracle_config_keeps_fields configured
        exact ordinary _ _ (fun slot _ => values slot) signed) warming
  have pricedFrame := except_foldlM_preserves
    (relation := fun (a b : GuestMap.Entries × GuestLedger.State) =>
      relation a.2 b.2)
    (fun state => refl state.2) trans (by
      intro current key next priced
      obtain ⟨out, state⟩ := current
      obtain ⟨cached, _, priced⟩ := exceptSucceeded priced
      cases cached
      · obtain ⟨⟨raw, configured⟩, read, priced⟩ := exceptSucceeded priced
        cases raw with
        | none => contradiction
        | some raw =>
          dsimp only at priced
          split at priced
          · obtain ⟨⟨_, settled⟩, quote, priced⟩ := exceptSucceeded priced
            obtain ⟨_, _, done⟩ := exceptSucceeded priced
            simp only [Pure.pure, Except.pure, Except.ok.injEq] at done
            subst next
            obtain ⟨signed, values⟩ := oracle_config_keeps_fields read
            exact trans (ordinary _ _ (fun slot _ => values slot) signed)
              (reflector_reads_preserve refl trans linked quote)
          · contradiction
      · cases priced
        exact refl _) priced
  obtain ⟨signed, values⟩ := oracle_instance_keeps_fields renewal
  exact trans (ordinary _ _ values signed) (trans warmFrame pricedFrame)

/-- The modeled aggregator preserves any relation stable under its TTL
renewals and successful provider and fallback calls. -/
private theorem linked_price_route_preserves_fields {info oracleAt call relation}
    (refl : ∀ state, relation state state)
    (trans : ∀ {a b c}, relation a b → relation b c → relation a c)
    (ordinary : ∀ before after, PreservesOrdinaryValues before after →
      after.signedAuthorization = before.signedAuthorization → relation before after)
    (linked : PriceRoutePreserves call relation) :
    PriceRoutePreserves (linkReflectorPrices info oracleAt call) relation := by
  intro request before value after oracleMethod ran
  unfold linkReflectorPrices at ran
  split at ran
  · split at ran
    · dsimp only at ran
      split at ran
      · exact reflector_prices_preserve refl trans ordinary linked ran
      · exact linked _ _ _ _ oracleMethod ran
    · exact linked _ _ _ _ oracleMethod ran
  · exact linked _ _ _ _ oracleMethod ran


theorem linked_price_route_preserves {info oracleAt call relation}
    (refl : ∀ state, relation state state)
    (trans : ∀ {a b c}, relation a b → relation b c → relation a c)
    (ordinary : ∀ before after, PreservesOrdinaryValues before after → relation before after)
    (linked : PriceRoutePreserves call relation) :
    PriceRoutePreserves (linkReflectorPrices info oracleAt call) relation :=
  linked_price_route_preserves_fields refl trans (fun a b values _ => ordinary a b values) linked

/-- The modeled aggregator preserves the selected nonce across local
configuration reads and TTL renewals. Provider and fallback calls carry
the same requirement at their linked boundary. -/
theorem linked_prices_preserve_nonce {info oracleAt call}
    (slot : Storage.Slot Unit AuthNonce.Key)
    (linked : PriceRoutePreserves call
      (fun a b => PoolSupplyHost.signedNonceAt b slot = PoolSupplyHost.signedNonceAt a slot)) :
    PriceRoutePreserves (linkReflectorPrices info oracleAt call)
      (fun a b => PoolSupplyHost.signedNonceAt b slot = PoolSupplyHost.signedNonceAt a slot) :=
  linked_price_route_preserves_fields (fun _ => rfl) (fun first second => second.trans first)
    (fun _ _ _ signed => by unfold PoolSupplyHost.signedNonceAt; rw [signed]) linked

theorem linked_prices_preserve_pool_rows {pool address info oracleAt call}
    (linked : LinkedCallPreservesPoolRows pool address call) :
    LinkedCallPreservesPoolRows pool address (linkReflectorPrices info oracleAt call) :=
  linked_price_route_preserves (relation := PoolRowsPreserved pool address)
    (fun _ _ => ⟨rfl, rfl⟩) PoolRowsPreserved.trans
    (fun _ _ same => PoolRowsPreserved.ofOrdinaryValues (fun slot _ => same slot)) linked

theorem reflector_price_failure_rolls_back {ctx info call keys before error}
    (failed : invokeReflectorPrices ctx info call keys before = .error error) :
    Transaction.step (fun state keys => invokeReflectorPrices ctx info call keys state)
      before keys = (.error error, before) :=
  Transaction.step_error _ _ _ _ failed

end LendingVerification.SupplyPriceAggregator
