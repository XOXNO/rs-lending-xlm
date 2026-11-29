import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingVerification.PoolReservesUnpack

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private def mapUnpackImport : Import := ⟨"m", "c", 15⟩

private def unpackType : FuncType := ⟨#[.i64, .i64, .i64, .i64], some .i64⟩

private def unpackAbi (wasm : Module) : Bool :=
  decide (39 < wasm.imports.size ∧ wasm.imports[39]? = some mapUnpackImport ∧
    (VM.functionType wasm 39).toOption = some unpackType ∧
    wasm.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0) = true)

private def fieldBytes : List ByteArray :=
  ["borrow_index", "borrowed", "cash", "last_timestamp", "revenue", "supplied", "supply_index"].map
    String.toUTF8

def fieldEntries (entries : Fin 7 → GuestObjects.VectorEntry) : GuestMap.Entries :=
  (fieldBytes.map fun bytes => ({ value := .symbol bytes } : GuestObjects.VectorEntry)).zip
    [entries 0, entries 1, entries 2, entries 3, entries 4, entries 5, entries 6]

def orderedFields (entries : Fin 7 → GuestObjects.VectorEntry) : List GuestObjects.VectorEntry :=
  [entries 0, entries 1, entries 2, entries 3, entries 4, entries 5, entries 6]

def descriptorTable (memory : MemoryState) : Prop :=
  SymbolCodec.scanSlices (SymbolCodec.readSliceDescriptor memory 17540) 0 7 = .ok fieldBytes

private def descriptorChecked (wasm : Module) : Bool :=
  match VM.instantiate wasm with
  | .error _ => false
  | .ok inst => inst.memory.any fun memory =>
    (SymbolCodec.scanSlices (SymbolCodec.readSliceDescriptor memory 17540) 0 7).toOption ==
      some fieldBytes

private def readerOperands : List Instr :=
  [.localGet 1, .const (.i32 17540), .const (.i32 7), .localGet 3, .const (.i32 24),
    .numeric (.bin .i32 .add), .const (.i32 7), .call 82]

private def body (wasm : Module) (index : Nat) : Option (List Instr) := do
  guard (wasm.imports.size ≤ index)
  return (← wasm.functions[index - wasm.imports.size]?).body

private def atFields (wasm : Module) : Option (List Instr) := do
  let code ← body wasm 48
  let lookup ← code.findSome? fun
    | .block none inner => some inner
    | _ => none
  let .localGet 3 :: .call 44 :: .localTee 1 :: .const (.i64 1) :: .call 98 ::
      .ite none active [] :: _ := lookup | none
  active.findSome? fun
    | .block none inner => some inner
    | _ => none

private def fieldBlockHeader : List Instr :=
  [.localGet 1, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 76),
    .numeric (.rel .i64 .ne), .brIf 0]

def checked (wasm : Module) : Bool :=
  descriptorChecked wasm &&
  (atFields wasm).any (ReceiptSubtraction.checksPrefix (fieldBlockHeader ++ readerOperands)) &&
  ((body wasm 82).any fun instructions =>
    match instructions.drop (instructions.length - 2) with
    | [.call 39, .drop] => true
    | _ => false) &&
  unpackAbi wasm

/-- The initialized release memory contains the seven ordered PoolStateRaw
field descriptors passed to the sparse map-unpack helper. -/
theorem loaded_descriptor_table {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (inst : VM.Instance)
    (initialized : VM.instantiate pool.core = .ok inst) :
    ∃ memory, inst.memory = some memory ∧ descriptorTable memory := by
  have descriptor := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp
    (Bool.and_eq_true_iff.mp shape).1).1).1
  rw [descriptorChecked, initialized] at descriptor
  cases hm : inst.memory with
  | none => simp [hm] at descriptor
  | some memory =>
    refine ⟨memory, rfl, ?_⟩
    have bytes : (SymbolCodec.scanSlices (SymbolCodec.readSliceDescriptor memory 17540) 0 7).toOption =
        some fieldBytes := by
      simpa [hm, beq_iff_eq] using descriptor
    unfold descriptorTable
    cases h : SymbolCodec.scanSlices (SymbolCodec.readSliceDescriptor memory 17540) 0 7 <;>
      simp_all [Except.toOption]

private theorem head_query (name : ByteArray) (value : GuestObjects.VectorEntry)
    (rest : GuestMap.Entries) :
    GuestMap.matchKey true name (({ value := .symbol name }, value) :: rest) =
      .ok (value, rest) := by
  rw [GuestMap.matchKey]
  change (match compare name name with
    | .eq => Except.ok (value, rest)
    | .lt => GuestMap.matchKey true name rest
    | .gt => Except.ok (⟨.void, none⟩, ({ value := .symbol name }, value) :: rest)) = _
  rw [Std.ReflOrd.compare_self]

