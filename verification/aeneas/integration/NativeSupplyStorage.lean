import NativeStorageHas.StorageClone
import NativeSupplyBudget
import SorobanLean.Host.ContractDataXdr

namespace LendingVerification.NativeSupplyStorage

open Aeneas.Std SorobanLean.Host NativeStorageProtocol28
open NativeStorageHas.Code (DurableStorageInput)
open NativeStorageHas.Code.host (Host)
open NativeStorageHas.Code.host.error (HostError)
open NativeStorageHas.Bridge (Caller packPresence internalError footprintError)

/-- An admitted enforcing-mode slot exists in the native storage map even
when its value is absent. The footprint declaration is independent. -/
def projectDurablePresenceSlot (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (durability : Storage.Durability) (key : RuntimeVal) (encode : RuntimeVal → ByteArray) : DurableStorageInput :=
  let slot := ctx.slot durability key
  { footprint := .ok (.Ok ((ctx.footprint slot).map fun access => access == .readWrite))
    entries := .ok (.Ok (some ((store slot).map fun entry =>
      (encode entry.value, entry.liveUntilLedger.map fun ttl => ⟨ttl.toBitVec⟩)))) }

abbrev projectPresenceSlot (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (key : RuntimeVal) (encode : RuntimeVal → ByteArray) : DurableStorageInput :=
  projectDurablePresenceSlot ctx store .persistent key encode

private theorem native_durable_presence_after_key_allocation
    (persistent : Bool) (env : Host) (caller : Caller) (word : U64)
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (current : env.currentContractId = .ok (.Ok contract))
    (storage : env.durableStorage = .ok (.Ok rows)) :
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word (if persistent then .Persistent else .Temporary) =
      Aeneas.Std.bind (NativeStorageHas.Bridge.has (NativeStorageHas.Code.storageOfInput rows)
        (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw (if persistent then .Persistent else .Temporary)) env (some word))
        (packPresence caller) := by
  rw [NativeStorageHas.Bridge.presence_import_matches]
  cases persistent <;>
    simp [NativeStorageHas.Bridge.importPresence, NativeStorageHas.Bridge.durablePresence,
    NativeStorageHas.Bridge.storageKey, NativeStorageHas.Bridge.allocateKey,
    NativeStorageHas.Bridge.bindHost, decode, current, allocation, storage, Aeneas.Std.bind_ok]

/-- Supply's durable presence import returns the typed ledger's Bool or
the exact footprint error after successful key allocation and slot projection. -/
theorem native_durable_presence_matches_supply
    (persistent : Bool) (env : Host) (caller : Caller) (word : U64)
    (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (key : RuntimeVal) (encode : RuntimeVal → ByteArray)
    (decode : env.toStorageScVal word = .ok (.Ok (encode key)))
    (current : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (storage : env.durableStorage = .ok (.Ok (projectDurablePresenceSlot ctx store (if persistent then .persistent else .temporary) key encode)))
    (diagnostic : env.decorate footprintError (some word) = .ok footprintError) :
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word (if persistent then .Persistent else .Temporary) =
      packPresence caller (match Storage.hasContractData ctx store (if persistent then .persistent else .temporary) key with
        | .ok found => .Ok found
        | .error .exceededLimit => .Err footprintError
        | .error _ => .Err internalError) := by
  rw [native_durable_presence_after_key_allocation persistent env caller word allocation decode current storage]
  rw [Storage.has_contract_data_spec]
  have durable : (if persistent then Storage.Durability.persistent else .temporary) ≠ .instance := by
    cases persistent <;> decide
  cases declared : ctx.footprint (ctx.slot (if persistent then .persistent else .temporary) key) with
  | none =>
    simp only [Storage.Context.slot] at declared
    simp [projectDurablePresenceSlot, NativeStorageHas.Code.storageOfInput, NativeStorageHas.Bridge.has,
      NativeStorageHas.Bridge.lookup, NativeStorageHas.Bridge.contractDataKey,
      NativeStorageHas.Bridge.supported, NativeStorageHas.Bridge.permit, declared, diagnostic,
      Storage.enforce, Storage.Access.permits, Storage.Context.slot, durable,
      Except.map, Aeneas.Std.bind_ok]
  | some access =>
    cases access <;> cases entry : store (ctx.slot (if persistent then .persistent else .temporary) key) <;>
      simp only [Storage.Context.slot] at declared entry <;>
      simp [projectDurablePresenceSlot, NativeStorageHas.Code.storageOfInput, NativeStorageHas.Bridge.has,
        NativeStorageHas.Bridge.lookup, NativeStorageHas.Bridge.contractDataKey,
        NativeStorageHas.Bridge.supported, NativeStorageHas.Bridge.permit_read_on_declared,
        NativeStorageHas.Bridge.checkSlot, declared, entry, Storage.valueAt, Storage.enforce,
        Storage.Access.permits, Storage.Context.slot, Except.map, Aeneas.Std.bind_ok]

/-- Supply's persistent presence import returns the typed ledger's Bool or
the exact footprint error after successful key allocation and slot projection. -/
theorem native_persistent_presence_matches_supply
    (env : Host) (caller : Caller) (word : U64)
    (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (key : RuntimeVal) (encode : RuntimeVal → ByteArray)
    (decode : env.toStorageScVal word = .ok (.Ok (encode key)))
    (current : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (storage : env.durableStorage = .ok (.Ok (projectPresenceSlot ctx store key encode)))
    (diagnostic : env.decorate footprintError (some word) = .ok footprintError) :
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      packPresence caller (match Storage.hasContractData ctx store .persistent key with
        | .ok found => .Ok found
        | .error .exceededLimit => .Err footprintError
        | .error _ => .Err internalError) :=
  native_durable_presence_matches_supply true env caller word ctx store key encode decode current allocation storage diagnostic

/-- The native import returns an allocation failure before borrowing storage
or looking up footprint and ledger entries. -/
theorem native_durable_allocation_error_precedes_lookup (persistent : Bool) (env : Host) (caller : Caller) (word : U64)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (current : env.currentContractId = .ok (.Ok contract))
    (rejected : env.budget.keyAllocation = .ok (.Err error)) :
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word (if persistent then .Persistent else .Temporary) =
      packPresence caller (.Err error) := by
  rw [NativeStorageHas.Bridge.presence_import_matches]
  cases persistent <;> simp [NativeStorageHas.Bridge.importPresence, NativeStorageHas.Bridge.durablePresence,
    NativeStorageHas.Bridge.storageKey, NativeStorageHas.Bridge.allocateKey,
    NativeStorageHas.Bridge.bindHost, decode, current, rejected, Aeneas.Std.bind_ok]

theorem native_persistent_allocation_error_precedes_lookup (env : Host) (caller : Caller) (word : U64)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (current : env.currentContractId = .ok (.Ok contract))
    (rejected : env.budget.keyAllocation = .ok (.Err error)) :
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      packPresence caller (.Err error) :=
  native_durable_allocation_error_precedes_lookup true env caller word decode current rejected

/-- An instance flag's first access can fail while initializing instance storage,
before the key lookup in the instance map. -/
theorem native_instance_presence_decode_error_precedes_lookup
    (env : Host) (caller : Caller) (word : U64)
    (current : env.currentContext = .ok (.Ok ⟨some bytes, none, linearMemCharged⟩))
    (rejected : env.decodeInstance bytes = .ok (.Err error)) :
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Instance =
      packPresence caller (.Err error) := by
  rw [NativeStorageHas.Bridge.presence_import_matches]
  simp [NativeStorageHas.Bridge.importPresence, NativeStorageHas.Bridge.instancePresence,
    NativeStorageHas.Bridge.readInstance, NativeStorageHas.Bridge.initializeInstance,
    NativeStorageHas.Bridge.bindHost, NativeStorageHas.Code.contextOfInput, current, rejected,
    Aeneas.Std.bind_ok]

open NativeStorageHas.KeyAllocationMir (kind iterations input)
open PoolSupplyHost (MeteredEffects SupplyHostOp runMeteredSupply runSupplyHostTrace
  supplyHostStep supply_checkpoint_failure_rolls_back budgetError)

def keyAllocationCheckpoint : SupplyHostOp := .charge kind iterations input

private abbrev allocationError := NativeStorageHas.MapLookup.meterError

def nativePresenceTrap (error : HostError) : SorobanLean.Wasm.Trap :=
  .hostError error.kind error.code

private def chargeResult (result : Except Budget.MeterError Unit) : NativeStorageHas.Code.HostCall Unit :=
  .ok (match result with
    | .ok () => .Ok ()
    | .error failure => .Err (allocationError failure))

/-- Set the native allocation callback from the resolved schedule and current
meter. Its kind, iteration count, and size come from the audited Rust path. -/
def keyAllocationResult (schedule : Budget.Schedule) (meter : Budget.Meter) :
    NativeStorageHas.Code.HostCall Unit :=
  chargeResult (Budget.bulkCharge schedule meter kind iterations input).1

/-- A storage key allocation charge failure stops before footprint or ledger
lookup. The native import and the Supply savepoint agree on the
error, and the meter reflects the failed charge. -/
theorem native_storage_allocation_failure_rolls_back_supply
    (env : Host) (caller : Caller) (word : U64)
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (schedule : Budget.Schedule) (start current charged : Budget.Meter)
    (before middle : MeteredEffects) (earlier later : List SupplyHostOp)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = keyAllocationResult schedule current)
    (reached : runSupplyHostTrace ctx address schedule before start earlier = (.ok middle, current))
    (failure : Budget.MeterError)
    (failed : Budget.bulkCharge schedule current kind iterations input = (.error failure, charged)) :
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      packPresence caller (.Err (allocationError failure)) ∧
    runMeteredSupply ctx address schedule before start (earlier ++ keyAllocationCheckpoint :: later) =
      (.error (nativePresenceTrap (allocationError failure)), before, charged) := by
  constructor
  · apply native_persistent_allocation_error_precedes_lookup env caller word decode currentId
    simp [allocation, keyAllocationResult, chargeResult, failed]
  · have code : nativePresenceTrap (allocationError failure) = budgetError failure := by
      cases failure <;> rfl
    rw [code]
    apply supply_checkpoint_failure_rolls_back earlier later _ reached
    simp [keyAllocationCheckpoint, supplyHostStep, failed, Except.map, Except.mapError]

open NativeBudget.Bridge (costType meter schedule toWord ofMeterResult)
open NativeBudget.Code.stellar_xdr.generated.contract_cost_type (ContractCostType)

private theorem allocation_cost_kind : costType .MemAlloc = kind := by
  apply Fin.ext
  change (IScalar.hcast .Usize (read_discriminant ContractCostType.MemAlloc : I32)).val = 1
  rw [IScalar.hcast_val_eq]
  change ((1 : Int) % (2 ^ System.Platform.numBits)).toNat = 1
  rcases System.Platform.numBits_eq with bits | bits <;> rw [bits] <;> decide

private def storageChargeVerdict :
    core.result.Result Unit NativeBudget.Code.host.error.HostError →
      core.result.Result Unit HostError
  | .Ok () => .Ok ()
  | .Err error => .Err ⟨⟨error.error.1.bv⟩, ⟨error.error.2.bv⟩⟩

private theorem native_charge_callback_matches
    (cell : NativeBudget.RefCellEffects.Cell) (free : cell.borrowCount = 0)
    (nativeKind : ContractCostType) (modelKind : Budget.CostType)
    (kindMatches : costType nativeKind = modelKind) (count : UInt64) (inputBytes : Option UInt64) :
    let nativeCount : U64 := ⟨count.toBitVec⟩
    let size : Option U64 := inputBytes.map fun bytes => ⟨bytes.toBitVec⟩
    let receipt := NativeBudget.RefCellEffects.run cell nativeKind nativeCount size
    let charged := Budget.bulkCharge (schedule cell.contents) (meter cell.contents) modelKind count inputBytes
    chargeResult charged.1 =
      Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell nativeKind nativeCount size)
        (fun verdict => .ok (storageChargeVerdict verdict)) ∧
    meter receipt.cell.contents = charged.2 := by
  dsimp only
  let nativeCount : U64 := ⟨count.toBitVec⟩
  let size : Option U64 := inputBytes.map fun bytes => ⟨bytes.toBitVec⟩
  have countProjection : toWord nativeCount = count := rfl
  have sizeProjection : size.map toWord = inputBytes := by cases inputBytes <;> rfl
  obtain ⟨next, returned, released, metered, _⟩ :=
    NativeBudget.Bridge.bulk_charge_meter_projection cell nativeKind nativeCount size free
  simp only [kindMatches, countProjection, sizeProjection] at returned released metered
  change _ = Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell nativeKind nativeCount size) _ ∧
    meter (NativeBudget.RefCellEffects.run cell nativeKind nativeCount size).cell.contents = _
  have restored := congrArg Prod.snd
    ((NativeBudget.RefCellEffects.run_matches_cell_transition cell nativeKind nativeCount size).trans released)
  refine ⟨?_, ?_⟩
  · rw [returned]
    simp only [chargeResult, Aeneas.Std.bind_ok]
    cases (Budget.bulkCharge (schedule cell.contents) (meter cell.contents) modelKind count inputBytes).1 with
    | ok success => cases success; rfl
    | error failure => cases failure <;> rfl
  · change (NativeBudget.RefCellEffects.run cell nativeKind nativeCount size).cell = ⟨0, next⟩ at restored
    rw [restored]
    exact metered

/-- The allocated key's budget callback agrees with the pinned Rust budget
return and with the meter written back by the audited guard transition. -/
theorem native_key_allocation_budget_matches (cell : NativeBudget.RefCellEffects.Cell)
    (free : cell.borrowCount = 0) :
    let count : U64 := ⟨iterations.toBitVec⟩
    let size : Option U64 := input.map fun bytes => ⟨bytes.toBitVec⟩
    let receipt := NativeBudget.RefCellEffects.run cell .MemAlloc count size
    let charged := Budget.bulkCharge (schedule cell.contents) (meter cell.contents) kind iterations input
    keyAllocationResult (schedule cell.contents) (meter cell.contents) =
      Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell .MemAlloc count size)
        (fun verdict => .ok (storageChargeVerdict verdict)) ∧
    meter receipt.cell.contents = charged.2 :=
  native_charge_callback_matches cell free .MemAlloc kind allocation_cost_kind iterations input

private theorem lazy_deser_cost_kind : costType .ValDeser = NativeStorageHas.LazyEntryMir.deserKind := by
  apply Fin.ext
  change (IScalar.hcast .Usize (read_discriminant ContractCostType.ValDeser : I32)).val = 7
  rw [IScalar.hcast_val_eq]
  change ((7 : Int) % (2 ^ System.Platform.numBits)).toNat = 7
  rcases System.Platform.numBits_eq with bits | bits <;> rw [bits] <;> decide

/-- The pinned Host charges lazy XDR decoding for one iteration with the
encoded byte length. Its return and guard writeback match the Lean decoder
charge for any byte length and any reached limits. -/
theorem native_lazy_deser_budget_matches (cell : NativeBudget.RefCellEffects.Cell)
    (free : cell.borrowCount = 0) (bytes : ByteArray) :
    let size := UInt64.ofNat bytes.size
    let count : U64 := ⟨iterations.toBitVec⟩
    let input : Option U64 := some ⟨size.toBitVec⟩
    let receipt := NativeBudget.RefCellEffects.run cell .ValDeser count input
    let charged := NativeStorageHas.LazyEntry.decodeCharge (schedule cell.contents) bytes (meter cell.contents)
    chargeResult charged.1 =
      Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell .ValDeser count input)
        (fun verdict => .ok (storageChargeVerdict verdict)) ∧
    meter receipt.cell.contents = charged.2 :=
  native_charge_callback_matches cell free .ValDeser NativeStorageHas.LazyEntryMir.deserKind lazy_deser_cost_kind
    iterations (some (UInt64.ofNat bytes.size))

/-- Join the extracted storage route and native charge for a reached Supply
key allocation. The scope is enforcing-mode presence on a normal Rust return. -/
theorem native_storage_charge_failure_rolls_back_supply
    (env : Host) (caller : Caller) (word : U64)
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (cell : NativeBudget.RefCellEffects.Cell) (free : cell.borrowCount = 0)
    (start charged : Budget.Meter) (before middle : MeteredEffects)
    (earlier later : List SupplyHostOp) (failure : Budget.MeterError)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation =
      Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell .MemAlloc
        ⟨iterations.toBitVec⟩ (input.map fun bytes => ⟨bytes.toBitVec⟩))
        (fun verdict => .ok (storageChargeVerdict verdict)))
    (reached : runSupplyHostTrace ctx address (schedule cell.contents) before start earlier =
      (.ok middle, meter cell.contents))
    (failed : Budget.bulkCharge (schedule cell.contents) (meter cell.contents) kind iterations input =
      (.error failure, charged)) :
    let receipt := NativeBudget.RefCellEffects.run cell .MemAlloc
      ⟨iterations.toBitVec⟩ (input.map fun bytes => ⟨bytes.toBitVec⟩)
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      packPresence caller (.Err (allocationError failure)) ∧
    runMeteredSupply ctx address (schedule cell.contents) before start
      (earlier ++ keyAllocationCheckpoint :: later) =
      (.error (nativePresenceTrap (allocationError failure)), before, meter receipt.cell.contents) := by
  dsimp only
  obtain ⟨related, nextMeter⟩ := native_key_allocation_budget_matches cell free
  rw [failed] at nextMeter
  rw [nextMeter]
  exact native_storage_allocation_failure_rolls_back_supply env caller word ctx address
    (schedule cell.contents) start (meter cell.contents) charged before middle earlier later
    decode currentId (allocation.trans related.symm) reached failure failed

open NativeStorageHas.Bridge (Entry RustResult)

structure MeteredPresenceReads where
  footprint : Except HostError (Option Bool)
  entry : Except HostError (Option (Option Entry))
  meter : Budget.Meter

/-- Durable presence checks the footprint before the ledger map. Each lookup
derives its search charge from its live array size and its declared entry size. -/
def runPresenceReads (schedule : Budget.Schedule) (meter : Budget.Meter)
    (footprint : Array (Key × Bool)) (ledger : Array (Key × Option Entry))
    (compareKey : NativeStorageHas.MapLookup.KeyComparison Key) :
    MeteredPresenceReads :=
  let (access, checked) := NativeStorageHas.MapLookup.getByKey schedule NativeStorageHas.MapLookupMir.footprintSize
    footprint compareKey meter
  match access with
  | .ok (some _) =>
    let (entry, read) := NativeStorageHas.MapLookup.getByKey schedule NativeStorageHas.MapLookupMir.storageSize
      ledger compareKey checked
    ⟨access, entry, read⟩
  | _ => ⟨access, .ok none, checked⟩

private def projectedLookup (result : Except HostError α) : NativeStorageHas.Code.HostCall α :=
  .ok (match result with
    | .ok value => .Ok value
    | .error error => .Err error)

def MeteredPresenceReads.input (reads : MeteredPresenceReads) : DurableStorageInput :=
  ⟨projectedLookup reads.footprint, projectedLookup reads.entry⟩

def MeteredPresenceReads.verdict (reads : MeteredPresenceReads) : RustResult Bool :=
  match reads.footprint with
  | .error error => .Err error
  | .ok none => .Err footprintError
  | .ok (some _) =>
    match reads.entry with
    | .error error => .Err error
    | .ok none => .Err internalError
    | .ok (some value) => .Ok value.isSome

/-- Link the derived map reads to the projected native import. Return packing
and error decoration use the same Rust result whether a search, comparator,
or hit charge rejected the lookup. -/
theorem native_durable_presence_uses_metered_reads (persistent : Bool) (env : Host) (caller : Caller) (word : U64)
    (schedule : Budget.Schedule) (meter : Budget.Meter)
    (footprint : Array (Key × Bool)) (ledger : Array (Key × Option Entry))
    (compareKey : NativeStorageHas.MapLookup.KeyComparison Key)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (projected : env.durableStorage =
      .ok (.Ok (runPresenceReads schedule meter footprint ledger compareKey).input)) :
    let reads := runPresenceReads schedule meter footprint ledger compareKey
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word (if persistent then .Persistent else .Temporary) =
      match reads.verdict with
      | .Ok found => packPresence caller (.Ok found)
      | .Err error => Aeneas.Std.bind (env.decorate error (some word)) (fun trap => packPresence caller (.Err trap)) := by
  dsimp only
  rw [native_durable_presence_after_key_allocation persistent env caller word allocation decode currentId projected]
  generalize runPresenceReads schedule meter footprint ledger compareKey = reads
  obtain ⟨access, entry, _⟩ := reads
  cases access with
  | error error =>
    simp [MeteredPresenceReads.input, MeteredPresenceReads.verdict, projectedLookup,
      NativeStorageHas.Code.storageOfInput, NativeStorageHas.Bridge.has,
      NativeStorageHas.Bridge.lookup, NativeStorageHas.Bridge.contractDataKey,
      NativeStorageHas.Bridge.supported, NativeStorageHas.Bridge.permit,
      Aeneas.Std.bind_ok, Aeneas.Std.bind_assoc]
  | ok access =>
    cases access with
    | none =>
      simp [MeteredPresenceReads.input, MeteredPresenceReads.verdict, projectedLookup,
        NativeStorageHas.Code.storageOfInput, NativeStorageHas.Bridge.has,
        NativeStorageHas.Bridge.lookup, NativeStorageHas.Bridge.contractDataKey,
        NativeStorageHas.Bridge.supported, NativeStorageHas.Bridge.permit, Storage.Access.permits,
        Aeneas.Std.bind_ok, Aeneas.Std.bind_assoc]
    | some write =>
      cases write <;> cases entry with
      | error error =>
        simp [MeteredPresenceReads.input, MeteredPresenceReads.verdict, projectedLookup,
          NativeStorageHas.Code.storageOfInput, NativeStorageHas.Bridge.has, NativeStorageHas.Bridge.lookup,
          NativeStorageHas.Bridge.contractDataKey, NativeStorageHas.Bridge.supported,
          NativeStorageHas.Bridge.permit_read_on_declared, NativeStorageHas.Bridge.checkSlot,
          Aeneas.Std.bind_ok, Aeneas.Std.bind_assoc]
      | ok entry =>
        cases entry <;>
          simp [MeteredPresenceReads.input, MeteredPresenceReads.verdict, projectedLookup,
            NativeStorageHas.Code.storageOfInput, NativeStorageHas.Bridge.has, NativeStorageHas.Bridge.lookup,
            NativeStorageHas.Bridge.contractDataKey, NativeStorageHas.Bridge.supported,
            NativeStorageHas.Bridge.permit_read_on_declared, NativeStorageHas.Bridge.checkSlot,
            Aeneas.Std.bind_ok, Aeneas.Std.bind_assoc]

open NativeStorageHas

private theorem copy_cost_kind : costType .MemCpy = MapLookupMir.kind := by
  apply Fin.ext
  change (IScalar.hcast .Usize (read_discriminant ContractCostType.MemCpy : I32)).val = 2
  rw [IScalar.hcast_val_eq]
  change ((2 : Int) % (2 ^ System.Platform.numBits)).toNat = 2
  rcases System.Platform.numBits_eq with bits | bits <;> rw [bits] <;> decide

theorem native_presence_uses_metered_reads (env : Host) (caller : Caller) (word : U64)
    (schedule : Budget.Schedule) (meter : Budget.Meter)
    (footprint : Array (Key × Bool)) (ledger : Array (Key × Option Entry))
    (compareKey : NativeStorageHas.MapLookup.KeyComparison Key)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (projected : env.durableStorage =
      .ok (.Ok (runPresenceReads schedule meter footprint ledger compareKey).input)) :
    let reads := runPresenceReads schedule meter footprint ledger compareKey
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      match reads.verdict with
      | .Ok found => packPresence caller (.Ok found)
      | .Err error => Aeneas.Std.bind (env.decorate error (some word)) (fun trap => packPresence caller (.Err trap)) :=
  native_durable_presence_uses_metered_reads true env caller word schedule meter footprint ledger compareKey
    decode currentId allocation projected

/-- All four fixed map charges use the same Rust copy charge and guard
transition. Bytes can be the generated search input or the entry access size. -/
theorem native_map_copy_budget_matches (cell : NativeBudget.RefCellEffects.Cell)
    (free : cell.borrowCount = 0) (bytes : Option UInt64) :
    let count : U64 := ⟨iterations.toBitVec⟩
    let size : Option U64 := bytes.map fun n => ⟨n.toBitVec⟩
    let receipt := NativeBudget.RefCellEffects.run cell .MemCpy count size
    let charged := Budget.bulkCharge (schedule cell.contents) (meter cell.contents) MapLookupMir.kind iterations bytes
    chargeResult charged.1 =
      Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell .MemCpy count size)
        (fun verdict => .ok (storageChargeVerdict verdict)) ∧
    meter receipt.cell.contents = charged.2 :=
  native_charge_callback_matches cell free .MemCpy MapLookupMir.kind copy_cost_kind iterations bytes

/-- A failed pre-search footprint charge returns before either comparison or
a ledger entry lookup. Supply rolls back with the charged native meter. -/
theorem native_footprint_search_charge_failure_rolls_back_supply
    (env : Host) (caller : Caller) (word : U64)
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (cell : NativeBudget.RefCellEffects.Cell) (free : cell.borrowCount = 0)
    (before middle : MeteredEffects) (start charged : Budget.Meter) (earlier later : List SupplyHostOp)
    (footprint : Array (Key × Bool)) (ledger : Array (Key × Option Entry))
    (compareKey : MapLookup.KeyComparison Key) (failure : Budget.MeterError)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (projected : env.durableStorage =
      .ok (.Ok (runPresenceReads (schedule cell.contents) (meter cell.contents)
        footprint ledger compareKey).input))
    (diagnostic : env.decorate (MapLookup.meterError failure) (some word) = .ok (MapLookup.meterError failure))
    (reached : runSupplyHostTrace ctx address (schedule cell.contents) before start earlier =
      (.ok middle, meter cell.contents))
    (failed : MapLookup.searchCharge (schedule cell.contents) (meter cell.contents)
      MapLookupMir.footprintSize footprint.size = (.error failure, charged)) :
    let bytes := MapLookupMir.searchInput MapLookupMir.footprintSize (UInt64.ofNat footprint.size)
    let receipt := NativeBudget.RefCellEffects.run cell .MemCpy
      ⟨iterations.toBitVec⟩ (bytes.map fun n => ⟨n.toBitVec⟩)
    let op := SupplyHostOp.charge MapLookupMir.kind iterations bytes
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      packPresence caller (.Err (MapLookup.meterError failure)) ∧
    runMeteredSupply ctx address (schedule cell.contents) before start (earlier ++ op :: later) =
      (.error (nativePresenceTrap (MapLookup.meterError failure)), before, meter receipt.cell.contents) := by
  dsimp only
  constructor
  · rw [native_presence_uses_metered_reads env caller word (schedule cell.contents) (meter cell.contents)
      footprint ledger compareKey decode currentId allocation projected]
    simp [MeteredPresenceReads.verdict, runPresenceReads, MapLookup.getByKey, MapLookup.get, failed,
      diagnostic, Aeneas.Std.bind_ok]
  · have code : nativePresenceTrap (MapLookup.meterError failure) = budgetError failure := by
      cases failure <;> rfl
    have meterAfter := (native_map_copy_budget_matches cell free
      (MapLookupMir.searchInput MapLookupMir.footprintSize (UInt64.ofNat footprint.size))).2
    change meter (NativeBudget.RefCellEffects.run cell .MemCpy ⟨iterations.toBitVec⟩
        ((MapLookupMir.searchInput MapLookupMir.footprintSize (UInt64.ofNat footprint.size)).map
          fun n => ⟨n.toBitVec⟩)).cell.contents =
      (MapLookup.searchCharge (schedule cell.contents) (meter cell.contents)
        MapLookupMir.footprintSize footprint.size).2 at meterAfter
    rw [failed] at meterAfter
    rw [meterAfter, code]
    apply supply_checkpoint_failure_rolls_back earlier later _ reached
    simp [supplyHostStep, MapLookup.searchCharge] at failed ⊢
    rw [failed]
    simp [Except.map, Except.mapError]

/-- A comparison error at any visited footprint midpoint terminates the
import before the hit charge and ledger lookup. The footprint comparator's
last meter is available to the enclosing transaction. -/
theorem native_footprint_comparison_failure_stops_presence
    (env : Host) (caller : Caller) (word : U64)
    (schedule : Budget.Schedule) (meter charged : Budget.Meter)
    (footprint : Array (Key × Bool)) (ledger : Array (Key × Option Entry))
    (compareKey : MapLookup.KeyComparison Key) (error : HostError)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (projected : env.durableStorage =
      .ok (.Ok (runPresenceReads schedule meter footprint ledger compareKey).input))
    (paid : MapLookup.searchCharge schedule meter MapLookupMir.footprintSize footprint.size = (.ok (), charged))
    (failed : (MapLookup.search compareKey (footprint.map Prod.fst) charged).result = .error error) :
    let reads := runPresenceReads schedule meter footprint ledger compareKey
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      Aeneas.Std.bind (env.decorate error (some word)) (fun trap => packPresence caller (.Err trap)) ∧
    reads.entry = .ok none ∧ reads.meter = (MapLookup.search compareKey (footprint.map Prod.fst) charged).meter := by
  dsimp only
  rw [native_presence_uses_metered_reads env caller word schedule meter footprint ledger compareKey
    decode currentId allocation projected]
  have stopped := MapLookup.keyed_comparison_error_skips_hit paid failed (compare := compareKey)
  simp [runPresenceReads, stopped, MeteredPresenceReads.verdict]

open NativeStorageHas.Code.stellar_xdr.generated.ledger_key (LedgerKey)

/-- Use the decoded key and the current contract ID as the lookup query for
both native maps. The same comparator is reached from each array's search. -/
def runNativePersistentPresenceReads (schedule : Budget.Schedule) (meter : Budget.Meter)
    (footprint : Array (LedgerKey × Bool)) (ledger : Array (LedgerKey × Option Entry))
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId) (raw : ByteArray) :
    MeteredPresenceReads :=
  runPresenceReads schedule meter footprint ledger
    (MapLookup.compareContractData schedule (ScValCompare.compareProjected schedule depth remaining)
      contract raw .Persistent)

/-- Use temporary durability for the flash-loan flag's footprint and ledger
searches. A failed search or comparison returns the reached meter. -/
def runNativeTemporaryPresenceReads (schedule : Budget.Schedule) (meter : Budget.Meter)
    (footprint : Array (LedgerKey × Bool)) (ledger : Array (LedgerKey × Option Entry))
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId) (raw : ByteArray) :
    MeteredPresenceReads :=
  runPresenceReads schedule meter footprint ledger
    (MapLookup.compareContractData schedule (ScValCompare.compareProjected schedule depth remaining)
      contract raw .Temporary)

theorem native_temporary_presence_uses_contract_data_comparison
    (env : Host) (caller : Caller) (word : U64)
    (schedule : Budget.Schedule) (meter : Budget.Meter)
    (footprint : Array (LedgerKey × Bool)) (ledger : Array (LedgerKey × Option Entry))
    (depth : Nat) (remaining : MapLookup.ScValComparison)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (projected : env.durableStorage = .ok (.Ok
      (runNativeTemporaryPresenceReads schedule meter footprint ledger depth remaining contract raw).input)) :
    let reads := runNativeTemporaryPresenceReads schedule meter footprint ledger depth remaining contract raw
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Temporary =
      match reads.verdict with
      | .Ok found => packPresence caller (.Ok found)
      | .Err error => Aeneas.Std.bind (env.decorate error (some word))
          (fun trap => packPresence caller (.Err trap)) :=
  native_durable_presence_uses_metered_reads false env caller word schedule meter footprint ledger
    (MapLookup.compareContractData schedule (ScValCompare.compareProjected schedule depth remaining)
      contract raw .Temporary) decode currentId allocation projected

/-- A successful presence check reached a declared footprint entry. -/
private theorem presence_success_has_declared_access
    (ran : (runPresenceReads costs start footprint ledger compareKey).verdict = .Ok found) :
    ∃ writable checked, MapLookup.getByKey costs MapLookupMir.footprintSize footprint compareKey start =
      (.ok (some writable), checked) := by
  unfold runPresenceReads at ran
  rcases footprintRead : MapLookup.getByKey costs MapLookupMir.footprintSize footprint compareKey start
    with ⟨access, checked⟩
  cases access with
  | error error => simp [footprintRead, MeteredPresenceReads.verdict] at ran
  | ok access =>
    cases access with
    | none => simp [footprintRead, MeteredPresenceReads.verdict] at ran
    | some writable => exact ⟨writable, checked, rfl⟩

/-- A successful presence check reports whether the ordered ledger row
has a payload. Footprint, comparison and budget errors still propagate. -/
private theorem presence_reads_ordered_row
    {ledger : Array (LedgerKey × Option Entry)} {start : Budget.Meter}
    {compareKey : MapLookup.KeyComparison LedgerKey}
    (target : Nat) (fits : target < ledger.size)
    (ordered : ∀ i (inBounds : i < ledger.size) initial order,
      (compareKey ledger[i].1 initial).1 = .ok order → order = compare i target)
    (ran : (runPresenceReads costs start footprint ledger compareKey).verdict = .Ok found) :
    found = ledger[target].2.isSome := by
  unfold runPresenceReads at ran
  rcases footprintRead : MapLookup.getByKey costs MapLookupMir.footprintSize footprint compareKey start
    with ⟨access, checked⟩
  cases access with
  | error error => simp [footprintRead, MeteredPresenceReads.verdict] at ran
  | ok access =>
    cases access with
    | none => simp [footprintRead, MeteredPresenceReads.verdict] at ran
    | some writable =>
      rcases ledgerRead : MapLookup.getByKey costs MapLookupMir.storageSize ledger compareKey checked
        with ⟨result, charged⟩
      cases result with
      | error error => simp [footprintRead, ledgerRead, MeteredPresenceReads.verdict] at ran
      | ok value =>
        have selected := MapLookup.keyed_success_reads_target costs MapLookupMir.storageSize
          ledger compareKey checked target fits ordered (congrArg Prod.fst ledgerRead)
        subst value
        simpa [footprintRead, ledgerRead, MeteredPresenceReads.verdict] using ran.symm

private theorem presence_of_existing_row_ne_false
    {ledger : Array (LedgerKey × Option Entry)} {start : Budget.Meter}
    {compareKey : MapLookup.KeyComparison LedgerKey}
    (target : Nat) (fits : target < ledger.size)
    (present : ledger[target].2 = some entry)
    (ordered : ∀ i (inBounds : i < ledger.size) initial order,
      (compareKey ledger[i].1 initial).1 = .ok order → order = compare i target) :
    (runPresenceReads costs start footprint ledger compareKey).verdict ≠ .Ok false := by
  intro absent
  simpa [present] using presence_reads_ordered_row target fits ordered absent

/-- Tie the query used by both searches to the key constructed by the
extracted import. Inputs to the model include the live arrays, remaining
depth, and a comparator for XDR outside the decoded value model. -/
theorem native_persistent_presence_uses_contract_data_comparison
    (env : Host) (caller : Caller) (word : U64)
    (schedule : Budget.Schedule) (meter : Budget.Meter)
    (footprint : Array (LedgerKey × Bool)) (ledger : Array (LedgerKey × Option Entry))
    (depth : Nat) (remaining : MapLookup.ScValComparison)
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (projected : env.durableStorage = .ok (.Ok
      (runNativePersistentPresenceReads schedule meter footprint ledger depth remaining contract raw).input)) :
    let reads := runNativePersistentPresenceReads schedule meter footprint ledger depth remaining contract raw
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      match reads.verdict with
      | .Ok found => packPresence caller (.Ok found)
      | .Err error => Aeneas.Std.bind (env.decorate error (some word))
          (fun trap => packPresence caller (.Err trap)) :=
  native_presence_uses_metered_reads env caller word schedule meter footprint ledger
    (MapLookup.compareContractData schedule (ScValCompare.compareProjected schedule depth remaining)
      contract raw .Persistent)
    decode currentId allocation projected

private theorem compare_cost_kind : costType .MemCmp = MapLookupMir.compareKind := by
  apply Fin.ext
  change (IScalar.hcast .Usize (read_discriminant ContractCostType.MemCmp : I32)).val = 3
  rw [IScalar.hcast_val_eq]
  change ((3 : Int) % (2 ^ System.Platform.numBits)).toNat = 3
  rcases System.Platform.numBits_eq with bits | bits <;> rw [bits] <;> decide

/-- Address and durability share the native MemCmp charge. The projected
result and the meter after the charge agree, including budget exhaustion. -/
theorem native_key_comparison_charge_matches
    (cell : NativeBudget.RefCellEffects.Cell) (free : cell.borrowCount = 0) (size : UInt64) :
    let count : U64 := ⟨iterations.toBitVec⟩
    let bytes : Option U64 := some ⟨size.toBitVec⟩
    let receipt := NativeBudget.RefCellEffects.run cell .MemCmp count bytes
    let charged := MapLookup.fixedCompareCharge (schedule cell.contents) (meter cell.contents) size
    chargeResult charged.1 =
      Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell .MemCmp count bytes)
        (fun verdict => .ok (storageChargeVerdict verdict)) ∧
    meter receipt.cell.contents = charged.2 :=
  native_charge_callback_matches cell free .MemCmp MapLookupMir.compareKind compare_cost_kind
    iterations (some size)

/-- At any reached midpoint, an address comparison that exhausts the
budget returns the native charge's error and meter without another probe. -/
theorem native_address_charge_failure_stops_search
    (compareScVal : MapLookup.ScValComparison) (contract : MapLookup.ContractId) (raw : ByteArray)
    (cell : NativeBudget.RefCellEffects.Cell) (free : cell.borrowCount = 0)
    (keys : Array LedgerKey) (base size : Nat) (bound : base + size ≤ keys.size)
    (positive : 0 < size) (failure : Budget.MeterError) (charged : Budget.Meter)
    (atProbe : getElem keys (base + size / 2) (by omega) = .ContractData probe)
    (failed : MapLookup.fixedCompareCharge (schedule cell.contents) (meter cell.contents)
      MapLookupMir.addressSize = (.error failure, charged)) :
    let receipt := NativeBudget.RefCellEffects.run cell .MemCmp
      ⟨iterations.toBitVec⟩ (some ⟨MapLookupMir.addressSize.toBitVec⟩)
    MapLookup.searchRange (MapLookup.compareContractData (schedule cell.contents) compareScVal
        contract raw .Persistent) keys base size bound (meter cell.contents) =
      ⟨.error (MapLookup.meterError failure), meter receipt.cell.contents, [base + size / 2]⟩ := by
  dsimp only
  have meterAfter := (native_key_comparison_charge_matches cell free MapLookupMir.addressSize).2
  rw [failed] at meterAfter
  rw [meterAfter]
  apply MapLookup.midpoint_error_stops_search positive
  rw [atProbe]
  exact MapLookup.address_charge_error_stops_comparison failed

