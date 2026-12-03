import NativeControllerSupply
import Audit

open Aeneas.Std pool_aeneas SorobanLean.Host SorobanLean.Host.Budget
open NativeStorageProtocol28.NativeStorageHas
open LendingVerification.PoolSupplyHost LendingVerification.NativeSupplyStorage
open LendingVerification.NativePoolSupplyAccounting

#check LendingVerification.NativeControllerSupply.metered_isolation_replays_generated_guard
#check LendingVerification.NativeControllerSupply.sdk_supply_low_decimal_agrees_and_rolls_back
#check LendingVerification.NativeControllerSupply.public_low_decimal_isolation_rolls_back
#check LendingVerification.NativeControllerSupply.accepted_sdk_public_mints_from_stored_accounting
#check LendingVerification.NativeControllerSupply.sdk_supply_pool_batch_event_append_rolls_back
#check LendingVerification.NativePoolSupplyAccounting.batch_event_append_charge_failure_rolls_back
#check LendingVerification.ControllerSupplyHost.supply_writeback_preserves_contract_position_keys
#check LendingVerification.ControllerSupplyHost.supply_writeback_feeds_contract_position_keys
#check LendingVerification.ControllerSupplyHost.loaded_supply_positions_come_from_storage
#check LendingVerification.ControllerSupplyHost.supply_writeback_preserves_stored_sole_position_contract
#check LendingVerification.NativePoolSupplyAccounting.admitted_pool_store_keeps_other_contract
#check LendingVerification.NativePoolSupplyAccounting.loaded_market_keys_declared
#check LendingVerification.NativePoolSupplyAccounting.cold_pool_market_read_certifies_envelope
#check LendingVerification.NativePoolSupplyAccounting.market_load_certifies_entry_encodings
#check LendingVerification.NativePoolSupplyAccounting.accepted_batch_certifies_entry_encodings
#check LendingVerification.NativeSupplyStorage.successful_pool_read_selects_declared_row
#check LendingVerification.NativeSupplyStorage.decoded_contract_key_preserves_canonical_comparison
#check LendingVerification.NativeSupplyStorage.verified_pool_row_identity
#check LendingVerification.NativeSupplyStorage.successful_pool_read_preserves_key_identity
#check LendingVerification.NativeSupplyStorage.cold_pool_read_checks_original_row_identity
#check LendingVerification.NativeSupplyStorage.cold_pool_read_certifies_original_envelope
#check LendingVerification.NativeControllerSupply.sdk_supply_controller_event_append_rolls_back
#check LendingVerification.NativeControllerSupply.sdk_supply_controller_storage_or_event_rolls_back
#check LendingVerification.NativeControllerSupply.sdk_supply_tracked_reads_or_writeback_rolls_back
#check LendingVerification.NativeControllerSupply.open_account_tracking_reads_projects
#check LendingVerification.ControllerSupplyHost.existing_supply_malformed_metadata_precedes_owner_lookup
#check LendingVerification.ControllerSupplyHost.supply_spoke_mismatch_agrees_with_aeneas
#check LendingVerification.ControllerSupplyHost.loaded_supply_matches_extracted_account
#check LendingVerification.ControllerSupplyHost.supply_and_repay_missing_account_meta
#check LendingVerification.ControllerSupplyHost.supply_and_repay_unresolved_account_owner
#check LendingVerification.NativeControllerSupply.sdk_supply_tracked_missing_meta_rolls_back
#check LendingVerification.NativeControllerSupply.metered_nft_owner_renewal_budget_failure
#check LendingVerification.NativeControllerSupply.sdk_supply_tracked_nft_owner_budget_failure_rolls_back
#check LendingVerification.NativeControllerSupply.sdk_supply_tracked_spoke_mismatch_rolls_back
#check LendingVerification.ControllerSupplyHost.observed_supply_owner_skips_delegate_reads
#check LendingVerification.ControllerSupplyHost.stale_manager_grant_cannot_extend_supply
#check LendingVerification.NativeControllerSupply.stage_supply_tracking_reads_projects
#check LendingVerification.NativeControllerSupply.finalize_supply_tracking_reads_projects
#check LendingVerification.NativeControllerSupply.accepted_sdk_public_tracking_uses_measured_receipts
#check LendingVerification.ControllerSupplyHost.supply_usage_noop_observation_matches
#check LendingVerification.ControllerSupplyHost.supply_account_noop_observation_matches
#check LendingVerification.NativeControllerStorage.storage_read_caches_present
#check LendingVerification.NativeControllerStorage.storage_read_renewal_failure
#check LendingVerification.NativeControllerStorage.storage_read_missing_skips_renewal
#check LendingVerification.NativeControllerStorage.storage_read_rejected_decoder_skips_renewal
#check LendingVerification.NativeControllerStorage.cached_put_starts_replacement_after_lookup
#check LendingVerification.NativeControllerStorage.warm_put_replacement_failure
#check LendingVerification.NativeControllerStorage.put_key_conversion_failure
#check LendingVerification.NativeControllerStorage.fresh_put_value_conversion_failure
#check LendingVerification.NativeControllerStorage.conversion_stops_at_failed_charge
#check LendingVerification.NativeControllerStorage.supply_storage_success_matches_writeback
#check LendingVerification.NativeControllerStorage.storage_ops_stops_at_failure
#assert_standard_axioms NativeControllerStorage
#assert_standard_axioms NativeSupplyStorage
#assert_standard_axioms NativePoolSupplyAccounting
#assert_standard_axioms NativeControllerSupply

namespace NativePoolSupplyAccountingCheck

private def ledger : GuestLedger.Context :=
  { storage := ⟨0, fun _ => some .readWrite, 52, 55⟩, time := ⟨50, 5050⟩, source := 0 }

private def market : Key := ⟨7#u32, 4⟩
private def address (asset : Nat) : RuntimeVal := .contractAddress (BitVec.ofNat 256 asset)
private def addressId : RuntimeVal → Option Nat
  | .contractAddress id => some id.toNat
  | _ => none

example (value : RuntimeVal) (id : Nat) (decoded : addressId value = some id) :
    value = address id := by
  cases value <;> simp [addressId, address] at decoded ⊢
  subst id
  simp

example (key : controller_aeneas.types.HubAssetKey) (bounded : key.asset < 2 ^ 256) :
    LendingVerification.ControllerSupplyMarkets.decodeIsolationKey address addressId
      (LendingVerification.ControllerSupplyHost.positionKey address ⟨key.hub_id, key.asset⟩).value =
        .ok ⟨key.hub_id, key.asset⟩ := by
  apply LendingVerification.ControllerSupplyMarkets.decode_source_isolation_market
  simpa [address, addressId] using bounded

private def paramsFor (decimals : U32) := marketParamsVal address
  ⟨0#i128, 0#i128, 0#i128, 0#i128, 0#i128, 0#i128, 0#i128, 0#i128, 0#u32, false, 0#u32, 4, decimals⟩

private def params := paramsFor 7#u32

