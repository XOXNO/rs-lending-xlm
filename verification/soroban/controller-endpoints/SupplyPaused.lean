import PauseKeyBuilder
import SupplyPause

namespace LendingController.SupplyPaused

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private theorem checked_reader {wasm : Module} (checked : PauseReader.controllerPauseReaderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 427 ∧ VM.functionType wasm 427 = .ok ⟨#[], some .i32⟩ ∧
      wasm.functions[427 - wasm.imports.size]? = some fn ∧ fn.locals = #[(1, .i64)] ∧
      fn.body = [.block none (.call 448 :: PauseReader.readerAfterKey), .unreachable] := by
  obtain ⟨fn, found, locals, code⟩ := PauseReader.checked_reader_code checked
  simp only [PauseReader.controllerPauseReaderChecked, Bool.and_eq_true] at checked
  obtain ⟨_, defined, _, result⟩ := of_decide_eq_true checked.1.1.2
  have typed : VM.functionType wasm 427 = .ok ⟨#[], some .i32⟩ := by
    cases actual : VM.functionType wasm 427 <;> simp_all [Except.toOption]
  exact ⟨fn, defined, typed, found, locals, code⟩

/-- The actual f355 entry invokes f427, which builds and reads the protected
    instance key. On a canonical true row it returns true to f355 before
    the pause branch evaluates. -/
theorem loaded_helper_reads_paused {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (readerCheck : PauseReader.controllerPauseReaderChecked artifact.core = true)
    (builderCheck : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (vectorImport : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryExport : artifact.core.exports.any (fun item => item.name == "memory" &&
      item.kind == .memory && item.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (memory : MemoryState)
    (decl : Global) (globalFound : artifact.core.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (stackValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory) (read : PauseSymbol.PauseBytes memory)
    (scratchFits : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (innerFits : (pointer - 16 - 16).toNat + 16 ≤ memory.bytes.size)
    (wireFits : (pointer - 16).toNat + 8 < 2^32)
    (capacity : 7 ≤ limits.locals) (room : state.host.objects.size < 2^31)
    (source : Option (BitVec 64)) (deadline : Option UInt32)
    (canonical : PauseStorage.CanonicalBoolSource true source)
    (stored : state.host.store (ctx.storage.slot .instance PauseStorage.key) =
      some ⟨⟨.bool true, source⟩, deadline⟩)
    (code : state.frame.code = .call 427 :: (SupplyPause.pauseDecision state state true).frame.code)
    (stackEmpty : state.frame.stack = []) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ objects contents,
      contents.size = memory.bytes.size ∧
      VM.Advances (VM.step artifact.core callback limits) state
        (SupplyPause.pauseDecision state
          {state with
            «host» := PauseStorage.afterRead (PauseStorage.afterRead {state.host with objects})
            inst := {state.inst with memory := some {memory with bytes := contents}}} true) := by
  intro callback
  let step := VM.step artifact.core callback limits
  let tail := (SupplyPause.pauseDecision state state true).frame.code
  let pauseCaller : VM.Frame := {state.frame with code := tail, stack := []}
  let readerBase := {state with callers := pauseCaller :: state.callers}
  let body : List Instr := [.block none (.call 448 :: PauseReader.readerAfterKey), .unreachable]
  let reader := {readerBase with frame := {result := some .i32, locals := #[.i64 0], code := body}}
  obtain ⟨readerFn, readerDefined, readerType, readerFound, readerLayout, readerCode⟩ :=
    checked_reader readerCheck
  have entersReader : step state = .next reader := by
    have invocation := VM.call_defined_step artifact.core callback limits state tail 427
      ⟨#[], some .i32⟩ readerFn readerDefined readerFound readerType
    have room : ¬ limits.locals < 1 := by omega
    have exactState : {state with frame := {state.frame with code := .call 427 :: tail, stack := []}} =
        state := by
      have bodyMatch : state.frame.code = .call 427 :: tail := code
      rw [← bodyMatch, ← stackEmpty]
    simp [stackEmpty, room, readerLayout, readerCode, ValType.zero] at invocation
    change step {state with frame := {state.frame with code := .call 427 :: tail, stack := []}} =
      .next reader at invocation
    rw [exactState] at invocation
    exact invocation
  let labels : List VM.Label := [⟨.block, none, [], [.unreachable]⟩]
  let ready := {reader with frame := {reader.frame with code := .call 448 :: PauseReader.readerAfterKey, labels}}
  have seesBuilder : step reader = .next ready := rfl
  let savedReader : VM.Frame := {ready.frame with code := PauseReader.readerAfterKey}
  let builderBase := {ready with callers := savedReader :: readerBase.callers}
  let startsBuilder := PauseKeyBuilder.builderEntryState builderBase
  obtain ⟨builderFn, builderDefined, builderType, builderFound, builderLayout, builderCode⟩ :=
    PauseKeyBuilder.checked_builder builderCheck
  have entersBuilder : step ready = .next startsBuilder := by
    have invocation := VM.call_defined_step artifact.core callback limits ready PauseReader.readerAfterKey
      448 ⟨#[], some .i64⟩ builderFn builderDefined builderFound builderType
    have room : ¬ limits.locals < 2 := by omega
    simp [ready, reader, readerBase, startsBuilder, builderBase, savedReader,
      PauseKeyBuilder.builderEntryState, ValType.zero, builderLayout, builderCode, room] at invocation ⊢
    exact invocation
  obtain ⟨keyWire, objects, contents, _, key, sameSize, _, builds⟩ :=
    PauseKeyBuilder.loaded_pause_key_builder_returns artifact builderCheck balance vectorImport memoryExport
      ctx nested limits builderBase pointer memory decl globalFound mutable typed stackValue visible read
      scratchFits innerFits wireFits capacity room savedReader readerBase.callers rfl
  let after : VM.State GuestLedger.State := {readerBase with
    «host» := {state.host with objects}
    inst := {state.inst with memory := some {memory with bytes := contents}}}
  have buildsKey : VM.Advances step ready (PauseReader.afterKeyState after keyWire) :=
    .next entersBuilder builds
  have readySlot : after.host.store (ctx.storage.slot .instance PauseStorage.key) =
      (some true).map (fun flag => ⟨⟨.bool flag, source⟩, deadline⟩) := stored
  have reads := PauseReader.loaded_pause_reader_returns_effective_flag artifact readerCheck ctx nested limits
    after keyWire pauseCaller state.callers (some true) deadline source
    (fun flag equal => by cases equal; exact canonical) rfl key readySlot (by omega)
  refine ⟨objects, contents, sameSize, ?_⟩
  exact .next entersReader (.next seesBuilder (buildsKey.trans reads))

private def literalByte (memory : MemoryState) (offset : BitVec 32) (value : BitVec 32) : Prop :=
  (Memory.loadU 32 1 memory.bytes offset 0).toOption = some value

private def initializedChecked (wasm : Module) : Bool :=
  match VM.instantiate wasm with
  | .error _ => false
  | .ok inst =>
    decide (inst.globals[0]? = some (.i32 16384)) &&
      inst.memory.any fun memory =>
        decide (memory.bytes.size = 65536 ∧
          (Memory.loadU 32 1 memory.bytes 22016 0).toOption = some 80 ∧
          (Memory.loadU 32 1 memory.bytes 22017 0).toOption = some 97 ∧
          (Memory.loadU 32 1 memory.bytes 22018 0).toOption = some 117 ∧
          (Memory.loadU 32 1 memory.bytes 22019 0).toOption = some 115 ∧
          (Memory.loadU 32 1 memory.bytes 22020 0).toOption = some 101 ∧
          (Memory.loadU 32 1 memory.bytes 22021 0).toOption = some 100)

private theorem checked_initialized {wasm : Module} {inst : VM.Instance}
    (checked : initializedChecked wasm = true) (init : VM.instantiate wasm = .ok inst) :
    inst.globals[0]? = some (.i32 16384) ∧
      ∃ memory, inst.memory = some memory ∧ memory.bytes.size = 65536 ∧ PauseSymbol.PauseBytes memory := by
  rw [initializedChecked, init] at checked
  obtain ⟨stack, contents⟩ := Bool.and_eq_true_iff.mp checked
  have read {memory : MemoryState} {offset value : BitVec 32}
      (found : literalByte memory offset value) : Memory.loadU 32 1 memory.bytes offset 0 = .ok value := by
    unfold literalByte at found
    cases valueAt : Memory.loadU 32 1 memory.bytes offset 0 <;> simp_all [Except.toOption]
  refine ⟨of_decide_eq_true stack, ?_⟩
  cases visible : inst.memory with
  | none => simp [visible] at contents
  | some memory =>
    simp only [visible, Option.any_some] at contents
    obtain ⟨size, b1, b2, b3, b4, b5, b6⟩ := of_decide_eq_true contents
    exact ⟨memory, rfl, size, ⟨read b1, read b2, read b3, read b4, read b5, read b6⟩⟩

/-- Code and initialized resource checks for the public paused proof.
    Linking and raw request preparation are checked by the linked entry. -/
def controllerSupplyPausedChecked (wasm : Module) : Bool :=
  SupplyExport.controllerSupplyEntryChecked wasm &&
  SupplyExport.controllerSupplyPauseEntryChecked wasm &&
  SupplyPause.controllerSupplyPauseBranchChecked wasm &&
  PauseReader.controllerPauseReaderChecked wasm &&
  PauseKeyBuilder.controllerPauseKeyBuilderChecked wasm &&
  BalanceRequest.controllerBalanceRequestsChecked wasm &&
  BalanceRequest.controllerBalanceVectorImportChecked wasm &&
  wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0) &&
  initializedChecked wasm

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

private theorem diagnostic_is_readable (memory : MemoryState) (fits : 21967 ≤ memory.bytes.size) :
    ∃ diagnostic, Memory.loadU 32 1 memory.bytes 21966 0 = .ok diagnostic := by
  unfold Memory.loadU Memory.load
  have address : Memory.effectiveAddress (21966 : BitVec 32) 0 + 1 ≤ memory.bytes.size := fits
  dsimp only
  rw [ite_eq_left address]
  exact ⟨_, rfl⟩

/-- Starting with the initialized release Wasm and a wire-admitted invocation,
    a canonical true instance row reaches the exact contract pause error.
    The trace never consumes authorization or emits events. VM fuel must
    cover the witnessed number of actual steps to observe this error. -/
theorem loaded_supply_paused {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerSupplyPausedChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State) (args : SupplyExport.Arguments) (fuel : Nat)
    (initialized : VM.instantiate artifact.core = .ok inst)
    (capacity : 7 ≤ limits.locals) (room : initial.objects.size < 2^31)
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.core initial.objects args.account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (source : Option (BitVec 64)) (deadline : Option UInt32)
    (canonical : PauseStorage.CanonicalBoolSource true source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      some ⟨⟨.bool true, source⟩, deadline⟩) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ rest steps final,
      VM.Terminates (VM.step artifact.core callback limits)
        (SupplyExport.entryState inst initial args rest) steps (.error (.hostError 0 1000)) final ∧
      final.host.auth = initial.auth ∧ final.host.signedAuthorization = initial.signedAuthorization ∧
      final.host.delegatedAuth = initial.delegatedAuth ∧ final.host.events = initial.events ∧
      final.host.classic = initial.classic ∧
      (steps ≤ fuel → VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits =
        (.error (.hostError 0 1000), final.host)) := by
  intro callback
  simp only [controllerSupplyPausedChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨⟨⟨⟨⟨⟨entryCheck, pauseCheck⟩, branchCheck⟩, readerCheck⟩, builderCheck⟩, balance⟩,
    vectorImport⟩, memoryExport⟩, initCheck⟩ := checked
  obtain ⟨stack, memory, visible, memorySize, literal⟩ := checked_initialized initCheck initialized
  have decoderRoom : (16384#32 - 320).toNat + 16 ≤ memory.bytes.size := by rw [memorySize]; decide
  obtain ⟨rest, tail, body, account, flagBytes, valueBytes, scratchBytes, _, helper,
    _, evaluated, flagged, saved, marked, reached⟩ :=
    SupplyExport.loaded_supply_enters_pause_helper artifact entryCheck pauseCheck ctx nested limits
      inst initial args 16384 fuel memory stack (by omega) callerTagged decodable visible decoderRoom spokeTagged assetsTagged
  have bodyMatch := Option.some.inj (helper.symm.trans (SupplyPause.checked_pause_body branchCheck))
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
    (SupplyExport.entryState inst initial args rest) true).frame.code)
  let state := SupplyExport.pauseHelperState inst initial args 16384 account
    (SupplyExport.postPauseAuthorizationPrefix ++ tail) helperBody scratchMemory
  have globalExists : 0 < inst.globals.size := (Array.getElem?_eq_some_iff.mp stack).1
  have stackAtHelper : state.inst.globals[0]? = some (.i32 pointer) :=
    Array.getElem?_setIfInBounds_self_of_lt globalExists
  have scratchFits : (pointer - 16).toNat + 16 ≤ scratchMemory.bytes.size := by rw [scratchLength]; decide
  have innerFits : (pointer - 16 - 16).toNat + 16 ≤ scratchMemory.bytes.size := by rw [scratchLength]; decide
  obtain ⟨decl, globalFound, mutable, typed⟩ := SupplyExport.checked_supply_stack_global entryCheck
  obtain ⟨objects, contents, sameSize, checkedPaused⟩ :=
    loaded_helper_reads_paused artifact readerCheck builderCheck balance vectorImport memoryExport ctx nested limits
      state pointer scratchMemory decl globalFound mutable typed stackAtHelper rfl scratchLiteral scratchFits
      innerFits (by decide) capacity room source deadline canonical stored rfl rfl
  let finishedMemory := {memory with bytes := contents}
  let readState := {state with
    «host» := PauseStorage.afterRead (PauseStorage.afterRead {state.host with objects})
    inst := {state.inst with memory := some finishedMemory}}
  have diagFits : 21967 ≤ finishedMemory.bytes.size := by
    change 21967 ≤ contents.size
    rw [sameSize, scratchLength]
    decide
  obtain ⟨diagnostic, readable⟩ := diagnostic_is_readable finishedMemory diagFits
  obtain ⟨final, fails, unchanged, _⟩ := SupplyPause.loaded_supply_pause_branch_rejects artifact branchCheck
    ctx nested limits state readState finishedMemory diagnostic rfl readable (by omega)
  obtain ⟨steps, trace⟩ := (reached.trans checkedPaused).thenTerminates fails
  refine ⟨rest, steps, final, trace, ?_, ?_, ?_, ?_, ?_, ?_⟩
  · rw [unchanged]
    rfl
  · rw [unchanged]
    rfl
  · rw [unchanged]
    rfl
  · rw [unchanged]
    rfl
  · rw [unchanged]
    rfl
  · intro enough
    rw [evaluated, trace.run_eq enough]

/-- Controller Wasm hash from the v2.1.0 release manifest. -/
def releasedControllerHash : ContractTtl.Hash :=
  0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b

/-- A prepared public Supply request resolved to the pinned Controller
    release fails at the pause check before consuming authorization on
    any admitted argument encoding. The exact contract error is 1000 and
    the outer transaction retains the entire input ledger. -/
theorem linked_supply_paused
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request) (artifact : LinkedLedger.Artifact 28)
    (initial : GuestLedger.State) (args : SupplyExport.Arguments) (inst : VM.Instance)
    (name : request.functionName = "supply")
    (pin : artifact.hash = releasedControllerHash)
    (checked : controllerSupplyPausedChecked artifact.loaded.core = true)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic =
      .ok (args.words, initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (initialized : VM.instantiate artifact.loaded.core = .ok inst)
    (abi : LinkedLedger.checkExport artifact.loaded.core request.functionName args.words.size = .ok ())
    (room : initial.objects.size < 2^31)
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.loaded.core initial.objects args.account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (source : Option (BitVec 64)) (deadline : Option UInt32)
    (canonical : PauseStorage.CanonicalBoolSource true source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      some ⟨⟨.bool true, source⟩, deadline⟩) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx
      (LinkedLedger.runChild registry ctx fuel maxChildDepth)
    LinkedLedger.codeHash artifact.bytes = releasedControllerHash ∧
    ∃ rest steps final,
      VM.Terminates (VM.step artifact.loaded.core callback {})
        (SupplyExport.entryState inst initial args rest) steps (.error (.hostError 0 1000)) final ∧
      final.host.auth = initial.auth ∧ final.host.signedAuthorization = initial.signedAuthorization ∧
      final.host.delegatedAuth = initial.delegatedAuth ∧ final.host.events = initial.events ∧
      final.host.classic = initial.classic ∧
      (steps ≤ fuel →
        LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 0 1000) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error (.hostError 0 1000), ledger)) := by
  intro callback
  let nested := LinkedLedger.runChild registry ctx fuel maxChildDepth
  obtain ⟨rest, steps, final, trace, auth, signed, delegated, events, classic, evaluated⟩ :=
    loaded_supply_paused artifact.loaded checked ctx nested {} inst initial args fuel initialized
      (by decide) room callerTagged decodable spokeTagged assetsTagged source deadline canonical stored
  refine ⟨artifact.hash_matches.symm.trans pin, rest, steps, final, trace, auth, signed, delegated, events, classic, ?_⟩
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
  have result : execution.1 = .error (.hostError 0 1000) :=
    congrArg Prod.fst (evaluated enough)
  rw [result] at invoked
  have failed : LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request =
      .error (.hostError 0 1000) := by
    simpa [LinkedLedger.vmTrap, Except.mapError, Except.bind] using invoked
  exact ⟨failed, Transaction.step_error _ _ _ _ failed⟩

end LendingController.SupplyPaused

#audit_soroban_theorem LendingController.SupplyPaused.loaded_helper_reads_paused
#audit_soroban_theorem LendingController.SupplyPaused.loaded_supply_paused
#audit_soroban_theorem LendingController.SupplyPaused.linked_supply_paused
