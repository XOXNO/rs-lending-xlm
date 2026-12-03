import NativeSupplyStorage
import NativeSupplyNonce

namespace LendingVerification.NativeSupplyNonceRuntime

open Aeneas.Std SorobanLean.Host SorobanLean.Host.Budget NativeStorageProtocol28.NativeStorageHas
open Code.host.error (HostError)
open Code.stellar_xdr.generated.ledger_key (LedgerKey)
open StorageAdmission (Rows Step)

structure Clock where
  sequence : U32
  maxEntryTtl : U32
  minTemporaryTtl : U32

private def charge (schedule : Schedule) (kind : CostType) (input : Option UInt64) : Step Unit :=
  ExceptT.mk fun start =>
    let (result, reached) := bulkCharge schedule start kind 1 input
    (result.mapError MapLookup.meterError, reached)

private def deadline (sequence ttl : U32) : Except HostError U32 :=
  match LedgerContext.checkedLiveUntilLedger sequence.bv ttl.bv with
  | none => .error ⟨2, 7⟩
  | some value => .ok ⟨value⟩

private def liftResult (result : Except HostError α) : Step α :=
  ExceptT.mk fun meter => (result, meter)

/-- The address object is valid when reached through an installed tracker.
Rust visits it and clones its ScAddress, then clones that address and the
nonce ScVal again to build the temporary key. -/
def prepareKey (schedule : Schedule) (depth : Nat) (nonce : AuthNonce.Key) : Step LedgerKey := do
  charge schedule 5 none
  charge schedule MapLookupMir.kind (some MapLookupMir.addressSize)
  charge schedule MapLookupMir.kind (some MapLookupMir.addressSize)
  charge schedule MapLookupMir.kind (some MapLookupMir.sizeScVal)
  if depth = 0 then throw ScValCompare.depthError
  charge schedule KeyAllocationMir.kind (some AdmissionMir.ledgerKeySize)
  return NativeSupplyNonce.nativeNonceKey nonce

def readExisting (schedule : Schedule) (compare : StorageAdmission.KeyOrder)
    (footprint : Rows Bool) (ledger : StorageMutation.LedgerRows) (query : LedgerKey) : Step Bool :=
  ExceptT.mk fun meter =>
    let reads := NativeSupplyStorage.runPresenceReads schedule meter footprint ledger (compare query)
    let result := match reads.verdict with
      | .Ok present => .ok present
      | .Err error => .error error
    (result, reads.meter)

/-- Serialized projection of the native decoded LedgerEntry. Both extension
points and last-modified ledger are zero. Nonces store Void and are temporary. -/
def writeValue (nonce : AuthNonce.Key) (ttl : U32) : StorageMutation.WriteValue :=
  let word := ScValEncode.writeU32
  ⟨(word 0 ++ word 6 ++ word 0 ++ ContractId.encodeAddress nonce.address ++
      ScValCompare.encodeKeyScVal (.nonce nonce.nonce) ++ word 0 ++ ScValEncode.encode .void ++ word 0,
    some ttl), true⟩

/-- The nonce expiration uses native error order, including overflow in
the network maximum before comparison with the submitted expiration. -/
def checkExpiration (clock : Clock) (expiration : U32) : Except HostError Unit := do
  if expiration.val < clock.sequence.val then throw ⟨9, 2⟩
  let maximum ← deadline clock.sequence clock.maxEntryTtl
  if maximum.val < expiration.val then throw ⟨9, 2⟩

def nonceTtl (clock : Clock) (expiration : U32) : Except HostError U32 := do
  let minimum ← deadline clock.sequence clock.minTemporaryTtl
  return if expiration.val < minimum.val then minimum else expiration

/-- Protocol 28's enforcing nonce path from an authenticated address
credential. Presence uses the lazy row directly, even on a replay. -/
private def prepareWrite (schedule : Schedule) (depth : Nat) (compare : StorageAdmission.KeyOrder)
    (clock : Clock) (footprint : Rows Bool) (ledger : StorageMutation.LedgerRows)
    (nonce : AuthNonce.Key) (expiration : U32) : Step (LedgerKey × U32) := do
  liftResult (checkExpiration clock expiration)
  let query ← prepareKey schedule depth nonce
  let ttl ← liftResult (nonceTtl clock expiration)
  if ← readExisting schedule compare footprint ledger query then throw ⟨9, 4⟩
  -- The enclosing LedgerEntry is allocated before Storage::put.
  charge schedule KeyAllocationMir.kind (some 288)
  return (query, ttl)

