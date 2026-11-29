import ReservesRead
import ReservesUnpack
import ReservesMarshal

namespace LendingVerification.PoolReservesTypedUnpack

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open LendingVerification.PoolReservesRead (StoredMarketState)
open LendingVerification.PoolReservesUnpack (descriptorTable fieldEntries orderedFields unpackArgs)
open LendingVerification.PoolReservesMarshal (MarketWord marshal_market_words)

private def fieldWord (record : StoredMarketState) (index : Fin 7) : MarketWord :=
  match index.val with
  | 0 => .amount record.borrowIndex
  | 1 => .amount record.borrowed
  | 2 => .amount record.cash
  | 3 => .timestamp record.lastTimestamp
  | 4 => .amount record.revenue
  | 5 => .amount record.supplied
  | _ => .amount record.supplyIndex

private def typedFields (record : StoredMarketState) : List MarketWord :=
  [fieldWord record 0, fieldWord record 1, fieldWord record 2, fieldWord record 3,
    fieldWord record 4, fieldWord record 5, fieldWord record 6]

private def vectorEntry (record : StoredMarketState) (index : Fin 7) : GuestObjects.VectorEntry :=
  (fieldWord record index).entry

private theorem decoded_at (table : GuestObjects.Table) (wires : List (BitVec 64))
    (values : List RuntimeVal) (index : Nat) (value : RuntimeVal)
    (decoded : wires.mapM (GuestInt256.decode table) = .ok values)
    (atIndex : values[index]? = some value) :
    ∃ wire, wires[index]? = some wire ∧ GuestInt256.decode table wire = .ok value := by
  induction wires generalizing values index with
  | nil =>
    have empty : values = [] := (Except.ok.inj decoded).symm
    simp [empty] at atIndex
  | cons first tail ih =>
    cases observed : GuestInt256.decode table first with
    | error fault =>
      simp [List.mapM_cons, observed, Bind.bind, Except.bind] at decoded
    | ok firstValue =>
      cases remaining : tail.mapM (GuestInt256.decode table) with
      | error fault =>
        simp [List.mapM_cons, observed, remaining, Bind.bind, Except.bind] at decoded
      | ok remainingValues =>
        have content : firstValue :: remainingValues = values := by
          simpa [List.mapM_cons, observed, remaining, Bind.bind, Except.bind, Except.map, Pure.pure, Except.pure] using decoded
        subst values
        cases index with
        | zero => simp at atIndex; exact ⟨first, rfl, atIndex ▸ observed⟩
        | succ index =>
          obtain ⟨wire, atWire, roundtrip⟩ := ih remainingValues index remaining atIndex
          exact ⟨wire, atWire, roundtrip⟩

private theorem decoded_lengths (table : GuestObjects.Table) (wires : List (BitVec 64))
    (values : List RuntimeVal) (decoded : wires.mapM (GuestInt256.decode table) = .ok values) :
    wires.length = values.length := by
  induction wires generalizing values with
  | nil =>
    have empty : values = [] := (Except.ok.inj decoded).symm
    simp [empty]
  | cons first tail ih =>
    cases observed : GuestInt256.decode table first with
    | error fault =>
      simp [List.mapM_cons, observed, Bind.bind, Except.bind] at decoded
    | ok firstValue =>
      cases remaining : tail.mapM (GuestInt256.decode table) with
      | error fault =>
        simp [List.mapM_cons, observed, remaining, Bind.bind, Except.bind] at decoded
      | ok remainingValues =>
        have ordered : firstValue :: remainingValues = values := by
          simpa [List.mapM_cons, observed, remaining, Bind.bind, Except.bind, Except.map,
            Pure.pure, Except.pure] using decoded
        subst values
        simp [ih remainingValues remaining]

private theorem encoded_word_at (words : List (BitVec 64)) (index byte : Nat) (wire : BitVec 64)
    (selected : words[index]? = some wire) (inside : byte < 8) :
    (GuestValueMemory.encodeWords words)[8 * index + byte]? =
      (Memory.disassembleLE wire.toNat 8)[byte]? := by
  induction words generalizing index with
  | nil => simp at selected
  | cons before following ih =>
    cases index with
    | zero =>
      simp at selected
      subst wire
      simp only [Nat.mul_zero, Nat.zero_add, GuestValueMemory.encodeWords, List.flatMap_cons]
      rw [List.getElem?_append_left (by simpa using inside)]
    | succ index =>
      simp only [List.getElem?_cons_succ] at selected
      simp only [GuestValueMemory.encodeWords, List.flatMap_cons]
      have beforeBytes : (Memory.disassembleLE before.toNat 8).length = 8 := by simp
      rw [List.getElem?_append_right (by rw [beforeBytes]; omega), beforeBytes,
        show 8 * (index + 1) + byte - 8 = 8 * index + byte by omega]
      exact ih index selected

