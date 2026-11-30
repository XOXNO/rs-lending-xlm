import SupplyFlashRecord

namespace LendingController.SupplyFlashBuilder

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open PauseSymbol (steps_advance)
open PauseKeyBuilder (alloc16 release16 atGlobal)

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame
private def i32 (word : BitVec 32) : Instr := .const (.i32 word)
private def i64 (word : Word) : Instr := .const (.i64 word)
private def load64 (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)
private def load32 : Instr := .memory (.load .i32 4 false 2 0)

private def finishCode : List Instr := [.localGet 0, load64 8] ++ release16 0
private def afterRecord : List Instr :=
  [.localGet 0, load64 0, i64 1, .numeric (.rel .i64 .ne), .brIf 1]

private def constructVector : List Instr :=
  [.localGet 0, .localGet 0, load64 8, .call 333] ++ afterRecord

private def afterCopy : List Instr :=
  [.block none [.localGet 0, load32, .numeric (.eqz .i32), .ite none constructVector [], .unreachable]] ++
    finishCode

private def copyArgs : List Instr := [.localGet 0, i32 17423, i32 16]
private def builderBody : List Instr := alloc16 0 ++ copyArgs ++ [.call 332] ++ afterCopy
private def builderType : FuncType := ⟨#[], some .i64⟩

def controllerFlashBuilderChecked (wasm : Module) : Bool :=
  PauseKeyBuilder.controllerPauseKeyBuilderChecked wasm &&
  SupplyFlashSymbol.controllerFlashSymbolChecked wasm &&
  SupplyFlashRecord.controllerFlashRecordChecked wasm &&
  PauseKeyBuilder.functionChecked wasm 257 builderType #[(1, .i32), (1, .i64)] builderBody