/-- A recursively derived ScVal error returns through the key comparator
before durability can charge. The search consumes its last meter. -/
theorem native_decoded_key_error_skips_durability
    (schedule : Budget.Schedule) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (raw : ByteArray)
    (inputMeter : Budget.Meter)
    (addressed : MapLookup.addressCharge schedule probe contract inputMeter = (.ok .eq, afterAddress))
    (probeDecoded : ScValDecode.decode probe.key = .ok decodedProbe)
    (queryDecoded : ScValDecode.decode raw = .ok decodedQuery)
    (failed : ScValCompare.compareValue schedule depth decodedProbe decodedQuery afterAddress =
      (.error error, compared)) :
    MapLookup.compareContractData schedule (ScValCompare.compareProjected schedule depth remaining)
      contract raw .Persistent (.ContractData probe) inputMeter = (.error error, compared) := by
  apply MapLookup.scval_comparison_error_skips_durability addressed
  rw [ScValCompare.projected_comparison_uses_decoded_values probeDecoded queryDecoded, failed]

/-- Connect the initial enforcing maps to the persistent import. A failed
admission returns its own error and meter without reaching the import. -/
def runInitialPersistentPresence (schedule : Budget.Schedule) (start : Budget.Meter)
    (effects : StorageAdmission.Effects) (ledgerNum : U32)
    (readOnly readWrite : List LedgerKey) (inputs : List StorageAdmission.LedgerInput)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId) (raw : ByteArray) :
    Except HostError MeteredPresenceReads × Budget.Meter :=
  let admission := effects.withContractComparison schedule depth remaining
  match (StorageAdmission.build schedule admission ledgerNum readOnly readWrite inputs).run start with
  | (.error error, meter) => (.error error, meter)
  | (.ok admitted, meter) =>
    let reads := runNativePersistentPresenceReads schedule meter admitted.footprint admitted.ledger
      depth remaining contract raw
    (.ok reads, reads.meter)

theorem initial_admission_failure_skips_presence
    (schedule : Budget.Schedule)
    (failed : (StorageAdmission.build schedule (effects.withContractComparison schedule depth remaining)
      ledgerNum readOnly readWrite inputs).run start =
      (.error error, afterAdmission)) :
    runInitialPersistentPresence schedule start effects ledgerNum readOnly readWrite inputs
      depth remaining contract raw = (.error error, afterAdmission) := by
  simp [runInitialPersistentPresence, failed]

/-- At an initial storage snapshot, the native import consumes the reads
computed from the admitted transaction inputs. The budget starts at the
constructors and excludes outer invocation charges. -/
theorem native_initial_presence_uses_admitted_rows
    (env : Host) (caller : Caller) (word : U64)
    (schedule : Budget.Schedule) (start afterAdmission : Budget.Meter)
    (effects : StorageAdmission.Effects) (ledgerNum : U32)
    (readOnly readWrite : List LedgerKey) (inputs : List StorageAdmission.LedgerInput)
    (depth : Nat) (remaining : MapLookup.ScValComparison)
    (admission : (StorageAdmission.build schedule (effects.withContractComparison schedule depth remaining)
      ledgerNum readOnly readWrite inputs).run start =
      (.ok admitted, afterAdmission))
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (projected : env.durableStorage = .ok (.Ok
      (runNativePersistentPresenceReads schedule afterAdmission admitted.footprint admitted.ledger
        depth remaining contract raw).input)) :
    let reads := runNativePersistentPresenceReads schedule afterAdmission admitted.footprint admitted.ledger
      depth remaining contract raw
    runInitialPersistentPresence schedule start effects ledgerNum readOnly readWrite inputs
      depth remaining contract raw = (.ok reads, reads.meter) ∧
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      match reads.verdict with
      | .Ok found => packPresence caller (.Ok found)
      | .Err error => Aeneas.Std.bind (env.decorate error (some word))
          (fun trap => packPresence caller (.Err trap)) := by
  refine ⟨?_, native_persistent_presence_uses_contract_data_comparison env caller word schedule afterAdmission
    admitted.footprint admitted.ledger depth remaining decode currentId allocation projected⟩
  simp [runInitialPersistentPresence, admission]

/-- Reads following a put, delete or TTL application use the rows and
meter that the mutation produced. A mutation error skips the read. -/
def runPresenceAfterMutation (costs : Budget.Schedule) (footprint : StorageAdmission.Rows Bool)
    (mutation : StorageMutation.MutationReceipt) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (raw : ByteArray) :
    Except HostError MeteredPresenceReads × Budget.Meter :=
  match mutation.result with
  | .error error => (.error error, mutation.meter)
  | .ok () =>
    let reads := runNativePersistentPresenceReads costs mutation.meter footprint mutation.rows
      depth remaining contract raw
    (.ok reads, reads.meter)

theorem failed_mutation_skips_presence
    (failed : mutation.result = .error error) :
    runPresenceAfterMutation costs footprint mutation depth remaining contract raw =
      (.error error, mutation.meter) := by
  simp [runPresenceAfterMutation, failed]

/-- Compose the actual row output of a successful storage mutation with
the Aeneas-translated presence import on the next access. -/
theorem native_presence_uses_mutated_rows
    (env : Host) (caller : Caller) (word : U64)
    (costs : Budget.Schedule) (footprint : StorageAdmission.Rows Bool)
    (mutation : StorageMutation.MutationReceipt) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (success : mutation.result = .ok ())
    (decode : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocation : env.budget.keyAllocation = .ok (.Ok ()))
    (projected : env.durableStorage = .ok (.Ok
      (runNativePersistentPresenceReads costs mutation.meter footprint mutation.rows
        depth remaining contract raw).input)) :
    let reads := runNativePersistentPresenceReads costs mutation.meter footprint mutation.rows
      depth remaining contract raw
    runPresenceAfterMutation costs footprint mutation depth remaining contract raw = (.ok reads, reads.meter) ∧
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      match reads.verdict with
      | .Ok found => packPresence caller (.Ok found)
      | .Err error => Aeneas.Std.bind (env.decorate error (some word))
          (fun trap => packPresence caller (.Err trap)) := by
  refine ⟨?_, native_persistent_presence_uses_contract_data_comparison env caller word costs mutation.meter
    footprint mutation.rows depth remaining decode currentId allocation projected⟩
  simp [runPresenceAfterMutation, success]

/-- Resume from the current enforcing maps using the same decoded
ContractData key for extension and the following persistent lookup. -/
def runNativePersistentTtl (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (footprint : StorageAdmission.Rows Bool) (ledger : StorageMutation.LedgerRows)
    (clock : StorageMutation.TtlClock) (threshold extendTo : U32)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (raw : ByteArray) (meter : Budget.Meter) : StorageMutation.MutationReceipt :=
  let compareKey := (effects.withContractComparison costs depth remaining).compare
  let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
  StorageMutation.extendTtl costs compareKey footprint ledger key clock threshold extendTo meter

/-- A successful TTL extension feeds the native presence import the computed
rows and meter. The import's key is tied to the same decoded value. -/
theorem native_presence_after_ttl_from_live_rows
    (env : Host) (caller : Caller) (word : U64)
    (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (footprint : StorageAdmission.Rows Bool) (ledger : StorageMutation.LedgerRows)
    (clock : StorageMutation.TtlClock) (threshold extendTo : U32)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (meter : Budget.Meter)
    (decoded : env.toStorageScVal word = .ok (.Ok raw))
    (currentId : env.currentContractId = .ok (.Ok contract))
    (allocated : env.budget.keyAllocation = .ok (.Ok ())) :
    let renewal := runNativePersistentTtl costs effects footprint ledger clock threshold extendTo
      depth remaining contract raw meter
    let reads := runNativePersistentPresenceReads costs renewal.meter footprint renewal.rows
      depth remaining contract raw
    renewal.result = .ok () →
    env.durableStorage = .ok (.Ok reads.input) →
    runPresenceAfterMutation costs footprint renewal depth remaining contract raw = (.ok reads, reads.meter) ∧
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Persistent =
      match reads.verdict with
      | .Ok found => packPresence caller (.Ok found)
      | .Err error => Aeneas.Std.bind (env.decorate error (some word))
          (fun trap => packPresence caller (.Err trap)) := by
  intro renewal reads success projected
  exact native_presence_uses_mutated_rows env caller word costs footprint renewal depth remaining
    success decoded currentId allocated projected

structure PersistentTtlView where
  footprint : StorageAdmission.Rows Bool
  ledger : StorageMutation.LedgerRows

/-- The native ledger's ordered row layout. Pool entries refer to the
current contract's persistent slots. Other rows carry their native inputs. -/
inductive PersistentTtlRow where
  | poolSlot (key : RuntimeVal) (envelope : ContractDataXdr.Envelope)
  | unchanged (key : LedgerKey) (entry : Option Entry)

structure PersistentTtlLayout where
  footprint : StorageAdmission.Rows Bool
  ledger : Array PersistentTtlRow

private def projectPoolRow (ctx : GuestLedger.StorageContext) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) :
    PersistentTtlRow → LedgerKey × Option Entry
  | .poolSlot key envelope =>
    (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent,
      (store (ctx.slot .persistent key)).map fun entry =>
        (envelope.withValue entry.value, entry.liveUntilLedger.map fun deadline => ⟨deadline.toBitVec⟩))
  | .unchanged key entry => (key, entry)

/-- Take the order and footprint from admission and materialize Pool rows
from the reached store, preserving the absent-slot representation. -/
def PersistentTtlLayout.project (layout : PersistentTtlLayout) (ctx : GuestLedger.StorageContext)
    (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) : PersistentTtlView :=
  ⟨layout.footprint, layout.ledger.map (projectPoolRow ctx contract store)⟩

def contractIdBytes (contract : MapLookup.ContractId) : ByteArray :=
  ⟨(contract.val.map fun byte => UInt8.ofBitVec byte.bv).toArray⟩

/-- Recover the ledger-entry envelope for an admitted Pool slot.
An absent entry has the envelope the Host gives a new persistent row. -/
def admittedPoolEnvelope (contract : MapLookup.ContractId) (key : RuntimeVal) :
    Option Entry → Option ContractDataXdr.Envelope
  | none => some (ContractDataXdr.freshPersistent (contractIdBytes contract) key)
  | some (bytes, _) => ContractDataXdr.readPersistentEnvelope (contractIdBytes contract) key bytes

private def recognizePoolRow (contract : MapLookup.ContractId) (row : LedgerKey × Option Entry) :
    PersistentTtlRow :=
  match row.1 with
  | .ContractData ⟨.Contract id, raw, .Persistent⟩ =>
    if id = contract then
      match ScValDecode.decode raw with
      | .ok key =>
        if ScValEncode.encode key = raw then
          match admittedPoolEnvelope contract key row.2 with
          | some envelope => .poolSlot key envelope
          | none => .unchanged row.1 row.2
        else .unchanged row.1 row.2
      | .error _ => .unchanged row.1 row.2
    else .unchanged row.1 row.2
  | _ => .unchanged row.1 row.2

/-- Identify the Pool's canonical keys in the admitted storage map without
changing the native row order or footprint. -/
def PersistentTtlLayout.fromAdmitted (admitted : StorageAdmission.Admitted)
    (contract : MapLookup.ContractId) : PersistentTtlLayout :=
  ⟨admitted.footprint, admitted.ledger.map (recognizePoolRow contract)⟩

theorem from_admitted_pool_slot (admitted : StorageAdmission.Admitted) (contract : MapLookup.ContractId)
    (key : RuntimeVal) (index : Nat) (inBounds : index < admitted.ledger.size)
    (row : admitted.ledger[index] =
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent, entry))
    (decoded : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (framed : admittedPoolEnvelope contract key entry = some envelope) :
    (PersistentTtlLayout.fromAdmitted admitted contract).ledger[index]'(by
      simpa [PersistentTtlLayout.fromAdmitted] using inBounds) = .poolSlot key envelope := by
  simp [PersistentTtlLayout.fromAdmitted, row, recognizePoolRow,
    NativeStorageHas.Bridge.contractDataKey, decoded, framed]

private theorem recognized_row_preserves_key (ctx : GuestLedger.StorageContext)
    (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) (row : LedgerKey × Option Entry) :
    (projectPoolRow ctx contract store (recognizePoolRow contract row)).1 = row.1 := by
  unfold recognizePoolRow
  split
  · rename_i id raw isContractData
    split
    · rename_i sameContract
      split
      · rename_i key _
        split
        · rename_i sameKey
          have sameLedgerKey :
              NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent =
                row.1 := by
            simpa [NativeStorageHas.Bridge.contractDataKey, sameKey, sameContract] using isContractData.symm
          split
          · exact sameLedgerKey
          · rfl
        · rfl
      · rfl
    · rfl
  · rfl

theorem projection_from_admitted_preserves_keys
    (admitted : StorageAdmission.Admitted) (ctx : GuestLedger.StorageContext) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) :
    let rows := (PersistentTtlLayout.fromAdmitted admitted contract).project ctx contract store
    rows.footprint = admitted.footprint ∧ rows.ledger.map Prod.fst = admitted.ledger.map Prod.fst := by
  refine ⟨rfl, ?_⟩
  unfold PersistentTtlLayout.project PersistentTtlLayout.fromAdmitted
  apply Array.ext
  · simp
  · intro index left right
    have inBounds : index < admitted.ledger.size := by simpa using right
    simpa using recognized_row_preserves_key ctx contract store admitted.ledger[index]

theorem projection_from_admitted_key_at (admitted : StorageAdmission.Admitted)
    (ctx : GuestLedger.StorageContext) (contract : MapLookup.ContractId) (store : GuestLedger.Store)
    (index : Nat) (inBounds : index < admitted.ledger.size) :
    (((PersistentTtlLayout.fromAdmitted admitted contract).project ctx contract store).ledger[index]'(by
      simpa [PersistentTtlLayout.project, PersistentTtlLayout.fromAdmitted] using inBounds)).1 =
      admitted.ledger[index].1 := by
  have preserved := (projection_from_admitted_preserves_keys admitted ctx contract store).2
  have atIndex := congrArg (fun keys : Array LedgerKey => keys[index]?) preserved
  have projectedBounds : index <
      ((PersistentTtlLayout.fromAdmitted admitted contract).project ctx contract store).ledger.size := by
    simpa [PersistentTtlLayout.project, PersistentTtlLayout.fromAdmitted] using inBounds
  have projectedRead := getElem?_pos
    ((PersistentTtlLayout.fromAdmitted admitted contract).project ctx contract store).ledger index projectedBounds
  have admittedRead := getElem?_pos admitted.ledger index inBounds
  simpa only [Array.getElem?_map, projectedRead, admittedRead, Option.map_some, Option.some.injEq] using atIndex

theorem persistent_projection_reads_reached_store
    (layout : PersistentTtlLayout) (ctx : GuestLedger.StorageContext) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store)
    (index : Nat) (inBounds : index < layout.ledger.size)
    (declared : layout.ledger[index] = .poolSlot key envelope) :
    (layout.project ctx contract store).ledger[index]'(by
      simpa [PersistentTtlLayout.project] using inBounds) =
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent,
        (store (ctx.slot .persistent key)).map fun entry =>
          (envelope.withValue entry.value, entry.liveUntilLedger.map fun deadline => ⟨deadline.toBitVec⟩)) := by
  simp [PersistentTtlLayout.project, projectPoolRow, declared]

/-- Reprojecting a declared slot after a write uses the new payload and
the TTL retained or initialized by the storage write. -/
theorem persistent_projection_after_write
    (layout : PersistentTtlLayout) (ctx : GuestLedger.StorageContext) (contract : MapLookup.ContractId)
    (before after : GuestLedger.Store)
    (index : Nat) (inBounds : index < layout.ledger.size)
    (declared : layout.ledger[index] = .poolSlot key envelope)
    (writable : Storage.enforce ctx (ctx.slot .persistent key) .readWrite = .ok ())
    (written : Storage.putContractData ctx before .persistent key value = .ok after) :
    let ttl := (before (ctx.slot .persistent key)).elim (some ctx.persistentMinLiveUntil) Storage.Entry.liveUntilLedger
    (layout.project ctx contract after).ledger[index]'(by
      simpa [PersistentTtlLayout.project] using inBounds) =
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent,
        some (envelope.withValue value, ttl.map fun deadline => ⟨deadline.toBitVec⟩)) := by
  rw [Storage.put_contract_data_spec, writable] at written
  cases written
  rw [persistent_projection_reads_reached_store layout ctx contract _ index inBounds declared]
  simp [Storage.Context.ttlForNewEntry]

def isPersistentKey (contract : MapLookup.ContractId) (raw : ByteArray) : LedgerKey → Bool
  | .ContractData entry =>
    match entry.durability with
    | .Persistent => MapLookup.addressAgainstContract entry.contract contract == .eq && entry.key == raw
    | .Temporary => false
  | _ => false

theorem is_persistent_key_canonical (contract : MapLookup.ContractId) (raw : ByteArray) :
    isPersistentKey contract raw
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent) = true := by
  have self : ∀ values : List U8,
      List.compareLex (fun a b : U8 => compare a.val b.val) values values = .eq := by
    intro values
    induction values with
    | nil => rfl
    | cons head rest ih => simpa [List.compareLex_cons_cons] using ih
  simp [isPersistentKey, NativeStorageHas.Bridge.contractDataKey, MapLookup.addressAgainstContract, self]

theorem persistent_key_matches_iff (contract : MapLookup.ContractId) (raw : ByteArray)
    (key : LedgerKey) :
    isPersistentKey contract raw key = true ↔
      key = NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent := by
  refine ⟨?_, fun same => same ▸ is_persistent_key_canonical contract raw⟩
  intro matched
  cases key <;> try contradiction
  rename_i entry
  obtain ⟨owner, actual, durability⟩ := entry
  cases durability <;> try contradiction
  cases owner <;> try (simp [isPersistentKey, MapLookup.addressAgainstContract] at matched)
  rename_i id
  have equalLists : ∀ a b : List U8,
      List.compareLex (fun x y : U8 => compare x.val y.val) a b = .eq → a = b := by
    intro a
    induction a with
    | nil =>
      intro b same
      cases b
      · rfl
      · cases same
    | cons x xs ih =>
      intro b same
      cases b with
      | nil => cases same
      | cons y ys =>
        rw [List.compareLex_cons_cons] at same
        cases head : compare x.val y.val <;> simp [head] at same
        have xy : x = y := UScalar.eq_of_val_eq (Nat.compare_eq_eq.mp head)
        rw [xy, ih ys same]
  obtain ⟨sameOwner, sameKey⟩ := matched
  have contractEq : id = contract := Aeneas.Std.Array.ext _ _ (equalLists _ _ sameOwner)
  simp [NativeStorageHas.Bridge.contractDataKey, contractEq, sameKey]

/-- Every checkpoint projects the same admitted keys. If admission has
distinct keys, each canonical Pool row remains unique as payloads and TTLs change. -/
theorem projection_from_admitted_key_unique (admitted : StorageAdmission.Admitted)
    (ctx : GuestLedger.StorageContext) (contract : MapLookup.ContractId) (store : GuestLedger.Store)
    (raw : ByteArray) (target : Nat) (inBounds : target < admitted.ledger.size)
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (targetKey : admitted.ledger[target].1 =
      NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent) :
    let rows := ((PersistentTtlLayout.fromAdmitted admitted contract).project ctx contract store).ledger
    ∀ index (fits : index < rows.size), isPersistentKey contract raw rows[index].1 = true → index = target := by
  intro rows index fits matched
  have admittedFits : index < admitted.ledger.size := by
    simpa [rows, PersistentTtlLayout.project, PersistentTtlLayout.fromAdmitted] using fits
  have same := (persistent_key_matches_iff contract raw rows[index].1).mp matched
  rw [projection_from_admitted_key_at admitted ctx contract store index admittedFits, ← targetKey] at same
  have indexFits : index < (admitted.ledger.map Prod.fst).toList.length := by simpa using admittedFits
  have targetFits : target < (admitted.ledger.map Prod.fst).toList.length := by simpa using inBounds
  apply (distinct.getElem_inj (hi := indexFits) (hj := targetFits)).mp
  simpa using same

def persistentDeadline (rows : StorageMutation.LedgerRows)
    (contract : MapLookup.ContractId) (raw : ByteArray) : Option UInt32 := do
  let (_, stored) ← rows.find? (fun row => isPersistentKey contract raw row.1)
  let (_, liveUntil) ← stored
  liveUntil.map fun deadline => UInt32.ofNat deadline.val

def runPoolPersistentRenewal (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (rows : PersistentTtlView) (clock : StorageMutation.TtlClock) (depth : Nat)
    (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId) (raw : ByteArray)
    (current : Budget.Meter) : StorageMutation.MutationReceipt :=
  match Budget.bulkCharge costs current kind iterations input with
  | (.error failure, charged) => ⟨.error (allocationError failure), rows.ledger, charged⟩
  | (.ok (), charged) =>
    runNativePersistentTtl costs effects rows.footprint rows.ledger clock
      ⟨518400⟩ ⟨3110400⟩ depth remaining contract raw charged

/-- The native durable key allocation is shared by presence and renewal.
A failed allocation prevents all TTL reads and leaves the ledger rows unchanged. -/
theorem pool_persistent_renewal_allocation_failure {costs current effects rows clock depth remaining
    contract raw failure charged}
    (failed : Budget.bulkCharge costs current kind iterations input = (.error failure, charged)) :
    runPoolPersistentRenewal costs effects rows clock depth remaining contract raw current =
      ⟨.error (allocationError failure), rows.ledger, charged⟩ := by
  simp [runPoolPersistentRenewal, failed]

theorem pool_persistent_renewal_after_read
    {costs current effects rows clock depth remaining contract raw allocated charged bytes old maximum candidate}
    (allocation : Budget.bulkCharge costs current kind iterations input = (.ok (), allocated))
    (read : let compare := (effects.withContractComparison costs depth remaining).compare
      let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
      StorageMutation.readTtlSlot costs compare rows.footprint rows.ledger key allocated =
        (.ok (bytes, some old), charged))
    (live : clock.sequence.val ≤ old.val)
    (maxFits : StorageMutation.checkedDeadline clock.sequence (clock.maxEntryTtl.val - 1) = some maximum)
    (candidateFits : StorageMutation.checkedDeadline clock.sequence 3110400 = some candidate) :
    let compare := (effects.withContractComparison costs depth remaining).compare
    let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
    runPoolPersistentRenewal costs effects rows clock depth remaining contract raw current =
      if old.val - clock.sequence.val ≤ 518400 then
        StorageMutation.applyTtl costs compare rows.ledger key bytes old
          (if maximum.val < candidate.val then maximum else candidate) charged
      else ⟨.ok (), rows.ledger, charged⟩ := by
  dsimp only at read ⊢
  simp only [runPoolPersistentRenewal, allocation, runNativePersistentTtl]
  have valid : (⟨518400⟩ : U32).val ≤ (⟨3110400⟩ : U32).val := by
    change 518400 ≤ 3110400
    decide
  exact StorageMutation.persistent_ttl_after_live_read valid read live maxFits candidateFits

private theorem persistentDeadline_of_unique_row {contract raw index bytes}
    {rows : StorageMutation.LedgerRows} {deadline : U32}
    (inBounds : index < rows.size)
    (row : rows[index] = (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent,
      some (bytes, some deadline)))
    (matchedKey : isPersistentKey contract raw rows[index].1 = true)
    (unique : ∀ i (hi : i < rows.size), isPersistentKey contract raw rows[i].1 = true → i = index) :
    persistentDeadline rows contract raw = some (UInt32.ofNat deadline.val) := by
  let predicate := fun (row : LedgerKey × Option Entry) => isPersistentKey contract raw row.1
  have existsRow : (rows.find? predicate).isSome :=
    Array.find?_isSome.mpr ⟨rows[index], Array.getElem_mem inBounds, matchedKey⟩
  cases found : rows.find? predicate with
  | none => simp [found] at existsRow
  | some observed =>
    have matched := Array.find?_some found
    obtain ⟨i, hi, atIndex⟩ := Array.mem_iff_getElem.mp (Array.mem_of_find?_eq_some found)
    have same := unique i hi (by simpa only [atIndex] using matched)
    subst i
    change (do
      let (_, stored) ← rows.find? predicate
      let (_, ttl) ← stored
      ttl.map fun (deadline : U32) => UInt32.ofNat deadline.val) = _
    simp [found, ← atIndex, row]

private theorem persistentDeadline_after_replacement {contract raw index bytes}
    {rows : StorageMutation.LedgerRows} {deadline : U32}
    (inBounds : index < rows.size)
    (matched : isPersistentKey contract raw
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent) = true)
    (unique : ∀ i (hi : i < rows.size), isPersistentKey contract raw rows[i].1 = true → i = index) :
    persistentDeadline (rows.setIfInBounds index
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent, some (bytes, some deadline)))
      contract raw = some (UInt32.ofNat deadline.val) := by
  apply persistentDeadline_of_unique_row (bytes := bytes) (deadline := deadline)
    (inBounds := by simpa using inBounds)
  · simp
  · simpa using matched
  · intro i hi found
    by_contra different
    have oldFits : i < rows.size := by simpa using hi
    rw [Array.getElem_setIfInBounds_ne oldFits (Ne.symm different)] at found
    exact different (unique i oldFits found)

def poolRenewedDeadline (time : Storage.LedgerTime) (old : UInt32) : UInt32 :=
  let candidate := min (time.sequence.toNat + 3110400) time.maxLiveUntil.toNat
  if old.toNat - time.sequence.toNat ≤ 518400 ∧ old.toNat < candidate
    then UInt32.ofNat candidate else old

theorem native_pool_deadline_matches_typed
    (time : Storage.LedgerTime) (clock : StorageMutation.TtlClock)
    (old : UInt32) (maximum candidate : U32)
    (sequence : clock.sequence.val = time.sequence.toNat)
    (maximumIsLiveUntil : maximum.val = time.maxLiveUntil.toNat)
    (candidateIsTarget : candidate.val = time.sequence.toNat + 3110400) :
    let clamped := if maximum.val < candidate.val then maximum else candidate
    UInt32.ofNat (if old.toNat - clock.sequence.val ≤ 518400 ∧ old.toNat < clamped.val
      then clamped.val else old.toNat) = poolRenewedDeadline time old := by
  have clamped : (if maximum.val < candidate.val then maximum else candidate).val =
      min (time.sequence.toNat + 3110400) time.maxLiveUntil.toNat := by
    by_cases smaller : maximum.val < candidate.val
    · simp [smaller, ← maximumIsLiveUntil, ← candidateIsTarget, min_eq_right smaller.le]
    · simp [smaller, ← maximumIsLiveUntil, ← candidateIsTarget, min_eq_left (Nat.le_of_not_gt smaller)]
  dsimp only
  rw [clamped, sequence, poolRenewedDeadline]
  split <;> simp

/-- Recover the expiry from the row actually returned by the metered
renewal. The row stays at its original index when a reached insertion
updates it. The comparison and read witnesses are for the same key. -/
theorem persistentDeadline_from_live_read
    {costs : Budget.Schedule} {compareKey : StorageAdmission.KeyOrder}
    {rows : StorageMutation.LedgerRows} {footprint : StorageAdmission.Rows Bool}
    {index : Nat} {contract : MapLookup.ContractId} {raw bytes : ByteArray}
    {clock : StorageMutation.TtlClock} {threshold extendTo old maximum candidate : U32}
    {meter charged : Budget.Meter}
    (valid : threshold.val ≤ extendTo.val)
    (inBounds : index < rows.size)
    (row : rows[index] = (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent,
      some (bytes, some old)))
    (matched : isPersistentKey contract raw rows[index].1 = true)
    (unique : ∀ i (hi : i < rows.size), isPersistentKey contract raw rows[i].1 = true → i = index)
    (read : let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
      StorageMutation.readTtlSlot costs compareKey footprint rows key meter = (.ok (bytes, some old), charged))
    (live : clock.sequence.val ≤ old.val)
    (maxFits : StorageMutation.checkedDeadline clock.sequence (clock.maxEntryTtl.val - 1) = some maximum)
    (candidateFits : StorageMutation.checkedDeadline clock.sequence extendTo.val = some candidate)
    (ordered :
      let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
      ∀ i (inBounds : i < rows.size) initial order,
        (compareKey key rows[i].1 initial).1 = .ok order → order = compare i index) :
    let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
    let renewal := StorageMutation.extendTtl costs compareKey footprint rows key clock threshold extendTo meter
    let clamped := if maximum.val < candidate.val then maximum else candidate
    renewal.result = .ok () →
    persistentDeadline renewal.rows contract raw =
      some (UInt32.ofNat (if old.val - clock.sequence.val ≤ threshold.val ∧ old.val < clamped.val
        then clamped.val else old.val)) := by
  intro key renewal clamped accepted
  have policy := StorageMutation.persistent_ttl_after_live_read valid read live maxFits candidateFits
  change renewal = (if old.val - clock.sequence.val ≤ threshold.val then
    StorageMutation.applyTtl costs compareKey rows key bytes old clamped charged
    else ⟨.ok (), rows, charged⟩) at policy
  rw [policy] at accepted ⊢
  by_cases reached : old.val - clock.sequence.val ≤ threshold.val
  · by_cases increase : old.val < clamped.val
    · simp only [reached, increase, true_and, ite_true, StorageMutation.applyTtl,
        StorageMutation.commitInsert] at accepted ⊢
      cases inserted : (StorageAdmission.insert costs MapLookupMir.storageSize compareKey rows key
          (some (bytes, some clamped))).run charged with
      | mk outcome finalMeter =>
        cases outcome with
        | error error => simp [inserted] at accepted
        | ok updated =>
          have replaced := StorageAdmission.insert_success_replaces_ordered_row costs
            MapLookupMir.storageSize compareKey rows key (some (bytes, some clamped)) index inBounds ordered inserted
          subst updated
          have matchedKey : isPersistentKey contract raw key = true := by
            simpa only [row] using matched
          simpa only [inserted] using
            persistentDeadline_after_replacement (bytes := bytes) (deadline := clamped) inBounds matchedKey unique
    · simpa only [reached, increase, true_and, ite_true, ite_false, StorageMutation.applyTtl]
        using persistentDeadline_of_unique_row inBounds row matched unique
  · simpa only [reached, false_and, ite_false] using persistentDeadline_of_unique_row inBounds row matched unique

/-- Normalize the typed renewal to a single live-slot update, including
the above-threshold and no-increase cases. -/
theorem typed_pool_renewal_uses_deadline (ctx : GuestLedger.Context)
    (store : GuestLedger.Store) (key value : RuntimeVal) (old : UInt32)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readOnly = .ok ())
    (present : store (ctx.storage.slot .persistent key) = some ⟨value, some old⟩)
    (live : ctx.time.sequence.toNat ≤ old.toNat) :
    Storage.extendContractDataTtl ctx.storage store ctx.time .persistent key 518400 3110400 =
      .ok (Storage.updateSlot store (ctx.storage.slot .persistent key)
        (some ⟨value, some (poolRenewedDeadline ctx.time old)⟩)) := by
  let candidate := min (ctx.time.sequence.toNat + 3110400) ctx.time.maxLiveUntil.toNat
  have fits : candidate < 2 ^ 32 :=
    (min_le_right _ _).trans_lt ctx.time.maxLiveUntil.toBitVec.isLt
  have natCandidate : (UInt32.ofNat candidate).toNat = candidate := by
    change candidate % 2^32 = candidate
    exact Nat.mod_eq_of_lt fits
  have unchanged : Storage.updateSlot store (ctx.storage.slot .persistent key)
      (some ⟨value, some old⟩) = store := by
    funext slot
    by_cases same : slot = ctx.storage.slot .persistent key
    · subst slot
      simp [present]
    · exact Storage.update_slot_other _ _ _ _ same
  have prepared : Storage.prepareTtl ctx.storage store ctx.time
      (ctx.storage.slot .persistent key) 3110400 = .ok ⟨value, old⟩ := by
    simp only [Storage.prepareTtl, readable, present, Nat.not_lt_of_ge live, ite_false]
    rfl
  have durable : Storage.Durability.persistent ≠ .instance := by decide
  have valid : ¬ (3110400 : UInt32).toNat < (518400 : UInt32).toNat := by decide
  rw [Storage.extend_contract_data_ttl_spec, ite_eq_right durable, ite_eq_right valid, prepared]
  have thresholdNat : (518400 : UInt32).toNat = 518400 := rfl
  have extendToNat : (3110400 : UInt32).toNat = 3110400 := rfl
  simp only [Except.map, Storage.TtlEntry.remaining, thresholdNat, extendToNat, poolRenewedDeadline]
  dsimp only [candidate] at natCandidate
  generalize min (ctx.time.sequence.toNat + 3110400) ctx.time.maxLiveUntil.toNat = clamped
    at natCandidate ⊢
  by_cases reached : old.toNat - ctx.time.sequence.toNat ≤ 518400
  · by_cases increase : old.toNat < clamped
    · rw [ite_eq_left reached, ite_eq_left (And.intro reached increase)]
      simp only [Storage.applyTtl, natCandidate, ite_eq_left increase]
    · have noIncrease : ¬ (old.toNat - ctx.time.sequence.toNat ≤ 518400 ∧ old.toNat < clamped) :=
        fun decision => increase decision.2
      rw [ite_eq_left reached, ite_eq_right noIncrease, unchanged]
      simp only [Storage.applyTtl, natCandidate, ite_eq_right increase]
  · have noIncrease : ¬ (old.toNat - ctx.time.sequence.toNat ≤ 518400 ∧ old.toNat < clamped) :=
      fun decision => reached decision.1
    rw [ite_eq_right reached, ite_eq_right noIncrease, unchanged]

/-- Source checkpoint for the legacy persistent renewals in Pool Supply.
Resolve the native rows from the store reached by the earlier checkpoints.
On success, project the renewed deadline onto the same typed slot. -/
def nativePersistentTtlCheckpoint (ctx : GuestLedger.Context) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (clock : StorageMutation.TtlClock) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key : RuntimeVal) : SupplyHostOp :=
  .meteredStorage fun store current =>
    let raw := ScValEncode.encode key
    let rows := layout.project ctx.storage contract store
    let renewal := runPoolPersistentRenewal costs effects rows clock depth remaining contract raw current
    match renewal.result with
    | .error error => (.error (nativePresenceTrap error), renewal.meter)
    | .ok () =>
      let slot := ctx.storage.slot .persistent key
      let updated := do
        let entry ← store slot
        let deadline ← persistentDeadline renewal.rows contract raw
        pure (Storage.updateSlot store slot (some {entry with liveUntilLedger := some deadline}))
      ((match updated with
        | some next => .ok next
        | none => .error (nativePresenceTrap internalError)), renewal.meter)

/-- A successful checkpoint changes only the target slot's deadline and
uses the native renewal's resulting meter. -/
theorem native_persistent_ttl_success_changes_only_deadline
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (clock : StorageMutation.TtlClock)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (key : RuntimeVal) (before after : MeteredEffects)
    (current charged : Budget.Meter)
    (succeeded : supplyHostStep ctx address costs before current
      (nativePersistentTtlCheckpoint ctx costs effects layout clock depth remaining
        contract key) = (.ok after, charged)) :
    let raw := ScValEncode.encode key
    let slot := ctx.storage.slot .persistent key
    let renewal := runPoolPersistentRenewal costs effects
      (layout.project ctx.storage contract before.accounting.store)
      clock depth remaining contract raw current
    after.accounting.events = before.accounting.events ∧ after.contractTtl = before.contractTtl ∧
    charged = renewal.meter ∧ renewal.result = .ok () ∧
    (∃ entry deadline,
      before.accounting.store slot = some entry ∧
      persistentDeadline renewal.rows contract raw = some deadline ∧
      after.accounting.store slot = some {entry with liveUntilLedger := some deadline}) ∧
    (∀ other, other ≠ slot → after.accounting.store other = before.accounting.store other) := by
  let slot := ctx.storage.slot .persistent key
  let renewal := runPoolPersistentRenewal costs effects
    (layout.project ctx.storage contract before.accounting.store)
    clock depth remaining contract (ScValEncode.encode key) current
  cases result : renewal.result with
  | error error =>
    dsimp only [renewal] at result
    simp [supplyHostStep, nativePersistentTtlCheckpoint, result, Except.map] at succeeded
  | ok accepted =>
    cases accepted
    dsimp only [renewal] at result
    cases entryAt : before.accounting.store slot with
    | none =>
      dsimp only [slot] at entryAt
      simp [supplyHostStep, nativePersistentTtlCheckpoint, result, entryAt, Except.map] at succeeded
    | some entry =>
      dsimp only [slot] at entryAt
      cases deadlineAt : persistentDeadline renewal.rows contract (ScValEncode.encode key) with
      | none =>
        dsimp only [renewal] at deadlineAt
        simp [supplyHostStep, nativePersistentTtlCheckpoint, result, entryAt, deadlineAt, Except.map] at succeeded
      | some deadline =>
        dsimp only [renewal] at deadlineAt
        simp [supplyHostStep, nativePersistentTtlCheckpoint, result, entryAt, deadlineAt, Except.map] at succeeded
        obtain ⟨rfl, rfl⟩ := succeeded
        refine ⟨rfl, rfl, rfl, result, ⟨entry, deadline, entryAt, deadlineAt, Storage.update_slot_same ..⟩, ?_⟩
        intro other different
        exact Storage.update_slot_other _ _ _ _ different

