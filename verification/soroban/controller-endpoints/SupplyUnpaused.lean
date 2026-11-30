import PauseKeyBuilder
import SupplyPause

namespace LendingController.SupplyUnpaused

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

/-- The actual f355 entry returns to the saved Supply caller when the
    instance pause key is absent or contains canonical false. The key
    allocation and executable-reference projections are explicit. -/
theorem loaded_helper_resumes_unpaused {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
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
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (unpaused : flag.getD false = false)
    (canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (stored : state.host.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩))
    (code : state.frame.code = .call 427 :: (SupplyPause.pauseDecision state state false).frame.code)
    (stackEmpty : state.frame.stack = [])
    (returnsVoid : state.frame.result = none)
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ objects contents,
      objects = state.host.objects.push (.vector [⟨.symbol "Paused".toUTF8, some PauseKeyVector.pausedSymbolWire⟩]) ∧
      contents.size = memory.bytes.size ∧
      (∀ boundary, (pointer - 16 - 16).toNat + 16 ≤ boundary → (pointer - 16).toNat + 16 ≤ boundary →
        PauseKeyBuilder.agreesFrom memory.bytes contents boundary) ∧
      VM.Advances (VM.step artifact.core callback limits) state
        {state with
          frame := caller
          callers
          «host» := if flag.isSome then
            PauseStorage.afterRead (PauseStorage.afterRead {state.host with objects})
            else PauseStorage.afterRead {state.host with objects}
          inst := {state.inst with memory := some {memory with bytes := contents}}} := by
  intro callback
  let step := VM.step artifact.core callback limits
  let tail := (SupplyPause.pauseDecision state state false).frame.code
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
  obtain ⟨keyWire, objects, contents, appended, key, sameSize, memPreserves, builds⟩ :=
    PauseKeyBuilder.loaded_pause_key_builder_returns artifact builderCheck balance vectorImport memoryExport
      ctx nested limits builderBase pointer memory decl globalFound mutable typed stackValue visible read
      scratchFits innerFits wireFits capacity room savedReader readerBase.callers rfl
  let after : VM.State GuestLedger.State := {readerBase with
    «host» := {state.host with objects}
    inst := {state.inst with memory := some {memory with bytes := contents}}}
  have buildsKey : VM.Advances step ready (PauseReader.afterKeyState after keyWire) :=
    .next entersBuilder builds
  have readySlot : after.host.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩) := stored
  have reads := PauseReader.loaded_pause_reader_returns_effective_flag artifact readerCheck ctx nested limits
    after keyWire pauseCaller state.callers flag deadline source canonical rfl key readySlot (by omega)
  let readHost := if flag.isSome then
    PauseStorage.afterRead (PauseStorage.afterRead {state.host with objects})
    else PauseStorage.afterRead {state.host with objects}
  let readState := {state with
    «host» := readHost
    inst := {state.inst with memory := some {memory with bytes := contents}}}
  change VM.Advances step (PauseReader.afterKeyState after keyWire)
    (SupplyPause.pauseDecision state readState (flag.getD false)) at reads
  rw [unpaused] at reads
  have resume := SupplyPause.loaded_supply_unpaused_resumes artifact ctx nested limits
    state readState caller callers returnsVoid saved
  exact ⟨objects, contents, appended, sameSize, memPreserves,
    .next entersReader (.next seesBuilder (buildsKey.trans (reads.trans resume)))⟩

/-- Appending to the invocation-local object table preserves a previously
    validated handle and its exact object. -/
theorem lookup_survives_append (objects : GuestObjects.Table) (appended object : GuestObjects.Object)
    (wire : BitVec 64) (before : GuestObjects.lookup objects wire = .ok object) :
    GuestObjects.lookup (objects.push appended) wire = .ok object := by
  let index := (Value.major wire).toNat / 2
  have oneObject : objects[index]? ≠ none := by
    intro missing
    unfold GuestObjects.lookup at before
    dsimp only at before
    change objects[(Value.major wire).toNat / 2]? = none at missing
    simp [missing] at before
    split at before <;> contradiction
  obtain ⟨entry, found⟩ := Option.ne_none_iff_exists'.mp oneObject
  have older : index < objects.size := (Array.getElem?_eq_some_iff.mp found).1
  have aligned : (objects.push appended)[index]? = objects[index]? :=
    (Array.getElem?_push_lt older).trans (Array.getElem?_eq_getElem older).symm
  unfold GuestObjects.lookup at before ⊢
  change (objects.push appended)[(Value.major wire).toNat / 2]? =
    objects[(Value.major wire).toNat / 2]? at aligned
  simpa only [aligned] using before

/-- Appending a guest object leaves any already validated account handle
    resolvable to the same account. -/
theorem caller_account_survives_append (objects : GuestObjects.Table) (appended : GuestObjects.Object)
    (wire : BitVec 64) (account : GuestObjects.Account)
    (before : GuestObjects.readAccount objects wire = .ok account) :
    GuestObjects.readAccount (objects.push appended) wire = .ok account := by
  unfold GuestObjects.readAccount at before ⊢
  cases found : GuestObjects.lookup objects wire with
  | error trap => simp [found, Bind.bind, Except.bind] at before
  | ok object =>
    rw [lookup_survives_append objects appended object wire found]
    simpa only [found] using before

/-- Appending a guest object leaves a validated asset vector and its entries
    reachable from the original wire handle. -/
theorem vector_survives_append (objects : GuestObjects.Table) (appended : GuestObjects.Object)
    (wire : BitVec 64) (entries : List GuestObjects.VectorEntry)
    (before : GuestObjects.vectorEntries objects wire = .ok entries) :
    GuestObjects.vectorEntries (objects.push appended) wire = .ok entries := by
  unfold GuestObjects.vectorEntries at before ⊢
  cases found : GuestObjects.lookup objects wire with
  | error trap => simp [found, Bind.bind, Except.bind] at before
  | ok object =>
    rw [lookup_survives_append objects appended object wire found]
    simpa only [found] using before

end LendingController.SupplyUnpaused

#audit_soroban_theorem LendingController.SupplyUnpaused.loaded_helper_resumes_unpaused
#audit_soroban_theorem LendingController.SupplyUnpaused.caller_account_survives_append

#audit_soroban_theorem LendingController.SupplyUnpaused.vector_survives_append
