import PauseKeyBuilder

namespace LendingController.AppVersionRead

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PauseSymbol (steps_advance)
open PauseKeyBuilder (alloc16 release16 atGlobal)

def key : RuntimeVal := .vector [.symbol "AppVersion".toUTF8]

private abbrev W := SorobanLean.Wasm.Value
private abbrev frame := @ReceiptSubtraction.frame
private def i32 (bits : BitVec 32) : Instr := .const (.i32 bits)
private def i64 (bits : BitVec 64) : Instr := .const (.i64 bits)
private def load32 (offset : BitVec 32) : Instr := .memory (.load .i32 4 false 2 offset)
private def store32 (offset : BitVec 32) : Instr := .memory (.store .i32 4 2 offset)
private def loadU32As64 (offset : BitVec 32) : Instr := .memory (.load .i64 4 false 2 offset)

private def afterTag : List Instr :=
  [.localGet 2, i64 32, .numeric (.bin .i64 .shrU), .numeric .wrapI64, .localSet 3, i32 1]

private def validateTag : List Instr :=
  [.localTee 2, i64 255, .numeric (.bin .i64 .and), i64 4, .numeric (.rel .i64 .ne), .brIf 1] ++ afterTag

private def onPresent : List Instr := [.localGet 2, i64 2, .call 0] ++ validateTag
private def afterValue : List Instr :=
  [.localSet 1, .localGet 0, .localGet 3, store32 4, .localGet 0, .localGet 1, store32 0, .ret]
private def chooseValue : List Instr := .ite (some .i32) onPresent [i32 0] :: afterValue
private def afterKey : List Instr := [.localTee 2, i64 2, .call 69] ++ chooseValue
private def readerBody : List Instr := [.block none ([.localGet 1, .call 68] ++ afterKey), .unreachable]
private def readerType : FuncType := ⟨#[.i32, .i32], none⟩

private def afterRestore : List Instr :=
  [i64 32, .numeric (.bin .i64 .shl), i64 4, .numeric (.bin .i64 .or), i64 4294967300,
    .localGet 1, i32 1, .numeric (.bin .i32 .and), .select]
private def afterReader : List Instr :=
  [.localGet 0, load32 8, .localSet 1, .localGet 0, loadU32As64 12] ++ release16 0 ++ afterRestore
private def getterBody : List Instr :=
  alloc16 0 ++ [.localGet 0, i32 8, .numeric (.bin .i32 .add), i32 16776, .call 70] ++ afterReader
private def getterType : FuncType := ⟨#[], some .i64⟩

private def presenceType : FuncType := ⟨#[.i64, .i64], some .i32⟩
private def presence : List Instr := [.localGet 0, .localGet 1, .call 42, i64 1, .numeric (.rel .i64 .eq)]
private def storageType : FuncType := ⟨#[.i64, .i64], some .i64⟩

def controllerAppVersionReadChecked (wasm : Module) : Bool :=
  PauseStorage.controllerPauseImportsChecked wasm &&
  (wasm.exports.find? fun entry => entry.name == "get_app_version" && entry.kind == .func).any
    (fun entry => entry.index == 377) &&
  PauseKeyBuilder.functionChecked wasm 377 getterType #[(2, .i32), (1, .i64)] getterBody &&
  PauseKeyBuilder.functionChecked wasm 70 readerType #[(1, .i64), (1, .i32)] readerBody &&
  PauseKeyBuilder.functionChecked wasm 69 presenceType #[] presence

private theorem correct_storage_type {wasm : Module} {index : Nat}
    (shape : (VM.functionType wasm index).toOption = some storageType) :
    VM.functionType wasm index = .ok storageType := by
  cases result : VM.functionType wasm index <;> simp_all [Except.toOption]

