import ControllerSupplyHost
import NativeSupplyStorage

namespace LendingVerification.NativeControllerStorage

open Aeneas.Std SorobanLean.Host
open SorobanLean.Wasm (Trap)
open NativeStorageProtocol28.NativeStorageHas
open NativeSupplyStorage ControllerSupplyHost

/-- Storage parameters shared by the Controller's ordered persistent
mutations. The ledger row order and footprint come from admission. -/
structure Context where
  ledger : GuestLedger.Context
  admitted : StorageAdmission.Admitted
  contract : MapLookup.ContractId
  costs : Budget.Schedule
  effects : StorageAdmission.Effects
  clock : StorageMutation.TtlClock
  depth : Nat
  remaining : MapLookup.ScValComparison

abbrev ConversionCharge := Budget.CostType × Option UInt64

private def copy (size : UInt64) : ConversionCharge := (2, some size)
private def allocate (size : UInt64) : ConversionCharge := (1, some size)
private def visit : ConversionCharge := (5, none)

private def collection (entrySize : UInt64) (length : Nat) : List ConversionCharge :=
  let size := Budget.satMul entrySize (UInt64.ofNat length)
  [copy 24, allocate size, copy size]

private def numeric (sign : IntSign) (bits : BitVec width) (size : UInt64) : List ConversionCharge :=
  if (ScalarCodec.smallBody sign bits).isSome then [] else [visit, copy size]

/-- Normal charges for Protocol 28's Val-to-ScVal conversion, assuming
canonical immediate or object encoding for the Controller key/value domain.
The enclosing import has already checked the guest references. -/
def fromHostCharges (depth : Nat) (value : RuntimeVal) : Option (List ConversionCharge) :=
  match depth with
  | 0 => none
  | child + 1 =>
    match value with
    | .void | .bool _ | .u32 _ | .i32 _ | .error _ => some []
    | .u64 bits => some (numeric .unsigned bits 8)
    | .i64 bits => some (numeric .signed bits 8)
    | .int128 sign bits => some (numeric sign bits 16)
    | .address _ | .contractAddress _ => some [visit, copy MapLookupMir.addressSize]
    | .symbol bytes =>
      if bytes.size ≤ SymbolCodec.maxSmallLength then some []
      else some (visit :: collection 1 bytes.size)
    | .vector items => do
      let nested ← items.mapM (fromHostCharges child)
      pure (visit :: collection MapLookupMir.sizeScVal items.length ++ nested.flatten)
    | .map pairs => do
      let nested ← pairs.mapM fun (key, value) => do
        let keyCharges ← fromHostCharges child key
        let valueCharges ← fromHostCharges child value
        pure (keyCharges ++ valueCharges)
      let scan := copy (Budget.satMul 24 (UInt64.ofNat pairs.length))
      pure (visit :: collection MapLookupMir.sizeScMapEntry pairs.length ++ [scan] ++ nested.flatten)
    | _ => none
termination_by depth

/-- Key conversion precedes copying the frame contract ID and allocating
the enforcing LedgerKey. The existing write prelude pays that allocation. -/
def storageKeyCharges (depth : Nat) (key : RuntimeVal) : Option (List ConversionCharge) :=
  (fromHostCharges depth key).map (· ++ [copy 32])

/-- An absent row copies the current contract ID again, then converts the
key and value for the new ContractData entry. Entry allocation follows. -/
def freshEntryCharges (depth : Nat) (key value : RuntimeVal) : Option (List ConversionCharge) :=
  return copy 32 :: (← fromHostCharges depth key) ++ (← fromHostCharges depth value)

def runConversionCharges (costs : Budget.Schedule) (start : Budget.Meter) :
    List ConversionCharge → Except Code.host.error.HostError Unit × Budget.Meter
  | [] => (.ok (), start)
  | (kind, input) :: rest =>
    match Budget.bulkCharge costs start kind 1 input with
    | (.error failure, charged) => (.error (MapLookup.meterError failure), charged)
    | (.ok (), charged) => runConversionCharges costs charged rest

