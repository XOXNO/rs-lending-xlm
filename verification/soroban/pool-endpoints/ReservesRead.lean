import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingVerification.PoolReservesRead

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev frame := @ReceiptSubtraction.frame

structure StoredMarketState where
  borrowIndex : BitVec 128
  borrowed : BitVec 128
  cash : BitVec 128
  lastTimestamp : BitVec 64
  revenue : BitVec 128
  supplied : BitVec 128
  supplyIndex : BitVec 128

private def StoredMarketState.fields (market : StoredMarketState) : List (RuntimeVal × RuntimeVal) :=
  [(.symbol "borrow_index".toUTF8, .int128 .signed market.borrowIndex),
    (.symbol "borrowed".toUTF8, .int128 .signed market.borrowed),
    (.symbol "cash".toUTF8, .int128 .signed market.cash),
    (.symbol "last_timestamp".toUTF8, .u64 market.lastTimestamp),
    (.symbol "revenue".toUTF8, .int128 .signed market.revenue),
    (.symbol "supplied".toUTF8, .int128 .signed market.supplied),
    (.symbol "supply_index".toUTF8, .int128 .signed market.supplyIndex)]

def StoredMarketState.encode (market : StoredMarketState) : RuntimeVal := .map market.fields

private def stateKey (market : RuntimeVal) : RuntimeVal :=
  .vector [.symbol "State".toUTF8, market]

private def storageGet : Import := ⟨"l", "1", 1⟩

private def storageGetType : FuncType := ⟨#[.i64, .i64], some .i64⟩

private def readCode : List Instr := [.localGet 1, .const (.i64 1), .call 10, .localSet 1]

private def definedBody (wasm : Module) (index : Nat) : Option (List Instr) := do
  guard (wasm.imports.size ≤ index)
  return (← wasm.functions[index - wasm.imports.size]?).body

private def presentCode (wasm : Module) : Option (List Instr) := do
  let code ← definedBody wasm 48
  let outer ← code.findSome? fun
    | .block none inner => some inner
    | _ => none
  let .localGet 3 :: .call 44 :: .localTee 1 :: .const (.i64 1) :: .call 98 ::
      .ite none admitted [] :: _ := outer | none
  return admitted

private def exportCallsRead (wasm : Module) : Bool :=
  (wasm.exports.find? (fun e => e.name == "get_reserves" && e.kind == .func)).any fun e =>
    (definedBody wasm e.index).any fun code => code.any fun
      | .call 48 => true
      | _ => false

def checked (wasm : Module) : Bool :=
  decide (10 < wasm.imports.size ∧ wasm.imports[10]? = some storageGet ∧
    (VM.functionType wasm 10).toOption = some storageGetType ∧
    wasm.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0) = true) &&
  exportCallsRead wasm &&
  (presentCode wasm).any (ReceiptSubtraction.checksPrefix readCode)

private theorem checked_read {wasm : Module} (shape : checked wasm = true) :
    10 < wasm.imports.size ∧ wasm.imports[10]? = some storageGet ∧
    VM.functionType wasm 10 = .ok storageGetType ∧
    (wasm.exports.any (fun e => e.name == "memory" && e.kind == .memory && e.index == 0)) = true ∧
    ∃ rest, presentCode wasm = some (readCode ++ rest) := by
  obtain ⟨abi, located⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨imported, atIndex, signature, memory⟩ :=
    of_decide_eq_true (Bool.and_eq_true_iff.mp abi).1
  have typed : VM.functionType wasm 10 = .ok storageGetType := by
    cases actual : VM.functionType wasm 10 <;> simp_all [Except.toOption]
  refine ⟨imported, atIndex, typed, memory, ?_⟩
  cases code : presentCode wasm with
  | none => simp [code] at located
  | some instructions =>
    have accepted : ReceiptSubtraction.checksPrefix readCode instructions = true := by
      simpa [code] using located
    obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix accepted
    exact ⟨rest, rfl⟩