private theorem projected_instance_slot (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    (PauseStorage.afterRead state).store (ctx.storage.slot .instance key) = state.store (ctx.storage.slot .instance key) :=
  GuestExecutableStorage.storage_projection_ordinary state.contractTtl state.store (ctx.storage.slot .instance key) rfl

private theorem instance_version_has (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (keyWire : BitVec 64)
    (decoded : GuestInt256.decode state.objects keyWire = .ok key) (present : Bool)
    (isPresent : (state.store (ctx.storage.slot .instance key)).isSome = present) :
    GuestLedger.invoke ctx PauseStorage.hasImport #[.i64 keyWire, .i64 2] memory state =
      ⟨.ok (some (.i64 (Value.fromBool present))), memory, PauseStorage.afterRead state⟩ := by
  let projected := GuestExecutableStorage.projectStorage state.contractTtl state.store
  have stable : projected (ctx.storage.slot .instance key) = state.store (ctx.storage.slot .instance key) :=
    projected_instance_slot ctx state
  have read : Storage.hasContractData ctx.storage projected .instance key = .ok present := by
    rw [Storage.has_contract_data_spec, show Storage.enforce ctx.storage (ctx.storage.slot .instance key) .readOnly =
      .ok () from rfl, Storage.valueAt, stable]
    cases found : state.store (ctx.storage.slot .instance key) <;> simp [found] at isPresent ⊢ <;> simp [← isPresent, Except.map]
  let wireState : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨projected, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation PauseStorage.hasImport
      #[.i64 keyWire, .i64 2] memory wireState =
      ⟨.ok (some (.i64 (Value.fromBool present))), memory, wireState⟩ := by
    exact GuestStorage.typed_has_wire_ok ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      (fun table value => GuestLedger.returnStoredValue table .instance value)
      wireState memory .instance decoded read
  have routed : GuestLedger.route PauseStorage.hasImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  dsimp only [validation, wireState, projected] at reply
  dsimp only
  rw [reply]
  rfl

/-- The canonical stored u32 has an inline Soroban ABI word. -/
def CanonicalVersionSource (version : BitVec 32) (source : Option (BitVec 64)) : Prop :=
  source = none ∨ source = some (Value.fromU32 version)

private theorem instance_version_get (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (keyWire : BitVec 64) (version : BitVec 32)
    (source : Option (BitVec 64)) (deadline : Option UInt32)
    (canonical : CanonicalVersionSource version source)
    (decoded : GuestInt256.decode state.objects keyWire = .ok key)
    (stored : state.store (ctx.storage.slot .instance key) = some ⟨⟨.u32 version, source⟩, deadline⟩) :
    GuestLedger.invoke ctx PauseStorage.getImport #[.i64 keyWire, .i64 2] memory state =
      ⟨.ok (some (.i64 (Value.fromU32 version))), memory, PauseStorage.afterRead state⟩ := by
  let projected := GuestExecutableStorage.projectStorage state.contractTtl state.store
  have stable : projected (ctx.storage.slot .instance key) = state.store (ctx.storage.slot .instance key) :=
    projected_instance_slot ctx state
  have read : Storage.getContractData ctx.storage projected .instance key = .ok ⟨.u32 version, source⟩ := by
    rw [Storage.get_contract_data_spec, show Storage.enforce ctx.storage (ctx.storage.slot .instance key) .readOnly =
      .ok () from rfl, Storage.valueAt, stable, stored]
    rfl
  have encoded : GuestLedger.returnStoredValue state.objects .instance ⟨.u32 version, source⟩ =
      .ok (Value.fromU32 version, state.objects) := by
    rcases canonical with rfl | rfl
    · rfl
    · simp [GuestLedger.return_instance_value, GuestVector.returnEntry, Value.fromU32,
        show Value.Tag.u32Val.isObject = false by decide]
  let wireState : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨projected, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation PauseStorage.getImport
      #[.i64 keyWire, .i64 2] memory wireState =
      ⟨.ok (some (.i64 (Value.fromU32 version))), memory, wireState⟩ := by
    exact GuestStorage.typed_get_wire_ok ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      (fun table value => GuestLedger.returnStoredValue table .instance value)
      wireState memory .instance decoded read encoded
  have routed : GuestLedger.route PauseStorage.getImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  dsimp only [validation, wireState, projected] at reply
  dsimp only
  rw [reply]
  rfl

private theorem instance_app_version_get_encoded (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (keyWire : BitVec 64) (entry : GuestObjects.VectorEntry)
    (deadline : Option UInt32) (wire : BitVec 64) (objects : GuestObjects.Table)
    (decoded : GuestInt256.decode state.objects keyWire = .ok key)
    (stored : state.store (ctx.storage.slot .instance key) = some ⟨entry, deadline⟩)
    (encoded : GuestLedger.returnStoredValue state.objects .instance entry = .ok (wire, objects)) :
    GuestLedger.invoke ctx PauseStorage.getImport #[.i64 keyWire, .i64 2] memory state =
      ⟨.ok (some (.i64 wire)), memory, {PauseStorage.afterRead state with objects}⟩ := by
  let projected := GuestExecutableStorage.projectStorage state.contractTtl state.store
  have stable : projected (ctx.storage.slot .instance key) = state.store (ctx.storage.slot .instance key) :=
    projected_instance_slot ctx state
  have read : Storage.getContractData ctx.storage projected .instance key = .ok entry := by
    rw [Storage.get_contract_data_spec, Storage.enforce_instance, Storage.valueAt, stable, stored]
    rfl
  let wireState : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨projected, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation PauseStorage.getImport
      #[.i64 keyWire, .i64 2] memory wireState =
      ⟨.ok (some (.i64 wire)), memory, {wireState with objects}⟩ :=
    GuestStorage.typed_get_wire_ok ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      (fun table value => GuestLedger.returnStoredValue table .instance value) wireState memory .instance decoded read encoded
  have routed : GuestLedger.route PauseStorage.getImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  dsimp only [validation, wireState, projected] at reply
  dsimp only
  rw [reply]
  rfl

/-- The reader immediately after its key builder returns to the checked f70 body. -/
def versionReaderAfterKey (state : VM.State σ) (destination : BitVec 32) (wire : BitVec 64) : VM.State σ :=
  {state with frame := {
    result := none
    locals := #[.i32 destination, .i32 16776, .i64 0, .i32 0]
    code := afterKey
    stack := [.i64 wire]
    labels := [⟨.block, none, [], [.unreachable]⟩]}}

private def versionRecord (state : VM.State σ) (destination version status : BitVec 32)
    (word : BitVec 64) : VM.State σ :=
  {state with frame := {
    result := none
    locals := #[.i32 destination, .i32 16776, .i64 word, .i32 version]
    code := afterValue
    stack := [.i32 status]
    labels := [⟨.block, none, [], [.unreachable]⟩]}}

private theorem from_u32_tag (version : BitVec 32) : (Value.fromU32 version &&& 255) = 4 := by
  change (Value.packFields version 0 4 &&& ((0#56) ++ (255#8))) = (0#56) ++ (4#8)
  unfold Value.packFields Value.pack
  rw [BitVec.and_append]
  simp

private theorem from_u32_shift (version : BitVec 32) :
    (Value.fromU32 version >>> 32).setWidth 32 = version := by
  apply BitVec.eq_of_toNat_eq
  rw [BitVec.toNat_setWidth, BitVec.toNat_ushiftRight, Value.fromU32_nat, Nat.shiftRight_eq_div_pow]
  omega

private def versionReaderAfterPresence (state : VM.State GuestLedger.State) (destination : BitVec 32)
    (wire : BitVec 64) (present : Bool) : VM.State GuestLedger.State :=
  frame {versionReaderAfterKey state destination wire with «host» := PauseStorage.afterRead state.host}
    #[.i32 destination, .i32 16776, .i64 wire, .i32 0] chooseValue [.i32 (if present then 1 else 0)]

private theorem loaded_app_version_reader_after_presence {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerAppVersionReadChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (destination : BitVec 32) (wire : BitVec 64)
    (decoded : GuestInt256.decode state.host.objects wire = .ok key) (present : Bool)
    (isPresent : (state.host.store (ctx.storage.slot .instance key)).isSome = present)
    (capacity : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    VM.Advances (VM.step artifact.core callback limits) (versionReaderAfterKey state destination wire)
      (versionReaderAfterPresence state destination wire present) := by
  intro callback
  let flag : BitVec 32 := if present then 1 else 0
  let step := VM.step artifact.core callback limits
  simp only [controllerAppVersionReadChecked, Bool.and_eq_true] at checked
  have imports := checked.1.1.1.1
  obtain ⟨memoryVisible, _, _, _, hasAvailable, hasFound, hasSignature⟩ :=
    of_decide_eq_true imports
  obtain ⟨function, defined, typed, found, layout, code⟩ := PauseKeyBuilder.checked_function checked.2
  let before := versionReaderAfterKey state destination wire
  let locals : Array W := #[.i32 destination, .i32 16776, .i64 wire, .i32 0]
  let atPresence := frame before locals (.call 69 :: chooseValue) [.i64 2, .i64 wire]
  have first : VM.Advances step before atPresence := steps_advance (count := 2) rfl
  let saved := (frame before locals chooseValue).frame
  let presenceState := {before with
    frame := {result := some .i32, locals := #[.i64 wire, .i64 (2#64)], code := presence}
    callers := saved :: state.callers}
  have entersPresence : step atPresence = .next presenceState := by
    have called := VM.call_defined_step artifact.core callback limits atPresence chooseValue
      69 presenceType function defined found typed
    simp [step, atPresence, presenceState, before, saved, versionReaderAfterKey,
      ReceiptSubtraction.frame, presenceType, layout, code, SorobanLean.Wasm.Value.type, Nat.not_lt.mpr capacity] at called ⊢
    exact called
  let afterHas := [i64 1, .numeric (.rel .i64 .eq)]
  let atHas := frame presenceState presenceState.frame.locals (.call 42 :: afterHas) [.i64 2, .i64 wire]
  have args : VM.Advances step presenceState atHas := steps_advance (count := 2) rfl
  let hasBase := {presenceState with «host» := PauseStorage.afterRead state.host}
  let hasResult := frame hasBase presenceState.frame.locals afterHas [.i64 (Value.fromBool present)]
  have linkedHas := LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested PauseStorage.hasImport
    #[.i64 wire, .i64 (2#64)] state.inst.memory state.host memoryVisible rfl rfl (.inr (by decide)) rfl
    (by cases state.host.signedAuthorization <;> rfl)
  have hasReply : callback PauseStorage.hasImport #[.i64 wire, .i64 (2#64)] state.inst.memory state.host =
      ⟨.ok (some (.i64 (Value.fromBool present))), state.inst.memory, PauseStorage.afterRead state.host⟩ :=
    linkedHas.trans (instance_version_has ctx state.host state.inst.memory wire decoded present isPresent)
  have callsHas : step atHas = .next hasResult := by
    have called := VM.call_import_step artifact.core callback limits atHas afterHas 42 storageType PauseStorage.hasImport
      hasAvailable hasFound (correct_storage_type hasSignature)
    simp [step, atHas, hasResult, hasBase, presenceState, before, versionReaderAfterKey, saved,
      ReceiptSubtraction.frame, storageType, SorobanLean.Wasm.Value.type, hasReply] at called ⊢
    exact called
  let branch := versionReaderAfterPresence state destination wire present
  let result := frame hasBase presenceState.frame.locals [] [.i32 flag]
  have comparison : Integer.evalRel .eq (Value.fromBool present) (1#64) = flag := by
    cases present <;> decide
  let evaluated := frame hasBase presenceState.frame.locals []
    [.i32 (Integer.evalRel .eq (Value.fromBool present) (1#64))]
  have computes : VM.Advances step hasResult result := by
    rw [show result = evaluated by simp only [evaluated, result, comparison]]
    exact steps_advance (count := 2) rfl
  have returnFlag : step result = .next branch := by
    have ended := VM.end_function_step artifact.core callback limits result rfl
    simp [step, result, branch, versionReaderAfterPresence, hasBase, presenceState, saved, before, versionReaderAfterKey,
      ReceiptSubtraction.frame, SorobanLean.Wasm.Value.type] at ended ⊢
    exact ended
  have evaluates := computes.trans (.next returnFlag .refl)
  exact first.trans (.next entersPresence (args.trans (.next callsHas evaluates)))

/-- From the decoded AppVersion key continuation, the released reader uses
    the linked instance storage imports. A stored u32 becomes the exact
    payload and flag 1. A missing slot produces zero and flag 0. The trace
    preserves the guest object table, authorization, and prior events. -/
theorem loaded_app_version_reader_reaches_record {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (checked : controllerAppVersionReadChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (destination : BitVec 32) (wire : BitVec 64)
    (decoded : GuestInt256.decode state.host.objects wire = .ok key)
    (value : Option (BitVec 32)) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (canonical : ∀ version, value = some version → CanonicalVersionSource version source)
    (stored : state.host.store (ctx.storage.slot .instance key) =
      value.map (fun version => ⟨⟨.u32 version, source⟩, deadline⟩))
    (capacity : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let finalHost := if value.isSome then PauseStorage.afterRead (PauseStorage.afterRead state.host)
      else PauseStorage.afterRead state.host
    let flag : BitVec 32 := if value.isSome then 1 else 0
    let word := (value.map Value.fromU32).getD wire
    VM.Advances (VM.step artifact.core callback limits) (versionReaderAfterKey state destination wire)
      (versionRecord {state with «host» := finalHost} destination (value.getD 0) flag word) := by
  intro callback finalHost flag word
  let step := VM.step artifact.core callback limits
  let before := versionReaderAfterKey state destination wire
  let locals : Array W := #[.i32 destination, .i32 16776, .i64 wire, .i32 0]
  let readBase := {before with «host» := PauseStorage.afterRead state.host}
  let branch := versionReaderAfterPresence state destination wire value.isSome
  have isPresent : (state.host.store (ctx.storage.slot .instance key)).isSome = value.isSome := by
    rw [stored]
    cases value <;> rfl
  have beforeBranch : VM.Advances step before branch :=
    loaded_app_version_reader_after_presence artifact checked ctx nested limits state destination wire decoded
      value.isSome isPresent capacity
  simp only [controllerAppVersionReadChecked, Bool.and_eq_true] at checked
  obtain ⟨memoryVisible, getAvailable, getFound, getSignature, _, _, _⟩ := of_decide_eq_true checked.1.1.1.1
  refine beforeBranch.trans ?_
  cases value with
  | none => exact steps_advance (count := 3) rfl
  | some version =>
    let getCode := validateTag
    let afterChoice := {readBase with frame := {readBase.frame with labels :=
      ⟨.block, some .i32, [], afterValue⟩ :: readBase.frame.labels}}
    let atGet := frame afterChoice locals (.call 0 :: getCode) [.i64 2, .i64 wire]
    have toGet : VM.Advances step branch atGet := steps_advance (count := 3) rfl
    let resultBase := {afterChoice with «host» := PauseStorage.afterRead readBase.host}
    let got := frame resultBase locals getCode [.i64 (Value.fromU32 version)]
    have storedVersion : readBase.host.store (ctx.storage.slot .instance key) =
        some ⟨⟨.u32 version, source⟩, deadline⟩ := by
      change (PauseStorage.afterRead state.host).store (ctx.storage.slot .instance key) = _
      rw [projected_instance_slot ctx state.host]
      exact stored
    have linkedGet := LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested PauseStorage.getImport
      #[.i64 wire, .i64 (2#64)] state.inst.memory readBase.host memoryVisible rfl rfl (.inr (by decide)) rfl
      (by cases readBase.host.signedAuthorization <;> rfl)
    have getReply : callback PauseStorage.getImport #[.i64 wire, .i64 (2#64)] state.inst.memory readBase.host =
        ⟨.ok (some (.i64 (Value.fromU32 version))), state.inst.memory, PauseStorage.afterRead readBase.host⟩ :=
      linkedGet.trans (instance_version_get ctx readBase.host state.inst.memory wire version source deadline
        (canonical version rfl) decoded storedVersion)
    have callsGet : step atGet = .next got := by
      have called := VM.call_import_step artifact.core callback limits atGet getCode 0 storageType PauseStorage.getImport
        getAvailable getFound (correct_storage_type getSignature)
      simp [step, atGet, got, resultBase, afterChoice, readBase, before, versionReaderAfterKey,
        ReceiptSubtraction.frame, storageType, SorobanLean.Wasm.Value.type, getReply] at called ⊢
      exact called
    let tagLocals : Array W := #[.i32 destination, .i32 16776, .i64 (Value.fromU32 version), .i32 0]
    let atCompare := frame resultBase tagLocals (i64 4 :: .numeric (.rel .i64 .ne) :: .brIf 1 :: afterTag)
      [.i64 (Value.fromU32 version &&& 255)]
    have mask : VM.Advances step got atCompare := steps_advance (count := 3) rfl
    let selected := frame resultBase tagLocals [.localSet 3, i32 1]
      [.i32 ((Value.fromU32 version >>> 32).setWidth 32)]
    have pass : VM.Advances step atCompare selected := by
      rw [show atCompare = frame resultBase tagLocals
        (i64 4 :: .numeric (.rel .i64 .ne) :: .brIf 1 :: afterTag) [.i64 4] by
          simp only [atCompare, from_u32_tag]]
      exact steps_advance (count := 7) rfl
    have ready : VM.Advances step selected
        (versionRecord {state with «host» := finalHost} destination ((some version).getD 0) flag word) := by
      rw [show selected = frame resultBase tagLocals [.localSet 3, i32 1] [.i32 version] by
        simp only [selected, from_u32_shift]]
      exact steps_advance (count := 3) rfl
    exact toGet.trans (.next callsGet (mask.trans (pass.trans ready)))

/-- The actual non-U32 tag exits the reader block and traps at `unreachable`.
    The admitted marshaling premise establishes that `get` itself succeeds, so
    an earlier Host storage or encoding failure cannot be mistaken for this trap. -/
theorem loaded_app_version_reader_rejects_wrong_tag {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerAppVersionReadChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (destination : BitVec 32) (keyWire : BitVec 64)
    (decoded : GuestInt256.decode state.host.objects keyWire = .ok key)
    (entry : GuestObjects.VectorEntry) (deadline : Option UInt32)
    (stored : state.host.store (ctx.storage.slot .instance key) = some ⟨entry, deadline⟩)
    (wire : BitVec 64) (objects : GuestObjects.Table)
    (encoded : GuestLedger.returnStoredValue state.host.objects .instance entry = .ok (wire, objects))
    (wrongTag : wire &&& 255 ≠ 4) (capacity : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ count final,
      VM.Terminates (VM.step artifact.core callback limits) (versionReaderAfterKey state destination keyWire)
        count (.error .unreachable) final ∧
      final.host = {PauseStorage.afterRead (PauseStorage.afterRead state.host) with objects} := by
  intro callback
  let step := VM.step artifact.core callback limits
  let before := versionReaderAfterKey state destination keyWire
  let locals : Array W := #[.i32 destination, .i32 16776, .i64 keyWire, .i32 0]
  let readBase := {before with «host» := PauseStorage.afterRead state.host}
  let branch := versionReaderAfterPresence state destination keyWire true
  have present : (state.host.store (ctx.storage.slot .instance key)).isSome = true := by rw [stored]; rfl
  have afterPresence : VM.Advances step before branch :=
    loaded_app_version_reader_after_presence artifact checked ctx nested limits state destination keyWire decoded
      true present capacity
  simp only [controllerAppVersionReadChecked, Bool.and_eq_true] at checked
  obtain ⟨memoryVisible, getAvailable, getFound, getSignature, _, _, _⟩ := of_decide_eq_true checked.1.1.1.1
  let afterChoice := {readBase with frame := {readBase.frame with labels :=
    ⟨.block, some .i32, [], afterValue⟩ :: readBase.frame.labels}}
  let atGet := frame afterChoice locals (.call 0 :: validateTag) [.i64 2, .i64 keyWire]
  have toGet : VM.Advances step branch atGet := steps_advance (count := 3) rfl
  let reads := {PauseStorage.afterRead readBase.host with objects}
  let resultBase := {afterChoice with «host» := reads}
  let got := frame resultBase locals validateTag [.i64 wire]
  have storedHere : readBase.host.store (ctx.storage.slot .instance key) = some ⟨entry, deadline⟩ := by
    change (PauseStorage.afterRead state.host).store (ctx.storage.slot .instance key) = _
    rwa [projected_instance_slot ctx state.host]
  have linkedGet := LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested PauseStorage.getImport
    #[.i64 keyWire, .i64 (2#64)] state.inst.memory readBase.host memoryVisible rfl rfl (.inr (by decide)) rfl
    (by cases readBase.host.signedAuthorization <;> rfl)
  have getReply : callback PauseStorage.getImport #[.i64 keyWire, .i64 (2#64)] state.inst.memory readBase.host =
      ⟨.ok (some (.i64 wire)), state.inst.memory, reads⟩ :=
    linkedGet.trans (instance_app_version_get_encoded ctx readBase.host state.inst.memory keyWire entry deadline
      wire objects decoded storedHere encoded)
  have callsGet : step atGet = .next got := by
    have called := VM.call_import_step artifact.core callback limits atGet validateTag 0 storageType PauseStorage.getImport
      getAvailable getFound (correct_storage_type getSignature)
    simp [step, atGet, got, resultBase, afterChoice, readBase, before, versionReaderAfterKey,
      ReceiptSubtraction.frame, storageType, SorobanLean.Wasm.Value.type, getReply] at called ⊢
    exact called
  let tagLocals : Array W := #[.i32 destination, .i32 16776, .i64 wire, .i32 0]
  let atCompare := frame resultBase tagLocals (i64 4 :: .numeric (.rel .i64 .ne) :: .brIf 1 :: afterTag)
    [.i64 (wire &&& 255)]
  have mask : VM.Advances step got atCompare := steps_advance (count := 3) rfl
  let condition := frame resultBase tagLocals (.brIf 1 :: afterTag)
    [.i32 (Integer.evalRel .ne (wire &&& 255) 4)]
  have compare : VM.Advances step atCompare condition := steps_advance (count := 2) rfl
  have invalid : Integer.evalRel .ne (wire &&& 255) 4 = 1 := by
    have inequivalent : ((wire &&& 255) != (4 : BitVec 64)) = true := bne_iff_ne.mpr wrongTag
    change (BitVec.ofBool ((wire &&& 255) != (4 : BitVec 64))).setWidth 32 = 1
    rw [inequivalent]
    rfl
  let failed := {frame resultBase tagLocals [.unreachable] with frame :=
    {(frame resultBase tagLocals [.unreachable]).frame with labels := []}}
  have exits : VM.Advances step condition failed := by
    rw [show condition = frame resultBase tagLocals (.brIf 1 :: afterTag) [.i32 1] by simp only [condition, invalid]]
    exact steps_advance (count := 1) rfl
  have terminal : VM.Terminates step failed 1 (.error .unreachable) failed := .done rfl
  obtain ⟨count, trace⟩ := (afterPresence.trans (toGet.trans (.next callsGet
    (mask.trans (compare.trans exits))))).thenTerminates terminal
  exact ⟨count, failed, trace, rfl⟩

private theorem store32_fits (memory : Memory.LinearMemory) (pointer offset : BitVec 32) (word : BitVec 32)
    (fits : Memory.effectiveAddress pointer offset + 4 ≤ memory.size) :
    ∃ contents, Memory.store memory pointer offset 4 word = .ok contents := by
  unfold Memory.store
  dsimp only
  rw [ite_eq_left fits]
  exact ⟨_, rfl⟩

private theorem step_store32 (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32) (word : BitVec 32)
    (written : Memory.LinearMemory) (rest : List Instr) (visible : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes pointer offset 4 word = .ok written) :
    VM.step wasm callback limits (frame state state.frame.locals (store32 offset :: rest) [.i32 word, .i32 pointer]) =
      .next (frame {state with inst := {state.inst with memory := some {memory with bytes := written}}}
        state.frame.locals rest) := by
  let operation := MemoryOp.store .i32 4 2 offset
  have evaluated : Operands.evalMemory operation state.inst.memory [.i32 word, .i32 pointer] =
      .ok (some {memory with bytes := written}, []) := by
    rw [visible]
    change (do
      let contents ← (Memory.store memory.bytes pointer offset 4 word).mapError Trap.memory
      pure (some {memory with bytes := contents}, [])) = _
    rw [stored]
    rfl
  let before := frame state state.frame.locals (store32 offset :: rest) [.i32 word, .i32 pointer]
  let execution : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory operation state.inst.memory [.i32 word, .i32 pointer]
    return .next {state with inst := {state.inst with memory}, frame := {state.frame with code := rest, stack}}
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [evaluated]
  rfl

private theorem read_written32 {before after : Memory.LinearMemory} (pointer offset : BitVec 32)
    (word : BitVec 32) (fits : Memory.effectiveAddress pointer offset + 4 ≤ before.size)
    (stored : Memory.store before pointer offset 4 word = .ok after) :
    Memory.load after pointer offset 4 = .ok word := by
  have loaded := Memory.store_load_roundtrip before pointer offset 4 word
  rw [stored, ite_eq_left fits] at loaded
  change (Memory.load after pointer offset 4).map BitVec.toNat = _ at loaded
  have bound : word.toNat < 256^4 := word.isLt
  rw [Nat.mod_eq_of_lt bound] at loaded
  cases read : Memory.load after pointer offset 4 with
  | error trap => simp [read, Except.map] at loaded
  | ok result =>
    rw [read] at loaded
    exact congrArg Except.ok (BitVec.eq_of_toNat_eq (Except.ok.inj loaded))

private theorem load_four_preserved {before after : Memory.LinearMemory} {pointer offset : BitVec 32}
    (beforeFits : Memory.effectiveAddress pointer offset + 4 ≤ before.size)
    (afterFits : Memory.effectiveAddress pointer offset + 4 ≤ after.size)
    (stable : ∀ i, i < 4 →
      after[Memory.effectiveAddress pointer offset + i]? = before[Memory.effectiveAddress pointer offset + i]?) :
    Memory.load after pointer offset 4 = Memory.load before pointer offset 4 := by
  have slice : Memory.readBytes after (Memory.effectiveAddress pointer offset) 4 =
      Memory.readBytes before (Memory.effectiveAddress pointer offset) 4 := by
    apply List.ext_getElem?
    intro index
    by_cases within : index < 4
    · rw [Memory.readBytes_get afterFits within, Memory.readBytes_get beforeFits within, stable index within]
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length afterFits]; omega),
        List.getElem?_eq_none (by rw [Memory.readBytes_length beforeFits]; omega)]
  simp [Memory.load, beforeFits, afterFits, slice]

private theorem moved_load {memory : Memory.LinearMemory} (read old : BitVec 32) (offset oldOffset : BitVec 32)
    (eq : Memory.effectiveAddress read offset = Memory.effectiveAddress old oldOffset) :
    Memory.load memory read offset 4 = Memory.load memory old oldOffset 4 := by
  unfold Memory.load
  rw [eq]

private theorem step_load32_as64 (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (pointer offset : BitVec 32) (word : BitVec 32)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (loaded : Memory.load memory.bytes pointer offset 4 = .ok word) :
    VM.step wasm callback limits (frame state state.frame.locals (loadU32As64 offset :: rest) [.i32 pointer]) =
      .next (frame state state.frame.locals rest [.i64 (word.setWidth 64)]) := by
  let operation := MemoryOp.load .i64 4 false 2 offset
  have evaluated : Operands.evalMemory operation state.inst.memory [.i32 pointer] =
      .ok (state.inst.memory, [.i64 (word.setWidth 64)]) := by
    rw [visible]
    change (do
      let bits ← (Memory.loadU 64 4 memory.bytes pointer offset).mapError Trap.memory
      pure (some memory, [SorobanLean.Wasm.Value.i64 bits])) = _
    simp [Memory.loadU, loaded, Except.map, Except.mapError]
    rfl
  let before := frame state state.frame.locals (loadU32As64 offset :: rest) [.i32 pointer]
  let execution : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory operation state.inst.memory [.i32 pointer]
    return .next {state with inst := {state.inst with memory}, frame := {state.frame with code := rest, stack}}
  change (match execution with
    | .error trap => VM.Step.done (.error trap) before
    | .ok result => result) = _
  unfold execution
  rw [evaluated]
  cases state with
  | mk frame callers inst live => cases inst; rfl

/-- Getter continuation saved when the released export invokes f70. -/
def getterAfterRead (scratch : BitVec 32) : VM.Frame :=
  {result := some .i64, locals := #[.i32 scratch, .i32 0, .i64 0], code := afterReader}

private def rootFrame : VM.Frame := {result := some .i64}

private theorem encode_u32_word (n : BitVec 32) :
    ((n.setWidth 64 <<< 32) ||| 4) = Value.fromU32 n := by
  have layout : (4#64) = ((0#24) ++ (4#8)).setWidth 64 := rfl
  change ((n.setWidth 64 <<< 32) ||| (4#64)) = Value.fromU32 n
  rw [layout]
  change (n.setWidth 64 <<< 32 ||| ((0#24) ++ (4#8)).setWidth 64) =
    Value.packFields n 0 4
  have packed : ((n ++ ((0#24) ++ (4#8))).setWidth 64) =
      (n.setWidth 64 <<< 32) ||| ((0#24) ++ (4#8)).setWidth 64 :=
    BitVec.setWidth_append_eq_shiftLeft_setWidth_or
  rw [← packed, BitVec.setWidth_eq]
  exact @BitVec.append_assoc' 32 24 8 n (0#24) (4#8)

private theorem read_receives_getter
    {bytes : ByteArray} (artifact : Contract.Loaded bytes 28) (callback : VM.Host GuestLedger.State)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (scratch version flag : BitVec 32) (word : BitVec 64)
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (address : (scratch + 8).toNat = scratch.toNat + 8)
    (fits : scratch.toNat + 16 ≤ memory.bytes.size)
    (saved : state.callers = getterAfterRead scratch :: [rootFrame]) :
    ∃ written, (Memory.load written scratch 8 4 = .ok flag) ∧
      (Memory.load written scratch 12 4 = .ok version) ∧
      VM.Advances (VM.step artifact.core callback limits)
        (versionRecord state (scratch + 8) version flag word)
        {state with
          frame := getterAfterRead scratch
          callers := [rootFrame]
          inst := {state.inst with memory := some {memory with bytes := written}}} := by
  let step := VM.step artifact.core callback limits
  let destination := scratch + 8
  let start := versionRecord state destination version flag word
  let locals : Array W := #[.i32 destination, .i32 flag, .i64 word, .i32 version]
  let highTail : List Instr := [.localGet 0, .localGet 1, store32 0, .ret]
  let high := frame start locals (store32 4 :: highTail) [.i32 version, .i32 destination]
  have readyHigh : VM.Advances step start high := steps_advance (count := 3) rfl
  have highFits : Memory.effectiveAddress destination 4 + 4 ≤ memory.bytes.size := by
    change (scratch + 8).toNat + 4 + 4 ≤ memory.bytes.size
    omega
  obtain ⟨middle, storedHigh⟩ := store32_fits memory.bytes destination 4 version highFits
  let intermediate := {memory with bytes := middle}
  let highDone := frame {start with inst := {start.inst with memory := some intermediate}} locals highTail
  have storeHigh : step high = .next highDone :=
    step_store32 artifact.core callback limits (frame start locals []) memory destination 4 version middle
      highTail visible storedHigh
  let low := frame highDone locals [store32 0, .ret] [.i32 flag, .i32 destination]
  have readyLow : VM.Advances step highDone low := steps_advance (count := 2) rfl
  have middleSize := (Memory.store_spec storedHigh).1
  have lowFits : Memory.effectiveAddress destination 0 + 4 ≤ middle.size := by
    change (scratch + 8).toNat + 0 + 4 ≤ middle.size
    omega
  obtain ⟨written, storedLow⟩ := store32_fits middle destination 0 flag lowFits
  let finalMemory := {memory with bytes := written}
  let afterBoth := frame {highDone with inst := {highDone.inst with memory := some finalMemory}} locals [.ret]
  have storeLow : step low = .next afterBoth :=
    step_store32 artifact.core callback limits highDone intermediate destination 0 flag written [.ret] rfl storedLow
  let afterReturn := {state with
    frame := getterAfterRead scratch
    callers := [rootFrame]
    inst := {state.inst with memory := some finalMemory}}
  have returns : step afterBoth = .next afterReturn := by
    have returned := VM.return_step artifact.core callback limits afterBoth []
    have branch := VM.branch_to_function artifact.core callback limits afterBoth []
    dsimp only at returned branch
    rw [branch] at returned
    simpa [step, afterBoth, highDone, start, versionRecord, ReceiptSubtraction.frame, afterReturn, saved] using returned
  have writtenSize := (Memory.store_spec storedLow).1
  have fitHighMiddle : Memory.effectiveAddress destination 4 + 4 ≤ middle.size :=
    middleSize.symm ▸ highFits
  have fitHighFinal : Memory.effectiveAddress destination 4 + 4 ≤ written.size :=
    writtenSize.symm ▸ fitHighMiddle
  have readableHigh := read_written32 destination 4 version highFits storedHigh
  have highStill := load_four_preserved fitHighMiddle fitHighFinal (by
    intro index within
    apply (Memory.store_spec storedLow).2.2
    right
    simp [Memory.effectiveAddress])
  have readableLow := read_written32 destination 0 flag lowFits storedLow
  have flagPosition : Memory.effectiveAddress scratch 8 = Memory.effectiveAddress destination 0 := by
    change scratch.toNat + 8 = (scratch + 8).toNat + 0
    omega
  have valuePosition : Memory.effectiveAddress scratch 12 = Memory.effectiveAddress destination 4 := by
    change scratch.toNat + 12 = (scratch + 8).toNat + 4
    omega
  exact ⟨written, (moved_load scratch destination 8 0 flagPosition).trans readableLow,
    (moved_load scratch destination 12 4 valuePosition).trans (highStill.trans readableHigh),
    readyHigh.trans (.next storeHigh (readyLow.trans (.next storeLow (.next returns .refl))))⟩

/-- From the actual reader's decoded key continuation, the checked linked
    read and public getter return exactly the stored version. If the key is
    absent, the compiled fallback returns version 1. Both executions
    preserve authorization, the object table, and prior events. -/
theorem loaded_app_version_from_decoded_key {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerAppVersionReadChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (scratch : BitVec 32) (wire : BitVec 64)
    (decoded : GuestInt256.decode state.host.objects wire = .ok key)
    (value : Option (BitVec 32)) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (canonical : ∀ version, value = some version → CanonicalVersionSource version source)
    (stored : state.host.store (ctx.storage.slot .instance key) =
      value.map (fun version => ⟨⟨.u32 version, source⟩, deadline⟩))
    (memory : MemoryState) (visible : state.inst.memory = some memory)
    (address : (scratch + 8).toNat = scratch.toNat + 8)
    (fits : scratch.toNat + 16 ≤ memory.bytes.size)
    (global : Global) (globalFound : artifact.core.globals[0]? = some global) (mutable : global.mutable = true)
    (typed : global.init.type = .i32)
    (outer : state.callers = getterAfterRead scratch :: [rootFrame])
    (capacity : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ count final,
      VM.Terminates (VM.step artifact.core callback limits) (versionReaderAfterKey state (scratch + 8) wire)
        count (.ok (some (.i64 (Value.fromU32 (value.getD 1))))) final ∧
      final.host = (if value.isSome then PauseStorage.afterRead (PauseStorage.afterRead state.host)
        else PauseStorage.afterRead state.host) := by
  intro callback
  let step := VM.step artifact.core callback limits
  let finalHost := if value.isSome then PauseStorage.afterRead (PauseStorage.afterRead state.host)
    else PauseStorage.afterRead state.host
  let flag : BitVec 32 := if value.isSome then 1 else 0
  let bits := value.getD 0
  let word := (value.map Value.fromU32).getD wire
  let hostReady := {state with «host» := finalHost}
  have record := loaded_app_version_reader_reaches_record artifact checked ctx nested limits state (scratch + 8) wire
    decoded value source deadline canonical stored capacity
  obtain ⟨written, flagRead, versionRead, recordReturned⟩ :=
    read_receives_getter artifact callback limits hostReady scratch bits flag word memory visible address fits outer
  let finalMemory := {memory with bytes := written}
  let readBack := {hostReady with
    frame := getterAfterRead scratch
    callers := [rootFrame]
    inst := {hostReady.inst with memory := some finalMemory}}
  let afterFlag := [.localSet 1, .localGet 0, loadU32As64 12] ++ release16 0 ++ afterRestore
  let atFlag := frame readBack readBack.frame.locals (load32 8 :: afterFlag) [.i32 scratch]
  have pushFlag : step readBack = .next atFlag := rfl
  let flagReady := frame readBack readBack.frame.locals afterFlag [.i32 flag]
  have readFlag : step atFlag = .next flagReady := by
    have loadFlag := ReceiptSubtraction.step_load_i32 artifact.core callback limits
      (frame readBack readBack.frame.locals []) finalMemory scratch 8 4 2 flag [] afterFlag (by decide) rfl
    apply loadFlag
    unfold Memory.loadU
    rw [flagRead]
    exact rfl
  let locals : Array W := #[.i32 scratch, .i32 flag, .i64 0]
  let atVersion := frame readBack locals (loadU32As64 12 :: (release16 0 ++ afterRestore)) [.i32 scratch]
  have prepareVersion : VM.Advances step flagReady atVersion := steps_advance (count := 2) rfl
  let payload := bits.setWidth 64
  let versionReady := frame readBack locals (release16 0 ++ afterRestore) [.i64 payload]
  have readVersion : step atVersion = .next versionReady :=
    step_load32_as64 artifact.core callback limits (frame readBack locals []) finalMemory scratch 12 bits
      (release16 0 ++ afterRestore) rfl versionRead
  let atRestore := frame readBack locals (.globalSet 0 :: afterRestore) [.i32 (scratch + 16), .i64 payload]
  have calculates : VM.Advances step versionReady atRestore := steps_advance (count := 3) rfl
  let restored := atGlobal readBack (scratch + 16)
  let restoredFrame := frame restored locals afterRestore [.i64 payload]
  have restore : step atRestore = .next restoredFrame :=
    PauseKeyBuilder.stackPointerWrite artifact.core callback limits (frame readBack locals [])
      (scratch + 16) afterRestore [.i64 payload] global globalFound mutable typed
  let beforeSelect := frame restored locals
    [i64 4294967300, .localGet 1, i32 1, .numeric (.bin .i32 .and), .select] [.i64 ((payload <<< 32) ||| 4)]
  have encoded : VM.Advances step restoredFrame beforeSelect := steps_advance (count := 4) rfl
  let afterEncode := frame restored locals
    [i64 4294967300, .localGet 1, i32 1, .numeric (.bin .i32 .and), .select] [.i64 (Value.fromU32 bits)]
  have same : beforeSelect = afterEncode := by
    simp only [beforeSelect, afterEncode, payload, encode_u32_word]
  let output := Value.fromU32 (value.getD 1)
  let complete := frame restored locals [] [.i64 output]
  let cond := flag &&& (1#32)
  let atSelect := frame restored locals [.select] [.i32 cond, .i64 4294967300, .i64 (Value.fromU32 bits)]
  have pushes : VM.Advances step afterEncode atSelect := steps_advance (count := 4) rfl
  have outcome : (if cond = 0 then .i64 (4294967300#64) else .i64 (Value.fromU32 bits)) =
      SorobanLean.Wasm.Value.i64 output := by
    cases value with
    | none =>
      have zero : cond = 0 := by change (0#32) &&& (1#32) = 0; decide
      rw [ite_eq_left zero]
      rfl
    | some n =>
      have nonzero : cond ≠ 0 := by change (1#32) &&& (1#32) ≠ 0; decide
      rw [ite_eq_right nonzero]
      rfl
  have select : step atSelect = .next complete := by
    have done := VM.select_step artifact.core callback limits (frame restored locals []) [] cond
      (.i64 (Value.fromU32 bits)) (.i64 (4294967300#64)) rfl
    simp only [outcome, ReceiptSubtraction.frame] at done
    exact done
  have selected := pushes.trans (.next select .refl)
  let final := {restored with frame := {rootFrame with stack := [.i64 output]}, callers := []}
  have fromGetter : step complete = .next final := by
    have ended := VM.end_function_step artifact.core callback limits complete rfl
    simp [step, complete, restored, atGlobal, readBack, final, rootFrame,
      ReceiptSubtraction.frame, getterAfterRead, SorobanLean.Wasm.Value.type] at ended ⊢
    exact ended
  have fromRoot : step final = .done (.ok (some (.i64 output))) final := by
    have ended := VM.end_function_step artifact.core callback limits final rfl
    simp [step, final, rootFrame, SorobanLean.Wasm.Value.type] at ended ⊢
    exact ended
  have finishes : VM.Terminates step complete 2 (.ok (some (.i64 output))) final :=
    .next fromGetter (.done fromRoot)
  have throughRead : VM.Advances step (versionReaderAfterKey state (scratch + 8) wire) readBack :=
    record.trans recordReturned
  have throughFlag : VM.Advances step readBack atVersion :=
    .next pushFlag (.next readFlag prepareVersion)
  have throughRestore : VM.Advances step atVersion restoredFrame :=
    .next readVersion (calculates.trans (.next restore .refl))
  rw [same] at encoded
  obtain ⟨count, trace⟩ := (throughRead.trans (throughFlag.trans (throughRestore.trans
    (encoded.trans selected)))).thenTerminates finishes
  exact ⟨count, final, trace, rfl⟩

def getterEntry (inst : VM.Instance) (stateHost : GuestLedger.State) : VM.State GuestLedger.State :=
  {frame := {result := some .i64, locals := #[.i32 0, .i32 0, .i64 0], code := getterBody},
    callers := [rootFrame], inst, «host» := stateHost}

/-- The state passed to the real f68 call before the AppVersion key is built. -/
def getterKeyCall (start : VM.State GuestLedger.State) (scratch : BitVec 32) : VM.State GuestLedger.State :=
  {atGlobal start scratch with
    frame := {
      result := none
      locals := #[.i32 (scratch + 8), .i32 16776, .i64 0, .i32 0]
      code := .call 68 :: afterKey
      stack := [.i32 16776]
      labels := [⟨.block, none, [], [.unreachable]⟩]}
    callers := getterAfterRead scratch :: [rootFrame]}

/-- The checked public getter allocates its temporary frame and reaches the
    real f68 key-builder call with exactly the AppVersion descriptor address. -/
theorem loaded_app_version_enters_key_builder {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerAppVersionReadChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (stateHost : GuestLedger.State) (pointer : BitVec 32)
    (global : Global) (globalFound : artifact.core.globals[0]? = some global)
    (mutable : global.mutable = true) (typed : global.init.type = .i32)
    (stack : inst.globals[0]? = some (.i32 pointer)) (capacity : 4 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let scratch := pointer - 16
    let start := getterEntry inst stateHost
    VM.Advances (VM.step artifact.core callback limits) start (getterKeyCall start scratch) := by
  intro callback scratch start
  let step := VM.step artifact.core callback limits
  let allocated := atGlobal start scratch
  let locals : Array W := #[.i32 scratch, .i32 0, .i64 0]
  let prepare : List Instr := [.localGet 0, i32 8, .numeric (.bin .i32 .add), i32 16776, .call 70] ++ afterReader
  let afterAlloc := frame allocated locals prepare
  have allocates : VM.Advances step start afterAlloc := by
    have reserves := PauseKeyBuilder.alloc_stack artifact.core callback limits start 0 pointer 0 prepare
      global globalFound mutable typed stack rfl
    exact reserves
  let atCall := frame allocated locals (.call 70 :: afterReader) [.i32 16776, .i32 (scratch + 8)]
  have prepares : VM.Advances step afterAlloc atCall := steps_advance (count := 4) rfl
  let inReader : VM.State GuestLedger.State := {allocated with
    frame := {result := none, locals := #[.i32 (scratch + 8), .i32 16776, .i64 0, .i32 0], code := readerBody}
    callers := getterAfterRead scratch :: [rootFrame]}
  simp only [controllerAppVersionReadChecked, Bool.and_eq_true] at checked
  obtain ⟨fn, defined, signature, bodyFound, layout, code⟩ := PauseKeyBuilder.checked_function checked.1.2
  have enters : step atCall = .next inReader := by
    have called := VM.call_defined_step artifact.core callback limits atCall afterReader 70
      readerType fn defined bodyFound signature
    simp [step, atCall, inReader, getterAfterRead, allocated, atGlobal,
      ReceiptSubtraction.frame, readerType, layout, code, ValType.zero, SorobanLean.Wasm.Value.type,
      Nat.not_lt.mpr capacity] at called ⊢
    exact called
  exact allocates.trans (prepares.trans (.next enters (steps_advance (count := 2) rfl)))

/-- The checked function export starts at exactly the getter trace's entry frame. -/
theorem checked_app_version_export_entry {wasm : Module}
    (checked : controllerAppVersionReadChecked wasm = true) :
    ∃ entry signature fn,
      (wasm.exports.find? fun item => item.name = "get_app_version" && item.kind = .func) = some entry ∧
      VM.functionType wasm entry.index = .ok signature ∧ signature.params = #[] ∧
      wasm.imports.size ≤ entry.index ∧
      wasm.functions[entry.index - wasm.imports.size]? = some fn ∧
      (∀ limits : VM.LimitsConfig, 3 ≤ limits.locals →
        fn.locals.foldl (fun n (count, _) => n + count) 0 ≤ limits.locals) ∧
      ∀ (inst : VM.Instance) (stateHost : GuestLedger.State),
        (let locals := fn.locals.foldl (fun acc (count, kind) =>
          acc ++ Array.replicate count kind.zero) #[]
         ({ frame := { result := signature.result, locals, code := fn.body }
            callers := [{ result := signature.result }]
            inst := inst
            «host» := stateHost } : VM.State GuestLedger.State)) = getterEntry inst stateHost := by
  simp only [controllerAppVersionReadChecked, Bool.and_eq_true] at checked
  obtain ⟨fn, defined, typed, found, layout, code⟩ := PauseKeyBuilder.checked_function checked.1.1.2
  have foundName := checked.1.1.1.2
  cases exportFound : (wasm.exports.find? fun entry =>
      entry.name == "get_app_version" && entry.kind == .func) with
  | none => simp [exportFound] at foundName
  | some entry =>
    have idx : entry.index = 377 := by simpa [exportFound] using foundName
    refine ⟨entry, getterType, fn, ?_, ?_, rfl, ?_, ?_, ?_, ?_⟩
    · rfl
    · simpa only [idx] using typed
    · simpa only [idx] using defined
    · rw [idx]
      exact found
    · intro limits enough
      rwa [layout]
    · intro inst stateHost
      rw [layout, code]
      rfl

end LendingController.AppVersionRead

#audit_soroban_theorem LendingController.AppVersionRead.loaded_app_version_reader_reaches_record

#audit_soroban_theorem LendingController.AppVersionRead.loaded_app_version_from_decoded_key

#audit_soroban_theorem LendingController.AppVersionRead.loaded_app_version_enters_key_builder

#audit_soroban_theorem LendingController.AppVersionRead.checked_app_version_export_entry

#audit_soroban_theorem LendingController.AppVersionRead.loaded_app_version_reader_rejects_wrong_tag