def runConversion (costs : Budget.Schedule) (meter : Budget.Meter)
    (charges : Option (List ConversionCharge)) : Except Code.host.error.HostError Unit × Budget.Meter :=
  match charges with
  | none => (.error Bridge.internalError, meter)
  | some steps => runConversionCharges costs meter steps

theorem conversion_stops_at_failed_charge
    {failure : Budget.MeterError}
    (earlierRun : runConversionCharges costs start earlier = (.ok (), reached))
    (denied : Budget.bulkCharge costs reached kind 1 input = (.error failure, charged)) :
    runConversionCharges costs start (earlier ++ (kind, input) :: later) =
      (.error (MapLookup.meterError failure), charged) := by
  induction earlier generalizing start with
  | nil =>
    cases earlierRun
    simp [runConversionCharges, denied]
  | cons head rest ih =>
    obtain ⟨stepKind, stepInput⟩ := head
    simp only [runConversionCharges] at earlierRun
    simp only [List.cons_append, runConversionCharges]
    rcases step : Budget.bulkCharge costs start stepKind 1 stepInput with ⟨result, next⟩
    rw [step] at earlierRun
    cases result with
    | error err => cases earlierRun
    | ok accepted => cases accepted; exact ih earlierRun

private def keyAllocation : ConversionCharge :=
  (KeyAllocationMir.kind, KeyAllocationMir.input)

private def prepareKey (ctx : Context) (key : RuntimeVal) (allocateKey : Bool)
    (start : Budget.Meter) : Except Code.host.error.HostError Unit × Budget.Meter :=
  runConversion ctx.costs start
    ((storageKeyCharges ctx.depth key).map (fun steps => if allocateKey then steps ++ [keyAllocation] else steps))

private def replacementConversion (ctx : Context) (key : RuntimeVal)
    (existing : Option ContractDataXdr.PersistentEntry) (value : RuntimeVal) (start : Budget.Meter) :
    Except Code.host.error.HostError Unit × Budget.Meter :=
  runConversion ctx.costs start (if existing.isSome then fromHostCharges ctx.depth value
    else freshEntryCharges ctx.depth key value)

private def runPreparedPut (ctx : Context) (store : GuestLedger.Store) (key value : RuntimeVal)
    (cached : Option ContractDataXdr.PersistentEntry) (meter : Budget.Meter) :
    StorageMutation.MutationReceipt × Option ContractDataXdr.PersistentEntry :=
  let layout := PersistentTtlLayout.fromAdmitted ctx.admitted ctx.contract
  runPoolWriteWithDecodedEntry ctx.ledger.storage ctx.costs ctx.effects layout ctx.depth
    ctx.remaining ctx.contract store key value (replacementConversion ctx key) cached meter

private def withKey (ctx : Context) (key : RuntimeVal) (allocateKey : Bool) (start : Budget.Meter)
    (next : Budget.Meter → Except Trap α × Budget.Meter) : Except Trap α × Budget.Meter :=
  match prepareKey ctx key allocateKey start with
  | (.error failure, charged) => (.error (nativePresenceTrap failure), charged)
  | (.ok (), charged) => next charged

/-- Controller SDK persistent reads first check existence, then convert the
key again for the get. A successful get memoizes its actual admitted XDR
row. SDK value conversion and any renewal occur after this boundary. -/
def runStorageRead (ctx : Context) (store : GuestLedger.Store) (key : RuntimeVal)
    (cache : PoolDecodedCache) (start : Budget.Meter) :
    Except Trap (Option RuntimeVal × PoolDecodedCache) × Budget.Meter :=
  let view := projectAdmittedPoolRead ctx.admitted ctx.ledger.storage ctx.contract store
  let raw := ScValEncode.encode key
  withKey ctx key true start fun prepared =>
    let presence := runNativePersistentPresenceReads ctx.costs prepared view.footprint view.ledger
      ctx.depth ctx.remaining ctx.contract raw
    match presence.verdict with
    | .Err error => (.error (nativePresenceTrap error), presence.meter)
    | .Ok false => (.ok (none, cache), presence.meter)
    | .Ok true =>
      withKey ctx key true presence.meter fun ready =>
        let compare := (ctx.effects.withContractComparison ctx.costs ctx.depth ctx.remaining).compare
        let nativeKey := Bridge.contractDataKey (.Contract ctx.contract) raw .Persistent
        match StorageMutation.readTtlSlot ctx.costs compare view.footprint view.ledger nativeKey ready with
        | (.error failure, reached) => (.error (nativePresenceTrap failure), reached)
        | (.ok entry, reached) =>
          let read := LazyEntry.read ctx.costs decodePoolPersistentRow
            (verifyDecodedPoolKey ctx.costs ctx.depth ctx.remaining ctx.contract raw)
            ⟨some entry.1, cache key⟩ reached
          let result := read.result.map fun row =>
            (some row.value, updatePoolCache cache key (some row))
          (result.mapError nativePresenceTrap, read.meter)

