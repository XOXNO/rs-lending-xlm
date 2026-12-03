import NativeLedgerTtl.Bridge
import NativeControllerSupply
import NativeSupplyClassic

namespace LendingVerification.NativeSupplyLedgerInfo

open Aeneas.Std SorobanLean.Host
open SorobanLean.Wasm (Trap)
open NativeStorageProtocol28.NativeStorageHas
open NativeControllerSupply
open NativeLedgerTtl.Code.ledger_info (LedgerInfo)
open NativeLedgerTtl.Code.stellar_xdr.generated.contract_data_durability (ContractDataDurability)

private def networkId (raw : LedgerInfo) : LedgerContext.NetworkId :=
  ⟨(raw.network_id.val.map (fun byte => UInt8.ofBitVec byte.bv)).toArray, by simp⟩

/-- All values exposed to the SDK getters come from the same
translated Rust ledger-info object. -/
def info (raw : LedgerInfo) : LedgerContext.Info :=
  ⟨raw.protocol_version.bv, raw.sequence_number.bv, raw.timestamp.bv, networkId raw, raw.max_entry_ttl.bv⟩

private def word (value : U32) : UInt32 := UInt32.ofBitVec value.bv

structure Deadlines where
  temporary : U32
  persistent : U32
  maximum : U32

/-- The Host may reach these getters in different stages. This witness records
their successful native results without performing deadline checks at entry. -/
structure CheckedDeadlines (raw : LedgerInfo) (bounds : Deadlines) : Prop where
  temporary : LedgerInfo.min_live_until_ledger_checked raw .Temporary = .ok (some bounds.temporary)
  persistent : LedgerInfo.min_live_until_ledger_checked raw .Persistent = .ok (some bounds.persistent)
  maximum : LedgerInfo.max_live_until_ledger_checked raw = .ok (some bounds.maximum)

private def withDeadlines (storage : Storage.Context contract key) (bounds : Deadlines) :
    Storage.Context contract key :=
  { storage with temporaryMinLiveUntil := word bounds.temporary,
                 persistentMinLiveUntil := word bounds.persistent }

private def ledgerTime (raw : LedgerInfo) (bounds : Deadlines) : Storage.LedgerTime :=
  ⟨word raw.sequence_number, word bounds.maximum⟩

/-- Use a common sequence number, deadline, and network across ledger getters,
storage, instance TTLs, and signed authorization. -/
def projectContext (ctx : GuestLedger.Context) (raw : LedgerInfo) (bounds : Deadlines) :
    GuestLedger.Context :=
  { ctx with
    storage := withDeadlines ctx.storage bounds
    time := ledgerTime raw bounds
    ledgerInfo := some (info raw)
    ttlContext := withDeadlines ctx.ttlContext bounds
    classic := some { StellarAsset.classicContext ctx with
      baseReserve := word raw.base_reserve
      sequence := word raw.sequence_number }
    signedAuthorization := ctx.signedAuthorization.map fun auth =>
      { auth with
        network := networkId raw
        time := ledgerTime raw bounds
        nonceContext := withDeadlines auth.nonceContext bounds } }

def projectPool (pool : NativePoolSupplyAccounting.Context) (raw : LedgerInfo)
    (bounds : Deadlines) : NativePoolSupplyAccounting.Context :=
  { pool with
    info := info raw
    ledger := projectContext pool.ledger raw bounds
    maxEntryTtl := raw.max_entry_ttl }

private theorem checked_deadline_matches (sequence ttl : U32) :
    (LedgerContext.checkedLiveUntilLedger sequence.bv ttl.bv).map (fun bits => (⟨bits⟩ : U32)) =
      StorageMutation.checkedDeadline sequence (ttl.val - 1) := by
  let sum := sequence.val + (ttl.val - 1)
  change (if sum < 2 ^ 32 then some (BitVec.ofNat 32 sum) else none).map _ =
    (if sum < 2 ^ 32 then some _ else none)
  split <;> rfl

theorem host_minimum_matches_admission (raw : LedgerInfo) (kind : ContractDataDurability) :
    LedgerInfo.min_live_until_ledger_checked raw kind =
      .ok (StorageMutation.checkedDeadline raw.sequence_number
        ((NativeLedgerTtl.Bridge.minEntryTtl raw kind).val - 1)) := by
  rw [NativeLedgerTtl.Bridge.min_live_until_matches_host]
  rw [checked_deadline_matches]

