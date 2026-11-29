import SupplyFlashBuilder

namespace LendingController.SupplyFlashRead

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PauseSymbol (steps_advance)

private abbrev Word := BitVec 64
private abbrev frame := @ReceiptSubtraction.frame
private def storageType : FuncType := ⟨#[.i64, .i64], some .i64⟩
private def presenceType : FuncType := ⟨#[.i64, .i64], some .i32⟩
private def afterPresence : List Instr := [.const (.i64 1), .numeric (.rel .i64 .eq)]
private def presenceBody : List Instr :=
  [.localGet 0, .localGet 1, .call 42] ++ afterPresence
private def readPresent : List Instr :=
  [.localGet 0, .const (.i64 0), .call 0, .localTee 0, .const (.i64 254), .numeric (.bin .i64 .and),
    .numeric (.eqz .i64), .numeric (.eqz .i32), .brIf 1, .localGet 0, .numeric .wrapI64]
private def returnBool : List Instr := [.const (.i32 1), .numeric (.bin .i32 .and), .ret]
private def selectFlag : List Instr := .ite (some .i32) readPresent [.const (.i32 0)] :: returnBool
private def readerAfterKey : List Instr :=
  [.localTee 0, .const (.i64 0), .call 69] ++ selectFlag
private def readerBody : List Instr :=
  [.block none (.call 257 :: readerAfterKey), .unreachable]

private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any fun item => item.name == "memory" && item.kind == .memory && item.index == 0

private def exactFunction (wasm : Module) (index : Nat) (locals : Array (Nat × ValType))
    (body : List Instr) : Bool :=
  (wasm.functions[index - wasm.imports.size]?).any fun fn =>
    decide (fn.locals = locals) && PauseSymbol.codeMatches 64 body fn.body

def controllerSupplyFlashReaderChecked (wasm : Module) : Bool :=
  decide (memoryExported wasm = true ∧
    wasm.imports.size ≤ 69 ∧ (VM.functionType wasm 69).toOption = some presenceType ∧
    wasm.imports.size ≤ 218 ∧ (VM.functionType wasm 218).toOption = some ⟨#[], some .i32⟩ ∧
    wasm.imports.size > 42 ∧ wasm.imports[42]? = some PauseStorage.hasImport ∧
    (VM.functionType wasm 42).toOption = some storageType) &&
    exactFunction wasm 69 #[] presenceBody &&
    exactFunction wasm 218 #[(1, .i64)] readerBody

private theorem type_checked {wasm : Module} {index : Nat} {ty : FuncType}
    (found : (VM.functionType wasm index).toOption = some ty) : VM.functionType wasm index = .ok ty := by
  cases typed : VM.functionType wasm index <;> simp_all [Except.toOption]

private theorem checked_body {wasm : Module} {index : Nat} {locals : Array (Nat × ValType)}
    {body : List Instr} (checked : exactFunction wasm index locals body = true) :
    ∃ fn, wasm.functions[index - wasm.imports.size]? = some fn ∧ fn.locals = locals ∧ fn.body = body := by
  unfold exactFunction at checked
  cases found : wasm.functions[index - wasm.imports.size]? with
  | none => simp [found] at checked
  | some fn =>
    rw [found, Option.any_some] at checked
    obtain ⟨layout, code⟩ := Bool.and_eq_true_iff.mp checked
    exact ⟨fn, rfl, of_decide_eq_true layout, PauseSymbol.code_matches code⟩

