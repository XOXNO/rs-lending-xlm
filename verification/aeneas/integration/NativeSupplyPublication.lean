import NativeSupplyUnwind
import NativeMintFinalization
import NativeInvokePublication.Bridge

namespace LendingVerification.NativeSupplyPublication

open Aeneas.Std SorobanLean.Host
open NativeSupplyUnwind
open NativeSupplyFrameMemory (VmAllocations reachedVmBalances)
open NativeMintFinalization (Charge mintCharges runCharges total)
open PoolSupplyHost (refundMemory budgetError)

def mintFinalizationHasHeadroom (cost : Budget.Schedule) (state : Budget.State) : Prop :=
  state.cpu.consumed.toNat + total cost.cpu mintCharges ≤ state.cpu.limit.toNat ∧
  state.memory.consumed.toNat + total cost.memory mintCharges ≤ state.memory.limit.toNat

def finishStatus (failure : U64) : Except Budget.MeterError Budget.Meter → NativeInvokePublication.Status
  | .ok _ => .Ok ()
  | .error _ => .Err failure

/-- The native publication tail reports a finalizer failure at the outer
boundary. After successful finalization it retains the invocation error
and emits neither commit vector. -/
theorem publication_after_failed_invocation (traced : Bool)
    (original finalizerError : U64) (finished : Except Budget.MeterError Budget.Meter)
    (encoded ledger events : NativeInvokePublication.Payload) :
    NativeInvokePublication.Code.publish traced (.Ok ()) (finishStatus finalizerError finished)
      (.Err original) encoded ledger events =
      .ok (match finished with
        | .ok _ => .Ok (.Err original, none, none)
        | .error _ => .Err finalizerError) := by
  rw [NativeInvokePublication.publication_matches]
  cases traced <;> cases finished <;> rfl