private theorem cache_read_result
    {result : Except Code.host.error.HostError ContractDataXdr.PersistentEntry}
    (ran : ((result.map fun row => (some row.value, updatePoolCache cache key (some row))).mapError
      nativePresenceTrap) = .ok (some value, next)) :
    ∃ row : ContractDataXdr.PersistentEntry,
      row.value = value ∧ next = updatePoolCache cache key (some row) := by
  cases result with
  | error error => cases ran
  | ok row =>
    have same := Except.ok.inj ran
    injection same with valueEq cacheEq
    exact ⟨row, Option.some.inj valueEq, cacheEq.symm⟩

/-- The warmed key comes from the decoded value returned by the read. An
absent read supplies no row to the write path. -/
theorem storage_read_caches_present
    (ran : runStorageRead ctx store key cache start = (.ok (some value, next), charged)) :
    ∃ row : ContractDataXdr.PersistentEntry,
      row.value = value ∧ next = updatePoolCache cache key (some row) := by
  simp only [runStorageRead, withKey] at ran
  split at ran
  · cases ran
  · split at ran
    · cases ran
    · cases ran
    · split at ran
      · cases ran
      · split at ran
        · cases ran
        · exact cache_read_result (congrArg Prod.fst ran)

private def finishStorage (receipt : StorageMutation.MutationReceipt) (cache : PoolDecodedCache) :
    Except Trap PoolDecodedCache × Budget.Meter :=
  ((receipt.result.map fun _ => cache).mapError nativePresenceTrap, receipt.meter)

private def runStorageRenewalImport (ctx : Context) (store : GuestLedger.Store)
    (key : RuntimeVal) (threshold extendTo : UInt32) (cache : PoolDecodedCache)
    (start : Budget.Meter) : Except Trap PoolDecodedCache × Budget.Meter :=
  let layout := PersistentTtlLayout.fromAdmitted ctx.admitted ctx.contract
  let view := layout.project ctx.ledger.storage ctx.contract store
  withKey ctx key true start fun prepared =>
    finishStorage (runNativePersistentTtl ctx.costs ctx.effects view.footprint view.ledger ctx.clock
      ⟨threshold.toBitVec⟩ ⟨extendTo.toBitVec⟩ ctx.depth ctx.remaining ctx.contract
      (ScValEncode.encode key) prepared) cache