/-- Use the shared native comparator for both reads and the final put.
Errors preserve all rows while retaining the reached meter. -/
def consume (schedule : Schedule) (depth : Nat) (remaining : MapLookup.ScValComparison)
    (clock : Clock) (footprint : Rows Bool) (ledger : StorageMutation.LedgerRows)
    (nonce : AuthNonce.Key) (expiration : U32) (start : Meter) : StorageMutation.MutationReceipt :=
  let order := ScValCompare.compareLedger schedule depth remaining
  match (prepareWrite schedule depth order clock footprint ledger nonce expiration).run start with
  | (.error failure, reached) => ⟨.error failure, ledger, reached⟩
  | (.ok (query, ttl), reached) =>
    StorageMutation.put schedule order footprint ledger query (some (writeValue nonce ttl)) reached

private theorem runBind (first : Step α) (next : α → Step β) (start : Meter) :
    (first >>= next).run start =
      match first.run start with
      | (.ok value, reached) => (next value).run reached
      | (.error failure, reached) => (.error failure, reached) := by
  rcases done : first.run start with ⟨outcome, reached⟩
  change first start = (outcome, reached) at done
  cases outcome <;> simp [Bind.bind, ExceptT.bind, ExceptT.bindCont, ExceptT.run, ExceptT.mk,
    StateT.bind, StateT.pure, Pure.pure, done]

private theorem runLift (result : Except HostError α) (start : Meter) :
    (liftResult result).run start = (result, start) := rfl

private theorem prepared_key_is_nonce
    (prepared : (prepareKey schedule depth nonce).run start = (.ok query, reached)) :
    query = NativeSupplyNonce.nativeNonceKey nonce := by
  unfold prepareKey at prepared
  obtain ⟨_, _, _, prepared⟩ := StorageAdmission.bind_success prepared
  obtain ⟨_, _, _, prepared⟩ := StorageAdmission.bind_success prepared
  obtain ⟨_, _, _, prepared⟩ := StorageAdmission.bind_success prepared
  obtain ⟨_, _, _, prepared⟩ := StorageAdmission.bind_success prepared
  by_cases zero : depth = 0
  · simp only [zero, ite_true] at prepared
    cases prepared
  · simp only [zero, ite_false] at prepared
    obtain ⟨_, _, _, prepared⟩ := StorageAdmission.bind_success prepared
    exact (Except.ok.inj (congrArg Prod.fst prepared)).symm

theorem invalid_expiration_skips_storage
    (invalid : checkExpiration clock expiration = .error error) :
    consume schedule depth remaining clock footprint ledger nonce expiration start =
      ⟨.error error, ledger, start⟩ := by
  simp only [consume, prepareWrite, runBind, runLift, invalid]

theorem expired_skips_deadline_and_storage
    (expired : expiration.val < clock.sequence.val) :
    consume schedule depth remaining clock footprint ledger nonce expiration start =
      ⟨.error ⟨9, 2⟩, ledger, start⟩ := by
  have invalid : checkExpiration clock expiration = .error ⟨9, 2⟩ := by
    simp only [checkExpiration, ite_eq_left expired]
    rfl
  exact invalid_expiration_skips_storage invalid

theorem key_charge_failure_precedes_ttl_and_storage
    (valid : checkExpiration clock expiration = .ok ())
    (failed : (prepareKey schedule depth nonce).run start = (.error error, reached)) :
    consume schedule depth remaining clock footprint ledger nonce expiration start =
      ⟨.error error, ledger, reached⟩ := by
  simp only [consume, prepareWrite, runBind, runLift, valid, failed]

theorem min_ttl_failure_precedes_storage
    (valid : checkExpiration clock expiration = .ok ())
    (prepared : (prepareKey schedule depth nonce).run start = (.ok query, reached))
    (invalid : nonceTtl clock expiration = .error error) :
    consume schedule depth remaining clock footprint ledger nonce expiration start =
      ⟨.error error, ledger, reached⟩ := by
  simp only [consume, prepareWrite, runBind, runLift, valid, invalid, prepared]

theorem occupied_nonce_skips_allocation_and_put
    (valid : checkExpiration clock expiration = .ok ())
    (prepared : (prepareKey schedule depth nonce).run start = (.ok query, afterKey))
    (live : nonceTtl clock expiration = .ok ttl)
    (present : (readExisting schedule (ScValCompare.compareLedger schedule depth remaining)
      footprint ledger query).run afterKey = (.ok true, reached)) :
    consume schedule depth remaining clock footprint ledger nonce expiration start =
      ⟨.error ⟨9, 4⟩, ledger, reached⟩ := by
  simp only [consume, prepareWrite, runBind, runLift, valid, prepared, live, present, ite_true]
  rfl