/-- Local correspondence between the metered checkpoint and the typed
Supply effect once the selected native row yields the common deadline. -/
theorem native_renewal_refines_typed_effect
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (clock : StorageMutation.TtlClock) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key value : RuntimeVal) (old : UInt32)
    (before after : MeteredEffects) (current charged : Budget.Meter)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readOnly = .ok ())
    (present : before.accounting.store (ctx.storage.slot .persistent key) = some ⟨value, some old⟩)
    (live : ctx.time.sequence.toNat ≤ old.toNat)
    (succeeded : supplyHostStep ctx address costs before current
      (nativePersistentTtlCheckpoint ctx costs effects layout clock depth remaining
        contract key) = (.ok after, charged))
    (deadline :
      let raw := ScValEncode.encode key
      let renewal := runPoolPersistentRenewal costs effects
        (layout.project ctx.storage contract before.accounting.store) clock depth remaining contract raw current
      persistentDeadline renewal.rows contract raw = some (poolRenewedDeadline ctx.time old)) :
    supplyHostStep ctx address costs before current (.renewPersistent key) = (.ok after, current) := by
  obtain ⟨events, ttl, _, _, ⟨entry, observed, prior, selected, stored⟩, frame⟩ :=
    native_persistent_ttl_success_changes_only_deadline ctx address costs effects layout clock depth remaining
      contract key before after current charged succeeded
  dsimp only at deadline selected prior stored frame
  rw [deadline] at selected
  rw [present] at prior
  cases prior
  cases selected
  have store : after.accounting.store = Storage.updateSlot before.accounting.store
      (ctx.storage.slot .persistent key) (some ⟨value, some (poolRenewedDeadline ctx.time old)⟩) := by
    funext slot
    by_cases same : slot = ctx.storage.slot .persistent key
    · subst slot
      simpa only [Storage.update_slot_same] using stored
    · rw [Storage.update_slot_other _ _ _ _ same]
      exact frame slot same
  simp [supplyHostStep, typed_pool_renewal_uses_deadline ctx _ key value old readable present live,
    Except.map, Except.mapError, ← store]
  cases before
  cases after
  cases_type* PoolSupplyHost.Effects
  simp_all

/-- A successful native renewal of a projected live slot reconstructs
the typed Supply effect using the same store and clock. The read and
any search for the write are derived from the native receipt. -/
theorem native_renewal_refines_projected_slot
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (clock : StorageMutation.TtlClock) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key : RuntimeVal) (before after : MeteredEffects)
    (current charged : Budget.Meter)
    (sequence : clock.sequence.val = ctx.time.sequence.toNat)
    (maximum : clock.sequence.val + (clock.maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readOnly = .ok ())
    (index : Nat) (inBounds : index < layout.ledger.size)
    (declared : layout.ledger[index] = .poolSlot key envelope)
    (unique : let rows := (layout.project ctx.storage contract before.accounting.store).ledger
      ∀ i (hi : i < rows.size), isPersistentKey contract (ScValEncode.encode key) rows[i].1 = true → i = index)
    (ordered : let rows := (layout.project ctx.storage contract before.accounting.store).ledger
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
      let compareKey := (effects.withContractComparison costs depth remaining).compare nativeKey
      ∀ i (hi : i < rows.size) initial order, (compareKey rows[i].1 initial).1 = .ok order →
        order = compare i index)
    (succeeded : supplyHostStep ctx address costs before current
      (nativePersistentTtlCheckpoint ctx costs effects layout clock depth remaining
        contract key) = (.ok after, charged)) :
    supplyHostStep ctx address costs before current (.renewPersistent key) = (.ok after, current) := by
  let raw := ScValEncode.encode key
  let slot := ctx.storage.slot .persistent key
  let view := layout.project ctx.storage contract before.accounting.store
  let compareKey := (effects.withContractComparison costs depth remaining).compare
  let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
  let threshold : U32 := ⟨518400⟩
  let extendTo : U32 := ⟨3110400⟩
  have valid : threshold.val ≤ extendTo.val := by
    change 518400 ≤ 3110400
    decide
  have ran := (native_persistent_ttl_success_changes_only_deadline ctx address costs effects layout
    clock depth remaining contract key before after current charged succeeded).2.2.2.1
  change (runPoolPersistentRenewal costs effects view clock depth remaining contract raw current).result = .ok () at ran
  cases allocation : Budget.bulkCharge costs current kind iterations input with
  | mk outcome allocated =>
    cases outcome with
    | error failure => simp [runPoolPersistentRenewal, allocation] at ran
    | ok accepted =>
      cases accepted
      rw [runPoolPersistentRenewal, allocation] at ran
      change (StorageMutation.extendTtl costs compareKey view.footprint view.ledger nativeKey
        clock threshold extendTo allocated).result = .ok () at ran
      obtain ⟨bytes, old, readMeter, maxDeadline, candidate, read, live, maxFits, candidateFits⟩ :=
        StorageMutation.persistent_ttl_success_reads_and_checks valid ran
      have validIndex : index < view.ledger.size := by
        simpa [view, PersistentTtlLayout.project] using inBounds
      have readAt := StorageMutation.read_ttl_success_reads_ordered_row index validIndex ordered read
      have projected := persistent_projection_reads_reached_store layout ctx.storage contract
        before.accounting.store index inBounds declared
      change view.ledger[index]'validIndex = _ at projected
      have nativeRow : view.ledger[index]'validIndex = (nativeKey, some (bytes, some old)) := by
        have foundKey : (view.ledger[index]'validIndex).1 = nativeKey := congrArg Prod.fst projected
        exact Prod.ext foundKey readAt
      have matched : isPersistentKey contract raw view.ledger[index].1 = true := by
        rw [nativeRow]
        exact is_persistent_key_canonical contract raw
      have deadline := persistentDeadline_from_live_read valid validIndex nativeRow matched unique
        read live maxFits candidateFits ordered ran
      rw [projected] at readAt
      cases present : before.accounting.store slot with
      | none =>
        change before.accounting.store (ctx.storage.slot .persistent key) = none at present
        simp [present] at readAt
      | some entry =>
        obtain ⟨value, ttl⟩ := entry
        change before.accounting.store (ctx.storage.slot .persistent key) = _ at present
        cases oldAt : ttl with
        | none => simp [present, oldAt] at readAt
        | some typedOld =>
          simp only [present, oldAt, Option.map_some, Option.some.injEq, Prod.mk.injEq] at readAt
          have oldNat : old.val = typedOld.toNat := by rw [← readAt.2]; rfl
          have typedLive : ctx.time.sequence.toNat ≤ typedOld.toNat := by
            simpa only [sequence, oldNat] using live
          have maxNat := (StorageMutation.checked_deadline_value maxFits).trans maximum
          have candidateNat : candidate.val = ctx.time.sequence.toNat + 3110400 := by
            rw [StorageMutation.checked_deadline_value candidateFits, sequence]
            rfl
          have expected := native_pool_deadline_matches_typed ctx.time clock typedOld maxDeadline candidate
            sequence maxNat candidateNat
          dsimp only at deadline expected
          rw [oldNat, show threshold.val = 518400 from rfl, expected] at deadline
          apply native_renewal_refines_typed_effect ctx address costs effects layout clock depth remaining
            contract key value typedOld before after current charged readable (by simpa only [oldAt] using present)
            typedLive succeeded
          dsimp only
          simpa only [runPoolPersistentRenewal, allocation, runNativePersistentTtl] using deadline

def poolWriteEnvelope (layout : PersistentTtlLayout) (key : RuntimeVal) :
    Option ContractDataXdr.Envelope :=
  layout.ledger.findSome? fun
    | .poolSlot other envelope => if key = other then some envelope else none
    | .unchanged _ _ => none

private def poolWriteTtl (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (key : RuntimeVal) : Option UInt32 :=
  (store (ctx.slot .persistent key)).elim (some ctx.persistentMinLiveUntil) Storage.Entry.liveUntilLedger

private def poolWriteEntry (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (key value : RuntimeVal) (envelope : ContractDataXdr.Envelope) : StorageMutation.WriteValue :=
  ⟨(envelope.withValue value, (poolWriteTtl ctx store key).map fun ttl => ⟨ttl.toBitVec⟩), true⟩

/-- The enforcing Storage::put tail of a Pool state write. This starts
after the SDK import has built the key and prepared the replacement entry.
The reached store determines its retained TTL and the admitted XDR
envelope determines its serialized payload. -/
def runPoolPersistentWrite (ctx : GuestLedger.StorageContext) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) (key value : RuntimeVal) (meter : Budget.Meter) :
    StorageMutation.MutationReceipt :=
  let view := layout.project ctx contract store
  match poolWriteEnvelope layout key with
  | none => ⟨.error internalError, view.ledger, meter⟩
  | some envelope =>
    let order := (effects.withContractComparison costs depth remaining).compare
    let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
    StorageMutation.put costs order view.footprint view.ledger nativeKey
      (some (poolWriteEntry ctx store key value envelope)) meter

/-- The successful native write installs exactly the entry projected from
the typed write. It uses the original ordered slot with its retained TTL. -/
theorem native_pool_write_replaces_typed_row
    (ctx : GuestLedger.StorageContext) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (before after : GuestLedger.Store) (key value : RuntimeVal) (meter : Budget.Meter)
    (index : Nat) (inBounds : index < layout.ledger.size)
    (declared : layout.ledger[index] = .poolSlot key envelope)
    (selected : poolWriteEnvelope layout key = some envelope)
    (writable : Storage.enforce ctx (ctx.slot .persistent key) .readWrite = .ok ())
    (written : Storage.putContractData ctx before .persistent key value = .ok after)
    (ordered :
      let rows := (layout.project ctx contract before).ledger
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
      let order := (effects.withContractComparison costs depth remaining).compare nativeKey
      ∀ i (fits : i < rows.size) initial result, (order rows[i].1 initial).1 = .ok result →
        result = compare i index)
    (ran : (runPoolPersistentWrite ctx costs effects layout depth remaining contract before key value meter).result =
      .ok ()) :
    (runPoolPersistentWrite ctx costs effects layout depth remaining contract before key value meter).rows =
      (layout.project ctx contract before).ledger.setIfInBounds index
        ((layout.project ctx contract after).ledger[index]'(by
          simpa [PersistentTtlLayout.project] using inBounds)) := by
  have fits : index < (layout.project ctx contract before).ledger.size := by
    simpa [PersistentTtlLayout.project] using inBounds
  simp only [runPoolPersistentWrite, selected] at ran ⊢
  rw [StorageMutation.put_value_success_replaces_ordered_row index fits ordered ran,
    persistent_projection_after_write layout ctx contract before after index inBounds declared writable written]
  rfl

theorem native_pool_write_failure_preserves_rows
    {ctx costs effects layout depth remaining contract store key value meter error}
    (denied : (runPoolPersistentWrite ctx costs effects layout depth remaining contract store key value meter).result =
      .error error) :
    (runPoolPersistentWrite ctx costs effects layout depth remaining contract store key value meter).rows =
      (layout.project ctx contract store).ledger := by
  unfold runPoolPersistentWrite at denied ⊢
  dsimp only at denied ⊢
  split at denied
  · rfl
  · exact StorageMutation.failed_put_preserves_rows denied

/-- Native write preparation after conversion of the SDK key to ScVal.
The key allocation is paid once, then storage has runs. Only an existing
row triggers the second enforcing lookup. This returns the lazy row
before the Host's decoding and entry-clone operations. -/
def runPoolWritePrelude (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (view : PersistentTtlView) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (raw : ByteArray) (meter : Budget.Meter) :
    Except HostError (Option Entry) × Budget.Meter :=
  match Budget.bulkCharge costs meter kind iterations input with
  | (.error failure, charged) => (.error (allocationError failure), charged)
  | (.ok (), allocated) =>
    let presence := runNativePersistentPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw
    match presence.verdict with
    | .Err error => (.error error, presence.meter)
    | .Ok false => (.ok none, presence.meter)
    | .Ok true =>
      let order := (effects.withContractComparison costs depth remaining).compare
      let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
      let (read, charged) := StorageMutation.readTtlSlot costs order view.footprint view.ledger key presence.meter
      (read.map some, charged)

theorem pool_write_allocation_failure_precedes_reads
    {costs meter effects view depth remaining contract raw failure charged}
    (failed : Budget.bulkCharge costs meter kind iterations input = (.error failure, charged)) :
    runPoolWritePrelude costs effects view depth remaining contract raw meter =
      (.error (allocationError failure), charged) := by
  simp [runPoolWritePrelude, failed]

theorem pool_write_absent_skips_second_lookup
    {costs meter effects view depth remaining contract raw allocated}
    (allocatedKey : Budget.bulkCharge costs meter kind iterations input = (.ok (), allocated)) :
    let presence := runNativePersistentPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw
    presence.verdict = .Ok false →
    runPoolWritePrelude costs effects view depth remaining contract raw meter =
      (.ok none, presence.meter) := by
  dsimp only
  intro absent
  simp [runPoolWritePrelude, allocatedKey, absent]

private theorem pool_write_prelude_existing_ne_absent
    {view : PersistentTtlView} {start : Budget.Meter}
    (target : Nat) (fits : target < view.ledger.size)
    (present : view.ledger[target].2 = some entry)
    (ordered : ∀ i (inBounds : i < view.ledger.size) initial order,
      ((MapLookup.compareContractData costs (ScValCompare.compareProjected costs depth remaining)
        contract raw .Persistent) view.ledger[i].1 initial).1 = .ok order → order = compare i target) :
    runPoolWritePrelude costs effects view depth remaining contract raw start ≠ (.ok none, charged) := by
  intro ran
  unfold runPoolWritePrelude at ran
  split at ran
  · cases ran
  · rename_i allocated paid
    dsimp only at ran
    split at ran
    · cases ran
    · rename_i absent
      exact presence_of_existing_row_ne_false target fits present ordered absent
    · rename_i presentVerdict
      rcases lookedUp : StorageMutation.readTtlSlot costs
          (effects.withContractComparison costs depth remaining).compare
          view.footprint view.ledger
          (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent)
          (runNativePersistentPresenceReads costs allocated view.footprint view.ledger depth remaining contract raw).meter
        with ⟨result, next⟩
      rw [lookedUp] at ran
      cases result <;> cases ran

theorem pool_write_present_read_error_precedes_put
    {costs meter effects view depth remaining contract raw allocated error charged}
    (allocatedKey : Budget.bulkCharge costs meter kind iterations input = (.ok (), allocated)) :
    let presence := runNativePersistentPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw
    let order := (effects.withContractComparison costs depth remaining).compare
    let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
    presence.verdict = .Ok true →
    StorageMutation.readTtlSlot costs order view.footprint view.ledger key presence.meter =
      (.error error, charged) →
    runPoolWritePrelude costs effects view depth remaining contract raw meter =
      (.error error, charged) := by
  dsimp only
  intro present rejected
  simp [runPoolWritePrelude, allocatedKey, present, rejected, Except.map]

theorem pool_write_prelude_present_reads
    {costs meter effects view depth remaining contract raw entry charged}
    (ran : runPoolWritePrelude costs effects view depth remaining contract raw meter =
      (.ok (some entry), charged)) :
    let order := (effects.withContractComparison costs depth remaining).compare
    let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
    ∃ readMeter,
      StorageMutation.readTtlSlot costs order view.footprint view.ledger key readMeter =
        (.ok entry, charged) := by
  unfold runPoolWritePrelude at ran
  split at ran
  · cases ran
  · rename_i allocated paid
    dsimp only at ran
    split at ran
    · cases ran
    · cases ran
    · let presence := runNativePersistentPresenceReads costs allocated view.footprint view.ledger
        depth remaining contract raw
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
      let order := (effects.withContractComparison costs depth remaining).compare
      cases readResult : StorageMutation.readTtlSlot costs order view.footprint view.ledger
          nativeKey presence.meter with
      | mk read chargedRead =>
        dsimp only [order, nativeKey, presence] at readResult
        cases read with
        | error error => simp [readResult, Except.map] at ran
        | ok observed =>
          simp [readResult, Except.map] at ran
          obtain ⟨rfl, rfl⟩ := ran
          exact ⟨_, readResult⟩

/-- In the existing-entry branch, the metered second read observes
the projected payload and retained TTL in the reached Supply store. -/
theorem pool_write_prelude_matches_reached_row
    (ctx : GuestLedger.StorageContext) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) (key : RuntimeVal) (meter : Budget.Meter)
    (index : Nat) (inBounds : index < layout.ledger.size)
    (declared : layout.ledger[index] = .poolSlot key envelope)
    (ordered :
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract)
        (ScValEncode.encode key) .Persistent
      let compareKey := (effects.withContractComparison costs depth remaining).compare nativeKey
      let rows := (layout.project ctx contract store).ledger
      ∀ i (fits : i < rows.size) initial order, (compareKey rows[i].1 initial).1 = .ok order →
        order = compare i index)
    (ran : runPoolWritePrelude costs effects (layout.project ctx contract store)
      depth remaining contract (ScValEncode.encode key) meter = (.ok (some observed), charged)) :
    (store (ctx.slot .persistent key)).map (fun entry =>
      (envelope.withValue entry.value, entry.liveUntilLedger.map fun deadline => ⟨deadline.toBitVec⟩)) =
      some observed ∧
      (poolWriteTtl ctx store key).map (fun deadline => ⟨deadline.toBitVec⟩) = observed.2 := by
  obtain ⟨_, read⟩ := pool_write_prelude_present_reads ran
  have fits : index < (layout.project ctx contract store).ledger.size := by
    simpa [PersistentTtlLayout.project] using inBounds
  have atIndex := StorageMutation.read_ttl_success_reads_ordered_row index fits ordered read
  rw [persistent_projection_reads_reached_store layout ctx contract store index inBounds declared] at atIndex
  refine ⟨atIndex, ?_⟩
  cases stored : store (ctx.slot .persistent key) with
  | none => simp [stored] at atIndex
  | some entry =>
    simp only [stored, Option.map_some, Option.some.injEq] at atIndex
    simpa [poolWriteTtl, stored] using congrArg Prod.snd atIndex

/-- Compose the metered write lookups with the enforcing put tail.
Value conversion and cloning the decoded ledger entry still belong to
the SDK and native entry preparation boundary. -/
def runPoolWriteWithLookups (ctx : GuestLedger.StorageContext) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) (key value : RuntimeVal) (meter : Budget.Meter) :
    StorageMutation.MutationReceipt :=
  let view := layout.project ctx contract store
  match runPoolWritePrelude costs effects view depth remaining contract (ScValEncode.encode key) meter with
  | (.error error, charged) => ⟨.error error, view.ledger, charged⟩
  | (.ok _, charged) => runPoolPersistentWrite ctx costs effects layout depth remaining contract store key value charged

theorem pool_write_lookup_failure_preserves_rows
    {ctx costs meter effects layout depth remaining contract store key value error charged}
    (rejected : runPoolWritePrelude costs effects (layout.project ctx contract store) depth remaining
      contract (ScValEncode.encode key) meter = (.error error, charged)) :
    runPoolWriteWithLookups ctx costs effects layout depth remaining contract store key value meter =
      ⟨.error error, (layout.project ctx contract store).ledger, charged⟩ := by
  simp [runPoolWriteWithLookups, rejected]

structure PoolWritePreparation (α : Type) where
  result : Except HostError (Option α)
  cached : Option α
  meter : Budget.Meter

/-- Continue the Pool write prelude through the native lazy-entry read.
The cache is the state of the row reached by the second lookup. On a
first read, XDR decoding and rebuilding the ledger key are supplied at
their native boundaries. -/
def preparePoolWriteEntry (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (view : PersistentTtlView) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (raw : ByteArray)
    (decodeXdr : ByteArray → Except HostError α)
    (verifyKey : α → Budget.Meter → Except HostError Bool × Budget.Meter)
    (cached : Option α) (meter : Budget.Meter) : PoolWritePreparation α :=
  match runPoolWritePrelude costs effects view depth remaining contract raw meter with
  | (.error error, charged) => ⟨.error error, cached, charged⟩
  | (.ok none, charged) => ⟨.ok none, none, charged⟩
  | (.ok (some entry), charged) =>
    let read := LazyEntry.read costs decodeXdr verifyKey ⟨some entry.1, cached⟩ charged
    ⟨read.result.map some, read.state.cached, read.meter⟩

theorem prepared_pool_write_cached_entry_skips_decode_and_key_check
    {costs effects view depth remaining contract raw meter entry charged}
    {decodeXdr : ByteArray → Except HostError α} {verifyKey value}
    (lookedUp : runPoolWritePrelude costs effects view depth remaining contract raw meter =
      (.ok (some entry), charged)) :
    preparePoolWriteEntry costs effects view depth remaining contract raw decodeXdr verifyKey (some value) meter =
      ⟨.ok (some value), some value, charged⟩ := by
  have hit := LazyEntry.cached_read_skips_decode_and_key_check
    (schedule := costs) (decodeXdr := decodeXdr) (verifyKey := verifyKey)
    (entry := ⟨some entry.1, some value⟩) (meter := charged) rfl
  simp [preparePoolWriteEntry, lookedUp, hit, Except.map]

/-- Complete the write around the projected SDK replacement preparation.
The continuation charges cloning and conversion before Storage::put.
Return the lazy cache separately from the durable row and meter. -/
def runPoolWriteWithEntryPreparation (ctx : GuestLedger.StorageContext) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) (key value : RuntimeVal)
    (decodeXdr : ByteArray → Except HostError α)
    (verifyKey : α → Budget.Meter → Except HostError Bool × Budget.Meter)
    (prepareReplacement : Option α → RuntimeVal → Budget.Meter → Except HostError α × Budget.Meter)
    (cached : Option α) (meter : Budget.Meter) : StorageMutation.MutationReceipt × Option α :=
  let view := layout.project ctx contract store
  let input := preparePoolWriteEntry costs effects view depth remaining contract
    (ScValEncode.encode key) decodeXdr verifyKey cached meter
  match input.result with
  | .error error => (⟨.error error, view.ledger, input.meter⟩, input.cached)
  | .ok existing =>
    match prepareReplacement existing value input.meter with
    | (.error error, charged) => (⟨.error error, view.ledger, charged⟩, input.cached)
    | (.ok replacement, charged) =>
      let mutation := runPoolPersistentWrite ctx costs effects layout depth remaining contract store key value charged
      (mutation, if mutation.result.isOk then some replacement else input.cached)

/-- Exhausting the first decode skips cloning and the enforcing put,
retains the original rows and returns the meter of the failed charge. -/
theorem pool_write_deser_failure_precedes_replacement
    {ctx costs effects layout depth remaining contract store key value
      meter entry readMeter charged} {failure : Budget.MeterError}
    {decodeXdr : ByteArray → Except HostError α} {verifyKey prepareReplacement}
    (lookedUp : runPoolWritePrelude costs effects (layout.project ctx contract store)
      depth remaining contract (ScValEncode.encode key) meter = (.ok (some entry), readMeter))
    (failed : LazyEntry.decodeCharge costs entry.1 readMeter = (.error failure, charged)) :
    runPoolWriteWithEntryPreparation ctx costs effects layout depth remaining contract store key value
      decodeXdr verifyKey prepareReplacement none meter =
      (⟨.error (MapLookup.meterError failure), (layout.project ctx contract store).ledger, charged⟩, none) := by
  have rejected := LazyEntry.deser_failure_precedes_decode_allocation_and_key_check
    (entry := ⟨some entry.1, none⟩) (decodeXdr := decodeXdr) (verifyKey := verifyKey) rfl rfl failed
  simp [runPoolWriteWithEntryPreparation, preparePoolWriteEntry, lookedUp, rejected, Except.map]

/-- The persistent ContractData decoding domain for Pool writes. XDR
length and depth failures use the native Context/ExceededLimit payload.
Other ledger-entry shapes fall outside this decoder's domain. -/
private def contractDataDecodeError : ScValDecode.Error → HostError
  | .exceededLimit => ⟨2, 5⟩
  | .invalidInput => ⟨8, 2⟩
  | _ => internalError

def decodePoolPersistentRow (bytes : ByteArray) : Except HostError ContractDataXdr.PersistentEntry :=
  (ContractDataXdr.decodePersistent bytes).mapError contractDataDecodeError

/-- The native ledger serializes the typed row with its modification
sequence and sponsorship extension. TTL metadata travels separately. -/
def encodePoolPersistentEntry (contract : MapLookup.ContractId) (key value : RuntimeVal)
    (lastModified : BitVec 32) (extension : ContractDataXdr.LedgerEntryExt) : ByteArray :=
  (ContractDataXdr.persistentEnvelope lastModified (contractIdBytes contract) key extension).withValue value

def encodePoolLedgerInput (contract : MapLookup.ContractId) (key : RuntimeVal)
    (stored : Option (Storage.Entry RuntimeVal)) (lastModified : BitVec 32)
    (extension : ContractDataXdr.LedgerEntryExt) (rentSize : U32) : StorageAdmission.LedgerInput :=
  match stored with
  | none => ⟨none, none⟩
  | some entry => ⟨some (encodePoolPersistentEntry contract key entry.value lastModified extension),
      entry.liveUntilLedger.map (fun ttl => ⟨⟨ttl.toBitVec⟩, rentSize⟩)⟩

def AdmittedPoolEntryEncoding (contract : MapLookup.ContractId) (key : RuntimeVal) : Option Entry → Prop
  | none => True
  | some (bytes, _) =>
    ∃ (value : RuntimeVal) (lastModified : BitVec 32) (extension : ContractDataXdr.LedgerEntryExt),
      bytes = encodePoolPersistentEntry contract key value lastModified extension ∧
      ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) value

theorem encoded_pool_entry_decodes
    {contract : MapLookup.ContractId} {key value : RuntimeVal}
    (lastModified : BitVec 32) (extension : ContractDataXdr.LedgerEntryExt)
    (keyReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) key)
    (valueReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) value) :
    let envelope := ContractDataXdr.persistentEnvelope lastModified (contractIdBytes contract) key extension
    let bytes := encodePoolPersistentEntry contract key value lastModified extension
    decodePoolPersistentRow bytes = .ok ⟨contractIdBytes contract, key, value, envelope⟩ ∧
      ∀ ttl, admittedPoolEnvelope contract key (some (bytes, ttl)) = some envelope := by
  dsimp only
  have idSize : (contractIdBytes contract).size = 32 := by
    simp [contractIdBytes, ByteArray.size]
  have decoded := ContractDataXdr.decode_persistent_envelope lastModified extension idSize keyReads valueReads
  have selected := ContractDataXdr.select_persistent_envelope lastModified extension idSize keyReads valueReads
  refine ⟨?_, fun _ => selected⟩
  simp [decodePoolPersistentRow, encodePoolPersistentEntry, decoded, Except.mapError]

theorem pool_envelope_from_entry_encoding
    {contract : MapLookup.ContractId} {key : RuntimeVal} {input : Option Entry}
    (keyReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) key)
    (source : AdmittedPoolEntryEncoding contract key input) :
    ∃ envelope, admittedPoolEnvelope contract key input = some envelope := by
  cases input with
  | none => exact ⟨_, rfl⟩
  | some payload =>
    rcases payload with ⟨bytes, ttl⟩
    obtain ⟨value, lastModified, extension, rfl, valueReads⟩ := source
    exact ⟨_, (encoded_pool_entry_decodes lastModified extension keyReads valueReads).2 ttl⟩

def decodeTemporaryContractRow (bytes : ByteArray) : Except HostError ContractDataXdr.Entry :=
  (ContractDataXdr.decodeTemporary bytes).mapError contractDataDecodeError

private def poolReadBytes (admitted : Option Entry) (envelope : ContractDataXdr.Envelope)
    (value : RuntimeVal) : ByteArray :=
  match admitted with
  | some (bytes, _) =>
    match decodePoolPersistentRow bytes with
    | .ok decoded => if decoded.value = value then bytes else envelope.withValue value
    | .error _ => envelope.withValue value
  | none => envelope.withValue value

private def projectAdmittedReadRow (ctx : GuestLedger.StorageContext) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) (admitted : LedgerKey × Option Entry) : LedgerKey × Option Entry :=
  match recognizePoolRow contract admitted with
  | .poolSlot key envelope =>
    (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent,
      (store (ctx.slot .persistent key)).map fun entry =>
        (poolReadBytes admitted.2 envelope entry.value,
          entry.liveUntilLedger.map fun deadline => ⟨deadline.toBitVec⟩))
  | .unchanged key entry => (key, entry)

/-- Materialize the native read map. An unchanged value retains the
admitted lazy XDR bytes. Its TTL still comes from the reached store.
This projection prepares the input, before the metered read runs. -/
def projectAdmittedPoolRead (admitted : StorageAdmission.Admitted) (ctx : GuestLedger.StorageContext)
    (contract : MapLookup.ContractId) (store : GuestLedger.Store) : PersistentTtlView :=
  ⟨admitted.footprint, admitted.ledger.map (projectAdmittedReadRow ctx contract store)⟩

theorem project_admitted_pool_read_key (admitted : StorageAdmission.Admitted)
    (ctx : GuestLedger.StorageContext) (contract : MapLookup.ContractId) (store : GuestLedger.Store)
    (index : Nat) (fits : index < admitted.ledger.size) :
    ((projectAdmittedPoolRead admitted ctx contract store).ledger[index]'(by
      simpa [projectAdmittedPoolRead] using fits)).1 = admitted.ledger[index].1 := by
  simp only [projectAdmittedPoolRead, Array.getElem_map]
  have preserved := recognized_row_preserves_key ctx contract store admitted.ledger[index]
  cases recognized : recognizePoolRow contract admitted.ledger[index] <;>
    simpa [projectAdmittedReadRow, recognized, projectPoolRow] using preserved

private theorem projected_read_slot
    {ctx : GuestLedger.StorageContext} {admitted : StorageAdmission.Admitted} {contract : MapLookup.ContractId}
    {store : GuestLedger.Store} {index : Nat} (fits : index < admitted.ledger.size)
    (row : admitted.ledger[index] = (NativeStorageHas.Bridge.contractDataKey (.Contract contract)
      (ScValEncode.encode key) .Persistent, original))
    (keyDecoded : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (framed : admittedPoolEnvelope contract key original = some envelope) :
    ((projectAdmittedPoolRead admitted ctx contract store).ledger[index]'(by
      simpa [projectAdmittedPoolRead] using fits)).2 =
      (store (ctx.slot .persistent key)).map (fun payload => (poolReadBytes original envelope payload.value,
        payload.liveUntilLedger.map fun deadline => ⟨deadline.toBitVec⟩)) := by
  have recognized := from_admitted_pool_slot admitted contract key index fits row keyDecoded framed
  have selected : recognizePoolRow contract admitted.ledger[index] = .poolSlot key envelope := by
    simpa only [PersistentTtlLayout.fromAdmitted, Array.getElem_map] using recognized
  simp only [projectAdmittedPoolRead, Array.getElem_map, projectAdmittedReadRow, selected]
  rw [row]

/-- A read of an unchanged admitted row uses its original serialized
payload even when the previous operation extended that row's TTL. -/
theorem projected_read_reuses_admitted_bytes
    {ctx : GuestLedger.StorageContext} {admitted : StorageAdmission.Admitted} {contract : MapLookup.ContractId}
    {store : GuestLedger.Store} {index : Nat} (fits : index < admitted.ledger.size)
    (row : admitted.ledger[index] = (NativeStorageHas.Bridge.contractDataKey (.Contract contract)
      (ScValEncode.encode key) .Persistent, some (bytes, originalTtl)))
    (keyDecoded : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (framed : admittedPoolEnvelope contract key (some (bytes, originalTtl)) = some envelope)
    (decoded : decodePoolPersistentRow bytes = .ok observed)
    (stored : store (ctx.slot .persistent key) = some payload)
    (value : observed.value = payload.value) :
    ((projectAdmittedPoolRead admitted ctx contract store).ledger[index]'(by
      simpa [projectAdmittedPoolRead] using fits)).2 =
      some (bytes, payload.liveUntilLedger.map fun deadline => ⟨deadline.toBitVec⟩) := by
  rw [projected_read_slot fits row keyDecoded framed]
  simp [stored, poolReadBytes, decoded, value]

private def decodedContractId (bytes : ByteArray) : Option MapLookup.ContractId :=
  let words : List U8 := bytes.data.toList.map fun byte => ⟨byte.toBitVec⟩
  if fits : words.length = 32 then some (Aeneas.Std.Array.from words fits) else none

private theorem decoded_contract_id_bytes
    (decoded : decodedContractId bytes = some owner) :
    bytes = contractIdBytes owner := by
  unfold decodedContractId at decoded
  dsimp only at decoded
  split at decoded
  · cases decoded
    cases bytes
    simp [contractIdBytes, List.map_map, Function.comp_def]
  · contradiction

/-- The selected entry key is already decoded when storage clones and
compares it. Only the query uses the byte projection at this boundary. -/
private def compareDecodedContractKey (costs : Budget.Schedule) (depth : Nat)
    (remaining : MapLookup.ScValComparison) (observed : RuntimeVal) : MapLookup.ScValComparison :=
  fun left right meter =>
    match ScValCompare.decodeKeyScVal right with
    | some target =>
      ScValCompare.compareKeyScVal costs depth (.guest observed) target meter
    | none => remaining left right meter

/-- On keys previously handled by the encoded projection, direct comparison
returns exactly the same ordering or error and meter. -/
theorem decoded_contract_key_preserves_canonical_comparison
    {meter : Budget.Meter}
    (decoded : ScValDecode.decode (ScValEncode.encode key) = .ok key) :
    compareDecodedContractKey costs depth remaining key (ScValEncode.encode key) query meter =
      ScValCompare.compareProjected costs depth remaining (ScValEncode.encode key) query meter := by
  have rowKey : ScValCompare.decodeKeyScVal (ScValEncode.encode key) = some (.guest key) := by
    simp [ScValCompare.decodeKeyScVal, decoded]
  unfold compareDecodedContractKey ScValCompare.compareProjected
  rw [rowKey]
  cases ScValCompare.decodeKeyScVal query <;> rfl

/-- Clone the decoded row's address and key before the metered comparison. -/
def verifyDecodedContractDataKey (costs : Budget.Schedule) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (raw : ByteArray) (durability : NativeStorageHas.Code.stellar_xdr.generated.contract_data_durability.ContractDataDurability)
    (entry : ContractDataXdr.PersistentEntry) (meter : Budget.Meter) :
    Except HostError Bool × Budget.Meter :=
  match StorageClone.clonePersistentKey costs depth entry meter with
  | (.error error, charged) => (.error error, charged)
  | (.ok (), charged) =>
    match decodedContractId entry.contractId with
    | none => (.error internalError, charged)
    | some owner =>
      let actual := NativeStorageHas.Bridge.contractDataKey (.Contract owner) (ScValEncode.encode entry.key)
        durability
      let (order, compared) := MapLookup.compareContractData costs
        (compareDecodedContractKey costs depth remaining entry.key) contract raw durability actual charged
      (order.map (· == .eq), compared)

abbrev verifyDecodedPoolKey (costs : Budget.Schedule) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (raw : ByteArray) :=
  verifyDecodedContractDataKey costs depth remaining contract raw .Persistent

theorem decoded_pool_key_clone_failure_precedes_comparison
    {costs depth remaining contract raw entry meter error charged}
    (failed : StorageClone.clonePersistentKey costs depth entry meter = (.error error, charged)) :
    verifyDecodedPoolKey costs depth remaining contract raw entry meter = (.error error, charged) := by
  simp [verifyDecodedPoolKey, verifyDecodedContractDataKey, failed]

def poolReplacementEntry (contract : MapLookup.ContractId) (key value : RuntimeVal) :
    Option ContractDataXdr.PersistentEntry → ContractDataXdr.PersistentEntry
  | some entry => {entry with value}
  | none => ⟨contractIdBytes contract, key, value, ContractDataXdr.freshPersistent (contractIdBytes contract) key⟩

/-- Existing writes clone the whole decoded row before SDK value
conversion. After conversion the Host allocates the decoded replacement
before the enforcing Storage::put creates its lazy wrapper. -/
def chargePoolReplacement (costs : Budget.Schedule) (depth : Nat)
    (convert : Option ContractDataXdr.PersistentEntry → RuntimeVal → Budget.Meter →
      Except HostError Unit × Budget.Meter)
    (existing : Option ContractDataXdr.PersistentEntry) (payload : RuntimeVal) (meter : Budget.Meter) :
    Except HostError Unit × Budget.Meter :=
  let copied : Except HostError Unit × Budget.Meter := match existing with
    | none => (.ok (), meter)
    | some row => StorageClone.clonePersistentEntry costs depth row meter
  match copied with
  | (.error error, charged) => (.error error, charged)
  | (.ok (), charged) =>
    match convert existing payload charged with
    | (.error error, converted) => (.error error, converted)
    | (.ok (), converted) =>
      let (allocated, finalMeter) := LazyEntry.entryAllocation costs converted
      (allocated.mapError MapLookup.meterError, finalMeter)

theorem pool_replacement_clone_failure_precedes_conversion
    {costs depth convert row payload meter error charged}
    (failed : StorageClone.clonePersistentEntry costs depth row meter = (.error error, charged)) :
    chargePoolReplacement costs depth convert (some row) payload meter = (.error error, charged) := by
  simp [chargePoolReplacement, failed]

/-- Use the decoded existing row, when present, as the source of the
replacement entry's identity, metadata and clone charges. The conversion
callback accounts for the native SDK value conversion. -/
def runPoolWriteWithDecodedEntry (ctx : GuestLedger.StorageContext) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (store : GuestLedger.Store) (key value : RuntimeVal)
    (chargeConversion : Option ContractDataXdr.PersistentEntry → RuntimeVal → Budget.Meter →
      Except HostError Unit × Budget.Meter)
    (cached : Option ContractDataXdr.PersistentEntry) (meter : Budget.Meter) :
    StorageMutation.MutationReceipt × Option ContractDataXdr.PersistentEntry :=
  runPoolWriteWithEntryPreparation ctx costs effects layout depth remaining contract store key value
    decodePoolPersistentRow (verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key))
    (fun existing payload initial =>
      let (prepared, charged) := chargePoolReplacement costs depth chargeConversion existing payload initial
      (prepared.map fun _ => poolReplacementEntry contract key payload existing, charged)) cached meter

/-- A failed replacement clone preserves the ledger and the lazy cache
already obtained by the read. The enforcing put is never reached. -/
theorem decoded_pool_write_clone_failure_preserves_rows
    {ctx costs effects layout depth remaining contract store key value convert cached meter
      row readCache readMeter error charged}
    (prepared : preparePoolWriteEntry costs effects (layout.project ctx contract store)
      depth remaining contract (ScValEncode.encode key) decodePoolPersistentRow
      (verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key)) cached meter =
      ⟨.ok (some row), readCache, readMeter⟩)
    (failed : StorageClone.clonePersistentEntry costs depth row readMeter = (.error error, charged)) :
    runPoolWriteWithDecodedEntry ctx costs effects layout depth remaining contract store key value
      convert cached meter =
      (⟨.error error, (layout.project ctx contract store).ledger, charged⟩, readCache) := by
  have rejected := pool_replacement_clone_failure_precedes_conversion
    (convert := convert) (payload := value) failed
  simp [runPoolWriteWithDecodedEntry, runPoolWriteWithEntryPreparation, prepared, rejected, Except.map]

