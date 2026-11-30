import AppVersionKey

namespace LendingController.AppVersionEndpoint

open SorobanLean.Wasm hiding Value
open SorobanLean.Host
open LendingSupply

def normalizedReadState (initial : GuestLedger.State) (value : Option (BitVec 32)) : GuestLedger.State :=
  if value.isSome then PauseStorage.afterRead (PauseStorage.afterRead initial)
  else PauseStorage.afterRead initial

private theorem decode_u32 (objects : GuestObjects.Table) (bits : BitVec 32) :
    GuestInt256.decode objects (Value.fromU32 bits) = .ok (.u32 bits) := by
  simp [GuestInt256.decode, GuestInt256.readU32, GuestObjects.readU32, Value.fromU32,
    Value.tryU32, Value.Tag.u32Val, Pure.pure, Except.pure, Except.map]

/-- The getter returns its inline u32 and commits the exact ledger projection. -/
theorem finish_app_version_u32 (state : GuestLedger.State) (bits : BitVec 32)
    (clean : state.inadmissibleInstanceKeys.isEmpty = true) :
    GuestLedger.finishInvocation (some (.i64 (Value.fromU32 bits))) state =
      .ok (⟨.u32 bits, state.events⟩,
        ⟨GuestLedger.commitStorageFrame state.store, state.contractTtl, state.classic⟩) := by
  simp [GuestLedger.finishInvocation, decode_u32, GuestError.checkReturn, Bind.bind, Except.bind,
    Pure.pure, Except.pure, clean]

/-- A resource-adequate checked getter trace determines the public invocation and its
    committed observations, including executable-reference normalization. -/