theorem nonce_entry_allocation_failure_precedes_put
    (valid : checkExpiration clock expiration = .ok ())
    (prepared : (prepareKey schedule depth nonce).run start = (.ok query, afterKey))
    (live : nonceTtl clock expiration = .ok ttl)
    (absent : (readExisting schedule (ScValCompare.compareLedger schedule depth remaining)
      footprint ledger query).run afterKey = (.ok false, afterRead))
    (failed : bulkCharge schedule afterRead KeyAllocationMir.kind 1 (some 288) = (.error error, reached)) :
    consume schedule depth remaining clock footprint ledger nonce expiration start =
      ⟨.error (MapLookup.meterError error), ledger, reached⟩ := by
  have allocated : (charge schedule KeyAllocationMir.kind (some 288)).run afterRead =
      (.error (MapLookup.meterError error), reached) := by
    simp [charge, ExceptT.run, ExceptT.mk, failed, Except.mapError]
  simp only [consume, prepareWrite, runBind, runLift, valid, prepared, live, absent,
    Bool.false_eq_true, ite_false, allocated]

/-- The nonce update uses exactly the enforcing put receipt, including
the final map charge or any failure at its reached meter. -/
theorem fresh_nonce_uses_enforcing_put
    (valid : checkExpiration clock expiration = .ok ())
    (prepared : (prepareKey schedule depth nonce).run start = (.ok query, afterKey))
    (live : nonceTtl clock expiration = .ok ttl)
    (absent : (readExisting schedule (ScValCompare.compareLedger schedule depth remaining)
      footprint ledger query).run afterKey = (.ok false, afterRead))
    (allocated : bulkCharge schedule afterRead KeyAllocationMir.kind 1 (some 288) = (.ok (), charged)) :
    consume schedule depth remaining clock footprint ledger nonce expiration start =
      StorageMutation.put schedule (ScValCompare.compareLedger schedule depth remaining)
        footprint ledger query (some (writeValue nonce ttl)) charged := by
  simp only [consume, prepareWrite, runBind, runLift, valid, prepared, live, absent, Bool.false_eq_true, ite_false]
  have allocation : (charge schedule KeyAllocationMir.kind (some 288)).run afterRead = (.ok (), charged) := by
    simp [charge, ExceptT.run, ExceptT.mk, allocated, Except.mapError]
  rw [allocation]
  rfl

theorem failed_charge_or_read_preserves_nonce_rows
    (failed : (consume schedule depth remaining clock footprint ledger nonce expiration start).result =
      .error error) :
    (consume schedule depth remaining clock footprint ledger nonce expiration start).rows = ledger := by
  dsimp only [consume] at *
  split at failed
  · rfl
  · exact StorageMutation.failed_put_preserves_rows failed

theorem nonce_ttl_matches_typed
    (minimumReady : LedgerContext.checkedLiveUntilLedger clock.sequence.bv clock.minTemporaryTtl.bv =
      some minimum.toBitVec)
    (live : nonceTtl clock expiration = .ok ttl) :
    UInt32.ofNat ttl.val = max (UInt32.ofNat expiration.val) minimum := by
  let nativeMin : U32 := ⟨minimum.toBitVec⟩
  have alignedMin : UInt32.ofNat nativeMin.val = minimum := by
    change UInt32.ofNat minimum.toNat = minimum
    simp
  have ready : deadline clock.sequence clock.minTemporaryTtl = .ok nativeMin := by
    simp [deadline, minimumReady, nativeMin]
  have selected : ttl = if expiration.val < nativeMin.val then nativeMin else expiration := by
    simpa [nonceTtl, ready, Bind.bind, Except.bind, Pure.pure, Except.pure] using live.symm
  have expNat : (UInt32.ofNat expiration.val).toNat = expiration.val := by
    apply UInt32.toNat_ofNat_of_lt'
    exact expiration.bv.isLt
  have minNat : minimum.toNat = nativeMin.val := rfl
  by_cases earlier : expiration.val < nativeMin.val
  · have ordered : UInt32.ofNat expiration.val ≤ minimum := by
      exact UInt32.le_iff_toNat_le.mpr (by rw [expNat, minNat]; omega)
    simp [selected, earlier, alignedMin, UInt32.max_def, ordered]
  · have ordered : minimum ≤ UInt32.ofNat expiration.val := by
      exact UInt32.le_iff_toNat_le.mpr (by rw [expNat, minNat]; omega)
    have same := UInt32.le_antisymm (a := UInt32.ofNat expiration.val) (b := minimum)
    by_cases tied : UInt32.ofNat expiration.val ≤ minimum
    · simp [selected, earlier, UInt32.max_def, same tied ordered]
    · simp [selected, earlier, UInt32.max_def, tied]