private def marketState (cash : I128) :=
  let ray := 1000000000000000000000000000#i128
  stateVal (⟨0#i128, 0#i128, 0#i128, ray, ray, 50000#u64, cash⟩ : types.pool.PoolStateRaw)

private def paramsSlot := paramsKey address market
private def stateSlot := marketKey address market
private def contract : MapLookup.ContractId :=
  Aeneas.Std.Array.from (List.replicate 32 (⟨66⟩ : U8)) (by decide)

private def nativeKey (key : RuntimeVal) :=
  Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent

private def row (key value : RuntimeVal) :=
  let envelope := ContractDataXdr.freshPersistent ⟨Array.replicate 32 66⟩ key
  (nativeKey key, some (envelope.withValue value, some (100#u32)))

private def admission (cash : I128) : StorageAdmission.Admitted :=
  ⟨#[(nativeKey paramsSlot, true), (nativeKey stateSlot, true)],
    #[row paramsSlot params, row stateSlot (marketState cash)], []⟩

private def initial (cash : I128) : CachedPoolEffects :=
  let admitted := admission cash
  let store : GuestLedger.Store := fun slot =>
    if slot = ledger.storage.slot .persistent paramsSlot then admittedPoolStorageEntry admitted contract paramsSlot
    else if slot = ledger.storage.slot .persistent stateSlot then admittedPoolStorageEntry admitted contract stateSlot
    else none
  ⟨⟨⟨store, #[]⟩, fun _ => none⟩, fun _ => none⟩

private def call (cash : I128) : Context :=
  let admitted := admission cash
  let storageEffects : StorageAdmission.Effects := ⟨fun _ _ m => (.error Bridge.internalError, m),
    fun _ => pure ()⟩
  ⟨ledger, ⟨28, 50, 50, 0, 5001⟩, address, addressId, ⟨fun _ => ⟨1, 0⟩, fun _ => ⟨0, 0⟩⟩,
    storageEffects, admitted, 5001#u32, 100, fun _ _ m => (.error Bridge.internalError, m), contract,
    ⟨fun _ _ m => (.ok (), m), fun _ _ m => (.ok (), m)⟩⟩

private def meter : Meter :=
  let dim : Dimension := ⟨1000000, 0, 0⟩
  { normal := ⟨dim, dim⟩, shadowCpu := ⟨1000000, 0⟩, shadowMemory := ⟨1000000, 0⟩ }

-- Exercise an insert, both TTL policies, and two absent account keys.
-- An exhausted final storage tail withholds the successful store.
open LendingVerification.ControllerSupplyHost in
open LendingVerification.NativeControllerStorage in
#guard (let id := 1#u64
  let spoke := 2#u32
  let usage := spokeUsageKey address spoke market
  let account := accountKey "AccountMeta" id
  let supply := supplyPositionsKey id
  let keys := [account, borrowPositionsKey id, accountKey "Delegates" id, usage, supply]
  let admitted : StorageAdmission.Admitted :=
    ⟨(keys.map fun key => (nativeKey key, true)).toArray,
      (keys.map fun key => if key == account then row key .void else (nativeKey key, none)).toArray, []⟩
  let before : GuestLedger.Store := fun slot =>
    if slot = ledger.storage.slot .persistent account then some ⟨.void, some 100⟩ else none
  let inputs : List (Key × controller_aeneas.types.SpokeUsageRaw) := [(market, ⟨13#i128, 0#i128⟩)]
  let raw : controller_aeneas.types.AccountPositionRaw := ⟨13#i128, 0#u32, 0#u32, 0#u32, 0#u32⟩
  let positions := [(positionKey address market, ⟨supplyPositionVal raw, none⟩)]
  let ops := supplyStorageOps address id spoke inputs positions
  let source := call 27#i128
  let costs : Schedule := ⟨fun _ => ⟨1, 0⟩, fun _ => ⟨1, 0⟩⟩
  let ctx : LendingVerification.NativeControllerStorage.Context :=
    ⟨ledger, admitted, contract, costs, source.storageEffects, ⟨50#u32, 5001#u32⟩, 100, source.compareRemaining⟩
  match runStorageOps ctx before meter ops with
  | (.error _, _) => false
  | (.ok after, charged) =>
    let slot := ledger.storage.slot .persistent
    Storage.valueAt after (slot usage) == some (spokeUsageVal ⟨13#i128, 0#i128⟩) &&
      Storage.valueAt after (slot supply) == positionMapValue positions &&
      Storage.ttlAt after (slot usage) == some 5050 &&
      Storage.ttlAt after (slot supply) == some 5050 &&
      [false, true].all fun memoryCut =>
        let used := if memoryCut then charged.normal.memory.consumed else charged.normal.cpu.consumed
        let limited := if memoryCut then
          {meter.normal with memory := {meter.normal.memory with limit := used - 1}}
        else {meter.normal with cpu := {meter.normal.cpu with limit := used - 1}}
        match runStorageOps ctx before {meter with normal := limited} ops with
        | (.error (.hostError 7 5), reached) =>
          (if memoryCut then reached.normal.memory.consumed else reached.normal.cpu.consumed) == used
        | _ => false)

-- The real output cache of a successful get feeds a write of the same key.
-- Calibrate the meter to admit the warm write while rejecting the cold path.
open LendingVerification.NativeControllerStorage in
#guard (let key := LendingVerification.ControllerSupplyHost.supplyPositionsKey 1#u64
  let beforeValue := RuntimeVal.map [(.symbol "original".toUTF8, .u32 11)]
  let afterValue := RuntimeVal.map [(.symbol "adjusted".toUTF8, .u32 17)]
  let admitted : StorageAdmission.Admitted := ⟨#[(nativeKey key, true)], #[row key beforeValue], []⟩
  let slot := ledger.storage.slot .persistent key
  let store : GuestLedger.Store := fun observed => if observed = slot then some ⟨beforeValue, some 100⟩ else none
  let pool := call 27#i128
  let ctx : LendingVerification.NativeControllerStorage.Context :=
    ⟨ledger, admitted, contract, pool.costs, pool.storageEffects,
      ⟨50#u32, 5001#u32⟩, 100, pool.compareRemaining⟩
  match runStorageRead ctx store key (fun _ => none) meter with
  | (.ok (some observed, cached), atWrite) =>
    let ops := [LendingVerification.ControllerSupplyHost.SupplyStorageOp.put key afterValue]
    match runCachedStorageOps ctx store atWrite cached ops with
    | (.ok (written, next), warm) =>
      let limit := {atWrite with normal := {atWrite.normal with cpu :=
        {atWrite.normal.cpu with limit := warm.normal.cpu.consumed}}}
      observed == beforeValue && Storage.valueAt written slot == some afterValue &&
        Storage.ttlAt written slot == some 100 &&
        (next key).any (·.value == afterValue) &&
        (match runStorageOps ctx store limit ops with
         | (.error (.hostError 7 5), reached) => reached.normal.cpu.consumed > warm.normal.cpu.consumed
         | _ => false)
    | _ => false
  | _ => false)

-- Every charge in the nested fresh-entry conversion can fail before allocation.
open LendingVerification.NativeControllerStorage in
#guard (let key := LendingVerification.ControllerSupplyHost.supplyPositionsKey 1#u64
  let value := RuntimeVal.map [(key, .int128 .signed (BitVec.ofNat 128 (10^27)))]
  let costs : Schedule := ⟨fun _ => ⟨1, 0⟩, fun _ => ⟨1, 0⟩⟩
  match freshEntryCharges 100 key value with
  | none => false
  | some steps =>
    let run (limit : UInt64) (memoryCut : Bool) :=
      let normal := if memoryCut then {meter.normal with memory := {meter.normal.memory with limit}}
        else {meter.normal with cpu := {meter.normal.cpu with limit}}
      runConversionCharges costs {meter with normal} steps
    (List.range steps.length).all (fun index =>
      [false, true].all fun memoryCut =>
        match run (UInt64.ofNat index) memoryCut with
        | (.error failure, reached) =>
          failure.kind == 7 && failure.code == 5 &&
          (if memoryCut then reached.normal.memory.consumed else reached.normal.cpu.consumed) ==
            UInt64.ofNat (index + 1)
        | _ => false) &&
      match run (UInt64.ofNat steps.length) false with
      | (.ok (), reached) => reached.normal.cpu.consumed == UInt64.ofNat steps.length
      | _ => false)

-- Each event append charge can fail before the event reaches the buffer.
-- Use unit CPU charges to check every cutoff and the final successful append.
#guard (let before := (initial 27#i128).effects
  let schedule : Budget.Schedule := ⟨fun _ => ⟨1, 0⟩, fun _ => ⟨0, 0⟩⟩
  let payload := valueCeilingPayload address market
  let run (limit : UInt64) :=
    let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
    LendingVerification.NativeSupplyBudget.runContractEventAppend ledger address schedule
      before start valueCeilingTopics payload
  ([0, 1, 2, 3, 4, 5, 6, 7] : List UInt64).all (fun limit =>
    match run limit with
    | (.error (.hostError 7 5), after, reached) =>
      after.accounting.events == before.accounting.events && reached.normal.cpu.consumed == limit + 1
    | _ => false) &&
  (match run 8 with
   | (.ok (), after, reached) =>
     after.accounting.events == GuestEvents.record before.accounting.events ledger.contractId
       valueCeilingTopics payload && reached.normal.cpu.consumed == 8
   | _ => false))

-- A missing flag pays one key allocation. A present flag reaches the
-- second allocation and fails before the Host value conversion.
#guard ([false, true].all fun present =>
  let key := LendingVerification.ControllerSupplyHost.sessionFlagKey "FlashLoanOngoing"
  let slot := Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Temporary
  let view : PersistentTtlView :=
    ⟨#[(slot, true)], #[(slot, if present then some (ByteArray.empty, some 100#u32) else none)]⟩
  let ctx := call 27#i128
  let schedule : Budget.Schedule :=
    ⟨fun cost => ⟨if cost == KeyAllocationMir.kind then 10 else 0, 0⟩, fun _ => ⟨0, 0⟩⟩
  let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit := 15}}}
  let (result, charged) := runTemporaryBoolRead schedule ctx.storageEffects view ctx.depth
    (fun _ _ m => (.ok .eq, m)) contract key (fun _ m => (.error .unreachable, m)) start
  (match present, result with
    | false, .ok false | true, .error (.hostError 7 5) => true
    | _, _ => false) &&
    charged.normal.cpu.consumed == (if present then 20 else 10))