open NativeStorageProtocol28.NativeStorageHas in
/-- The extracted row builder publishes the selected fresh nonce's bytes,
hash, rent size and TTL after successful serialization. The storage receipt
supplies the entry and TTL. Buffer identities represent the encoded bytes
across the Rust call boundaries of the extraction. -/
theorem fresh_nonce_publication_row_matches
    (buffers : ByteArray → U64) (minimum current : U32)
    {receipt : StorageMutation.MutationReceipt} {nonce : AuthNonce.Key} {ttl : U32}
    (found : receipt.rows.find? (fun row => NativeSupplyNonce.nonceKeyMatches nonce row.1) =
      some (NativeSupplyNonce.nativeNonceKey nonce, some (NativeSupplyNonceRuntime.writeValue nonce ttl).entry)) :
    let selected := receipt.rows.find? (fun row => NativeSupplyNonce.nonceKeyMatches nonce row.1)
    let key := ScValEncode.writeU32 6 ++ ContractId.encodeAddress nonce.address ++
      ScValCompare.encodeKeyScVal (.nonce nonce.nonce) ++ ScValEncode.writeU32 0
    let bytes := (NativeSupplyNonceRuntime.writeValue nonce ttl).entry.1
    let size : U32 := ⟨BitVec.ofNat 32 (min bytes.size (2 ^ 32 - 1))⟩
    NativeInvokePublication.Code.ledger_row .ReadWrite
      (.Ok (selected.map fun row => row.2.map Prod.snd)) (.Ok (buffers key)) (some 0#u32) 6#u32
      (.Ok (buffers (Sha256.digest key))) (.Ok none) none (.Ok ())
      (.Ok (buffers bytes)) (.Ok size) none minimum false current =
    .ok (.Ok (some ⟨false, buffers key, 0#u32, some (buffers bytes), size,
      some ⟨buffers (Sha256.digest key), 6#u32, 0#u32, 0#u32, ttl⟩⟩)) := by
  dsimp only
  rw [found]
  exact NativeInvokePublication.fresh_durable_write_matches ttl 0#u32 6#u32 minimum current false
    (.Ok _) (.Ok _) (.Ok _) (.Ok ()) (.Ok _) none

def runFinalization (cost : Budget.Schedule) (start : Budget.Meter) :
    List Charge → Except Budget.MeterError Budget.Meter
  | [] => .ok start
  | (kind, input) :: rest =>
    let (result, reached) := Budget.bulkCharge cost start kind 1 input
    match result with
    | .error error => .error error
    | .ok () => runFinalization cost reached rest

/-- For an admitted list of normal charges, the full Host meter has the
same resource state as the two-lane projection. -/
theorem finalization_normal_projection (cost : Budget.Schedule) (charges : List Charge)
    (start : Budget.Meter) (done : Budget.State)
    (normal : start.inShadowMode = false)
    (shaped : ∀ charge ∈ charges, (start.tracker charge.1).inputs.isSome = charge.2.isSome)
    (accepted : runCharges cost start.normal charges = .ok done) :
    ∃ finalMeter, runFinalization cost start charges = .ok finalMeter ∧ finalMeter.normal = done := by
  induction charges generalizing start with
  | nil =>
    cases accepted
    exact ⟨start, rfl, rfl⟩
  | cons charge rest ih =>
    obtain ⟨kind, input⟩ := charge
    obtain ⟨result, reached⟩ := Budget.bulkCharge_normal_projection
      cost start kind 1 input normal (shaped (kind, input) (by simp))
    let next := (Budget.bulkCharge cost start kind 1 input).2
    let cpu := Budget.evaluate (cost.cpu kind) 1 input
    let memory := Budget.evaluate (cost.memory kind) 1 input
    rcases step : Budget.charge start.normal cpu memory with ⟨outcome, normalNext⟩
    change (Budget.bulkCharge cost start kind 1 input).1 =
      (Budget.charge start.normal cpu memory).1.mapError _ at result
    change next.normal = (Budget.charge start.normal cpu memory).2 at reached
    rw [step] at result reached
    cases outcome with
    | error err =>
      rw [runCharges, show Budget.charge start.normal
        (Budget.evaluate (cost.cpu kind) 1 input) (Budget.evaluate (cost.memory kind) 1 input) = _ from step]
        at accepted
      cases accepted
    | ok value =>
      cases value
      have chargeOk : Budget.bulkCharge cost start kind 1 input = (.ok (), next) :=
        (Prod.mk.eta (p := Budget.bulkCharge cost start kind 1 input)).symm.trans
          (congrArg (fun verdict => (verdict, next)) result)
      rw [runCharges, show Budget.charge start.normal
        (Budget.evaluate (cost.cpu kind) 1 input) (Budget.evaluate (cost.memory kind) 1 input) = _ from step]
        at accepted
      have sameInput : ∀ item ∈ rest, (next.tracker item.1).inputs.isSome = item.2.isSome := by
        intro item member
        exact (Budget.bulkCharge_preserves_input_kind cost start kind 1 input item.1).trans
          (shaped item (List.mem_cons_of_mem _ member))
      obtain ⟨final, completed, projection⟩ := ih next
        (NativeSupplyBudget.normal_charge_stays_normal cost start kind 1 input normal) sameInput
        (by rwa [reached])
      exact ⟨final, by rw [runFinalization, chargeOk]; exact completed, projection⟩

/-- In a fresh invocation, the new-account isolation failure leaves only
the failed Position NFT mint to externalize. If its normal conversion
charges fit after refunds, publication returns the original error with
empty commit vectors. The error word represents the Rust invocation error
that reached the publication boundary. -/
theorem isolation_memory_cut_publishes_original_error
    {earlier : List RuntimeVal}
    (controllerVm poolVm : VmAllocations)
    (originalError : U64) (traced : Bool)
    (encoded ledger events : NativeInvokePublication.Payload)
    (new : request.accountId = 0#u64)
    (emptyEntry : before.events.toList = [])
    (openedOk : NativeControllerSupply.startPublicAccount controller pool env nftAt before request =
      .ok (rows, accountId, account, opened))
    (selected : ControllerSupplyMarkets.prepareSupplyMarkets controller pool.address account rows opened =
      .ok (fresh, earlier ++ market :: later))
    (earlierRan : (earlier.foldlM (NativeControllerSupply.checkIsolationMarket controller pool)
      (opened, fun _ => none)).run initial = (.ok middle, reached))
    (decoded : NativeControllerSupply.isolationMarket controller pool market middle.1 = .ok key)
    (failed : NativePoolSupplyAccounting.MarketDeserFailureAt pool key (DeserLimitCut pool.costs false)
      (NativeControllerSupply.isolationEffects middle, reached) .exceededLimit after)
    (fuelShape : (after.2.tracker Budget.CostType.wasmInsnExec).inputs.isSome = false)
    (refundFits : (refundMemory after.2.normal.memory
      ((reachedVmBalances pool.costs 0 [controllerVm, poolVm]).headD 0)).consumed ≤
      after.2.normal.memory.limit)
    (headroom : mintFinalizationHasHeadroom pool.costs
      ((reachedVmBalances pool.costs 0 [controllerVm, poolVm]).foldl
        (unwindSuspendedImport pool.costs) after.2).normal)
    (normal : ((reachedVmBalances pool.costs 0 [controllerVm, poolVm]).foldl
      (unwindSuspendedImport pool.costs) after.2).inShadowMode = false)
    (shaped : ∀ charge ∈ mintCharges,
      ((((reachedVmBalances pool.costs 0 [controllerVm, poolVm]).foldl
        (unwindSuspendedImport pool.costs) after.2).tracker charge.1).inputs.isSome = charge.2.isSome)) :
    let balances := reachedVmBalances pool.costs 0 [controllerVm, poolVm]
    let child := unwindSuspendedImport pool.costs after.2 (balances.headD 0)
    let unwound := balances.foldl (unwindSuspendedImport pool.costs) after.2
    let buffer := rolledBackEvents before.events.toList middle.1.events.toList
    let finished := runFinalization pool.costs unwound mintCharges
    NativeControllerSupply.transactPublicWithIsolation controller pool env tokenAt check
        nftAt call before request initial =
      (.error (.boundary (budgetError .exceededLimit)), before, after.2) ∧
    (Budget.settleWasmiFuel pool.costs after.2 (suspendedImportFuel pool.costs after.2)).1 =
      .error .exceededLimit ∧
    (Budget.settleWasmiFuel pool.costs child (suspendedImportFuel pool.costs child)).1 = .ok () ∧
    (∃ nft token, buffer =
      [.contract (ControllerSupplyCreation.positionNftMintEvent nft request.caller token) true]) ∧
    ∃ finalMeter, finished = .ok finalMeter ∧
      finalMeter.normal.cpu.consumed.toNat = unwound.normal.cpu.consumed.toNat + total pool.costs.cpu mintCharges ∧
      finalMeter.normal.memory.consumed.toNat =
        unwound.normal.memory.consumed.toNat + total pool.costs.memory mintCharges ∧
      NativeInvokePublication.Code.publish traced (.Ok ()) (finishStatus originalError finished)
        (.Err originalError) encoded ledger events =
        .ok (.Ok (.Err originalError, none, none)) := by
  dsimp only
  have ran := NativeControllerSupply.isolation_deser_failure_stops_execution
    (call := call) (tokenAt := tokenAt) (check := check) openedOk selected earlierRan decoded failed
  have ⟨childRejected, callerSettled⟩ := isolation_deser_memory_cut_recovers_caller
    failed _ fuelShape refundFits
  obtain ⟨nft, token, appended⟩ := NativeControllerSupply.new_account_isolation_prefix_has_mint
    new openedOk earlierRan
  have finalBuffer : rolledBackEvents before.events.toList middle.1.events.toList =
      [.contract (ControllerSupplyCreation.positionNftMintEvent nft request.caller token) true] := by
    simp only [appended, emptyEntry]
    rfl
  obtain ⟨finalBudget, projected, cpu, memory⟩ := NativeMintFinalization.normal_charges_fit
    pool.costs mintCharges _ headroom.1 headroom.2
  obtain ⟨finalMeter, complete, same⟩ :=
    finalization_normal_projection pool.costs mintCharges _ finalBudget normal shaped projected
  refine ⟨NativeControllerSupply.public_with_isolation_failure_rolls_back ran, childRejected,
    callerSettled, ⟨nft, token, finalBuffer⟩, finalMeter, complete,
    by rw [same]; exact cpu, by rw [same]; exact memory, ?_⟩
  rw [publication_after_failed_invocation, complete]

end LendingVerification.NativeSupplyPublication
