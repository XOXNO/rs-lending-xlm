import NativeSupplyEnvelope
import NativeSupplyNonce
import SorobanLean.Host.MeteredClassicAuth

namespace LendingVerification.NativeSupplyClassic

open Aeneas.Std SorobanLean.Host NativeStorageProtocol28.NativeStorageHas
open ScValDecode (Reader readU32 readBE takeBytes readOpaque readToEnd xdrDepthLimit)
open Code.host.error (HostError)
open Code.stellar_xdr.generated.ledger_key (LedgerKey)

structure AccountRow where
  id : SacClassic.AccountId
  value : SacClassic.Account
  homeDomainLength : Nat
  signerPayloadLengths : List (Option Nat)
  sponsorshipCount : Option Nat

private def expect (tag : Nat) : Reader Unit := do
  unless (← readU32) = tag do throw .invalidInput

private def accountId : Reader SacClassic.AccountId := do
  expect 0
  return BitVec.ofNat 256 (← readBE 32)

private def optionalAccount : Reader Unit := do
  match ← readU32 with
  | 0 => pure ()
  | 1 => do let _ ← accountId; pure ()
  | _ => throw .invalidInput

private def count : Reader Nat := do
  let length ← readU32
  if length ≤ 20 then return length else throw .invalidInput

private def readSigner : Reader (Option (SacClassic.AccountId × UInt32) × Option Nat) := do
  let tag ← readU32
  unless tag ≤ 3 do throw .invalidInput
  let key := BitVec.ofNat 256 (← readBE 32)
  let payload ← if tag = 3 then do
      let bytes ← readOpaque xdrDepthLimit 64
      pure (some bytes.size)
    else pure none
  let weight := UInt32.ofNat (← readU32)
  return ((if tag = 0 then some (key, weight) else none), payload)

private def signedWord : Reader Int := return (BitVec.ofNat 64 (← readBE 8)).toInt

private def extension : Reader (Option SacClassic.Liabilities × Option SacClassic.Sponsorship × Option Nat) := do
  match ← readU32 with
  | 0 => return (none, none, none)
  | 1 =>
    let liabilities : SacClassic.Liabilities := ⟨← signedWord, ← signedWord⟩
    match ← readU32 with
    | 0 => return (some liabilities, none, none)
    | 2 =>
      let sponsored := UInt32.ofNat (← readU32)
      let sponsoring := UInt32.ofNat (← readU32)
      let descriptors ← count
      for _ in List.range descriptors do optionalAccount
      match ← readU32 with
      | 0 => pure ()
      | 3 => do
        expect 0
        let _ ← readU32
        let _ ← readBE 8
        pure ()
      | _ => throw .invalidInput
      return (some liabilities, some ⟨sponsoring, sponsored⟩, some descriptors)
    | _ => throw .invalidInput
  | _ => throw .invalidInput

/-- LedgerEntryData::Account and both the account and outer ledger extensions.
For clone metering, non-Ed25519 signers retain their slot and payload size. -/
private def readAccountRow : Reader AccountRow := do
  let _ ← readU32
  expect 0
  let id ← accountId
  let balance ← signedWord
  let sequence ← signedWord
  let subentries := UInt32.ofNat (← readU32)
  optionalAccount
  let flags := UInt32.ofNat (← readU32)
  let home ← readOpaque xdrDepthLimit 32
  let thresholds ← takeBytes 4
  let signers ← (List.range (← count)).mapM fun _ => readSigner
  let (liabilities, sponsorship, descriptors) ← extension
  match ← readU32 with
  | 0 => pure ()
  | 1 => do optionalAccount; expect 0
  | _ => throw .invalidInput
  return ⟨id, ⟨balance, flags, sequence, subentries, liabilities, sponsorship,
      thresholds[0]!, thresholds[2]!, signers.filterMap Prod.fst⟩,
    home.size, signers.map Prod.snd, descriptors⟩

