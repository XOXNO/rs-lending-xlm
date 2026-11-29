import SupplyFlashRead

namespace LendingController.SupplyPublicUnpaused

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private theorem load_byte_unchanged {before after : Memory.LinearMemory}
    {pointer offset read : BitVec 32} {width : Nat} {value : BitVec w}
    (written : Memory.store before pointer offset width value = .ok after)
    (outside : Memory.effectiveAddress pointer offset + width ≤ read.toNat)
    (fits : read.toNat + 1 ≤ before.size) :
    Memory.loadU 32 1 after read 0 = Memory.loadU 32 1 before read 0 := by
  obtain ⟨size, _, stable⟩ := Memory.store_spec written
  have addr : Memory.effectiveAddress read 0 = read.toNat := by simp [Memory.effectiveAddress]
  have available : read.toNat + 1 ≤ after.size := by omega
  have byteSame : Memory.readBytes after read.toNat 1 = Memory.readBytes before read.toNat 1 := by
    apply List.ext_getElem?
    intro index
    by_cases inSlice : index < 1
    · rw [Memory.readBytes_get available inSlice, Memory.readBytes_get fits inSlice]
      apply stable
      right
      omega
    · have short1 := Memory.readBytes_length fits
      have short2 := Memory.readBytes_length available
      rw [List.getElem?_eq_none (by omega), List.getElem?_eq_none (by omega)]
  simp only [Memory.loadU, Memory.load, addr, ite_eq_left available, ite_eq_left fits, byteSame]

private theorem stores_preserve_literal (memory : MemoryState) (updated : Memory.LinearMemory)
    (pointer offset : BitVec 32) (width : Nat) (value : BitVec w)
    (written : Memory.store memory.bytes pointer offset width value = .ok updated)
    (outside : Memory.effectiveAddress pointer offset + width ≤ 22016)
    (fits : 22022 ≤ memory.bytes.size) (read : PauseSymbol.PauseBytes memory) :
    PauseSymbol.PauseBytes {memory with bytes := updated} := by
  constructor <;> dsimp only
  · rw [load_byte_unchanged written (by exact outside) (by exact Nat.le_trans (by decide) fits)]
    exact read.capitalP
  · rw [load_byte_unchanged written (by exact Nat.le_trans outside (by decide)) (by exact Nat.le_trans (by decide) fits)]
    exact read.lowerA
  · rw [load_byte_unchanged written (by exact Nat.le_trans outside (by decide)) (by exact Nat.le_trans (by decide) fits)]
    exact read.lowerU
  · rw [load_byte_unchanged written (by exact Nat.le_trans outside (by decide)) (by exact Nat.le_trans (by decide) fits)]
    exact read.lowerS
  · rw [load_byte_unchanged written (by exact Nat.le_trans outside (by decide)) (by exact Nat.le_trans (by decide) fits)]
    exact read.lowerE
  · rw [load_byte_unchanged written (by exact Nat.le_trans outside (by decide)) (by exact fits)]
    exact read.lowerD

private theorem flash_literal_preserved {before after : MemoryState}
    (beforeFits : 17423 + 16 ≤ before.bytes.size) (afterFits : 17423 + 16 ≤ after.bytes.size)
    (same : PauseKeyBuilder.agreesFrom before.bytes after.bytes 17423) :
    SymbolCodec.newFromLinearMemory (some after) 17423 16 =
      SymbolCodec.newFromLinearMemory (some before) 17423 16 := by
  rw [SymbolCodec.new_from_linear_memory_preserves_bytes afterFits,
    SymbolCodec.new_from_linear_memory_preserves_bytes beforeFits]
  have bytes : Memory.readBytes after.bytes 17423 16 = Memory.readBytes before.bytes 17423 16 := by
    apply List.ext_getElem?
    intro index
    by_cases inside : index < 16
    · rw [Memory.readBytes_get afterFits inside, Memory.readBytes_get beforeFits inside, same _ (by omega)]
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length afterFits]; omega),
        List.getElem?_eq_none (by rw [Memory.readBytes_length beforeFits]; omega)]
  simp [BytesMemory.snapshot, bytes]

private theorem flash_slot_preserved (ctx : GuestLedger.Context) (state : GuestLedger.State) :
    (PauseStorage.afterRead state).store (ctx.storage.slot .temporary SupplyFlashSymbol.key) =
      state.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) :=
  GuestExecutableStorage.storage_projection_ordinary state.contractTtl state.store
    (ctx.storage.slot .temporary SupplyFlashSymbol.key) rfl