theorem host_maximum_matches_storage (raw : LedgerInfo) :
    LedgerInfo.max_live_until_ledger_checked raw =
      .ok (StorageMutation.checkedDeadline raw.sequence_number (raw.max_entry_ttl.val - 1)) := by
  rw [NativeLedgerTtl.Bridge.max_live_until_matches_host]
  rw [checked_deadline_matches]

/-- The arithmetic equality needed by the metered TTL theorem now follows
from the actual pinned getter, including its exclusion of overflow. -/
theorem native_maximum_supplies_pool_clock
    {raw : LedgerInfo} {bounds : Deadlines} (checked : CheckedDeadlines raw bounds)
    (pool : NativePoolSupplyAccounting.Context) :
    let projected := projectPool pool raw bounds
    projected.ledger.time.sequence.toNat + (projected.maxEntryTtl.val - 1) =
      projected.ledger.time.maxLiveUntil.toNat := by
  have reached := checked.maximum
  rw [host_maximum_matches_storage] at reached
  have deadline := StorageMutation.checked_deadline_value (Aeneas.Std.Result.ok_injective reached)
  change raw.sequence_number.val + (raw.max_entry_ttl.val - 1) = bounds.maximum.val
  exact deadline.symm

/-- Persistent and temporary minimums are the values returned by the same
native getter used by e2e admission and nonce storage. -/
theorem native_minimum_supplies_pool_clock
    {raw : LedgerInfo} {bounds : Deadlines} (checked : CheckedDeadlines raw bounds)
    (pool : NativePoolSupplyAccounting.Context) :
    let projected := projectPool pool raw bounds
    projected.ledger.storage.persistentMinLiveUntil.toNat =
      projected.ledger.time.sequence.toNat + (raw.min_persistent_entry_ttl.val - 1) ∧
    projected.ledger.storage.temporaryMinLiveUntil.toNat =
      projected.ledger.time.sequence.toNat + (raw.min_temp_entry_ttl.val - 1) := by
  have persistent := checked.persistent
  have temporary := checked.temporary
  rw [host_minimum_matches_admission] at persistent temporary
  simp only [NativeLedgerTtl.Bridge.minEntryTtl] at persistent temporary
  change bounds.persistent.val = raw.sequence_number.val + (raw.min_persistent_entry_ttl.val - 1) ∧
    bounds.temporary.val = raw.sequence_number.val + (raw.min_temp_entry_ttl.val - 1)
  exact ⟨StorageMutation.checked_deadline_value (Aeneas.Std.Result.ok_injective persistent),
    StorageMutation.checked_deadline_value (Aeneas.Std.Result.ok_injective temporary)⟩

/-- The native persistent minimum is evaluated after the reached footprint
charge. Its overflow returns the Host error before any lazy ledger rows
are examined. -/
theorem native_minimum_overflow_stops_admission (raw : LedgerInfo)
    (ready : (StorageAdmission.buildFootprint schedule effects readOnly readWrite).run start =
      (.ok footprint, afterFootprint))
    (overflow : LedgerInfo.min_live_until_ledger_checked raw .Persistent = .ok none) :
    (StorageAdmission.buildWithMinimumTtl schedule effects raw.sequence_number raw.min_persistent_entry_ttl
      readOnly readWrite inputs).run start = (.error ⟨2, 7⟩, afterFootprint) := by
  apply StorageAdmission.build_minimum_ttl_overflow ready
  rw [NativeLedgerTtl.Bridge.min_live_until_matches_host] at overflow
  simp only [NativeLedgerTtl.Bridge.minEntryTtl] at overflow
  cases result : LedgerContext.checkedLiveUntilLedger raw.sequence_number.bv raw.min_persistent_entry_ttl.bv with
  | none => rfl
  | some deadline => simp [result] at overflow

structure InvocationInput where
  resources : ByteArray
  remainingXdr : ByteArray → Except Code.host.error.HostError StorageAdmission.ResourceFootprint
  restored : List U32
  ledgerEntries : List StorageAdmission.LedgerInput
  host : HostSetup.Inputs
  setup : SupplyHostSetup