def decode (bytes : ByteArray) : Except HostError AccountRow :=
  (readToEnd readAccountRow bytes).mapError fun
    | .exceededLimit => ⟨2, 5⟩
    | _ => ⟨8, 2⟩

def accountKey (id : SacClassic.AccountId) : LedgerKey :=
  .Account ⟨.PublicKeyTypeEd25519 (NativeSupplyNonce.ledgerIdBytes id)⟩

private def keyAccountNumber : LedgerKey → Nat
  | .Account ⟨.PublicKeyTypeEd25519 bytes⟩ =>
    Int256Codec.bigEndianNat ⟨(bytes.val.map fun byte => UInt8.ofBitVec byte.bv).toArray⟩
  | _ => 0

private theorem key_account_number (id : SacClassic.AccountId) :
    keyAccountNumber (accountKey id) = id.toNat := by
  let encoded := ScValEncode.writeBE 32 id.toNat
  have sameBytes :
      (⟨((NativeSupplyNonce.ledgerIdBytes id).val.map fun byte => UInt8.ofBitVec byte.bv).toArray⟩ : ByteArray) =
        encoded := by
    simp only [NativeSupplyNonce.ledgerIdBytes, Aeneas.Std.Array.from_val, List.map_map]
    change (⟨(encoded.data.toList.map _).toArray⟩ : ByteArray) = encoded
    cases encoded
    simp [Function.comp_def]
  change Int256Codec.bigEndianNat _ = _
  rw [sameBytes, ScValEncode.write_be_nat]
  exact Nat.mod_eq_of_lt id.isLt

private def step (f : Budget.Meter → Except HostError α × Budget.Meter) : StorageAdmission.Step α :=
  ExceptT.mk f

private def charge (schedule : Budget.Schedule) (kind : Budget.CostType) (bytes : Nat) :
    StorageAdmission.Step Unit :=
  step fun start =>
    let (result, reached) := Budget.bulkCharge schedule start kind 1 (some (UInt64.ofNat bytes))
    (result.mapError MapLookup.meterError, reached)

private def vectorCloneCharges (bytes : Nat) : List (Budget.CostType × Nat) :=
  [(1, bytes), (2, bytes)]

/-- The native AccountEntry clone pays the shallow copy before each of its
dynamic members. A signed-payload signer has a nested vector of bytes. -/
def cloneCharges (row : AccountRow) : List (Budget.CostType × Nat) :=
  (2, 216) :: vectorCloneCharges row.homeDomainLength ++
  vectorCloneCharges (72 * row.signerPayloadLengths.length) ++
  (row.signerPayloadLengths.filterMap id).flatMap vectorCloneCharges ++
  (row.sponsorshipCount.map (fun count => vectorCloneCharges (33 * count))).getD []

def cloneAccount (schedule : Budget.Schedule) (row : AccountRow) : StorageAdmission.Step Unit := do
  for (kind, bytes) in cloneCharges row do
    charge schedule kind bytes

private def verify (schedule : Budget.Schedule) (requested : LedgerKey) (row : AccountRow) :
    Budget.Meter → Except HostError Bool × Budget.Meter :=
  (do
    charge schedule 2 32
    let order ← step (MapLookup.compareFixedLedgerKey schedule (accountKey row.id) requested)
    return order == .eq : StorageAdmission.Step Bool).run

private theorem verified_account_identity
    (verified : verify schedule (accountKey who) row before = (.ok true, reached)) : row.id = who := by
  unfold verify at verified
  obtain ⟨_, afterCopy, _, ran⟩ := StorageAdmission.bind_success verified
  obtain ⟨order, _, compared, done⟩ := StorageAdmission.bind_success ran
  have matched : (order == .eq) = true := congrArg (fun p => p.1.toOption.getD false) done
  have orderEq : order = .eq := beq_iff_eq.mp matched
  have comparedKey :
      (ScValCompare.compareLedger schedule 0 (fun _ _ meter => (.error Bridge.internalError, meter))
        (accountKey row.id) (accountKey who) afterCopy).1 = .ok order :=
    congrArg Prod.fst compared
  have comparison := ScValCompare.ledger_comparison_success
    (.fixed rfl) (.fixed rfl) comparedKey
  have same := ScValCompare.ledger_order_key_injective (.fixed rfl) (.fixed rfl)
    (Std.LawfulEqCmp.eq_of_compare (cmp := ScValCompare.compareLedgerOrder) (comparison.symm.trans orderEq))
  apply BitVec.eq_of_toNat_eq
  simpa only [key_account_number] using (congrArg keyAccountNumber same).symm