def builderEntry (state : VM.State σ) : VM.State σ :=
  {state with frame := {result := some .i64, locals := #[.i32 0, .i64 0], code := builderBody}}

theorem checked_flash_builder {wasm : Module} (checked : controllerFlashBuilderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 257 ∧ VM.functionType wasm 257 = .ok builderType ∧
      wasm.functions[257 - wasm.imports.size]? = some fn ∧ fn.locals = #[(1, .i32), (1, .i64)] ∧ fn.body = builderBody :=
  PauseKeyBuilder.checked_function (Bool.and_eq_true_iff.mp checked).2

private theorem status32_after_zero_store {before after : Memory.LinearMemory} (pointer : BitVec 32)
    (bound : Memory.effectiveAddress pointer 0 + 4 ≤ after.size)
    (stored : Memory.store before pointer 0 8 (0#64) = .ok after) :
    Memory.loadU 32 4 after pointer 0 = .ok 0 := by
  obtain ⟨_, zeros, _⟩ := Memory.store_spec stored
  have zeroBytes : Memory.readBytes after (Memory.effectiveAddress pointer 0) 4 = List.replicate 4 0 := by
    apply List.ext_getElem?
    intro index
    by_cases inside : index < 4
    · rw [Memory.readBytes_get bound inside, zeros _ (by omega)]
      rw [List.getElem?_replicate, ite_eq_left inside]
      simp
    · have size := Memory.readBytes_length bound
      rw [List.getElem?_eq_none (by omega), List.getElem?_eq_none (by simp; omega)]
  unfold Memory.loadU Memory.load
  rw [ite_eq_left bound, zeroBytes]
  rfl

/-- The released f257 builder follows the real f332/f447 symbol path and
    f333/f95 vector path. The returned word decodes to the flash-session key.
    The only host effects are the exact symbol and vector object appends. -/
theorem loaded_flash_builder_returns_key {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerFlashBuilderChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (pointer : BitVec 32) (memory : MemoryState)
    (decl : Global) (globalFound : artifact.core.globals[0]? = some decl) (mutable : decl.mutable = true)
    (typed : decl.init.type = .i32) (stackValue : state.inst.globals[0]? = some (.i32 pointer))
    (visible : state.inst.memory = some memory)
    (literal : SymbolCodec.newFromLinearMemory state.inst.memory 17423 16 = .ok SupplyFlashSymbol.label)
    (scratchFits : (pointer - 16).toNat + 16 ≤ memory.bytes.size)
    (innerFits : (pointer - 16 - 16).toNat + 16 ≤ memory.bytes.size)
    (address : (pointer - 16 - 16 + 8).toNat = (pointer - 16 - 16).toNat + 8)
    (wireFits : (pointer - 16 - 16 + 8).toNat + 8 < 2^32)
    (capacity : 7 ≤ limits.locals) (room : state.host.objects.size + 1 < 2^31)
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let symbolWord := GuestObjects.reference state.host.objects.size 74
    let symbolObjects := state.host.objects.push (.symbol SupplyFlashSymbol.label)
    let keyWord := GuestObjects.reference symbolObjects.size 75
    let objects := symbolObjects.push (.vector [⟨.symbol SupplyFlashSymbol.label, some symbolWord⟩])
    ∃ contents, contents.size = memory.bytes.size ∧ GuestInt256.decode objects keyWord = .ok SupplyFlashSymbol.key ∧
      (∀ boundary, (pointer - 16).toNat + 16 ≤ boundary → (pointer - 16 - 16).toNat + 16 ≤ boundary →
        PauseKeyBuilder.agreesFrom memory.bytes contents boundary) ∧
      VM.Advances (VM.step artifact.core callback limits) (builderEntry state)
        {state with
          «host» := {state.host with objects}
          frame := {caller with stack := .i64 keyWord :: caller.stack}
          callers
          inst := {state.inst with memory := some {memory with bytes := contents}}} := by
  intro callback symbolWord symbolObjects keyWord objects
  let step := VM.step artifact.core callback limits
  let scratch := pointer - 16
  let entry := builderEntry state
  let allocated := atGlobal entry scratch
  let loc : Array SorobanLean.Wasm.Value := #[.i32 scratch, .i64 0]
  let ready := frame allocated loc (copyArgs ++ [.call 332] ++ afterCopy)
  have alloc : VM.Advances step entry ready := by
    have allocatedFrame := PauseKeyBuilder.alloc_stack artifact.core callback limits entry 0 pointer 0
      (copyArgs ++ [Instr.call 332] ++ afterCopy) decl globalFound mutable typed stackValue rfl
    exact allocatedFrame
  let atCopy := frame allocated loc (.call 332 :: afterCopy) [.i32 16, .i32 17423, .i32 scratch]
  have toCopy : VM.Advances step ready atCopy := steps_advance (count := 3) rfl
  let savedCopy := (frame allocated loc afterCopy).frame
  let copyBase := {allocated with callers := savedCopy :: state.callers}
  let copy := PauseKeyBuilder.symbolCopyEntry copyBase scratch 17423 16
  simp only [controllerFlashBuilderChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨copyChecked, symbolChecked⟩, recordChecked⟩, _⟩ := checked
  obtain ⟨copyFn, copyDefined, copySig, copyFound, copyLayout, copyCode⟩ := PauseKeyBuilder.checked_copy copyChecked
  have entersCopy : step atCopy = .next copy := by
    have called := VM.call_defined_step artifact.core callback limits atCopy afterCopy 332
      PauseKeyBuilder.copyType copyFn copyDefined copyFound copySig
    have enough : ¬ limits.locals < 4 := by omega
    simp [step, atCopy, copy, copyBase, savedCopy, ReceiptSubtraction.frame, PauseKeyBuilder.copyType,
      PauseKeyBuilder.symbolCopyEntry, ValType.zero, SorobanLean.Wasm.Value.type, enough, copyLayout, copyCode,
      allocated, atGlobal, entry, builderEntry] at called ⊢
    exact called
  have globalExists : 0 < state.inst.globals.size := (Array.getElem?_eq_some_iff.mp stackValue).1
  have scratchPointer : copyBase.inst.globals[0]? = some (.i32 scratch) :=
    Array.getElem?_setIfInBounds_self_of_lt globalExists
  let symbolHost := {state.host with objects := symbolObjects}
  have symbolRoom : state.host.objects.size < 2^31 := by omega
  have copyTrace := PauseKeyBuilder.loaded_symbol_copies_record artifact copyChecked callback limits
    copyBase scratch scratch 17423 16 symbolWord symbolHost memory decl globalFound mutable typed
    scratchPointer visible innerFits scratchFits capacity savedCopy state.callers rfl
  have performs := copyTrace (by
    intro base savedEncoder savedFrame memoryAt hostAt
    have reads : SymbolCodec.newFromLinearMemory base.inst.memory 17423 16 = .ok SupplyFlashSymbol.label := by
      rw [memoryAt, ← visible]
      exact literal
    have roomNow : base.host.objects.size < 2^31 := by
      rw [hostAt]
      exact symbolRoom
    obtain ⟨low, high, _, storedLow, storedHigh, builds⟩ :=
      SupplyFlashSymbol.loaded_flash_symbol_writes_record artifact symbolChecked ctx nested limits
        base (scratch - 16) memory memoryAt reads roomNow innerFits savedEncoder copyBase.callers savedFrame
    refine ⟨low, high, storedLow, ?_, ?_⟩
    · rw [hostAt] at storedHigh
      exact storedHigh
    · rw [hostAt] at builds
      exact builds)
  obtain ⟨inner, written, copied, storedHigh, storedLow, copiedSize, copyPreserves, copiedTrace⟩ := performs
  have copiedInnerSize : inner.size = memory.bytes.size := by
    have firstSize := (Memory.store_spec storedHigh).1
    have nextSize := (Memory.store_spec storedLow).1
    omega
  have statusFits : Memory.effectiveAddress scratch 0 + 4 ≤ copied.size := by
    change scratch.toNat + 0 + 4 ≤ copied.size
    rw [copiedSize]
    have fits : scratch.toNat + 16 ≤ memory.bytes.size := scratchFits
    omega
  have status := status32_after_zero_store scratch statusFits storedLow
  obtain ⟨_, symbolRead⟩ := PauseKeyBuilder.copied_record_reads inner written copied scratch
    (by rw [copiedInnerSize]; exact scratchFits) storedHigh storedLow
  have symbolDecoded : GuestInt256.decode symbolObjects symbolWord = .ok (.symbol SupplyFlashSymbol.label) := by
    have found := GuestObjects.alloc_lookup state.host.objects (.symbol SupplyFlashSymbol.label) symbolRoom
    change GuestObjects.lookup symbolObjects symbolWord = .ok (.symbol SupplyFlashSymbol.label) at found
    unfold GuestInt256.decode
    rw [show Value.rawTag symbolWord = 74 from GuestObjects.rawTag_reference _ _]
    change (GuestObjects.readSymbolObject symbolObjects symbolWord).map RuntimeVal.symbol = _
    unfold GuestObjects.readSymbolObject
    rw [found]
    rfl
  let copiedMemory := {memory with bytes := copied}
  let after := {allocated with
    frame := savedCopy
    «host» := symbolHost
    inst := {allocated.inst with memory := some copiedMemory}}
  have afterCopyTrace : VM.Advances step atCopy after := .next entersCopy copiedTrace
  let outer : VM.Label := ⟨.block, none, [], finishCode⟩
  let selected : VM.Label := ⟨.block, none, [], [.unreachable]⟩
  let checkCode : List Instr := [.numeric (.eqz .i32), .ite none constructVector [], .unreachable]
  let statusBase := {after with frame := {after.frame with labels := [outer]}}
  let atStatus := frame statusBase loc (load32 :: checkCode) [.i32 scratch]
  have toStatus : VM.Advances step after atStatus := steps_advance (count := 2) rfl
  let checkedStatus := frame statusBase loc checkCode [.i32 0]
  have readsStatus : step atStatus = .next checkedStatus :=
    ReceiptSubtraction.step_load_i32 artifact.core callback limits (frame statusBase loc []) copiedMemory
      scratch 0 4 2 0 [] checkCode (by decide) rfl status
  let conversion := {after with frame := {after.frame with labels := [selected, outer]}}
  let atSymbol := frame conversion loc (load64 8 :: .call 333 :: afterRecord)
    [.i32 scratch, .i32 scratch]
  have onSuccess : VM.Advances step checkedStatus atSymbol := steps_advance (count := 4) rfl
  let atRecord := frame conversion loc (.call 333 :: afterRecord) [.i64 symbolWord, .i32 scratch]
  have readsSymbol : step atSymbol = .next atRecord :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame conversion loc []) copiedMemory
      scratch 8 symbolWord [.i32 scratch] (.call 333 :: afterRecord) rfl symbolRead
  let savedRecord := (frame conversion loc afterRecord).frame
  let recordBase := {conversion with callers := savedRecord :: state.callers}
  let record := SupplyFlashRecord.recordEntry recordBase scratch symbolWord
  obtain ⟨recordFn, recordDefined, recordSig, recordFound, recordLayout, recordCode⟩ :=
    SupplyFlashRecord.checked_flash_record recordChecked
  have entersRecord : step atRecord = .next record := by
    have called := VM.call_defined_step artifact.core callback limits atRecord afterRecord 333
      ⟨#[.i32, .i64], none⟩ recordFn recordDefined recordFound recordSig
    have enough : ¬ limits.locals < 3 := by omega
    simp [step, atRecord, record, recordBase, savedRecord, ReceiptSubtraction.frame, SupplyFlashRecord.recordEntry,
      SorobanLean.Wasm.Value.type, enough, recordLayout, recordCode, conversion, after, allocated, atGlobal,
      entry, builderEntry, ValType.zero] at called ⊢
    exact called
  have newRoom : recordBase.host.objects.size < 2^31 := by
    change (state.host.objects.push (.symbol SupplyFlashSymbol.label)).size < 2^31
    simpa using room
  obtain ⟨contents, size, decoded, readStatus, keyRead, recordPreserves, vectorTrace⟩ :=
    SupplyFlashRecord.loaded_flash_vector_writes_record artifact recordChecked balance imported memoryVisible
      ctx nested limits recordBase scratch scratch symbolWord copiedMemory decl globalFound mutable typed
      scratchPointer rfl (by rw [copiedSize]; exact innerFits) address wireFits
      (by rw [copiedSize]; exact scratchFits) symbolDecoded (by omega) newRoom savedRecord state.callers rfl
  let finalMemory := {memory with bytes := contents}
  let withKey := {conversion with
    frame := savedRecord
    «host» := {state.host with objects}
    inst := {conversion.inst with memory := some finalMemory}}
  have madeKey : VM.Advances step atRecord withKey := .next entersRecord vectorTrace
  let checkStatus := [i64 1, .numeric (.rel .i64 .ne), .brIf 1]
  let atFlag := frame withKey loc (load64 0 :: checkStatus) [.i32 scratch]
  have toFlag : VM.Advances step withKey atFlag := .next rfl .refl
  let flagRead := frame withKey loc checkStatus [.i64 0]
  have loadsFlag : step atFlag = .next flagRead :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame withKey loc []) finalMemory
      scratch 0 0 [] checkStatus rfl readStatus
  let finish := {withKey with frame := {withKey.frame with labels := [], stack := [], code := finishCode}}
  have exitsBlock : VM.Advances step flagRead finish := steps_advance (count := 3) rfl
  let atKey := frame finish loc (load64 8 :: release16 0) [.i32 scratch]
  have toKey : VM.Advances step finish atKey := .next rfl .refl
  let endKey := frame finish loc (release16 0) [.i64 keyWord]
  have readsKey : step atKey = .next endKey :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame finish loc []) finalMemory
      scratch 8 keyWord [] (release16 0) rfl keyRead
  let atRestore := frame finish loc [.globalSet 0] [.i32 (scratch + 16), .i64 keyWord]
  have compute : VM.Advances step endKey atRestore := steps_advance (count := 3) rfl
  have restoredPointer : scratch + 16 = pointer := by dsimp only [scratch]; bv_decide
  let endState := frame (atGlobal finish pointer) loc [] [.i64 keyWord]
  have restore : step atRestore = .next endState := by
    have writes := PauseKeyBuilder.stackPointerWrite artifact.core callback limits finish pointer [] [.i64 keyWord]
      decl globalFound mutable typed
    change step (frame finish loc [.globalSet 0] [.i32 pointer, .i64 keyWord]) = .next endState at writes
    simpa only [atRestore, restoredPointer] using writes
  let final := {state with
    «host» := {state.host with objects}
    frame := {caller with stack := .i64 keyWord :: caller.stack}
    callers
    inst := {state.inst with memory := some finalMemory}}
  have returns : step endState = .next final := by
    have ending := VM.end_function_step artifact.core callback limits endState rfl
    simpa [endState, finish, withKey, savedRecord, savedCopy, conversion, after, allocated, atGlobal, entry,
      builderEntry, ReceiptSubtraction.frame, saved, step, final, PauseKeyBuilder.restore_globals stackValue,
      SorobanLean.Wasm.Value.type] using ending
  have copyDone := alloc.trans (toCopy.trans afterCopyTrace)
  have recordMade := toStatus.trans (.next readsStatus (onSuccess.trans (.next readsSymbol madeKey)))
  have keyReturned := toFlag.trans (.next loadsFlag (exitsBlock.trans (toKey.trans (.next readsKey
    (compute.trans (.next restore (.next returns .refl)))))))
  have preserves : ∀ boundary, (pointer - 16).toNat + 16 ≤ boundary →
      (pointer - 16 - 16).toNat + 16 ≤ boundary → PauseKeyBuilder.agreesFrom memory.bytes contents boundary :=
    fun boundary outside inside => PauseKeyBuilder.agreesFrom_trans (copyPreserves boundary inside outside)
      (recordPreserves boundary inside outside)
  exact ⟨contents, size.trans copiedSize, decoded, preserves, copyDone.trans (recordMade.trans keyReturned)⟩

end LendingController.SupplyFlashBuilder

#audit_soroban_theorem LendingController.SupplyFlashBuilder.loaded_flash_builder_returns_key