open NativeSupplyNonce (nativeNonceKey nonceKeyMatches matches_nonce_key projectNonceContext
  projectNonceState nonce_row_projection admitted_nonce_write)

private theorem written_nonce_row {admitted : StorageAdmission.Admitted}
    (valid : checkExpiration clock expiration = .ok ())
    (prepared : (prepareKey schedule depth nonce).run start = (.ok (nativeNonceKey nonce), afterKey))
    (live : nonceTtl clock expiration = .ok ttl)
    (absent : (readExisting schedule (ScValCompare.compareLedger schedule depth remaining)
      admitted.footprint admitted.ledger (nativeNonceKey nonce)).run afterKey = (.ok false, afterRead))
    (allocated : bulkCharge schedule afterRead KeyAllocationMir.kind 1 (some 288) = (.ok (), charged))
    (accepted : (consume schedule depth remaining clock admitted.footprint admitted.ledger nonce expiration start).result = .ok ())
    (fresh : admitted.ledger.find? (fun row => nonceKeyMatches nonce row.1) = some (nativeNonceKey nonce, none))
    (layout : NativeSupplyStorage.NativeAdmissionLayout admitted (ScValCompare.compareLedger schedule depth remaining)) :
    let receipt := consume schedule depth remaining clock admitted.footprint admitted.ledger nonce expiration start
    receipt.rows.find? (fun row => nonceKeyMatches nonce row.1) =
      some (nativeNonceKey nonce, some (writeValue nonce ttl).entry) := by
  dsimp only
  let test : LedgerKey × Option Bridge.Entry → Bool := fun row => nonceKeyMatches nonce row.1
  let target := admitted.ledger.findIdx test
  have reachedRow : admitted.ledger[target]? = some (nativeNonceKey nonce, none) := by
    simpa [target, test, Array.find?_eq_getElem?_findIdx] using fresh
  obtain ⟨boundedIndex, atIndex⟩ := Array.getElem?_eq_some_iff.mp reachedRow
  have ordered : ∀ i (inBounds : i < admitted.ledger.size) meter order,
      (ScValCompare.compareLedger schedule depth remaining (nativeNonceKey nonce) admitted.ledger[i].1 meter).1 =
        .ok order → order = compare i target := by
    intro i inBounds meter order compared
    apply layout.ordered i target inBounds boundedIndex meter order
    simpa [atIndex] using compared
  have write := fresh_nonce_uses_enforcing_put valid prepared live absent allocated
  rw [write] at accepted ⊢
  have updatedRows := StorageMutation.put_value_success_replaces_ordered_row target boundedIndex ordered accepted
  rw [updatedRows]
  rw [Array.find?_eq_some_iff_getElem]
  refine ⟨matches_nonce_key nonce, target, by simpa using boundedIndex, by simp, ?_⟩
  intro i earlier
  rw [Array.getElem_setIfInBounds_ne (Nat.lt_trans earlier boundedIndex) (Nat.ne_of_gt earlier)]
  simpa [target] using (Array.not_of_lt_findIdx earlier)