-- A cold scan, warm miss, and warm get fail or complete at different
-- charge boundaries. The get reuses the warmed map.
#guard (let key := LendingVerification.ControllerSupplyHost.sessionFlagKey "Paused"
  let rows : InstanceRows := #[(key, .bool true)]
  let compareKey : InstanceComparison := fun _ _ m => (.ok .eq, m)
  let schedule : Budget.Schedule :=
    ⟨fun cost => ⟨if cost == MapLookupMir.kind then 10 else 0, 0⟩, fun _ => ⟨0, 0⟩⟩
  let run (cache : Option InstanceRows) (limit : UInt64) :=
    let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
    runInstanceBoolRead schedule compareKey (fun m => (.ok rows, m)) cache key start
  match run none 5, run (some #[]) 15, run (some rows) 25, run none 50 with
  | (.error (.hostError 7 5), cold), (.ok false, absent),
    (.error (.hostError 7 5), second), (.ok true, warm) =>
    cold.normal.cpu.consumed == 10 && absent.normal.cpu.consumed == 10 &&
    second.normal.cpu.consumed == 30 && warm.normal.cpu.consumed == 50
  | _, _, _, _ => false)

-- A stored map charges its container, allocation, and copy before the
-- first key conversion. Absent XDR storage skips all three.
#guard (let schedule : Budget.Schedule :=
    ⟨fun cost => ⟨if cost == KeyAllocationMir.kind then 15 else 10, 0⟩, fun _ => ⟨0, 0⟩⟩
  let convert (value : Bool) (start : Meter) : Except Code.host.error.HostError RuntimeVal × Meter :=
    if value then (.ok (.bool true), start) else (.error ⟨8, 2⟩, start)
  let run (entries : Option (List (Bool × Bool))) (limit : UInt64) :=
    let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
    convertInstanceScVals schedule convert entries start
  let exhausted := [5, 20, 30].zip [10, 25, 35]
  exhausted.all (fun (limit, consumed) =>
    match run (some [(false, true)]) limit with
    | (.error error, charged) => error.kind == 7 && error.code == 5 && charged.normal.cpu.consumed == consumed
    | _ => false) &&
  (match run none 0, run (some []) 35, run (some [(false, true)]) 35 with
    | (.ok _, absent), (.ok _, empty), (.error error, rejected) =>
      absent.normal.cpu.consumed == 0 && empty.normal.cpu.consumed == 35 &&
      error.kind == 8 && error.code == 2 && rejected.normal.cpu.consumed == 35
    | _, _, _ => false))

-- A small symbol needs no object allocation. Its enclosing vector
-- reserves capacity before checking the child depth, and allocates its
-- Host object only after the child has converted.
#guard (let key := LendingVerification.ControllerSupplyHost.sessionFlagKey "Paused"
  let schedule : Budget.Schedule :=
    ⟨fun cost => ⟨if cost == KeyAllocationMir.kind then 15 else 10, 0⟩, fun _ => ⟨0, 0⟩⟩
  let run depth value (limit : UInt64) :=
    let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
    convertInstanceHostVal schedule (.ok ()) (fun _ _ m => (.error ⟨7, 0⟩, m)) depth value start
  let exhausted := [5, 20, 30, 40].zip [10, 25, 35, 50]
  exhausted.all (fun (limit, consumed) =>
    match run 2 key limit with
    | (.error error, charged) => error.kind == 7 && error.code == 5 && charged.normal.cpu.consumed == consumed
    | _ => false) &&
  (match run 2 key 50, run 1 key 50, run 1 (.bool true) 0 with
    | (.ok converted, accepted), (.error error, rejected), (.ok (.bool true), inlineBool) =>
      decide (converted = key) && accepted.normal.cpu.consumed == 50 &&
      error.kind == 8 && error.code == 7 && rejected.normal.cpu.consumed == 35 &&
      inlineBool.normal.cpu.consumed == 0
    | _, _, _ => false))

-- The SDK enum tuple reads one packed symbol from guest memory. A
-- range error occurs before the copy charge or Host object allocation.
#guard (match SymbolCodec.encodeSmall "Paused".toUTF8 with
  | .error _ => false
  | .ok word =>
    let bytes := (SorobanLean.Wasm.Memory.disassembleLE word.toNat 8).toArray
    let schedule : Budget.Schedule :=
      ⟨fun cost => ⟨if cost == KeyAllocationMir.kind then 15 else 10, 0⟩, fun _ => ⟨0, 0⟩⟩
    let run (position : BitVec 32) (limit : UInt64) :=
      let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
      buildSdkSingletonKey schedule ⟨.ok (), position, .ok bytes, fun _ => .error ⟨8, 2⟩, .ok ()⟩ start
    let exhausted := [5, 20, 30, 40, 50, 60].zip [10, 25, 35, 45, 55, 70]
    exhausted.all (fun (limit, consumed) =>
      match run 0 limit with
      | (.error error, charged) => error.kind == 7 && error.code == 5 && charged.normal.cpu.consumed == consumed
      | _ => false) &&
    (match run 0 70, run 1 70, run (BitVec.ofNat 32 (2^32 - 7)) 70 with
      | (.ok key, accepted), (.error bounds, rejected), (.error overflow, wrapped) =>
        decide (key = LendingVerification.ControllerSupplyHost.sessionFlagKey "Paused") &&
        accepted.normal.cpu.consumed == 70 &&
        bounds.kind == 1 && bounds.code == 1 && rejected.normal.cpu.consumed == 45 &&
        overflow.kind == 8 && overflow.code == 0 && wrapped.normal.cpu.consumed == 45
      | _, _, _ => false))

-- The actual singleton-key cases include inline and object symbols.
-- A warm map can finish presence and then exhaust budget comparing get.
#guard (let enumKey := LendingVerification.ControllerSupplyHost.sessionFlagKey
  let pause := enumKey "Paused"
  let price := enumKey "PriceAggregator"
  let swap := enumKey "SwapAggregator"
  let schedule : Budget.Schedule :=
    ⟨fun cost => ⟨if cost == NativeBudget.Bridge.costType .VisitObject then 15
      else if cost == MapLookupMir.compareKind then 20 else 10, 0⟩, fun _ => ⟨0, 0⟩⟩
  let start (limit : UInt64) := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
  let cmp depth := compareDistinctInstanceKeys schedule depth (fun _ => .ok ())
    (fun _ _ m => (.error Bridge.internalError, m))
  let exhausted := [14, 29, 44, 59, 69, 89, 104, 124].zip [15, 30, 45, 60, 70, 90, 105, 125]
  exhausted.all (fun (limit, consumed) =>
    match cmp 1 pause price (start limit) with
    | (.error error, charged) => error.kind == 7 && error.code == 5 && charged.normal.cpu.consumed == consumed
    | _ => false) &&
  (match cmp 1 pause price (start 125), cmp 1 price swap (start 120),
      runInstanceBoolRead schedule (cmp 1) (fun m => (.error Bridge.internalError, m))
        (some #[(pause, .bool true)]) pause (start 195) with
    | (.ok .gt, mixed), (.error nested, long), (.error (.hostError 7 5), get) =>
      mixed.normal.cpu.consumed == 125 && nested.kind == 2 && nested.code == 5 &&
      long.normal.cpu.consumed == 120 && get.normal.cpu.consumed == 210
    | _, _, _ => false))

-- The cold scan admits strict order and rejects both equality and
-- descending order before the first binary search.
#guard (let enumKey := LendingVerification.ControllerSupplyHost.sessionFlagKey
  let admin := enumKey "Admin"
  let pause := enumKey "Paused"
  let price := enumKey "PriceAggregator"
  let schedule : Budget.Schedule := ⟨fun _ => ⟨1, 0⟩, fun _ => ⟨0, 0⟩⟩
  let cmp := compareDistinctInstanceKeys schedule 2 (fun _ => .ok ())
    (fun _ _ m => (.error Bridge.internalError, m))
  let run (rows : InstanceRows) := runInstanceBoolRead schedule cmp
    (fun m => (.ok rows, m)) none pause meter
  match run #[(admin, .void), (pause, .bool true), (price, .void)],
      run #[(admin, .void), (pause, .bool true), (pause, .bool true)],
      run #[(pause, .bool true), (admin, .void)] with
  | (.ok true, admitted), (.error (.hostError 4 2), duplicate), (.error (.hostError 4 2), descending) =>
    admitted.normal.cpu.consumed == 31 && duplicate.normal.cpu.consumed == 13 &&
    descending.normal.cpu.consumed == 7
  | _, _, _ => false)