-- The private query loop is unfolded only to extract its seven ordered
-- matches from the pinned Host. The macro emits ordinary kernel-checked simp.
open Lean Elab Tactic in
local macro "unpack_loop" : tactic => do
  let moduleName := `SorobanLean.Host.GuestMap
  let privateName := Name.num (`_private ++ moduleName) 0 ++ moduleName
  let queries : TSyntax `term := ⟨(mkIdent (Name.str privateName "matchQueries")).raw⟩
  `(tactic| simp only [GuestMap.unpackToMemory, $queries:term])

/-- Sparse unpacking requests every typed market state field in its stored
order. With adequate guest range and successful marshalling, the output
writes exactly the seven words produced by marshalling those entries. -/
theorem exact_pool_state_unpack (table updated : GuestObjects.Table)
    (memory : MemoryState) (fields : Fin 7 → GuestObjects.VectorEntry)
    (destination : BitVec 32) (words : List (BitVec 64))
    (descriptors : descriptorTable memory)
    (writable : GuestValueMemory.checkRange (some memory) destination.toNat 7 = .ok memory)
    (marshalled : GuestVector.marshalEntries table (orderedFields fields) = .ok (words, updated)) :
    GuestMap.unpackToMemory table (some memory) (fieldEntries fields) 17540 destination.toNat 7 true =
      .ok (GuestValueMemory.writeWords memory destination.toNat words, updated) := by
  have d0 := SymbolCodec.scan_slices_at _ descriptors
    (show fieldBytes[0]? = some "borrow_index".toUTF8 by rfl)
  have d1 := SymbolCodec.scan_slices_at _ descriptors
    (show fieldBytes[1]? = some "borrowed".toUTF8 by rfl)
  have d2 := SymbolCodec.scan_slices_at _ descriptors
    (show fieldBytes[2]? = some "cash".toUTF8 by rfl)
  have d3 := SymbolCodec.scan_slices_at _ descriptors
    (show fieldBytes[3]? = some "last_timestamp".toUTF8 by rfl)
  have d4 := SymbolCodec.scan_slices_at _ descriptors
    (show fieldBytes[4]? = some "revenue".toUTF8 by rfl)
  have d5 := SymbolCodec.scan_slices_at _ descriptors
    (show fieldBytes[5]? = some "supplied".toUTF8 by rfl)
  have d6 := SymbolCodec.scan_slices_at _ descriptors
    (show fieldBytes[6]? = some "supply_index".toUTF8 by rfl)
  have ord : compare "borrow_index".toUTF8 "borrowed".toUTF8 = .lt ∧
      compare "borrowed".toUTF8 "cash".toUTF8 = .lt ∧
      compare "cash".toUTF8 "last_timestamp".toUTF8 = .lt ∧
      compare "last_timestamp".toUTF8 "revenue".toUTF8 = .lt ∧
      compare "revenue".toUTF8 "supplied".toUTF8 = .lt ∧
      compare "supplied".toUTF8 "supply_index".toUTF8 = .lt := by
    simp only [← ByteArray.compare_data_data, Array.compare_eq_compare_toList]
    decide
  obtain ⟨o0, o1, o2, o3, o4, o5⟩ := ord
  simp only [Nat.zero_add] at d0 d1 d2 d3 d4 d5 d6
  unfold fieldEntries fieldBytes
  unpack_loop
  simp only [orderedFields] at marshalled
  simp only [List.map_cons, List.map_nil, List.zip_cons_cons, List.zip_nil_left,
    d0, d1, d2, d3, d4, d5, d6, o0, o1, o2, o3, o4, o5, writable,
    Bind.bind, Except.bind, Pure.pure, Except.pure, BEq.rfl, ite_true, head_query]
  simp only [Bool.true_or, ite_true, List.forIn_nil, Pure.pure, Except.pure, marshalled]

def unpackArgs (wire : BitVec 64) (destination : BitVec 32) : Array SorobanLean.Wasm.Value :=
  #[.i64 wire, .i64 (Value.fromU32 17540#32), .i64 (Value.fromU32 destination), .i64 (Value.fromU32 7#32)]