/-- A successful nonce mutation supplies its exact row and TTL. All
intermediate charge checkpoints follow from execution of the mutation. -/
theorem successful_nonce_row {admitted : StorageAdmission.Admitted}
    (fresh : admitted.ledger.find? (fun row => nonceKeyMatches nonce row.1) = some (nativeNonceKey nonce, none))
    (layout : NativeSupplyStorage.NativeAdmissionLayout admitted (ScValCompare.compareLedger schedule depth remaining))
    (accepted : (consume schedule depth remaining clock admitted.footprint admitted.ledger nonce expiration start).result = .ok ()) :
    let receipt := consume schedule depth remaining clock admitted.footprint admitted.ledger nonce expiration start
    ∃ ttl, nonceTtl clock expiration = .ok ttl ∧
      receipt.rows.find? (fun row => nonceKeyMatches nonce row.1) =
        some (nativeNonceKey nonce, some (writeValue nonce ttl).entry) := by
  have reachedWrite := accepted
  dsimp only [consume] at reachedWrite
  split at reachedWrite
  · cases reachedWrite
  · rename_i query ttl charged prepared
    unfold prepareWrite at prepared
    obtain ⟨⟨⟩, afterExpiry, valid, prepared⟩ := StorageAdmission.bind_success prepared
    have sameStart : afterExpiry = start := (congrArg Prod.snd valid).symm
    subst afterExpiry
    obtain ⟨selected, afterKey, keyReady, prepared⟩ := StorageAdmission.bind_success prepared
    obtain ⟨chosenTtl, afterTtl, ttlReady, prepared⟩ := StorageAdmission.bind_success prepared
    have sameKeyMeter : afterTtl = afterKey := (congrArg Prod.snd ttlReady).symm
    subst afterTtl
    obtain ⟨present, afterRead, presence, prepared⟩ := StorageAdmission.bind_success prepared
    cases present with
    | true =>
      simp only [ite_true] at prepared
      cases prepared
    | false =>
      simp only [Bool.false_eq_true, ite_false] at prepared
      obtain ⟨⟨⟩, afterAlloc, allocated, rest⟩ := StorageAdmission.bind_success prepared
      cases rest
      have keyExact := prepared_key_is_nonce keyReady
      rw [keyExact] at keyReady presence
      have allocation : bulkCharge schedule afterRead KeyAllocationMir.kind 1 (some 288) =
          (.ok (), charged) := by
        simp only [charge, ExceptT.run, ExceptT.mk] at allocated
        cases chargeResult : bulkCharge schedule afterRead KeyAllocationMir.kind 1 (some 288) with
        | mk result meter =>
          rw [chargeResult] at allocated
          cases result <;> cases allocated
          rfl
      exact ⟨ttl, congrArg Prod.fst ttlReady,
        written_nonce_row (congrArg Prod.fst valid) keyReady (congrArg Prod.fst ttlReady)
          presence allocation accepted fresh layout⟩

/-- The selected native slot agrees with the typed nonce update on success.
The authorization layout and ledger clock are the external inputs. The
intermediate successful charge checkpoints follow from execution. -/
theorem successful_nonce_matches_typed {admitted : StorageAdmission.Admitted}
    (context : AuthNonce.Context) (time : Storage.LedgerTime) (expiration : U32)
    (minimumReady : LedgerContext.checkedLiveUntilLedger clock.sequence.bv clock.minTemporaryTtl.bv =
      some context.temporaryMinLiveUntil.toBitVec)
    (within : time.sequence ≤ UInt32.ofNat expiration.val)
    (bounded : UInt32.ofNat expiration.val ≤ time.maxLiveUntil)
    (access : admitted.footprint.find? (fun row => nonceKeyMatches nonce row.1) = some (nativeNonceKey nonce, true))
    (fresh : admitted.ledger.find? (fun row => nonceKeyMatches nonce row.1) = some (nativeNonceKey nonce, none))
    (layout : NativeSupplyStorage.NativeAdmissionLayout admitted (ScValCompare.compareLedger schedule depth remaining))
    (accepted : (consume schedule depth remaining clock admitted.footprint admitted.ledger nonce expiration start).result = .ok ()) :
    let receipt := consume schedule depth remaining clock admitted.footprint admitted.ledger nonce expiration start
    let projected := projectNonceContext admitted context
    ∃ ttl updated,
      nonceTtl clock expiration = .ok ttl ∧
      receipt.rows.find? (fun row => nonceKeyMatches nonce row.1) =
        some (nativeNonceKey nonce, some (writeValue nonce ttl).entry) ∧
      AuthNonce.consume projected time (projectNonceState admitted) nonce (UInt32.ofNat expiration.val) = .ok updated ∧
      projectNonceState { admitted with ledger := receipt.rows } (projected.slot .temporary nonce) =
        updated (projected.slot .temporary nonce) := by
  obtain ⟨ttl, live, newRow⟩ := successful_nonce_row fresh layout accepted
  have projected := nonce_row_projection (admitted := { admitted with ledger := _ }) newRow
  have typed := admitted_nonce_write context within bounded access fresh
  refine ⟨ttl, _, live, newRow, typed, ?_⟩
  rw [Storage.update_slot_same]
  have slot : (projectNonceContext admitted context).slot .temporary nonce = ⟨(), .temporary, nonce⟩ := by
    cases context.currentContract
    rfl
  rw [slot]
  refine projected.trans ?_
  simp [writeValue, nonce_ttl_matches_typed minimumReady live]

end LendingVerification.NativeSupplyNonceRuntime