theorem decoded_pool_write_success_remembers_value
    {meter : Budget.Meter}
    (ran : runPoolWriteWithDecodedEntry ctx costs effects layout depth remaining contract store key value
      convert cached meter = (receipt, next))
    (success : receipt.result = .ok ()) :
    ∃ row, next = some row ∧ row.value = value := by
  simp only [runPoolWriteWithDecodedEntry, runPoolWriteWithEntryPreparation] at ran
  split at ran
  · cases ran
    cases success
  · rename_i existing prepared
    rcases charged : chargePoolReplacement costs depth convert existing value _ with ⟨result, reached⟩
    rw [charged] at ran
    cases result with
    | error err =>
      simp only [Except.map] at ran
      cases ran
      cases success
    | ok accepted =>
      cases accepted
      simp only [Except.map] at ran
      cases ran
      refine ⟨poolReplacementEntry contract key value existing, ?_, ?_⟩
      · simp [success, Except.isOk, Except.toBool]
      · cases existing <;> rfl

/-- SDK Storage::get first invokes has_contract_data. Only the present
branch constructs a second native ledger key for get_contract_data. -/
private def runDurableReadPrelude (costs : Budget.Schedule)
    (view : PersistentTtlView) (presenceAt : Budget.Meter → MeteredPresenceReads)
    (order : StorageAdmission.KeyOrder) (key : LedgerKey) (meter : Budget.Meter) :
    Except HostError (Option Entry) × Budget.Meter :=
  match Budget.bulkCharge costs meter kind iterations input with
  | (.error failure, charged) => (.error (allocationError failure), charged)
  | (.ok (), allocated) =>
    let presence := presenceAt allocated
    match presence.verdict with
    | .Err error => (.error error, presence.meter)
    | .Ok false => (.ok none, presence.meter)
    | .Ok true =>
      match Budget.bulkCharge costs presence.meter kind iterations input with
      | (.error failure, charged) => (.error (allocationError failure), charged)
      | (.ok (), charged) =>
        let (entry, nextMeter) := StorageMutation.readTtlSlot costs order view.footprint view.ledger key charged
        (entry.map some, nextMeter)

