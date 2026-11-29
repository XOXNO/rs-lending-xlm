import ReceiptSubtraction
import SorobanLean.ProofAudit

namespace LendingConfig.SpokeStorage

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix frame)

abbrev Word := GuestObjects.Word

structure SpokeConfig where
  deprecated : Bool
  liquidationTarget : BitVec 128
  maxBonusThreshold : BitVec 128
  liquidationBonusFactor : BitVec 32

def spokeKey (id : BitVec 32) : RuntimeVal := .vector [.symbol "Spoke".toUTF8, .u32 id]

def SpokeConfig.encode (config : SpokeConfig) : RuntimeVal :=
  .map [
    (.symbol "hf_for_max_bonus_wad".toUTF8, .int128 .signed config.maxBonusThreshold),
    (.symbol "is_deprecated".toUTF8, .bool config.deprecated),
    (.symbol "liquidation_bonus_factor_bps".toUTF8, .u32 config.liquidationBonusFactor),
    (.symbol "liquidation_target_hf_wad".toUTF8, .int128 .signed config.liquidationTarget)]

private def putImport : Import := ⟨"l", "_", 6⟩
private def putType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) := do
  guard (wasm.imports.size ≤ index)
  return (← wasm.functions[index - wasm.imports.size]?).body

private def prepareOperands : List Instr :=
  [.globalGet 0, .const (.i32 32), .numeric (.bin .i32 .sub), .localTee 2, .globalSet 0,
    .localGet 2, .const (.i32 11), .memory (.store .i32 4 2 8),
    .localGet 2, .localGet 0, .memory (.store .i32 4 2 12),
    .localGet 2, .const (.i32 8), .numeric (.bin .i32 .add), .localTee 0, .call 68,
    .localGet 1, .call 251]

