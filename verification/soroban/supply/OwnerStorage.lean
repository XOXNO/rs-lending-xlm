import SorobanLean.Host.GuestLedger

namespace LendingSupply.OwnerStorage

open SorobanLean.Host SorobanLean.Wasm

private abbrev Frame := GuestStorage.WireState GuestObjects.Table
  GuestObjects.VectorEntry RuntimeVal Auth.ContractId

private def ownerFields (tokenId : BitVec 32) : List RuntimeVal :=
  [.symbol "Owner".toUTF8, .u32 tokenId]

def ownerKey (tokenId : BitVec 32) : RuntimeVal :=
  .vector (ownerFields tokenId)

/-- Canonical inline symbol used in the persistent NFT owner key. -/
def ownerSymbolWire : GuestObjects.Word :=
  (SymbolCodec.encodeSmall "Owner".toUTF8).toOption.getD 0

private def ownerEntries (tokenId : BitVec 32) : List GuestObjects.VectorEntry :=
  [⟨.symbol "Owner".toUTF8, some ownerSymbolWire⟩,
    ⟨.u32 tokenId, some (SorobanLean.Host.Value.fromU32 tokenId)⟩]

private def keyObject (tokenId : BitVec 32) : GuestObjects.Object :=
  .vector (ownerEntries tokenId)

private def ownerObject (owner : BitVec 256) : GuestObjects.Object :=
  .scalar (.address owner)

private def keyWire (table : GuestObjects.Table) : GuestObjects.Word :=
  GuestObjects.reference table.size 75

private def ownerWire (table : GuestObjects.Table) : GuestObjects.Word :=
  GuestObjects.reference (table.size + 1) 77

private def storageHost (ctx : GuestLedger.StorageContext) (time : Storage.LedgerTime) :
    VM.Host Frame :=
  GuestStorage.invokeStorage ctx time GuestInt256.decode GuestVector.readEntry
    (fun table entry => GuestInt256.encode table entry.value)

private theorem decode_owner_key (table : GuestObjects.Table) (index : Nat)
    (tokenId : BitVec 32) (capacity : index < 2^31)
    (present : table[index]? = some (keyObject tokenId)) :
    GuestInt256.decode table (GuestObjects.reference index 75) = .ok (ownerKey tokenId) := by
  have lookup : GuestObjects.lookup table (GuestObjects.reference index 75) =
      .ok (keyObject tokenId) := by
    simp [GuestObjects.lookup_reference _ _ _ capacity, present, keyObject, GuestObjects.Object.tag]
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (GuestObjects.readVector table (GuestObjects.reference index 75)).map RuntimeVal.vector =
    .ok (ownerKey tokenId)
  unfold GuestObjects.readVector GuestObjects.vectorEntries
  rw [lookup]
  rfl

private theorem typed_key_before_owner_alloc (table : GuestObjects.Table)
    (tokenId : BitVec 32) (capacity : table.size < 2^31) :
    GuestInt256.decode (table.push (keyObject tokenId)) (keyWire table) = .ok (ownerKey tokenId) :=
  decode_owner_key _ _ _ capacity Array.getElem?_push_size

private theorem typed_key_after_owner_alloc (table : GuestObjects.Table)
    (tokenId : BitVec 32) (owner : BitVec 256) (capacity : table.size < 2^31) :
    GuestInt256.decode ((table.push (keyObject tokenId)).push (ownerObject owner)) (keyWire table) =
      .ok (ownerKey tokenId) := by
  have older : table.size < (table.push (keyObject tokenId)).size := by simp
  apply decode_owner_key _ _ _ capacity
  rw [Array.getElem?_push_lt older, Array.getElem_push_eq]

/-- In the guest host model, the two encoded Vals for an NFT owner key produce
    the same vector handle later consumed by the persistent storage operations. -/
