import NativeSupplyStorage

namespace LendingVerification.NativeSupplyEnvelope

open Aeneas.Std SorobanLean.Host
open NativeStorageProtocol28.NativeStorageHas
open NativeSupplyStorage (decodePoolPersistentRow verifyDecodedPoolKey contractIdBytes verified_pool_row_identity)
open Code.host.error (HostError)

theorem cold_read_verifies_decoded_value
    {decode : ByteArray → Except HostError α}
    {verify : α → Budget.Meter → Except HostError Bool × Budget.Meter}
    (read : (LazyEntry.read costs decode verify ⟨some bytes, none⟩ start).result = .ok row) :
    ∃ deserialized allocated checked, LazyEntry.decodeCharge costs bytes start = (.ok (), deserialized) ∧
      decode bytes = .ok row ∧ LazyEntry.entryAllocation costs deserialized = (.ok (), allocated) ∧
      verify row allocated = (.ok true, checked) := by
  rcases paid : LazyEntry.decodeCharge costs bytes start with ⟨result, deserialized⟩
  cases result with
  | error failure => simp [LazyEntry.read, LazyEntry.decode, paid] at read
  | ok success =>
    cases success
    cases decoded : decode bytes with
    | error failure => simp [LazyEntry.read, LazyEntry.decode, paid, decoded] at read
    | ok observed =>
      rcases allocated : LazyEntry.entryAllocation costs deserialized with ⟨result, reached⟩
      cases result with
      | error failure => simp [LazyEntry.read, LazyEntry.decode, paid, decoded, allocated] at read
      | ok success =>
        cases success
        rcases verified : verify observed reached with ⟨matchResult, checked⟩
        cases matchResult with
        | error failure => simp [LazyEntry.read, LazyEntry.decode, paid, decoded, allocated, verified] at read
        | ok matched =>
          cases matched <;> simp [LazyEntry.read, LazyEntry.decode, paid, decoded, allocated, verified] at read
          subst row
          exact ⟨deserialized, reached, checked, rfl, rfl, allocated, verified⟩

/-- A successful cold Pool read has source bytes, exact reached decode and
key comparison charges, and one key that agrees with the native query. -/
theorem successful_cold_pool_read_checks_submitted_key
    (query : ScValDecode.decode (ScValEncode.encode key) = .ok key)
    (ran : (LazyEntry.read costs decodePoolPersistentRow
      (verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key)) ⟨some bytes, none⟩ start).result =
        .ok row) :
    ∃ deserialized allocated checked, LazyEntry.decodeCharge costs bytes start = (.ok (), deserialized) ∧
      decodePoolPersistentRow bytes = .ok row ∧ LazyEntry.entryAllocation costs deserialized = (.ok (), allocated) ∧
      verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key) row allocated =
        (.ok true, checked) ∧
      LazyEntry.read costs decodePoolPersistentRow
        (verifyDecodedPoolKey costs depth remaining contract (ScValEncode.encode key)) ⟨some bytes, none⟩ start =
        ⟨.ok row, ⟨some bytes, some row⟩, checked⟩ ∧
      row.contractId = contractIdBytes contract ∧ row.key = key := by
  obtain ⟨deserialized, allocated, checked, charge, decoded, allocation, verified⟩ :=
    cold_read_verifies_decoded_value ran
  exact ⟨deserialized, allocated, checked, charge, decoded, allocation, verified,
    LazyEntry.fresh_key_success_memoizes rfl rfl charge decoded allocation verified,
    verified_pool_row_identity query verified⟩

/-- A present durable row retains the original serialized payload and an
unexpired deadline from the matching submitted TTL metadata. Admission
establishes this without opening the lazy bytes. -/
theorem admitted_durable_row_uses_live_submission
    {admitted : StorageAdmission.Admitted}
    (built : (StorageAdmission.build schedule effects ledgerNum readOnly readWrite inputs).run start =
      (.ok admitted, reached))
    (durable : StorageAdmission.hasDurability key = true)
    (member : (key, some (bytes, deadline)) ∈ admitted.ledger) :
    ∃ submitted ttlInfo, (key, submitted) ∈ (readOnly ++ readWrite).zip inputs ∧
      submitted.encoded = some bytes ∧ submitted.ttl = some ttlInfo ∧
      deadline = some ttlInfo.liveUntil ∧ ledgerNum.val ≤ ttlInfo.liveUntil.val := by
  obtain ⟨submitted, paired, accepted⟩ := (StorageAdmission.build_success_inputs built).1 _ member
  change StorageAdmission.admitEntry key ledgerNum submitted = .ok (some (bytes, deadline)) at accepted
  change (key, submitted) ∈ (readOnly ++ readWrite).zip inputs at paired
  rcases submitted with ⟨encoded, ttl⟩
  cases encoded with
  | none => cases ttl <;> simp [StorageAdmission.admitEntry] at accepted
  | some original =>
    cases ttl with
    | none => simp [StorageAdmission.admitEntry, durable] at accepted
    | some ttlInfo =>
      by_cases expired : ttlInfo.liveUntil.val < ledgerNum.val
      · simp [StorageAdmission.admitEntry, durable, expired] at accepted
      · simp [StorageAdmission.admitEntry, durable, expired] at accepted
        exact ⟨⟨some original, some ttlInfo⟩, ttlInfo, paired, congrArg some accepted.1, rfl,
          accepted.2.symm, Nat.le_of_not_gt expired⟩

end LendingVerification.NativeSupplyEnvelope
