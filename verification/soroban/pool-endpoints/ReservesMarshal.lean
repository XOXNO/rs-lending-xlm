import AccountIdDecoder
import SorobanLean.ProofAudit

namespace LendingVerification.PoolReservesMarshal

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

def wires_preserve_market_objects (before after : GuestObjects.Table) : Prop :=
  before.size ≤ after.size ∧ ∀ index, index < before.size → after[index]? = before[index]?

private theorem table_refl (table : GuestObjects.Table) : wires_preserve_market_objects table table :=
  ⟨Nat.le_refl _, fun _ _ => rfl⟩

private theorem table_push (table : GuestObjects.Table) (object : GuestObjects.Object) :
    wires_preserve_market_objects table (table.push object) := by
  refine ⟨by simp, ?_⟩
  intro index valid
  simp [Array.getElem?_push, Nat.ne_of_lt valid, valid]

private theorem table_trans (first middle last : GuestObjects.Table)
    (left : wires_preserve_market_objects first middle) (right : wires_preserve_market_objects middle last) : wires_preserve_market_objects first last := by
  refine ⟨Nat.le_trans left.1 right.1, ?_⟩
  intro index founded
  exact (right.2 index (Nat.lt_of_lt_of_le founded left.1)).trans (left.2 index founded)

inductive MarketWord where
  | amount (bits : BitVec 128)
  | timestamp (bits : BitVec 64)

def MarketWord.value : MarketWord → RuntimeVal
  | .amount bits => .int128 .signed bits
  | .timestamp bits => .u64 bits

def MarketWord.entry (word : MarketWord) : GuestObjects.VectorEntry := ⟨word.value, none⟩

/-- The two u64 encodings consumed by the Pool's Wasm timestamp decoder. -/
def TimestampWire (table : GuestObjects.Table) (wire bits : BitVec 64) : Prop :=
  (Integer.wrapI64 wire &&& 255 = 6 ∧ bits = wire >>> 8) ∨
    (Value.rawTag wire = 64 ∧ GuestObjects.readU64 table wire = .ok bits)

def MarketWord.wireShape (table : GuestObjects.Table) (wire : BitVec 64) : MarketWord → Prop
  | .amount _ => True
  | .timestamp bits => TimestampWire table wire bits

private theorem signed_inline_roundtrip (table : GuestObjects.Table) (bits : BitVec 128)
    (fits : -(2^55 : Int) ≤ bits.toInt ∧ bits.toInt < 2^55) :
    GuestInt256.decode table (Value.pack (bits.setWidth 56) 11) = .ok (.int128 .signed bits) := by
  unfold GuestInt256.decode
  rw [Value.rawTag_pack]
  change Except.ok (RuntimeVal.int128 .signed
    (ScalarCodec.extendSmall .signed 128 (Value.body (Value.pack (bits.setWidth 56) 11)))) = _
  rw [Value.body_pack, (ScalarCodec.signed_fits_small bits (by decide)).2 fits]

private theorem unsigned_inline_roundtrip (table : GuestObjects.Table) (bits : BitVec 64)
    (fits : bits.toNat < GuestU64.smallMaxExclusive) :
    GuestInt256.decode table (GuestU64.encodeInline bits) = .ok (.u64 bits) := by
  unfold GuestInt256.decode GuestU64.encodeInline
  rw [Value.rawTag_pack]
  change Except.ok (RuntimeVal.u64
    (ScalarCodec.extendSmall .unsigned 64 (Value.body (Value.pack (bits.setWidth 56) 6)))) = _
  rw [Value.body_pack, (ScalarCodec.unsigned_fits_small bits (by decide)).2 fits]

private theorem allocated_object_visible (table after : GuestObjects.Table)
    (object : GuestObjects.Object) (capacity : table.size < 2^31)
    (lasting : wires_preserve_market_objects (table.push object) after) :
    GuestObjects.lookup after (GuestObjects.reference table.size object.tag) = .ok object := by
  rw [GuestObjects.lookup_reference _ _ _ capacity,
    lasting.2 _ (by simp : table.size < (table.push object).size)]
  simp

