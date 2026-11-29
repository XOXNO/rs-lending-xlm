import PauseSymbol
import ReservesRead
import SorobanLean.ProofAudit

namespace LendingVerification.PoolMarketCommit

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame
open PoolReservesRead (StoredMarketState)

def stateKey (market : RuntimeVal) : RuntimeVal :=
  .vector [.symbol "State".toUTF8, market]

private def putImport : Import := ⟨"l", "_", 5⟩
private def putType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩
private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) := do
  guard (wasm.imports.size ≤ index)
  return (← wasm.functions[index - wasm.imports.size]?).body

private def putOperands : List Instr :=
  [.localGet 3, .memory (.load .i64 8 false 3 40), .const (.i64 1#64), .call 11, .drop]

private def afterPut : List Instr :=
  [.localGet 3, .const (.i32 48), .numeric (.bin .i32 .add), .globalSet 0]

/-- f52 calls the persistent write after f44 creates the market key and
f100 encodes the market data. Its checked suffix begins after the f100 tag check. -/
def marketPutSite (wasm : Module) : Option (List Instr) := do
  let code ← bodyAt wasm 52
  let .call 44 ← code[17]? | none
  let .call 100 ← code[22]? | none
  let .ite none [.unreachable] [] ← code[27]? | none
  return code.drop 28

def putSiteChecked (wasm : Module) : Bool :=
  decide (11 < wasm.imports.size ∧ wasm.imports[11]? = some putImport ∧
    (VM.functionType wasm 11).toOption = some putType ∧
    wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true) &&
  (marketPutSite wasm).any (LendingController.PauseSymbol.codeMatches 20 (putOperands ++ afterPut))

private def visibleStore (state : GuestLedger.State) : GuestLedger.FrameStore :=
  GuestExecutableStorage.projectStorage state.contractTtl state.store

private def marketSlot (ctx : GuestLedger.Context) (market : RuntimeVal) :=
  ctx.storage.slot .persistent (stateKey market)

private theorem linked_put_market (wasm : Module) (ctx : GuestLedger.Context) (child : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (market : RuntimeVal) (record : StoredMarketState)
    (keyWire valueWire : Word)
    (exported : wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (keyDecoded : GuestInt256.decode state.objects keyWire = .ok (stateKey market))
    (admitted : GuestLedger.admissibleStorageKey (stateKey market) = true)
    (valueDecoded : GuestInt256.decode state.objects valueWire = .ok record.encode)
    (writable : Storage.enforce ctx.storage (marketSlot ctx market) .readWrite = .ok ()) :
    ∃ next, LinkedLedger.contractFrameHost 28 wasm ctx child putImport #[.i64 keyWire, .i64 valueWire, .i64 1#64]
        memory state = ⟨.ok (some (.i64 Value.fromVoid)), memory, next⟩ ∧
      Storage.valueAt next.store (marketSlot ctx market) = some ⟨record.encode, some valueWire⟩ ∧
      Storage.ttlAt next.store (marketSlot ctx market) =
        (state.store (marketSlot ctx market)).elim (some ctx.storage.persistentMinLiveUntil)
          Storage.Entry.liveUntilLedger ∧
      (∀ other, other ≠ marketSlot ctx market → next.store other = visibleStore state other) ∧
      (∀ other, other ≠ marketSlot ctx market → GuestExecutableStorage.refOfSlot other = none →
        next.store other = state.store other) ∧
      next.objects = state.objects ∧ next.auth = state.auth ∧
      next.events = state.events ∧ next.classic = state.classic := by
  let stored : GuestObjects.VectorEntry := ⟨record.encode, some valueWire⟩
  let deadline := (visibleStore state (marketSlot ctx market)).elim (some ctx.storage.persistentMinLiveUntil)
      Storage.Entry.liveUntilLedger
  let newStore := Storage.updateSlot (visibleStore state) (marketSlot ctx market) (some ⟨stored, deadline⟩)
  have write : Storage.putContractData ctx.storage (visibleStore state) .persistent (stateKey market) stored =
      .ok newStore := by
    change Storage.enforce ctx.storage (ctx.storage.slot .persistent (stateKey market)) .readWrite = .ok () at writable
    rw [Storage.put_contract_data_spec, writable]
    rfl
  have decoded : GuestVector.readEntry state.objects valueWire = .ok stored := by
    simp [GuestVector.readEntry, valueDecoded, stored, Bind.bind, Except.bind,
      Except.mapError, Pure.pure, Except.pure]
  let wireState : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨visibleStore state, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl
    GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation putImport
      #[.i64 keyWire, .i64 valueWire, .i64 1#64] memory wireState =
        ⟨.ok (some (.i64 Value.fromVoid)), memory, {wireState with store := newStore}⟩ := by
    exact GuestStorage.validated_typed_put_wire_ok ctx.storage ctx.time GuestInt256.decode
      GuestVector.readEntry GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey
      validation wireState memory .persistent 5 keyDecoded decoded rfl admitted write
  let next := {state with
    store := newStore
    contractTtl := GuestExecutableStorage.projectReferences newStore state.contractTtl}
  have routed : GuestLedger.route putImport = some .storage := rfl
  have invoke : GuestLedger.invoke ctx putImport #[.i64 keyWire, .i64 valueWire, .i64 1#64] memory state =
      ⟨.ok (some (.i64 Value.fromVoid)), memory, next⟩ := by
    unfold GuestLedger.invoke
    simp only [routed]
    dsimp only [wireState, visibleStore, validation] at reply
    rw [reply]
  have ordinary : state.signedAuthorization.bind (fun _ => GuestAuth.decodeRequest
      state.objects putImport #[.i64 keyWire, .i64 valueWire, .i64 1#64]) = none := by
    cases state.signedAuthorization <;> rfl
  have linked : LinkedLedger.contractFrameHost 28 wasm ctx child putImport
      #[.i64 keyWire, .i64 valueWire, .i64 1#64] memory state =
        ⟨.ok (some (.i64 Value.fromVoid)), memory, next⟩ := by
    rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ exported rfl rfl
      (Or.inr (by decide)) rfl ordinary, invoke]
  have effects := Storage.put_contract_data_effect ctx.storage (visibleStore state) newStore
    .persistent (stateKey market) stored write
  have unprojected : visibleStore state (marketSlot ctx market) = state.store (marketSlot ctx market) :=
    GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl
  have ttl : Storage.ttlAt newStore (marketSlot ctx market) = deadline := effects.2.1
  have originalDeadline : deadline =
      (state.store (marketSlot ctx market)).elim (some ctx.storage.persistentMinLiveUntil)
        Storage.Entry.liveUntilLedger := by
    unfold deadline
    rw [unprojected]
  exact ⟨next, linked, effects.1, ttl.trans originalDeadline, effects.2.2,
    fun other distinct ordinaryKey => (effects.2.2 other distinct).trans
      (GuestExecutableStorage.storage_projection_ordinary _ _ _ ordinaryKey), rfl, rfl, rfl, rfl⟩

set_option maxHeartbeats 1000000 in
/-- The actual f52 suffix reads the prepared PoolStateRaw wire, writes the
selected persistent State slot, and drops the Host Void. Other ordinary
storage, object table, auth, events and classic balances are unchanged.
The preceding key and record serializers supply the decoded operands. -/
theorem loaded_market_commit_writes_persistent_state {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : putSiteChecked artifact.core = true)
    (ctx : GuestLedger.Context) (child : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (market : RuntimeVal) (record : StoredMarketState) (scratch : BitVec 32)
    (keyWire valueWire : Word) (memory : MemoryState) (saved : List SorobanLean.Wasm.Value)
    (located : marketPutSite artifact.core = some state.frame.code)
    (base : state.frame.locals[3]? = some (.i32 scratch))
    (stack : state.frame.stack = .i64 keyWire :: saved)
    (visible : state.inst.memory = some memory)
    (valueRead : Memory.loadU 64 8 memory.bytes scratch 40 = .ok valueWire)
    (keyDecoded : GuestInt256.decode state.host.objects keyWire = .ok (stateKey market))
    (admitted : GuestLedger.admissibleStorageKey (stateKey market) = true)
    (valueDecoded : GuestInt256.decode state.host.objects valueWire = .ok record.encode)
    (writable : Storage.enforce ctx.storage (marketSlot ctx market) .readWrite = .ok ()) :
    let guestHost := LinkedLedger.contractFrameHost 28 artifact.core ctx child
    ∃ next, VM.Advances (VM.step artifact.core guestHost limits) state
        (frame {state with «host» := next} state.frame.locals afterPut saved) ∧
      Storage.valueAt next.store (marketSlot ctx market) = some ⟨record.encode, some valueWire⟩ ∧
      Storage.ttlAt next.store (marketSlot ctx market) =
        (state.host.store (marketSlot ctx market)).elim (some ctx.storage.persistentMinLiveUntil)
          Storage.Entry.liveUntilLedger ∧
      (∀ other, other ≠ marketSlot ctx market → next.store other = visibleStore state.host other) ∧
      (∀ other, other ≠ marketSlot ctx market → GuestExecutableStorage.refOfSlot other = none →
        next.store other = state.host.store other) ∧
      next.objects = state.host.objects ∧ next.auth = state.host.auth ∧
      next.events = state.host.events ∧ next.classic = state.host.classic := by
  intro guestHost
  obtain ⟨abi, body⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨inside, importFound, typed, exported⟩ := of_decide_eq_true abi
  have signature : VM.functionType artifact.core 11 = .ok putType := by
    cases found : VM.functionType artifact.core 11 <;> simp_all [Except.toOption]
  have matched : LendingController.PauseSymbol.codeMatches 20 (putOperands ++ afterPut) state.frame.code = true := by
    simpa [located] using body
  have shape := LendingController.PauseSymbol.code_matches matched
  have initial : frame state state.frame.locals (putOperands ++ afterPut) (.i64 keyWire :: saved) = state := by
    simp only [ReceiptSubtraction.frame, ← shape, ← stack]
  let readTail := .const (.i64 1#64) :: .call 11 :: .drop :: afterPut
  have get := VM.local_get_step artifact.core guestHost limits
    (frame state state.frame.locals [] (.i64 keyWire :: saved))
    (.memory (.load .i64 8 false 3 40) :: readTail) 3
  simp only [ReceiptSubtraction.frame, base] at get
  have load := ReceiptSubtraction.step_load_i64 artifact.core guestHost limits state memory scratch 40 valueWire
    (.i64 keyWire :: saved) readTail visible valueRead
  obtain ⟨next, reply, effects⟩ := linked_put_market artifact.core ctx child state.host state.inst.memory
    market record keyWire valueWire exported keyDecoded admitted valueDecoded writable
  let before := frame state state.frame.locals [] (.i64 1#64 :: .i64 valueWire :: .i64 keyWire :: saved)
  have called := VM.call_import_step artifact.core guestHost limits before (.drop :: afterPut) 11 putType
    putImport inside importFound signature
  have advancesCall : VM.step artifact.core guestHost limits
      (frame state state.frame.locals (.call 11 :: .drop :: afterPut)
        (.i64 1#64 :: .i64 valueWire :: .i64 keyWire :: saved)) =
    .next (frame {state with «host» := next} state.frame.locals (.drop :: afterPut)
      (.i64 Value.fromVoid :: saved)) := by
    have msg : guestHost putImport #[.i64 keyWire, .i64 valueWire, .i64 1#64] state.inst.memory state.host =
        ⟨.ok (some (.i64 Value.fromVoid)), state.inst.memory, next⟩ := reply
    simp [before, ReceiptSubtraction.frame, putType, SorobanLean.Wasm.Value.type] at called
    rw [msg] at called
    simpa [ReceiptSubtraction.frame, SorobanLean.Wasm.Value.type] using called
  have advances : VM.Advances (VM.step artifact.core guestHost limits)
      (frame state state.frame.locals (putOperands ++ afterPut) (.i64 keyWire :: saved))
      (frame {state with «host» := next} state.frame.locals afterPut saved) :=
    .next get (.next load (.next rfl (.next advancesCall (.next rfl .refl))))
  rw [initial] at advances
  exact ⟨next, advances, effects⟩

end LendingVerification.PoolMarketCommit

#audit_soroban_theorem LendingVerification.PoolMarketCommit.loaded_market_commit_writes_persistent_state