def prepareSupplyFromLedgerInfo (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (raw : LedgerInfo) (bounds : Deadlines)
    (input : InvocationInput) : StorageAdmission.Step (StorageAdmission.Admitted × SdkSupplyEntry) :=
  prepareSdkSupplyInvocation controller.contractId (projectPool pool raw bounds) raw.min_persistent_entry_ttl
    input.resources input.remainingXdr input.restored input.ledgerEntries input.host input.setup

/-- The SDK transaction uses the ledger metadata supplied to the Host.
Persistent admission and signed nonce storage consume their own native TTL
fields at their regular execution stages. -/
noncomputable def transactSupplyFromLedgerInfo (controller : GuestLedger.Context)
    (pool : NativePoolSupplyAccounting.Context) (raw : LedgerInfo) (bounds : Deadlines)
    (env : controller_aeneas.aeneas_soroban_shim.Env) (tokenAt : PoolSupplyHost.TokenRegistry)
    (nftAt : BitVec 256 → Option GuestLedger.Context)
    (call : GuestCall.Request → GuestLedger.State → Except Trap (RuntimeVal × GuestLedger.State))
    (readPause readFlash : GuestLedger.State → Metered Bool) (before : GuestLedger.State)
    (input : InvocationInput) (start : Budget.Meter) :
    Except PoolSupplyHost.SupplyError GuestObjects.Word × GuestLedger.State × Budget.Meter :=
  let context := projectContext controller raw bounds
  transactSdkPublicAfterStorageAdmission context (projectPool pool raw bounds)
    env (fun id => (tokenAt id).map fun ctx => projectContext ctx raw bounds)
    (fun id => (nftAt id).map fun ctx => projectContext ctx raw bounds)
    call raw.min_temp_entry_ttl readPause readFlash before
    (prepareSupplyFromLedgerInfo controller pool raw bounds input) start
    (rootAuthorization := fun admitted => sdkSupplyAuthorizeWithClassicMeter context admitted raw.min_temp_entry_ttl
      fun _ => NativeSupplyClassic.loadCold admitted.costs
        (ScValCompare.compareLedger admitted.costs admitted.depth admitted.compareRemaining) admitted.admission)

private def projectedSupplyEffects (pool : NativePoolSupplyAccounting.Context) : StorageAdmission.Effects :=
  StorageClone.ledgerKeyEffects pool.costs pool.depth
    (pool.storageEffects.withContractComparison pool.costs pool.depth pool.compareRemaining)

/-- From the reached resource preparation and footprint, a native overflow
rolls back the complete public transaction and preserves the exact meter.
No successful maximum or temporary deadline is needed for this early failure. -/
theorem supply_from_ledger_info_minimum_overflow_rolls_back
    (resources : (StorageAdmission.prepareResources pool.costs (projectedSupplyEffects pool)
      (ResourceXdr.decodeOr input.remainingXdr) input.resources input.restored).run start =
      (.ok (declared, restored), afterResources))
    (footprint : (StorageAdmission.buildFootprint pool.costs (projectedSupplyEffects pool)
      declared.readOnly declared.readWrite).run afterResources = (.ok footprint, afterFootprint))
    (overflow : LedgerInfo.min_live_until_ledger_checked raw .Persistent = .ok none) :
    transactSupplyFromLedgerInfo controller pool raw bounds env tokenAt nftAt call
      readPause readFlash before input start = (.error (.boundary (.hostError 2 7)), before, afterFootprint) := by
  unfold transactSupplyFromLedgerInfo
  apply sdk_supply_storage_failure_skips_sdk (failure := ⟨2, 7⟩) (rootAuthorization := _)
  have rejected := native_minimum_overflow_stops_admission (inputs := input.ledgerEntries) raw footprint overflow
  change StorageAdmission.buildWithMinimumTtl pool.costs (projectedSupplyEffects pool)
    raw.sequence_number raw.min_persistent_entry_ttl declared.readOnly declared.readWrite input.ledgerEntries
    afterResources = _ at rejected
  change StorageAdmission.prepareResources pool.costs (projectedSupplyEffects pool)
    (ResourceXdr.decodeOr input.remainingXdr) input.resources input.restored start = _ at resources
  simp only [prepareSupplyFromLedgerInfo, prepareSdkSupplyInvocation, prepareSdkSupplyStorage, ExceptT.run,
    ExceptT.mk, projectPool, projectContext, ledgerTime, word, UInt32.toBitVec_ofBitVec]
  erw [resources]
  dsimp only
  erw [rejected]

end LendingVerification.NativeSupplyLedgerInfo