def runPoolReadPrelude (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (view : PersistentTtlView) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (raw : ByteArray) (meter : Budget.Meter) :
    Except HostError (Option Entry) × Budget.Meter :=
  runDurableReadPrelude costs view
    (fun allocated => runNativePersistentPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw)
    (effects.withContractComparison costs depth remaining).compare
    (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent) meter

/-- The SDK's temporary-row path uses the same allocation and lookup
order as the persistent path, with the temporary ledger key throughout. -/
def runTemporaryReadPrelude (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (view : PersistentTtlView) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (raw : ByteArray) (meter : Budget.Meter) :
    Except HostError (Option Entry) × Budget.Meter :=
  runDurableReadPrelude costs view
    (fun allocated => runNativeTemporaryPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw)
    (effects.withContractComparison costs depth remaining).compare
    (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Temporary) meter

/-- Regardless of the selected value, a successful temporary read reaches
a native footprint hit in the first storage call. -/
theorem temporary_read_prelude_has_declared_access {meter : Budget.Meter}
    (ran : runTemporaryReadPrelude costs effects view depth remaining contract raw meter = (.ok value, charged)) :
    ∃ allocated writable checked,
      MapLookup.getByKey costs MapLookupMir.footprintSize view.footprint
        (MapLookup.compareContractData costs (ScValCompare.compareProjected costs depth remaining)
          contract raw .Temporary) allocated = (.ok (some writable), checked) := by
  unfold runTemporaryReadPrelude runDurableReadPrelude at ran
  split at ran
  · cases ran
  · rename_i allocated _
    dsimp only at ran
    split at ran
    · cases ran
    · rename_i absent
      obtain ⟨writable, checked, hit⟩ := presence_success_has_declared_access absent
      exact ⟨allocated, writable, checked, hit⟩
    · rename_i present
      obtain ⟨writable, checked, hit⟩ := presence_success_has_declared_access present
      exact ⟨allocated, writable, checked, hit⟩

theorem temporary_read_absent_skips_get
    {meter : Budget.Meter}
    (paid : Budget.bulkCharge costs meter kind iterations input = (.ok (), allocated)) :
    let presence := runNativeTemporaryPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw
    presence.verdict = .Ok false →
    runTemporaryReadPrelude costs effects view depth remaining contract raw meter = (.ok none, presence.meter) := by
  dsimp only
  intro absent
  simp [runTemporaryReadPrelude, runDurableReadPrelude, paid, absent]

theorem temporary_read_second_allocation_failure_precedes_lookup
    {meter : Budget.Meter}
    (paid : Budget.bulkCharge costs meter kind iterations input = (.ok (), allocated)) :
    let presence := runNativeTemporaryPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw
    presence.verdict = .Ok true →
    Budget.bulkCharge costs presence.meter kind iterations input = (.error error, charged) →
    runTemporaryReadPrelude costs effects view depth remaining contract raw meter = (.error (allocationError error), charged) := by
  dsimp only
  intro present rejected
  simp [runTemporaryReadPrelude, runDurableReadPrelude, paid, present, rejected]

theorem temporary_read_uses_get_meter_and_value
    {meter : Budget.Meter}
    (paid : Budget.bulkCharge costs meter kind iterations input = (.ok (), allocated)) :
    let presence := runNativeTemporaryPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw
    let order := (effects.withContractComparison costs depth remaining).compare
    let key := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Temporary
    presence.verdict = .Ok true →
    Budget.bulkCharge costs presence.meter kind iterations input = (.ok (), reached) →
    StorageMutation.readTtlSlot costs order view.footprint view.ledger key reached = (outcome, charged) →
    runTemporaryReadPrelude costs effects view depth remaining contract raw meter =
      (outcome.map some, charged) := by
  dsimp only
  intro present paidAgain read
  simp [runTemporaryReadPrelude, runDurableReadPrelude, paid, present, paidAgain, read]

/-- Complete an SDK temporary flag read using the Host value conversion
for the selected row. Absence and lookup errors skip conversion. -/
def runTemporaryBoolRead (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (view : PersistentTtlView) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key : RuntimeVal)
    (readValue : Entry → Budget.Meter → Except SorobanLean.Wasm.Trap RuntimeVal × Budget.Meter)
    (meter : Budget.Meter) : Except SorobanLean.Wasm.Trap Bool × Budget.Meter :=
  match runTemporaryReadPrelude costs effects view depth remaining contract (ScValEncode.encode key) meter with
  | (.error error, charged) => (.error (nativePresenceTrap error), charged)
  | (.ok none, charged) => (.ok false, charged)
  | (.ok (some entry), reached) =>
    match readValue entry reached with
    | (.error trap, charged) => (.error trap, charged)
    | (.ok (.bool flag), charged) => (.ok flag, charged)
    | (.ok _, charged) => (.error .unreachable, charged)

/-- A successful temporary flag read either observes absence or decodes
the row found by the second lookup. The meters are those of the reached calls. -/
theorem temporary_bool_read_success
    {meter : Budget.Meter}
    (ran : runTemporaryBoolRead costs effects view depth remaining contract key readValue meter =
      (.ok flag, charged)) :
    (runTemporaryReadPrelude costs effects view depth remaining contract (ScValEncode.encode key) meter =
      (.ok none, charged) ∧ flag = false) ∨
    ∃ entry reached,
      runTemporaryReadPrelude costs effects view depth remaining contract (ScValEncode.encode key) meter =
        (.ok (some entry), reached) ∧ readValue entry reached = (.ok (.bool flag), charged) := by
  unfold runTemporaryBoolRead at ran
  split at ran
  · cases ran
  · rename_i reached selected
    cases ran
    exact .inl ⟨selected, rfl⟩
  · rename_i entry reached selected
    split at ran
    · cases ran
    · rename_i value last converted
      cases ran
      exact .inr ⟨entry, reached, selected, converted⟩
    · cases ran

theorem temporary_bool_read_stops_at_lookup_failure
    {meter : Budget.Meter}
    (failed : runTemporaryReadPrelude costs effects view depth remaining contract
      (ScValEncode.encode key) meter = (.error error, charged)) :
    runTemporaryBoolRead costs effects view depth remaining contract key readValue meter =
      (.error (nativePresenceTrap error), charged) := by
  simp [runTemporaryBoolRead, failed]

abbrev InstanceRows := _root_.Array (RuntimeVal × RuntimeVal)
abbrev InstanceComparison := RuntimeVal → MapLookup.KeyComparison RuntimeVal

-- Protocol 28 declares 8 bytes per Val and adds 8 bytes for the tuple.
def instanceMapEntrySize : UInt64 := 8 + 8 + 8

private def validateInstanceKeys (compareKey : InstanceComparison) :
    List RuntimeVal → Budget.Meter → Except HostError Unit × Budget.Meter
  | left :: right :: rest, meter =>
    match compareKey right left meter with
    | (.error error, charged) => (.error error, charged)
    | (.ok .lt, charged) => validateInstanceKeys compareKey (right :: rest) charged
    | (.ok _, charged) => (.error ⟨4, 2⟩, charged)
  | _, meter => (.ok (), meter)

def instanceMapScanCharge (costs : Budget.Schedule) (rows : InstanceRows) (meter : Budget.Meter) :
    Except Budget.MeterError Unit × Budget.Meter :=
  Budget.bulkCharge costs meter MapLookupMir.kind iterations
    (some (Budget.satMul instanceMapEntrySize (UInt64.ofNat rows.size)))

private def chargeValBytes (costs : Budget.Schedule) (cost : Budget.CostType) (bytes : UInt64)
    (meter : Budget.Meter) : Except HostError Unit × Budget.Meter :=
  let (result, reached) := Budget.bulkCharge costs meter cost iterations (some bytes)
  (result.mapError MapLookup.meterError, reached)

private def chargeValContainer (costs : Budget.Schedule) (headerSize elementBytes : UInt64)
    (meter : Budget.Meter) :
    Except HostError Unit × Budget.Meter :=
  let pay := chargeValBytes costs
  match pay MapLookupMir.kind headerSize meter with
  | (.error error, charged) => (.error error, charged)
  | (.ok (), copied) =>
    match pay kind elementBytes copied with
    | (.error error, charged) => (.error error, charged)
    | (.ok (), allocated) => pay MapLookupMir.kind elementBytes allocated

/-- Project the VM frame and memory access, and the handle admission before
the new object is charged. Other wire tags use native handle translation
and integrity checks supplied by the caller. -/
structure SdkSingletonKeyInput where
  frame : Except HostError Unit
  position : BitVec 32
  memory : Except HostError SorobanLean.Wasm.Memory.LinearMemory
  resolveOther : GuestObjects.Word → Except HostError RuntimeVal
  admitObject : Except HostError Unit

private def sdkSingletonKeyElement (input : SdkSingletonKeyInput) (word : GuestObjects.Word) :
    Except HostError RuntimeVal :=
  if Value.rawTag word = SymbolCodec.smallTag then
    (SymbolCodec.decodeSmall word).map RuntimeVal.symbol |>.mapError (fun _ => ⟨8, 2⟩)
  else input.resolveOther word

/-- The singleton tuple used by the SDK's enum key becomes one Host Vec.
The memory range check precedes the final copy charge. The element is
validated after reading memory and before allocating the Host object. -/
def buildSdkSingletonKey (costs : Budget.Schedule) (input : SdkSingletonKeyInput)
    (meter : Budget.Meter) : Except HostError RuntimeVal × Budget.Meter :=
  match input.frame with
  | .error error => (.error error, meter)
  | .ok () =>
    match chargeValContainer costs 24 8 meter with
    | (.error error, charged) => (.error error, charged)
    | (.ok (), reserved) =>
      match chargeValBytes costs MapLookupMir.kind 16 reserved with
      | (.error error, charged) => (.error error, charged)
      | (.ok (), translated) =>
        if 2^32 ≤ input.position.toNat + 8 then (.error ⟨8, 0⟩, translated)
        else
          match input.memory with
          | .error error => (.error error, translated)
          | .ok memory =>
            match SorobanLean.Wasm.Memory.load memory input.position 0 8 with
            | .error _ => (.error ⟨1, 1⟩, translated)
            | .ok word =>
              match chargeValBytes costs MapLookupMir.kind 8 translated with
              | (.error error, charged) => (.error error, charged)
              | (.ok (), copied) =>
                match sdkSingletonKeyElement input word with
                | .error error => (.error error, copied)
                | .ok value =>
                  match input.admitObject with
                  | .error error => (.error error, copied)
                  | .ok () =>
                    let (paid, charged) := chargeValBytes costs kind 64 copied
                    (paid.map (fun _ => .vector [value]), charged)

/-- Given the SDK's packed symbol at the projected memory address, any
successful construction has that exact singleton key. -/
theorem sdk_singleton_key_of_symbol_word
    {input : SdkSingletonKeyInput} {meter : Budget.Meter}
    (located : input.memory = .ok memory)
    (loaded : SorobanLean.Wasm.Memory.load memory input.position 0 8 = .ok word)
    (encoded : SymbolCodec.encodeSmall bytes = .ok word)
    (built : buildSdkSingletonKey costs input meter = (.ok key, charged)) :
    key = .vector [.symbol bytes] := by
  have element : sdkSingletonKeyElement input word = .ok (.symbol bytes) := by
    simp [sdkSingletonKeyElement, (SymbolCodec.encode_small_wire encoded).1,
      SymbolCodec.decode_encode_small encoded, Except.map, Except.mapError]
  unfold buildSdkSingletonKey at built
  split at built
  · cases built
  · split at built
    · cases built
    · split at built
      · cases built
      · split at built
        · cases built
        · simp only [located, loaded, element] at built
          split at built
          · cases built
          · split at built
            · cases built
            · have selected := congrArg Prod.fst built
              simp only [Except.map] at selected
              split at selected
              · cases selected
              · exact Except.ok.inj selected.symm

/-- The native iterator reserves its result container and charges the
allocation and shallow copy before evaluating the first key or value. -/
def chargeInstanceCollection (costs : Budget.Schedule) (count : Nat) (meter : Budget.Meter) :
    Except HostError Unit × Budget.Meter :=
  chargeValContainer costs (24 + 16) -- Result<Vec<_>, HostError>
    (Budget.satMul (instanceMapEntrySize + 16) (UInt64.ofNat count)) meter

abbrev InstanceValConversion :=
  Nat → RuntimeVal → Budget.Meter → Except HostError RuntimeVal × Budget.Meter

private def validInstanceConversionError (error : HostError) : HostError :=
  if error.kind = 7 then error else ⟨8, 7⟩

private def allocateInstanceValue (costs : Budget.Schedule) (admitObject : Except HostError Unit)
    (value : RuntimeVal) (meter : Budget.Meter) : Except HostError RuntimeVal × Budget.Meter :=
  match admitObject with
  | .error error => (.error error, meter)
  | .ok () =>
    let (paid, reached) := chargeValBytes costs kind 64 meter
    (paid.map (fun _ => value), reached)

/-- Project native conversion of the instance flag and its SDK key's
singleton vector, and the Owner's ScAddress. Other ScVals use the native conversion callback with
the remaining depth. Object-table admission projects the handle checks
before the amortized HostObject allocation charge. -/
def convertInstanceHostVal (costs : Budget.Schedule) (admitObject : Except HostError Unit)
    (remaining : InstanceValConversion) (depth : Nat) (value : RuntimeVal) (meter : Budget.Meter) :
    Except HostError RuntimeVal × Budget.Meter :=
  let (result, reached) : Except HostError RuntimeVal × Budget.Meter := match depth, value with
    | 0, _ => (.error ⟨2, 5⟩, meter)
    | _ + 1, .bool flag => (.ok (.bool flag), meter)
    | _ + 1, .address _ | _ + 1, .contractAddress _ =>
      match chargeValBytes costs MapLookupMir.kind 48 meter with
      | (.error error, charged) => (.error error, charged)
      | (.ok (), reached) => allocateInstanceValue costs admitObject value reached
    | childDepth + 1, .vector [.symbol bytes] =>
      if bytes.size ≤ 9 then
        match chargeValContainer costs 24 8 meter with
        | (.error error, charged) => (.error error, charged)
        | (.ok (), reserved) =>
          if childDepth = 0 then (.error ⟨2, 5⟩, reserved)
          else
            match SymbolCodec.encodeSmall bytes with
            | .error _ => (.error ⟨8, 2⟩, reserved)
            | .ok _ => allocateInstanceValue costs admitObject value reserved
      else remaining childDepth value meter
    | childDepth + 1, _ => remaining childDepth value meter
  (result.mapError validInstanceConversionError, reached)

theorem instance_bool_conversion_is_inline
    {meter : Budget.Meter} :
    convertInstanceHostVal costs admitObject remaining (depth + 1) (.bool flag) meter =
      (.ok (.bool flag), meter) := rfl

theorem instance_conversion_depth_error_precedes_charges
    {meter : Budget.Meter} :
    convertInstanceHostVal costs admitObject remaining 0 value meter = (.error ⟨8, 7⟩, meter) := by
  simp [convertInstanceHostVal, validInstanceConversionError, Except.mapError]

private def convertInstanceEntries {α : Type}
    (convert : α → Budget.Meter → Except HostError RuntimeVal × Budget.Meter) :
    List (α × α) → InstanceRows → Budget.Meter → Except HostError InstanceRows × Budget.Meter
  | [], rows, meter => (.ok rows, meter)
  | (key, value) :: rest, rows, meter =>
    match convert key meter with
    | (.error error, charged) => (.error error, charged)
    | (.ok key', keyed) =>
      match convert value keyed with
      | (.error error, charged) => (.error error, charged)
      | (.ok value', valued) => convertInstanceEntries convert rest (rows.push (key', value')) valued

/-- Missing XDR storage uses an empty vector and skips metered collection.
An explicitly present empty map still charges the result container. -/
def convertInstanceScVals {α : Type} (costs : Budget.Schedule)
    (convert : α → Budget.Meter → Except HostError RuntimeVal × Budget.Meter)
    (storage : Option (List (α × α))) (meter : Budget.Meter) :
    Except HostError InstanceRows × Budget.Meter :=
  match storage with
  | none => (.ok #[], meter)
  | some entries =>
    match chargeInstanceCollection costs entries.length meter with
    | (.error error, charged) => (.error error, charged)
    | (.ok (), paid) => convertInstanceEntries convert entries #[] paid

private theorem convert_instance_entries_preserve_values {α : Type}
    {convert : α → Budget.Meter → Except HostError RuntimeVal × Budget.Meter}
    (decode : α → RuntimeVal)
    (sound : ∀ value initial decoded reached, convert value initial = (.ok decoded, reached) →
      decoded = decode value)
    {entries : List (α × α)} {previousRows rows : InstanceRows} {meter charged : Budget.Meter}
    (ran : convertInstanceEntries convert entries previousRows meter = (.ok rows, charged)) :
    rows.toList = previousRows.toList ++ entries.map (fun entry => (decode entry.1, decode entry.2)) := by
  induction entries generalizing previousRows rows meter charged with
  | nil => cases ran; simp
  | cons head tail ih =>
    obtain ⟨key, value⟩ := head
    simp only [convertInstanceEntries] at ran
    rcases keyed : convert key meter with ⟨keyResult, afterKey⟩
    rw [keyed] at ran
    cases keyResult with
    | error error => cases ran
    | ok keyVal =>
      dsimp only at ran
      rcases valued : convert value afterKey with ⟨valueResult, afterValue⟩
      rw [valued] at ran
      cases valueResult with
      | error error => cases ran
      | ok valueVal =>
        have values := ih ran
        have keyEq := sound _ _ _ _ keyed
        have valueEq := sound _ _ _ _ valued
        simpa [keyEq, valueEq, Array.toList_push, List.append_assoc] using values

/-- Conversion charges may abort, but a successful cold conversion
preserves the source record order and every decoded key and value. -/
theorem convert_instance_scvals_preserves_values {α : Type}
    {convert : α → Budget.Meter → Except HostError RuntimeVal × Budget.Meter}
    (decode : α → RuntimeVal)
    (sound : ∀ value initial decoded reached, convert value initial = (.ok decoded, reached) →
      decoded = decode value)
    {storage : Option (List (α × α))} {meter charged : Budget.Meter}
    (ran : convertInstanceScVals costs convert storage meter = (.ok rows, charged)) :
    rows.toList = (storage.getD []).map (fun entry => (decode entry.1, decode entry.2)) := by
  cases storage with
  | none => cases ran; rfl
  | some entries =>
    simp only [convertInstanceScVals] at ran
    split at ran
    · cases ran
    · simpa using convert_instance_entries_preserve_values decode sound ran

theorem instance_collection_failure_precedes_conversion
    {α : Type} {entries : List (α × α)} {meter : Budget.Meter}
    {convert : α → Budget.Meter → Except HostError RuntimeVal × Budget.Meter}
    (failed : chargeInstanceCollection costs entries.length meter = (.error error, charged)) :
    convertInstanceScVals costs convert (some entries) meter = (.error error, charged) := by
  simp [convertInstanceScVals, failed]

theorem instance_key_conversion_failure_precedes_value
    {meter : Budget.Meter}
    (paid : chargeInstanceCollection costs ((key, value) :: rest).length meter = (.ok (), reached))
    (failed : convert key reached = (.error error, charged)) :
    convertInstanceScVals costs convert (some ((key, value) :: rest)) meter = (.error error, charged) := by
  simp only [convertInstanceScVals, paid, convertInstanceEntries, failed]

/-- A cold native instance map pays its construction scan and checks
adjacent keys after the frame's ScVals have been converted to host values. -/
def prepareInstanceFlagRows (costs : Budget.Schedule) (compareKey : InstanceComparison)
    (converted : Budget.Meter → Except HostError InstanceRows × Budget.Meter)
    (cached : Option InstanceRows) (meter : Budget.Meter) : Except HostError InstanceRows × Budget.Meter :=
  match cached with
  | some rows => (.ok rows, meter)
  | none =>
    match converted meter with
    | (.error error, charged) => (.error error, charged)
    | (.ok rows, reached) =>
      if 2^32 ≤ rows.size then (.error ⟨4, 1⟩, reached)
      else
        match instanceMapScanCharge costs rows reached with
        | (.error error, charged) => (.error (MapLookup.meterError error), charged)
        | (.ok (), scanned) =>
          let (checked, charged) := validateInstanceKeys compareKey (rows.toList.map Prod.fst) scanned
          (checked.map (fun _ => rows), charged)

/-- The scan and key-order checks can reject the cold map. Every
successful preparation returns the unchanged cached or converted rows. -/
theorem prepared_instance_rows_from_cache_or_conversion
    {cached : Option InstanceRows} {meter : Budget.Meter}
    (ran : prepareInstanceFlagRows costs compareKey converted cached meter = (.ok rows, ready)) :
    cached = some rows ∨
      (cached = none ∧ ∃ convertedAt, converted meter = (.ok rows, convertedAt)) := by
  cases cached with
  | some warmed =>
    cases ran
    exact .inl rfl
  | none =>
    simp only [prepareInstanceFlagRows] at ran
    split at ran
    · cases ran
    · rename_i candidate reached convertedOk
      split at ran
      · cases ran
      · split at ran
        · cases ran
        · rename_i scanned _
          rcases checked : validateInstanceKeys compareKey (candidate.toList.map Prod.fst) scanned with
            ⟨answer, charged⟩
          rw [checked] at ran
          cases answer with
          | error error => cases ran
          | ok _ =>
            cases ran
            exact .inr ⟨rfl, reached, convertedOk⟩

/-- The native order required by binary search on the decoded row array. -/
def InstanceKeyOrder (rows : InstanceRows) : Prop :=
  (rows.toList.map Prod.fst).Pairwise (fun left right => ValueOrder.compareValues left right = .lt)

private theorem validated_instance_keys_ordered (compareKey : InstanceComparison)
    (sound : ∀ key probe initial order, (compareKey key probe initial).1 = .ok order →
      order = ValueOrder.compareValues probe key) :
    ∀ keys (before : Budget.Meter), (validateInstanceKeys compareKey keys before).1 = .ok () →
      keys.Pairwise (fun left right => ValueOrder.compareValues left right = .lt)
  | [], _, _ => .nil
  | [_], _, _ => by simp
  | left :: right :: rest, before, ran => by
    rcases compared : compareKey right left before with ⟨result, reached⟩
    cases result with
    | error error => simp [validateInstanceKeys, compared] at ran
    | ok order =>
      cases order <;> simp only [validateInstanceKeys, compared] at ran
      case eq => cases ran
      case gt => cases ran
      case lt =>
        have adjacent := (sound right left before .lt (congrArg Prod.fst compared)).symm
        have tail := validated_instance_keys_ordered compareKey sound (right :: rest) reached ran
        apply List.Pairwise.cons _ tail
        intro key member
        rcases List.mem_cons.mp member with rfl | later
        · exact adjacent
        · exact ValueOrder.compareValues_lt_trans left right key adjacent
            ((List.pairwise_cons.mp tail).1 key later)

/-- Cold validation establishes the order. The warm path inherits it
from the map already admitted to the frame. -/
theorem prepared_instance_rows_ordered
    {meter : Budget.Meter} {cached : Option InstanceRows}
    (sound : ∀ key probe initial order, (compareKey key probe initial).1 = .ok order →
      order = ValueOrder.compareValues probe key)
    (cachedOrdered : ∀ warmed, cached = some warmed → InstanceKeyOrder warmed)
    (ran : prepareInstanceFlagRows costs compareKey converted cached meter = (.ok rows, reached)) :
    InstanceKeyOrder rows := by
  cases cached with
  | some warmed =>
    have sorted := cachedOrdered warmed rfl
    change (Except.ok warmed, meter) = (Except.ok rows, reached) at ran
    cases ran
    exact sorted
  | none =>
    simp only [prepareInstanceFlagRows] at ran
    split at ran
    · cases ran
    · rename_i candidate _ _
      split at ran
      · cases ran
      · split at ran
        · cases ran
        · rename_i scanned _
          rcases checked : validateInstanceKeys compareKey (candidate.toList.map Prod.fst) scanned with
            ⟨answer, charged⟩
          rw [checked] at ran
          cases answer with
          | error error => cases ran
          | ok _ =>
            cases ran
            exact validated_instance_keys_ordered compareKey sound _ scanned (congrArg Prod.fst checked)

theorem instance_key_order_at
    {rows : InstanceRows} (ordered : InstanceKeyOrder rows)
    (target : Nat) (fits : target < rows.size) (storedKey : rows[target].1 = key) :
    ∀ i (inBounds : i < rows.size), ValueOrder.compareValues rows[i].1 key = compare i target := by
  have less (a b : Nat) (ha : a < rows.size) (hb : b < rows.size) (ab : a < b) :
      ValueOrder.compareValues rows[a].1 rows[b].1 = .lt := by
    have pair := List.pairwise_iff_getElem.mp ordered a b
      (by simpa only [List.length_map, Array.length_toList] using ha)
      (by simpa only [List.length_map, Array.length_toList] using hb) ab
    simpa only [List.getElem_map, Array.getElem_toList] using pair
  intro i inBounds
  rcases lt_trichotomy i target with earlier | rfl | later
  · rw [← storedKey, Nat.compare_eq_lt.mpr earlier]
    exact less i target inBounds fits earlier
  · rw [← storedKey, Nat.compare_eq_eq.mpr rfl]
    exact (ValueOrder.compareValues_eq_iff _ _).mpr rfl
  · rw [← storedKey, Nat.compare_eq_gt.mpr later, ← ValueOrder.compareValues_swap,
      less target i fits inBounds later]
    rfl

private abbrev InstanceCompareM := ExceptT HostError (StateM Budget.Meter)

private def visitInstanceObject (costs : Budget.Schedule)
    (checkObject : RuntimeVal → Except HostError Unit) (value : RuntimeVal) : InstanceCompareM Unit :=
  ExceptT.mk fun initial =>
    let (result, reached) :=
      Budget.bulkCharge costs initial (NativeBudget.Bridge.costType .VisitObject) iterations none
    (match result with
      | .error error => .error (MapLookup.meterError error)
      | .ok () => checkObject value, reached)

private def chargeSingletonSymbolComparison (costs : Budget.Schedule) (depth : Nat)
    (checkObject : RuntimeVal → Except HostError Unit) (left right : ByteArray) : InstanceCompareM Unit := do
  visitInstanceObject costs checkObject (.vector [.symbol left])
  visitInstanceObject costs checkObject (.vector [.symbol right])
  visitInstanceObject costs checkObject (.vector [.symbol left])
  visitInstanceObject costs checkObject (.vector [.symbol right])
  if depth = 0 then throw ⟨2, 5⟩
  ExceptT.mk (chargeValBytes costs MapLookupMir.kind 8)
  ExceptT.mk (chargeValBytes costs MapLookupMir.compareKind 8)
  let leftObject := SymbolCodec.maxSmallLength < left.size
  let rightObject := SymbolCodec.maxSmallLength < right.size
  if leftObject then visitInstanceObject costs checkObject (.symbol left)
  if rightObject then visitInstanceObject costs checkObject (.symbol right)
  if leftObject ∧ rightObject ∧ depth = 1 then throw ⟨2, 5⟩
  if leftObject ∨ rightObject then
    ExceptT.mk (chargeValBytes costs MapLookupMir.compareKind (UInt64.ofNat (min left.size right.size)))

/-- In the distinct-handle case, native `obj_cmp` checks the two vector
arguments before visiting them, pays the vector copy and comparison costs, then compares
the contained symbols. Canonical short symbols are inline. Long symbols
visit their own objects and charge the minimum byte length. Other shapes
are delegated. The map passes the probe as the left operand. -/
def compareDistinctInstanceKeys (costs : Budget.Schedule) (depth : Nat)
    (checkObject : RuntimeVal → Except HostError Unit) (remaining : InstanceComparison) :
    InstanceComparison
  | .vector [.symbol right], .vector [.symbol left], initial =>
    let (paid, reached) := (chargeSingletonSymbolComparison costs depth checkObject left right).run initial
    (paid.map (fun _ => ValueOrder.compareValues (.vector [.symbol left]) (.vector [.symbol right])), reached)
  | key, probe, initial => remaining key probe initial

theorem distinct_instance_key_compare_success
    (fallback : ∀ key probe initial order, (remaining key probe initial).1 = .ok order →
      order = ValueOrder.compareValues probe key)
    (compared : (compareDistinctInstanceKeys costs depth checkObject remaining key probe initial).1 = .ok order) :
    order = ValueOrder.compareValues probe key := by
  unfold compareDistinctInstanceKeys at compared
  split at compared
  · split at compared
    simp only [Except.map] at compared
    split at compared
    · cases compared
    · exact Except.ok.inj compared.symm
  · exact fallback _ _ _ _ compared

def lookupInstanceFlag (costs : Budget.Schedule) (compareKey : InstanceComparison)
    (key : RuntimeVal) (rows : InstanceRows) (meter : Budget.Meter) :
    Except HostError (Option RuntimeVal) × Budget.Meter :=
  MapLookup.getByKey costs instanceMapEntrySize rows (compareKey key) meter

/-- Relate the metered lookup on the projected warm map to the extracted
instance presence import. The callback projects the same returned value. -/
theorem native_warm_instance_presence_uses_metered_lookup
    (env : Host) (caller : Caller) (word : U64)
    (costs : Budget.Schedule) (compareKey : InstanceComparison) (key : RuntimeVal) (rows : InstanceRows)
    (meter : Budget.Meter) (encode : RuntimeVal → U64)
    (current : env.currentContext = .ok (.Ok ⟨bytes,
      some (projectedLookup ((lookupInstanceFlag costs compareKey key rows meter).1.map (Option.map encode)),
        modified), linearMemCharged⟩)) :
    NativeStorageHas.Code.host.Host.native_has_contract_data env caller word .Instance =
      packPresence caller (match (lookupInstanceFlag costs compareKey key rows meter).1 with
        | .error error => .Err error
        | .ok value => .Ok value.isSome) := by
  rw [NativeStorageHas.Bridge.presence_import_matches]
  cases found : (lookupInstanceFlag costs compareKey key rows meter).1 <;>
    simp [NativeStorageHas.Bridge.importPresence, NativeStorageHas.Bridge.instancePresence,
      NativeStorageHas.Bridge.readInstance, NativeStorageHas.Bridge.initializeInstance,
      NativeStorageHas.Bridge.bindHost, NativeStorageHas.Bridge.presenceFromLookup,
      NativeStorageHas.Code.contextOfInput, current, found, projectedLookup, Except.map, Aeneas.Std.bind_ok]

/-- The extracted instance value read consumes the same projected map
lookup as presence and returns the selected Val or the precise Host error. -/
theorem native_warm_instance_get_uses_metered_lookup
    (env : Host) (word : U64)
    (costs : Budget.Schedule) (compareKey : InstanceComparison) (key : RuntimeVal) (rows : InstanceRows)
    (meter : Budget.Meter) (encode : RuntimeVal → U64)
    (current : env.currentContext = .ok (.Ok ⟨bytes,
      some (projectedLookup ((lookupInstanceFlag costs compareKey key rows meter).1.map (Option.map encode)),
        modified), linearMemCharged⟩)) :
    NativeStorageHas.Code.host.Host.native_get_instance_data env word =
      .ok (match (lookupInstanceFlag costs compareKey key rows meter).1 with
        | .error error => .Err error
        | .ok none => .Err ⟨3, 3⟩
        | .ok (some value) => .Ok (encode value)) := by
  rw [NativeStorageHas.Bridge.instance_get_matches]
  cases found : (lookupInstanceFlag costs compareKey key rows meter).1 with
  | error error =>
    simp [NativeStorageHas.Bridge.instanceValue, NativeStorageHas.Bridge.readInstance,
      NativeStorageHas.Bridge.initializeInstance, NativeStorageHas.Bridge.bindHost,
      NativeStorageHas.Bridge.valueFromLookup, NativeStorageHas.Code.contextOfInput,
      current, found, projectedLookup, Except.map, Aeneas.Std.bind_ok]
  | ok value =>
    cases value <;>
      simp [NativeStorageHas.Bridge.instanceValue, NativeStorageHas.Bridge.readInstance,
        NativeStorageHas.Bridge.initializeInstance, NativeStorageHas.Bridge.bindHost,
        NativeStorageHas.Bridge.valueFromLookup, NativeStorageHas.Code.contextOfInput,
        current, found, projectedLookup, Except.map, Aeneas.Std.bind_ok]

def decodeInstanceFlagLookup : Except HostError (Option RuntimeVal) → Except SorobanLean.Wasm.Trap Bool
  | .error error => .error (nativePresenceTrap error)
  | .ok none => .error (.hostError 3 3)
  | .ok (some (.bool flag)) => .ok flag
  | .ok (some _) => .error .unreachable

def chargeHostOperations (costs : Budget.Schedule) :
    List (Budget.CostType × Option UInt64) → Budget.Meter → Except SorobanLean.Wasm.Trap Unit × Budget.Meter
  | [], meter => (.ok (), meter)
  | (cost, input) :: remaining, meter =>
    match Budget.bulkCharge costs meter cost 1 input with
    | (.error failure, reached) => (.error (PoolSupplyHost.budgetError failure), reached)
    | (.ok (), reached) => chargeHostOperations costs remaining reached

def instanceImportEntryCharges : List (Budget.CostType × Option UInt64) :=
  [(4, none), (5, none)]

def instanceObjectReturnCharges : List (Budget.CostType × Option UInt64) :=
  [(5, none), (1, some 8)]

/-- Normal Host charges for the SDK's known inline `Owner` symbol in a
singleton vector, with valid frame memory and available object handles. -/
def poolOwnerKeyCharges : List (Budget.CostType × Option UInt64) :=
  [(4, none), (2, some 24), (1, some 8), (2, some 8), (2, some 16), (2, some 8), (1, some 64)] ++
    instanceObjectReturnCharges

def instanceImportEntry (costs : Budget.Schedule) (enabled : Bool) (meter : Budget.Meter) :
    Except SorobanLean.Wasm.Trap Unit × Budget.Meter :=
  if enabled then chargeHostOperations costs instanceImportEntryCharges meter else (.ok (), meter)

private def instanceValueReturn (costs : Budget.Schedule) (value : RuntimeVal)
    (meter : Budget.Meter) : Except SorobanLean.Wasm.Trap Unit × Budget.Meter :=
  match GuestInt256.encode #[] value with
  | .error error => (.error error, meter)
  | .ok (word, _) =>
    if (Value.rawTag word).isObject then chargeHostOperations costs instanceObjectReturnCharges meter
    else (.ok (), meter)

private def finishInstanceRead (costs : Budget.Schedule) (meterImports : Bool)
    (decode : Except HostError (Option RuntimeVal) → Except SorobanLean.Wasm.Trap α)
    (found : Except HostError (Option RuntimeVal)) (charged : Budget.Meter) :
    Except SorobanLean.Wasm.Trap α × Budget.Meter :=
  match found with
  | .ok (some value) =>
    if meterImports then
      let (returned, reached) := instanceValueReturn costs value charged
      (returned.bind fun _ => decode found, reached)
    else (decode found, charged)
  | _ => (decode found, charged)

@[simp] theorem finish_instance_read_unmetered (costs : Budget.Schedule)
    (decode : Except HostError (Option RuntimeVal) → Except SorobanLean.Wasm.Trap α)
    (found : Except HostError (Option RuntimeVal)) (charged : Budget.Meter) :
    finishInstanceRead costs false decode found charged = (decode found, charged) := by
  cases found with
  | error _ => rfl
  | ok value => cases value <;> rfl

/-- SDK instance `Storage::get` checks presence before reading its value.
The second lookup starts with the warmed rows and the meter after presence. -/
def runInstanceRead {α : Type} (costs : Budget.Schedule) (compareKey : InstanceComparison)
    (converted : Budget.Meter → Except HostError InstanceRows × Budget.Meter)
    (cached : Option InstanceRows) (key : RuntimeVal) (absent : α)
    (decode : Except HostError (Option RuntimeVal) → Except SorobanLean.Wasm.Trap α)
    (meter : Budget.Meter) (meterImports : Bool := false) : Except SorobanLean.Wasm.Trap α × Budget.Meter :=
  match instanceImportEntry costs meterImports meter with
  | (.error error, charged) => (.error error, charged)
  | (.ok (), entered) =>
    match prepareInstanceFlagRows costs compareKey converted cached entered with
    | (.error error, charged) => (.error (nativePresenceTrap error), charged)
    | (.ok rows, reached) =>
      match lookupInstanceFlag costs compareKey key rows reached with
      | (.error error, charged) => (.error (nativePresenceTrap error), charged)
      | (.ok none, charged) => (.ok absent, charged)
      | (.ok (some _), afterPresence) =>
        match instanceImportEntry costs meterImports afterPresence with
        | (.error error, charged) => (.error error, charged)
        | (.ok (), enteredGet) =>
          let (found, charged) := lookupInstanceFlag costs compareKey key rows enteredGet
          finishInstanceRead costs meterImports decode found charged

def runInstanceBoolRead (costs : Budget.Schedule) (compareKey : InstanceComparison)
    (converted : Budget.Meter → Except HostError InstanceRows × Budget.Meter)
    (cached : Option InstanceRows) (key : RuntimeVal) (meter : Budget.Meter) :
    Except SorobanLean.Wasm.Trap Bool × Budget.Meter :=
  runInstanceRead costs compareKey converted cached key false decodeInstanceFlagLookup meter

private def decodeInstanceOwnerLookup : Except HostError (Option RuntimeVal) →
    Except SorobanLean.Wasm.Trap (Option RuntimeVal)
  | .error error => .error (nativePresenceTrap error)
  | .ok none => .error (.hostError 3 3)
  | .ok (some owner) => .ok (some owner)

def runPoolOwnerRead (costs : Budget.Schedule) (compareKey : InstanceComparison)
    (converted : Budget.Meter → Except HostError InstanceRows × Budget.Meter)
    (cached : Option InstanceRows) (meter : Budget.Meter) (meterImports : Bool := false) :
    Except SorobanLean.Wasm.Trap (Option RuntimeVal) × Budget.Meter :=
  runInstanceRead costs compareKey converted cached PoolSupplyHost.poolOwnerKey
    none decodeInstanceOwnerLookup meter meterImports

/-- A successful metered owner read agrees with the typed instance slot
when successful native lookups project that slot. -/
theorem pool_owner_read_matches_slot
    {meter charged : Budget.Meter}
    {meterImports : Bool}
    (projects : ∀ entered rows ready, instanceImportEntry costs meterImports meter = (.ok (), entered) →
      prepareInstanceFlagRows costs compareKey converted cached entered =
      (.ok rows, ready) → ∀ start result charged,
      lookupInstanceFlag costs compareKey PoolSupplyHost.poolOwnerKey rows start = (.ok result, charged) →
      Storage.valueAt store (ctx.slot .instance PoolSupplyHost.poolOwnerKey) = result)
    (read : runPoolOwnerRead costs compareKey converted cached meter meterImports = (.ok owner, charged)) :
    PoolSupplyHost.readPoolOwner ctx store = .ok owner := by
  rw [PoolSupplyHost.read_pool_owner_slot]
  unfold runPoolOwnerRead runInstanceRead at read
  split at read
  · cases read
  · rename_i entered dispatched
    split at read
    · cases read
    · rename_i rows ready initialized
      split at read
      · cases read
      · rename_i _ absent
        cases read
        rw [projects entered rows ready dispatched initialized ready none _ absent]
      · split at read
        · cases read
        · rename_i enteredGet dispatchedGet
          rcases lookup : lookupInstanceFlag costs compareKey PoolSupplyHost.poolOwnerKey rows enteredGet with
            ⟨result, reached⟩
          rw [lookup] at read
          cases result with
          | error error => cases read
          | ok result =>
            cases result with
            | none => cases read
            | some value =>
              have atSlot := projects entered rows ready dispatched initialized enteredGet (some value) reached lookup
              simp only [finishInstanceRead] at read
              split at read
              · rcases returned : instanceValueReturn costs value reached with ⟨status, after⟩
                rw [returned] at read
                cases status with
                | error error => cases read
                | ok success =>
                  cases read
                  rw [atSlot]
              · cases read
                rw [atSlot]

theorem pool_owner_read_failure_preserves_meter
    {meter charged : Budget.Meter}
    (failed : prepareInstanceFlagRows costs compareKey converted cached meter = (.error error, charged) ∨
      ∃ rows ready, prepareInstanceFlagRows costs compareKey converted cached meter = (.ok rows, ready) ∧
        (lookupInstanceFlag costs compareKey PoolSupplyHost.poolOwnerKey rows ready = (.error error, charged) ∨
          ∃ value afterPresence,
            lookupInstanceFlag costs compareKey PoolSupplyHost.poolOwnerKey rows ready =
              (.ok (some value), afterPresence) ∧
            lookupInstanceFlag costs compareKey PoolSupplyHost.poolOwnerKey rows afterPresence =
              (.error error, charged))) :
    runPoolOwnerRead costs compareKey converted cached meter = (.error (nativePresenceTrap error), charged) := by
  rcases failed with init | ⟨rows, ready, init, presence | ⟨value, afterPresence, presence, get⟩⟩
  · simp [runPoolOwnerRead, runInstanceRead, instanceImportEntry, init]
  · simp [runPoolOwnerRead, runInstanceRead, instanceImportEntry, init, presence]
  · simp [runPoolOwnerRead, runInstanceRead, instanceImportEntry, init, presence, get, decodeInstanceOwnerLookup]

/-- Normal Host charges from `require_auth` dispatch through the direct
invoker comparison. The stored address and invoker use distinct handles.
The vector copy sizes come from the reached contract frame's argument list. -/
def poolOwnerAuthorizationCharges (state : GuestAuth.State) :
    Option RuntimeVal → List (Budget.CostType × Option UInt64)
  | some (.address _) | some (.contractAddress _) =>
    instanceImportEntryCharges ++ (match state.auth.frames with
      | current :: ancestors =>
        let argsBytes := Budget.satMul 8 (UInt64.ofNat current.args.length)
        [(2, some 24), (1, some argsBytes), (2, some argsBytes), (2, some 8)] ++
          (match ancestors with
           | invoker :: _ =>
             if invoker.isContractCall then [(5, none), (5, none), (5, none), (5, none), (3, some 48)]
             else []
           | [] => [])
      | [] => [])
  | _ => []

def chargePoolOwnerAuthorization (costs : Budget.Schedule) (enabled : Bool)
    (state : GuestAuth.State) (owner : Option RuntimeVal) (meter : Budget.Meter) :
    Except SorobanLean.Wasm.Trap Unit × Budget.Meter :=
  if enabled then chargeHostOperations costs (poolOwnerAuthorizationCharges state owner) meter
  else (.ok (), meter)

/-- After SDK owner lookup, meter the current invocation and immediate
invoker comparison before applying typed authorization. Further account
and delegated authorization modes use the typed boundary. -/
def runPoolOwnerGate (costs : Budget.Schedule) (compareKey : InstanceComparison)
    (converted : Budget.Meter → Except HostError InstanceRows × Budget.Meter)
    (cached : Option InstanceRows) (state : GuestAuth.State) (meter : Budget.Meter) (meterImports : Bool := false) :
    Except SorobanLean.Wasm.Trap GuestAuth.State × Budget.Meter :=
  match runPoolOwnerRead costs compareKey converted cached meter meterImports with
  | (.error failure, charged) => (.error failure, charged)
  | (.ok owner, charged) =>
    let (checked, reached) := chargePoolOwnerAuthorization costs meterImports state owner charged
    (checked.bind fun _ => PoolSupplyHost.requirePoolOwner state owner, reached)

theorem pool_owner_gate_lookup_failure_stops_authorization
    {meter charged : Budget.Meter}
    (read : runPoolOwnerRead costs compareKey converted cached meter meterImports = (.error error, charged)) :
    runPoolOwnerGate costs compareKey converted cached state meter meterImports = (.error error, charged) := by
  simp [runPoolOwnerGate, read]

theorem pool_owner_authorization_failure_stops_gate
    {meter charged reached : Budget.Meter}
    (read : runPoolOwnerRead costs compareKey converted cached meter meterImports = (.ok owner, charged))
    (failed : chargePoolOwnerAuthorization costs meterImports state owner charged = (.error error, reached)) :
    runPoolOwnerGate costs compareKey converted cached state meter meterImports = (.error error, reached) := by
  simp [runPoolOwnerGate, read, failed, Except.bind]

theorem pool_owner_gate_matches_typed_authorization
    {meter charged : Budget.Meter}
    (projects : ∀ entered rows ready, instanceImportEntry costs meterImports meter = (.ok (), entered) →
      prepareInstanceFlagRows costs compareKey converted cached entered =
      (.ok rows, ready) → ∀ start result charged,
      lookupInstanceFlag costs compareKey PoolSupplyHost.poolOwnerKey rows start = (.ok result, charged) →
      Storage.valueAt store (ctx.slot .instance PoolSupplyHost.poolOwnerKey) = result)
    (read : runPoolOwnerRead costs compareKey converted cached meter meterImports = (.ok owner, charged))
    (paid : chargePoolOwnerAuthorization costs meterImports state owner charged = (.ok (), reached)) :
    runPoolOwnerGate costs compareKey converted cached state meter meterImports =
      (PoolSupplyHost.authorizeOwner ctx store state, reached) := by
  have typed := pool_owner_read_matches_slot projects read
  simp [runPoolOwnerGate, read, paid, PoolSupplyHost.authorizeOwner, typed, Bind.bind, Except.bind]

theorem instance_bool_read_initialization_failure_precedes_lookup
    {meter : Budget.Meter}
    (failed : prepareInstanceFlagRows costs compareKey converted cached meter = (.error error, charged)) :
    runInstanceBoolRead costs compareKey converted cached key meter =
      (.error (nativePresenceTrap error), charged) := by
  simp [runInstanceBoolRead, runInstanceRead, instanceImportEntry, failed]

theorem instance_bool_read_absence_skips_get
    {meter : Budget.Meter}
    (initialized : prepareInstanceFlagRows costs compareKey converted cached meter = (.ok rows, reached))
    (absent : lookupInstanceFlag costs compareKey key rows reached = (.ok none, charged)) :
    runInstanceBoolRead costs compareKey converted cached key meter = (.ok false, charged) := by
  simp [runInstanceBoolRead, runInstanceRead, instanceImportEntry, initialized, absent]

theorem instance_bool_read_get_failure_uses_reached_meter
    {meter : Budget.Meter}
    (initialized : prepareInstanceFlagRows costs compareKey converted cached meter = (.ok rows, reached))
    (present : lookupInstanceFlag costs compareKey key rows reached = (.ok (some value), afterPresence))
    (failed : lookupInstanceFlag costs compareKey key rows afterPresence = (.error error, charged)) :
    runInstanceBoolRead costs compareKey converted cached key meter =
      (.error (nativePresenceTrap error), charged) := by
  simp [runInstanceBoolRead, runInstanceRead, instanceImportEntry, initialized, present, failed, decodeInstanceFlagLookup]

/-- Connect a failing extracted get to the SDK read after successful
presence. The second lookup supplies both the Host error and its meter. -/
theorem native_warm_instance_get_failure_matches_sdk_read
    (env : Host) (word : U64) (encode : RuntimeVal → U64) {meter : Budget.Meter}
    (initialized : prepareInstanceFlagRows costs compareKey converted cached meter = (.ok rows, ready))
    (present : lookupInstanceFlag costs compareKey key rows ready = (.ok (some value), afterPresence))
    (failed : lookupInstanceFlag costs compareKey key rows afterPresence = (.error error, charged))
    (current : env.currentContext = .ok (.Ok ⟨bytes,
      some (projectedLookup ((lookupInstanceFlag costs compareKey key rows afterPresence).1.map
        (Option.map encode)), modified), linearMemCharged⟩)) :
    NativeStorageHas.Code.host.Host.native_get_instance_data env word = .ok (.Err error) ∧
      runInstanceBoolRead costs compareKey converted cached key meter =
        (.error (nativePresenceTrap error), charged) := by
  constructor
  · simpa only [failed] using native_warm_instance_get_uses_metered_lookup env word costs compareKey key
      rows afterPresence encode current
  · exact instance_bool_read_get_failure_uses_reached_meter initialized present failed

open NativeStorageHas.Code.host.frame (Context)

private abbrev readNativeInstance {F T : Type} :=
  @NativeStorageHas.Code.host.data_helper.Host.with_instance_storage.closure.Insts.CoreOpsFunctionFnOnceTupleMut1ContextResultUHostError.call_once F T

private abbrev nativeInstanceCallback {F T : Type} :=
  @NativeStorageHas.Code.host.data_helper.Host.with_instance_storage.closure.Insts.CoreOpsFunctionFnOnceTupleMut1ContextResultUHostError F T

private theorem native_instance_stack_read {F T : Type}
    (callback : core.ops.function.FnOnce F NativeStorageHas.Code.storage.InstanceStorageMap
      (NativeStorageHas.Bridge.RustResult T))
    (env : Host) (payload : F) (stack : NativeStorageHas.Bridge.ContextStack)
    {response : NativeStorageHas.Bridge.RustResult T} {top updated : Context}
    (available : stack.borrowCount = 0) (frames : stack.contents.val = earlier ++ [top])
    (ran : readNativeInstance callback (env, payload) top = .ok (response, updated)) :
    ∃ next,
      NativeStorageHas.Bridge.applyContextStack stack (readNativeInstance callback (env, payload)) =
        .ok (response, next) ∧
      NativeStorageHas.Code.host.frame.Host.native_with_current_context_mut
        (nativeInstanceCallback callback) env stack (env, payload) = .ok response ∧
      next.borrowCount = 0 ∧ next.contents.val = earlier ++ [updated] := by
  obtain ⟨next, applied, released, written⟩ :=
    NativeStorageHas.Bridge.context_stack_writes_only_top stack _ available frames ran
  refine ⟨next, applied, ?_, released, written⟩
  refine (NativeStorageHas.Bridge.context_stack_apply_matches (nativeInstanceCallback callback)
    env stack (env, payload)).trans ?_
  change Aeneas.Std.bind
    (NativeStorageHas.Bridge.applyContextStack stack (readNativeInstance callback (env, payload))) _ = _
  rw [applied, Aeneas.Std.bind_ok]

/-- The extracted callback returns the cold frame with the initialized
cache even when its projected presence lookup returns a Host error. -/
theorem native_cold_instance_presence_writes_cache
    (env : Host) (word : U64) (frame : Context)
    (cold : frame.storage = none) (loaded : frame.frame = some bytes)
    (decoded : env.decodeInstance bytes = .ok (.Ok lookup)) :
    readNativeInstance NativeStorageHas.Bridge.instancePresenceClosure (env, (word, env)) frame =
      Aeneas.Std.bind (NativeStorageHas.Bridge.presenceFromLookup lookup)
        (fun verdict => .ok (verdict, { frame with storage := some ⟨lookup, false⟩ })) := by
  have callback := NativeStorageHas.Bridge.instance_read_callback_matches
    NativeStorageHas.Bridge.instancePresenceClosure env (word, env) frame
  have kernel := NativeStorageHas.Bridge.instance_presence_kernel_matches env word ⟨lookup, false⟩
  change NativeStorageHas.Code.host.Host.native_has_contract_data.closure.Insts.CoreOpsFunctionFnOnceTupleShared2InstanceStorageMapResultBoolHostError.call_once
    (word, env) ⟨lookup, false⟩ = _ at kernel
  simpa [readNativeInstance, NativeStorageHas.Bridge.readInstance,
    NativeStorageHas.Bridge.initializeInstance, kernel,
    cold, loaded, decoded, Aeneas.Std.bind_ok] using callback

/-- Carry the cache installed by the extracted presence callback back to
the top of the projected context stack. The lower frames are preserved
even if the presence callback returns a Host error. -/
theorem native_cold_instance_presence_writes_top_frame
    (env : Host) (word : U64) (frame : Context) (stack : NativeStorageHas.Bridge.ContextStack)
    {outcome : NativeStorageHas.Bridge.RustResult Bool}
    (available : stack.borrowCount = 0) (frames : stack.contents.val = earlier ++ [frame])
    (cold : frame.storage = none) (loaded : frame.frame = some bytes)
    (decoded : env.decodeInstance bytes = .ok (.Ok lookup))
    (looked : NativeStorageHas.Bridge.presenceFromLookup lookup = .ok outcome) :
    ∃ next,
      NativeStorageHas.Bridge.applyContextStack stack
        (readNativeInstance NativeStorageHas.Bridge.instancePresenceClosure (env, (word, env))) =
        .ok (outcome, next) ∧
      NativeStorageHas.Code.host.frame.Host.native_with_current_context_mut
        (nativeInstanceCallback NativeStorageHas.Bridge.instancePresenceClosure)
          env stack (env, (word, env)) = .ok outcome ∧
      next.borrowCount = 0 ∧ next.contents.val = earlier ++ [{ frame with storage := some ⟨lookup, false⟩ }] := by
  have ran := native_cold_instance_presence_writes_cache env word frame cold loaded decoded
  rw [looked, Aeneas.Std.bind_ok] at ran
  exact native_instance_stack_read NativeStorageHas.Bridge.instancePresenceClosure env (word, env)
    stack available frames ran

/-- Refreshing a projected metered lookup changes the receipt encoded in
the cache projection. It retains the frame and the cache's modified bit. -/
def projectNextInstanceLookup (frame : Context) (lookup : NativeStorageHas.Code.HostCall (Option U64)) :
    Context :=
  { frame with storage := frame.storage.map fun cached => { cached with map := lookup } }

/-- The cold presence callback supplies the warm frame to the native value
callback. The latter uses the same rows and starts at the presence meter. -/
theorem native_cold_instance_presence_then_get
    (env : Host) (word : U64) (frame : Context) (encode : RuntimeVal → U64)
    (cold : frame.storage = none) (loaded : frame.frame = some bytes)
    (decoded : env.decodeInstance bytes = .ok (.Ok (projectedLookup
      ((lookupInstanceFlag costs compareKey key rows ready).1.map (Option.map encode)))))
    (present : lookupInstanceFlag costs compareKey key rows ready = (.ok (some value), afterPresence)) :
    ∃ warmed,
      readNativeInstance NativeStorageHas.Bridge.instancePresenceClosure (env, (word, env)) frame =
        .ok (.Ok true, warmed) ∧
      warmed = { frame with storage := some ⟨projectedLookup (.ok (some (encode value))), false⟩ } ∧
      let projected := projectedLookup
        ((lookupInstanceFlag costs compareKey key rows afterPresence).1.map (Option.map encode))
      let next := projectNextInstanceLookup warmed projected
      readNativeInstance NativeStorageHas.Bridge.instanceValueClosure (env, (word, env)) next =
        Aeneas.Std.bind (NativeStorageHas.Bridge.valueFromLookup projected)
          (fun verdict => .ok (verdict, next)) := by
  have warmed := native_cold_instance_presence_writes_cache env word frame cold loaded decoded
  rw [present] at warmed
  refine ⟨{ frame with storage := some ⟨projectedLookup (.ok (some (encode value))), false⟩ }, ?_, rfl, ?_⟩
  · simpa [NativeStorageHas.Bridge.presenceFromLookup, NativeStorageHas.Bridge.bindHost,
      projectedLookup, Except.map, Aeneas.Std.bind_ok] using warmed
  · dsimp only
    let projected := projectedLookup
      ((lookupInstanceFlag costs compareKey key rows afterPresence).1.map (Option.map encode))
    let next := projectNextInstanceLookup
      { frame with storage := some ⟨projectedLookup (.ok (some (encode value))), false⟩ } projected
    have callback := NativeStorageHas.Bridge.instance_read_callback_matches
      NativeStorageHas.Bridge.instanceValueClosure env (word, env) next
    have kernel := NativeStorageHas.Bridge.instance_value_kernel_matches env word ⟨projected, false⟩
    change NativeStorageHas.Code.host.Host.native_get_instance_data.closure.Insts.CoreOpsFunctionFnOnceTupleShared2InstanceStorageMapResultValHostError.call_once
      (word, env) ⟨projected, false⟩ = _ at kernel
    simpa [readNativeInstance, next, projected, projectNextInstanceLookup,
      NativeStorageHas.Bridge.readInstance, NativeStorageHas.Bridge.initializeInstance,
      kernel, Aeneas.Std.bind_ok] using callback

/-- Reproject the lookup receipt for the next import at the top of the
stack. The frame, instance-cache metadata and lower frames are retained. -/
def projectNextInstanceStackLookup (stack : NativeStorageHas.Bridge.ContextStack)
    (lookup : NativeStorageHas.Code.HostCall (Option U64)) : NativeStorageHas.Bridge.ContextStack :=
  match stack.contents.val.getLast? with
  | none => stack
  | some top =>
    let updated := stack.contents.val.set (stack.contents.val.length - 1) (projectNextInstanceLookup top lookup)
    { stack with contents := alloc.vec.Vec.from updated (by simp [updated]) }

def instanceFlagHostResult (encode : RuntimeVal → U64) :
    Except HostError (Option RuntimeVal) → NativeStorageHas.Bridge.RustResult U64
  | .error error => .Err error
  | .ok none => .Err ⟨3, 3⟩
  | .ok (some value) => .Ok (encode value)

def decodeNativeInstanceFlag : NativeStorageHas.Bridge.RustResult U64 → Except SorobanLean.Wasm.Trap Bool
  | .Err error => .error (nativePresenceTrap error)
  | .Ok word =>
    match Value.tryBool word.bv with
    | some flag => .ok flag
    | none => .error .unreachable

private theorem projected_instance_flag_decodes (encode : RuntimeVal → U64)
    (boolTag : ∀ value, Value.tryBool (encode value).bv =
      match value with | .bool flag => some flag | _ => none)
    (found : Except HostError (Option RuntimeVal)) :
    decodeInstanceFlagLookup found = decodeNativeInstanceFlag (instanceFlagHostResult encode found) := by
  cases found with
  | error => rfl
  | ok value =>
    cases value with
    | none => rfl
    | some value =>
      simp only [instanceFlagHostResult, decodeNativeInstanceFlag, boolTag]
      cases value <;> rfl

private theorem projected_instance_flag_host_result (encode : RuntimeVal → U64)
    (found : Except HostError (Option RuntimeVal)) :
    NativeStorageHas.Bridge.valueFromLookup (projectedLookup (found.map (Option.map encode))) =
      .ok (instanceFlagHostResult encode found) := by
  cases found with
  | error =>
    simp [projectedLookup, instanceFlagHostResult, NativeStorageHas.Bridge.valueFromLookup,
      NativeStorageHas.Bridge.bindHost, Except.map, Aeneas.Std.bind_ok]
  | ok value =>
    cases value <;>
      simp [projectedLookup, instanceFlagHostResult, NativeStorageHas.Bridge.valueFromLookup,
        NativeStorageHas.Bridge.bindHost, Except.map, Aeneas.Std.bind_ok]

/-- The value lookup uses the stack returned by successful cold presence.
Both native calls release the borrow and preserve lower frames. The
second receipt determines both the native value or error and the SDK
Bool or trap at the reached meter. -/
theorem native_cold_instance_stack_get
    (env : Host) (word : U64) (frame : Context) (stack : NativeStorageHas.Bridge.ContextStack)
    (encode : RuntimeVal → U64) {meter : Budget.Meter}
    (boolTag : ∀ value, Value.tryBool (encode value).bv =
      match value with | .bool flag => some flag | _ => none)
    (available : stack.borrowCount = 0) (frames : stack.contents.val = earlier ++ [frame])
    (cold : frame.storage = none) (loaded : frame.frame = some bytes)
    (decoded : env.decodeInstance bytes = .ok (.Ok (projectedLookup
      ((lookupInstanceFlag costs compareKey key rows ready).1.map (Option.map encode)))))
    (initialized : prepareInstanceFlagRows costs compareKey converted none meter = (.ok rows, ready))
    (present : lookupInstanceFlag costs compareKey key rows ready = (.ok (some value), afterPresence))
    (read : lookupInstanceFlag costs compareKey key rows afterPresence = (found, charged)) :
    let projected := projectedLookup (found.map (Option.map encode))
    let outcome := instanceFlagHostResult encode found
    ∃ hasStack endStack,
      NativeStorageHas.Bridge.applyContextStack stack
        (readNativeInstance NativeStorageHas.Bridge.instancePresenceClosure (env, (word, env))) =
        .ok (.Ok true, hasStack) ∧
      NativeStorageHas.Code.host.frame.Host.native_with_current_context_mut
        (nativeInstanceCallback NativeStorageHas.Bridge.instancePresenceClosure)
          env stack (env, (word, env)) = .ok (.Ok true) ∧
      hasStack.borrowCount = 0 ∧
      (let getStack := projectNextInstanceStackLookup hasStack projected
       NativeStorageHas.Code.host.frame.Host.native_with_current_context_mut
           (nativeInstanceCallback NativeStorageHas.Bridge.instanceValueClosure)
             env getStack (env, (word, env)) = .ok outcome ∧
         NativeStorageHas.Bridge.applyContextStack getStack
           (readNativeInstance NativeStorageHas.Bridge.instanceValueClosure (env, (word, env))) =
           .ok (outcome, endStack)) ∧
      endStack.borrowCount = 0 ∧
      endStack.contents.val = earlier ++ [{ frame with storage := some ⟨projected, false⟩ }] ∧
      runInstanceBoolRead costs compareKey converted none key meter = (decodeNativeInstanceFlag outcome, charged) := by
  have decodedFirst : env.decodeInstance bytes = .ok (.Ok (projectedLookup (.ok (some (encode value))))) := by
    simpa only [present, Except.map, Option.map] using decoded
  have looked : NativeStorageHas.Bridge.presenceFromLookup (projectedLookup (.ok (some (encode value)))) =
      .ok (.Ok true) := by
    simp [projectedLookup, NativeStorageHas.Bridge.presenceFromLookup, NativeStorageHas.Bridge.bindHost,
      Aeneas.Std.bind_ok]
  obtain ⟨hasStack, hasEffect, hasNative, hasReleased, hasFrames⟩ :=
    native_cold_instance_presence_writes_top_frame env word frame stack available frames cold loaded decodedFirst looked
  obtain ⟨warmed, _, warmFrame, nextRead⟩ :=
    native_cold_instance_presence_then_get env word frame encode cold loaded decoded present
  let projected := projectedLookup (found.map (Option.map encode))
  let next := projectNextInstanceLookup warmed projected
  let getStack := projectNextInstanceStackLookup hasStack projected
  have getFrames : getStack.contents.val = earlier ++ [next] := by
    simp [getStack, next, projectNextInstanceStackLookup, hasFrames, warmFrame]
  have getReleased : getStack.borrowCount = 0 := by
    simp [getStack, projectNextInstanceStackLookup, hasFrames, hasReleased]
  have readValue : readNativeInstance NativeStorageHas.Bridge.instanceValueClosure (env, (word, env)) next =
      .ok (instanceFlagHostResult encode found, next) := by
    simpa only [next, projected, read, projected_instance_flag_host_result, Aeneas.Std.bind_ok] using nextRead
  obtain ⟨endStack, getEffect, getNative, endReleased, endFrames⟩ :=
    native_instance_stack_read NativeStorageHas.Bridge.instanceValueClosure env (word, env)
      getStack getReleased getFrames readValue
  refine ⟨hasStack, endStack, hasEffect, hasNative, hasReleased, ⟨getNative, getEffect⟩, endReleased, ?_,
    ?_⟩
  · simpa [next, warmFrame, projectNextInstanceLookup] using endFrames
  · simp [runInstanceBoolRead, runInstanceRead, instanceImportEntry, initialized, present, read,
      projected_instance_flag_decodes encode boolTag]

/-- In a projected instance map with an ordered slot for the flag, a lookup
that passes its metered charges and comparisons must return that slot. -/
theorem instance_lookup_reads_ordered_slot
    {rows : InstanceRows} {meter : Budget.Meter}
    (target : Nat) (fits : target < rows.size)
    (ordered : ∀ i (inBounds : i < rows.size) initial order,
      (compareKey key rows[i].1 initial).1 = .ok order → order = compare i target)
    (read : lookupInstanceFlag costs compareKey key rows meter = (.ok value, charged)) :
    value = some rows[target].2 :=
  MapLookup.keyed_success_reads_target costs instanceMapEntrySize rows (compareKey key)
    meter target fits ordered (congrArg Prod.fst read)

/-- Budget failures in either lookup are still possible. Once both
lookups succeed, the SDK decodes the same value selected in the warmed map. -/
theorem instance_bool_read_decodes_ordered_slot
    {meter : Budget.Meter}
    (initialized : prepareInstanceFlagRows costs compareKey converted cached meter = (.ok rows, reached))
    (target : Nat) (fits : target < rows.size)
    (ordered : ∀ i (inBounds : i < rows.size) initial order,
      (compareKey key rows[i].1 initial).1 = .ok order → order = compare i target)
    (presence : lookupInstanceFlag costs compareKey key rows reached = (.ok first, afterPresence))
    (get : lookupInstanceFlag costs compareKey key rows afterPresence = (.ok second, charged)) :
    runInstanceBoolRead costs compareKey converted cached key meter =
      ((match rows[target].2 with
        | .bool flag => .ok flag
        | _ => .error .unreachable), charged) := by
  have firstAt := instance_lookup_reads_ordered_slot target fits ordered presence
  have secondAt := instance_lookup_reads_ordered_slot target fits ordered get
  rw [firstAt] at presence
  rw [secondAt] at get
  simp only [runInstanceBoolRead, runInstanceRead, instanceImportEntry, Bool.false_eq_true, ite_false,
    finish_instance_read_unmetered,
    initialized, presence, get]
  cases rows[target].2 <;> rfl

theorem pool_read_absent_skips_get
    {costs meter view depth remaining contract raw allocated}
    (paid : Budget.bulkCharge costs meter kind iterations input = (.ok (), allocated)) :
    let presence := runNativePersistentPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw
    presence.verdict = .Ok false →
    runPoolReadPrelude costs effects view depth remaining contract raw meter = (.ok none, presence.meter) := by
  dsimp only
  intro absent
  simp [runPoolReadPrelude, runDurableReadPrelude, paid, absent]

theorem pool_read_second_allocation_failure_precedes_lookup
    {costs meter view depth remaining contract raw allocated error charged}
    (paid : Budget.bulkCharge costs meter kind iterations input = (.ok (), allocated)) :
    let presence := runNativePersistentPresenceReads costs allocated view.footprint view.ledger
      depth remaining contract raw
    presence.verdict = .Ok true →
    Budget.bulkCharge costs presence.meter kind iterations input = (.error error, charged) →
    runPoolReadPrelude costs effects view depth remaining contract raw meter = (.error (allocationError error), charged) := by
  dsimp only
  intro present rejected
  simp [runPoolReadPrelude, runDurableReadPrelude, paid, present, rejected]

private theorem durable_read_prelude_reaches_ttl_read
    {costs meter view presenceAt order key entry charged}
    (ran : runDurableReadPrelude costs view presenceAt order key meter = (.ok (some entry), charged)) :
    ∃ paid, StorageMutation.readTtlSlot costs order view.footprint view.ledger key paid =
      (.ok entry, charged) := by
  unfold runDurableReadPrelude at ran
  split at ran
  · cases ran
  · dsimp only at ran
    split at ran
    · cases ran
    · cases ran
    · split at ran
      · cases ran
      · rename_i paid _
        rcases read : StorageMutation.readTtlSlot costs order view.footprint view.ledger key paid
          with ⟨observed, nextMeter⟩
        rw [read] at ran
        cases observed with
        | error error => cases ran
        | ok value =>
          simp only [Except.map, Prod.mk.injEq, Except.ok.injEq, Option.some.injEq] at ran
          obtain ⟨rfl, rfl⟩ := ran
          exact ⟨paid, read⟩

private theorem durable_read_prelude_returns_ordered_row
    {costs meter view presenceAt order key entry charged}
    (ran : runDurableReadPrelude costs view presenceAt order key meter = (.ok (some entry), charged))
    (target : Nat) (fits : target < view.ledger.size)
    (ordered : ∀ index (inBounds : index < view.ledger.size) initial result,
      (order key view.ledger[index].1 initial).1 = .ok result → result = compare index target) :
    view.ledger[target].2 = some entry := by
  obtain ⟨paid, read⟩ := durable_read_prelude_reaches_ttl_read ran
  exact StorageMutation.read_ttl_success_reads_ordered_row target fits ordered read

theorem pool_read_prelude_returns_ordered_row
    {costs meter view depth remaining contract raw entry charged}
    (ran : runPoolReadPrelude costs effects view depth remaining contract raw meter = (.ok (some entry), charged))
    (target : Nat) (fits : target < view.ledger.size)
    (ordered :
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
      ∀ index (inBounds : index < view.ledger.size) initial order,
        ((effects.withContractComparison costs depth remaining).compare nativeKey view.ledger[index].1 initial).1 =
          .ok order → order = compare index target) :
    view.ledger[target].2 = some entry :=
  durable_read_prelude_returns_ordered_row ran target fits ordered

theorem temporary_read_prelude_returns_ordered_row
    {costs meter view depth remaining contract raw entry charged}
    (ran : runTemporaryReadPrelude costs effects view depth remaining contract raw meter = (.ok (some entry), charged))
    (target : Nat) (fits : target < view.ledger.size)
    (ordered :
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Temporary
      ∀ index (inBounds : index < view.ledger.size) initial order,
        ((effects.withContractComparison costs depth remaining).compare nativeKey view.ledger[index].1 initial).1 =
          .ok order → order = compare index target) :
    view.ledger[target].2 = some entry :=
  durable_read_prelude_returns_ordered_row ran target fits ordered

/-- The SDK's temporary read selects the same ledger slot in both
the presence and value paths. Absence can only come from the projected
empty row, and a reached lookup returns the projected entry. -/
theorem temporary_read_prelude_selects_slot
    {costs meter view depth remaining contract raw value charged}
    (ran : runTemporaryReadPrelude costs effects view depth remaining contract raw meter = (.ok value, charged))
    (target : Nat) (fits : target < view.ledger.size)
    (presenceOrder : ∀ i (inBounds : i < view.ledger.size) initial order,
      ((MapLookup.compareContractData costs (ScValCompare.compareProjected costs depth remaining)
        contract raw .Temporary) view.ledger[i].1 initial).1 = .ok order → order = compare i target)
    (readOrder :
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Temporary
      ∀ i (inBounds : i < view.ledger.size) initial order,
        ((effects.withContractComparison costs depth remaining).compare nativeKey view.ledger[i].1 initial).1 =
          .ok order → order = compare i target) :
    value = view.ledger[target].2 := by
  cases value with
  | some entry => exact (temporary_read_prelude_returns_ordered_row ran target fits readOrder).symm
  | none =>
    unfold runTemporaryReadPrelude runDurableReadPrelude at ran
    split at ran
    · cases ran
    · dsimp only at ran
      split at ran
      · cases ran
      · rename_i absent
        have selected := presence_reads_ordered_row target fits presenceOrder absent
        cases stored : view.ledger[target].2 with
        | none => rfl
        | some entry => simp [stored] at selected
      · split at ran
        · cases ran
        · rename_i result _
          rcases looked : StorageMutation.readTtlSlot costs
              (effects.withContractComparison costs depth remaining).compare view.footprint view.ledger
              (NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Temporary) result
            with ⟨observed, nextMeter⟩
          rw [looked] at ran
          cases observed <;> cases ran

abbrev PoolDecodedCache := RuntimeVal → Option ContractDataXdr.PersistentEntry

def updatePoolCache (cache : PoolDecodedCache) (key : RuntimeVal)
    (value : Option ContractDataXdr.PersistentEntry) : PoolDecodedCache :=
  fun other => if other = key then value else cache other

/-- Expose the decoded XDR row to the conversion and SDK field-decoding
stage, while recording the reached lazy cache even on a key-check error. -/
def runPoolReadWithDecodedEntry (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (view : PersistentTtlView) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key : RuntimeVal)
    (cache : PoolDecodedCache) (meter : Budget.Meter) :
    Except SorobanLean.Wasm.Trap RuntimeVal × PoolDecodedCache × Budget.Meter :=
  let raw := ScValEncode.encode key
  match runPoolReadPrelude costs effects view depth remaining contract raw meter with
  | (.error error, charged) => (.error (nativePresenceTrap error), cache, charged)
  | (.ok none, charged) => (.error (.hostError 0 30), cache, charged)
  | (.ok (some entry), charged) =>
    let read := LazyEntry.read costs decodePoolPersistentRow
      (verifyDecodedPoolKey costs depth remaining contract raw) ⟨some entry.1, cache key⟩ charged
    ((read.result.map ContractDataXdr.PersistentEntry.value).mapError nativePresenceTrap,
      updatePoolCache cache key read.state.cached, read.meter)

theorem pool_decoded_read_cache_hit
    {costs effects view depth remaining contract key cache meter entry charged cached}
    (lookup : runPoolReadPrelude costs effects view depth remaining contract (ScValEncode.encode key) meter =
      (.ok (some entry), charged))
    (warm : cache key = some cached) :
    runPoolReadWithDecodedEntry costs effects view depth remaining contract key cache meter =
      (.ok cached.value, cache, charged) := by
  have hit := LazyEntry.cached_read_skips_decode_and_key_check
    (schedule := costs) (decodeXdr := decodePoolPersistentRow)
    (verifyKey := verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key))
    (entry := ⟨some entry.1, cache key⟩) (meter := charged) warm
  have same : updatePoolCache cache key (cache key) = cache := by
    funext other
    by_cases atKey : other = key
    · subst other
      simp [updatePoolCache]
    · simp [updatePoolCache, atKey]
  simp [runPoolReadWithDecodedEntry, lookup, hit, same, Except.map, Except.mapError]

/-- On a cold read, `ValDeser` can fail before XDR decoding, entry
allocation, or key verification. The failed charge leaves the cache
unchanged. -/
theorem cold_pool_read_deser_failure
    {start : Budget.Meter} {failure : Budget.MeterError}
    (lookup : runPoolReadPrelude costs effects view depth remaining contract (ScValEncode.encode key) start =
      (.ok (some entry), reached))
    (cold : cache key = none)
    (failed : LazyEntry.decodeCharge costs entry.1 reached = (.error failure, charged)) :
    runPoolReadWithDecodedEntry costs effects view depth remaining contract key cache start =
      (.error (budgetError failure), cache, charged) := by
  have rejected := LazyEntry.deser_failure_precedes_decode_allocation_and_key_check
    (entry := ⟨some entry.1, cache key⟩) (decodeXdr := decodePoolPersistentRow)
    (verifyKey := verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key))
    cold rfl failed
  have same : updatePoolCache cache key (cache key) = cache := by
    funext other
    by_cases atKey : other = key
    · subst other
      simp [updatePoolCache]
    · simp [updatePoolCache, atKey]
  have trap : nativePresenceTrap (MapLookup.meterError failure) = budgetError failure := by
    cases failure <;> rfl
  simp [runPoolReadWithDecodedEntry, lookup, rejected, same, trap, Except.map, Except.mapError]

/-- Connect the failed cold read at its reached native RefCell budget to
the exact Host error and the meter retained by the SDK read. -/
theorem native_cold_pool_read_deser_failure
    {start : Budget.Meter} {failure : Budget.MeterError}
    (cell : NativeBudget.RefCellEffects.Cell) (free : cell.borrowCount = 0)
    (lookup : runPoolReadPrelude (schedule cell.contents) effects view depth remaining contract
      (ScValEncode.encode key) start = (.ok (some entry), meter cell.contents))
    (cold : cache key = none)
    (failed : LazyEntry.decodeCharge (schedule cell.contents) entry.1 (meter cell.contents) =
      (.error failure, charged)) :
    let size := UInt64.ofNat entry.1.size
    let count : U64 := ⟨iterations.toBitVec⟩
    let input : Option U64 := some ⟨size.toBitVec⟩
    let receipt := NativeBudget.RefCellEffects.run cell .ValDeser count input
    Aeneas.Std.bind (NativeBudget.Code.budget.Budget.bulk_charge cell .ValDeser count input)
        (fun verdict => .ok (storageChargeVerdict verdict)) =
      .ok (.Err (MapLookup.meterError failure)) ∧
    runPoolReadWithDecodedEntry (schedule cell.contents) effects view depth remaining contract key cache start =
      (.error (budgetError failure), cache, meter receipt.cell.contents) := by
  obtain ⟨error, reached⟩ := native_lazy_deser_budget_matches cell free entry.1
  rw [failed] at error reached
  dsimp only at error reached ⊢
  constructor
  · cases failure <;> exact error.symm
  · rw [reached]
    exact cold_pool_read_deser_failure lookup cold failed

private theorem lazy_contract_read_success
    {α : Type} {decodeRow : ByteArray → Except HostError α} {meter : Budget.Meter}
    {row : α} {cached : Option α}
    {verify : α → Budget.Meter → Except HostError Bool × Budget.Meter}
    (read : (LazyEntry.read costs decodeRow verify ⟨some bytes, cached⟩ meter).result = .ok row) :
    (cached = some row ∨ cached = none ∧ decodeRow bytes = .ok row ∧
      ∃ start checked, verify row start = (.ok true, checked)) ∧
      (LazyEntry.read costs decodeRow verify ⟨some bytes, cached⟩ meter).state.cached = some row := by
  cases cached with
  | some value =>
    have same := LazyEntry.cached_read_skips_decode_and_key_check (schedule := costs)
      (decodeXdr := decodeRow) (verifyKey := verify)
      (entry := ⟨some bytes, some value⟩) (meter := meter) rfl
    rw [same] at read ⊢
    cases read
    exact ⟨.inl rfl, rfl⟩
  | none =>
    cases charged : LazyEntry.decodeCharge costs bytes meter with
    | mk outcome next =>
      cases outcome with
      | error error => simp [LazyEntry.read, LazyEntry.decode, charged] at read
      | ok accepted =>
        cases accepted
        cases decoded : decodeRow bytes with
        | error error => simp [LazyEntry.read, LazyEntry.decode, charged, decoded] at read
        | ok value =>
          cases allocated : LazyEntry.entryAllocation costs next with
          | mk outcome finalMeter =>
            cases outcome with
            | error error => simp [LazyEntry.read, LazyEntry.decode, charged, decoded, allocated] at read
            | ok accepted =>
              cases accepted
              rcases verified : verify value finalMeter with ⟨outcome, checked⟩
              cases outcome with
              | error error =>
                simp [LazyEntry.read, LazyEntry.decode, charged, decoded, allocated, verified] at read
              | ok matched =>
                cases matched
                · simp [LazyEntry.read, LazyEntry.decode, charged, decoded, allocated, verified] at read
                · simp [LazyEntry.read, LazyEntry.decode, charged, decoded, allocated, verified] at read
                  cases read
                  refine ⟨.inr ⟨rfl, rfl, finalMeter, checked, verified⟩, ?_⟩
                  simp [LazyEntry.read, LazyEntry.decode, charged, decoded, allocated, verified]

/-- After selecting a present temporary entry, the Host reads its lazy XDR
row and converts the stored ScVal. Booleans take the existing inline path. -/
def readTemporaryContractValue (costs : Budget.Schedule) (depth : Nat)
    (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId) (raw : ByteArray)
    (admitObject : Except HostError Unit) (remainingConversion : InstanceValConversion)
    (cached : Option ContractDataXdr.Entry) (entry : Entry) (meter : Budget.Meter) :
    Except SorobanLean.Wasm.Trap RuntimeVal × Budget.Meter :=
  let read := LazyEntry.read costs decodeTemporaryContractRow
    (verifyDecodedContractDataKey costs depth remaining contract raw .Temporary)
    ⟨some entry.1, cached⟩ meter
  match read.result with
  | .error error => (.error (nativePresenceTrap error), read.meter)
  | .ok row =>
    let (converted, reached) := convertInstanceHostVal costs admitObject remainingConversion depth row.value read.meter
    (converted.mapError nativePresenceTrap, reached)

/-- Every accepted value conversion comes from the cached row or its
temporary XDR decoding, with conversion starting at the reached read meter. -/
theorem temporary_contract_value_from_decoded_row {meter : Budget.Meter}
    (ran : readTemporaryContractValue costs depth remaining contract raw admitObject remainingConversion
      cached entry meter = (.ok value, charged)) :
    let reached := (LazyEntry.read costs decodeTemporaryContractRow
      (verifyDecodedContractDataKey costs depth remaining contract raw .Temporary)
      ⟨some entry.1, cached⟩ meter).meter
    ∃ row,
      (cached = some row ∨ cached = none ∧ decodeTemporaryContractRow entry.1 = .ok row) ∧
      convertInstanceHostVal costs admitObject remainingConversion depth row.value reached =
        (.ok value, charged) := by
  dsimp only
  unfold readTemporaryContractValue at ran
  dsimp only at ran
  split at ran
  · cases ran
  · rename_i row readRow
    have fromRow : cached = some row ∨ cached = none ∧ decodeTemporaryContractRow entry.1 = .ok row :=
      (lazy_contract_read_success readRow).1.imp id (fun cold => ⟨cold.1, cold.2.1⟩)
    rcases converted : convertInstanceHostVal costs admitObject remainingConversion depth row.value
      (LazyEntry.read costs decodeTemporaryContractRow
        (verifyDecodedContractDataKey costs depth remaining contract raw .Temporary)
        ⟨some entry.1, cached⟩ meter).meter with ⟨result, reached⟩
    rw [converted] at ran
    cases result with
    | error err => cases ran
    | ok observed =>
      cases ran
      exact ⟨row, fromRow, converted⟩

/-- A projected Boolean has the exact successful value and adds no
conversion charge after the native entry read. -/
theorem temporary_contract_bool_value_exact
    {meter : Budget.Meter}
    (source : match cached with
      | some row => row.value = .bool flag
      | none => ∀ row, decodeTemporaryContractRow entry.1 = .ok row → row.value = .bool flag)
    (ran : readTemporaryContractValue costs (depth + 1) remaining contract raw admitObject remainingConversion
      cached entry meter = (.ok value, charged)) :
    value = .bool flag ∧ charged =
      (LazyEntry.read costs decodeTemporaryContractRow
        (verifyDecodedContractDataKey costs (depth + 1) remaining contract raw .Temporary)
        ⟨some entry.1, cached⟩ meter).meter := by
  obtain ⟨row, origin, converted⟩ := temporary_contract_value_from_decoded_row ran
  have payload : row.value = .bool flag := by
    rcases origin with cachedRow | ⟨cold, decoded⟩
    · simpa only [cachedRow] using source
    · rw [cold] at source
      exact source row decoded
  rw [payload, instance_bool_conversion_is_inline] at converted
  exact ⟨(Except.ok.inj (congrArg Prod.fst converted)).symm,
    (congrArg Prod.snd converted).symm⟩

private theorem pool_decoded_read_reaches_lookup
    {meter : Budget.Meter}
    (ran : runPoolReadWithDecodedEntry costs effects view depth remaining contract key cache meter =
      (.ok value, next, charged)) :
    ∃ (entry : Entry) (row : ContractDataXdr.PersistentEntry) (lookupMeter : Budget.Meter),
      runPoolReadPrelude costs effects view depth remaining contract (ScValEncode.encode key) meter =
        (.ok (some entry), lookupMeter) ∧ value = row.value ∧
      (cache key = some row ∨ cache key = none ∧ decodePoolPersistentRow entry.1 = .ok row ∧
        ∃ start checked, verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key)
          row start = (.ok true, checked)) ∧
      next = updatePoolCache cache key (some row) := by
  rcases lookup : runPoolReadPrelude costs effects view depth remaining contract (ScValEncode.encode key) meter
    with ⟨found, lookupMeter⟩
  cases found with
  | error error => simp [runPoolReadWithDecodedEntry, lookup] at ran
  | ok present =>
    cases present with
    | none => simp [runPoolReadWithDecodedEntry, lookup] at ran
    | some entry =>
      let read := LazyEntry.read costs decodePoolPersistentRow
        (verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key))
        ⟨some entry.1, cache key⟩ lookupMeter
      simp only [runPoolReadWithDecodedEntry, lookup] at ran
      change ((read.result.map ContractDataXdr.PersistentEntry.value).mapError nativePresenceTrap,
        updatePoolCache cache key read.state.cached, read.meter) = _ at ran
      cases decoded : read.result with
      | error error =>
        simp [decoded, Except.mapError, Except.map] at ran
      | ok row =>
        simp only [decoded, Except.map, Except.mapError, Prod.mk.injEq, Except.ok.injEq] at ran
        obtain ⟨source, remembered⟩ := lazy_contract_read_success decoded
        exact ⟨entry, row, lookupMeter, rfl, ran.1.symm, source, by rw [← ran.2.1, remembered]⟩

/-- Every successful metered SDK read returns the row selected by the
enforcing map. A cold read obtains it from XDR, and a warm read reuses it. -/
theorem pool_decoded_read_from_ordered_row
    {meter : Budget.Meter}
    (ran : runPoolReadWithDecodedEntry costs effects view depth remaining contract key cache meter =
      (.ok value, next, charged))
    (target : Nat) (fits : target < view.ledger.size)
    (ordered :
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
      ∀ index (inBounds : index < view.ledger.size) initial order,
        ((effects.withContractComparison costs depth remaining).compare nativeKey view.ledger[index].1 initial).1 =
          .ok order → order = compare index target) :
    ∃ (entry : Entry) (row : ContractDataXdr.PersistentEntry),
      view.ledger[target].2 = some entry ∧ value = row.value ∧
      (cache key = some row ∨ cache key = none ∧ decodePoolPersistentRow entry.1 = .ok row) ∧
      next = updatePoolCache cache key (some row) := by
  obtain ⟨entry, row, _, lookup, decoded, source, cached⟩ := pool_decoded_read_reaches_lookup ran
  exact ⟨entry, row, pool_read_prelude_returns_ordered_row lookup target fits ordered,
    decoded, source.imp id (fun cold => ⟨cold.1, cold.2.1⟩), cached⟩

def nativePoolWriteCheckpoint (ctx : GuestLedger.Context) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (depth : Nat) (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
    (key value : RuntimeVal) : SupplyHostOp :=
  .meteredStorage fun store meter =>
    let write := runPoolWriteWithLookups ctx.storage costs effects layout depth remaining contract store key value meter
    match write.result with
    | .error error => (.error (nativePresenceTrap error), write.meter)
    | .ok () =>
      let updated := Storage.updateSlot store (ctx.storage.slot .persistent key)
        (some ⟨value, poolWriteTtl ctx.storage store key⟩)
      (.ok updated, write.meter)

theorem native_pool_write_refines_typed_effect
    {ctx address costs effects layout depth remaining contract key value before after meter charged}
    (writable : Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readWrite = .ok ())
    (ran : supplyHostStep ctx address costs before meter
      (nativePoolWriteCheckpoint ctx costs effects layout depth remaining contract key value) =
      (.ok after, charged))
    (typedMeter : Budget.Meter) :
    supplyHostStep ctx address costs before typedMeter (.write key value) = (.ok after, typedMeter) := by
  let write := runPoolWriteWithLookups ctx.storage costs effects layout depth remaining contract
    before.accounting.store key value meter
  cases result : write.result with
  | error error =>
    dsimp only [write] at result
    simp [supplyHostStep, nativePoolWriteCheckpoint, result, Except.map] at ran
  | ok success =>
    cases success
    dsimp only [write] at result
    simp only [supplyHostStep, nativePoolWriteCheckpoint, result, Except.map,
      Prod.mk.injEq, Except.ok.injEq] at ran
    rw [supplyHostStep, Storage.put_contract_data_spec, writable]
    simp [Except.map, Except.mapError, poolWriteTtl, Storage.Context.ttlForNewEntry, ← ran.1]

private def nativePersistentTtlOp (ctx : GuestLedger.Context) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (storageAdmission : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) : SupplyHostOp → SupplyHostOp :=
  let clock : StorageMutation.TtlClock := ⟨⟨ctx.time.sequence.toBitVec⟩, maxEntryTtl⟩
  let layout := PersistentTtlLayout.fromAdmitted storageAdmission contract
  fun
    | .renewPersistent key => nativePersistentTtlCheckpoint ctx costs effects layout clock depth remaining
        contract key
    | other => other

/-- Use the native persistent renewal for each renewal checkpoint emitted
by the source-derived Supply effects trace. -/
def nativePersistentTtlTrace (ctx : GuestLedger.Context) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (storageAdmission : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (ops : List SupplyHostOp) : List SupplyHostOp :=
  ops.map (nativePersistentTtlOp ctx costs effects storageAdmission maxEntryTtl depth remaining contract)

private def nativePoolStorageOp (ctx : GuestLedger.Context) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (admitted : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) : SupplyHostOp → SupplyHostOp
  | .write key value =>
    nativePoolWriteCheckpoint ctx costs effects (PersistentTtlLayout.fromAdmitted admitted contract)
      depth remaining contract key value
  | other => nativePersistentTtlOp ctx costs effects admitted maxEntryTtl depth remaining contract other

/-- Replace renewal and enforcing state-write tails in source order. -/
def nativePoolStorageTrace (ctx : GuestLedger.Context) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (admitted : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (ops : List SupplyHostOp) : List SupplyHostOp :=
  ops.map (nativePoolStorageOp ctx costs effects admitted maxEntryTtl depth remaining contract)

/-- Conversion charges around the decoded rows are projected at the SDK
boundary. The typed Params and State checks run in the trace below. -/
structure PoolStorageConversions where
  read : RuntimeVal → RuntimeVal → Budget.Meter → Except SorobanLean.Wasm.Trap Unit × Budget.Meter
  write : Option ContractDataXdr.PersistentEntry → RuntimeVal → Budget.Meter →
    Except HostError Unit × Budget.Meter

structure CachedPoolEffects where
  effects : MeteredEffects
  cache : PoolDecodedCache

inductive CachedPoolOp where
  | read (key : RuntimeVal) (valid : RuntimeVal → Bool)
  | effect (op : SupplyHostOp)

/-- In the source loop both SDK reads and their type checks precede either
TTL operation. Subsequent legs see the cache of every reached prior leg. -/
def cachedPoolSupplyTrace (address : Nat → RuntimeVal) (addressId : RuntimeVal → Option Nat)
    (steps : List (PoolSupplyHost.Key × pool_aeneas.market_cache.Cache))
    (snapshots : List PoolSupplyHost.Snapshot) : List CachedPoolOp :=
  (steps.flatMap fun (key, step) =>
    [.read (PoolSupplyHost.paramsKey address key) (fun value => (PoolSupplyHost.decodeParams addressId value).isSome),
     .read (PoolSupplyHost.marketKey address key) (fun value => (PoolSupplyHost.decodeState value).isSome)] ++
      (PoolSupplyHost.supplyLegEffects address key step).map CachedPoolOp.effect) ++
    [.effect (.publish snapshots)]

def cachedPoolStep (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (costs : Budget.Schedule) (effects : StorageAdmission.Effects) (admitted : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (convert : PoolStorageConversions)
    (before : CachedPoolEffects) (meter : Budget.Meter) :
    CachedPoolOp → Except SorobanLean.Wasm.Trap CachedPoolEffects × Budget.Meter
  | .read key valid =>
    let view := projectAdmittedPoolRead admitted ctx.storage contract before.effects.accounting.store
    let (observed, cache, charged) := runPoolReadWithDecodedEntry costs effects view depth remaining contract
      key before.cache meter
    match observed with
    | .error error => (.error error, charged)
    | .ok value =>
      let (converted, finalMeter) := convert.read key value charged
      (converted.bind fun _ => if valid value then .ok {before with cache} else .error .typeMismatch,
        finalMeter)
  | .effect (.write key value) =>
    let layout := PersistentTtlLayout.fromAdmitted admitted contract
    let store := before.effects.accounting.store
    let (written, cached) := runPoolWriteWithDecodedEntry ctx.storage costs effects layout depth remaining
      contract store key value convert.write (before.cache key) meter
    (written.result.mapError nativePresenceTrap |>.map fun _ =>
      let next := Storage.updateSlot store (ctx.storage.slot .persistent key)
        (some ⟨value, poolWriteTtl ctx.storage store key⟩)
      ⟨{before.effects with accounting := {before.effects.accounting with store := next}},
        updatePoolCache before.cache key cached⟩, written.meter)
  | .effect op =>
    let (result, charged) := supplyHostStep ctx address costs before.effects meter
      (nativePoolStorageOp ctx costs effects admitted maxEntryTtl depth remaining contract op)
    (result.map fun next => {before with effects := next}, charged)

def runCachedPoolTrace (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (costs : Budget.Schedule) (effects : StorageAdmission.Effects) (admitted : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (convert : PoolStorageConversions)
    (before : CachedPoolEffects) (meter : Budget.Meter) :
    List CachedPoolOp → Except SorobanLean.Wasm.Trap CachedPoolEffects × Budget.Meter
  | [] => (.ok before, meter)
  | op :: more =>
    match cachedPoolStep ctx address costs effects admitted maxEntryTtl depth remaining contract
        convert before meter op with
    | (.error failure, charged) => (.error failure, charged)
    | (.ok next, charged) =>
      runCachedPoolTrace ctx address costs effects admitted maxEntryTtl depth remaining contract
        convert next charged more

/-- Only the accepted state commits. The failing meter survives rollback. -/
def runCachedPoolTransaction (ctx : GuestLedger.Context) (address : Nat → RuntimeVal)
    (costs : Budget.Schedule) (effects : StorageAdmission.Effects) (admitted : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (convert : PoolStorageConversions)
    (before : CachedPoolEffects) (meter : Budget.Meter) (ops : List CachedPoolOp) :
    Except SorobanLean.Wasm.Trap Unit × MeteredEffects × Budget.Meter :=
  match runCachedPoolTrace ctx address costs effects admitted maxEntryTtl depth remaining contract
      convert before meter ops with
  | (.error failure, charged) => (.error failure, before.effects, charged)
  | (.ok next, charged) => (.ok (), next.effects, charged)

theorem native_pool_write_failure_rolls_back_signed_supply
    {ctx address authenticate costs before pending admitted middle start authMeter current error}
    (authorization earlier later : List SupplyHostOp) (refunds : List UInt64)
    (effects : StorageAdmission.Effects) (storageAdmission : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key value : RuntimeVal)
    (prefixDone : runSupplyHostTrace ctx address costs before.effects start authorization =
      (.ok pending, authMeter))
    (authorized : PoolSupplyHost.authorizeSignedOwner ctx authenticate (before.withEffects pending) = .ok admitted)
    (accepted : runSupplyHostTrace ctx address costs admitted.effects authMeter
      (nativePoolStorageTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract earlier) =
      (.ok middle, current)) :
    let layout := PersistentTtlLayout.fromAdmitted storageAdmission contract
    let write := runPoolWriteWithLookups ctx.storage costs effects layout depth remaining contract
      middle.accounting.store key value current
    write.result = .error error →
    PoolSupplyHost.runSignedMeteredSupply ctx address authenticate costs before start authorization
      (nativePoolStorageTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract
        (earlier ++ .write key value :: later)) refunds =
      (.error (nativePresenceTrap error), before, refunds.foldl PoolSupplyHost.refundMeter write.meter) := by
  intro layout write denied
  have stop : supplyHostStep ctx address costs middle current
      (nativePoolWriteCheckpoint ctx costs effects layout depth remaining contract key value) =
        (.error (nativePresenceTrap error), write.meter) := by
    dsimp only [write] at denied
    simp [supplyHostStep, nativePoolWriteCheckpoint, denied, Except.map, write]
  simpa only [nativePoolStorageTrace, List.map_append, List.map_cons, nativePoolStorageOp] using
    PoolSupplyHost.signed_supply_checkpoint_failure_rolls_back authorization
      (nativePoolStorageTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract earlier)
      (nativePoolStorageTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract later)
      (nativePoolWriteCheckpoint ctx costs effects layout depth remaining contract key value) refunds
      prefixDone authorized accepted stop

/-- Instantiate the native renewal correspondence from an admitted key.
Key identity, uniqueness, and comparison order come from admission and
therefore hold for the ledger view after any prior Supply write. -/
theorem native_renewal_refines_admitted_slot
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (admitted : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key : RuntimeVal) (before after : MeteredEffects)
    (current charged : Budget.Meter)
    (maximum : ctx.time.sequence.toNat + (maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readOnly = .ok ())
    (index : Nat) (inBounds : index < admitted.ledger.size)
    (row : admitted.ledger[index] =
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent, entry))
    (decoded : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (framed : admittedPoolEnvelope contract key entry = some envelope)
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (ordered :
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
      let compareKey := (effects.withContractComparison costs depth remaining).compare nativeKey
      ∀ i (hi : i < admitted.ledger.size) initial order, (compareKey admitted.ledger[i].1 initial).1 = .ok order →
        order = compare i index)
    (succeeded :
      let clock : StorageMutation.TtlClock := ⟨⟨ctx.time.sequence.toBitVec⟩, maxEntryTtl⟩
      supplyHostStep ctx address costs before current
        (nativePersistentTtlCheckpoint ctx costs effects (PersistentTtlLayout.fromAdmitted admitted contract)
          clock depth remaining contract key) = (.ok after, charged)) :
    supplyHostStep ctx address costs before current (.renewPersistent key) = (.ok after, current) := by
  have declared := from_admitted_pool_slot admitted contract key index inBounds row decoded framed
  have unique := projection_from_admitted_key_unique admitted ctx.storage contract before.accounting.store
    (ScValEncode.encode key) index inBounds distinct (congrArg Prod.fst row)
  apply native_renewal_refines_projected_slot ctx address costs effects
    (PersistentTtlLayout.fromAdmitted admitted contract)
    ⟨⟨ctx.time.sequence.toBitVec⟩, maxEntryTtl⟩ depth remaining contract key before after current charged
    rfl maximum readable index _ declared unique _ succeeded
  intro rows nativeKey compareKey i hi initial order found
  have admittedFits : i < admitted.ledger.size := by
    simpa [rows, PersistentTtlLayout.project, PersistentTtlLayout.fromAdmitted] using hi
  have same := projection_from_admitted_key_at admitted ctx.storage contract before.accounting.store i admittedFits
  apply ordered i admittedFits initial order
  change (compareKey admitted.ledger[i].1 initial).1 = .ok order
  rwa [← same]

/-- Admission evidence for a renewal key is independent of the store
reached during the scan. Native allocation, reads and writes still run
against the reached meter and ledger. -/
def SupplyRenewalAdmitted (ctx : GuestLedger.StorageContext) (admitted : StorageAdmission.Admitted)
    (compareKey : StorageAdmission.KeyOrder) (contract : MapLookup.ContractId) (key : RuntimeVal) : Prop :=
  let raw := ScValEncode.encode key
  let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) raw .Persistent
  Storage.enforce ctx (ctx.slot .persistent key) .readOnly = .ok () ∧
  ScValDecode.decode raw = .ok key ∧
  ∃ (index : Nat) (_ : index < admitted.ledger.size) (entry : Option Entry)
      (envelope : ContractDataXdr.Envelope),
    admitted.ledger[index] = (nativeKey, entry) ∧
    admittedPoolEnvelope contract key entry = some envelope ∧
    ∀ i (inBounds : i < admitted.ledger.size) initial order,
      (compareKey nativeKey admitted.ledger[i].1 initial).1 = .ok order → order = compare i index

private theorem admitted_existing_pool_write_ne_absent
    {start : Budget.Meter}
    (covered : SupplyRenewalAdmitted ctx admitted
      (effects.withContractComparison costs depth remaining).compare contract key)
    (present : Storage.valueAt store (ctx.slot .persistent key) = some storedValue) :
    let layout := PersistentTtlLayout.fromAdmitted admitted contract
    runPoolWritePrelude costs effects (layout.project ctx contract store) depth remaining
      contract (ScValEncode.encode key) start ≠ (.ok none, charged) := by
  obtain ⟨_, decoded, index, fits, original, envelope, row, framed, order⟩ := covered
  let layout := PersistentTtlLayout.fromAdmitted admitted contract
  let view := layout.project ctx contract store
  have viewFits : index < view.ledger.size := by
    simpa [view, layout, PersistentTtlLayout.project, PersistentTtlLayout.fromAdmitted] using fits
  have layoutFits : index < layout.ledger.size := by
    simpa [layout, PersistentTtlLayout.fromAdmitted] using fits
  have projected := persistent_projection_reads_reached_store layout ctx contract store index layoutFits
    (from_admitted_pool_slot admitted contract key index fits row decoded framed)
  cases stored : store (ctx.slot .persistent key) with
  | none => simp [Storage.valueAt, stored] at present
  | some entry =>
    have visible : view.ledger[index].2 = some (envelope.withValue entry.value,
        entry.liveUntilLedger.map fun deadline => ⟨deadline.toBitVec⟩) := by
      simpa only [view, stored, Option.map_some] using congrArg Prod.snd projected
    apply pool_write_prelude_existing_ne_absent index viewFits visible
    intro i inBounds initial result compared
    have admittedFits : i < admitted.ledger.size := by
      simpa [view, layout, PersistentTtlLayout.project, PersistentTtlLayout.fromAdmitted] using inBounds
    change (MapLookup.compareContractData costs (ScValCompare.compareProjected costs depth remaining)
      contract (ScValEncode.encode key) .Persistent
      ((PersistentTtlLayout.fromAdmitted admitted contract).project ctx contract store).ledger[i].1 initial).1 =
      .ok result at compared
    rw [projection_from_admitted_key_at admitted ctx contract store i admittedFits] at compared
    exact order i admittedFits initial result compared

/-- Writing an admitted cached row starts with the native lookups. A lookup
failure keeps the reached meter and rows. A successful lookup passes the
cached row and the lookup meter directly to the replacement, with no lazy
decode, decoded-entry allocation, or decoded-key check. -/
theorem warm_admitted_pool_write_execution
    {start : Budget.Meter} {cached : ContractDataXdr.PersistentEntry}
    (covered : SupplyRenewalAdmitted ctx admitted
      (effects.withContractComparison costs depth remaining).compare contract key)
    (cachedValue : Storage.valueAt store (ctx.slot .persistent key) = some cached.value) :
    let layout := PersistentTtlLayout.fromAdmitted admitted contract
    let view := layout.project ctx contract store
    let lookup := runPoolWritePrelude costs effects view depth remaining contract (ScValEncode.encode key) start
    let write := runPoolWriteWithDecodedEntry ctx costs effects layout depth remaining
      contract store key value convert (some cached) start
    (∃ error reached, lookup = (.error error, reached) ∧
      write = (⟨.error error, view.ledger, reached⟩, some cached)) ∨
    ∃ row reached, lookup = (.ok (some row), reached) ∧
      write = (match chargePoolReplacement costs depth convert (some cached) value reached with
        | (.error error, charged) => (⟨.error error, view.ledger, charged⟩, some cached)
        | (.ok (), charged) =>
          let mutation := runPoolPersistentWrite ctx costs effects layout depth remaining contract store key value charged
          (mutation, if mutation.result.isOk then some (poolReplacementEntry contract key value (some cached))
            else some cached)) := by
  dsimp only
  rcases lookup : runPoolWritePrelude costs effects
      ((PersistentTtlLayout.fromAdmitted admitted contract).project ctx contract store)
      depth remaining contract (ScValEncode.encode key) start with ⟨result, reached⟩
  cases result with
  | error error =>
    exact .inl ⟨error, reached, rfl, by
      simp [runPoolWriteWithDecodedEntry, runPoolWriteWithEntryPreparation, preparePoolWriteEntry, lookup]⟩
  | ok row =>
    cases row with
    | none => exact (admitted_existing_pool_write_ne_absent covered cachedValue lookup).elim
    | some row =>
      refine .inr ⟨row, reached, rfl, ?_⟩
      have warm := prepared_pool_write_cached_entry_skips_decode_and_key_check
        (decodeXdr := decodePoolPersistentRow)
        (verifyKey := verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key))
        (value := cached) lookup
      simp only [runPoolWriteWithDecodedEntry, runPoolWriteWithEntryPreparation, warm]
      rcases chargePoolReplacement costs depth convert (some cached) value reached with ⟨result, after⟩
      cases result with
      | error error => simp [Except.map]
      | ok accepted => cases accepted; simp [Except.map]

/-- Cached rows agree with the value at their persistent storage key. -/
def PoolCacheValuesAgree (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store)
    (cache : PoolDecodedCache) : Prop :=
  ∀ key row, cache key = some row → Storage.valueAt store (ctx.slot .persistent key) = some row.value

theorem empty_pool_cache_agrees (ctx : GuestLedger.StorageContext) (store : GuestLedger.Store) :
    PoolCacheValuesAgree ctx store (fun _ => none) := by
  intro key row absent
  cases absent

/-- The typed value is the projection of the admitted lazy XDR entry.
This only concerns the original bytes, before any write to this market. -/
def AdmittedPoolValue (admitted : StorageAdmission.Admitted) (contract : MapLookup.ContractId)
    (key value : RuntimeVal) : Prop :=
  ∀ (index : Nat) (fits : index < admitted.ledger.size) (input : Option Entry),
    admitted.ledger[index] = (NativeStorageHas.Bridge.contractDataKey (.Contract contract)
      (ScValEncode.encode key) .Persistent, input) →
    ∃ bytes ttl row, input = some (bytes, ttl) ∧ decodePoolPersistentRow bytes = .ok row ∧ row.value = value

/-- Decode the admitted persistent row for the typed invocation ledger. -/
def admittedPoolStorageEntry (admitted : StorageAdmission.Admitted) (contract : MapLookup.ContractId)
    (key : RuntimeVal) : Option (Storage.Entry RuntimeVal) := do
  let (_, stored) ← admitted.ledger.find? (fun row => isPersistentKey contract (ScValEncode.encode key) row.1)
  let (bytes, ttl) ← stored
  let row ← (decodePoolPersistentRow bytes).toOption
  return ⟨row.value, ttl.map (fun deadline => UInt32.ofNat deadline.val)⟩

/-- Project the cold Pool instance map from the admitted contract-instance
ledger row. A missing ledger entry and a missing storage map are distinct. -/
def admittedPoolInstanceRows (admitted : StorageAdmission.Admitted) (contract : MapLookup.ContractId) :
    Except HostError (Option (List (RuntimeVal × RuntimeVal))) := do
  let marker := ScValCompare.encodeKeyScVal .instanceMarker
  let some (_, stored) := admitted.ledger.find? (fun row => isPersistentKey contract marker row.1)
    | throw internalError
  let some (bytes, _) := stored | throw ⟨3, 3⟩
  let instanceStorage ← (ContractDataXdr.decodeContractInstance bytes).mapError contractDataDecodeError
  if instanceStorage.contractId = contractIdBytes contract then return instanceStorage.rows
  else throw internalError

private abbrev ExecutableTtlStep := ExceptT SorobanLean.Wasm.Trap (StateM Budget.Meter)

private def cloneAllocation (bytes : UInt64) : List (Budget.CostType × Option UInt64) :=
  [(1, some bytes), (2, some bytes)]

private def ttlCharges (costs : Budget.Schedule) (charges : List (Budget.CostType × Option UInt64)) :
    ExecutableTtlStep Unit := ExceptT.mk (chargeHostOperations costs charges)

private def chargeInstanceScValClone (costs : Budget.Schedule) : Nat → RuntimeVal → ExecutableTtlStep Unit
  | 0, _ => throw (.hostError 2 5)
  | depth + 1, value => do
    match value with
    | .vector values =>
      ttlCharges costs (cloneAllocation (Budget.satMul 96 (UInt64.ofNat values.length)))
      for value in values do chargeInstanceScValClone costs depth value
    | .map entries =>
      ttlCharges costs (cloneAllocation (Budget.satMul 192 (UInt64.ofNat entries.length)))
      for (key, value) in entries do
        chargeInstanceScValClone costs depth key
        chargeInstanceScValClone costs depth value
    | .bytes bytes | .string bytes | .symbol bytes | .executableTag bytes =>
      ttlCharges costs (cloneAllocation (UInt64.ofNat bytes.size))
    | _ => pure ()

def chargeWasmInstanceClone (costs : Budget.Schedule) (depth : Nat)
    (rows : Option (List (RuntimeVal × RuntimeVal))) : ExecutableTtlStep Unit := do
  ttlCharges costs [(2, some 96)]
  if let some entries := rows then
    ttlCharges costs (cloneAllocation (Budget.satMul 192 (UInt64.ofNat entries.length)))
    for (key, value) in entries do
      chargeInstanceScValClone costs depth key
      chargeInstanceScValClone costs depth value

private def renewExecutableRow (costs : Budget.Schedule) (compareKey : StorageAdmission.KeyOrder)
    (footprint : StorageAdmission.Rows Bool) (rows : StorageMutation.LedgerRows)
    (clock : StorageMutation.TtlClock) (key : LedgerKey) : ExecutableTtlStep StorageMutation.LedgerRows :=
  ExceptT.mk fun start =>
    let updated := StorageMutation.extendTtl costs compareKey footprint rows key clock 518400#u32 3110400#u32 start
    (updated.result.mapError nativePresenceTrap |>.map (fun _ => updated.rows), updated.meter)

structure PoolExecutableRenewal where
  rows : StorageMutation.LedgerRows
  codeHash : ContractTtl.Hash
  instanceUntil : UInt32
  codeUntil : UInt32

/-- Legacy Protocol 28 combined renewal for a directly deployed Wasm Pool.
The code key comes from the instance row read after the first extension.
The instance is already decoded by frame entry on the native path. -/
def renewPoolExecutableRows (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
    (admitted : StorageAdmission.Admitted) (clock : StorageMutation.TtlClock) (depth : Nat)
    (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId) :
    ExecutableTtlStep PoolExecutableRenewal := do
  let compareKey := (effects.withContractComparison costs depth remaining).compare
  let marker := ScValCompare.encodeKeyScVal .instanceMarker
  let instanceKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) marker .Persistent
  ttlCharges costs [(4, none), (2, some 32), (2, some 32), (1, some 152), (2, some 16)]
  let renewed ← renewExecutableRow costs compareKey admitted.footprint admitted.ledger clock instanceKey
  let (bytes, instanceTtl) ← ExceptT.mk fun meter =>
    let (result, reached) := StorageMutation.readTtlSlot costs compareKey admitted.footprint renewed instanceKey meter
    (result.mapError nativePresenceTrap, reached)
  let decoded ← match ContractDataXdr.decodeContractInstance bytes with
    | .error error => throw (nativePresenceTrap (contractDataDecodeError error))
    | .ok value => pure value
  if decoded.contractId ≠ contractIdBytes contract then throw (.hostError 3 7)
  let some instanceUntil := instanceTtl | throw (.hostError 3 7)
  let some wasmHash := decoded.wasmHash | throw (.hostError 3 7)
  let rawHash := wasmHash.data.toList.map (fun byte => (⟨byte.toBitVec⟩ : U8))
  if size : rawHash.length = 32 then
    let hash : MapLookup.ContractId := Aeneas.Std.Array.from rawHash (by simpa using size)
    let codeKey := LedgerKey.ContractCode ⟨hash⟩
    chargeWasmInstanceClone costs depth decoded.rows
    ttlCharges costs [(2, some 32), (1, some 152)]
    let rows ← renewExecutableRow costs compareKey admitted.footprint renewed clock codeKey
    -- Read back the successful receipt as a typed projection, without a new Host read.
    let some (_, some (_, some codeUntil)) := rows.find? (fun row =>
      MapLookup.compareLedgerKeyFields row.1 codeKey == .eq) | throw (.hostError 3 7)
    return ⟨rows, BitVec.ofNat 256 (Int256Codec.bigEndianNat wasmHash),
      UInt32.ofNat instanceUntil.val, UInt32.ofNat codeUntil.val⟩
  else throw (.hostError 3 7)

/-- Publish the two native deadlines in the typed executable storage view.
The legacy direct-Wasm renewal leaves the Pool's ordinary storage intact. -/
def publishPoolExecutableRenewal (ctx : GuestLedger.Context) (before : GuestLedger.State)
    (renewal : PoolExecutableRenewal) : GuestLedger.State :=
  let instanceSlot := ContractTtl.slot (.instance ctx.contractId)
  let codeSlot := ContractTtl.slot (.code renewal.codeHash)
  let codeValue := ((before.contractTtl codeSlot).map Storage.Entry.value).getD .wasmCode
  let ledger := Storage.updateSlot before.contractTtl instanceSlot
    (some ⟨.instance (.wasm renewal.codeHash), some renewal.instanceUntil⟩)
  {before with contractTtl := Storage.updateSlot ledger codeSlot (some ⟨codeValue, some renewal.codeUntil⟩)}

theorem published_pool_executable_deadlines
    (ctx : GuestLedger.Context) (before : GuestLedger.State) (renewal : PoolExecutableRenewal) :
    (publishPoolExecutableRenewal ctx before renewal).store = before.store ∧
    ((publishPoolExecutableRenewal ctx before renewal).contractTtl
      (ContractTtl.slot (.instance ctx.contractId))).bind Storage.Entry.liveUntilLedger = some renewal.instanceUntil ∧
    ((publishPoolExecutableRenewal ctx before renewal).contractTtl
      (ContractTtl.slot (.code renewal.codeHash))).bind Storage.Entry.liveUntilLedger = some renewal.codeUntil := by
  simp [publishPoolExecutableRenewal, Storage.updateSlot, ContractTtl.slot, Option.bind]

/-- The native enforcing footprint is authoritative for persistent Pool
access. The Boolean records whether the declared key is writable. -/
def admittedPoolAccess (admitted : StorageAdmission.Admitted) (contract : MapLookup.ContractId)
    (key : RuntimeVal) : Option Storage.Access :=
  (admitted.footprint.find? (fun row => isPersistentKey contract (ScValEncode.encode key) row.1)).map
    (fun row => if row.2 then .readWrite else .readOnly)

/-- Project only the Pool's persistent footprint. Other contracts and
durabilities continue to use their existing contexts. -/
def withAdmittedPoolFootprint (ctx : GuestLedger.StorageContext)
    (admitted : StorageAdmission.Admitted) (contract : MapLookup.ContractId) : GuestLedger.StorageContext :=
  { ctx with footprint := fun slot =>
      if slot.contract = ctx.currentContract ∧ slot.durability = .persistent then
        admittedPoolAccess admitted contract slot.key
      else ctx.footprint slot }

theorem admitted_pool_access_grants_read {ctx admitted contract key access}
    (declared : admittedPoolAccess admitted contract key = some access) :
    Storage.enforce (withAdmittedPoolFootprint ctx admitted contract)
      (ctx.slot .persistent key) .readOnly = .ok () := by
  cases access <;> simp [Storage.enforce, Storage.Context.slot, withAdmittedPoolFootprint,
    declared, Storage.Access.permits]

/-- Both native maps share the declared keys and the ledger rows are
strictly ordered. Comparisons may still fail at any budget. -/
structure NativeAdmissionLayout (admitted : StorageAdmission.Admitted)
    (compareKey : StorageAdmission.KeyOrder) : Prop where
  covers : ∀ row ∈ admitted.footprint, ∃ entry, (row.1, entry) ∈ admitted.ledger
  distinct : (admitted.ledger.map Prod.fst).toList.Nodup
  ordered : ∀ i j (probe : i < admitted.ledger.size) (target : j < admitted.ledger.size) budget order,
    (compareKey admitted.ledger[j].1 admitted.ledger[i].1 budget).1 = .ok order → order = compare i j

/-- Successful comparisons agree with one strict order on ledger keys declared by the transaction.
The comparator can return an error at any meter. -/
def AdmissionComparisonSound (compareKey : StorageAdmission.KeyOrder) (declared : List LedgerKey) : Prop :=
  ∃ precedes : LedgerKey → LedgerKey → Prop,
    (∀ key, ¬ precedes key key) ∧
    (∀ {a b c}, precedes a b → precedes b c → precedes a c) ∧
    ∀ target ∈ declared, ∀ probe ∈ declared, ∀ meter order, (compareKey target probe meter).1 = .ok order →
      match order with
      | .lt => precedes probe target
      | .eq => probe = target
      | .gt => precedes target probe

/-- A successful native build supplies the SDK layout when accepted
comparator results agree with a strict key order. All order witnesses
come from the metered rebuild. -/
theorem native_admission_layout_of_build
    {costs : Budget.Schedule} {start reached : Budget.Meter} {effects : StorageAdmission.Effects}
    {admitted : StorageAdmission.Admitted}
    (laws : AdmissionComparisonSound effects.compare (readOnly ++ readWrite))
    (built : (StorageAdmission.build costs effects ledgerNum readOnly readWrite inputs).run start =
      (.ok admitted, reached)) :
    NativeAdmissionLayout admitted effects.compare ∧
      ∀ key,
        (key ∈ admitted.footprint.map Prod.fst ↔ key ∈ readOnly ++ readWrite) ∧
        (key ∈ admitted.ledger.map Prod.fst ↔ key ∈ readOnly ++ readWrite) := by
  obtain ⟨precedes, irreflexive, transitive, sound⟩ := laws
  obtain ⟨keys, _, chain⟩ :=
    StorageAdmission.build_success_layout
      (fun target declared probe present meter equal => sound target declared probe present meter .eq equal) built
  let listed := (admitted.ledger.map Prod.fst).toList
  have declared : ∀ index (fits : index < listed.length), listed[index] ∈ readOnly ++ readWrite := by
    intro index fits
    have inside : index < (admitted.ledger.map Prod.fst).size := by simpa [listed] using fits
    exact (keys _).2.mp (Array.mem_iff_getElem.mpr ⟨index, inside, by simp [listed]⟩)
  let : Trans precedes precedes precedes := ⟨transitive⟩
  have isChain : listed.IsChain precedes := by
    apply List.isChain_iff_getElem.mpr
    intro index fits
    obtain ⟨before, _, compared⟩ := List.isChain_iff_getElem.mp chain index fits
    exact sound _ (declared (index + 1) fits) _ (declared index (by omega)) before .lt
      (congrArg Prod.fst compared)
  have pairwise : (admitted.ledger.map Prod.fst).toList.Pairwise precedes := isChain.pairwise
  have distinct : (admitted.ledger.map Prod.fst).toList.Nodup :=
    List.nodup_iff_pairwise_ne.mpr (pairwise.imp fun {a b} (before : precedes a b) (equal : a = b) =>
      irreflexive a (equal ▸ before))
  refine ⟨⟨?_, distinct, ?_⟩, keys⟩
  · intro row member
    have foot : row.1 ∈ admitted.footprint.map Prod.fst := Array.mem_map.mpr ⟨row, member, rfl⟩
    have data := (keys row.1).2.mpr ((keys row.1).1.mp foot)
    obtain ⟨entry, present, key⟩ := Array.mem_map.mp data
    have sameRow : entry = (row.1, entry.2) := Prod.ext key rfl
    exact ⟨entry.2, sameRow ▸ present⟩
  · intro i j iFits jFits meter order accepted
    have increasing : ∀ a b (aFits : a < admitted.ledger.size) (bFits : b < admitted.ledger.size),
        a < b → precedes admitted.ledger[a].1 admitted.ledger[b].1 := by
      intro a b aFits bFits increasing
      have al : a < (admitted.ledger.map Prod.fst).toList.length := by simpa using aFits
      have bl : b < (admitted.ledger.map Prod.fst).toList.length := by simpa using bFits
      simpa using List.pairwise_iff_getElem.mp pairwise a b al bl increasing
    have iDeclared : admitted.ledger[i].1 ∈ readOnly ++ readWrite :=
      by simpa [listed] using declared i (by simpa [listed] using iFits)
    have jDeclared : admitted.ledger[j].1 ∈ readOnly ++ readWrite :=
      by simpa [listed] using declared j (by simpa [listed] using jFits)
    have obeys := sound _ jDeclared _ iDeclared meter order accepted
    have asymm : ∀ {a b}, precedes a b → ¬ precedes b a :=
      fun forward backward => irreflexive _ (transitive forward backward)
    cases order with
    | lt =>
      symm
      apply Nat.compare_eq_lt.mpr
      rcases Nat.lt_trichotomy i j with before | same | after
      · exact before
      · subst j
        exact (irreflexive _ obeys).elim
      · exact (asymm obeys (increasing j i jFits iFits after)).elim
    | eq =>
      symm
      apply Nat.compare_eq_eq.mpr
      have il : i < (admitted.ledger.map Prod.fst).toList.length := by simpa using iFits
      have jl : j < (admitted.ledger.map Prod.fst).toList.length := by simpa using jFits
      exact (distinct.getElem_inj (hi := il) (hj := jl)).mp (by simpa using obeys)
    | gt =>
      symm
      apply Nat.compare_eq_gt.mpr
      rcases Nat.lt_trichotomy j i with before | same | after
      · exact before
      · subst j
        exact (irreflexive _ obeys).elim
      · exact (asymm obeys (increasing i j iFits jFits after)).elim

/-- The modeled native comparisons for the enforcing ledger agree with
one strict order whenever the declared keys have canonical projections. -/
theorem native_admission_comparison
    {costs : Budget.Schedule} {depth : Nat} {remaining : MapLookup.ScValComparison}
    {effects : StorageAdmission.Effects} {declared : List LedgerKey}
    (canonical : ∀ key ∈ declared, ScValCompare.CanonicalLedgerKey key) :
    AdmissionComparisonSound (effects.withContractComparison costs depth remaining).compare declared := by
  let precedes : LedgerKey → LedgerKey → Prop := fun a b =>
    ScValCompare.compareLedgerOrder (ScValCompare.ledgerOrderKey a) (ScValCompare.ledgerOrderKey b) = .lt
  refine ⟨precedes, ?_, ?_, ?_⟩
  · intro key self
    have rejected := Std.ReflCmp.compare_self (cmp := ScValCompare.compareLedgerOrder)
      (a := ScValCompare.ledgerOrderKey key)
    exact Ordering.noConfusion (rejected.symm.trans self)
  · intro a b c ab bc
    exact Std.TransCmp.lt_trans (cmp := ScValCompare.compareLedgerOrder) ab bc
  · intro target targetDeclared probe probeDeclared meter order accepted
    have targetCanonical := canonical target targetDeclared
    have probeCanonical := canonical probe probeDeclared
    have result := ScValCompare.ledger_comparison_success targetCanonical probeCanonical accepted
    cases order with
    | lt => exact result.symm
    | eq =>
      have equal := Std.LawfulEqCmp.eq_of_compare (cmp := ScValCompare.compareLedgerOrder) result.symm
      exact ScValCompare.ledger_order_key_injective targetCanonical probeCanonical equal
    | gt => exact Std.OrientedCmp.gt_iff_lt.mp result.symm

/-- An accessed Pool row has a canonical query key and a persistent XDR
envelope. A key may still be admitted with an absent value. -/
def AdmittedPoolKeyEncoding (admitted : StorageAdmission.Admitted) (contract : MapLookup.ContractId)
    (key : RuntimeVal) : Prop :=
  ScValDecode.decode (ScValEncode.encode key) = .ok key ∧
  ∀ input, (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key)
      .Persistent, input) ∈ admitted.ledger →
    ∃ envelope, admittedPoolEnvelope contract key input = some envelope

theorem renewal_admitted_from_native_maps {ctx admitted compareKey contract key access}
    (layout : NativeAdmissionLayout admitted compareKey)
    (encoding : AdmittedPoolKeyEncoding admitted contract key)
    (declared : admittedPoolAccess admitted contract key = some access) :
    SupplyRenewalAdmitted (withAdmittedPoolFootprint ctx admitted contract) admitted compareKey contract key := by
  let selects := fun row : LedgerKey × Bool => isPersistentKey contract (ScValEncode.encode key) row.1
  cases found : admitted.footprint.find? selects with
  | none => simp [admittedPoolAccess, selects, found] at declared
  | some row =>
    have selected : selects row = true := Array.find?_some found
    have keyEq := (persistent_key_matches_iff contract (ScValEncode.encode key) row.1).mp
      selected
    obtain ⟨input, stored⟩ := layout.covers row (Array.mem_of_find?_eq_some found)
    rw [keyEq] at stored
    obtain ⟨index, inBounds, atIndex⟩ := Array.mem_iff_getElem.mp stored
    obtain ⟨envelope, framed⟩ := encoding.2 input stored
    refine ⟨admitted_pool_access_grants_read declared, encoding.1,
      index, inBounds, input, envelope, atIndex, framed, ?_⟩
    intro i hi budget order compared
    exact layout.ordered i index hi inBounds budget order (by
      simpa only [atIndex] using compared)

/-- A successful binary-search hit selects the queried key whenever
successful equality comparisons identify that key. This positive-result
fact needs no ordering premise and allows arbitrary comparison charges. -/
theorem native_search_hit_selects_key {compareKey : MapLookup.KeyComparison α} {keys : Array α} {key : α}
    {meter : Budget.Meter}
    (equality : ∀ candidate ∈ keys, ∀ meter, (compareKey candidate meter).1 = .ok .eq → candidate = key)
    (found : (MapLookup.search compareKey keys meter).result = .ok (.found index)) :
    ∃ present : index < keys.size, keys[index] = key := by
  obtain ⟨present, reached, compared⟩ := MapLookup.search_locates_key compareKey keys meter found
  exact ⟨present, equality _ (Array.mem_iff_getElem.mpr ⟨index, present, rfl⟩) reached compared⟩

theorem native_lookup_hit_returns_keyed_row
    {schedule : Budget.Schedule} {meter : Budget.Meter}
    (rows : Array (α × β)) (cmp : MapLookup.KeyComparison α) (key : α)
    (equality : ∀ candidate ∈ rows.map Prod.fst, ∀ meter, (cmp candidate meter).1 = .ok .eq → candidate = key)
    (read : (MapLookup.getByKey schedule entrySize rows cmp meter).1 = .ok (some value)) :
    ∃ (index : Nat) (fits : index < rows.size), rows[index] = (key, value) := by
  cases searchCharge : MapLookup.searchCharge schedule meter entrySize rows.size with
  | mk outcome charged =>
    cases outcome with
    | error failure => simp [MapLookup.getByKey, MapLookup.get, searchCharge] at read
    | ok paid =>
      cases paid
      let receipt := MapLookup.search cmp (rows.map Prod.fst) charged
      cases search : receipt.result with
      | error error =>
        change (MapLookup.search cmp (rows.map Prod.fst) charged).result = _ at search
        simp [MapLookup.getByKey, MapLookup.get, searchCharge, search, Except.map] at read
      | ok position =>
        change (MapLookup.search cmp (rows.map Prod.fst) charged).result = _ at search
        cases position with
        | missing index =>
          simp [MapLookup.getByKey, MapLookup.get, searchCharge, search, Except.map] at read
        | found index =>
          obtain ⟨present, keyAtIndex⟩ := native_search_hit_selects_key equality search
          have fits : index < rows.size := by simpa using present
          have first : rows[index].1 = key := by simpa using keyAtIndex
          cases hit : MapLookup.hitCharge schedule receipt.meter entrySize with
          | mk outcome afterRead =>
            change MapLookup.hitCharge schedule (MapLookup.search cmp (rows.map Prod.fst) charged).meter
              entrySize = _ at hit
            cases outcome with
            | error failure => simp [MapLookup.getByKey, MapLookup.get, searchCharge, search, hit, Except.map] at read
            | ok paid =>
              cases paid
              have second : rows[index].2 = value := by
                simpa [MapLookup.getByKey, MapLookup.get, searchCharge, search, hit, Except.map,
                  getElem?_pos rows index fits] using read
              exact ⟨index, fits, Prod.ext first second⟩

/-- A successful native TTL read already certifies that both the footprint
and ledger lookups hit the requested key. This uses the equality behavior
of the comparator, with no hypothesis about the positions of other keys. -/
theorem native_ttl_read_hit_returns_declared_row
    {schedule : Budget.Schedule} {meter : Budget.Meter}
    (equality : ∀ candidate, (candidate ∈ footprint.map Prod.fst ∨ candidate ∈ ledger.map Prod.fst) →
      ∀ meter, (compareKey key candidate meter).1 = .ok .eq → candidate = key)
    (read : (StorageMutation.readTtlSlot schedule compareKey footprint ledger key meter).1 = .ok entry) :
    (∃ (index : Nat) (fits : index < footprint.size) (writable : Bool), footprint[index] = (key, writable)) ∧
      (∃ (index : Nat) (fits : index < ledger.size), ledger[index] = (key, some entry)) := by
  unfold StorageMutation.readTtlSlot at read
  cases declared : MapLookup.getByKey schedule MapLookupMir.footprintSize footprint (compareKey key) meter with
  | mk result checked =>
    rw [declared] at read
    cases result with
    | error error => contradiction
    | ok access =>
      cases access with
      | none => contradiction
      | some writable =>
        dsimp only at read
        cases received : MapLookup.getByKey schedule MapLookupMir.storageSize ledger (compareKey key) checked with
        | mk result charged =>
          rw [received] at read
          cases result with
          | error error => contradiction
          | ok value =>
            cases value with
            | none => contradiction
            | some stored =>
              cases stored with
              | none => contradiction
              | some row =>
                change Except.ok row = Except.ok entry at read
                cases read
                obtain ⟨index, fits, target⟩ := native_lookup_hit_returns_keyed_row footprint (compareKey key)
                  key (fun candidate member => equality candidate (.inl member)) (congrArg Prod.fst declared)
                exact ⟨⟨index, fits, writable, target⟩,
                  native_lookup_hit_returns_keyed_row ledger (compareKey key) key
                    (fun candidate member => equality candidate (.inr member)) (congrArg Prod.fst received)⟩

/-- Comparisons of canonical contract-data keys use their decoded ScVals.
Canonicality is needed only for a probed contract-data key. -/
def CanonicalContractKey : LedgerKey → Prop
  | .ContractData row =>
    ∃ value, ScValDecode.decode row.key = .ok value ∧ ScValEncode.encode value = row.key
  | _ => True

/-- The native comparator's successful equality branch identifies the
same persistent ledger row. -/
theorem native_persistent_comparison_eq_identifies_key
    {schedule : Budget.Schedule} {depth remaining contract value candidate} {meter : Budget.Meter}
    (query : ScValDecode.decode (ScValEncode.encode value) = .ok value)
    (canonical : CanonicalContractKey candidate)
    (equal : (MapLookup.compareContractData schedule (ScValCompare.compareProjected schedule depth remaining)
      contract (ScValEncode.encode value) .Persistent candidate meter).1 = .ok .eq) :
    candidate = NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode value)
      .Persistent := by
  cases candidate <;> try (simp [MapLookup.compareContractData, MapLookup.compareContractDataWithAddress] at equal)
  obtain ⟨_, decoded, encoded⟩ := canonical
  exact ScValCompare.contract_data_equal_identifies_key decoded query encoded rfl equal

private theorem decoded_contract_key_comparison_identifies_fields
    {costs : Budget.Schedule} {depth : Nat} {remaining : MapLookup.ScValComparison}
    {durability : NativeStorageHas.Code.stellar_xdr.generated.contract_data_durability.ContractDataDurability}
    {meter : Budget.Meter} {readKey target : RuntimeVal} {owner contract : MapLookup.ContractId}
    (query : ScValDecode.decode (ScValEncode.encode target) = .ok target)
    (accepted : (MapLookup.compareContractData costs
      (compareDecodedContractKey costs depth remaining readKey) contract (ScValEncode.encode target)
      durability (NativeStorageHas.Bridge.contractDataKey (.Contract owner) (ScValEncode.encode readKey) durability) meter).1 =
      .ok .eq) :
    owner = contract ∧ readKey = target := by
  have observed := MapLookup.contract_data_comparison_success
    (probe := ⟨.Contract owner, ScValEncode.encode readKey, durability⟩)
    (scValOrder := ValueOrder.compareValues readKey target) (fun start order ran => by
      simp only [compareDecodedContractKey, ScValCompare.decodeKeyScVal, query,
        ScValCompare.compareKeyScVal] at ran
      exact ScValCompare.compare_value_success _ _ _ _ _ _ _ (Prod.ext ran rfl)) accepted
  have bytesOrder :
      compare (MapLookup.keyBytes owner) (MapLookup.keyBytes contract) =
        MapLookup.addressAgainstContract (.Contract owner) contract :=
    List.compareLex_map_map (fun byte : U8 => byte.val) (fun _ _ => rfl)
  rw [← bytesOrder] at observed
  have sameDurability : compare (MapLookup.durabilityRank durability)
      (MapLookup.durabilityRank durability) = .eq := by cases durability <;> rfl
  rw [sameDurability] at observed
  have componentEq : ∀ a b : Ordering, a.then (b.then .eq) = .eq → a = .eq ∧ b = .eq := by
    decide
  obtain ⟨ownerOrder, valueOrder⟩ := componentEq _ _ observed.symm
  exact ⟨MapLookup.key_bytes_injective (Std.LawfulEqCmp.eq_of_compare ownerOrder),
    (ValueOrder.compareValues_eq_iff _ _).mp valueOrder⟩

/-- The successful native comparison binds the decoded row's contract
and typed key to the requested slot. The query round trip selects the
modeled comparator without re-decoding the loaded key. -/
theorem verified_pool_row_identity
    {meter : Budget.Meter}
    (query : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (verified : verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key)
      row meter = (.ok true, charged)) :
    row.contractId = contractIdBytes contract ∧ row.key = key := by
  unfold verifyDecodedPoolKey verifyDecodedContractDataKey at verified
  rcases cloned : StorageClone.clonePersistentKey costs depth row meter with ⟨cloneResult, afterClone⟩
  rw [cloned] at verified
  cases cloneResult with
  | error error => simp at verified
  | ok accepted =>
    cases accepted
    cases decoded : decodedContractId row.contractId with
    | none => simp [decoded] at verified
    | some owner =>
      let actual := NativeStorageHas.Bridge.contractDataKey (.Contract owner) (ScValEncode.encode row.key) .Persistent
      simp only [decoded] at verified
      rcases compared : MapLookup.compareContractData costs (compareDecodedContractKey costs depth remaining row.key)
          contract (ScValEncode.encode key) .Persistent actual afterClone with ⟨result, reached⟩
      change ((MapLookup.compareContractData costs (compareDecodedContractKey costs depth remaining row.key)
          contract (ScValEncode.encode key) .Persistent actual afterClone).1.map (· == .eq), _) = _ at verified
      rw [compared] at verified
      have order : result = .ok .eq := by
        cases result with
        | error error => simp [Except.map] at verified
        | ok order => cases order <;> simp [Except.map] at verified ⊢
      obtain ⟨ownerEq, keyEq⟩ := decoded_contract_key_comparison_identifies_fields query
        ((congrArg Prod.fst compared).trans order)
      exact ⟨ownerEq ▸ decoded_contract_id_bytes decoded, keyEq⟩

/-- For canonical admitted probes, a successful persistent TTL read uses
the exact native key in both maps. The comparator certificate is derived
from the reached metered comparisons. -/
theorem native_persistent_ttl_read_returns_declared_row
    {schedule : Budget.Schedule} {meter : Budget.Meter}
    {effects : StorageAdmission.Effects} {depth : Nat} {remaining : MapLookup.ScValComparison}
    {contract : MapLookup.ContractId} {value : RuntimeVal} {entry : Entry}
    {footprint : StorageAdmission.Rows Bool} {ledger : StorageMutation.LedgerRows}
    (query : ScValDecode.decode (ScValEncode.encode value) = .ok value)
    (footprintCanonical : ∀ key ∈ footprint.map Prod.fst, CanonicalContractKey key)
    (ledgerCanonical : ∀ key ∈ ledger.map Prod.fst, CanonicalContractKey key)
    (read : (StorageMutation.readTtlSlot schedule (effects.withContractComparison schedule depth remaining).compare
      footprint ledger (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode value) .Persistent)
      meter).1 = .ok entry) :
    let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode value)
      .Persistent
    (∃ (index : Nat) (fits : index < footprint.size) (writable : Bool), footprint[index] = (nativeKey, writable)) ∧
      (∃ (index : Nat) (fits : index < ledger.size), ledger[index] = (nativeKey, some entry)) := by
  dsimp only
  apply native_ttl_read_hit_returns_declared_row _ read
  intro candidate member start equal
  have canonical := member.elim (footprintCanonical candidate) (ledgerCanonical candidate)
  exact native_persistent_comparison_eq_identifies_key query canonical equal

/-- The SDK's successful present-value prelude reaches the native TTL
read with the same query. Canonical probes suffice to identify its row. -/
theorem pool_read_prelude_hit_returns_declared_row
    {costs : Budget.Schedule} {meter : Budget.Meter} {effects : StorageAdmission.Effects}
    {view : PersistentTtlView} {depth : Nat} {remaining : MapLookup.ScValComparison}
    {contract : MapLookup.ContractId} {key : RuntimeVal} {entry : Entry} {charged : Budget.Meter}
    (query : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (footprintCanonical : ∀ probe ∈ view.footprint.map Prod.fst, CanonicalContractKey probe)
    (ledgerCanonical : ∀ probe ∈ view.ledger.map Prod.fst, CanonicalContractKey probe)
    (ran : runPoolReadPrelude costs effects view depth remaining contract (ScValEncode.encode key) meter =
      (.ok (some entry), charged)) :
    let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
    (∃ (index : Nat) (fits : index < view.footprint.size) (writable : Bool),
      view.footprint[index] = (nativeKey, writable)) ∧
    (∃ (index : Nat) (fits : index < view.ledger.size), view.ledger[index] = (nativeKey, some entry)) := by
  unfold runPoolReadPrelude at ran
  obtain ⟨_, read⟩ := durable_read_prelude_reaches_ttl_read ran
  exact native_persistent_ttl_read_returns_declared_row query footprintCanonical ledgerCanonical
    (congrArg Prod.fst read)

/-- The SDK's successful read associates its decoded value or warm cache
with the exact keyed entry selected by the native lookup. -/
theorem pool_decoded_read_returns_declared_row
    {costs : Budget.Schedule} {meter : Budget.Meter} {effects : StorageAdmission.Effects}
    {view : PersistentTtlView} {depth : Nat} {remaining : MapLookup.ScValComparison}
    {contract : MapLookup.ContractId} {key : RuntimeVal}
    (query : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (footprintCanonical : ∀ probe ∈ view.footprint.map Prod.fst, CanonicalContractKey probe)
    (ledgerCanonical : ∀ probe ∈ view.ledger.map Prod.fst, CanonicalContractKey probe)
    (ran : runPoolReadWithDecodedEntry costs effects view depth remaining contract key cache meter =
      (.ok value, next, charged)) :
    ∃ (index : Nat) (fits : index < view.ledger.size) (entry : Entry) (row : ContractDataXdr.PersistentEntry),
      view.ledger[index] = (NativeStorageHas.Bridge.contractDataKey (.Contract contract)
        (ScValEncode.encode key) .Persistent, some entry) ∧ value = row.value ∧
      (cache key = some row ∨ cache key = none ∧ decodePoolPersistentRow entry.1 = .ok row) ∧
      next = updatePoolCache cache key (some row) := by
  obtain ⟨entry, row, _, lookup, decoded, source, cached⟩ := pool_decoded_read_reaches_lookup ran
  obtain ⟨_, index, fits, exactRow⟩ := pool_read_prelude_hit_returns_declared_row
    query footprintCanonical ledgerCanonical lookup
  exact ⟨index, fits, entry, row, exactRow, decoded, source.imp id (fun cold => ⟨cold.1, cold.2.1⟩), cached⟩

/-- Successful metered reads identify the selected lazy entry in a mixed
footprint. A cold read verifies the decoded key, and a warm read obtains
the already cached row without repeating that charge. -/
theorem successful_pool_read_selects_declared_row
    {costs : Budget.Schedule} {meter : Budget.Meter} {effects : StorageAdmission.Effects}
    {view : PersistentTtlView} {depth : Nat} {remaining : MapLookup.ScValComparison}
    {contract : MapLookup.ContractId} {key : RuntimeVal}
    (query : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (footprintCanonical : ∀ probe ∈ view.footprint.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (ledgerCanonical : ∀ probe ∈ view.ledger.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (ran : runPoolReadWithDecodedEntry costs effects view depth remaining contract key cache meter =
      (.ok value, next, charged)) :
    let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
    nativeKey ∈ view.footprint.map Prod.fst ∧
    ∃ (index : Nat) (fits : index < view.ledger.size) (entry : Entry) (row : ContractDataXdr.PersistentEntry),
      view.ledger[index] = (nativeKey, some entry) ∧ value = row.value ∧
      (cache key = some row ∨ cache key = none ∧ decodePoolPersistentRow entry.1 = .ok row ∧
        ∃ start checked, verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key)
          row start = (.ok true, checked)) ∧
      next = updatePoolCache cache key (some row) := by
  obtain ⟨entry, row, _, lookup, valueRead, source, cached⟩ := pool_decoded_read_reaches_lookup ran
  obtain ⟨paid, read⟩ := durable_read_prelude_reaches_ttl_read lookup
  let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
  have target : ScValCompare.CanonicalLedgerKey nativeKey :=
    .data (.Contract contract) (.guest key) .Persistent (by simp [ScValCompare.decodeKeyScVal, ScValCompare.encodeKeyScVal, query])
  have identifies : ∀ probe, (probe ∈ view.footprint.map Prod.fst ∨ probe ∈ view.ledger.map Prod.fst) →
      ∀ start,
      (ScValCompare.compareLedger costs depth remaining nativeKey probe start).1 = .ok .eq →
      probe = nativeKey := by
    intro probe member start equal
    have canonical := member.elim (footprintCanonical probe) (ledgerCanonical probe)
    have order := ScValCompare.ledger_comparison_success target canonical equal
    exact ScValCompare.ledger_order_key_injective target canonical
      (Std.LawfulEqCmp.eq_of_compare (cmp := ScValCompare.compareLedgerOrder) order.symm)
  have reached : (StorageMutation.readTtlSlot costs (ScValCompare.compareLedger costs depth remaining)
      view.footprint view.ledger nativeKey paid).1 = .ok entry := by
    exact congrArg Prod.fst read
  obtain ⟨⟨index, fits, access, found⟩, ⟨selected, inside, exactRow⟩⟩ :=
    native_ttl_read_hit_returns_declared_row identifies reached
  exact ⟨Array.mem_map.mpr ⟨(nativeKey, access), Array.mem_iff_getElem.mpr ⟨index, fits, found⟩, rfl⟩,
    selected, inside, entry, row, exactRow, valueRead, source, cached⟩

/-- Warm reads can use the typed owner and key previously verified for
the cached row. The invariant is independent of the cached payload. -/
def PoolCacheKeysAgree (contract : MapLookup.ContractId) (cache : PoolDecodedCache) : Prop :=
  ∀ key row, cache key = some row → row.contractId = contractIdBytes contract ∧ row.key = key

theorem empty_pool_cache_keys_agree (contract : MapLookup.ContractId) :
    PoolCacheKeysAgree contract (fun _ => none) := by
  intro key row absent
  cases absent

/-- Every successful metered read retains the verified identity of
the row under its requested key, whether it decoded the selected entry
or used a previously verified cache entry. -/
theorem successful_pool_read_preserves_key_identity
    {costs : Budget.Schedule} {meter : Budget.Meter} {effects : StorageAdmission.Effects}
    {view : PersistentTtlView} {depth : Nat} {remaining : MapLookup.ScValComparison}
    {contract : MapLookup.ContractId} {key : RuntimeVal}
    (query : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (cacheKeys : PoolCacheKeysAgree contract cache)
    (ran : runPoolReadWithDecodedEntry costs effects view depth remaining contract key cache meter =
      (.ok value, next, charged)) :
    (∃ row, next key = some row ∧ row.value = value ∧
      row.contractId = contractIdBytes contract ∧ row.key = key) ∧
    PoolCacheKeysAgree contract next := by
  obtain ⟨_, row, _, _, sameValue, source, cached⟩ := pool_decoded_read_reaches_lookup ran
  have identity : row.contractId = contractIdBytes contract ∧ row.key = key := by
    rcases source with warm | ⟨_, decoded, start, checked, verified⟩
    · exact cacheKeys key row warm
    · exact verified_pool_row_identity query verified
  refine ⟨⟨row, by simp [cached, updatePoolCache], sameValue.symm, identity⟩, ?_⟩
  intro other found stored
  rw [cached] at stored
  by_cases same : other = key
  · subst other
    simp [updatePoolCache] at stored
    exact stored ▸ identity
  · exact cacheKeys other found (by simpa [updatePoolCache, same] using stored)

private theorem admitted_pool_find_unique
    {admitted : StorageAdmission.Admitted} {input : Option Entry}
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (fits : index < admitted.ledger.size)
    (target : admitted.ledger[index] = (NativeStorageHas.Bridge.contractDataKey (.Contract contract)
      (ScValEncode.encode key) .Persistent, input)) :
    let predicate := fun row : LedgerKey × Option Entry =>
      isPersistentKey contract (ScValEncode.encode key) row.1
    admitted.ledger.find? predicate = some (NativeStorageHas.Bridge.contractDataKey (.Contract contract)
      (ScValEncode.encode key) .Persistent, input) := by
  intro predicate
  cases found : admitted.ledger.find? predicate with
  | none =>
    have member := Array.mem_iff_getElem.mpr ⟨index, fits, target⟩
    exact ((Array.find?_eq_none.mp found) _ member
      (is_persistent_key_canonical contract (ScValEncode.encode key))).elim
  | some observed =>
    obtain ⟨i, hi, atIndex⟩ := Array.mem_iff_getElem.mp (Array.mem_of_find?_eq_some found)
    have predicateTrue : predicate observed = true := Array.find?_some found
    have matched := (persistent_key_matches_iff contract (ScValEncode.encode key) observed.1).mp
      predicateTrue
    have sameKey : admitted.ledger[i].1 = admitted.ledger[index].1 := by
      rw [atIndex, matched, target]
    have indexFits : index < (admitted.ledger.map Prod.fst).toList.length := by simpa using fits
    have iFits : i < (admitted.ledger.map Prod.fst).toList.length := by simpa using hi
    have same := (distinct.getElem_inj (hi := iFits) (hj := indexFits)).mp (by simpa using sameKey)
    subst i
    rw [target] at atIndex
    subst observed
    rfl

/-- A successful cold lookup certifies the typed identity of the original
present entry. If projection could not recognize its envelope, the
metered read keeps the original bytes and verifies the row directly. -/
theorem cold_pool_read_checks_original_row_identity
    {ctx : GuestLedger.StorageContext} {admitted : StorageAdmission.Admitted}
    {contract : MapLookup.ContractId} {store : GuestLedger.Store} {key : RuntimeVal}
    {meter : Budget.Meter}
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (query : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (original : (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key)
      .Persistent, some (bytes, ttl)) ∈ admitted.ledger)
    (footprintCanonical : ∀ probe ∈ admitted.footprint.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (ledgerCanonical : ∀ probe ∈ (projectAdmittedPoolRead admitted ctx contract store).ledger.map Prod.fst,
      ScValCompare.CanonicalLedgerKey probe)
    (cold : cache key = none)
    (ran : runPoolReadWithDecodedEntry costs effects (projectAdmittedPoolRead admitted ctx contract store)
      depth remaining contract key cache meter = (.ok value, next, charged)) :
    ∃ row, decodePoolPersistentRow bytes = .ok row ∧
      row.contractId = contractIdBytes contract ∧ row.key = key := by
  let slot := some (bytes, ttl)
  cases envelope : admittedPoolEnvelope contract key slot with
  | some framed =>
    obtain ⟨row, decoded, owner, sameKey, _⟩ :=
      ContractDataXdr.selected_envelope_has_decoded_key (show
        ContractDataXdr.readPersistentEnvelope (contractIdBytes contract) key bytes = some framed from envelope)
    exact ⟨row, by simp [decodePoolPersistentRow, decoded, Except.mapError], owner, sameKey⟩
  | none =>
    obtain ⟨_, index, inside, entry, row, readRow, _, verified, _⟩ :=
      successful_pool_read_selects_declared_row query footprintCanonical ledgerCanonical ran
    have fits : index < admitted.ledger.size := by simpa [projectAdmittedPoolRead] using inside
    have keyed : admitted.ledger[index].1 = NativeStorageHas.Bridge.contractDataKey (.Contract contract)
        (ScValEncode.encode key) .Persistent :=
      (project_admitted_pool_read_key admitted ctx contract store index fits).symm.trans (congrArg Prod.fst readRow)
    obtain ⟨originalIndex, originalFits, originalAt⟩ := Array.mem_iff_getElem.mp original
    have indexFits : index < (admitted.ledger.map Prod.fst).toList.length := by simpa using fits
    have sourceFits : originalIndex < (admitted.ledger.map Prod.fst).toList.length := by simpa using originalFits
    have same : index = originalIndex :=
      (distinct.getElem_inj (hi := indexFits) (hj := sourceFits)).mp (by
        simp [keyed, originalAt])
    subst originalIndex
    have kept : (projectAdmittedPoolRead admitted ctx contract store).ledger[index] = admitted.ledger[index] := by
      simp [projectAdmittedPoolRead, projectAdmittedReadRow, originalAt, recognizePoolRow,
        NativeStorageHas.Bridge.contractDataKey, query, envelope, slot]
    rw [kept, originalAt] at readRow
    have entryExact : entry = (bytes, ttl) :=
      (Option.some.inj (congrArg Prod.snd readRow)).symm
    subst entry
    rcases verified with warm | ⟨_, decoded, start, checked, compared⟩
    · rw [cold] at warm
      contradiction
    · exact ⟨row, decoded, verified_pool_row_identity query compared⟩

/-- A successful cold Pool read certifies the original envelope when the
queried key's XDR parser consumes its canonical encoding. -/
theorem cold_pool_read_certifies_original_envelope
    {ctx : GuestLedger.StorageContext} {admitted : StorageAdmission.Admitted}
    {contract : MapLookup.ContractId} {store : GuestLedger.Store} {key : RuntimeVal}
    {meter : Budget.Meter}
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (query : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (original : (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key)
      .Persistent, some (bytes, ttl)) ∈ admitted.ledger)
    (canonicalKey : ∀ before reached,
      (ScValDecode.readValue (ScValDecode.xdrDepthLimit - 3)).run before = .ok (.ok key, reached) →
      ScValDecode.Consumes before reached (ScValEncode.encode key))
    (footprintCanonical : ∀ probe ∈ admitted.footprint.map Prod.fst, ScValCompare.CanonicalLedgerKey probe)
    (ledgerCanonical : ∀ probe ∈ (projectAdmittedPoolRead admitted ctx contract store).ledger.map Prod.fst,
      ScValCompare.CanonicalLedgerKey probe)
    (cold : cache key = none)
    (ran : runPoolReadWithDecodedEntry costs effects (projectAdmittedPoolRead admitted ctx contract store)
      depth remaining contract key cache meter = (.ok value, next, charged)) :
    ∃ envelope, admittedPoolEnvelope contract key (some (bytes, ttl)) = some envelope := by
  obtain ⟨row, decoded, owner, sameKey⟩ := cold_pool_read_checks_original_row_identity
    distinct query original footprintCanonical ledgerCanonical cold ran
  cases read : ContractDataXdr.decodePersistent bytes with
  | error error => simp [decodePoolPersistentRow, read, Except.mapError] at decoded
  | ok loaded =>
    simp only [decodePoolPersistentRow, read, Except.mapError, Except.ok.injEq] at decoded
    subst loaded
    have canonical : ∀ before reached,
        (ScValDecode.readValue (ScValDecode.xdrDepthLimit - 3)).run before = .ok (.ok row.key, reached) →
        ScValDecode.Consumes before reached (ScValEncode.encode row.key) := by
      simpa only [sameKey] using canonicalKey
    have selected := ContractDataXdr.select_decoded_persistent_envelope read canonical
    exact ⟨row.envelope, by simpa only [owner, sameKey, admittedPoolEnvelope] using selected⟩

/-- The selected native slot supplies the typed payload and TTL directly. -/
theorem projected_pool_entry_from_encoded_row
    {admitted : StorageAdmission.Admitted} {contract : MapLookup.ContractId} {key value : RuntimeVal}
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (lastModified : BitVec 32) (extension : ContractDataXdr.LedgerEntryExt)
    (keyReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) key)
    (valueReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) value)
    (member : (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent,
      some (encodePoolPersistentEntry contract key value lastModified extension, ttl)) ∈ admitted.ledger) :
    admittedPoolStorageEntry admitted contract key =
      some ⟨value, ttl.map (fun deadline => UInt32.ofNat deadline.val)⟩ := by
  obtain ⟨index, fits, target⟩ := Array.mem_iff_getElem.mp member
  have found := admitted_pool_find_unique distinct fits target
  have decoded := (encoded_pool_entry_decodes (contract := contract) lastModified extension keyReads valueReads).1
  simp [admittedPoolStorageEntry, found, decoded, Except.toOption, Bind.bind, Option.bind, Pure.pure]

/-- Admission preserves the typed presence, payload and TTL of the submitted row. -/
theorem submitted_pool_row_matches_typed
    {admitted : StorageAdmission.Admitted} {contract : MapLookup.ContractId} {key : RuntimeVal}
    {stored : Option (Storage.Entry RuntimeVal)} {slot : Option Entry}
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (lastModified : BitVec 32) (extension : ContractDataXdr.LedgerEntryExt) (rentSize : U32)
    (keyReads : ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) key)
    (valueReads : ∀ entry, stored = some entry →
      ScValDecode.ReadsEncoding (ScValDecode.xdrDepthLimit - 3) entry.value)
    (member : (NativeStorageHas.Bridge.contractDataKey (.Contract contract)
      (ScValEncode.encode key) .Persistent, slot) ∈ admitted.ledger)
    (accepted : StorageAdmission.admitEntry
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent)
      ledgerNum (encodePoolLedgerInput contract key stored lastModified extension rentSize) = .ok slot) :
    AdmittedPoolEntryEncoding contract key slot ∧ admittedPoolStorageEntry admitted contract key = stored := by
  have preserved := StorageAdmission.admit_entry_preserves_input _ _ _ accepted
  cases stored with
  | none =>
    change slot = none at preserved
    subst slot
    obtain ⟨index, fits, target⟩ := Array.mem_iff_getElem.mp member
    have found := admitted_pool_find_unique distinct fits target
    exact ⟨trivial, by simp [admittedPoolStorageEntry, found, Bind.bind, Option.bind]⟩
  | some entry =>
    have readable := valueReads entry rfl
    have encoded : slot = some (encodePoolPersistentEntry contract key entry.value lastModified extension,
        entry.liveUntilLedger.map (fun ttl => (⟨ttl.toBitVec⟩ : U32))) := by
      simpa [encodePoolLedgerInput, Option.map_map, Function.comp_def] using preserved
    subst slot
    refine ⟨⟨entry.value, lastModified, extension, rfl, readable⟩, ?_⟩
    rw [projected_pool_entry_from_encoded_row distinct lastModified extension keyReads readable member]
    rcases entry with ⟨value, deadline⟩
    cases deadline with
    | none => rfl
    | some ttl =>
      change some (⟨value, some (UInt32.ofNat ttl.toBitVec.toNat)⟩ : Storage.Entry RuntimeVal) =
        some ⟨value, some ttl⟩
      rw [UInt32.toNat_toBitVec, UInt32.ofNat_toNat]

theorem admitted_pool_value_of_entry
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (decoded : admittedPoolStorageEntry admitted contract key = some entry) :
    AdmittedPoolValue admitted contract key entry.value := by
  intro index fits input target
  have found := admitted_pool_find_unique distinct fits target
  change (do
    let (_, stored) ← admitted.ledger.find? (fun (row : LedgerKey × Option Entry) => isPersistentKey contract (ScValEncode.encode key) row.1)
    let (bytes, ttl) ← stored
    let row ← (decodePoolPersistentRow bytes).toOption
    return (⟨row.value, ttl.map (fun (deadline : U32) => UInt32.ofNat deadline.val)⟩ : Storage.Entry RuntimeVal)) =
    _ at decoded
  simp only [found, Option.bind, Bind.bind] at decoded
  cases input with
  | none => cases decoded
  | some payload =>
    obtain ⟨bytes, ttl⟩ := payload
    cases decodedRow : decodePoolPersistentRow bytes with
    | error error => simp [decodedRow, Except.toOption] at decoded
    | ok row =>
      simp [decodedRow, Except.toOption, Pure.pure] at decoded
      cases decoded
      exact ⟨bytes, ttl, row, rfl, decodedRow, rfl⟩

private theorem selected_pool_read_agrees_with_ledger
    {ctx : GuestLedger.StorageContext} {admitted : StorageAdmission.Admitted}
    {contract : MapLookup.ContractId} {store : GuestLedger.Store} {index : Nat}
    {decoded : ContractDataXdr.PersistentEntry}
    (fits : index < admitted.ledger.size)
    (readable : Storage.enforce ctx (ctx.slot .persistent key) .readOnly = .ok ())
    (keyDecoded : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (row : admitted.ledger[index] = (NativeStorageHas.Bridge.contractDataKey (.Contract contract)
      (ScValEncode.encode key) .Persistent, original))
    (framed : admittedPoolEnvelope contract key original = some envelope)
    (selected : ((projectAdmittedPoolRead admitted ctx contract store).ledger[index]'(by
      simpa [projectAdmittedPoolRead] using fits)).2 = some entry)
    (eqValue : value = decoded.value)
    (source : cache key = some decoded ∨ cache key = none ∧ decodePoolPersistentRow entry.1 = .ok decoded)
    (updated : next = updatePoolCache cache key (some decoded))
    (admissionValue : ∀ value, Storage.valueAt store (ctx.slot .persistent key) = some value →
      AdmittedPoolValue admitted contract key value)
    (coherent : PoolCacheValuesAgree ctx store cache) :
    PoolSupplyHost.readPoolData ctx store key = .ok value ∧ PoolCacheValuesAgree ctx store next ∧
      ∃ cached : ContractDataXdr.PersistentEntry,
        cached.value = value ∧ next = updatePoolCache cache key (some cached) := by
  have projected := projected_read_slot (ctx := ctx) (store := store) fits row keyDecoded framed
  have reached : Storage.valueAt store (ctx.slot .persistent key) = some decoded.value := by
    rcases source with warm | ⟨_, cold⟩
    · exact coherent key decoded warm
    · cases stored : store (ctx.slot .persistent key) with
      | none => simp [projected, stored] at selected
      | some payload =>
        have present : Storage.valueAt store (ctx.slot .persistent key) = some payload.value := by
          simp [Storage.valueAt, stored]
        obtain ⟨bytes, ttl, sourceRow, rfl, sourceDecoded, sourceValue⟩ :=
          admissionValue payload.value present index fits original row
        have reused := projected_read_reuses_admitted_bytes fits row keyDecoded framed sourceDecoded stored sourceValue
        have sameBytes := congrArg Prod.fst (Option.some.inj (reused.symm.trans selected))
        dsimp only at sameBytes
        rw [← sameBytes, sourceDecoded] at cold
        cases cold
        rwa [sourceValue]
  refine ⟨?_, ?_, decoded, eqValue.symm, updated⟩
  · rw [PoolSupplyHost.readPoolData, Storage.get_contract_data_spec, readable, reached, eqValue]
    rfl
  · intro other cached found
    rw [updated] at found
    by_cases same : other = key
    · subst other
      simp [updatePoolCache] at found
      cases found
      exact reached
    · exact coherent other cached (by simpa [updatePoolCache, same] using found)

/-- Compare a successful metered read to the typed storage view. The
ordered footprint selects the reached store value, and the cold decoder
or the coherent cache supplies that same value. -/
theorem pool_decoded_read_agrees_with_ledger
    {meter : Budget.Meter}
    (covered : SupplyRenewalAdmitted ctx admitted (effects.withContractComparison costs depth remaining).compare
      contract key)
    (admissionValue : ∀ value, Storage.valueAt store (ctx.slot .persistent key) = some value →
      AdmittedPoolValue admitted contract key value)
    (coherent : PoolCacheValuesAgree ctx store cache)
    (ran : runPoolReadWithDecodedEntry costs effects
      (projectAdmittedPoolRead admitted ctx contract store)
      depth remaining contract key cache meter = (.ok value, next, charged)) :
    PoolSupplyHost.readPoolData ctx store key = .ok value ∧ PoolCacheValuesAgree ctx store next ∧
      ∃ cached : ContractDataXdr.PersistentEntry,
        cached.value = value ∧ next = updatePoolCache cache key (some cached) := by
  obtain ⟨readable, keyDecoded, target, fits, original, envelope, row, framed, order⟩ := covered
  let view := projectAdmittedPoolRead admitted ctx contract store
  have viewFits : target < view.ledger.size := by
    simpa [view, projectAdmittedPoolRead] using fits
  have ordered :
      let nativeKey := NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent
      ∀ index (inBounds : index < view.ledger.size) initial order,
        ((effects.withContractComparison costs depth remaining).compare nativeKey view.ledger[index].1 initial).1 =
          .ok order → order = compare index target := by
    intro nativeKey index inBounds initial outcome compared
    have admittedFits : index < admitted.ledger.size := by
      simpa [view, projectAdmittedPoolRead] using inBounds
    rw [project_admitted_pool_read_key admitted ctx contract store index admittedFits] at compared
    exact order index admittedFits initial outcome compared
  obtain ⟨entry, decoded, selected, eqValue, source, updated⟩ :=
    pool_decoded_read_from_ordered_row (view := view) ran target viewFits ordered
  exact selected_pool_read_agrees_with_ledger fits readable keyDecoded row framed selected
    eqValue source updated admissionValue coherent

/-- A successful native SDK read agrees with the typed ledger once the
selected key's encoding and stored value are related. The observed hit
supplies the row index directly. -/
theorem pool_decoded_read_agrees_with_canonical_ledger
    {meter : Budget.Meter}
    (readable : Storage.enforce ctx (ctx.slot .persistent key) .readOnly = .ok ())
    (encoding : AdmittedPoolKeyEncoding admitted contract key)
    (footprintCanonical : ∀ probe ∈ admitted.footprint.map Prod.fst, CanonicalContractKey probe)
    (ledgerCanonical : ∀ probe ∈ admitted.ledger.map Prod.fst, CanonicalContractKey probe)
    (admissionValue : ∀ value, Storage.valueAt store (ctx.slot .persistent key) = some value →
      AdmittedPoolValue admitted contract key value)
    (coherent : PoolCacheValuesAgree ctx store cache)
    (ran : runPoolReadWithDecodedEntry costs effects
      (projectAdmittedPoolRead admitted ctx contract store)
      depth remaining contract key cache meter = (.ok value, next, charged)) :
    PoolSupplyHost.readPoolData ctx store key = .ok value ∧ PoolCacheValuesAgree ctx store next ∧
      ∃ cached : ContractDataXdr.PersistentEntry,
        cached.value = value ∧ next = updatePoolCache cache key (some cached) := by
  let view := projectAdmittedPoolRead admitted ctx contract store
  have ledgerKeys : view.ledger.map Prod.fst = admitted.ledger.map Prod.fst := by
    apply Array.ext
    · simp [view, projectAdmittedPoolRead]
    · intro index viewFits admittedFits
      simp only [Array.getElem_map]
      exact project_admitted_pool_read_key admitted ctx contract store index (by simpa using admittedFits)
  have projectedCanonical : ∀ probe ∈ view.ledger.map Prod.fst, CanonicalContractKey probe := by
    rw [ledgerKeys]
    exact ledgerCanonical
  obtain ⟨index, inBounds, _, _, selected, eqValue, source, updated⟩ :=
    pool_decoded_read_returns_declared_row encoding.1 footprintCanonical projectedCanonical ran
  have fits : index < admitted.ledger.size := by
    simpa [view, projectAdmittedPoolRead] using inBounds
  have keyed := (project_admitted_pool_read_key admitted ctx contract store index fits).symm.trans
    (congrArg Prod.fst selected)
  have admittedRow : admitted.ledger[index] =
      (NativeStorageHas.Bridge.contractDataKey (.Contract contract) (ScValEncode.encode key) .Persistent,
        admitted.ledger[index].2) := Prod.ext keyed rfl
  have member : admitted.ledger[index] ∈ admitted.ledger :=
    Array.mem_iff_getElem.mpr ⟨index, fits, rfl⟩
  rw [admittedRow] at member
  obtain ⟨envelope, framed⟩ := encoding.2 _ member
  exact selected_pool_read_agrees_with_ledger fits readable encoding.1 admittedRow framed
    (congrArg Prod.snd selected) eqValue source updated admissionValue coherent

private def IsCoveredSupplyEffect (ctx : GuestLedger.StorageContext)
    (admitted : RuntimeVal → Prop) : SupplyHostOp → Prop
  | .renewPersistent key => admitted key
  | .write key _ => Storage.enforce ctx (ctx.slot .persistent key) .readWrite = .ok ()
  | .renewInstance | .publish _ => True
  | _ => False

private theorem accepted_native_effect_matches_typed
    {ctx address costs effects admitted maxEntryTtl depth remaining contract before after current charged op}
    (maximum : ctx.time.sequence.toNat + (maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat)
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (covered : IsCoveredSupplyEffect ctx.storage
      (SupplyRenewalAdmitted ctx.storage admitted (effects.withContractComparison costs depth remaining).compare
        contract) op)
    (ran : supplyHostStep ctx address costs before current
      (nativePoolStorageOp ctx costs effects admitted maxEntryTtl depth remaining contract op) =
      (.ok after, charged))
    (typedMeter : Budget.Meter) :
    supplyHostStep ctx address costs before typedMeter op = (.ok after, typedMeter) := by
  cases op with
  | renewPersistent key =>
    obtain ⟨readable, decoded, index, fits, entry, envelope, row, framed, ordered⟩ := covered
    have matched := native_renewal_refines_admitted_slot ctx address costs effects admitted
      maxEntryTtl depth remaining contract key before after current charged
      maximum readable index fits row decoded framed distinct ordered ran
    have same := congrArg Prod.fst matched
    exact Prod.ext same rfl
  | write key value => exact native_pool_write_refines_typed_effect covered ran typedMeter
  | renewInstance | publish _ =>
    have same := congrArg Prod.fst ran
    exact Prod.ext same rfl
  | charge _ _ _ | refund _ | meteredStorage _ | reject _ => contradiction

private def cachedPoolEffect : CachedPoolOp → Option SupplyHostOp
  | .read _ _ => none
  | .effect op => some op

theorem cached_pool_trace_projects_supply_effects (address : Nat → RuntimeVal)
    (addressId : RuntimeVal → Option Nat)
    (steps : List (PoolSupplyHost.Key × pool_aeneas.market_cache.Cache))
    (snapshots : List PoolSupplyHost.Snapshot) :
    (cachedPoolSupplyTrace address addressId steps snapshots).filterMap cachedPoolEffect =
      PoolSupplyHost.supplyEffectTrace address steps snapshots := by
  simp only [cachedPoolSupplyTrace, PoolSupplyHost.supplyEffectTrace, List.filterMap_append]
  congr 1
  induction steps with
  | nil => rfl
  | cons step more ih =>
    rcases step with ⟨key, cache⟩
    simp only [List.flatMap_cons, List.filterMap_append, ih]
    rfl

private theorem accepted_cached_pool_read_preserves_effects
    {ctx address costs effects admitted maxEntryTtl depth remaining contract convert
      before current key valid after charged}
    (ran : cachedPoolStep ctx address costs effects admitted maxEntryTtl depth remaining contract
      convert before current (.read key valid) = (.ok after, charged)) :
    after.effects = before.effects := by
  rcases read : runPoolReadWithDecodedEntry costs effects
      (projectAdmittedPoolRead admitted ctx.storage contract before.effects.accounting.store)
      depth remaining contract key before.cache current
      with ⟨observed, cache, readMeter⟩
  cases observed with
  | error err => simp [cachedPoolStep, read] at ran
  | ok value =>
    rcases converted : convert.read key value readMeter with ⟨status, finalMeter⟩
    cases status with
    | error err => simp [cachedPoolStep, read, converted, Except.bind] at ran
    | ok accepted =>
      cases accepted
      by_cases good : valid value = true
      · simp [cachedPoolStep, read, converted, Except.bind, good] at ran
        rw [← ran.1]
      · simp [cachedPoolStep, read, converted, Except.bind, good] at ran

private theorem accepted_cached_pool_effect_matches_typed
    {ctx address costs effects admitted maxEntryTtl depth remaining contract convert
      before after current charged op}
    (maximum : ctx.time.sequence.toNat + (maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat)
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (covered : IsCoveredSupplyEffect ctx.storage
      (SupplyRenewalAdmitted ctx.storage admitted (effects.withContractComparison costs depth remaining).compare
        contract) op)
    (ran : cachedPoolStep ctx address costs effects admitted maxEntryTtl depth remaining contract
      convert before current (.effect op) = (.ok after, charged))
    (typedMeter : Budget.Meter) :
    supplyHostStep ctx address costs before.effects typedMeter op = (.ok after.effects, typedMeter) := by
  cases op with
  | write key value =>
    change Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readWrite = .ok () at covered
    rw [supplyHostStep, Storage.put_contract_data_spec, covered]
    rcases written : runPoolWriteWithDecodedEntry ctx.storage costs effects
      (PersistentTtlLayout.fromAdmitted admitted contract) depth remaining contract
      before.effects.accounting.store key value convert.write (before.cache key) current
      with ⟨receipt, cached⟩
    cases status : receipt.result with
    | error err => simp [cachedPoolStep, written, status, Except.mapError, Except.map] at ran
    | ok accepted =>
      cases accepted
      simp [cachedPoolStep, written, status, Except.mapError, Except.map] at ran
      rw [← ran.1]
      simp [Except.mapError, Except.map, poolWriteTtl, Storage.Context.ttlForNewEntry]
  | renewPersistent key =>
    rcases step : supplyHostStep ctx address costs before.effects current
        (nativePoolStorageOp ctx costs effects admitted maxEntryTtl depth remaining contract
          (.renewPersistent key)) with ⟨status, nextMeter⟩
    cases status with
    | error err => simp [cachedPoolStep, step, Except.map] at ran
    | ok next =>
      simp [cachedPoolStep, step, Except.map] at ran
      rw [← ran.1]
      exact accepted_native_effect_matches_typed maximum distinct covered step typedMeter
  | publish snapshots =>
    simp [cachedPoolStep, nativePoolStorageOp, nativePersistentTtlOp, supplyHostStep, Except.map] at ran ⊢
    rw [← ran.1]
  | renewInstance =>
    rcases step : supplyHostStep ctx address costs before.effects current .renewInstance
      with ⟨status, nextMeter⟩
    have native : supplyHostStep ctx address costs before.effects current
        (nativePoolStorageOp ctx costs effects admitted maxEntryTtl depth remaining contract .renewInstance) =
        (status, nextMeter) := step
    cases status with
    | error err => simp [cachedPoolStep, native, Except.map] at ran
    | ok next =>
      simp [cachedPoolStep, native, Except.map] at ran
      rw [← ran.1]
      exact accepted_native_effect_matches_typed maximum distinct covered native typedMeter
  | charge _ _ _ | refund _ | meteredStorage _ | reject _ => contradiction

private theorem accepted_cached_pool_trace_matches_typed
    {ctx address costs effects admitted maxEntryTtl depth remaining contract convert}
    (maximum : ctx.time.sequence.toNat + (maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat)
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (ops : List CachedPoolOp)
    (covers : ∀ op ∈ ops.filterMap cachedPoolEffect, IsCoveredSupplyEffect ctx.storage
      (SupplyRenewalAdmitted ctx.storage admitted (effects.withContractComparison costs depth remaining).compare
        contract) op)
    {before after current charged}
    (ran : runCachedPoolTrace ctx address costs effects admitted maxEntryTtl depth remaining contract
      convert before current ops = (.ok after, charged))
    (typedMeter : Budget.Meter) :
    runSupplyHostTrace ctx address costs before.effects typedMeter (ops.filterMap cachedPoolEffect) =
      (.ok after.effects, typedMeter) := by
  induction ops generalizing before current with
  | nil =>
    simp [runCachedPoolTrace] at ran
    simp [runSupplyHostTrace, ran.1]
  | cons op more ih =>
    rcases step : cachedPoolStep ctx address costs effects admitted maxEntryTtl depth remaining contract
        convert before current op with ⟨status, nextMeter⟩
    cases status with
    | error err => simp [runCachedPoolTrace, step] at ran
    | ok next =>
      have later : runCachedPoolTrace ctx address costs effects admitted maxEntryTtl depth remaining contract
          convert next nextMeter more = (.ok after, charged) := by
        simpa [runCachedPoolTrace, step] using ran
      cases op with
      | read key valid =>
        have same := accepted_cached_pool_read_preserves_effects step
        simp only [List.filterMap_cons_none (by rfl : cachedPoolEffect (.read key valid) = none)] at covers ⊢
        rw [← same]
        exact ih covers later
      | effect action =>
        simp only [List.filterMap_cons_some (by rfl : cachedPoolEffect (.effect action) = some action)] at covers ⊢
        have typed := accepted_cached_pool_effect_matches_typed maximum distinct
          (covers action (by simp)) step typedMeter
        rw [runSupplyHostTrace, typed]
        exact ih (fun action member => covers action (List.mem_cons_of_mem _ member)) later

/-- A successful native storage replay reconstructs the complete typed
effects trace. The native meter is threaded through every reached leg.
The typed replay has the same effects and carries its own input meter. -/
private theorem accepted_native_effects_match_typed
    {ctx address costs effects admitted maxEntryTtl depth remaining contract}
    (maximum : ctx.time.sequence.toNat + (maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat)
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (ops : List SupplyHostOp)
    (covers : ∀ op ∈ ops, IsCoveredSupplyEffect ctx.storage
      (SupplyRenewalAdmitted ctx.storage admitted (effects.withContractComparison costs depth remaining).compare
        contract) op)
    {before after current charged}
    (ran : runSupplyHostTrace ctx address costs before current
      (nativePoolStorageTrace ctx costs effects admitted maxEntryTtl depth remaining contract ops) =
      (.ok after, charged))
    (typedMeter : Budget.Meter) :
    runSupplyHostTrace ctx address costs before typedMeter ops = (.ok after, typedMeter) := by
  induction ops generalizing before current with
  | nil =>
    simp [nativePoolStorageTrace, runSupplyHostTrace] at ran
    simp [runSupplyHostTrace, ran.1]
  | cons op tail ih =>
    simp only [nativePoolStorageTrace, List.map_cons, runSupplyHostTrace] at ran
    rcases step : supplyHostStep ctx address costs before current
        (nativePoolStorageOp ctx costs effects admitted maxEntryTtl depth remaining contract op)
      with ⟨result, middleMeter⟩
    cases result with
    | error failure => simp [step] at ran
    | ok middle =>
      have typed := accepted_native_effect_matches_typed maximum distinct
        (covers op (by simp)) step typedMeter
      rw [runSupplyHostTrace, typed]
      apply ih (fun next member => covers next (List.mem_cons_of_mem _ member))
      simpa only [nativePoolStorageTrace, step] using ran

/-- The native storage replay of the actual Pool Supply effect list has
the same accepted store and events as its typed replay. The admission
premises cover the two source keys for every requested market. -/
theorem native_pool_supply_effect_trace_matches_typed
    (ctx : GuestLedger.Context) (address : Nat → RuntimeVal) (costs : Budget.Schedule)
    (effects : StorageAdmission.Effects) (admitted : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId)
    (steps : List (PoolSupplyHost.Key × pool_aeneas.market_cache.Cache))
    (snapshots : List PoolSupplyHost.Snapshot) (before after : MeteredEffects)
    (current charged : Budget.Meter)
    (maximum : ctx.time.sequence.toNat + (maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat)
    (distinct : (admitted.ledger.map Prod.fst).toList.Nodup)
    (covers :
      let accepted := SupplyRenewalAdmitted ctx.storage admitted
        (effects.withContractComparison costs depth remaining).compare contract
      ∀ step ∈ steps, accepted (PoolSupplyHost.paramsKey address step.1) ∧
        accepted (PoolSupplyHost.marketKey address step.1) ∧
        Storage.enforce ctx.storage (ctx.storage.slot .persistent
          (PoolSupplyHost.marketKey address step.2.hub_asset)) .readWrite = .ok ())
    (ran : runSupplyHostTrace ctx address costs before current
      (nativePoolStorageTrace ctx costs effects admitted maxEntryTtl depth remaining contract
        (PoolSupplyHost.supplyEffectTrace address steps snapshots)) = (.ok after, charged)) :
    runSupplyHostTrace ctx address costs before current (PoolSupplyHost.supplyEffectTrace address steps snapshots) =
      (.ok after, current) := by
  apply accepted_native_effects_match_typed maximum distinct _ _ ran
  intro op member
  rw [PoolSupplyHost.supplyEffectTrace, List.mem_append] at member
  rcases member with usesMarket | published
  · obtain ⟨step, included, inLeg⟩ := List.mem_flatMap.mp usesMarket
    obtain ⟨params, state, writable⟩ := covers step included
    simp only [PoolSupplyHost.supplyLegEffects, List.mem_cons, List.not_mem_nil, or_false] at inLeg
    rcases inLeg with rfl | rfl | rfl
    · exact params
    · exact state
    · exact writable
  · obtain rfl := List.mem_singleton.mp published
    trivial

private theorem accepted_typed_trace_has_write_access
    {ctx address costs before meter after charged key value} {ops : List SupplyHostOp}
    (ran : runSupplyHostTrace ctx address costs before meter ops = (.ok after, charged))
    (member : SupplyHostOp.write key value ∈ ops) :
    Storage.enforce ctx.storage (ctx.storage.slot .persistent key) .readWrite = .ok () := by
  induction ops generalizing before meter with
  | nil => simp at member
  | cons op tail ih =>
    rcases step : supplyHostStep ctx address costs before meter op with ⟨result, nextMeter⟩
    cases result with
    | error failure => simp [runSupplyHostTrace, step] at ran
    | ok middle =>
      rcases List.mem_cons.mp member with rfl | later
      · cases written : Storage.putContractData ctx.storage before.accounting.store .persistent key value with
        | error error => simp [supplyHostStep, written, Except.map, Except.mapError] at step
        | ok writtenStore =>
          exact Storage.write_access_of_put_contract_data_ok ctx.storage _ writtenStore .persistent key value written
      · exact ih (by simpa only [runSupplyHostTrace, step] using ran) later

/-- Anchor the accepted native replay to the write and event witnesses
from the exact Pool ledger scan used by public Controller Supply. -/
theorem native_pool_supply_replay_matches_scan
    {ctx info address addressId seen store values legs poolStore}
    (scanned : PoolSupplyHost.scanLedgerEntries ctx info address addressId seen store values =
      .ok (legs, poolStore)) :
    ∃ steps : List (PoolSupplyHost.Key × pool_aeneas.market_cache.Cache),
      steps.length = legs.length ∧
      ∀ (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
        (admitted : StorageAdmission.Admitted) (maxEntryTtl : U32) (depth : Nat)
        (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
        (events : GuestEvents.Buffer) (ttl : ContractTtl.State)
        (meter charged : Budget.Meter) (after : MeteredEffects),
        ctx.time.sequence.toNat + (maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat →
        (admitted.ledger.map Prod.fst).toList.Nodup →
        (let accepted := SupplyRenewalAdmitted ctx.storage admitted
          (effects.withContractComparison costs depth remaining).compare contract
         ∀ step ∈ steps, accepted (PoolSupplyHost.paramsKey address step.1) ∧
           accepted (PoolSupplyHost.marketKey address step.1)) →
        runSupplyHostTrace ctx address costs ⟨⟨store, events⟩, ttl⟩ meter
          (nativePoolStorageTrace ctx costs effects admitted maxEntryTtl depth remaining contract
            (PoolSupplyHost.supplyEffectTrace address steps (legs.map Prod.snd))) = (.ok after, charged) →
        after = ⟨⟨poolStore, if legs.isEmpty then events else
          GuestEvents.record events ctx.contractId PoolSupplyHost.batchTopics
            (.vector (legs.map fun leg => PoolSupplyHost.snapshotVal address leg.2))⟩, ttl⟩ := by
  obtain ⟨steps, length, typed⟩ := PoolSupplyHost.supply_scan_effect_trace scanned
  refine ⟨steps, length, ?_⟩
  intro costs effects admitted maxEntryTtl depth remaining contract events ttl meter charged after
    maximum distinct covers replayed
  have refin := native_pool_supply_effect_trace_matches_typed ctx address costs effects admitted
    maxEntryTtl depth remaining contract steps (legs.map Prod.snd) ⟨⟨store, events⟩, ttl⟩
    after meter charged maximum distinct (fun step included => by
      obtain ⟨params, state⟩ := covers step included
      refine ⟨params, state, accepted_typed_trace_has_write_access
        (value := PoolSupplyHost.stateVal (PoolAeneas.Proofs.supplyWritePayload step.2))
        (typed events ttl costs meter) ?_⟩
      apply List.mem_append_left
      exact List.mem_flatMap.mpr ⟨step, included, by simp [PoolSupplyHost.supplyLegEffects]⟩) replayed
  rw [typed events ttl costs meter] at refin
  exact (Except.ok.inj (congrArg Prod.fst refin)).symm

/-- The cached native replay of the scan-derived effect list reaches the
same durable store, TTL state and publication as the Aeneas-backed scan. -/
theorem cached_pool_supply_replay_matches_scan
    {ctx info address addressId seen store values legs poolStore}
    (scanned : PoolSupplyHost.scanLedgerEntries ctx info address addressId seen store values =
      .ok (legs, poolStore)) :
    ∃ steps : List (PoolSupplyHost.Key × pool_aeneas.market_cache.Cache),
      steps.length = legs.length ∧
      ∀ (costs : Budget.Schedule) (effects : StorageAdmission.Effects)
        (admitted : StorageAdmission.Admitted) (maxEntryTtl : U32) (depth : Nat)
        (remaining : MapLookup.ScValComparison) (contract : MapLookup.ContractId)
        (convert : PoolStorageConversions) (cache : PoolDecodedCache)
        (events : GuestEvents.Buffer) (ttl : ContractTtl.State)
        (meter charged : Budget.Meter) (after : CachedPoolEffects),
        ctx.time.sequence.toNat + (maxEntryTtl.val - 1) = ctx.time.maxLiveUntil.toNat →
        (admitted.ledger.map Prod.fst).toList.Nodup →
        (let accepted := SupplyRenewalAdmitted ctx.storage admitted
          (effects.withContractComparison costs depth remaining).compare contract
         ∀ step ∈ steps, accepted (PoolSupplyHost.paramsKey address step.1) ∧
           accepted (PoolSupplyHost.marketKey address step.1)) →
        runCachedPoolTrace ctx address costs effects admitted maxEntryTtl depth remaining contract
          convert ⟨⟨⟨store, events⟩, ttl⟩, cache⟩ meter
          (cachedPoolSupplyTrace address addressId steps (legs.map Prod.snd)) = (.ok after, charged) →
        after.effects = ⟨⟨poolStore, if legs.isEmpty then events else
          GuestEvents.record events ctx.contractId PoolSupplyHost.batchTopics
            (.vector (legs.map fun leg => PoolSupplyHost.snapshotVal address leg.2))⟩, ttl⟩ := by
  obtain ⟨steps, length, typed⟩ := PoolSupplyHost.supply_scan_effect_trace scanned
  refine ⟨steps, length, ?_⟩
  intro costs effects admitted maxEntryTtl depth remaining contract convert cache events ttl meter charged after
    maximum distinct covers replayed
  have projected := cached_pool_trace_projects_supply_effects address addressId steps (legs.map Prod.snd)
  have matched := accepted_cached_pool_trace_matches_typed maximum distinct _ (fun action member => by
    rw [projected] at member
    have typedMember := member
    rw [PoolSupplyHost.supplyEffectTrace, List.mem_append] at member
    rcases member with usesMarket | published
    · obtain ⟨step, included, inLeg⟩ := List.mem_flatMap.mp usesMarket
      obtain ⟨params, state⟩ := covers step included
      simp only [PoolSupplyHost.supplyLegEffects, List.mem_cons, List.not_mem_nil, or_false] at inLeg
      rcases inLeg with rfl | rfl | rfl
      · exact params
      · exact state
      · exact accepted_typed_trace_has_write_access (typed events ttl costs meter) typedMember
    · obtain rfl := List.mem_singleton.mp published
      trivial) replayed meter
  rw [projected, typed events ttl costs meter] at matched
  exact (Except.ok.inj (congrArg Prod.fst matched)).symm

theorem cached_pool_failure_rolls_back
    {ctx address costs effects admitted maxEntryTtl depth remaining contract convert before meter ops error charged}
    (failed : runCachedPoolTrace ctx address costs effects admitted maxEntryTtl depth remaining contract
      convert before meter ops = (.error error, charged)) :
    runCachedPoolTransaction ctx address costs effects admitted maxEntryTtl depth remaining contract
      convert before meter ops = (.error error, before.effects, charged) := by
  simp [runCachedPoolTransaction, failed]

theorem native_persistent_ttl_failure_rolls_back_signed_supply
    {ctx address authenticate costs before pending admitted middle start authMeter current error}
    (authorization earlier later : List SupplyHostOp) (refunds : List UInt64)
    (effects : StorageAdmission.Effects) (layout : PersistentTtlLayout)
    (clock : StorageMutation.TtlClock) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key : RuntimeVal)
    (prefixDone : runSupplyHostTrace ctx address costs before.effects start authorization =
      (.ok pending, authMeter))
    (authorized : PoolSupplyHost.authorizeSignedOwner ctx authenticate (before.withEffects pending) = .ok admitted)
    (accepted : runSupplyHostTrace ctx address costs admitted.effects authMeter earlier =
      (.ok middle, current)) :
    let renewal := runPoolPersistentRenewal costs effects
      (layout.project ctx.storage contract middle.accounting.store)
      clock depth remaining contract (ScValEncode.encode key) current
    renewal.result = .error error →
    PoolSupplyHost.runSignedMeteredSupply ctx address authenticate costs before start authorization
      (earlier ++ nativePersistentTtlCheckpoint ctx costs effects layout clock depth remaining
        contract key :: later) refunds =
      (.error (nativePresenceTrap error), before, refunds.foldl PoolSupplyHost.refundMeter renewal.meter) := by
  dsimp only
  intro denied
  apply PoolSupplyHost.signed_supply_checkpoint_failure_rolls_back authorization earlier later _ refunds
    prefixDone authorized accepted
  simp [supplyHostStep, nativePersistentTtlCheckpoint, denied, Except.map]

/-- Replacing the reached source renewal inside the Supply effects trace
also preserves the signed savepoint and unwind accounting. -/
theorem native_persistent_ttl_trace_failure_rolls_back_signed_supply
    {ctx address authenticate costs before pending admitted middle start authMeter current error}
    (authorization earlier later : List SupplyHostOp) (refunds : List UInt64)
    (effects : StorageAdmission.Effects) (storageAdmission : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key : RuntimeVal)
    (prefixDone : runSupplyHostTrace ctx address costs before.effects start authorization =
      (.ok pending, authMeter))
    (authorized : PoolSupplyHost.authorizeSignedOwner ctx authenticate (before.withEffects pending) = .ok admitted)
    (accepted : runSupplyHostTrace ctx address costs admitted.effects authMeter
      (nativePersistentTtlTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract earlier) =
      (.ok middle, current)) :
    let clock : StorageMutation.TtlClock := ⟨⟨ctx.time.sequence.toBitVec⟩, maxEntryTtl⟩
    let layout := PersistentTtlLayout.fromAdmitted storageAdmission contract
    let renewal := runPoolPersistentRenewal costs effects
      (layout.project ctx.storage contract middle.accounting.store)
      clock depth remaining contract (ScValEncode.encode key) current
    renewal.result = .error error →
    PoolSupplyHost.runSignedMeteredSupply ctx address authenticate costs before start authorization
      (nativePersistentTtlTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract
        (earlier ++ .renewPersistent key :: later)) refunds =
      (.error (nativePresenceTrap error), before, refunds.foldl PoolSupplyHost.refundMeter renewal.meter) := by
  intro clock layout renewal denied
  simpa [nativePersistentTtlTrace, nativePersistentTtlOp, List.map_append] using
    native_persistent_ttl_failure_rolls_back_signed_supply authorization
      (nativePersistentTtlTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract earlier)
      (nativePersistentTtlTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract later)
      refunds effects layout clock depth remaining contract key
      prefixDone authorized accepted denied

/-- If allocation fails at a reached Supply renewal, neither the footprint
nor the live row is read. The signed savepoint is restored with the failed
allocation charged and frame refunds applied. -/
theorem native_persistent_ttl_allocation_rolls_back_signed_supply
    {ctx address authenticate costs before pending admitted middle start authMeter current failure charged}
    (authorization earlier later : List SupplyHostOp) (refunds : List UInt64)
    (effects : StorageAdmission.Effects) (storageAdmission : StorageAdmission.Admitted)
    (maxEntryTtl : U32) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (contract : MapLookup.ContractId) (key : RuntimeVal)
    (prefixDone : runSupplyHostTrace ctx address costs before.effects start authorization =
      (.ok pending, authMeter))
    (authorized : PoolSupplyHost.authorizeSignedOwner ctx authenticate (before.withEffects pending) = .ok admitted)
    (accepted : runSupplyHostTrace ctx address costs admitted.effects authMeter
      (nativePersistentTtlTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract earlier) =
      (.ok middle, current))
    (failed : Budget.bulkCharge costs current kind iterations input = (.error failure, charged)) :
    PoolSupplyHost.runSignedMeteredSupply ctx address authenticate costs before start authorization
      (nativePersistentTtlTrace ctx costs effects storageAdmission maxEntryTtl depth remaining contract
        (earlier ++ .renewPersistent key :: later)) refunds =
      (.error (nativePresenceTrap (allocationError failure)), before, refunds.foldl PoolSupplyHost.refundMeter charged) := by
  have rolledBack := native_persistent_ttl_trace_failure_rolls_back_signed_supply
    (error := allocationError failure) authorization
    earlier later refunds effects storageAdmission maxEntryTtl depth remaining contract key
    prefixDone authorized accepted (by simp [runPoolPersistentRenewal, failed])
  simpa [runPoolPersistentRenewal, failed] using rolledBack

end LendingVerification.NativeSupplyStorage