-- The pinned validated get handler is internal to Soroban Lean. Unfold it
-- locally to check the persistent read's decoded-key validation.
open Lean Elab Tactic in
local macro "unfold_get_dispatch" : tactic => do
  let moduleName := `SorobanLean.Host.GuestStorage
  let privateName := Name.num (`_private ++ moduleName) 0 ++ moduleName
  let id := fun name => mkIdent (Name.str privateName name)
  let op := id "operation"
  let invoke := id "invokeOperation"
  let exec := id "execute"
  let validate := id "validateLedgerKey"
  `(tactic| unfold GuestStorage.invokeStorageValidated $op $invoke $exec $validate)

private def storedObject (record : StoredMarketState) : GuestObjects.Object :=
  .map (record.fields.map fun (key, value) => (⟨key, none⟩, ⟨value, none⟩))

private def readState (state : GuestLedger.State) (record : StoredMarketState) : GuestLedger.State :=
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  { state with
    store
    contractTtl := GuestExecutableStorage.projectReferences store state.contractTtl
    objects := state.objects.push (storedObject record) }

private theorem read_reply
    (pool : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState)
    (market : RuntimeVal) (keyWire : BitVec 64) (record : StoredMarketState)
    (visible : pool.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (decoded : GuestInt256.decode state.objects keyWire = .ok (stateKey market))
    (admitted : GuestLedger.admissibleStorageKey (stateKey market) = true)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent (stateKey market)) .readOnly = .ok ())
    (present : state.store (ctx.storage.slot .persistent (stateKey market)) =
      some ⟨⟨record.encode, source⟩, expires⟩)
    (room : state.objects.size < 2^31) :
    let wire := GuestObjects.reference state.objects.size 76
    let updated := readState state record
    LinkedLedger.contractFrameHost 28 pool ctx nested storageGet #[.i64 keyWire, .i64 1#64] memory state =
      ⟨.ok (some (.i64 wire)), memory, updated⟩ ∧
    GuestInt256.decode updated.objects wire = .ok record.encode := by
  dsimp only
  let wire := GuestObjects.reference state.objects.size 76
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  let slot := ctx.storage.slot .persistent (stateKey market)
  let entry : GuestObjects.VectorEntry := ⟨record.encode, source⟩
  have found : store slot = some ⟨entry, expires⟩ :=
    (GuestExecutableStorage.storage_projection_ordinary _ _ slot rfl).trans present
  have get : Storage.getContractData ctx.storage store .persistent (stateKey market) = .ok entry := by
    rw [Storage.get_contract_data_spec, readable, Storage.valueAt]
    have atKey : store (ctx.storage.slot .persistent (stateKey market)) = some ⟨entry, expires⟩ := found
    rw [atKey]
    rfl
  have valid : GuestInt256.validateDecodedValue record.encode = .ok () := by
    let cmp := fun a b => (.ok (ValueOrder.compareValues a b) : Except Trap Ordering)
    have order : MapModel.fromSorted cmp record.fields = .ok record.fields := by
      apply (MapModel.from_sorted_spec _ _ _).2
      refine ⟨by change 7 < 2^32; decide, ?_, rfl⟩
      simp [StoredMarketState.fields, MapModel.AdjacentSorted, MapModel.KeyLt, cmp,
        ValueOrder.compareValues_symbol]
      decide
    change (do
      let _ ← (MapModel.fromSorted cmp record.fields).mapError GuestObjects.mapError
      pure ()) = _
    rw [order]
    rfl
  have marshal : GuestLedger.returnStoredValue state.objects .persistent entry =
      .ok (wire, (readState state record).objects) := by
    rw [GuestLedger.return_ledger_value _ _ _ (by decide)]
    change (do
      GuestInt256.validateDecodedValue record.encode
      GuestObjects.alloc state.objects (storedObject record)) = _
    simp [valid, GuestObjects.alloc, room, GuestObjects.Object.tag, storedObject, readState,
      Bind.bind, Except.bind, wire]
  let frameState : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨store, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode
      GuestVector.readEntry GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation
      storageGet #[.i64 keyWire, .i64 1#64] memory frameState =
      ⟨.ok (some (.i64 wire)), memory, {frameState with objects := (readState state record).objects}⟩ := by
    dsimp only [storageGet]
    unfold_get_dispatch
    have durable : GuestStorage.decodeDurability 1#64 = .ok .persistent := rfl
    simp only [frameState, decoded, durable, admitted, get, marshal, Bind.bind, Except.bind,
      Except.mapError, Pure.pure, Except.pure]
    rfl
  constructor
  · have signedRequest : state.signedAuthorization.bind (fun _ =>
        GuestAuth.decodeRequest state.objects storageGet #[.i64 keyWire, .i64 1#64]) = none := by
      cases state.signedAuthorization <;> rfl
    rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ visible rfl rfl
      (.inr (by decide)) rfl signedRequest]
    have route : GuestLedger.route storageGet = some .storage := rfl
    rw [GuestLedger.invoke, route]
    dsimp only
    rw [show (⟨_, _, _⟩ : GuestStorage.WireState _ _ _ _) = frameState by rfl]
    rw [show GuestExecutableStorage.validation ctx.ttlContext state.contractTtl _ = validation by rfl]
    rw [reply]
    rfl
  · have decodedObject : GuestObjects.lookup (readState state record).objects wire =
        .ok (storedObject record) := by
      change GuestObjects.lookup (state.objects.push (storedObject record))
        (GuestObjects.reference state.objects.size 76) = _
      rw [GuestObjects.lookup_reference _ _ _ room]
      simp [storedObject, GuestObjects.Object.tag]
    unfold GuestInt256.decode
    rw [show Value.rawTag wire = 76 from GuestObjects.rawTag_reference _ _]
    change (GuestObjects.readMap (readState state record).objects wire).map RuntimeVal.map = _
    unfold GuestObjects.readMap GuestObjects.mapEntries
    rw [decodedObject]
    simp [storedObject, StoredMarketState.encode, List.map_map, Function.comp_def,
      Bind.bind, Except.bind, Except.map, Pure.pure, Except.pure]

/-- At the start of the loaded present-market branch, read the exact typed
PoolStateRaw record and leave its map handle in the guest local. Only the
object table and the read-side reference projection can change here. -/
theorem loaded_reserves_read_present {bytes : ByteArray} (pool : Contract.Loaded bytes 28)
    (shape : checked pool.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (market : RuntimeVal) (keyWire : BitVec 64)
    (record : StoredMarketState) (rest : List Instr)
    (branch : presentCode pool.core = some (readCode ++ rest))
    (code : state.frame.code = readCode ++ rest)
    (stack : state.frame.stack = [])
    (keyLocal : state.frame.locals[1]? = some (.i64 keyWire))
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok (stateKey market))
    (admitted : GuestLedger.admissibleStorageKey (stateKey market) = true)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .persistent (stateKey market)) .readOnly = .ok ())
    (present : state.host.store (ctx.storage.slot .persistent (stateKey market)) =
      some ⟨⟨record.encode, source⟩, expires⟩)
    (room : state.host.objects.size < 2^31) :
    let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
    let wire := GuestObjects.reference state.host.objects.size 76
    let next := readState state.host record
    presentCode pool.core = some (readCode ++ rest) ∧
    GuestInt256.decode next.objects wire = .ok record.encode ∧
    VM.Advances (VM.step pool.core linkedHost limits) state
      (frame { state with «host» := next } (state.frame.locals.setIfInBounds 1 (.i64 wire)) rest []) := by
  dsimp only
  let linkedHost := LinkedLedger.contractFrameHost 28 pool.core ctx nested
  let step := VM.step pool.core linkedHost limits
  let wire := GuestObjects.reference state.host.objects.size 76
  let next := readState state.host record
  let before := frame state state.frame.locals (readCode ++ rest) []
  obtain ⟨imported, atIndex, signature, memory, _⟩ := checked_read shape
  obtain ⟨reply, value⟩ := read_reply pool.core ctx nested state.host state.inst.memory
    market keyWire record memory decoded admitted readable present room
  let afterGet := Instr.const (.i64 1#64) :: .call 10 :: .localSet 1 :: rest
  have getLocal : step before =
      .next (frame state state.frame.locals afterGet [.i64 keyWire]) := by
    have h := VM.local_get_step pool.core linkedHost limits (frame state state.frame.locals [] [])
      afterGet 1
    simpa [step, before, ReceiptSubtraction.frame, readCode, afterGet, keyLocal] using h
  let pending := frame state state.frame.locals (.call 10 :: .localSet 1 :: rest)
    [.i64 1#64, .i64 keyWire]
  let received := frame { state with «host» := next } state.frame.locals (.localSet 1 :: rest) [.i64 wire]
  have called : step pending = .next received := by
    have h := VM.call_import_step pool.core linkedHost limits pending (.localSet 1 :: rest)
      10 storageGetType storageGet imported atIndex signature
    simpa [step, pending, received, ReceiptSubtraction.frame, storageGetType, linkedHost, next,
      wire, SorobanLean.Wasm.Value.type, reply] using h
  have stored : step received = .next
      (frame { state with «host» := next } (state.frame.locals.setIfInBounds 1 (.i64 wire)) rest []) := by
    have h := VM.local_write_step pool.core linkedHost limits received rest 1 false
    simpa [step, received, ReceiptSubtraction.frame, keyLocal, SorobanLean.Wasm.Value.type] using h
  have actual : before = state := by simp only [before, ReceiptSubtraction.frame, ← code, ← stack]
  exact ⟨branch, value, actual ▸ .next getLocal (.next rfl (.next called (.next stored .refl)))⟩

end LendingVerification.PoolReservesRead

#audit_soroban_theorem LendingVerification.PoolReservesRead.loaded_reserves_read_present

open SorobanLean.Wasm in
def main : List String → IO Unit
  | [path] => do
    let .ok pool := Contract.load (← IO.FS.readBinFile path) 28
      | throw (IO.userError "invalid Pool Wasm")
    unless LendingVerification.PoolReservesRead.checked pool.core do
      throw (IO.userError "Pool reserve live-state read changed")
    IO.println "Pool reserve active state read uses the checked persistent l.1 path."
  | _ => throw (IO.userError "expected Pool Wasm path")