/-- An admitted public Supply invocation with an absent or canonically false
    pause slot returns from the actual pause helper to caller authorization.
    This trace preserves each input argument and stores the decoded account
    number in local 1, including an account ID that is zero for creation. -/
theorem loaded_supply_unpaused_enters_authorization {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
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
    (literal : PauseSymbol.PauseBytes memory) (capacity : 7 ≤ limits.locals) (room : initial.objects.size < 2^31)
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.core initial.objects args.account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (unpaused : flag.getD false = false)
    (canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ entryTail authorizationTail account final,
      SupplyExport.afterSupplyAuthorization artifact.core = some authorizationTail ∧
      SupplyExport.AccountIdValue initial.objects args.account account ∧
      VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits =
        (let (result, updated) :=
          VM.run artifact.core callback limits fuel (SupplyExport.entryState inst initial args entryTail)
         (result, updated.host)) ∧
      VM.Advances (VM.step artifact.core callback limits)
        (SupplyExport.entryState inst initial args entryTail) final ∧
      final.frame.code = SupplyExport.postPauseAuthorizationPrefix ++ authorizationTail ∧
      final.frame.locals[0]? = some (.i64 args.caller) ∧
      final.frame.locals[1]? = some (.i64 account) ∧
      final.frame.locals[2]? = some (.i64 args.spoke) ∧
      final.frame.locals[3]? = some (.i64 args.assets) ∧
      final.frame.stack = [] ∧
      final.inst.globals[0]? = some (.i32 (16384 - 320)) ∧
      (∃ finalMemory, final.inst.memory = some finalMemory ∧ finalMemory.bytes.size = 65536 ∧
        PauseKeyBuilder.agreesFrom memory.bytes finalMemory.bytes 17423 ∧
        SymbolCodec.newFromLinearMemory final.inst.memory 17423 16 =
          SymbolCodec.newFromLinearMemory (some memory) 17423 16) ∧
      final.host.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) =
        initial.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) ∧
      final.host.objects = initial.objects.push
        (.vector [⟨.symbol "Paused".toUTF8, some PauseKeyVector.pausedSymbolWire⟩]) ∧
      final.host.auth = initial.auth ∧
      final.host.signedAuthorization = initial.signedAuthorization ∧
      final.host.delegatedAuth = initial.delegatedAuth ∧
      final.host.events = initial.events ∧ final.host.classic = initial.classic := by
  intro callback
  have decoderRoom : (16384#32 - 320).toNat + 16 ≤ memory.bytes.size := by rw [memorySize]; decide
  obtain ⟨rest, tail, body, account, flagBytes, valueBytes, scratchBytes, identifiedTail, helper,
    accountValue, evaluated, flagged, saved, marked, reached⟩ :=
    SupplyExport.loaded_supply_enters_pause_helper artifact entryChecked pauseChecked ctx nested limits
      inst initial args 16384 fuel memory stack (by omega) callerTagged decodable visible decoderRoom spokeTagged assetsTagged
  have bodyMatch := Option.some.inj (helper.symm.trans (SupplyPause.checked_pause_body branchChecked))
  subst body
  have flagsSize := (Memory.store_spec flagged).1
  have valueSize := (Memory.store_spec saved).1
  have scratchSize := (Memory.store_spec marked).1
  let scratchMemory := {memory with bytes := scratchBytes}
  let flagMemory := {memory with bytes := flagBytes}
  let valueMemory := {memory with bytes := valueBytes}
  have flaggedLiteral : PauseSymbol.PauseBytes flagMemory :=
    stores_preserve_literal memory flagBytes (16384 - 320) 0 8 0 flagged (by decide)
      (by rw [memorySize]; decide) literal
  have valuedLiteral : PauseSymbol.PauseBytes valueMemory :=
    stores_preserve_literal flagMemory valueBytes (16384 - 320) 8 8 account saved (by decide)
      (by change 22022 ≤ flagBytes.size; rw [flagsSize, memorySize]; decide) flaggedLiteral
  have scratchLiteral : PauseSymbol.PauseBytes scratchMemory :=
    stores_preserve_literal valueMemory scratchBytes (16384 - 320) 0 4 4 marked (by decide)
      (by change 22022 ≤ valueBytes.size; rw [valueSize, flagsSize, memorySize]; decide) valuedLiteral
  have scratchLength : scratchMemory.bytes.size = 65536 :=
    scratchSize.trans (valueSize.trans (flagsSize.trans memorySize))
  let pointer : BitVec 32 := 16384 - 320
  let helperBody := (.call 427 :: (SupplyPause.pauseDecision (SupplyExport.entryState inst initial args rest)
    (SupplyExport.entryState inst initial args rest) false).frame.code)
  let continuation := SupplyExport.postPauseAuthorizationPrefix ++ tail
  let state := SupplyExport.pauseHelperState inst initial args 16384 account
    continuation helperBody scratchMemory
  let resume := SupplyExport.afterAccountDecoderState inst initial {args with account} 16384
    continuation scratchMemory
  have globalExists : 0 < inst.globals.size := (Array.getElem?_eq_some_iff.mp stack).1
  have stackAtHelper : state.inst.globals[0]? = some (.i32 pointer) :=
    Array.getElem?_setIfInBounds_self_of_lt globalExists
  have scratchFits : (pointer - 16).toNat + 16 ≤ scratchMemory.bytes.size := by rw [scratchLength]; decide
  have innerFits : (pointer - 16 - 16).toNat + 16 ≤ scratchMemory.bytes.size := by rw [scratchLength]; decide
  obtain ⟨decl, globalFound, mutable, typed⟩ := SupplyExport.checked_supply_stack_global entryChecked
  obtain ⟨objects, contents, appended, contentsSize, contentsPreserves, reachesAuth⟩ :=
    SupplyUnpaused.loaded_helper_resumes_unpaused artifact readerChecked builderChecked balance vectorImport
      memoryExport ctx nested limits state pointer scratchMemory decl globalFound mutable typed stackAtHelper
      rfl scratchLiteral scratchFits innerFits (by decide) capacity room
      flag source deadline unpaused canonical stored rfl rfl rfl resume.frame resume.callers rfl
  let final := {state with
    frame := resume.frame
    callers := resume.callers
    «host» := if flag.isSome then
      PauseStorage.afterRead (PauseStorage.afterRead {state.host with objects})
      else PauseStorage.afterRead {state.host with objects}
    inst := {state.inst with memory := some {scratchMemory with bytes := contents}}}
  let finalMemory := {scratchMemory with bytes := contents}
  have finalSize : finalMemory.bytes.size = 65536 := contentsSize.trans scratchLength
  have memoryAgrees : PauseKeyBuilder.agreesFrom memory.bytes finalMemory.bytes 17423 :=
    PauseKeyBuilder.agreesFrom_trans (PauseKeyBuilder.store_agreesFrom flagged (by decide))
      (PauseKeyBuilder.agreesFrom_trans (PauseKeyBuilder.store_agreesFrom saved (by decide))
        (PauseKeyBuilder.agreesFrom_trans (PauseKeyBuilder.store_agreesFrom marked (by decide))
          (contentsPreserves 17423 (by decide) (by decide))))
  have keepsFlashLiteral := flash_literal_preserved (before := memory) (after := finalMemory)
    (by rw [memorySize]; decide) (by rw [finalSize]; decide) memoryAgrees
  refine ⟨rest, tail, account, final, identifiedTail, accountValue, evaluated, reached.trans reachesAuth,
    rfl, rfl, rfl, rfl, rfl, rfl, stackAtHelper, ⟨finalMemory, rfl, finalSize, memoryAgrees, keepsFlashLiteral⟩, ?_⟩
  cases flag with
  | none => exact ⟨flash_slot_preserved ctx _, appended, rfl, rfl, rfl, rfl, rfl⟩
  | some value =>
    exact ⟨(flash_slot_preserved ctx _).trans (flash_slot_preserved ctx _), appended, rfl, rfl, rfl, rfl, rfl⟩

/-- An unpaused public invocation consumes the admitted unsigned source-account
    grant and reaches the flash guard. The original caller still decodes after
    the exact pause-key allocation, and the saved frame keeps all four arguments. -/
theorem loaded_supply_grants_source_authorization {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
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
    (literal : PauseSymbol.PauseBytes memory) (capacity : 7 ≤ limits.locals) (room : initial.objects.size < 2^31)
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.core initial.objects args.account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (authorizationChecked : SupplyAuthorization.controllerSupplyAuthorizationChecked artifact.core = true)
    (caller : GuestObjects.Account) (callerAccount : GuestObjects.readAccount initial.objects args.caller = .ok caller)
    (unsigned : initial.signedAuthorization = none)
    (authorized : SourceAccountAuth.State)
    (grant : SourceAccountAuth.authorize initial.auth caller .current = .ok authorized)
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (unpaused : flag.getD false = false)
    (canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ entryTail authorizationTail account publicState,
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
      publicState.frame.stack = [] ∧
      publicState.inst.globals[0]? = some (.i32 (16384 - 320)) ∧
      (∃ finalMemory, publicState.inst.memory = some finalMemory ∧ finalMemory.bytes.size = 65536 ∧
        PauseKeyBuilder.agreesFrom memory.bytes finalMemory.bytes 17423 ∧
        SymbolCodec.newFromLinearMemory publicState.inst.memory 17423 16 =
          SymbolCodec.newFromLinearMemory (some memory) 17423 16) ∧
      publicState.host.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) =
        initial.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) ∧
      publicState.host.objects = initial.objects.push
        (.vector [⟨.symbol "Paused".toUTF8, some PauseKeyVector.pausedSymbolWire⟩]) ∧
      publicState.host.delegatedAuth = initial.delegatedAuth ∧
      publicState.host.events = initial.events ∧ publicState.host.classic = initial.classic ∧
      VM.Advances (VM.step artifact.core callback limits)
        (SupplyExport.entryState inst initial args entryTail)
        (SupplyAuthorization.atFlashGuard publicState args.caller authorizationTail
          {publicState.host with auth := authorized}) := by
  intro callback
  obtain ⟨entryTail, authorizationTail, account, publicState, continuation, accountValue, evaluation, throughPause,
    code, callerLocal, accountLocal, spokeLocal, assetsLocal, empty, publicStack, publicMemory, flashSlot,
    appended, authUnchanged, unsignedUnchanged,
    delegated, events, classic⟩ :=
    loaded_supply_unpaused_enters_authorization artifact entryChecked pauseChecked branchChecked readerChecked
      builderChecked balance vectorImport memoryExport ctx nested limits inst initial args fuel memory stack
      visible memorySize literal capacity room callerTagged decodable spokeTagged assetsTagged flag source
      deadline unpaused canonical stored
  have callerStillDecodes : GuestObjects.readAccount publicState.host.objects args.caller = .ok caller := by
    rw [appended]
    exact SupplyUnpaused.caller_account_survives_append _ _ _ _ callerAccount
  have auth :=
    SupplyAuthorization.loaded_supply_source_authorization_reaches_flash_guard artifact authorizationChecked ctx
      nested limits publicState authorizationTail args.caller caller authorized continuation code callerLocal
      callerStillDecodes (unsignedUnchanged.trans unsigned)
      (by rw [authUnchanged]; exact grant) (by omega)
  exact ⟨entryTail, authorizationTail, account, publicState, continuation, accountValue, evaluation, callerLocal,
    accountLocal, spokeLocal, assetsLocal, empty, publicStack, publicMemory, flashSlot, appended, delegated,
    events, classic, throughPause.trans auth.2⟩

/-- The admitted unsigned source-account Supply reaches its exact released
    post-authorization body. Both pause and flash checks use the linked
    Controller and Host, with the actual decoded key and original arguments. -/
theorem loaded_supply_unpaused_source_account_passes_flash_guard {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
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
    (literal : PauseSymbol.PauseBytes memory) (capacity : 7 ≤ limits.locals) (room : initial.objects.size + 2 < 2^31)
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
    (unpaused : flag.getD false = false)
    (canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let pauseObjects := initial.objects.push
      (.vector [⟨.symbol "Paused".toUTF8, some PauseKeyVector.pausedSymbolWire⟩])
    let symbolWord := GuestObjects.reference pauseObjects.size 74
    let symbolObjects := pauseObjects.push (.symbol SupplyFlashSymbol.label)
    let objects := symbolObjects.push (.vector [⟨.symbol SupplyFlashSymbol.label, some symbolWord⟩])
    ∃ entryTail authorizationTail account final,
      SupplyExport.afterSupplyAuthorization artifact.core = some authorizationTail ∧
      SupplyExport.AccountIdValue initial.objects args.account account ∧
      VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits =
        (let (result, updated) :=
          VM.run artifact.core callback limits fuel (SupplyExport.entryState inst initial args entryTail)
         (result, updated.host)) ∧
      VM.Advances (VM.step artifact.core callback limits)
        (SupplyExport.entryState inst initial args entryTail) final ∧
      final.frame.code = authorizationTail ∧
      final.frame.locals[0]? = some (.i64 args.caller) ∧
      final.frame.locals[1]? = some (.i64 account) ∧
      final.frame.locals[2]? = some (.i64 args.spoke) ∧
      final.frame.locals[3]? = some (.i64 args.assets) ∧
      final.frame.stack = [] ∧
      final.inst.globals[0]? = some (.i32 (16384 - 320)) ∧
      (∃ finalMemory, final.inst.memory = some finalMemory ∧ finalMemory.bytes.size = 65536 ∧
        PauseKeyBuilder.agreesFrom memory.bytes finalMemory.bytes 17423) ∧
      final.host.objects = objects ∧
      final.host.auth = authorized ∧ final.host.delegatedAuth = initial.delegatedAuth ∧
      final.host.events = initial.events ∧ final.host.classic = initial.classic := by
  intro callback pauseObjects symbolWord symbolObjects objects
  obtain ⟨entryTail, tail, account, publicState, tailFound, accountValue, evaluation, callerLocal,
    accountLocal, spokeLocal, assetsLocal, empty, stackAtPublic, publicMemory, flashSlot, appended,
    delegated, events, classic, throughAuthorization⟩ :=
    loaded_supply_grants_source_authorization artifact entryChecked pauseChecked branchChecked readerChecked
      builderChecked balance vectorImport memoryExport ctx nested limits inst initial args fuel memory stack
      visible memorySize literal capacity (by omega) callerTagged decodable spokeTagged assetsTagged
      authorizationChecked caller callerAccount unsigned authorized grant flag source deadline unpaused canonical stored
  obtain ⟨guardMemory, visibleAtGuard, guardSize, memoryAgrees, literalAgrees⟩ := publicMemory
  obtain ⟨decl, globalFound, mutable, typed⟩ := SupplyExport.checked_supply_stack_global entryChecked
  let pointer : BitVec 32 := 16384 - 320
  let authHost := {publicState.host with auth := authorized}
  have roomAtGuard : authHost.objects.size + 1 < 2^31 := by
    change publicState.host.objects.size + 1 < 2^31
    rw [appended, Array.size_push]
    omega
  obtain ⟨bytes, finalSize, flashPreserves, throughFlashGuard⟩ :=
    SupplyFlashRead.loaded_supply_absent_flash_guard_returns artifact flashGuardChecked flashBuilderChecked
      balance vectorImport memoryExport ctx nested limits publicState args.caller tail authHost
      pointer guardMemory decl globalFound mutable typed stackAtPublic visibleAtGuard
      (literalAgrees.trans flashLiteral) (by rw [guardSize]; decide) (by rw [guardSize]; decide)
      (by decide) (by decide) capacity roomAtGuard flashReadable (flashSlot.trans flashAbsent)
  let symbolWire := GuestObjects.reference authHost.objects.size 74
  let flashObjects := (authHost.objects.push (.symbol SupplyFlashSymbol.label)).push
    (.vector [⟨.symbol SupplyFlashSymbol.label, some symbolWire⟩])
  let final := {publicState with
    frame := {publicState.frame with code := tail}
    inst := {publicState.inst with memory := some {guardMemory with bytes := bytes}}
    «host» := PauseStorage.afterRead {authHost with objects := flashObjects}}
  have keepsDataSection := PauseKeyBuilder.agreesFrom_trans memoryAgrees (flashPreserves 17423 (by decide) (by decide))
  refine ⟨entryTail, tail, account, final, tailFound, accountValue, evaluation,
    throughAuthorization.trans throughFlashGuard, rfl, callerLocal, accountLocal, spokeLocal, assetsLocal,
    empty, stackAtPublic, ⟨_, rfl, finalSize.trans guardSize, keepsDataSection⟩, ?_, rfl, delegated, events, classic⟩
  change flashObjects = objects
  dsimp only [flashObjects, symbolWire, authHost]
  rw [appended]

end LendingController.SupplyPublicUnpaused

#audit_soroban_theorem LendingController.SupplyPublicUnpaused.loaded_supply_unpaused_enters_authorization

#audit_soroban_theorem LendingController.SupplyPublicUnpaused.loaded_supply_grants_source_authorization

#audit_soroban_theorem LendingController.SupplyPublicUnpaused.loaded_supply_unpaused_source_account_passes_flash_guard