private theorem unpack_reply (pool : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : MemoryState) (destination : BitVec 32)
    (wire : BitVec 64) (fields : Fin 7 → GuestObjects.VectorEntry)
    (words : List (BitVec 64)) (updated : GuestObjects.Table)
    (visible : pool.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0) = true)
    (mapFound : GuestObjects.mapEntries state.objects wire = .ok (fieldEntries fields))
    (descriptors : descriptorTable memory)
    (writable : GuestValueMemory.checkRange (some memory) destination.toNat 7 = .ok memory)
    (marshalled : GuestVector.marshalEntries state.objects (orderedFields fields) = .ok (words, updated)) :
    LinkedLedger.contractFrameHost 28 pool ctx nested mapUnpackImport (unpackArgs wire destination)
      (some memory) state =
      ⟨.ok (some (.i64 Value.fromVoid)), some (GuestValueMemory.writeWords memory destination.toNat words),
        { state with objects := updated }⟩ := by
  have signedReq : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects mapUnpackImport (unpackArgs wire destination)) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ visible rfl rfl
    (.inl (by decide)) rfl signedReq]
  have selected : GuestMap.operation mapUnpackImport = some (.unpackToMemory true) := rfl
  have route : GuestLedger.route mapUnpackImport = some .map := rfl
  have unpacked := exact_pool_state_unpack state.objects updated memory fields destination words
    descriptors writable marshalled
  have reply : GuestMap.invoke mapUnpackImport (unpackArgs wire destination) (some memory) state.objects =
      ⟨.ok (some (.i64 Value.fromVoid)), some (GuestValueMemory.writeWords memory destination.toNat words),
        updated⟩ :=
    GuestMap.unpack_to_memory_wire _ _ _ _ _ _ _ _ _ _ _ selected mapFound unpacked
  simp only [GuestLedger.invoke, route, reply]

/-- Execute the loaded sparse unpack import once the f82 operands are on the
stack. It writes exactly the marshalled ordered fields into guest memory,
retains ledger and authorization state, and pushes Void. -/
theorem loaded_sparse_unpack_step {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (memory : MemoryState)
    (destination : BitVec 32) (wire : BitVec 64) (fields : Fin 7 → GuestObjects.VectorEntry)
    (words : List (BitVec 64)) (updated : GuestObjects.Table)
    (rest : List Instr) (tail : List SorobanLean.Wasm.Value)
    (code : state.frame.code = .call 39 :: rest)
    (stack : state.frame.stack = (unpackArgs wire destination).toList.reverse ++ tail)
    (memoryFound : state.inst.memory = some memory)
    (mapFound : GuestObjects.mapEntries state.host.objects wire = .ok (fieldEntries fields))
    (descriptors : descriptorTable memory)
    (writable : GuestValueMemory.checkRange (some memory) destination.toNat 7 = .ok memory)
    (marshalled : GuestVector.marshalEntries state.host.objects (orderedFields fields) = .ok (words, updated)) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    VM.step pool.core linkedHost limits state =
      .next (ReceiptSubtraction.frame
        { state with
          «host» := { state.host with objects := updated }
          inst := { state.inst with memory := some (GuestValueMemory.writeWords memory destination.toNat words) } }
        state.frame.locals rest (.i64 Value.fromVoid :: tail)) := by
  dsimp only
  let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
  have abi := (Bool.and_eq_true_iff.mp shape).2
  obtain ⟨index, located, signature, visible⟩ := of_decide_eq_true abi
  have typed : VM.functionType pool.core 39 = .ok unpackType := by
    cases h : VM.functionType pool.core 39 <;> simp_all [Except.toOption]
  have call := VM.call_import_step pool.core linkedHost limits state rest 39 unpackType mapUnpackImport
    index located typed
  have before : { state with frame := { state.frame with code := .call 39 :: rest } } = state := by
    simp [← code]
  rw [before, stack] at call
  let args := unpackArgs wire destination
  have pass : ((args.toList.reverse ++ tail).take unpackType.params.size).reverse.toArray = args := rfl
  have discard : (args.toList.reverse ++ tail).drop unpackType.params.size = tail := rfl
  have count : args.size = unpackType.params.size := rfl
  have types : args.map SorobanLean.Wasm.Value.type = unpackType.params := by
    simp [args, unpackArgs, unpackType, SorobanLean.Wasm.Value.type]
  rw [pass, discard] at call
  simp only [count, types, ne_eq, not_true_eq_false, ite_false, linkedHost] at call
  have reply := unpack_reply pool.core ctx nested state.host memory destination wire fields words updated
    visible mapFound descriptors writable marshalled
  rw [memoryFound, reply] at call
  exact call

end LendingVerification.PoolReservesUnpack

#audit_soroban_theorem LendingVerification.PoolReservesUnpack.loaded_descriptor_table
#audit_soroban_theorem LendingVerification.PoolReservesUnpack.exact_pool_state_unpack
#audit_soroban_theorem LendingVerification.PoolReservesUnpack.loaded_sparse_unpack_step