/-- Replay the storage import body from admitted arguments. A present row's
write consumes the decoded cache left by earlier reads. Mutations use the
replacement cache from the native write model or invalidate a deleted row. -/
private def runStorageImport (ctx : Context) (store : GuestLedger.Store) (cache : PoolDecodedCache)
    (op : SupplyStorageOp) (start : Budget.Meter) : Except Trap PoolDecodedCache × Budget.Meter :=
  let layout := PersistentTtlLayout.fromAdmitted ctx.admitted ctx.contract
  let view := layout.project ctx.ledger.storage ctx.contract store
  let extend := fun key extendTo current =>
    runStorageRenewalImport ctx store key 518400 extendTo cache current
  match op with
  | .put key value =>
    withKey ctx key false start fun prepared =>
      let (receipt, next) := runPreparedPut ctx store key value (cache key) prepared
      finishStorage receipt (updatePoolCache cache key next)
  | .remove key =>
    withKey ctx key true start fun prepared =>
      let compare := (ctx.effects.withContractComparison ctx.costs ctx.depth ctx.remaining).compare
      let nativeKey := Bridge.contractDataKey (.Contract ctx.contract) (ScValEncode.encode key) .Persistent
      finishStorage (StorageMutation.put ctx.costs compare view.footprint view.ledger nativeKey none prepared)
        (updatePoolCache cache key none)
  | .extend key extendTo => extend key extendTo start
  | .extendIfPresent key extendTo =>
    withKey ctx key true start fun prepared =>
      let presence := runNativePersistentPresenceReads ctx.costs prepared view.footprint view.ledger
        ctx.depth ctx.remaining ctx.contract (ScValEncode.encode key)
      match presence.verdict with
      | .Err error => (.error (nativePresenceTrap error), presence.meter)
      | .Ok present =>
        if Storage.hasContractData ctx.ledger.storage store .persistent key = .ok present then
          if present then extend key extendTo presence.meter else (.ok cache, presence.meter)
        else (.error (.hostError 3 7), presence.meter)

def runStorageOp (ctx : Context) (store : GuestLedger.Store) (op : SupplyStorageOp) (start : Budget.Meter)
    (cache : PoolDecodedCache := fun _ => none) :
    Except Trap (GuestLedger.Store × PoolDecodedCache) × Budget.Meter :=
  let (result, reached) := runStorageImport ctx store cache op start
  (result.bind (fun next =>
    ((op.apply ctx.ledger store).map fun after => (after, next)).mapError GuestStorage.errorTrap), reached)

/-- Meter a successful SDK decode through the selected persistent TTL
policy. The typed update retains the same result and ledger view. -/
def runStorageRenewalAt (ctx : Context) (store : GuestLedger.Store) (key : RuntimeVal)
    (threshold extendTo : UInt32) (cache : PoolDecodedCache) (start : Budget.Meter) :
    Except Trap (GuestLedger.Store × PoolDecodedCache) × Budget.Meter :=
  let (result, reached) := runStorageRenewalImport ctx store key threshold extendTo cache start
  (result.bind (fun next =>
    ((Storage.extendContractDataTtl ctx.ledger.storage store ctx.ledger.time
      .persistent key threshold extendTo).map fun after => (after, next)).mapError GuestStorage.errorTrap), reached)

@[simp] theorem run_storage_renewal_controller_window :
    runStorageRenewalAt ctx store key 518400 extendTo cache start =
      runStorageOp ctx store (.extend key extendTo) start cache := rfl

/-- Missing and malformed values cannot reach the TTL import. -/
def runStorageReadWithRenewal (ctx : Context) (store : GuestLedger.Store) (key : RuntimeVal)
    (renewal : RuntimeVal → Option UInt32) (cache : PoolDecodedCache) (start : Budget.Meter)
    (threshold : UInt32 := 518400) :
    Except Trap PoolDecodedCache × Budget.Meter :=
  match runStorageRead ctx store key cache start with
  | (.error failure, reached) => (.error failure, reached)
  | (.ok (value, next), reached) =>
    if value = Storage.valueAt store (ctx.ledger.storage.slot .persistent key) then
      match value.bind renewal with
      | none => (.ok next, reached)
      | some extendTo =>
        let (result, charged) := runStorageRenewalAt ctx store key threshold extendTo next reached
        (result.map Prod.snd, charged)
    else (.error (.hostError 3 7), reached)

theorem storage_read_renewal_at_failure
    (read : runStorageRead ctx store key cache start = (.ok (some value, next), reached))
    (consistent : Storage.valueAt store (ctx.ledger.storage.slot .persistent key) = some value)
    (selected : renewal value = some extendTo)
    (denied : runStorageRenewalAt ctx store key threshold extendTo next reached = (.error error, charged)) :
    runStorageReadWithRenewal ctx store key renewal cache start threshold = (.error error, charged) := by
  simp [runStorageReadWithRenewal, read, consistent, selected, denied, Except.map]