private theorem load_written_word (memory : MemoryState) (destination : BitVec 32)
    (words : List (BitVec 64)) (index : Nat) (offset : BitVec 32) (wire : BitVec 64)
    (selected : words[index]? = some wire) (aligned : offset.toNat = 8 * index)
    (range : destination.toNat + 8 * words.length ≤ memory.bytes.size) :
    Memory.loadU 64 8 (GuestValueMemory.writeWords memory destination.toNat words).bytes
      destination offset = .ok wire := by
  let start := destination.toNat
  let written := GuestValueMemory.writeWords memory start words
  let packed := GuestValueMemory.encodeWords words
  have fits : index < words.length :=
    List.getElem?_eq_some_iff.mp selected |>.1
  have whole : start + packed.length ≤ memory.bytes.size := by simpa [packed, start] using range
  have inside : start + 8 * index + 8 ≤ written.bytes.size := by
    rw [GuestValueMemory.write_words_size]
    omega
  have bytes : Memory.readBytes written.bytes (start + 8 * index) 8 =
      Memory.disassembleLE wire.toNat 8 := by
    apply List.ext_getElem?
    intro byte
    by_cases valid : byte < 8
    · rw [Memory.readBytes_get inside valid]
      change (Memory.writeBytes memory.bytes start packed)[start + 8 * index + byte]? = _
      rw [show start + 8 * index + byte = start + (8 * index + byte) by omega]
      have bound : 8 * index + byte < packed.length := by simp [packed]; omega
      rw [Memory.writeBytes_inside _ _ whole bound]
      exact encoded_word_at words index byte wire selected valid
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length inside]; omega),
        List.getElem?_eq_none (by simp; omega)]
  have assembled : Memory.assembleLE (Memory.readBytes written.bytes (start + 8 * index) 8) = wire.toNat := by
    rw [bytes, Memory.assemble_disassemble]
    apply Nat.mod_eq_of_lt
    exact wire.isLt
  simp only [Memory.loadU, Memory.load, Memory.effectiveAddress, aligned]
  change Except.map (BitVec.setWidth 64) (if start + 8 * index + 8 ≤ written.bytes.size then
      Except.ok (BitVec.ofNat 64 (Memory.assembleLE (Memory.readBytes written.bytes (start + 8 * index) 8)))
    else Except.error Memory.Trap.outOfBounds) = _
  rw [ite_eq_left inside, assembled]
  simp [Except.map]

/-- The map read from the active state carries these seven canonical numeric
fields. The checked sparse unpack writes all of their exact wires, and the
third wire decodes to the stored cash across both representations. -/
theorem loaded_typed_state_unpack {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : PoolReservesUnpack.checked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (memory : MemoryState)
    (record : StoredMarketState) (destination : BitVec 32) (wire : BitVec 64)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call 39 :: rest)
    (stack : state.frame.stack = (unpackArgs wire destination).toList.reverse ++ tail)
    (memoryFound : state.inst.memory = some memory)
    (typedMap : GuestObjects.mapEntries state.host.objects wire =
      .ok (fieldEntries (vectorEntry record)))
    (descriptors : descriptorTable memory)
    (writable : GuestValueMemory.checkRange (some memory) destination.toNat 7 = .ok memory)
    (room : state.host.objects.size + 7 ≤ 2^31) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    ∃ words updated cashWire,
      VM.step pool.core linkedHost limits state =
        .next (ReceiptSubtraction.frame
          { state with
            «host» := { state.host with objects := updated }
            inst := { state.inst with
              memory := some (GuestValueMemory.writeWords memory destination.toNat words) } }
          state.frame.locals rest (.i64 Value.fromVoid :: tail)) ∧
      words.mapM (GuestInt256.decode updated) = .ok (typedFields record |>.map MarketWord.value) ∧
      words[2]? = some cashWire ∧
      GuestInt256.decode updated cashWire = .ok (.int128 .signed record.cash) ∧
      Memory.loadU 64 8 (GuestValueMemory.writeWords memory destination.toNat words).bytes destination 16 =
        .ok cashWire := by
  dsimp only
  have capacity : state.host.objects.size + (typedFields record).length ≤ 2^31 := room
  obtain ⟨words, updated, marshalled, _, _, decoded⟩ :=
    marshal_market_words state.host.objects (typedFields record) capacity
  have canonical : (typedFields record).map MarketWord.entry = orderedFields (vectorEntry record) := rfl
  have unpacked := PoolReservesUnpack.loaded_sparse_unpack_step pool shape ctx nested limits state memory
    destination wire (vectorEntry record) words updated rest tail code stack memoryFound typedMap descriptors
    writable (canonical ▸ marshalled)
  have cashIndex : ((typedFields record).map MarketWord.value)[2]? =
      some (.int128 .signed record.cash) := rfl
  obtain ⟨cashWire, exactWire, exactCash⟩ := decoded_at updated words _ 2 _ decoded cashIndex
  have count : words.length = 7 := decoded_lengths updated words _ decoded
  have range : destination.toNat + 8 * words.length ≤ memory.bytes.size := by
    rw [count]
    by_cases fits : destination.toNat + 8 * 7 < 2^32
    · by_cases inMemory : destination.toNat + 8 * 7 ≤ memory.bytes.size
      · exact inMemory
      · rw [GuestValueMemory.range_out_of_bounds _ _ _ fits (Nat.lt_of_not_ge inMemory)] at writable
        contradiction
    · rw [GuestValueMemory.range_overflow _ _ _ (Nat.le_of_not_gt fits)] at writable
      contradiction
  exact ⟨words, updated, cashWire, unpacked, decoded, exactWire, exactCash,
    load_written_word memory destination words 2 16 cashWire exactWire rfl range⟩

end LendingVerification.PoolReservesTypedUnpack

#audit_soroban_theorem LendingVerification.PoolReservesTypedUnpack.loaded_typed_state_unpack
