import SupplyPublicUnpaused
import SupplyAggregation
import SupplyPaused

namespace LendingController.SupplyPublicBatch

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

/-- An admitted unsigned source-account Supply with a nonempty assets
    vector reaches the released aggregation helper. Its original vector
    remains available after the linked key allocations and length check. -/
theorem loaded_supply_source_account_reaches_nonempty_aggregation {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (aggregationChecked : SupplyAggregation.controllerSupplyAggregationChecked artifact.core = true)
    (entryChecked : SupplyExport.controllerSupplyEntryChecked artifact.core = true)
    (pauseChecked : SupplyExport.controllerSupplyPauseEntryChecked artifact.core = true)
    (branchChecked : SupplyPause.controllerSupplyPauseBranchChecked artifact.core = true)
    (readerChecked : PauseReader.controllerPauseReaderChecked artifact.core = true)
    (builderChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (vectorImport : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryExport : artifact.core.exports.any (fun item => item.name == "memory" &&
      item.kind == .memory && item.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State) (args : SupplyExport.Arguments)
    (fuel : Nat) (memory : MemoryState)
    (stack : inst.globals[0]? = some (.i32 16384))
    (visible : inst.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (literal : PauseSymbol.PauseBytes memory) (capacity : 12 ≤ limits.locals) (room : initial.objects.size + 2 < 2^31)
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.core initial.objects args.account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (authorizationChecked : SupplyAuthorization.controllerSupplyAuthorizationChecked artifact.core = true)
    (flashGuardChecked : SupplyFlashRead.controllerSupplyFlashGuardChecked artifact.core = true)
    (flashBuilderChecked : SupplyFlashBuilder.controllerFlashBuilderChecked artifact.core = true)
    (flashLiteral : SymbolCodec.newFromLinearMemory (some memory) 17423 16 = .ok SupplyFlashSymbol.label)
    (flashReadable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (flashAbsent : initial.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none)
    (caller : GuestObjects.Account) (callerAccount : GuestObjects.readAccount initial.objects args.caller = .ok caller)
    (unsigned : initial.signedAuthorization = none)
    (authorized : SourceAccountAuth.State)
    (grant : SourceAccountAuth.authorize initial.auth caller .current = .ok authorized)
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (batch : List GuestObjects.VectorEntry)
    (assetVector : GuestObjects.vectorEntries initial.objects args.assets = .ok batch)
    (fits : batch.length < 2^32) (nonempty : 0 < batch.length)
    (unpaused : flag.getD false = false)
    (canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ entryTail authorizationTail account publicState publicRest aggregationRest,
      SupplyExport.afterSupplyAuthorization artifact.core = some authorizationTail ∧
      SupplyExport.AccountIdValue initial.objects args.account account ∧
      VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits =
        (let (result, updated) :=
          VM.run artifact.core callback limits fuel (SupplyExport.entryState inst initial args entryTail)
         (result, updated.host)) ∧
      publicState.frame.locals[0]? = some (.i64 args.caller) ∧
      publicState.frame.locals[1]? = some (.i64 account) ∧
      publicState.frame.locals[2]? = some (.i64 args.spoke) ∧
      publicState.frame.locals[3]? = some (.i64 args.assets) ∧
      publicState.host.auth = authorized ∧
      publicState.host.events = initial.events ∧ publicState.host.classic = initial.classic ∧
      GuestObjects.vectorEntries publicState.host.objects args.assets = .ok batch ∧
      VM.Advances (VM.step artifact.core callback limits)
        (SupplyExport.entryState inst initial args entryTail)
        (SupplyAggregation.aggregationState publicState args.assets (16384 - 320 - 112)
          publicRest (.call 7 :: aggregationRest)) := by
  intro callback
  obtain ⟨entryTail, tail, account, publicState, tailFound, accountValue, execution, throughGuard, code,
    callerLocal, accountLocal, spokeLocal, assetsLocal, empty, stackAtPublic, _, objects, auth, _, events, classic⟩ :=
    SupplyPublicUnpaused.loaded_supply_unpaused_source_account_passes_flash_guard artifact entryChecked pauseChecked
      branchChecked readerChecked builderChecked balance vectorImport memoryExport ctx nested limits inst initial args
      fuel memory stack visible memorySize literal (by omega) room callerTagged decodable spokeTagged assetsTagged
      authorizationChecked flashGuardChecked flashBuilderChecked flashLiteral flashReadable flashAbsent caller callerAccount
      unsigned authorized grant flag source deadline unpaused canonical stored
  have stillDecodes : GuestObjects.vectorEntries publicState.host.objects args.assets = .ok batch := by
    rw [objects]
    apply SupplyUnpaused.vector_survives_append
    apply SupplyUnpaused.vector_survives_append
    apply SupplyUnpaused.vector_survives_append
    exact assetVector
  obtain ⟨publicRest, aggregationRest, _, throughBatch⟩ :=
    SupplyAggregation.loaded_supply_nonempty_batch_reaches_aggregation artifact aggregationChecked ctx nested limits
      publicState args.assets (16384 - 320) batch (by rw [code]; exact tailFound)
      assetsLocal empty stackAtPublic capacity stillDecodes fits nonempty
  exact ⟨entryTail, tail, account, publicState, publicRest, aggregationRest, tailFound, accountValue, execution,
    callerLocal, accountLocal, spokeLocal, assetsLocal, auth, events, classic, stillDecodes,
    throughGuard.trans throughBatch⟩

/-- An empty ABI asset vector reaches the first contract rejection after
    the real pause, authorization, and flash checks. The released guest traps
    with Error(Contract, 16) and emits no events before the error. -/
theorem loaded_supply_source_account_empty_batch_rejects {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (aggregationChecked : SupplyAggregation.controllerSupplyAggregationChecked artifact.core = true)
    (failChecked : ContractError.failWrapperChecked ContractError.controllerSite artifact.core = true)
    (entryChecked : SupplyExport.controllerSupplyEntryChecked artifact.core = true)
    (pauseChecked : SupplyExport.controllerSupplyPauseEntryChecked artifact.core = true)
    (branchChecked : SupplyPause.controllerSupplyPauseBranchChecked artifact.core = true)
    (readerChecked : PauseReader.controllerPauseReaderChecked artifact.core = true)
    (builderChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (vectorImport : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryExport : artifact.core.exports.any (fun item => item.name == "memory" &&
      item.kind == .memory && item.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State) (args : SupplyExport.Arguments)
    (fuel : Nat) (memory : MemoryState)
    (stack : inst.globals[0]? = some (.i32 16384))
    (visible : inst.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (literal : PauseSymbol.PauseBytes memory) (capacity : 12 ≤ limits.locals) (room : initial.objects.size + 2 < 2^31)
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.core initial.objects args.account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (authorizationChecked : SupplyAuthorization.controllerSupplyAuthorizationChecked artifact.core = true)
    (flashGuardChecked : SupplyFlashRead.controllerSupplyFlashGuardChecked artifact.core = true)
    (flashBuilderChecked : SupplyFlashBuilder.controllerFlashBuilderChecked artifact.core = true)
    (flashLiteral : SymbolCodec.newFromLinearMemory (some memory) 17423 16 = .ok SupplyFlashSymbol.label)
    (flashReadable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (flashAbsent : initial.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none)
    (caller : GuestObjects.Account) (callerAccount : GuestObjects.readAccount initial.objects args.caller = .ok caller)
    (unsigned : initial.signedAuthorization = none)
    (authorized : SourceAccountAuth.State)
    (grant : SourceAccountAuth.authorize initial.auth caller .current = .ok authorized)
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (assetVector : GuestObjects.vectorEntries initial.objects args.assets = .ok [])
    (unpaused : flag.getD false = false)
    (canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ entryTail steps final,
      VM.Terminates (VM.step artifact.core callback limits)
        (SupplyExport.entryState inst initial args entryTail) steps (.error (.hostError 0 16)) final ∧
      final.host.auth = authorized ∧ final.host.events = initial.events ∧ final.host.classic = initial.classic ∧
      (steps ≤ fuel → VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits =
        (.error (.hostError 0 16), final.host)) := by
  intro callback
  obtain ⟨entryTail, tail, account, publicState, tailFound, _, execution, throughGuard, code,
    _, _, _, assetsLocal, empty, stackAtPublic, publicMemory, objects, auth, _, events, classic⟩ :=
    SupplyPublicUnpaused.loaded_supply_unpaused_source_account_passes_flash_guard artifact entryChecked pauseChecked
      branchChecked readerChecked builderChecked balance vectorImport memoryExport ctx nested limits inst initial args
      fuel memory stack visible memorySize literal (by omega) room callerTagged decodable spokeTagged assetsTagged
      authorizationChecked flashGuardChecked flashBuilderChecked flashLiteral flashReadable flashAbsent caller callerAccount
      unsigned authorized grant flag source deadline unpaused canonical stored
  have stillDecodes : GuestObjects.vectorEntries publicState.host.objects args.assets = .ok [] := by
    rw [objects]
    apply SupplyUnpaused.vector_survives_append
    apply SupplyUnpaused.vector_survives_append
    apply SupplyUnpaused.vector_survives_append
    exact assetVector
  obtain ⟨publicMem, memVisible, memSize, _⟩ := publicMemory
  have diagnosticReadable : ∃ diagnostic, Memory.loadU 32 1 publicMem.bytes 19000 0 = .ok diagnostic := by
    unfold Memory.loadU Memory.load
    have bounds : Memory.effectiveAddress (19000 : BitVec 32) 0 + 1 ≤ publicMem.bytes.size := by rw [memSize]; decide
    dsimp only
    rw [ite_eq_left bounds]
    exact ⟨_, rfl⟩
  obtain ⟨diagnostic, diagnosticRead⟩ := diagnosticReadable
  obtain ⟨_, final, terminal, unchanged, _⟩ :=
    SupplyAggregation.loaded_supply_empty_batch_rejects artifact aggregationChecked failChecked ctx nested limits
      publicState args.assets (16384 - 320) publicMem diagnostic (by rw [code]; exact tailFound)
      assetsLocal empty stackAtPublic capacity stillDecodes memVisible diagnosticRead
  obtain ⟨steps, terminates⟩ := throughGuard.thenTerminates terminal
  refine ⟨entryTail, steps, final, terminates, ?_, ?_, ?_, ?_⟩
  · exact (congrArg GuestLedger.State.auth unchanged).trans auth
  · exact (congrArg GuestLedger.State.events unchanged).trans events
  · exact (congrArg GuestLedger.State.classic unchanged).trans classic
  · intro enough
    rw [execution, terminates.run_eq enough]

/-- For a prepared request using the pinned Controller Wasm, the empty
    batch returns the exact contract error. The outer transaction discards
    the in-frame source grant consumption and restores the full ledger. -/
theorem linked_supply_source_account_empty_batch_rejects
    (registry : LinkedLedger.Registry 28) (artifact : LinkedLedger.Artifact 28)
    (pinned : artifact.hash = SupplyPaused.releasedControllerHash)
    (aggregationChecked : SupplyAggregation.controllerSupplyAggregationChecked artifact.loaded.core = true)
    (failChecked : ContractError.failWrapperChecked ContractError.controllerSite artifact.loaded.core = true)
    (entryChecked : SupplyExport.controllerSupplyEntryChecked artifact.loaded.core = true)
    (pauseChecked : SupplyExport.controllerSupplyPauseEntryChecked artifact.loaded.core = true)
    (branchChecked : SupplyPause.controllerSupplyPauseBranchChecked artifact.loaded.core = true)
    (readerChecked : PauseReader.controllerPauseReaderChecked artifact.loaded.core = true)
    (builderChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.loaded.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.loaded.core = true)
    (vectorImport : BalanceRequest.controllerBalanceVectorImportChecked artifact.loaded.core = true)
    (memoryExport : artifact.loaded.core.exports.any (fun item => item.name == "memory" &&
      item.kind == .memory && item.index == 0) = true)
    (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request)
    (inst : VM.Instance) (initial : GuestLedger.State) (args : SupplyExport.Arguments) (memory : MemoryState)
    (name : request.functionName = "supply")
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (args.words, initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (initialized : VM.instantiate artifact.loaded.core = .ok inst)
    (abi : LinkedLedger.checkExport artifact.loaded.core request.functionName args.words.size = .ok ())
    (stack : inst.globals[0]? = some (.i32 16384))
    (visible : inst.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (literal : PauseSymbol.PauseBytes memory) (room : initial.objects.size + 2 < 2^31)
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.loaded.core initial.objects args.account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (authorizationChecked : SupplyAuthorization.controllerSupplyAuthorizationChecked artifact.loaded.core = true)
    (flashGuardChecked : SupplyFlashRead.controllerSupplyFlashGuardChecked artifact.loaded.core = true)
    (flashBuilderChecked : SupplyFlashBuilder.controllerFlashBuilderChecked artifact.loaded.core = true)
    (flashLiteral : SymbolCodec.newFromLinearMemory (some memory) 17423 16 = .ok SupplyFlashSymbol.label)
    (flashReadable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (flashAbsent : initial.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none)
    (caller : GuestObjects.Account) (callerAccount : GuestObjects.readAccount initial.objects args.caller = .ok caller)
    (unsigned : initial.signedAuthorization = none)
    (authorized : SourceAccountAuth.State)
    (grant : SourceAccountAuth.authorize initial.auth caller .current = .ok authorized)
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (assetVector : GuestObjects.vectorEntries initial.objects args.assets = .ok [])
    (unpaused : flag.getD false = false)
    (canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx
      (LinkedLedger.runChild registry ctx fuel maxChildDepth)
    LinkedLedger.codeHash artifact.bytes = SupplyPaused.releasedControllerHash ∧
    ∃ entryTail steps final,
      VM.Terminates (VM.step artifact.loaded.core callback {})
        (SupplyExport.entryState inst initial args entryTail) steps (.error (.hostError 0 16)) final ∧
      final.host.auth = authorized ∧ final.host.events = initial.events ∧ final.host.classic = initial.classic ∧
      (steps ≤ fuel →
        LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 0 16) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error (.hostError 0 16), ledger)) := by
  intro callback
  let nested := LinkedLedger.runChild registry ctx fuel maxChildDepth
  obtain ⟨entryTail, steps, final, terminates, auth, events, classic, evaluated⟩ :=
    loaded_supply_source_account_empty_batch_rejects artifact.loaded aggregationChecked failChecked entryChecked
      pauseChecked branchChecked readerChecked builderChecked balance vectorImport memoryExport ctx nested {}
      inst initial args fuel memory stack visible memorySize literal (by decide) room callerTagged decodable
      spokeTagged assetsTagged authorizationChecked flashGuardChecked flashBuilderChecked flashLiteral flashReadable
      flashAbsent caller callerAccount unsigned authorized grant flag source deadline assetVector unpaused canonical stored
  refine ⟨artifact.hash_matches.symm.trans pinned, entryTail, steps, final, terminates, auth, events, classic, ?_⟩
  intro enough
  have validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok "supply".toUTF8 := by
    rw [name]
    rfl
  have publicName : request.functionName.startsWith "__" = false := by
    rw [name, String.startsWith_string_eq_false_iff]
    decide
  have invoked := LinkedLedger.runExport_resolvedWasm registry ctx fuel maxChildDepth ledger
    request artifact args.words initial inst "supply".toUTF8 validName publicName prepared resolved linked initialized abi
  dsimp only at invoked
  rw [name] at invoked
  let execution := VM.runExportOnInstance artifact.loaded.core inst callback initial "supply" args.words fuel
  change _ = (execution.1.mapError LinkedLedger.vmTrap).bind
    (fun returned => GuestLedger.finishInvocation returned execution.2) at invoked
  have result : execution.1 = .error (.hostError 0 16) := congrArg Prod.fst (evaluated enough)
  rw [result] at invoked
  have failed : LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 0 16) := by
    simpa [LinkedLedger.vmTrap, Except.mapError, Except.bind] using invoked
  exact ⟨failed, Transaction.step_error _ _ _ _ failed⟩

end LendingController.SupplyPublicBatch

#audit_soroban_theorem LendingController.SupplyPublicBatch.loaded_supply_source_account_reaches_nonempty_aggregation

#audit_soroban_theorem LendingController.SupplyPublicBatch.loaded_supply_source_account_empty_batch_rejects

#audit_soroban_theorem LendingController.SupplyPublicBatch.linked_supply_source_account_empty_batch_rejects