/-- A reached renewal failure wins over the remaining SDK continuation
and retains the meter from the failing import. -/
theorem storage_read_renewal_failure
    (read : runStorageRead ctx store key cache start = (.ok (some value, next), reached))
    (consistent : Storage.valueAt store (ctx.ledger.storage.slot .persistent key) = some value)
    (selected : renewal value = some extendTo)
    (denied : runStorageOp ctx store (.extend key extendTo) reached next = (.error error, charged)) :
    runStorageReadWithRenewal ctx store key renewal cache start = (.error error, charged) := by
  simp [runStorageReadWithRenewal, read, consistent, selected, denied, Except.map]

/-- The typed storage view and the reached get agree on absence, so
there is no renewal and the read meter is the final meter. -/
theorem storage_read_missing_skips_renewal
    (read : runStorageRead ctx store key cache start = (.ok (none, next), reached))
    (consistent : Storage.valueAt store (ctx.ledger.storage.slot .persistent key) = none) :
    runStorageReadWithRenewal ctx store key renewal cache start = (.ok next, reached) := by
  simp [runStorageReadWithRenewal, read, consistent]

theorem storage_read_rejected_decoder_skips_renewal
    (read : runStorageRead ctx store key cache start = (.ok (some value, next), reached))
    (consistent : Storage.valueAt store (ctx.ledger.storage.slot .persistent key) = some value)
    (noRenewal : renewal value = none) :
    runStorageReadWithRenewal ctx store key renewal cache start = (.ok next, reached) := by
  simp [runStorageReadWithRenewal, read, consistent, noRenewal]

/-- Key conversion failure stops before the write's storage lookup. -/
theorem put_key_conversion_failure
    (failed : runConversion ctx.costs start (storageKeyCharges ctx.depth key) = (.error error, charged)) :
    runStorageOp ctx store (.put key value) start cache = (.error (nativePresenceTrap error), charged) := by
  simp [runStorageOp, runStorageImport, withKey, prepareKey, failed, Except.bind]

/-- After an absent lookup, a failed host conversion cannot allocate or
install the new ledger entry. The reached meter is returned unchanged. -/
theorem fresh_put_value_conversion_failure
    (prepared : runConversion ctx.costs start (storageKeyCharges ctx.depth key) = (.ok (), atLookup))
    (absent : let layout := PersistentTtlLayout.fromAdmitted ctx.admitted ctx.contract
      let view := layout.project ctx.ledger.storage ctx.contract store
      runPoolWritePrelude ctx.costs ctx.effects view ctx.depth ctx.remaining ctx.contract
        (ScValEncode.encode key) atLookup = (.ok none, atValue))
    (failed : runConversion ctx.costs atValue (freshEntryCharges ctx.depth key value) = (.error error, charged)) :
    runStorageOp ctx store (.put key value) start cache = (.error (nativePresenceTrap error), charged) := by
  dsimp only at absent
  simp [runStorageOp, runStorageImport, withKey, prepareKey, prepared, runPreparedPut,
    runPoolWriteWithDecodedEntry, runPoolWriteWithEntryPreparation, preparePoolWriteEntry, absent,
    chargePoolReplacement, replacementConversion, finishStorage, failed, Except.map, Except.mapError, Except.bind]