private theorem signed_object_roundtrip (table after : GuestObjects.Table) (bits : BitVec 128)
    (capacity : table.size < 2^31)
    (lasting : wires_preserve_market_objects (table.push (.int128 .signed bits)) after) :
    GuestInt256.decode after (GuestObjects.reference table.size 69) = .ok (.int128 .signed bits) := by
  have found : GuestObjects.lookup after (GuestObjects.reference table.size 69#8) =
      .ok (.int128 .signed bits) :=
    allocated_object_visible table after (.int128 .signed bits) capacity lasting
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (GuestInt256.readInt128Object after .signed (GuestObjects.reference table.size 69)).map
    (RuntimeVal.int128 .signed) = _
  simp [GuestInt256.readInt128Object, ScalarCodec.int128ObjectTag, found, Bind.bind, Except.bind, Pure.pure, Except.pure, Except.map]

private theorem unsigned_object_roundtrip (table after : GuestObjects.Table) (bits : BitVec 64)
    (capacity : table.size < 2^31)
    (lasting : wires_preserve_market_objects (table.push (.scalar (.u64 bits))) after) :
    GuestInt256.decode after (GuestObjects.reference table.size 64) = .ok (.u64 bits) := by
  have found : GuestObjects.lookup after (GuestObjects.reference table.size 64#8) =
      .ok (.scalar (.u64 bits)) :=
    allocated_object_visible table after (.scalar (.u64 bits)) capacity lasting
  unfold GuestInt256.decode
  rw [GuestObjects.rawTag_reference]
  change (if Value.rawTag (GuestObjects.reference table.size 64) = 64 then
      GuestObjects.readU64 after (GuestObjects.reference table.size 64)
    else Except.error GuestObjects.unexpectedType).map RuntimeVal.u64 = _
  simp [GuestObjects.readU64, found, Bind.bind, Except.bind, Pure.pure, Except.pure, Except.map]

private theorem marshal_entry (table : GuestObjects.Table) (word : MarketWord)
    (capacity : table.size < 2^31) :
    ∃ wire next, GuestVector.returnEntry table word.entry = .ok (wire, next) ∧
      wires_preserve_market_objects table next ∧ next.size ≤ table.size + 1 ∧
      ∀ after, wires_preserve_market_objects next after →
        GuestInt256.decode after wire = .ok word.value ∧ word.wireShape after wire := by
  cases word with
  | amount bits =>
    change ∃ wire next, GuestInt256.encodeInt128 table .signed bits = .ok (wire, next) ∧ _
    rw [GuestInt256.encode_int128_spec]
    by_cases fits : -(2^55 : Int) ≤ bits.toInt ∧ bits.toInt < 2^55
    · refine ⟨Value.pack (bits.setWidth 56) 11, table, by rw [ite_eq_left fits], table_refl table,
        by omega, ?_⟩
      intro after _
      exact ⟨signed_inline_roundtrip after bits fits, trivial⟩
    · let object : GuestObjects.Object := .int128 .signed bits
      refine ⟨GuestObjects.reference table.size 69, table.push object,
        by
          rw [ite_eq_right fits]
          simp [object, GuestObjects.alloc, GuestObjects.Object.tag, capacity, ScalarCodec.int128ObjectTag],
        table_push table object, by simp, ?_⟩
      exact fun after lasting => ⟨signed_object_roundtrip table after bits capacity lasting, trivial⟩
  | timestamp bits =>
    change ∃ wire next, GuestObjects.encode table (.u64 bits) = .ok (wire, next) ∧ _
    simp only [GuestObjects.encode]
    by_cases fits : bits.toNat < GuestU64.smallMaxExclusive
    · refine ⟨GuestU64.encodeInline bits, table, by rw [ite_eq_left fits], table_refl table,
        by omega, ?_⟩
      intro after _
      exact ⟨unsigned_inline_roundtrip after bits fits,
        Or.inl (LendingVerification.AccountIdDecoder.inline_u64_wire bits fits)⟩
    · let object : GuestObjects.Object := .scalar (.u64 bits)
      refine ⟨GuestObjects.reference table.size 64, table.push object,
        by
          rw [ite_eq_right fits]
          simp [object, GuestObjects.alloc, GuestObjects.Object.tag, capacity],
        table_push table object, by simp, ?_⟩
      intro after lasting
      refine ⟨unsigned_object_roundtrip table after bits capacity lasting, Or.inr ⟨by simp, ?_⟩⟩
      have found : GuestObjects.lookup after (GuestObjects.reference table.size 64#8) = .ok object :=
        allocated_object_visible table after object capacity lasting
      simp [GuestObjects.readU64, found, object, Bind.bind, Except.bind, Pure.pure, Except.pure]

/-- Marshalling an ordered list of typed Pool numbers is total within the
relative handle bound. Each wire decodes to its exact original number in
the final object table, including objects allocated earlier in the list. -/
theorem marshal_market_words_with_shape (table : GuestObjects.Table) (fields : List MarketWord)
    (room : table.size + fields.length ≤ 2^31) :
    ∃ wires next, GuestVector.marshalEntries table (fields.map MarketWord.entry) = .ok (wires, next) ∧
      wires_preserve_market_objects table next ∧ next.size ≤ table.size + fields.length ∧
      wires.mapM (GuestInt256.decode next) = .ok (fields.map MarketWord.value) ∧
      ∀ pair ∈ wires.zip fields, pair.2.wireShape next pair.1 := by
  induction fields generalizing table with
  | nil => exact ⟨[], table, rfl, table_refl table, by simp, rfl, by simp⟩
  | cons first tail ih =>
    have capacity : table.size < 2^31 := by
      simp only [List.length_cons] at room
      omega
    obtain ⟨wire, next, encoded, extended, nextSize, reads⟩ := marshal_entry table first capacity
    have remaining : next.size + tail.length ≤ 2^31 := by
      simp only [List.length_cons] at room
      omega
    obtain ⟨wires, final, marshalled, finalExtends, finalBound, decoded, wireShapes⟩ := ih next remaining
    refine ⟨wire :: wires, final, ?_, table_trans _ _ _ extended finalExtends, ?_, ?_, ?_⟩
    · simp [GuestVector.marshalEntries, encoded, marshalled, Bind.bind, Except.bind, Pure.pure, Except.pure]
    · simp only [List.length_cons]
      omega
    · have firstDecoded := (reads final finalExtends).1
      simp [firstDecoded, decoded, Bind.bind, Except.bind, Pure.pure, Except.pure]
    · intro pair member
      simp only [List.zip_cons_cons, List.mem_cons] at member
      rcases member with rfl | member
      · exact (reads final finalExtends).2
      · exact wireShapes pair member

theorem marshal_market_words (table : GuestObjects.Table) (fields : List MarketWord)
    (room : table.size + fields.length ≤ 2^31) :
    ∃ wires next, GuestVector.marshalEntries table (fields.map MarketWord.entry) = .ok (wires, next) ∧
      wires_preserve_market_objects table next ∧ next.size ≤ table.size + fields.length ∧
      wires.mapM (GuestInt256.decode next) = .ok (fields.map MarketWord.value) := by
  obtain ⟨wires, next, marshalled, keepsObjects, size, decoded, _⟩ :=
    marshal_market_words_with_shape table fields room
  exact ⟨wires, next, marshalled, keepsObjects, size, decoded⟩

end LendingVerification.PoolReservesMarshal

#audit_soroban_theorem LendingVerification.PoolReservesMarshal.marshal_market_words

#audit_soroban_theorem LendingVerification.PoolReservesMarshal.marshal_market_words_with_shape