-- Instance get returns a wire Val. Bool decoding accepts both inline
-- constructors, traps on other tags, and preserves a Host lookup error.
#guard (match decodeNativeInstanceFlag (.Ok ⟨Value.fromBool true⟩),
    decodeNativeInstanceFlag (.Ok ⟨Value.fromBool false⟩),
    decodeNativeInstanceFlag (.Ok ⟨Value.fromU32 1⟩), decodeNativeInstanceFlag (.Err ⟨7, 5⟩) with
  | .ok true, .ok false, .error .unreachable, .error (.hostError 7 5) => true
  | _, _, _, _ => false)

private def deposit := entryVal address (⟨⟨⟨0#i128⟩, 13#i128, market⟩⟩ : Entry)
private def successful (cash : I128) := runBatchTransaction (call cash) [deposit] (initial cash) meter

#guard (match (successful 27#i128).1 with
  | .ok [mutation] => mutation.actual_amount.val == 13 &&
      mutation.position.scaled_amount.val == 1300000000000000000000
  | _ => false)

#guard ([27#i128, 37#i128].all fun cash =>
  let after := (successful cash).2.1.accounting
  after.events.size == 1 &&
    Storage.ttlAt after.store (ledger.storage.slot .persistent paramsSlot) == some 5050 &&
    Storage.ttlAt after.store (ledger.storage.slot .persistent stateSlot) == some 5050 &&
    ((Storage.valueAt after.store (ledger.storage.slot .persistent stateSlot)).bind decodeState
      |>.any fun observed => observed.cash.val == cash.val + 13))