/-- A write of a present row consumes the memoized entry from the
earlier read, starting its replacement clone at the lookup meter. -/
theorem cached_put_starts_replacement_after_lookup
    (read : runStorageRead ctx store key original start = (.ok (some old, cache), atWrite))
    (present : let layout := PersistentTtlLayout.fromAdmitted ctx.admitted ctx.contract
      let view := layout.project ctx.ledger.storage ctx.contract store
      runPoolWritePrelude ctx.costs ctx.effects view ctx.depth ctx.remaining ctx.contract
        (ScValEncode.encode key) atLookup = (.ok (some entry), atReplacement)) :
    ∃ row : ContractDataXdr.PersistentEntry, row.value = old ∧
      let layout := PersistentTtlLayout.fromAdmitted ctx.admitted ctx.contract
      runPreparedPut ctx store key value (cache key) atLookup =
        match chargePoolReplacement ctx.costs ctx.depth (replacementConversion ctx key)
            (some row) value atReplacement with
        | (.error failure, reached) =>
          (⟨.error failure, (layout.project ctx.ledger.storage ctx.contract store).ledger, reached⟩, some row)
        | (.ok (), reached) =>
          let written := runPoolPersistentWrite ctx.ledger.storage ctx.costs ctx.effects
            layout ctx.depth ctx.remaining ctx.contract store key value reached
          (written, if written.result.isOk then some (poolReplacementEntry ctx.contract key value (some row)) else some row) := by
  obtain ⟨row, old, updated⟩ := storage_read_caches_present read
  have cached : cache key = some row := by simp [updated, updatePoolCache]
  dsimp only at present
  have warm := prepared_pool_write_cached_entry_skips_decode_and_key_check
    (decodeXdr := decodePoolPersistentRow)
    (verifyKey := verifyDecodedPoolKey ctx.costs ctx.depth ctx.remaining ctx.contract (ScValEncode.encode key))
    (value := row) present
  refine ⟨row, old, ?_⟩
  simp only [runPreparedPut, runPoolWriteWithDecodedEntry, runPoolWriteWithEntryPreparation, cached, warm]
  rcases replacement : chargePoolReplacement ctx.costs ctx.depth (replacementConversion ctx key)
      (some row) value atReplacement with ⟨result, reached⟩
  cases result <;> simp [Except.map]

/-- A failed replacement of a previously decoded row returns the reached
native error and meter before the enforcing put can modify storage. -/
theorem warm_put_replacement_failure
    (read : runStorageRead ctx readStore key original start = (.ok (some old, cache), afterRead))
    (cached : cache key = some oldRow)
    (prepared : runConversion ctx.costs atWrite (storageKeyCharges ctx.depth key) = (.ok (), atLookup))
    (present : let layout := PersistentTtlLayout.fromAdmitted ctx.admitted ctx.contract
      let view := layout.project ctx.ledger.storage ctx.contract writeStore
      runPoolWritePrelude ctx.costs ctx.effects view ctx.depth ctx.remaining ctx.contract
        (ScValEncode.encode key) atLookup = (.ok (some entry), atReplacement))
    (denied : chargePoolReplacement ctx.costs ctx.depth (replacementConversion ctx key)
      (some oldRow) value atReplacement = (.error error, charged)) :
    oldRow.value = old ∧ runStorageOp ctx writeStore (.put key value) atWrite cache =
      (.error (nativePresenceTrap error), charged) := by
  obtain ⟨row, old, updated⟩ := storage_read_caches_present read
  have observed : cache key = some row := by simp [updated, updatePoolCache]
  have same := Option.some.inj (observed.symm.trans cached)
  subst oldRow
  dsimp only at present
  have warm := prepared_pool_write_cached_entry_skips_decode_and_key_check
    (decodeXdr := decodePoolPersistentRow)
    (verifyKey := verifyDecodedPoolKey ctx.costs ctx.depth ctx.remaining ctx.contract (ScValEncode.encode key))
    (value := row) present
  refine ⟨old, ?_⟩
  simp [runStorageOp, runStorageImport, withKey, prepareKey, prepared, runPreparedPut,
    runPoolWriteWithDecodedEntry, runPoolWriteWithEntryPreparation, observed, warm,
    denied, finishStorage, Except.map, Except.mapError, Except.bind]

private theorem storage_op_success_matches
    {ctx : Context} {op : SupplyStorageOp}
    (ran : runStorageOp ctx before op start cache = (.ok (after, next), charged)) :
    op.apply ctx.ledger before = .ok after := by
  rcases step : runStorageImport ctx before cache op start with ⟨result, reached⟩
  cases result with
  | error err => simp [runStorageOp, step, Except.bind] at ran
  | ok accepted =>
    have done : ((op.apply ctx.ledger before).map fun store => (store, accepted)).mapError GuestStorage.errorTrap =
        .ok (after, next) := by
      simpa [runStorageOp, step, Except.bind] using congrArg Prod.fst ran
    have value := PoolSupplyHost.exceptUnmap done
    cases typed : op.apply ctx.ledger before with
    | error err => simp [typed, Except.map] at value
    | ok got =>
      have same : got = after ∧ accepted = next := by simpa [typed, Except.map] using value
      exact congrArg Except.ok same.1

