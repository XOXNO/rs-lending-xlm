import NativeStorageHas.ResourceXdr
import SorobanLean.Host.AuthNonce

namespace LendingVerification.NativeSupplyNonce

open Aeneas.Std SorobanLean.Host NativeStorageProtocol28.NativeStorageHas
open NativeStorageProtocol28.NativeStorageHas.Code.stellar_xdr.generated.ledger_key (LedgerKey)
open NativeStorageProtocol28.NativeStorageHas.Code.stellar_xdr.generated.sc_address (ScAddress)

def ledgerIdBytes (id : BitVec 256) : Aeneas.Std.Array U8 32#usize :=
  let encoded := ScValEncode.writeBE 32 id.toNat
  let bytes := encoded.data.toList.map fun byte => (⟨byte.toBitVec⟩ : U8)
  Aeneas.Std.Array.from bytes (by
    simp only [bytes, List.length_map, Array.length_toList]
    exact ScValEncode.write_be_size 32 id.toNat)

private def owner : StrKey.Address → ScAddress
  | .account id => .Account (.PublicKeyTypeEd25519 (ledgerIdBytes id))
  | .contract id => .Contract (ledgerIdBytes id)

/-- The Host's temporary nonce key contains the full address and signed i64 bits. -/
def nativeNonceKey (key : AuthNonce.Key) : LedgerKey :=
  Bridge.contractDataKey (owner key.address) (ScValCompare.encodeKeyScVal (.nonce key.nonce)) .Temporary

theorem native_nonce_key_is_canonical (key : AuthNonce.Key) :
    ScValCompare.CanonicalLedgerKey (nativeNonceKey key) :=
  .data _ _ _ (ScValCompare.decode_storage_nonce key.nonce)

def nonceKeyMatches (key : AuthNonce.Key) (candidate : LedgerKey) : Bool :=
  ScValCompare.compareLedgerOrder (ScValCompare.ledgerOrderKey candidate)
    (ScValCompare.ledgerOrderKey (nativeNonceKey key)) == .eq

theorem matches_nonce_key (key : AuthNonce.Key) :
    nonceKeyMatches key (nativeNonceKey key) = true := by
  simp [nonceKeyMatches, Std.ReflCmp.compare_self]

theorem matches_iff_native_key {key : AuthNonce.Key} {candidate : LedgerKey}
    (canonical : ScValCompare.CanonicalLedgerKey candidate) :
    nonceKeyMatches key candidate = true ↔ candidate = nativeNonceKey key := by
  refine ⟨?_, fun same => same ▸ matches_nonce_key key⟩
  intro matched
  have order : ScValCompare.compareLedgerOrder (ScValCompare.ledgerOrderKey candidate)
      (ScValCompare.ledgerOrderKey (nativeNonceKey key)) = .eq := eq_of_beq matched
  exact ScValCompare.ledger_order_key_injective (native_nonce_key_is_canonical key) canonical
    (Std.LawfulEqCmp.eq_of_compare (cmp := ScValCompare.compareLedgerOrder) order)

/-- Native `Storage::has` for a temporary nonce checks the admitted lazy
slot's presence. The bytes are available for later ledger serialization. -/
def projectNonceState (admitted : StorageAdmission.Admitted) : AuthNonce.State := fun slot =>
  if slot.durability = .temporary then do
    let row ← admitted.ledger.find? (fun row => nonceKeyMatches slot.key row.1)
    let (_, deadline) ← row.2
    return ⟨(), deadline.map (fun ttl => UInt32.ofNat ttl.val)⟩
  else none

def projectNonceContext (admitted : StorageAdmission.Admitted)
    (context : AuthNonce.Context) : AuthNonce.Context :=
  { context with
    footprint := fun slot =>
      if slot.durability = .temporary then
        let row := admitted.footprint.find? (fun row => nonceKeyMatches slot.key row.1)
        row.map fun found => if found.2 then .readWrite else .readOnly
      else none }

theorem nonce_row_projection {admitted : StorageAdmission.Admitted} {key : AuthNonce.Key}
    {candidate : LedgerKey} {payload : Option Bridge.Entry}
    (found : admitted.ledger.find? (fun row => nonceKeyMatches key row.1) = some (candidate, payload)) :
    projectNonceState admitted ⟨(), .temporary, key⟩ =
      payload.map (fun (_, deadline) => ⟨(), deadline.map (fun ttl => UInt32.ofNat ttl.val)⟩) := by
  cases payload <;> simp [projectNonceState, found, Option.bind, Bind.bind, Pure.pure]