theorem owner_key_vector_from_memory (table : GuestObjects.Table) (memory : Option MemoryState)
    (start tokenId : BitVec 32) (room : table.size < 2^31)
    (words : GuestValueMemory.readWords memory start.toNat 2 =
      .ok [ownerSymbolWire, SorobanLean.Host.Value.fromU32 tokenId]) :
    GuestVector.invoke ⟨"v", "g", 0⟩
      #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 2)]
      memory table =
        ⟨.ok (some (.i64 (keyWire table))), memory, table.push (keyObject tokenId)⟩ := by
  have symbolDecoded : GuestInt256.decode table ownerSymbolWire = .ok (.symbol "Owner".toUTF8) := rfl
  have idDecoded : GuestInt256.decode table (SorobanLean.Host.Value.fromU32 tokenId) = .ok (.u32 tokenId) := by
    unfold GuestInt256.decode
    rw [show SorobanLean.Host.Value.rawTag (SorobanLean.Host.Value.fromU32 tokenId) = 4 by
      simp [SorobanLean.Host.Value.fromU32, SorobanLean.Host.Value.Tag.u32Val]]
    change (GuestObjects.readU32 (SorobanLean.Host.Value.fromU32 tokenId)).map RuntimeVal.u32 = _
    simp [GuestObjects.readU32, SorobanLean.Host.Value.fromU32, SorobanLean.Host.Value.tryU32]
    rfl
  have decoded : GuestVector.readFromMemory table memory start.toNat (2#32).toNat =
      .ok (ownerEntries tokenId) := by
    simp [GuestVector.readFromMemory, words, GuestVector.readEntry, symbolDecoded, idDecoded,
      ownerEntries, Bind.bind, Except.bind, Except.mapError, Pure.pure]
    rfl
  exact GuestVector.new_from_memory_wire _ _ _ _ _ decoded room

/-- The ledger host routes v/g to the vector model. The returned handle
    decodes to the owner key and the host changes only the object table. -/
theorem owner_key_vector_in_ledger (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (typeIndex : Nat) (start tokenId : BitVec 32)
    (room : state.objects.size < 2^31)
    (words : GuestValueMemory.readWords memory start.toNat 2 =
      .ok [ownerSymbolWire, SorobanLean.Host.Value.fromU32 tokenId]) :
    ∃ wire objects,
      GuestLedger.invoke ctx ⟨"v", "g", typeIndex⟩
        #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 2)]
        memory state = ⟨.ok (some (.i64 wire)), memory, { state with objects }⟩ ∧
      GuestInt256.decode objects wire = .ok (ownerKey tokenId) := by
  have routed : GuestLedger.route ⟨"v", "g", typeIndex⟩ = some .vector := rfl
  have reply : GuestVector.invoke ⟨"v", "g", typeIndex⟩
      #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 2)]
      memory state.objects = _ :=
    owner_key_vector_from_memory state.objects memory start tokenId room words
  refine ⟨keyWire state.objects, state.objects.push (keyObject tokenId), ?_,
    typed_key_before_owner_alloc state.objects tokenId room⟩
  simp only [GuestLedger.invoke, routed, reply]

private theorem typed_owner_value (table : GuestObjects.Table) (owner : BitVec 256)
    (room : table.size + 1 < 2^31) (tokenId : BitVec 32) (entrySource : Option GuestObjects.Word) :
    GuestInt256.encode (table.push (keyObject tokenId))
      (⟨.address owner, entrySource⟩ : GuestObjects.VectorEntry).value =
        .ok (ownerWire table, (table.push (keyObject tokenId)).push (ownerObject owner)) := by
  simp [GuestInt256.encode, GuestObjects.encode, GuestObjects.alloc, ownerWire, ownerObject,
    GuestObjects.Object.tag, room]

/-- The typed storage import tests the canonical owner slot without changing
    storage, object handles, or memory. A readable empty slot returns false. -/
theorem owner_exists
    (ctx : GuestLedger.StorageContext) (time : Storage.LedgerTime) (store : GuestLedger.FrameStore)
    (table : GuestObjects.Table) (memory : Option MemoryState) (tokenId : BitVec 32)
    (room : table.size < 2^31)
    (readable : Storage.enforce ctx (ctx.slot .persistent (ownerKey tokenId)) .readOnly = .ok ()) :
    let before : Frame := ⟨store, table.push (keyObject tokenId), []⟩
    let present := (store (ctx.slot .persistent (ownerKey tokenId))).isSome
    storageHost ctx time ⟨"l", "0", 0⟩ #[.i64 (keyWire table), .i64 1] memory before =
      ⟨.ok (some (.i64 (SorobanLean.Host.Value.fromBool present))), memory, before⟩ := by
  have has : Storage.hasContractData ctx store .persistent (ownerKey tokenId) =
      .ok (store (ctx.slot .persistent (ownerKey tokenId))).isSome := by
    rw [Storage.has_contract_data_spec, readable]
    unfold Storage.valueAt
    cases store (ctx.slot .persistent (ownerKey tokenId)) <;> rfl
  exact GuestStorage.typed_has_wire_ok ctx time GuestInt256.decode GuestVector.readEntry
    (fun objects entry => GuestInt256.encode objects entry.value)
    ⟨store, table.push (keyObject tokenId), []⟩ memory .persistent
    (typed_key_before_owner_alloc table tokenId room) has

def ownerRenewedDeadline (time : Storage.LedgerTime) (old : UInt32) : UInt32 :=
  if old.toNat - time.sequence.toNat ≤ 501120 then
    let deadline := UInt32.ofNat (min (time.sequence.toNat + 518400) time.maxLiveUntil.toNat)
    if old.toNat < deadline.toNat then deadline else old
  else old

private theorem owner_renew_exec
    (ctx : GuestLedger.StorageContext) (time : Storage.LedgerTime) (store : GuestLedger.FrameStore)
    (tokenId : BitVec 32) (entry : GuestObjects.VectorEntry) (old : UInt32)
    (readable : Storage.enforce ctx (ctx.slot .persistent (ownerKey tokenId)) .readOnly = .ok ())
    (present : store (ctx.slot .persistent (ownerKey tokenId)) = some ⟨entry, some old⟩)
    (live : time.sequence.toNat ≤ old.toNat) :
    ∃ next, Storage.extendContractDataTtl ctx store time .persistent (ownerKey tokenId)
        501120 518400 = .ok next ∧
      next (ctx.slot .persistent (ownerKey tokenId)) = some ⟨entry, some (ownerRenewedDeadline time old)⟩ ∧
      ∀ other, other ≠ ctx.slot .persistent (ownerKey tokenId) → next other = store other := by
  let slot := ctx.slot .persistent (ownerKey tokenId)
  let oldEntry : Storage.TtlEntry GuestObjects.VectorEntry := ⟨entry, old⟩
  have prepared : Storage.prepareTtl ctx store time slot 518400 = .ok oldEntry := by
    simp [Storage.prepareTtl, slot, oldEntry, readable, present, Storage.Context.slot, Nat.not_lt.mpr live] at *
  have spec := Storage.extend_contract_data_ttl_spec ctx store time .persistent (ownerKey tokenId)
    501120 518400
  change _ = _ at spec
  have ordered : ¬ (518400 : UInt32).toNat < (501120 : UInt32).toNat := by decide
  simp only [reduceCtorEq, ite_false, ordered, prepared, Except.map, slot] at spec
  let next := if oldEntry.remaining time ≤ (501120 : UInt32).toNat then
    Storage.applyTtl store slot oldEntry
      (UInt32.ofNat (min (time.sequence.toNat + 518400) time.maxLiveUntil.toNat))
    else store
  have ran : Storage.extendContractDataTtl ctx store time .persistent (ownerKey tokenId)
      501120 518400 = .ok next := by
    exact spec
  refine ⟨next, ran, ?_, ?_⟩
  · by_cases renew : old.toNat - time.sequence.toNat ≤ 501120
    · have upgraded := Storage.apply_ttl_at_slot store slot oldEntry
        (UInt32.ofNat (min (time.sequence.toNat + 518400) time.maxLiveUntil.toNat)) present
      simpa [next, oldEntry, Storage.TtlEntry.remaining, ownerRenewedDeadline, renew] using upgraded
    · simpa [next, oldEntry, Storage.TtlEntry.remaining, ownerRenewedDeadline, renew] using present
  · exact Storage.extend_contract_data_ttl_other_slot _ _ _ _ _ _ _ _ ran

/-- The existing-owner storage imports read the canonical NFT Owner key,
    preserve its address, renew it to the exact deadline, and preserve every
    other key. The input object table represents a successfully created key. -/
theorem owner_get_and_renew
    (ctx : GuestLedger.StorageContext) (time : Storage.LedgerTime) (store : GuestLedger.FrameStore)
    (table : GuestObjects.Table) (memory : Option MemoryState)
    (tokenId : BitVec 32) (owner : BitVec 256) (old : UInt32)
    (entrySource : Option GuestObjects.Word)
    (room : table.size + 1 < 2^31)
    (readable : Storage.enforce ctx (ctx.slot .persistent (ownerKey tokenId)) .readOnly = .ok ())
    (existing : store (ctx.slot .persistent (ownerKey tokenId)) =
      some ⟨⟨.address owner, entrySource⟩, some old⟩)
    (live : time.sequence.toNat ≤ old.toNat) :
    let before : Frame := ⟨store, table.push (keyObject tokenId), []⟩
    let afterRead := { before with objects := before.objects.push (ownerObject owner) }
    storageHost ctx time ⟨"l", "1", 0⟩ #[.i64 (keyWire table), .i64 1] memory before =
      ⟨.ok (some (.i64 (ownerWire table))), memory, afterRead⟩ ∧
    ∃ next,
      storageHost ctx time ⟨"l", "7", 0⟩
        #[.i64 (keyWire table), .i64 1, .i64 (SorobanLean.Host.Value.fromU32 501120),
          .i64 (SorobanLean.Host.Value.fromU32 518400)] memory afterRead =
        ⟨.ok (some (.i64 SorobanLean.Host.Value.fromVoid)), memory, { afterRead with store := next }⟩ ∧
      next (ctx.slot .persistent (ownerKey tokenId)) =
        some ⟨⟨.address owner, entrySource⟩, some (ownerRenewedDeadline time old)⟩ ∧
      ∀ other, other ≠ ctx.slot .persistent (ownerKey tokenId) → next other = store other := by
  have cap : table.size < 2^31 := by omega
  have decodedBefore := typed_key_before_owner_alloc table tokenId cap
  have decodedAfter := typed_key_after_owner_alloc table tokenId owner cap
  have read : Storage.getContractData ctx store .persistent (ownerKey tokenId) =
      .ok ⟨.address owner, entrySource⟩ := by
    rw [Storage.get_contract_data_spec, readable]
    simp [Storage.valueAt, existing]
  obtain ⟨next, renewed, atOwner, others⟩ :=
    owner_renew_exec ctx time store tokenId ⟨.address owner, entrySource⟩ old readable existing live
  let before : Frame := ⟨store, table.push (keyObject tokenId), []⟩
  let afterRead := { before with objects := before.objects.push (ownerObject owner) }
  refine ⟨?_, next, ?_, atOwner, others⟩
  · change storageHost ctx time ⟨"l", "1", 0⟩
      #[.i64 (keyWire table), .i64 (GuestStorage.encodeDurability .persistent)] memory before = _
    exact GuestStorage.typed_get_wire_ok ctx time GuestInt256.decode GuestVector.readEntry
      (fun objects entry => GuestInt256.encode objects entry.value) before memory
      .persistent decodedBefore read (typed_owner_value table owner room tokenId entrySource)
  · exact GuestStorage.typed_extend_wire_ok ctx time GuestInt256.decode GuestVector.readEntry
      (fun objects entry => GuestInt256.encode objects entry.value) afterRead memory
      .persistent 501120 518400 decodedAfter renewed

/-- The TTL helper can encode the owner key again after reading it. The new
    vector handle still identifies the same slot and leaves prior handles intact. -/
theorem owner_renew_with_fresh_key
    (ctx : GuestLedger.StorageContext) (time : Storage.LedgerTime) (store : GuestLedger.FrameStore)
    (table : GuestObjects.Table) (memory : Option MemoryState) (start tokenId : BitVec 32)
    (entry : GuestObjects.VectorEntry) (old : UInt32)
    (room : table.size < 2^31)
    (words : GuestValueMemory.readWords memory start.toNat 2 =
      .ok [ownerSymbolWire, SorobanLean.Host.Value.fromU32 tokenId])
    (readable : Storage.enforce ctx (ctx.slot .persistent (ownerKey tokenId)) .readOnly = .ok ())
    (existing : store (ctx.slot .persistent (ownerKey tokenId)) = some ⟨entry, some old⟩)
    (live : time.sequence.toNat ≤ old.toNat) :
    let keyed := table.push (keyObject tokenId)
    let before : Frame := ⟨store, keyed, []⟩
    GuestVector.invoke ⟨"v", "g", 0⟩
      #[.i64 (SorobanLean.Host.Value.fromU32 start), .i64 (SorobanLean.Host.Value.fromU32 2)]
      memory table = ⟨.ok (some (.i64 (keyWire table))), memory, keyed⟩ ∧
    (∀ i, i < table.size → keyed[i]? = table[i]?) ∧
    ∃ next,
      storageHost ctx time ⟨"l", "7", 0⟩
        #[.i64 (keyWire table), .i64 1, .i64 (SorobanLean.Host.Value.fromU32 501120),
          .i64 (SorobanLean.Host.Value.fromU32 518400)] memory before =
        ⟨.ok (some (.i64 SorobanLean.Host.Value.fromVoid)), memory, { before with store := next }⟩ ∧
      next (ctx.slot .persistent (ownerKey tokenId)) =
        some ⟨entry, some (ownerRenewedDeadline time old)⟩ ∧
      ∀ other, other ≠ ctx.slot .persistent (ownerKey tokenId) → next other = store other := by
  obtain ⟨next, renewed, atOwner, others⟩ :=
    owner_renew_exec ctx time store tokenId entry old readable existing live
  refine ⟨owner_key_vector_from_memory table memory start tokenId room words,
    ?_, next, ?_, atOwner, others⟩
  · intro i prior
    rw [Array.getElem?_push_lt prior, Array.getElem?_eq_getElem prior]
  · exact GuestStorage.typed_extend_wire_ok ctx time GuestInt256.decode GuestVector.readEntry
      (fun objects value => GuestInt256.encode objects value.value)
      ⟨store, table.push (keyObject tokenId), []⟩ memory .persistent 501120 518400
      (typed_key_before_owner_alloc table tokenId room) renewed

end LendingSupply.OwnerStorage