/-- Replay the source-derived writeback operations over the reached typed
store, threading the decoded cache and meter together. -/
def runCachedStorageOps (ctx : Context) (store : GuestLedger.Store) (meter : Budget.Meter)
    (cache : PoolDecodedCache) : List SupplyStorageOp → Except Trap (GuestLedger.Store × PoolDecodedCache) × Budget.Meter
  | [] => (.ok (store, cache), meter)
  | op :: rest =>
    match runStorageOp ctx store op meter cache with
    | (.error failure, charged) => (.error failure, charged)
    | (.ok (next, cache), charged) => runCachedStorageOps ctx next charged cache rest

def runStorageOps (ctx : Context) (store : GuestLedger.Store) (meter : Budget.Meter) (ops : List SupplyStorageOp)
    (cache : PoolDecodedCache := fun _ => none) : Except Trap GuestLedger.Store × Budget.Meter :=
  let (result, reached) := runCachedStorageOps ctx store meter cache ops
  (result.map Prod.fst, reached)

private theorem storage_ops_success_matches
    (ran : runCachedStorageOps ctx before start cache ops = (.ok (after, next), charged)) :
    ops.foldlM (SupplyStorageOp.apply ctx.ledger) before = .ok after := by
  induction ops generalizing before start cache with
  | nil => cases ran; rfl
  | cons op rest ih =>
    simp only [runCachedStorageOps, List.foldlM_cons] at ran ⊢
    rcases step : runStorageOp ctx before op start cache with ⟨result, reached⟩
    rw [step] at ran
    cases result with
    | error err => cases ran
    | ok moved =>
      obtain ⟨changed, observed⟩ := moved
      have typed := storage_op_success_matches step
      simpa only [typed, Bind.bind, Except.bind] using ih ran

/-- If the staged Controller storage imports succeed, their typed updates
are precisely those in the original Controller finalizer. -/
theorem supply_storage_success_matches_writeback
    (staged : stageSupplyWriteback ctx.ledger address addressId env admitted writeback loadMarkets state entries returned =
      .ok pending)
    (accepted : runStorageOps ctx pending.storageBefore start pending.storageOps cache = (.ok committed, charged)) :
    committed = GuestLedger.commitStorageFrame pending.state.store := by
  rcases reached : runCachedStorageOps ctx pending.storageBefore start cache pending.storageOps with ⟨result, meter⟩
  cases result with
  | error err => simp [runStorageOps, reached, Except.map] at accepted
  | ok after =>
    obtain ⟨store, cache⟩ := after
    simp only [runStorageOps, reached, Except.map] at accepted
    cases accepted
    exact Except.ok.inj ((storage_ops_success_matches reached).symm.trans (staged_supply_storage_ops staged))

/-- A reached failure skips every later operation in the writeback plan. -/
theorem storage_ops_stops_at_failure
    (earlierRun : runCachedStorageOps ctx before start cache earlier = (.ok (reached, observed), meter))
    (denied : runStorageOp ctx reached op meter observed = (.error error, charged)) :
    runCachedStorageOps ctx before start cache (earlier ++ op :: later) = (.error error, charged) := by
  induction earlier generalizing before start cache with
  | nil =>
    cases earlierRun
    simp [runCachedStorageOps, denied]
  | cons first rest ih =>
    simp only [runCachedStorageOps] at earlierRun
    simp only [List.cons_append, runCachedStorageOps]
    rcases step : runStorageOp ctx before first start cache with ⟨outcome, next⟩
    rw [step] at earlierRun
    cases outcome with
    | error err => cases earlierRun
    | ok store => obtain ⟨_, _⟩ := store; exact ih earlierRun

end LendingVerification.NativeControllerStorage