theorem loaded_app_version_linked_success
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request) (artifact : LinkedLedger.Artifact 28)
    (initial : GuestLedger.State) (instanceState : VM.Instance) (symbol : ByteArray)
    (value : Option (BitVec 32)) (count : Nat) (final : VM.State GuestLedger.State)
    (getterChecked : AppVersionRead.controllerAppVersionReadChecked artifact.loaded.core = true)
    (name : request.functionName = "get_app_version")
    (validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok symbol)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (#[], initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok instanceState)
    (checked : LinkedLedger.checkExport artifact.loaded.core request.functionName 0 = .ok ())
    (execution : VM.Terminates
      (VM.step artifact.loaded.core (LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx
        (LinkedLedger.runChild registry ctx fuel maxChildDepth)) {})
      (AppVersionRead.getterEntry instanceState initial) count
      (.ok (some (.i64 (Value.fromU32 (value.getD 1))))) final)
    (enough : count ≤ fuel)
    (observed :
      let read := normalizedReadState initial value
      final.host.store = read.store ∧ final.host.contractTtl = read.contractTtl ∧
      final.host.events = read.events ∧ final.host.classic = read.classic ∧
      final.host.inadmissibleInstanceKeys.isEmpty = true) :
    let read := normalizedReadState initial value
    let result : GuestLedger.Invocation := ⟨.u32 (value.getD 1), read.events⟩
    let next : GuestLedger.LedgerState := ⟨GuestLedger.commitStorageFrame read.store, read.contractTtl, read.classic⟩
    LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .ok (result, next) ∧
      Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request = (.ok result, next) := by
  intro read result next
  obtain ⟨entry, signature, fn, foundExport, foundType, noArgs, defined, foundFunction, capacity, atEntry⟩ :=
    AppVersionRead.checked_app_version_export_entry getterChecked
  have publicName : request.functionName.startsWith "__" = false := by rw [name, String.startsWith_string_eq_false_iff]; decide
  have foundRequest : (artifact.loaded.core.exports.find? fun item =>
      item.name = request.functionName && item.kind = .func) = some entry := by
    rw [name]
    exact foundExport
  have typedArgs : (#[] : Array SorobanLean.Wasm.Value).map SorobanLean.Wasm.Value.type = signature.params :=
    by rw [noArgs]; simp
  have evaluated := LinkedLedger.runExport_terminates registry ctx fuel maxChildDepth ledger request artifact
    #[] initial instanceState symbol entry signature fn count
    (.ok (some (.i64 (Value.fromU32 (value.getD 1))))) final validName publicName prepared resolved linked
    instantiated checked foundRequest foundType typedArgs defined foundFunction (capacity {} (by decide))
    (by dsimp only; rw [← atEntry instanceState initial] at execution; exact execution) enough
  obtain ⟨store, contractTtl, events, classic, clean⟩ := observed
  have finish := finish_app_version_u32 final.host (value.getD 1) clean
  dsimp only [Except.mapError, Bind.bind, Except.bind] at evaluated
  rw [finish, store, contractTtl, events, classic] at evaluated
  exact evaluated

private theorem prepared_app_version_fields (ctx : GuestLedger.Context) (ledger : GuestLedger.LedgerState)
    (request : GuestLedger.Request) (initial : GuestLedger.State)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (#[], initial)) :
    initial.store = GuestLedger.startStorageFrame ledger.store ∧ initial.events = #[] ∧
      initial.classic = ledger.classic ∧ initial.inadmissibleInstanceKeys = [] := by
  unfold GuestLedger.prepare at prepared
  cases encoded : GuestLedger.encodeArgs request.args with
  | error trap => simp [encoded, Bind.bind, Except.bind] at prepared
  | ok pair =>
    obtain ⟨argv, objects⟩ := pair
    simp [encoded, Bind.bind, Except.bind, Pure.pure, Except.pure] at prepared
    obtain ⟨_, rfl⟩ := prepared
    exact ⟨rfl, rfl, rfl, rfl⟩

private theorem run_before_trace_end {m : Module} {«host» : VM.Host σ} {limits : VM.LimitsConfig}
    (execution : VM.Terminates (VM.step m «host» limits) initial count result final)
    (short : fuel < count) : (VM.run m «host» limits fuel initial).1 = .error .outOfFuel := by
  induction execution generalizing fuel with
  | done stopped =>
    have zero : fuel = 0 := by omega
    rw [zero, VM.run]
  | next advanced rest ih =>
    cases fuel with
    | zero => rfl
    | succ fuel =>
      rw [VM.run, advanced]
      exact ih (by omega)

/-- Under the checked release shape, prepared instance storage, and resolved linked
    artifact, this public getter has one exact program outcome. A proof runner
    with an insufficient step bound returns `outOfFuel` and rolls back. -/
theorem loaded_app_version_linked_endpoint
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request) (artifact : LinkedLedger.Artifact 28)
    (initial : GuestLedger.State) (instanceState : VM.Instance) (symbol : ByteArray)
    (getterChecked : AppVersionRead.controllerAppVersionReadChecked artifact.loaded.core = true)
    (keyChecked : AppVersionKey.controllerAppVersionKeyChecked artifact.loaded.core = true)
    (copyChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.loaded.core = true)
    (symbolChecked : SupplyFlashSymbol.controllerFlashSymbolChecked artifact.loaded.core = true)
    (vectorChecked : SupplyFlashRecord.controllerFlashRecordChecked artifact.loaded.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.loaded.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.loaded.core = true)
    (memoryVisible : artifact.loaded.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (name : request.functionName = "get_app_version")
    (validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok symbol)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (#[], initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok instanceState)
    (checked : LinkedLedger.checkExport artifact.loaded.core request.functionName 0 = .ok ())
    (globalDecl : Global) (foundGlobal : artifact.loaded.core.globals[0]? = some globalDecl)
    (mutable : globalDecl.mutable = true) (typed : globalDecl.init.type = .i32)
    (stack : instanceState.globals[0]? = some (.i32 16384))
    (memory : MemoryState) (visible : instanceState.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (descriptor : Memory.loadU 32 4 memory.bytes 16776 0 = .ok 6)
    (literal : SymbolCodec.newFromLinearMemory instanceState.memory 18029 10 = .ok "AppVersion".toUTF8)
    (room : initial.objects.size + 1 < 2^31)
    (value : Option (BitVec 32)) (deadline : Option UInt32)
    (stored : ledger.store (ctx.storage.slot .instance AppVersionRead.key) =
      value.map (fun version => ⟨.u32 version, deadline⟩)) :
    let read := normalizedReadState initial value
    let result : GuestLedger.Invocation := ⟨.u32 (value.getD 1), #[]⟩
    let next : GuestLedger.LedgerState := ⟨GuestLedger.commitStorageFrame read.store, read.contractTtl, ledger.classic⟩
    ∃ count,
      (count ≤ fuel → LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .ok (result, next) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request = (.ok result, next)) ∧
      (fuel < count → LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error .outOfFuel ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error .outOfFuel, ledger)) := by
  intro read result next
  obtain ⟨initialStore, initialEvents, initialClassic, initialClean⟩ := prepared_app_version_fields ctx ledger request initial prepared
  have instanceValue : initial.store (ctx.storage.slot .instance AppVersionRead.key) =
      value.map (fun version => ⟨⟨.u32 version, none⟩, deadline⟩) := by
    rw [initialStore, GuestLedger.startStorageFrame, stored]
    cases value <;> rfl
  obtain ⟨count, final, execution, finalHost⟩ := AppVersionKey.loaded_app_version_complete_getter_trace artifact.loaded
    getterChecked keyChecked copyChecked symbolChecked vectorChecked balance imported memoryVisible ctx
    (LinkedLedger.runChild registry ctx fuel maxChildDepth) {} instanceState initial globalDecl foundGlobal mutable
    typed stack memory visible memorySize descriptor literal (by decide) room value none deadline (fun _ _ => Or.inl rfl) instanceValue
  have readEvents : read.events = #[] := by
    cases value <;> exact initialEvents
  have readClassic : read.classic = ledger.classic := by
    cases value <;> exact initialClassic
  have observed : final.host.store = read.store ∧ final.host.contractTtl = read.contractTtl ∧
      final.host.events = read.events ∧ final.host.classic = read.classic ∧
      final.host.inadmissibleInstanceKeys.isEmpty = true := by
    rw [finalHost]
    cases value <;> exact ⟨rfl, rfl, rfl, rfl, by change initial.inadmissibleInstanceKeys.isEmpty = true; rw [initialClean]; rfl⟩
  refine ⟨count, ?_, ?_⟩
  · intro enough
    have success := loaded_app_version_linked_success registry ctx fuel maxChildDepth ledger request artifact initial
      instanceState symbol value count final getterChecked name validName prepared resolved linked instantiated checked
      execution enough observed
    dsimp only at success
    rw [show (normalizedReadState initial value).events = #[] from readEvents,
      show (normalizedReadState initial value).classic = ledger.classic from readClassic] at success
    exact success
  · intro short
    obtain ⟨entry, signature, fn, foundExport, foundType, noArgs, defined, foundFunction, capacity, atEntry⟩ :=
      AppVersionRead.checked_app_version_export_entry getterChecked
    have publicName : request.functionName.startsWith "__" = false := by
      rw [name, String.startsWith_string_eq_false_iff]
      decide
    have foundRequest : (artifact.loaded.core.exports.find? fun item =>
        item.name = request.functionName && item.kind = .func) = some entry := by
      rw [name]
      exact foundExport
    have typedArgs : (#[] : Array SorobanLean.Wasm.Value).map SorobanLean.Wasm.Value.type = signature.params := by
      rw [noArgs]
      simp
    have vmRun := VM.runExportOnInstance_defined artifact.loaded.core
      (LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx (LinkedLedger.runChild registry ctx fuel maxChildDepth))
      initial request.functionName #[] fuel {} entry signature fn instanceState foundRequest foundType typedArgs defined
      foundFunction (capacity {} (by decide))
    dsimp only at vmRun
    have atStart := atEntry instanceState initial
    dsimp only at atStart
    rw [atStart] at vmRun
    have failure := LinkedLedger.runExport_resolvedWasm registry ctx fuel maxChildDepth ledger request artifact #[]
      initial instanceState symbol validName publicName prepared resolved linked instantiated checked
    dsimp only at failure
    rw [vmRun, run_before_trace_end execution short] at failure
    exact ⟨failure, Transaction.step_error _ _ _ _ failure⟩

/-- A persisted row that marshals to a non-U32 wire reaches the first guest trap
    after the two successful reads. The public transaction rolls back. -/
theorem loaded_app_version_linked_wrong_tag
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request) (artifact : LinkedLedger.Artifact 28)
    (initial : GuestLedger.State) (instanceState : VM.Instance) (symbol : ByteArray)
    (getterChecked : AppVersionRead.controllerAppVersionReadChecked artifact.loaded.core = true)
    (keyChecked : AppVersionKey.controllerAppVersionKeyChecked artifact.loaded.core = true)
    (copyChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.loaded.core = true)
    (symbolChecked : SupplyFlashSymbol.controllerFlashSymbolChecked artifact.loaded.core = true)
    (vectorChecked : SupplyFlashRecord.controllerFlashRecordChecked artifact.loaded.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.loaded.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.loaded.core = true)
    (memoryVisible : artifact.loaded.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (name : request.functionName = "get_app_version")
    (validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok symbol)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (#[], initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok instanceState)
    (checked : LinkedLedger.checkExport artifact.loaded.core request.functionName 0 = .ok ())
    (globalDecl : Global) (foundGlobal : artifact.loaded.core.globals[0]? = some globalDecl)
    (mutable : globalDecl.mutable = true) (typed : globalDecl.init.type = .i32)
    (stack : instanceState.globals[0]? = some (.i32 16384))
    (memory : MemoryState) (visible : instanceState.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (descriptor : Memory.loadU 32 4 memory.bytes 16776 0 = .ok 6)
    (literal : SymbolCodec.newFromLinearMemory instanceState.memory 18029 10 = .ok "AppVersion".toUTF8)
    (room : initial.objects.size + 1 < 2^31)
    (value : RuntimeVal) (deadline : Option UInt32)
    (stored : ledger.store (ctx.storage.slot .instance AppVersionRead.key) = some ⟨value, deadline⟩)
    (valueWire : BitVec 64) (returnedObjects : GuestObjects.Table)
    (encoded : GuestInt256.encode (AppVersionKey.appVersionKeyObjects initial.objects) value =
      .ok (valueWire, returnedObjects)) (wrongTag : valueWire &&& 255 ≠ 4) :
    ∃ count,
      (count ≤ fuel → LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 1 6) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error (.hostError 1 6), ledger)) ∧
      (fuel < count → LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error .outOfFuel ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error .outOfFuel, ledger)) := by
  obtain ⟨initialStore, _, _, _⟩ := prepared_app_version_fields ctx ledger request initial prepared
  have instanceValue : initial.store (ctx.storage.slot .instance AppVersionRead.key) =
      some ⟨⟨value, none⟩, deadline⟩ := by
    rw [initialStore, GuestLedger.startStorageFrame, stored]
    rfl
  obtain ⟨count, final, execution, _⟩ := AppVersionKey.loaded_app_version_complete_wrong_tag_trace artifact.loaded
    getterChecked keyChecked copyChecked symbolChecked vectorChecked balance imported memoryVisible ctx
    (LinkedLedger.runChild registry ctx fuel maxChildDepth) {} instanceState initial globalDecl foundGlobal mutable
    typed stack memory visible memorySize descriptor literal (by decide) room ⟨value, none⟩ deadline instanceValue
    valueWire returnedObjects encoded wrongTag
  obtain ⟨entry, signature, fn, foundExport, foundType, noArgs, defined, foundFunction, capacity, atEntry⟩ :=
    AppVersionRead.checked_app_version_export_entry getterChecked
  have publicName : request.functionName.startsWith "__" = false := by
    rw [name, String.startsWith_string_eq_false_iff]
    decide
  have foundRequest : (artifact.loaded.core.exports.find? fun item =>
      item.name = request.functionName && item.kind = .func) = some entry := by
    rw [name]
    exact foundExport
  have typedArgs : (#[] : Array SorobanLean.Wasm.Value).map SorobanLean.Wasm.Value.type = signature.params := by
    rw [noArgs]
    simp
  have vmRun := VM.runExportOnInstance_defined artifact.loaded.core
    (LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx (LinkedLedger.runChild registry ctx fuel maxChildDepth))
    initial request.functionName #[] fuel {} entry signature fn instanceState foundRequest foundType typedArgs defined
    foundFunction (capacity {} (by decide))
  dsimp only at vmRun
  have atStart := atEntry instanceState initial
  dsimp only at atStart
  rw [atStart] at vmRun
  have failure := LinkedLedger.runExport_resolvedWasm registry ctx fuel maxChildDepth ledger request artifact #[]
    initial instanceState symbol validName publicName prepared resolved linked instantiated checked
  dsimp only at failure
  rw [vmRun] at failure
  refine ⟨count, ?_, ?_⟩
  · intro enough
    have trapped := execution.run_eq enough
    rw [trapped] at failure
    exact ⟨failure, Transaction.step_error _ _ _ _ failure⟩
  · intro short
    rw [run_before_trace_end execution short] at failure
    exact ⟨failure, Transaction.step_error _ _ _ _ failure⟩

end LendingController.AppVersionEndpoint

#audit_soroban_theorem LendingController.AppVersionEndpoint.finish_app_version_u32

#audit_soroban_theorem LendingController.AppVersionEndpoint.loaded_app_version_linked_success

#audit_soroban_theorem LendingController.AppVersionEndpoint.loaded_app_version_linked_endpoint

#audit_soroban_theorem LendingController.AppVersionEndpoint.loaded_app_version_linked_wrong_tag