#guard (let admitted := admission 27#i128
  let before := (initial 27#i128).effects.accounting.store
  let after := (successful 27#i128).2.1.accounting.store
  let original := projectAdmittedPoolRead admitted ledger.storage contract before
  let updated := projectAdmittedPoolRead admitted ledger.storage contract after
  let payload (view : PersistentTtlView) (index : Nat) := view.ledger[index]?.bind Prod.snd
  ((payload original 0).map Prod.fst) == ((payload updated 0).map Prod.fst) &&
    ((payload updated 0).bind Prod.snd).any (fun dl => dl.val == 5050) &&
    (payload updated 1).any (fun stored =>
      (decodePoolPersistentRow stored.1).toOption.any (fun decoded =>
        some decoded.value == Storage.valueAt after (ledger.storage.slot .persistent stateSlot))))

private def duplicate := runBatchTransaction (call 27#i128) [deposit, deposit] (initial 27#i128) meter

#guard (match duplicate.1 with | .error (.boundary (.hostError 0 16)) => true | _ => false)
#guard Storage.valueAt duplicate.2.1.accounting.store (ledger.storage.slot .persistent stateSlot) ==
  some (marketState 27#i128)

-- Cut each metered append charge after the market write. The internal
-- failure still sees that write, and the transaction restores both rows.
#guard LendingVerification.NativeSupplyBudget.contractEventAppendCharges.length == 8
#guard ([false, true].all fun memoryCut =>
  let base := call 27#i128
  let before := initial 27#i128
  let unitCost : CostType → CostModel := fun _ => ⟨1, 0⟩
  let freeCost : CostType → CostModel := fun _ => ⟨0, 0⟩
  let costs : Budget.Schedule := if memoryCut then ⟨freeCost, unitCost⟩ else ⟨unitCost, freeCost⟩
  let ctx := {base with costs}
  let dimension (m : Meter) := if memoryCut then m.normal.memory else m.normal.cpu
  let charges := LendingVerification.NativeSupplyBudget.contractEventAppendCharges.length
  let stateKey := ledger.storage.slot .persistent stateSlot
  match runBatchTransaction ctx [deposit] before meter with
  | (.ok [_], committed, finished) =>
    committed.accounting.events.size == 1 &&
      let total := (dimension finished).consumed
      total ≥ UInt64.ofNat charges &&
      (List.range charges).all (fun n =>
        let limit := total - UInt64.ofNat charges + UInt64.ofNat n
        let lowered := {dimension meter with limit}
        let start := {meter with normal := if memoryCut then {meter.normal with memory := lowered}
          else {meter.normal with cpu := lowered}}
        let (attempted, staged, _) := (runBatch ctx [deposit]).run (before, start)
        let (outcome, restored, charged) := runBatchTransaction ctx [deposit] before start
        (match attempted, outcome with
        | .error (.boundary (.hostError 7 5)), .error (.boundary (.hostError 7 5)) => true
        | _, _ => false) &&
        ((Storage.valueAt staged.effects.accounting.store stateKey).bind decodeState
          |>.any fun observed => observed.cash.val == 40) &&
        staged.effects.accounting.events.isEmpty && restored.accounting.events.isEmpty &&
        [paramsSlot, stateSlot].all (fun key =>
          let slot := ledger.storage.slot .persistent key
          decide (restored.accounting.store slot = before.effects.accounting.store slot)) &&
        (dimension charged).consumed == limit + 1)
  | _ => false)
#guard Storage.ttlAt duplicate.2.1.accounting.store (ledger.storage.slot .persistent stateSlot) == some 100
#guard duplicate.2.1.accounting.events.isEmpty
#guard duplicate.2.2.normal.cpu.consumed > (successful 27#i128).2.2.normal.cpu.consumed

private def accountingFixture (configuration : RuntimeVal) (state : types.pool.PoolStateRaw) :
    Context × CachedPoolEffects :=
  let base := call 0#i128
  let admitted := {base.admission with ledger := #[row paramsSlot configuration, row stateSlot (stateVal state)]}
  let ctx := {base with admission := admitted}
  let store : GuestLedger.Store := fun slot =>
    if slot = ledger.storage.slot .persistent paramsSlot then admittedPoolStorageEntry admitted contract paramsSlot
    else if slot = ledger.storage.slot .persistent stateSlot then admittedPoolStorageEntry admitted contract stateSlot
    else none
  (ctx, ⟨⟨⟨store, #[]⟩, fun _ => none⟩, fun _ => none⟩)

private def rejectsSupplyAccounting (configuration : RuntimeVal) (state : types.pool.PoolStateRaw)
    (position amount : I128) (code : UInt32) : Bool :=
  let (ctx, before) := accountingFixture configuration state
  let entry := entryVal address (⟨⟨⟨position⟩, amount, market⟩⟩ : Entry)
  let (result, after, _) := runBatchTransaction ctx [entry] before meter
  (match result with | .error (.boundary (.hostError 0 observed)) => observed == code | _ => false) &&
    after.accounting.events.isEmpty &&
    [paramsSlot, stateSlot].all (fun key =>
      let slot := ledger.storage.slot .persistent key
      decide (after.accounting.store slot = before.effects.accounting.store slot))

-- A capped accrual publishes the event before the entry ceiling.
-- Cut each of its 45 Host charges by CPU and memory in the batch, then check
-- that sufficient budget reaches code 136 and also rolls back the event.
#guard LendingVerification.NativeSupplyBudget.ceilingEventCharges.length == 45
#guard ([false, true].all fun memoryCut =>
  let ray := 1000000000000000000000000000#i128
  let cap := 21267647932433653966460912964485513215#i128
  let debt := 19140883139190288569814821668036961889#i128
  let config : types.pool.MarketParamsRaw :=
    ⟨ray, 10000000000000000000000000#i128, 40000000000000000000000000#i128,
      100000000000000000000000000#i128, 800000000000000000000000000#i128,
      500000000000000000000000000#i128, 800000000000000000000000000#i128, ray,
      1000#u32, false, 0#u32, 4, 7#u32⟩
  let (base, before) := accountingFixture (marketParamsVal address config)
    ⟨cap, debt, 0#i128, ray, ray, 0#u64, cap⟩
  let unitCost : CostType → CostModel := fun _ => ⟨1, 0⟩
  let freeCost : CostType → CostModel := fun _ => ⟨0, 0⟩
  let costs : Budget.Schedule := if memoryCut then ⟨freeCost, unitCost⟩ else ⟨unitCost, freeCost⟩
  let info := {base.info with timestamp := BitVec.ofNat 64 (20 * 31556926)}
  let ctx := {base with info, costs}
  let input := [entryVal address (⟨⟨⟨0#i128⟩, 1#i128, market⟩⟩ : Entry)]
  let unchanged (after : MeteredEffects) :=
    after.accounting.events.isEmpty &&
      [paramsSlot, stateSlot].all (fun key =>
        let slot := ledger.storage.slot .persistent key
        decide (after.accounting.store slot = before.effects.accounting.store slot))
  let dimension (m : Meter) := if memoryCut then m.normal.memory else m.normal.cpu
  match (runBatch ctx input).run (before, meter), runBatchTransaction ctx input before meter with
  | (.error (.boundary (.hostError 0 136)), attempted, reached),
      (.error (.boundary (.hostError 0 136)), restored, _) =>
    let consumed := (dimension reached).consumed
    let charges := LendingVerification.NativeSupplyBudget.ceilingEventCharges.length
    let chargeCount := UInt64.ofNat charges
    consumed ≥ chargeCount &&
      attempted.effects.accounting.events ==
        GuestEvents.record #[] ledger.contractId valueCeilingTopics (valueCeilingPayload address market) &&
      unchanged restored &&
      (List.range charges).all (fun n =>
        let limit := consumed - chargeCount + UInt64.ofNat n
        let lowered := {dimension meter with limit}
        let start := {meter with normal := if memoryCut then {meter.normal with memory := lowered}
          else {meter.normal with cpu := lowered}}
        match runBatchTransaction ctx input before start with
        | (.error (.boundary (.hostError 7 5)), after, charged) =>
          unchanged after && (dimension charged).consumed == limit + 1
        | _ => false)
  | _, _ => false)

-- Each raw fixture runs through the metered decoder and shares an abstract
-- assertion failure with the others, but reports its own contract error.
#guard rejectsSupplyAccounting (paramsFor 27#u32)
  ⟨0#i128, 0#i128, 0#i128, 1000000000000000000000000000#i128,
    3000000000000000000000000000#i128, 50000#u64, 0#i128⟩ 0#i128 1#i128 51
#guard rejectsSupplyAccounting params
  ⟨1000000000000000000000000000000#i128, 0#i128, 0#i128, 1000000000000000000000000000#i128,
    1000000000000000000000001#i128, 50000#u64, 0#i128⟩ 0#i128 13#i128 123

-- Each checked addition is reached independently. The final row checks
-- that the market ceiling precedes the cash overflow.
#guard (let max := 170141183460469231731687303715884105727#i128
  let ray := 1000000000000000000000000000#i128
  let state : types.pool.PoolStateRaw := ⟨0#i128, 0#i128, 0#i128, ray, ray, 50000#u64, 0#i128⟩
  let fullCash := {state with cash := max}
  rejectsSupplyAccounting params state max 1#i128 33 &&
    rejectsSupplyAccounting params {fullCash with supplied := max} 0#i128 1#i128 33 &&
    rejectsSupplyAccounting params fullCash 0#i128 1#i128 33 &&
    rejectsSupplyAccounting params fullCash 0#i128 212676479324336540#i128 136)

-- The second leg of a repeated market sees the reached first write and
-- hits the entry ceiling before the batch can reject a duplicate.
#guard (let before := initial 27#i128
  let ctx := call 27#i128
  let first := entryVal address (⟨⟨⟨0#i128⟩, 212676479324336539#i128, market⟩⟩ : Entry)
  let second := entryVal address (⟨⟨⟨0#i128⟩, 1#i128, market⟩⟩ : Entry)
  let (result, after, charged) := runBatchTransaction ctx [first, second] before meter
  let (attempted, reached, finalCharge) := (runBatch ctx [first, second]).run (before, meter)
  let stateKey := ledger.storage.slot .persistent stateSlot
  let firstWrite := (Storage.valueAt reached.effects.accounting.store stateKey).bind decodeState
  (match result, attempted with
    | .error (.boundary (.hostError 0 136)), .error (.boundary (.hostError 0 136)) => true
    | _, _ => false) &&
    firstWrite.any (fun row => row.cash.val == 212676479324336566) &&
    Storage.valueAt after.accounting.store stateKey == some (marketState 27#i128) &&
    Storage.ttlAt after.accounting.store stateKey == some 100 &&
    after.accounting.events.isEmpty && charged.meterCount == finalCharge.meterCount)

private def exhausted :=
  let limit := (successful 27#i128).2.2.normal.cpu.consumed - 1
  let limited := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
  runBatchTransaction (call 27#i128) [deposit] (initial 27#i128) limited

#guard (match exhausted.1 with | .error (.boundary (.hostError 7 5)) => true | _ => false)
#guard Storage.valueAt exhausted.2.1.accounting.store (ledger.storage.slot .persistent stateSlot) ==
  some (marketState 27#i128)
#guard Storage.ttlAt exhausted.2.1.accounting.store (ledger.storage.slot .persistent stateSlot) == some 100
#guard exhausted.2.1.accounting.events.isEmpty
#guard exhausted.2.2.normal.cpu.consumed == (successful 27#i128).2.2.normal.cpu.consumed

-- Isolate allocation costs and cut each market TTL renewal after both
-- decoders have succeeded. A cut at State retains the staged Params
-- deadline internally, but the batch transaction restores both rows.
#guard (let before := initial 27#i128
  let base := call 27#i128
  let ctx := {base with costs :=
    ⟨fun kind => ⟨if kind == KeyAllocationMir.kind then 10 else 0, 0⟩, fun _ => ⟨0, 0⟩⟩}
  match (loadMarket ctx market).run (before, meter) with
  | (.error _, _) => false
  | (.ok _, _, loaded) =>
    let paramsCost := (marketRenewalReceipt ctx paramsSlot (before, meter)).meter.normal.cpu.consumed
    let stateCost := (marketRenewalReceipt ctx stateSlot (before, meter)).meter.normal.cpu.consumed
    let readsCost := loaded.normal.cpu.consumed - paramsCost - stateCost
    [false, true].all fun renewParams =>
      let limit := readsCost + (if renewParams then paramsCost else 0)
      let cutoff := limit + 10
      let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
      let (failed, reached, charged) := (runBatch ctx [deposit]).run (before, start)
      let (rolledBack, restored, retained) := runBatchTransaction ctx [deposit] before start
      (match failed, rolledBack with
        | .error (.boundary (.hostError 7 5)), .error (.boundary (.hostError 7 5)) => true
        | _, _ => false) &&
      [paramsSlot, stateSlot].all (fun key => (reached.cache key).isSome) &&
      Storage.ttlAt reached.effects.accounting.store (ledger.storage.slot .persistent paramsSlot) ==
        some (if renewParams then 5050 else 100) &&
      Storage.ttlAt reached.effects.accounting.store (ledger.storage.slot .persistent stateSlot) == some 100 &&
      charged.normal.cpu.consumed == cutoff && retained.normal.cpu.consumed == cutoff &&
      retained.meterCount == charged.meterCount &&
      restored.accounting.events.isEmpty &&
      [paramsSlot, stateSlot].all (fun key =>
        let slot := ledger.storage.slot .persistent key
        decide (restored.accounting.store slot = before.effects.accounting.store slot)))

private def secondMarket : Key := {market with hub_id := 8#u32}

private def twoMarketInputs : Context × CachedPoolEffects × List RuntimeVal :=
  let context := call 27#i128
  let secondParams := paramsKey address secondMarket
  let secondState := marketKey address secondMarket
  let initialState := initial 27#i128
  let store : GuestLedger.Store := fun slot =>
    if slot = ledger.storage.slot .persistent secondParams then some ⟨params, some 200⟩
    else if slot = ledger.storage.slot .persistent secondState then some ⟨marketState 70#i128, some 200⟩
    else initialState.effects.accounting.store slot
  let before := {initialState with effects := {initialState.effects with accounting :=
    {initialState.effects.accounting with store}}}
  let footprint := #[(nativeKey paramsSlot, true), (nativeKey secondParams, true),
    (nativeKey stateSlot, true), (nativeKey secondState, true)]
  let rows := #[row paramsSlot params, row secondParams params, row stateSlot (marketState 27#i128),
    row secondState (marketState 70#i128)]
  let secondDeposit := entryVal address (⟨⟨⟨0#i128⟩, 11#i128, secondMarket⟩⟩ : Entry)
  ({context with admission := ⟨footprint, rows, []⟩}, before, [deposit, secondDeposit])

private def twoMarkets :=
  let (ctx, before, batch) := twoMarketInputs
  (runBatch ctx batch).run (before, meter)

#guard (match twoMarkets.1 with
  | .ok [first, second] => first.result.1.actual_amount.val == 13 && second.result.1.actual_amount.val == 11
  | _ => false)
#guard (let after := twoMarkets.2.1.effects.accounting
  let cash (key : RuntimeVal) := (Storage.valueAt after.store (ledger.storage.slot .persistent key)).bind
    (fun value => (decodeState value).map (fun state => state.cash.val))
  cash stateSlot == some 40 && cash (marketKey address secondMarket) == some 81 && after.events.size == 1)
#guard ([paramsSlot, stateSlot, paramsKey address secondMarket, marketKey address secondMarket].all fun key =>
  let after := twoMarkets.2.1
  (after.cache key).any (fun row =>
    Storage.valueAt after.effects.accounting.store (ledger.storage.slot .persistent key) == some row.value))

-- A late position-share overflow rolls back a successful first leg and
-- rejects before a malformed later SDK entry.
#guard (let (ctx, before, batch) := twoMarketInputs
  let max := 170141183460469231731687303715884105727#i128
  let second := entryVal address (⟨⟨⟨max⟩, 11#i128, secondMarket⟩⟩ : Entry)
  let values := batch.take 1 ++ [second, .void]
  let (failed, reached, charged) := (runBatch ctx values).run (before, meter)
  let (rolledBack, restored, retained) := runBatchTransaction ctx values before meter
  let slot := ledger.storage.slot .persistent
  let firstWrite := (Storage.valueAt reached.effects.accounting.store (slot stateSlot)).bind decodeState
  (match failed, rolledBack with
    | .error (.boundary (.hostError 0 33)), .error (.boundary (.hostError 0 33)) => true
    | _, _ => false) &&
  firstWrite.any (fun row => row.cash.val == 40) &&
  restored.accounting.events.isEmpty && retained.meterCount == charged.meterCount &&
  [paramsSlot, stateSlot, paramsKey address secondMarket, marketKey address secondMarket].all (fun key =>
    decide (restored.accounting.store (slot key) = before.effects.accounting.store (slot key))))

-- The final write charge fails after market one commits and market two
-- renews both TTLs. The transaction restores the initial stores and events.
#guard (let (ctx, before, batch) := twoMarketInputs
  let (_, appendMeter) := runSupplyHostTrace ctx.ledger ctx.address ctx.costs before.effects meter
    LendingVerification.NativeSupplyBudget.contractEventAppendCharges
  let appendCost := appendMeter.normal.cpu.consumed - meter.normal.cpu.consumed
  let cost := twoMarkets.2.2.normal.cpu.consumed - appendCost
  let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit := cost - 1}}}
  let (failed, reached, charged) := (runBatch ctx batch).run (before, start)
  let (rolledBack, restored, retained) := runBatchTransaction ctx batch before start
  let paramsTwo := paramsKey address secondMarket
  let stateTwo := marketKey address secondMarket
  let slot := ledger.storage.slot .persistent
  let cash (key : RuntimeVal) :=
    (Storage.valueAt reached.effects.accounting.store (slot key)).bind
      fun value => (decodeState value).map (fun row => row.cash.val)
  (match failed, rolledBack with
    | .error (.boundary (.hostError 7 5)), .error (.boundary (.hostError 7 5)) => true
    | _, _ => false) &&
  cash stateSlot == some 40 && cash stateTwo == some 70 &&
  Storage.ttlAt reached.effects.accounting.store (slot paramsTwo) == some 5050 &&
  Storage.ttlAt reached.effects.accounting.store (slot stateTwo) == some 5050 &&
  reached.effects.accounting.events.isEmpty && restored.accounting.events.isEmpty &&
  charged.normal.cpu.consumed == cost && retained.normal.cpu.consumed == cost &&
  [paramsSlot, stateSlot, paramsTwo, stateTwo].all (fun key =>
    decide (restored.accounting.store (slot key) = before.effects.accounting.store (slot key))))

-- Only cold XDR decoding consumes CPU in this fixture. Market one reaches
-- its write before either cut in the second market.
#guard ([200, 300].all fun limit : UInt64 =>
  let (ctx, before, batch) := twoMarketInputs
  let ctx := {ctx with costs :=
    ⟨fun kind => ⟨if kind == LazyEntryMir.deserKind then 100 else 0, 0⟩, fun _ => ⟨0, 0⟩⟩}
  let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
  let (failed, reached, charged) := (runBatch ctx batch).run (before, start)
  let (rejected, restored, retained) := runBatchTransaction ctx batch before start
  let firstState := ledger.storage.slot .persistent stateSlot
  let laterParams := paramsKey address secondMarket
  let laterState := marketKey address secondMarket
  let firstCash := (Storage.valueAt reached.effects.accounting.store firstState).bind decodeState
  (match failed, rejected with
    | .error (.boundary (.hostError 7 5)), .error (.boundary (.hostError 7 5)) => true
    | _, _ => false) &&
  charged.normal.cpu.consumed == limit + 100 &&
    retained.normal.cpu.consumed == charged.normal.cpu.consumed &&
    firstCash.any (fun row => row.cash.val == 40) &&
    Storage.ttlAt reached.effects.accounting.store firstState == some 5050 &&
    (reached.cache laterParams).isSome == (limit == 300) &&
    (reached.cache laterState).isNone &&
    [paramsSlot, stateSlot, laterParams, laterState].all (fun key =>
      let slot := ledger.storage.slot .persistent key
      decide (restored.accounting.store slot = before.effects.accounting.store slot)) &&
    restored.accounting.events.isEmpty)

private def token : GuestLedger.Context :=
  { ledger with storage := {ledger.storage with currentContract := 4} }

private def controllerId : BitVec 256 := 9

private def poolCallContext : Context :=
  { call 27#i128 with ledger := {ledger with ttlContext := ⟨(), fun _ => some .readWrite, 52, 55⟩} }

private def tokenContext : GuestLedger.Context :=
  { token with ttlContext := poolCallContext.ledger.ttlContext }

private def tokenRegistry (id : BitVec 256) : Option GuestLedger.Context :=
  if id = token.contractId then some tokenContext else none

private def poolAndTokenLedger : GuestLedger.State :=
  let starting := (initial 27#i128).effects.accounting.store
  let owner := ledger.storage.slot .instance (.vector [.symbol "Owner".toUTF8])
  let info := token.storage.slot .instance SacMetadata.assetKey
  let metadata := token.storage.slot .instance SacMetadata.metadataKey
  let callerBalance := token.storage.slot .persistent (SacContractBalance.key controllerId)
  let poolBalance := token.storage.slot .persistent (SacContractBalance.key ledger.contractId)
  let store : GuestLedger.Store := fun slot =>
    if slot = owner then some ⟨.contractAddress controllerId, none⟩
    else if slot = info then some ⟨SacMetadata.encodeAsset .native, none⟩
    else if slot = metadata then some ⟨SacMetadata.encodeText (SacMetadata.text .native), none⟩
    else if slot = callerBalance then some ⟨SacContractBalance.encode ⟨100, true, false⟩, some 100⟩
    else if slot = poolBalance then some ⟨SacContractBalance.encode ⟨27, true, false⟩, some 100⟩
    else starting slot
  let lifecycle : ContractTtl.State := fun slot =>
    if slot = ContractTtl.slot (.instance ledger.contractId) then some ⟨.instance (.wasm 3), some 100⟩
    else if slot = ContractTtl.slot (.code 3) then some ⟨.wasmCode, some 100⟩
    else if slot = ContractTtl.slot (.instance token.contractId) then some ⟨.instance .stellarAsset, some 100⟩
    else none
  { store := GuestLedger.startStorageFrame store
    auth := (SourceAccountAuth.State.ofGrants 0 []).pushFrame ⟨controllerId, "supply", []⟩
    objects := #[]
    contractTtl := lifecycle
    events := #[]
    prngBase := none
    prngFrame := none }

private def measuredFunding :=
  (LendingVerification.NativeControllerSupply.fundAndCall poolCallContext tokenRegistry
    StellarAsset.authorize (.contract controllerId) [] poolAndTokenLedger [⟨market, 13#i128⟩] (fun _ => none)).run meter

#guard (match measuredFunding.1 with
  | .ok call =>
    let store := GuestLedger.commitStorageFrame call.pool.state.store
    let balance := (Storage.valueAt store (token.storage.slot .persistent
      (SacContractBalance.key ledger.contractId))).bind (fun val => (SacContractBalance.decode val).toOption)
    let cash := (Storage.valueAt store (ledger.storage.slot .persistent stateSlot)).bind decodeState
    (call.entries.head?.any fun entry => entry.action.amount.val == 13) &&
      balance.any (fun row => row.amount == 40) &&
      cash.any (fun row => row.cash.val == 40) &&
      call.pool.state.events.size == 2
  | .error _ => false)

private def poolCallWithOwner (owner : Option RuntimeVal) :=
  let slot := ledger.storage.slot .instance poolOwnerKey
  let store := GuestLedger.commitStorageFrame poolAndTokenLedger.store
  let store := Storage.updateSlot store slot (owner.map fun value => ⟨value, none⟩)
  let before := {poolAndTokenLedger with store := GuestLedger.startStorageFrame store}
  (LendingVerification.NativeControllerSupply.callPool poolCallContext
    [⟨⟨⟨0#i128⟩, 13#i128, market⟩⟩] before (fun _ => none)).run meter

#guard (match (poolCallWithOwner (some (.contractAddress 12))).1 with
  | .error (.boundary (.hostError 9 6)) => true | _ => false)
#guard (match (poolCallWithOwner none).1 with
  | .error (.boundary (.hostError 0 2100)) => true | _ => false)
#guard (match (poolCallWithOwner (some (.bool true))).1 with
  | .error (.boundary .unreachable) => true | _ => false)

private def poolInstanceAdmission (storedMap : Option (List (RuntimeVal × RuntimeVal))) :
    StorageAdmission.Admitted :=
  let marker := ScValCompare.encodeKeyScVal .instanceMarker
  let key := Bridge.contractDataKey (.Contract contract) marker .Persistent
  let bytesHash := (Array.replicate 31 (0 : UInt8)).push 3
  let hash : MapLookup.ContractId :=
    Aeneas.Std.Array.from (bytesHash.toList.map fun byte => (⟨byte.toBitVec⟩ : U8)) (by decide)
  let codeKey := Code.stellar_xdr.generated.ledger_key.LedgerKey.ContractCode
    ⟨hash⟩
  let word := ScValEncode.writeU32
  let optionalMap := match storedMap with
    | none => word 0
    | some entries =>
      let encoded := ScValEncode.encode (.map entries)
      encoded.extract 4 encoded.size
  let bytes := word 50 ++ word 6 ++ word 0 ++ word 1 ++ ⟨Array.replicate 32 66⟩ ++
    marker ++ word 1 ++ word 19 ++ word 0 ++ ⟨bytesHash⟩ ++ optionalMap ++ word 0
  let admitted := poolCallContext.admission
  let footprint := (admitted.footprint.push (key, false)).push (codeKey, false)
  let ledger := (admitted.ledger.push (key, some (bytes, some (100#u32)))).push
    (codeKey, some (ByteArray.empty, some (100#u32)))
  {admitted with footprint, ledger}

#guard (admittedPoolInstanceRows (poolInstanceAdmission none) contract).toOption == some none
#guard (admittedPoolInstanceRows (poolInstanceAdmission (some [])) contract).toOption == some (some [])

-- The child uses the Owner from the admitted XDR rather than an injected
-- owner value. Cut CPU and memory through the direct-invoker auth check.
#guard ([false, true].all fun memoryCut =>
  let admission := poolInstanceAdmission (some [(poolOwnerKey, .contractAddress controllerId)])
  let unitCost : CostType → CostModel := fun _ => ⟨1, 0⟩
  let freeCost : CostType → CostModel := fun _ => ⟨0, 0⟩
  let costs : Schedule := if memoryCut then ⟨freeCost, unitCost⟩ else ⟨unitCost, freeCost⟩
  let ctx := {poolCallContext with admission, costs}
  let compareKey := compareDistinctInstanceKeys ctx.costs 4 (fun _ => .ok ())
    (fun _ _ m => (.error Bridge.internalError, m))
  let convert := convertInstanceHostVal ctx.costs (.ok ()) (fun _ _ m => (.error Bridge.internalError, m)) 4
  let gate := LendingVerification.NativeControllerSupply.readAdmittedPoolOwner ctx compareKey convert
  let entries : List Entry := [⟨⟨⟨0#i128⟩, 13#i128, market⟩⟩]
  let args := .vector (entries.map (entryVal ctx.address))
  let child := pushAuthFrame poolAndTokenLedger ⟨ctx.ledger.contractId, "supply", [args]⟩
  let (authorized, ownerMeter) := (gate child).run meter
  let (result, reached) := (LendingVerification.NativeControllerSupply.callPool ctx
    entries poolAndTokenLedger (fun _ => none) (some gate)).run meter
  let dimension (m : Meter) := if memoryCut then m.normal.memory else m.normal.cpu
  match authorized, result with
  | .ok _, .ok call =>
    let ownerCharges := 41 + 11
    call.legs.length == 1 && (dimension reached).consumed > UInt64.ofNat ownerCharges &&
      (dimension ownerMeter).consumed == UInt64.ofNat ownerCharges &&
      ((call.state.contractTtl (ContractTtl.slot (.instance ledger.contractId))).bind
        Storage.Entry.liveUntilLedger) == some 5050 &&
      ((call.state.contractTtl (ContractTtl.slot (.code 3))).bind Storage.Entry.liveUntilLedger) == some 5050 &&
      (List.range ownerCharges).all (fun n =>
        let limit := UInt64.ofNat n
        let lowered := {dimension meter with limit}
        let start := {meter with normal := if memoryCut then {meter.normal with memory := lowered}
          else {meter.normal with cpu := lowered}}
        match (LendingVerification.NativeControllerSupply.callPool ctx entries poolAndTokenLedger
          (fun _ => none) (some gate)).run start with
        | (.error (.boundary (.hostError 7 5)), charged) => (dimension charged).consumed == limit + 1
        | _ => false)
  | _, _ => false)

-- Fail each normal charge in the combined renewal, including the code
-- lookup after the instance extension. Failed calls return no typed state.
#guard ([false, true].all fun memoryCut =>
  let admission := poolInstanceAdmission (some [(poolOwnerKey, .contractAddress controllerId)])
  let unitCost : CostType → CostModel := fun _ => ⟨1, 0⟩
  let freeCost : CostType → CostModel := fun _ => ⟨0, 0⟩
  let costs : Schedule := if memoryCut then ⟨freeCost, unitCost⟩ else ⟨unitCost, freeCost⟩
  let ctx := {poolCallContext with admission, costs}
  let renewal := LendingVerification.NativeControllerSupply.renewMeteredPoolInstance ctx poolAndTokenLedger
  let dimension (m : Meter) := if memoryCut then m.normal.memory else m.normal.cpu
  match renewal.run meter with
  | (.error _, _) => false
  | (.ok after, charged) =>
    let charges := (dimension charged).consumed.toNat
    charges > 0 &&
      ((after.contractTtl (ContractTtl.slot (.instance ledger.contractId))).bind
        Storage.Entry.liveUntilLedger) == some 5050 &&
      ((after.contractTtl (ContractTtl.slot (.code 3))).bind Storage.Entry.liveUntilLedger) == some 5050 &&
      (List.range charges).all (fun n =>
        let limit := UInt64.ofNat n
        let lowered := {dimension meter with limit}
        let start := {meter with normal := if memoryCut then {meter.normal with memory := lowered}
          else {meter.normal with cpu := lowered}}
        match renewal.run start with
        | (.error (.boundary (.hostError 7 5)), reached) => (dimension reached).consumed == limit + 1
        | _ => false))

-- Deny the second Owner lookup after successful presence. The child call
-- must retain the rejected charge and stop before using the stored owner.
#guard (let costs := poolCallContext.costs
  let compareKey : InstanceComparison := fun key probe m => (.ok (ValueOrder.compareValues probe key), m)
  let rows : InstanceRows := #[(poolOwnerKey, .contractAddress controllerId)]
  let (present, paid) := lookupInstanceFlag costs compareKey poolOwnerKey rows meter
  let limit := paid.normal.cpu.consumed
  let start := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit}}}
  let gate := LendingVerification.NativeControllerSupply.readMeteredPoolOwner costs compareKey
    (fun _ m => (.ok rows, m)) (fun _ => some rows)
  let (result, reached) := (LendingVerification.NativeControllerSupply.callPool poolCallContext
    [⟨⟨⟨0#i128⟩, 13#i128, market⟩⟩] poolAndTokenLedger (fun _ => none) (some gate)).run start
  match present, result with
  | .ok (some _), .error (.boundary (.hostError 7 5)) => limit > 0 && reached.normal.cpu.consumed > limit
  | _, _ => false)

private def isolationController : GuestLedger.Context :=
  { ledger with storage := {ledger.storage with currentContract := controllerId} }

private def isolationInput (decimals : U32) :=
  let base := poolAndTokenLedger
  let pool := poolCallContext
  let admitted := { pool.admission with ledger := pool.admission.ledger.set! 0 (row paramsSlot (paramsFor decimals)) }
  let pool := { pool with admission := admitted }
  let store := GuestLedger.commitStorageFrame base.store
  let store := Storage.updateSlot store (ledger.storage.slot .persistent paramsSlot)
    (admittedPoolStorageEntry admitted contract paramsSlot)
  let store := Storage.updateSlot store
    (isolationController.storage.slot .instance (.vector [.symbol "Pool".toUTF8]))
    (some ⟨.contractAddress ledger.contractId, none⟩)
  (pool, {base with store := GuestLedger.startStorageFrame store})

private def isolationKey :=
  (LendingVerification.ControllerSupplyHost.positionKey address market).value

#guard (let (pool, before) := isolationInput 0#u32
  let (result, spent) := (LendingVerification.NativeControllerSupply.checkIsolationMarket
    isolationController pool (before, fun _ => none) isolationKey).run meter
  (match result with | .error (.boundary (.hostError 0 109)) => true | _ => false) &&
    spent.normal.cpu.consumed > 0)

#guard (let (pool, before) := isolationInput 7#u32
  let limited := {meter with normal := {meter.normal with cpu := {meter.normal.cpu with limit := 0}}}
  let (result, spent) := (LendingVerification.NativeControllerSupply.checkIsolationMarket
    isolationController pool (before, fun _ => none) isolationKey).run limited
  (match result with | .error (.boundary (.hostError 7 5)) => true | _ => false) &&
    spent.normal.cpu.consumed > 0)

#guard (let (pool, before) := isolationInput 7#u32
  let (read, spent) := (LendingVerification.NativeControllerSupply.checkIsolationMarket
    isolationController pool (before, fun _ => none) isolationKey).run meter
  match read with
  | .error _ => false
  | .ok (ready, cache) =>
    let warm := (LendingVerification.NativeControllerSupply.fundAndCall pool tokenRegistry
      StellarAsset.authorize (.contract controllerId) [] ready [⟨market, 13#i128⟩] cache).run spent
    let cold := (LendingVerification.NativeControllerSupply.fundAndCall pool tokenRegistry
      StellarAsset.authorize (.contract controllerId) [] ready [⟨market, 13#i128⟩] (fun _ => none)).run spent
    match warm.1, cold.1 with
    | .ok warmCall, .ok coldCall =>
      (cache paramsSlot).isSome && (cache stateSlot).isSome &&
        warmCall.pool.returned == coldCall.pool.returned &&
        warm.2.normal.cpu.consumed < cold.2.normal.cpu.consumed
    | _, _ => false)

-- These are the argument shapes and addresses serialized in the linked
-- native HostFunction test. They exercise XDR and the SDK argument boundary.
private def repeatedId (byte : UInt8) : BitVec 256 :=
  BitVec.ofNat 256 (Int256Codec.bigEndianNat ⟨Array.replicate 32 byte⟩)

private def supplyPayments : List RuntimeVal := [.vector [.u32 7, .int128 .signed 11]]

private def supplyInvocation : ByteArray :=
  InvokeContractXdr.encode (repeatedId 71) "supply".toUTF8
    [.address (repeatedId 7), .u64 (2 ^ 60), .u32 3, .vector supplyPayments]

private def nativeSupplyArgs : LendingVerification.NativeControllerSupply.NativeSupplyArguments :=
  let absolute := NativeDispatchArguments.absoluteReference
  ⟨[absolute 1 77, absolute 2 64, Value.fromU32 3, absolute 3 75],
    #[.bytes "previous".toUTF8, .scalar (.address (repeatedId 7)), .scalar (.u64 (2 ^ 60)),
      .vector (supplyPayments.map (fun payment => ⟨payment, none⟩))]⟩

#guard (do
  let invocation ← (HostSetup.decodeInvocation supplyInvocation).toOption
  let (entry, _) := (LendingVerification.NativeControllerSupply.supplyDispatch
    (call 0#i128).costs (fun _ => pure nativeSupplyArgs) (pure ()) (repeatedId 71) invocation).run meter
  let entry ← entry.toOption
  let args ← (LendingVerification.ControllerSupplySdk.decodeSupplyArgs entry.objects entry.wire).toOption
  return entry.objects.size == 3 && args.caller == .account (repeatedId 7) &&
    args.accountId.bv == 2 ^ 60 && args.spoke.bv == 3 && args.payments == supplyPayments :
    Option Bool) == some true

-- Three vector charges, three object translations, then InvokeVmFunction.
-- Each budget failure stops before the projected export lookup.
#guard (List.range 7).all fun limit =>
  match HostSetup.decodeInvocation supplyInvocation with
  | .error _ => false
  | .ok invocation =>
    let limited := { meter with normal := { meter.normal with cpu := ⟨UInt64.ofNat limit, 0, 0⟩ } }
    let (result, reached) := (LendingVerification.NativeControllerSupply.supplyDispatch
      (call 0#i128).costs (fun _ => pure nativeSupplyArgs) (throw ⟨2, 7⟩)
      (repeatedId 71) invocation).run limited
    match result with
    | .error ⟨7, 5⟩ => reached.normal.cpu.consumed == UInt64.ofNat (limit + 1)
    | _ => false

private def nestedSupplyArgs : List RuntimeVal :=
  [.address (repeatedId 7), .u64 0, .u32 3, .vector [
    .vector [.map [(.symbol "asset".toUTF8, .contractAddress (repeatedId 72)),
      (.symbol "hub_id".toUTF8, .u32 7)], .int128 .signed 11]]]

private def rejectedConversionFallbacks : NativeScValConversion.Effects :=
  ⟨fun _ _ => throw (.hostError 2 7), fun _ _ => throw (.hostError 2 7)⟩

#guard (do
  let schedule := (call 0#i128).costs
  let (converted, objects, charged) := (NativeScValConversion.convertArguments schedule
    rejectedConversionFallbacks 100 nestedSupplyArgs).run (#[], meter)
  let words ← converted.toOption
  let (result, _) := NativeDispatchArguments.prepareSdkArguments schedule objects words charged
  let (wire, relative) ← result.toOption
  let decoded ← (wire.mapM (GuestInt256.decode relative)).toOption
  return decoded == nestedSupplyArgs : Option Bool) == some true

#guard (List.range 20).all fun limit =>
  let limited := { meter with
    normal := { meter.normal with cpu := ⟨UInt64.ofNat limit, 0, 0⟩ } }
  match (NativeScValConversion.convertArguments (call 0#i128).costs
      rejectedConversionFallbacks 100 nestedSupplyArgs).run (#[], limited) with
  | (.error (.hostError 7 5), _, reached) =>
    reached.normal.cpu.consumed == UInt64.ofNat (limit + 1)
  | _ => false

#guard match HostSetup.decodeInvocation (supplyInvocation.extract 0 (supplyInvocation.size - 1)) with
  | .error ⟨2, 5⟩ => true
  | _ => false

#guard match HostSetup.decodeInvocation (supplyInvocation.push 0) with
  | .error ⟨8, 2⟩ => true
  | _ => false

-- Use the same signed and source-account entry shapes as the native XDR test.
private def authorizationRoot : ByteArray :=
  let word := ScValEncode.writeU32
  InvokeContractXdr.encode (repeatedId 71) "supply".toUTF8 [] ++ word 1 ++
    InvokeContractXdr.encode (repeatedId 72) "transfer".toUTF8 [.u32 11] ++ word 0

private def authorizationEntry (tag : Nat) : ByteArray :=
  let word := ScValEncode.writeU32
  word tag ++ (if tag = 0 then ByteArray.empty else
    word 0 ++ word 0 ++ ScValEncode.writeBE 32 (repeatedId 7).toNat ++
      ScValEncode.writeBE 8 (2 ^ 64 - 17) ++ word 52 ++ ScValEncode.encode (.bytes "fixture".toUTF8)) ++
    authorizationRoot

#guard ([0, 1, 2].all fun tag => ((do
  let entry ← (HostSetup.decodeAuthorizationOr (fun _ => .error ⟨9, 7⟩)
    (authorizationEntry tag)).toOption
  let source ← (ResourceXdr.decodeSourceAccount (ScValEncode.writeU32 0 ++
    ScValEncode.writeBE 32 (repeatedId 8).toNat)).toOption
  let state ← (LendingVerification.NativeControllerSupply.installSupplyAuthorization source [entry]
    (fun _ => none)).toOption
  let [tracker] := state.trackers | none
  let .node (.contract (.contract controller) symbolName []) [
    .node (.contract (.contract token) child [.u32 amount]) []] := tracker.grant.root | none
  let credential := match tracker.grant.credential with
    | .source => tag == 0
    | .address address =>
      let versionTag := match address.version with | .legacy => 1 | .withAddress => 2
      tag == versionTag && address.address == .account (repeatedId 7) && address.nonce.toInt == -17 &&
        address.expiration == 52 && address.signature == .bytes "fixture".toUTF8
  return credential && state.source == repeatedId 8 && !tracker.verified && controller == repeatedId 71 &&
    symbolName == "supply".toUTF8 && token == repeatedId 72 && child == "transfer".toUTF8 && amount == 11 :
    Option Bool) == some true))

#guard match AuthorizationXdr.decode ((authorizationEntry 1).push 0) with
  | .error .invalidInput => true
  | _ => false

end NativePoolSupplyAccountingCheck