/-- Root authentication reaches a cold account row. The caller has already
paid for the native account key allocation. This is the normal enforcing
meter for the AccountEntry XDR route. -/
def readCold (schedule : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (admitted : StorageAdmission.Admitted) (who : SacClassic.AccountId) :
    StorageAdmission.Step AccountRow := do
  let requested := accountKey who
  let entry ← step (StorageMutation.readTtlSlot schedule order admitted.footprint admitted.ledger requested)
  let row ← step fun meter =>
    let result := LazyEntry.read schedule decode (verify schedule requested) ⟨some entry.1, none⟩ meter
    (result.result, result.meter)
  cloneAccount schedule row
  return row

def loadCold (schedule : Budget.Schedule) (order : StorageAdmission.KeyOrder)
    (admitted : StorageAdmission.Admitted) (who : SacClassic.AccountId) :
    MeteredClassicAuth.Step (Option SacClassic.Account) :=
  ExceptT.mk fun start =>
    let (result, reached) := (readCold schedule order admitted who).run start
    (result.map (some ∘ AccountRow.value) |>.mapError NativeSupplyStorage.nativePresenceTrap, reached)

/-- On success, the account and its clone meter are obtained from the XDR
actually found by the enclosing footprint and storage search. -/
theorem successful_read_uses_admitted_row
    (ran : (readCold schedule order admitted who).run start = (.ok row, reached)) :
    let requested := accountKey who
    ∃ entry beforeDecode beforeClone,
      StorageMutation.readTtlSlot schedule order admitted.footprint admitted.ledger requested start =
        (.ok entry, beforeDecode) ∧
      row.id = who ∧
      decode entry.1 = .ok row ∧
      LazyEntry.read schedule decode (verify schedule requested) ⟨some entry.1, none⟩ beforeDecode =
        ⟨.ok row, ⟨some entry.1, some row⟩, beforeClone⟩ ∧
      (cloneAccount schedule row).run beforeClone = (.ok (), reached) := by
  intro requested
  unfold readCold at ran
  obtain ⟨entry, beforeDecode, loaded, ran⟩ := StorageAdmission.bind_success ran
  change StorageMutation.readTtlSlot schedule order admitted.footprint admitted.ledger requested start =
    (.ok entry, beforeDecode) at loaded
  obtain ⟨observed, beforeClone, read, ran⟩ := StorageAdmission.bind_success ran
  change ((LazyEntry.read schedule decode (verify schedule requested) ⟨some entry.1, none⟩ beforeDecode).result,
    (LazyEntry.read schedule decode (verify schedule requested) ⟨some entry.1, none⟩ beforeDecode).meter) =
    (.ok observed, beforeClone) at read
  obtain ⟨⟨⟩, afterClone, cloned, done⟩ := StorageAdmission.bind_success ran
  cases done
  have result := congrArg Prod.fst read
  obtain ⟨_, _, checked, paid, decoded, allocated, verified⟩ :=
    NativeSupplyEnvelope.cold_read_verifies_decoded_value result
  have exactRead := LazyEntry.fresh_key_success_memoizes
    (entry := ⟨some entry.1, none⟩) rfl rfl paid decoded allocated verified
  have sameMeter : checked = beforeClone := by
    rw [exactRead] at read
    exact congrArg Prod.snd read
  subst checked
  exact ⟨entry, beforeDecode, beforeClone, loaded, verified_account_identity verified,
    decoded, exactRead, cloned⟩

end LendingVerification.NativeSupplyClassic