theorem flash_reader_body_checked {wasm : Module}
    (checked : controllerSupplyFlashReaderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 218 ∧ VM.functionType wasm 218 = .ok ⟨#[], some .i32⟩ ∧
      wasm.functions[218 - wasm.imports.size]? = some fn ∧ fn.locals = #[(1, .i64)] ∧ fn.body = readerBody := by
  simp only [controllerSupplyFlashReaderChecked, Bool.and_eq_true] at checked
  obtain ⟨_, _, _, defined, typed, _, _, _⟩ := of_decide_eq_true checked.1.1
  obtain ⟨fn, found, layout, body⟩ := checked_body checked.2
  exact ⟨fn, defined, type_checked typed, found, layout, body⟩

private theorem absent_flash_slot_reply (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (wire : Word)
    (decoded : GuestInt256.decode state.objects wire = .ok SupplyFlashSymbol.key)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (absent : state.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none) :
    GuestLedger.invoke ctx PauseStorage.hasImport #[.i64 wire, .i64 0] memory state =
      ⟨.ok (some (.i64 (Value.fromBool false))), memory, PauseStorage.afterRead state⟩ := by
  let store := GuestExecutableStorage.projectStorage state.contractTtl state.store
  have preserved : store (ctx.storage.slot .temporary SupplyFlashSymbol.key) =
      state.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) :=
    GuestExecutableStorage.storage_projection_ordinary _ _ _ rfl
  have result : Storage.hasContractData ctx.storage store .temporary SupplyFlashSymbol.key = .ok false := by
    rw [Storage.has_contract_data_spec, readable, Storage.valueAt, preserved, absent]
    rfl
  let wireState : GuestStorage.WireState GuestObjects.Table GuestObjects.VectorEntry RuntimeVal Auth.ContractId :=
    ⟨store, state.objects, state.inadmissibleInstanceKeys⟩
  let validation := GuestExecutableStorage.validation ctx.ttlContext state.contractTtl GuestObjects.VectorEntry.value
  have reply : GuestStorage.invokeStorageValidated ctx.storage ctx.time GuestInt256.decode GuestVector.readEntry
      GuestLedger.returnStoredValue GuestLedger.admissibleStorageKey validation PauseStorage.hasImport
      #[.i64 wire, .i64 0] memory wireState =
      ⟨.ok (some (.i64 (Value.fromBool false))), memory, wireState⟩ := by
    have temporary : GuestStorage.decodeDurability (0#64) = .ok .temporary := rfl
    unfold GuestStorage.invokeStorageValidated
    conv =>
      lhs
      whnf
      arg @6
      whnf
      simp [wireState, decoded, temporary, result, Except.bind, Except.mapError]
    rfl
  have routed : GuestLedger.route PauseStorage.hasImport = some .storage := rfl
  unfold GuestLedger.invoke
  rw [routed]
  dsimp only [validation, wireState, store] at reply
  dsimp only
  rw [reply]
  rfl

/-- f218's state on return from its f257 key constructor. -/
def afterFlashKey (state : VM.State σ) (keyWire : Word) : VM.State σ :=
  {state with frame := {
    result := some .i32
    locals := #[.i64 0]
    code := readerAfterKey
    stack := [.i64 keyWire]
    labels := [⟨.block, none, [], [.unreachable]⟩]}}

/-- From the released flash-reader continuation, with a decoded temporary key
    and a readable absent flag, the linked presence operation returns false.
    The guest returns false to the saved caller without a storage read or
    authorization change beyond executable-reference normalization. -/
theorem loaded_supply_flash_reader_defaults_false {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerSupplyFlashReaderChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : Word) (caller : VM.Frame) (callers : List VM.Frame)
    (saved : state.callers = caller :: callers)
    (decoded : GuestInt256.decode state.host.objects wire = .ok SupplyFlashSymbol.key)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (absent : state.host.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none)
    (capacity : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    VM.Advances (VM.step artifact.core callback limits) (afterFlashKey state wire)
      {state with
        frame := {caller with stack := .i32 0 :: caller.stack}
        callers
        «host» := PauseStorage.afterRead state.host} := by
  intro callback
  let step := VM.step artifact.core callback limits
  have checks := checked
  simp only [controllerSupplyFlashReaderChecked, Bool.and_eq_true] at checks
  obtain ⟨memExport, defined, presenceSig, _, _, available, imported, importSig⟩ :=
    of_decide_eq_true checks.1.1
  obtain ⟨presence, found, layout, body⟩ := checked_body checks.1.2
  let before := afterFlashKey state wire
  let loc : Array SorobanLean.Wasm.Value := #[.i64 wire]
  let atPresence := frame before loc (.call 69 :: selectFlag) [.i64 0, .i64 wire]
  have loads : VM.Advances step before atPresence := steps_advance (count := 2) rfl
  let savedReader := (frame before loc selectFlag []).frame
  let presenceState := { before with
    frame := {result := some .i32, locals := #[.i64 wire, .i64 0], code := presenceBody}
    callers := savedReader :: state.callers}
  have enters : step atPresence = .next presenceState := by
    have invoked := VM.call_defined_step artifact.core callback limits atPresence selectFlag
      69 presenceType presence defined found (type_checked presenceSig)
    simp [atPresence, before, afterFlashKey, presenceState, savedReader, ReceiptSubtraction.frame, presenceType,
      layout, body, step, SorobanLean.Wasm.Value.type, Nat.not_lt.mpr capacity] at invoked ⊢
    exact invoked
  let atImport := frame presenceState presenceState.frame.locals (.call 42 :: afterPresence) [.i64 0, .i64 wire]
  have args : VM.Advances step presenceState atImport := steps_advance (count := 2) rfl
  let updated := {presenceState with «host» := PauseStorage.afterRead state.host}
  let afterImport := frame updated presenceState.frame.locals afterPresence [.i64 (Value.fromBool false)]
  have checksStorage : step atImport = .next afterImport := by
    have linked : callback PauseStorage.hasImport #[.i64 wire, .i64 0] state.inst.memory state.host =
        GuestLedger.invoke ctx PauseStorage.hasImport #[.i64 wire, .i64 0] state.inst.memory state.host :=
      LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested PauseStorage.hasImport
        #[.i64 wire, .i64 0] state.inst.memory state.host memExport rfl rfl (.inr (by decide)) rfl
        (by cases state.host.signedAuthorization <;> rfl)
    have allowed := absent_flash_slot_reply ctx state.host state.inst.memory wire decoded readable absent
    have reply : callback PauseStorage.hasImport #[.i64 wire, .i64 (0#64)] state.inst.memory state.host =
        ⟨.ok (some (.i64 (Value.fromBool false))), state.inst.memory, PauseStorage.afterRead state.host⟩ :=
      linked.trans allowed
    have invoked := VM.call_import_step artifact.core callback limits atImport afterPresence
      42 storageType PauseStorage.hasImport available imported (type_checked importSig)
    simp [atImport, afterImport, updated, before, afterFlashKey, presenceState, savedReader,
      ReceiptSubtraction.frame, storageType, step, SorobanLean.Wasm.Value.type, reply] at invoked ⊢
    exact invoked
  let beforeReturn := frame {before with «host» := PauseStorage.afterRead state.host} loc [.ret] [.i32 0]
  have defaultFalse : VM.Advances step afterImport beforeReturn := steps_advance (count := 8) rfl
  have returns : step beforeReturn = .next
      {state with
        frame := {caller with stack := .i32 0 :: caller.stack}
        callers
        «host» := PauseStorage.afterRead state.host} := by
    have returnStep := VM.return_step artifact.core callback limits beforeReturn []
    have branch := VM.branch_to_function artifact.core callback limits beforeReturn []
    dsimp only at returnStep branch
    rw [branch] at returnStep
    simpa [step, beforeReturn, before, afterFlashKey, ReceiptSubtraction.frame, saved,
      SorobanLean.Wasm.Value.type] using returnStep
  exact loads.trans (.next enters (args.trans (.next checksStorage
    (defaultFalse.trans (.next returns .refl)))))

private def guardAfterReader : List Instr :=
  [.numeric (.eqz .i32), .ite none [.ret] [], .const (.i32 18888),
    .memory (.load .i32 1 false 0 0), .drop, .const (.i64 1717986918403), .call 78, .unreachable]

private def guardType : FuncType := ⟨#[], none⟩
private def guardBody : List Instr := .call 218 :: guardAfterReader

def controllerSupplyFlashGuardChecked (wasm : Module) : Bool :=
  controllerSupplyFlashReaderChecked wasm &&
  decide (wasm.imports.size ≤ 227 ∧ (VM.functionType wasm 227).toOption = some guardType) &&
  exactFunction wasm 227 #[] guardBody

private def readerCaller (guard : VM.Frame) : VM.Frame := {guard with code := guardAfterReader}
private def guardEntry : VM.Frame := {result := none, locals := #[], code := guardBody}

/-- The post-authorization caller reaches the actual f257 invocation in f218.
    Both saved frames preserve the checked return to the public Supply body. -/
theorem loaded_supply_flash_guard_reaches_builder {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerSupplyFlashGuardChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : Word) (rest : List Instr) (authorized : GuestLedger.State)
    (room : 1 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let atGuard := SupplyAuthorization.atFlashGuard state wire rest authorized
    VM.Advances (VM.step artifact.core callback limits) atGuard
      {atGuard with
        frame := {
          result := some .i32
          locals := #[.i64 0]
          code := .call 257 :: readerAfterKey
          labels := [⟨.block, none, [], [.unreachable]⟩]}
        callers := readerCaller guardEntry :: {atGuard.frame with code := []} :: atGuard.callers} := by
  intro callback atGuard
  let step := VM.step artifact.core callback limits
  simp only [controllerSupplyFlashGuardChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨readerChecked, abi⟩, body⟩ := checked
  obtain ⟨guardDefined, guardTyped⟩ := of_decide_eq_true abi
  obtain ⟨guard, guardFound, guardLocals, exactGuard⟩ := checked_body body
  obtain ⟨reader, defined, typed, found, loc, exactReader⟩ := flash_reader_body_checked readerChecked
  let inGuard := {atGuard with frame := guardEntry, callers := {atGuard.frame with code := []} :: atGuard.callers}
  have entersGuard : step atGuard = .next inGuard := by
    have called := VM.call_defined_step artifact.core callback limits atGuard [] 227 guardType guard
      guardDefined guardFound (type_checked guardTyped)
    simpa [step, atGuard, inGuard, SupplyAuthorization.atFlashGuard, guardEntry, guardType, guardLocals,
      exactGuard] using called
  let inReader := {inGuard with
    frame := {result := some .i32, locals := #[.i64 0], code := readerBody}
    callers := readerCaller guardEntry :: inGuard.callers}
  have entersReader : step inGuard = .next inReader := by
    have called := VM.call_defined_step artifact.core callback limits inGuard guardAfterReader 218
      ⟨#[], some .i32⟩ reader defined found typed
    simpa [step, inGuard, inReader, readerCaller, guardEntry, guardBody, loc, exactReader, ValType.zero,
      Nat.not_lt.mpr room] using called
  exact .next entersGuard (.next entersReader (.next rfl .refl))

/-- With a decoded f257 result and a readable absent temporary flash key,
    f218 and f227 return to f226, which returns to the exact saved Supply frame. -/
theorem loaded_supply_flash_guard_returns_to_public {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerSupplyFlashGuardChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : Word) (authFrame publicFrame : VM.Frame)
    (outer : List VM.Frame)
    (saved : state.callers = readerCaller guardEntry :: authFrame :: publicFrame :: outer)
    (authDone : authFrame.code = [] ∧ authFrame.stack = [] ∧ authFrame.result = none ∧ authFrame.labels = [])
    (decoded : GuestInt256.decode state.host.objects wire = .ok SupplyFlashSymbol.key)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (absent : state.host.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none)
    (capacity : 2 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    VM.Advances (VM.step artifact.core callback limits) (afterFlashKey state wire)
      {state with frame := publicFrame, callers := outer, «host» := PauseStorage.afterRead state.host} := by
  intro callback
  let step := VM.step artifact.core callback limits
  have readerChecked := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  have reader := loaded_supply_flash_reader_defaults_false artifact readerChecked ctx nested limits state wire
    (readerCaller guardEntry) (authFrame :: publicFrame :: outer) saved decoded readable absent capacity
  let atGuard := {state with
    frame := {readerCaller guardEntry with stack := [.i32 0]}
    callers := authFrame :: publicFrame :: outer
    «host» := PauseStorage.afterRead state.host}
  let atAuth := {atGuard with frame := authFrame, callers := publicFrame :: outer}
  have result : VM.Advances step atGuard atAuth := steps_advance (count := 3) rfl
  have done : step atAuth = .next
      {state with frame := publicFrame, callers := outer, «host» := PauseStorage.afterRead state.host} := by
    have ended := VM.end_function_step artifact.core callback limits atAuth authDone.2.2.2
    change step {atAuth with frame := {authFrame with code := []}} = _ at ended
    have same : {authFrame with code := []} = authFrame := by rw [← authDone.1]
    rw [same] at ended
    simpa [atAuth, atGuard, authDone.2.1, authDone.2.2.1, step] using ended
  exact reader.trans (result.trans (.next done .refl))

/-- The real post-authorization flash check builds the exact temporary key,
    observes a readable absent slot, and returns to the saved Supply body.
    The caller grant and all saved arguments survive, and the only host
    changes are the two key objects and executable-reference normalization. -/
theorem loaded_supply_absent_flash_guard_returns {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (guardChecked : controllerSupplyFlashGuardChecked artifact.core = true)
    (builderChecked : SupplyFlashBuilder.controllerFlashBuilderChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : Word) (rest : List Instr) (authorized : GuestLedger.State)
    (pointer : BitVec 32) (memory : MemoryState)
    (decl : Global) (globalFound : artifact.core.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (stackValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory)
    (literal : SymbolCodec.newFromLinearMemory state.inst.memory 17423 16 = .ok SupplyFlashSymbol.label)
    (scratchFits : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (innerFits : (pointer - 16 - 16).toNat + 16 ≤ memory.bytes.size)
    (address : (pointer - 16 - 16 + 8).toNat = (pointer - 16 - 16).toNat + 8)
    (wireFits : (pointer - 16 - 16 + 8).toNat + 8 < 2^32)
    (capacity : 7 ≤ limits.locals) (room : authorized.objects.size + 1 < 2^31)
    (readable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (absent : authorized.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let symbolWord := GuestObjects.reference authorized.objects.size 74
    let symbolObjects := authorized.objects.push (.symbol SupplyFlashSymbol.label)
    let objects := symbolObjects.push (.vector [⟨.symbol SupplyFlashSymbol.label, some symbolWord⟩])
    ∃ contents, contents.size = memory.bytes.size ∧
      (∀ boundary, (pointer - 16).toNat + 16 ≤ boundary → (pointer - 16 - 16).toNat + 16 ≤ boundary →
        PauseKeyBuilder.agreesFrom memory.bytes contents boundary) ∧
      VM.Advances (VM.step artifact.core callback limits)
        (SupplyAuthorization.atFlashGuard state wire rest authorized)
        {state with
          frame := {state.frame with code := rest}
          inst := {state.inst with memory := some {memory with bytes := contents}}
          «host» := PauseStorage.afterRead {authorized with objects}} := by
  intro callback symbolWord symbolObjects objects
  let step := VM.step artifact.core callback limits
  let atGuard := SupplyAuthorization.atFlashGuard state wire rest authorized
  let savedAuth : VM.Frame := {atGuard.frame with code := []}
  let savedPublic : VM.Frame := {state.frame with code := rest}
  let guardFrames := readerCaller guardEntry :: savedAuth :: savedPublic :: state.callers
  let atBuilderCall := {atGuard with
    frame := {
      result := some .i32
      locals := #[.i64 0]
      code := .call 257 :: readerAfterKey
      labels := [⟨.block, none, [], [.unreachable]⟩]}
    callers := guardFrames}
  have reaches : VM.Advances step atGuard atBuilderCall :=
    loaded_supply_flash_guard_reaches_builder artifact guardChecked ctx nested limits state wire rest authorized (by omega)
  let savedReader : VM.Frame := {atBuilderCall.frame with code := readerAfterKey}
  let builderBase := {atBuilderCall with callers := savedReader :: guardFrames}
  let atBuilder := SupplyFlashBuilder.builderEntry builderBase
  obtain ⟨fn, defined, signature, found, locals, body⟩ := SupplyFlashBuilder.checked_flash_builder builderChecked
  have enters : step atBuilderCall = .next atBuilder := by
    have called := VM.call_defined_step artifact.core callback limits atBuilderCall readerAfterKey 257
      ⟨#[], some .i64⟩ fn defined found signature
    have enough : ¬ limits.locals < 2 := by omega
    simp [step, atBuilderCall, atBuilder, builderBase, savedReader, SupplyFlashBuilder.builderEntry,
      locals, body, enough, ValType.zero] at called ⊢
    exact called
  obtain ⟨contents, sameSize, keyDecoded, preserves, built⟩ :=
    SupplyFlashBuilder.loaded_flash_builder_returns_key artifact builderChecked balance imported memoryVisible
      ctx nested limits builderBase pointer memory decl globalFound mutable typed stackValue visible literal
      scratchFits innerFits address wireFits capacity room savedReader guardFrames rfl
  let keyWire := GuestObjects.reference symbolObjects.size 75
  let withKey := {atBuilderCall with
    inst := {state.inst with memory := some {memory with bytes := contents}}
    «host» := {authorized with objects}}
  have makesKey : VM.Advances step atBuilderCall (afterFlashKey withKey keyWire) := .next enters built
  have returns := loaded_supply_flash_guard_returns_to_public artifact guardChecked ctx nested limits withKey
    keyWire savedAuth savedPublic state.callers rfl (by simp [savedAuth, atGuard, SupplyAuthorization.atFlashGuard])
    keyDecoded readable absent (by omega)
  exact ⟨contents, sameSize, preserves, reaches.trans (makesKey.trans returns)⟩

end LendingController.SupplyFlashRead

#audit_soroban_theorem LendingController.SupplyFlashRead.flash_reader_body_checked
#audit_soroban_theorem LendingController.SupplyFlashRead.loaded_supply_flash_reader_defaults_false

#audit_soroban_theorem LendingController.SupplyFlashRead.loaded_supply_flash_guard_reaches_builder
#audit_soroban_theorem LendingController.SupplyFlashRead.loaded_supply_flash_guard_returns_to_public

#audit_soroban_theorem LendingController.SupplyFlashRead.loaded_supply_absent_flash_guard_returns