private def putCode : List Instr := [.const (.i64 1#64), .call 1, .drop]

def checked (wasm : Module) : Bool :=
  memoryExported wasm &&
    (bodyAt wasm 250).any (checksPrefix (prepareOperands ++ putCode)) &&
    decide (1 < wasm.imports.size ∧ wasm.imports[1]? = some putImport ∧
      (VM.functionType wasm 1).toOption = some putType)

private def visibleStore (state : GuestLedger.State) : GuestLedger.FrameStore :=
  GuestExecutableStorage.projectStorage state.contractTtl state.store

private def slotOf (ctx : GuestLedger.Context) (id : BitVec 32) :=
  ctx.storage.slot .persistent (spokeKey id)

-- The pinned adapter exposes its validated dispatch but keeps the operation helpers private.
-- Resolve their Lean names here to unfold the same definitions during proof elaboration.
open Lean in
local macro "unfoldPut" : tactic => do
  let privateStorage := fun name =>
    mkIdent (((Name.num `_private.SorobanLean.Host.GuestStorage 0).append
      `SorobanLean.Host.GuestStorage).append name)
  `(tactic| unfold GuestStorage.invokeStorageValidated $(privateStorage `operation):ident
      $(privateStorage `invokeOperation):ident $(privateStorage `execute):ident
      $(privateStorage `validateLedgerKey):ident $(privateStorage `update):ident)

/-- The prepared, typed ordinary-key write runs through the same storage
    callback as the linked Controller. The executable-reference view may
    project reference entries, so the frame compares against that view. -/
private theorem put_spoke (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (id : BitVec 32) (config : SpokeConfig) (keyWire valueWire : Word)
    (keyDecoded : GuestInt256.decode state.objects keyWire = .ok (spokeKey id))
    (valueDecoded : GuestInt256.decode state.objects valueWire = .ok config.encode)
    (writable : Storage.enforce ctx.storage (slotOf ctx id) .readWrite = .ok ()) :
    ∃ next, GuestLedger.invoke ctx putImport #[.i64 keyWire, .i64 valueWire, .i64 1#64] memory state =
      ⟨.ok (some (.i64 Value.fromVoid)), memory, next⟩ ∧
      Storage.valueAt next.store (slotOf ctx id) = some ⟨config.encode, some valueWire⟩ ∧
      Storage.ttlAt next.store (slotOf ctx id) =
        (state.store (slotOf ctx id)).elim (some ctx.storage.persistentMinLiveUntil)
          Storage.Entry.liveUntilLedger ∧
      (∀ other, other ≠ slotOf ctx id → next.store other = visibleStore state other) ∧
      (∀ other, other ≠ slotOf ctx id → GuestExecutableStorage.refOfSlot other = none →
        next.store other = state.store other) := by
  let stored : GuestObjects.VectorEntry := ⟨config.encode, some valueWire⟩
  let deadline := (visibleStore state (slotOf ctx id)).elim (some ctx.storage.persistentMinLiveUntil)
      Storage.Entry.liveUntilLedger
  let newStore := Storage.updateSlot (visibleStore state) (slotOf ctx id) (some ⟨stored, deadline⟩)
  have write : Storage.putContractData ctx.storage (visibleStore state) .persistent (spokeKey id) stored =
      .ok newStore := by
    change Storage.enforce ctx.storage (ctx.storage.slot .persistent (spokeKey id)) .readWrite = .ok () at writable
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
    unfoldPut
    have valid : validation.put .persistent (spokeKey id) stored = .ok () := rfl
    have allowed : GuestLedger.admissibleStorageKey (spokeKey id) = true := rfl
    have persist : GuestStorage.decodeDurability 1#64 = .ok .persistent := rfl
    simp [putImport, wireState, keyDecoded, decoded, persist, valid, allowed,
      write, Bind.bind, Except.bind, Except.mapError, Except.map]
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
  have effects := Storage.put_contract_data_effect ctx.storage (visibleStore state) newStore
    .persistent (spokeKey id) stored write
  have ordinary : visibleStore state (slotOf ctx id) = state.store (slotOf ctx id) :=
    GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl
  have ttl : Storage.ttlAt newStore (slotOf ctx id) = deadline := effects.2.1
  have originalDeadline : deadline =
      (state.store (slotOf ctx id)).elim (some ctx.storage.persistentMinLiveUntil)
        Storage.Entry.liveUntilLedger := by
    unfold deadline
    rw [ordinary]
  exact ⟨next, invoke, effects.1, ttl.trans originalDeadline, effects.2.2,
    fun other distinct ordinaryKey => (effects.2.2 other distinct).trans
      (GuestExecutableStorage.storage_projection_ordinary _ _ _ ordinaryKey)⟩

/-- After helpers 68 and 251 have produced the prepared operands, the release's
    f250 pushes persistent durability, runs l/_, and drops Void. The only
    ordinary contract-data slot it writes is the selected [Spoke, id] slot. -/
theorem loaded_spoke_write {bytes : ByteArray} (controller : Contract.Loaded bytes protocol)
    (shape : checked controller.core = true)
    (ctx : GuestLedger.Context) (children : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (id : BitVec 32) (config : SpokeConfig)
    (keyWire valueWire : Word)
    (keyDecoded : GuestInt256.decode state.host.objects keyWire = .ok (spokeKey id))
    (valueDecoded : GuestInt256.decode state.host.objects valueWire = .ok config.encode)
    (writable : Storage.enforce ctx.storage (slotOf ctx id) .readWrite = .ok ()) :
    let dispatch := LinkedLedger.contractFrameHost protocol controller.core ctx children
    ∃ rest next, bodyAt controller.core 250 = some (prepareOperands ++ putCode ++ rest) ∧
      VM.Advances (VM.step controller.core dispatch limits)
        (frame state state.frame.locals (putCode ++ rest) [.i64 valueWire, .i64 keyWire])
        (frame {state with «host» := next} state.frame.locals rest) ∧
      Storage.valueAt next.store (slotOf ctx id) = some ⟨config.encode, some valueWire⟩ ∧
      Storage.ttlAt next.store (slotOf ctx id) =
        (state.host.store (slotOf ctx id)).elim (some ctx.storage.persistentMinLiveUntil)
          Storage.Entry.liveUntilLedger ∧
      (∀ other, other ≠ slotOf ctx id → next.store other = visibleStore state.host other) ∧
      (∀ other, other ≠ slotOf ctx id → GuestExecutableStorage.refOfSlot other = none →
        next.store other = state.host.store other) := by
  dsimp only
  obtain ⟨checkedBody, checkedImport⟩ := Bool.and_eq_true_iff.mp shape
  obtain ⟨visible, prefixChecked⟩ := Bool.and_eq_true_iff.mp checkedBody
  obtain ⟨inside, imported, signature⟩ := of_decide_eq_true checkedImport
  have sig : VM.functionType controller.core 1 = .ok putType := by
    cases found : VM.functionType controller.core 1 <;> simp_all [Except.toOption]
  have site : ∃ rest, bodyAt controller.core 250 = some (prepareOperands ++ putCode ++ rest) := by
    cases found : bodyAt controller.core 250 with
    | none => simp [found] at prefixChecked
    | some code =>
      have prefixMatch : checksPrefix (prepareOperands ++ putCode) code = true := by
        simpa [found] using prefixChecked
      obtain ⟨rest, formed⟩ := checked_has_prefix prefixMatch
      exact ⟨rest, congrArg some formed⟩
  obtain ⟨rest, site⟩ := site
  obtain ⟨next, reply, effect⟩ := put_spoke ctx state.host state.inst.memory id config keyWire valueWire
    keyDecoded valueDecoded writable
  refine ⟨rest, next, site, ?_, effect⟩
  let dispatch := LinkedLedger.contractFrameHost protocol controller.core ctx children
  let before := frame state state.frame.locals [] [.i64 1#64, .i64 valueWire, .i64 keyWire]
  have throughHost : dispatch putImport #[.i64 keyWire, .i64 valueWire, .i64 1#64]
      state.inst.memory state.host = ⟨.ok (some (.i64 Value.fromVoid)), state.inst.memory, next⟩ := by
    have ordinary : state.host.signedAuthorization.bind (fun _ => GuestAuth.decodeRequest
        state.host.objects putImport #[.i64 keyWire, .i64 valueWire, .i64 1#64]) = none := by
      cases state.host.signedAuthorization <;> rfl
    dsimp only [dispatch]
    rw [LinkedLedger.contractFrameHost_ledger _ _ _ _ _ _ _ _ visible rfl rfl
      (Or.inr (by decide)) rfl ordinary, reply]
  have called := VM.call_import_step controller.core dispatch limits before (.drop :: rest) 1 putType
    putImport inside imported sig
  have advancesCall : VM.step controller.core dispatch limits
      (frame state state.frame.locals (.call 1 :: .drop :: rest)
        [.i64 1#64, .i64 valueWire, .i64 keyWire]) =
    .next (frame {state with «host» := next} state.frame.locals (.drop :: rest)
      [.i64 Value.fromVoid]) := by
    simpa [before, frame, putType, SorobanLean.Wasm.Value.type, throughHost] using called
  exact .next rfl (.next advancesCall (.next rfl .refl))

end LendingConfig.SpokeStorage

#audit_soroban_theorem LendingConfig.SpokeStorage.loaded_spoke_write

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [path] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile path
  let .ok artifact := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingConfig.SpokeStorage.checked artifact.core do
    throw (IO.userError "Controller Spoke write differs from the checked release")
  IO.println "Controller f250 persistent Spoke write matches."