/-- The selected nonce view retains its submitted presence bit and TTL.
Admitting the ledger does not require opening the stored nonce bytes. -/
theorem nonce_row_from_submission {admitted : StorageAdmission.Admitted} {key : AuthNonce.Key}
    (admission : (StorageAdmission.build schedule effects ledgerNum readOnly readWrite inputs).run start =
      (.ok admitted, reached))
    (found : admitted.ledger.find? (fun row => nonceKeyMatches key row.1) = some (nativeNonceKey key, payload)) :
    ∃ submitted, (nativeNonceKey key, submitted) ∈ (readOnly ++ readWrite).zip inputs ∧
      projectNonceState admitted ⟨(), .temporary, key⟩ =
        submitted.encoded.map (fun _ => ⟨(), submitted.ttl.map (fun ttl => UInt32.ofNat ttl.liveUntil.val)⟩) := by
  obtain ⟨submitted, paired, accepted⟩ := (StorageAdmission.build_success_inputs admission).1 _
    (Array.mem_of_find?_eq_some found)
  have original : payload = submitted.encoded.map (fun bytes => (bytes, submitted.ttl.map (·.liveUntil))) :=
    StorageAdmission.admit_entry_preserves_input (nativeNonceKey key) _ submitted accepted
  exact ⟨submitted, paired, by simpa [original, Option.map_map, Function.comp_def] using nonce_row_projection found⟩

theorem nonce_access_projection {admitted : StorageAdmission.Admitted} {key : AuthNonce.Key}
    {candidate : LedgerKey} {write : Bool} (context : AuthNonce.Context)
    (found : admitted.footprint.find? (fun row => nonceKeyMatches key row.1) = some (candidate, write)) :
    (projectNonceContext admitted context).footprint ⟨(), .temporary, key⟩ =
      some (if write then .readWrite else .readOnly) := by
  simp [projectNonceContext, found]

/-- A present nonce on the declared footprint is a replay even if its
serialized entry has not been decoded by the Host. -/
theorem admitted_nonce_replay {admitted : StorageAdmission.Admitted} {key : AuthNonce.Key}
    {time : Storage.LedgerTime} {expiration : UInt32} (context : AuthNonce.Context)
    (within : time.sequence ≤ expiration) (bounded : expiration ≤ time.maxLiveUntil)
    (footprint : admitted.footprint.find? (fun row => nonceKeyMatches key row.1) = some (nativeNonceKey key, access))
    (ledger : admitted.ledger.find? (fun row => nonceKeyMatches key row.1) =
      some (nativeNonceKey key, some (bytes, some ttl))) :
    AuthNonce.consume (projectNonceContext admitted context) time (projectNonceState admitted) key expiration =
      .error AuthNonce.existingNonce := by
  apply AuthNonce.consume_replay _ _ _ _ _ (UInt32.ofNat ttl.val) within bounded
  · have row := nonce_row_projection ledger
    cases context.currentContract
    exact row
  · have accessRow := nonce_access_projection context footprint
    cases context.currentContract
    have slot : (projectNonceContext admitted context).slot .temporary key = ⟨(), .temporary, key⟩ := rfl
    cases access <;> simp [slot, Storage.enforce, accessRow, Storage.Access.permits]

/-- The nonce is stored at the admitted key and receives exactly the
maximum of its signed expiration and the Host's minimum temporary TTL. -/
theorem admitted_nonce_write {admitted : StorageAdmission.Admitted} {key : AuthNonce.Key}
    {time : Storage.LedgerTime} {expiration : UInt32} (context : AuthNonce.Context)
    (within : time.sequence ≤ expiration) (bounded : expiration ≤ time.maxLiveUntil)
    (footprint : admitted.footprint.find? (fun row => nonceKeyMatches key row.1) = some (nativeNonceKey key, true))
    (ledger : admitted.ledger.find? (fun row => nonceKeyMatches key row.1) = some (nativeNonceKey key, none)) :
    let projected := projectNonceContext admitted context
    AuthNonce.consume projected time (projectNonceState admitted) key expiration =
      .ok (Storage.updateSlot (projectNonceState admitted) (projected.slot .temporary key)
        (some ⟨(), some (max expiration context.temporaryMinLiveUntil)⟩)) := by
  dsimp only
  apply AuthNonce.consume_fresh _ _ _ _ _ within bounded
  · have row := nonce_row_projection ledger
    cases context.currentContract
    exact row
  · have accessRow := nonce_access_projection context footprint
    cases context.currentContract
    have slot : (projectNonceContext admitted context).slot .temporary key = ⟨(), .temporary, key⟩ := rfl
    simp [slot, Storage.enforce, accessRow, Storage.Access.permits]

end LendingVerification.NativeSupplyNonce
