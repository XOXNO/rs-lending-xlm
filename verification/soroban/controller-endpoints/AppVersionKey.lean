import AppVersionRead
import SupplyFlashRecord

namespace LendingController.AppVersionKey

open SorobanLean.Wasm hiding Value
open SorobanLean.Host
open LendingSupply
open PauseKeyBuilder (atGlobal)
open PauseSymbol (steps_advance)

private abbrev W := SorobanLean.Wasm.Value
private abbrev frame := @ReceiptSubtraction.frame
private def i32 (word : BitVec 32) : Instr := .const (.i32 word)
private def load32 (offset : BitVec 32) : Instr := .memory (.load .i32 4 false 2 offset)
private def load64 (offset : BitVec 32) : Instr := .memory (.load .i64 8 false 3 offset)

private def allocate : List Instr :=
  [.globalGet 0, i32 48, .numeric (.bin .i32 .sub), .localTee 1, .globalSet 0]

private def targetTable : Array Nat := #[1, 2, 3, 4, 5, 6, 7, 8, 9, 10, 11, 12, 13, 14, 15, 16, 17, 18, 19, 20]

private def table : List Instr :=
  [.localGet 0, load32 0, i32 1, .numeric (.bin .i32 .sub), .brTable targetTable 0]

private def afterSymbol : List Instr :=
  [.localGet 1, load32 8, .brIf 17, .localGet 0, .localGet 1, load64 16, .call 333, .br 15]

private def appBranch : List Instr :=
  [.localGet 1, i32 8, .numeric (.bin .i32 .add), .localTee 0, i32 18029, i32 10, .call 332] ++ afterSymbol

private def afterVector : List Instr :=
  [.localGet 1, load64 8, .localSet 4, .localGet 1, load64 16]

private def finishKey : List Instr :=
  [.localGet 4, .numeric (.eqz .i64), .numeric (.eqz .i32), .brIf 0,
    .localGet 1, i32 48, .numeric (.bin .i32 .add), .globalSet 0, .ret]

/-- Read nested blocks in execution order and save their exact continuation frames. -/
private def openBlocks : Nat → List Instr → List VM.Label → Option (List Instr × List VM.Label)
  | 0, code, labels => some (code, labels)
  | depth + 1, .block result body :: tail, labels =>
      openBlocks depth body (⟨.block, result, [], tail⟩ :: labels)
  | _ + 1, _, _ => none

private theorem open_blocks_advance (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (depth : Nat) (code inner : List Instr) (labels innerLabels : List VM.Label)
    (opened : openBlocks depth code labels = some (inner, innerLabels)) :
    VM.Advances (VM.step wasm callback limits)
      {state with frame := {state.frame with code, labels, stack := []}}
      {state with frame := {state.frame with code := inner, labels := innerLabels, stack := []}} := by
  induction depth generalizing code labels with
  | zero =>
    obtain ⟨rfl, rfl⟩ := Prod.mk.inj (Option.some.inj opened)
    exact .refl
  | succ depth advance =>
    cases code with
    | nil => contradiction
    | cons instruction tail =>
      cases instruction <;> try contradiction
      rename_i result body
      have enters := VM.block_step wasm callback limits
        {state with frame := {state.frame with code := [], labels, stack := []}} result body tail
      exact .next enters (advance body _ opened)

private theorem open_blocks_length {depth : Nat} {code inner : List Instr} {labels innerLabels : List VM.Label}
    (opened : openBlocks depth code labels = some (inner, innerLabels)) :
    innerLabels.length = depth + labels.length := by
  induction depth generalizing code labels with
  | zero =>
    obtain ⟨_, rfl⟩ := Prod.mk.inj (Option.some.inj opened)
    exact (Nat.zero_add _).symm
  | succ depth sized =>
    cases code with
    | nil => contradiction
    | cons instruction tail =>
      cases instruction <;> try contradiction
      rename_i result body
      have exactLength := sized (code := body) (labels := ⟨.block, result, [], tail⟩ :: labels) opened
      simp only [List.length_cons] at exactLength
      omega

private def matchesTable : List Instr → Bool
  | [.localGet 0, .memory (.load .i32 4 false 2 offset), .const (.i32 one),
      .numeric (.bin .i32 .sub), .brTable targets 0] =>
    decide (offset = 0 ∧ one = 1 ∧ targets = targetTable)
  | _ => false

private theorem exactly_table {code : List Instr} (checked : matchesTable code = true) : code = table := by
  unfold matchesTable at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

private def isBlock (label : VM.Label) (result : Option ValType) (continuation : List Instr) : Bool :=
  (match label.kind with | .block => true | .loop _ => false) &&
  decide (label.result = result ∧ label.base = []) &&
  PauseSymbol.codeMatches 128 continuation label.continuation

private theorem block_shape {label : VM.Label} {result : Option ValType} {continuation : List Instr}
    (checked : isBlock label result continuation = true) :
    label = ⟨.block, result, [], continuation⟩ := by
  obtain ⟨kind, values, code⟩ := by
    simpa only [isBlock, Bool.and_eq_true, and_assoc] using checked
  cases label with
  | mk actualKind actualResult base actualContinuation =>
    cases actualKind with
    | loop _ => contradiction
    | block =>
      change decide (actualResult = result ∧ base = []) = true at values
      change PauseSymbol.codeMatches 128 continuation actualContinuation = true at code
      obtain ⟨rfl, rfl⟩ := of_decide_eq_true values
      rw [PauseSymbol.code_matches code]

private def checkedTail (labels : List VM.Label) : Bool :=
  (labels[6]?.any (fun label => isBlock label none appBranch)) &&
  (labels[22]?.any (fun label => isBlock label none afterVector)) &&
  (labels[23]?.any (fun label => isBlock label (some .i64) finishKey)) &&
  (labels[24]?.any (fun label => isBlock label none [.unreachable]))

private def route (code : List Instr) : Option (List VM.Label) :=
  if ReceiptSubtraction.checksPrefix allocate code then
    match openBlocks 25 (code.drop allocate.length) [] with
    | none => none
    | some (inner, labels) =>
      if matchesTable inner && checkedTail labels then some labels else none
  else none

private def keyType : FuncType := ⟨#[.i32], some .i64⟩
private def keyLayout : Array (Nat × ValType) := #[(3, .i32), (2, .i64)]

def controllerAppVersionKeyChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 68 ∧ (VM.functionType wasm 68).toOption = some keyType) &&
  (wasm.functions[68 - wasm.imports.size]?).any fun fn =>
    decide (fn.locals = keyLayout) && (route fn.body).isSome

private theorem label_matches {labels : List VM.Label} {index : Nat} {result : Option ValType}
    {code : List Instr} (check : (labels[index]?.any (fun label => isBlock label result code)) = true) :
    labels[index]? = some ⟨.block, result, [], code⟩ := by
  cases found : labels[index]? with
  | none => simp [found] at check
  | some label =>
    have valid : isBlock label result code = true := by
      simpa [found] using check
    rw [block_shape valid]

/-- The exact checked dispatch includes the AppVersion case, its shared
    result suffix, and both enclosing return blocks. Unused alternatives
    can retain their original compiled code. -/
theorem checked_app_version_key {wasm : Module} (checked : controllerAppVersionKeyChecked wasm = true) :
    ∃ fn body labels,
      wasm.imports.size ≤ 68 ∧ VM.functionType wasm 68 = .ok keyType ∧
      wasm.functions[68 - wasm.imports.size]? = some fn ∧ fn.locals = keyLayout ∧ fn.body = allocate ++ body ∧
      openBlocks 25 body [] = some (table, labels) ∧
      labels[6]? = some ⟨.block, none, [], appBranch⟩ ∧
      labels[22]? = some ⟨.block, none, [], afterVector⟩ ∧
      labels[23]? = some ⟨.block, some .i64, [], finishKey⟩ ∧
      labels[24]? = some ⟨.block, none, [], [.unreachable]⟩ := by
  obtain ⟨abi, function⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have type : VM.functionType wasm 68 = .ok keyType := by
    cases found : VM.functionType wasm 68 <;> simp_all [Except.toOption]
  cases found : wasm.functions[68 - wasm.imports.size]? with
  | none => simp [found] at function
  | some fn =>
    have checks : (decide (fn.locals = keyLayout) && (route fn.body).isSome) = true := by
      simpa [found] using function
    obtain ⟨layout, code⟩ := Bool.and_eq_true_iff.mp checks
    unfold route at code
    by_cases verified : ReceiptSubtraction.checksPrefix allocate fn.body
    · obtain ⟨body, full⟩ := ReceiptSubtraction.checked_has_prefix verified
      have removed : fn.body.drop allocate.length = body := by rw [full]; simp
      cases opened : openBlocks 25 body [] with
      | none => simp [verified, removed, opened] at code
      | some plan =>
        rcases plan with ⟨inner, labels⟩
        have tests : matchesTable inner = true ∧ checkedTail labels = true := by
          by_cases valid : matchesTable inner && checkedTail labels
          · exact Bool.and_eq_true_iff.mp valid
          · simp [verified, removed, opened, valid] at code
        rw [exactly_table tests.1] at opened
        have tail := tests.2
        simp only [checkedTail, Bool.and_eq_true] at tail
        exact ⟨fn, body, labels, defined, type, rfl, of_decide_eq_true layout, full, opened,
          label_matches tail.1.1.1, label_matches tail.1.1.2, label_matches tail.1.2, label_matches tail.2⟩
    · simp [verified] at code

private theorem drop_label {labels : List VM.Label} {depth : Nat} {target : VM.Label}
    (selected : labels[depth]? = some target) :
    labels.drop depth = target :: labels.drop (depth + 1) := by
  obtain ⟨bound, rfl⟩ := List.getElem?_eq_some_iff.mp selected
  exact List.drop_eq_getElem_cons bound

private def keyLocals (descriptor scratch : BitVec 32) : Array W :=
  #[.i32 descriptor, .i32 scratch, .i32 0, .i32 0, .i64 0, .i64 0]

private def symbolCopyReady (state : VM.State σ) (scratch : BitVec 32) (outer : List VM.Label) : VM.State σ :=
  {state with frame := {
    result := some .i64
    locals := keyLocals (scratch + 8) scratch
    code := .call 332 :: afterSymbol
    stack := [.i32 10, .i32 18029, .i32 (scratch + 8)]
    labels := outer}}

/-- The actual f68 frame allocates scratch, reads descriptor 6, selects the
    AppVersion branch from the checked table, and reaches f332 with the exact
    pointer and length of AppVersion. No host import has executed yet. -/
theorem loaded_app_version_f68_reaches_symbol_copy {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerAppVersionKeyChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (start : VM.State GuestLedger.State) (callerScratch : BitVec 32)
    (globalDecl : Global) (foundGlobal : artifact.core.globals[0]? = some globalDecl)
    (mutable : globalDecl.mutable = true) (typed : globalDecl.init.type = .i32)
    (hasGlobal : 0 < start.inst.globals.size)
    (memory : MemoryState) (visible : start.inst.memory = some memory)
    (descriptor : Memory.loadU 32 4 memory.bytes 16776 0 = .ok 6)
    (capacity : 6 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let caller := AppVersionRead.getterKeyCall start callerScratch
    let scratch := callerScratch - 48
    let saved := {caller.frame with
      code := (AppVersionRead.versionReaderAfterKey caller (callerScratch + 8) 0).frame.code
      stack := []}
    ∃ outer,
      outer.length = 18 ∧
      outer[15]? = some ⟨.block, none, [], afterVector⟩ ∧
      outer[16]? = some ⟨.block, some .i64, [], finishKey⟩ ∧
      outer[17]? = some ⟨.block, none, [], [.unreachable]⟩ ∧
      VM.Advances (VM.step artifact.core callback limits) caller
        (symbolCopyReady {atGlobal caller scratch with callers := saved :: caller.callers} scratch outer) := by
  intro callback caller scratch saved
  let step := VM.step artifact.core callback limits
  obtain ⟨fn, body, labels, defined, signature, found, layout, compiledBody, opened, selected, shared, finished, outer⟩ :=
    checked_app_version_key checked
  let afterKey := (AppVersionRead.versionReaderAfterKey caller (callerScratch + 8) 0).frame.code
  let inKey := {caller with
    frame := {result := some .i64, locals := keyLocals 16776 0, code := allocate ++ body}
    callers := saved :: caller.callers}
  have callsKey : step caller = .next inKey := by
    have called := VM.call_defined_step artifact.core callback limits caller afterKey
      68 keyType fn defined found signature
    rw [layout] at called
    simp [step, caller, inKey, AppVersionRead.getterKeyCall, keyType, keyLayout, compiledBody, saved,
      afterKey, AppVersionRead.versionReaderAfterKey, ValType.zero, SorobanLean.Wasm.Value.type, keyLocals,
      Nat.not_lt.mpr capacity] at called ⊢
    exact called
  let afterGet := frame inKey inKey.frame.locals ((allocate ++ body).drop 1) [.i32 callerScratch]
  have loadsGlobal : step inKey = .next afterGet := by
    have pointer : inKey.inst.globals[0]? = some (.i32 callerScratch) :=
      Array.getElem?_setIfInBounds_self_of_lt hasGlobal
    have loaded := VM.global_get_step artifact.core callback limits inKey ((allocate ++ body).drop 1) 0
    simp [step, inKey, afterGet, ReceiptSubtraction.frame, allocate, pointer] at loaded ⊢
    exact loaded
  let readyGlobal := frame inKey (keyLocals 16776 scratch) (.globalSet 0 :: body) [.i32 scratch]
  have makesAddress : VM.Advances step afterGet readyGlobal := steps_advance (count := 3) rfl
  let allocDone := frame (atGlobal inKey scratch) (keyLocals 16776 scratch) body
  have allocates : step readyGlobal = .next allocDone :=
    PauseKeyBuilder.stackPointerWrite artifact.core callback limits (frame inKey (keyLocals 16776 scratch) [])
      scratch body [] globalDecl foundGlobal mutable typed
  let dispatch := {allocDone with frame := {allocDone.frame with code := table, labels}}
  have entersBlocks : VM.Advances step allocDone dispatch :=
    open_blocks_advance artifact.core callback limits allocDone 25 body table [] labels opened
  let afterDescriptor := [i32 1, .numeric (.bin .i32 .sub), .brTable targetTable 0]
  let atDescriptor := frame dispatch dispatch.frame.locals (load32 0 :: afterDescriptor) [.i32 16776]
  have pushesDescriptor : step dispatch = .next atDescriptor := rfl
  let descriptorReady := frame dispatch dispatch.frame.locals afterDescriptor [.i32 6]
  have readsDescriptor : step atDescriptor = .next descriptorReady :=
    ReceiptSubtraction.step_load_i32 artifact.core callback limits (frame dispatch dispatch.frame.locals []) memory
      16776 0 4 2 6 [] afterDescriptor (by decide) visible descriptor
  let atTable := frame dispatch dispatch.frame.locals [.brTable targetTable 0] [.i32 5]
  have computesIndex : VM.Advances step descriptorReady atTable := steps_advance (count := 2) rfl
  let remaining := labels.drop 7
  let atBranch := {dispatch with frame := {dispatch.frame with stack := [], labels := remaining, code := appBranch}}
  have selects : step atTable = .next atBranch := by
    have selectedTarget := drop_label selected
    have branch := VM.branch_to_block artifact.core callback limits (frame dispatch dispatch.frame.locals [])
      6 [] ⟨.block, none, [], appBranch⟩ remaining selectedTarget rfl
    have tableStep := VM.branch_table_step artifact.core callback limits
      (frame dispatch dispatch.frame.locals [] [.i32 5]) targetTable 0 []
    have target : (targetTable[(5 : BitVec 32).toNat]?).getD 0 = 6 := rfl
    have lower : step (frame dispatch dispatch.frame.locals [.br 6]) = .next atBranch := branch
    simp only [ReceiptSubtraction.frame] at tableStep lower
    rw [target] at tableStep
    unfold step at lower
    rw [lower] at tableStep
    exact tableStep
  let whenCopy := symbolCopyReady {atGlobal caller scratch with callers := saved :: caller.callers} scratch remaining
  have pushesSymbol : VM.Advances step atBranch whenCopy := steps_advance (count := 6) rfl
  have fullLength : labels.length = 25 := open_blocks_length opened
  have remainingLength : remaining.length = 18 := by simp [remaining, fullLength]
  have afterVectorLabel : remaining[15]? = some ⟨.block, none, [], afterVector⟩ := by
    simpa [remaining, List.getElem?_drop] using shared
  have resultLabel : remaining[16]? = some ⟨.block, some .i64, [], finishKey⟩ := by
    simpa [remaining, List.getElem?_drop] using finished
  have outerLabel : remaining[17]? = some ⟨.block, none, [], [.unreachable]⟩ := by
    simpa [remaining, List.getElem?_drop] using outer
  exact ⟨remaining, remainingLength, afterVectorLabel, resultLabel, outerLabel,
    .next callsKey (.next loadsGlobal (makesAddress.trans (.next allocates (entersBlocks.trans
      (.next pushesDescriptor (.next readsDescriptor (computesIndex.trans (.next selects pushesSymbol))))))))⟩

/-- The f68 continuation after f333 has returned to the AppVersion branch. -/
def afterVectorCall (state : VM.State σ) (scratch : BitVec 32) (outer : List VM.Label) : VM.State σ :=
  {state with frame := {
    result := some .i64
    locals := keyLocals (scratch + 8) scratch
    code := [.br 15]
    labels := outer}}

/-- The checked AppVersion branch reads the vector constructor's successful
    record, restores the guest stack pointer, and passes the exact key handle
    back to its saved reader. No Host call occurs in this return suffix. -/
theorem loaded_app_version_f68_returns_constructed_key {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (callback : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (scratch : BitVec 32) (outer : List VM.Label)
    (validOuter : outer.length = 18)
    (common : outer[15]? = some ⟨.block, none, [], afterVector⟩)
    (finish : outer[16]? = some ⟨.block, some .i64, [], finishKey⟩)
    (failure : outer[17]? = some ⟨.block, none, [], [.unreachable]⟩)
    (wire : BitVec 64) (memory : MemoryState)
    (visible : state.inst.memory = some memory)
    (statusRead : Memory.loadU 64 8 memory.bytes scratch 8 = .ok 0)
    (keyRead : Memory.loadU 64 8 memory.bytes scratch 16 = .ok wire)
    (globalDecl : Global) (foundGlobal : artifact.core.globals[0]? = some globalDecl)
    (mutable : globalDecl.mutable = true) (typed : globalDecl.init.type = .i32)
    (caller : VM.Frame) (callers : List VM.Frame) (saved : state.callers = caller :: callers) :
    VM.Advances (VM.step artifact.core callback limits) (afterVectorCall state scratch outer)
      {atGlobal state (scratch + 48) with
        frame := {caller with stack := .i64 wire :: caller.stack}
        callers} := by
  let step := VM.step artifact.core callback limits
  let entry := afterVectorCall state scratch outer
  let locals := keyLocals (scratch + 8) scratch
  let resultLabel : VM.Label := ⟨.block, some .i64, [], finishKey⟩
  let failureLabel : VM.Label := ⟨.block, none, [], [.unreachable]⟩
  have last : outer.drop 18 = [] := List.drop_eq_nil_of_le (Nat.le_of_eq validOuter)
  have fromFailure : outer.drop 17 = [failureLabel] := by
    rw [drop_label failure, last]
  have fromReturn : outer.drop 16 = [resultLabel, failureLabel] := by
    rw [drop_label finish, fromFailure]
  have targets : outer.drop 15 = ⟨.block, none, [], afterVector⟩ :: [resultLabel, failureLabel] := by
    rw [drop_label common, fromReturn]
  let commonExit := {entry with
    frame := {entry.frame with code := afterVector, labels := [resultLabel, failureLabel]}}
  have entersCommon : step entry = .next commonExit := by
    have exits := VM.branch_to_block artifact.core callback limits entry 15 []
      ⟨.block, none, [], afterVector⟩ [resultLabel, failureLabel] targets rfl
    exact exits
  let afterStatus : List Instr := [.localSet 4, .localGet 1, load64 16]
  let atStatus := frame commonExit locals (load64 8 :: afterStatus) [.i32 scratch]
  have pushesStatus : step commonExit = .next atStatus := rfl
  let checkedStatus := frame commonExit locals afterStatus [.i64 0]
  have loadsStatus : step atStatus = .next checkedStatus :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame commonExit locals [])
      memory scratch 8 0 [] afterStatus visible statusRead
  let atKey := frame commonExit locals [load64 16] [.i32 scratch]
  have pushesKey : VM.Advances step checkedStatus atKey := steps_advance (count := 2) rfl
  let keyLoaded := frame commonExit locals [] [.i64 wire]
  have loadsKey : step atKey = .next keyLoaded :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame commonExit locals [])
      memory scratch 16 wire [] [] visible keyRead
  let finishing := {keyLoaded with frame := {keyLoaded.frame with code := finishKey, labels := [failureLabel]}}
  have intoFinish : step keyLoaded = .next finishing := by
    have closed := VM.end_label_step artifact.core callback limits keyLoaded resultLabel [failureLabel] rfl
    simp [step, keyLoaded, finishing, resultLabel, SorobanLean.Wasm.Value.type, ReceiptSubtraction.frame] at closed ⊢
    exact closed
  let atRestore := frame finishing locals [.globalSet 0, .ret] [.i32 (scratch + 48), .i64 wire]
  have computedPointer : VM.Advances step finishing atRestore := steps_advance (count := 7) rfl
  let restored := frame (atGlobal finishing (scratch + 48)) locals [.ret] [.i64 wire]
  have restores : step atRestore = .next restored :=
    PauseKeyBuilder.stackPointerWrite artifact.core callback limits (frame finishing locals [])
      (scratch + 48) [.ret] [.i64 wire] globalDecl foundGlobal mutable typed
  have returns : step restored = .next
      {atGlobal state (scratch + 48) with frame := {caller with stack := .i64 wire :: caller.stack}, callers} := by
    have returned := VM.return_step artifact.core callback limits restored []
    have branch := VM.branch_to_function artifact.core callback limits restored []
    dsimp only at returned branch
    rw [branch] at returned
    simpa [step, restored, finishing, keyLoaded, commonExit, entry, afterVectorCall, ReceiptSubtraction.frame,
      atGlobal, saved, SorobanLean.Wasm.Value.type] using returned
  exact .next entersCommon (.next pushesStatus (.next loadsStatus (pushesKey.trans
    (.next loadsKey (.next intoFinish (computedPointer.trans (.next restores (.next returns .refl))))))))

private def appLabel : ByteArray := "AppVersion".toUTF8

private theorem app_status32 {before after : Memory.LinearMemory} (pointer : BitVec 32)
    (bound : Memory.effectiveAddress pointer 0 + 4 ≤ after.size)
    (stored : Memory.store before pointer 0 8 (0#64) = .ok after) :
    Memory.loadU 32 4 after pointer 0 = .ok 0 := by
  obtain ⟨_, zeros, _⟩ := Memory.store_spec stored
  have bytes : Memory.readBytes after (Memory.effectiveAddress pointer 0) 4 = List.replicate 4 0 := by
    apply List.ext_getElem?
    intro index
    by_cases inside : index < 4
    · rw [Memory.readBytes_get bound inside, zeros _ (by omega)]
      rw [List.getElem?_replicate, ite_eq_left inside]
      simp
    · have size := Memory.readBytes_length bound
      rw [List.getElem?_eq_none (by omega), List.getElem?_eq_none (by simp; omega)]
  unfold Memory.loadU Memory.load
  rw [ite_eq_left bound, bytes]
  rfl

private theorem app_load_equivalent {memory : Memory.LinearMemory} {p q x y : BitVec 32}
    {width count : Nat} (address : Memory.effectiveAddress p x = Memory.effectiveAddress q y) :
    Memory.loadU width count memory p x = Memory.loadU width count memory q y := by
  unfold Memory.loadU Memory.load
  rw [address]

/-- The real f68 AppVersion branch allocates the verified long symbol and its
    singleton vector, then returns the exact key to the released f70 reader.
    The only Host effect is the two object allocations. -/
theorem loaded_app_version_f68_builds_key {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28) (checked : controllerAppVersionKeyChecked artifact.core = true)
    (copyChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.core = true)
    (symbolChecked : SupplyFlashSymbol.controllerFlashSymbolChecked artifact.core = true)
    (vectorChecked : SupplyFlashRecord.controllerFlashRecordChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (start : VM.State GuestLedger.State) (callerScratch : BitVec 32)
    (globalDecl : Global) (foundGlobal : artifact.core.globals[0]? = some globalDecl)
    (mutable : globalDecl.mutable = true) (typed : globalDecl.init.type = .i32)
    (hasGlobal : 0 < start.inst.globals.size)
    (memory : MemoryState) (visible : start.inst.memory = some memory)
    (descriptor : Memory.loadU 32 4 memory.bytes 16776 0 = .ok 6)
    (literal : SymbolCodec.newFromLinearMemory start.inst.memory 18029 10 = .ok appLabel)
    (capacity : 7 ≤ limits.locals) (room : start.host.objects.size + 1 < 2^31) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let scratch := callerScratch - 48
    let caller := AppVersionRead.getterKeyCall start callerScratch
    let symbolWord := GuestObjects.reference start.host.objects.size 74
    let symbols := start.host.objects.push (.symbol appLabel)
    let wire := GuestObjects.reference symbols.size 75
    let objects := symbols.push
      (.vector [⟨.symbol appLabel, some symbolWord⟩])
    (scratch + 8).toNat = scratch.toNat + 8 →
    (scratch + 8).toNat + 16 ≤ memory.bytes.size →
    (scratch - 16).toNat + 16 ≤ memory.bytes.size →
    (scratch - 16 + 8).toNat = (scratch - 16).toNat + 8 →
    (scratch - 16 + 8).toNat + 8 < 2^32 →
    ∃ contents,
      contents.size = memory.bytes.size ∧
      GuestInt256.decode objects wire = .ok AppVersionRead.key ∧
      VM.Advances (VM.step artifact.core callback limits) caller
        (AppVersionRead.versionReaderAfterKey {caller with
          inst := {caller.inst with memory := some {memory with bytes := contents}}
          «host» := {caller.host with objects}}
          (callerScratch + 8) wire) := by
  intro callback scratch caller symbolWord symbols wire objects address destinationFits innerFits wordAddress wordFits
  let step := VM.step artifact.core callback limits
  let destination := scratch + 8
  let savedReader := {caller.frame with
    code := (AppVersionRead.versionReaderAfterKey caller (callerScratch + 8) 0).frame.code
    stack := []}
  obtain ⟨outer, outerSize, common, finish, failure, reachesCopy⟩ :=
    loaded_app_version_f68_reaches_symbol_copy artifact checked ctx nested limits start callerScratch
      globalDecl foundGlobal mutable typed hasGlobal memory visible descriptor (by omega)
  let entered := symbolCopyReady {atGlobal caller scratch with callers := savedReader :: caller.callers} scratch outer
  let locals := keyLocals destination scratch
  let savedCopy := (frame entered locals afterSymbol).frame
  let copyBase := {entered with callers := savedCopy :: entered.callers}
  let copy := PauseKeyBuilder.symbolCopyEntry copyBase destination 18029 10
  obtain ⟨copyFn, copyDefined, copySig, copyFound, copyLayout, copyCode⟩ := PauseKeyBuilder.checked_copy copyChecked
  have entersCopy : step entered = .next copy := by
    have called := VM.call_defined_step artifact.core callback limits entered afterSymbol 332
      PauseKeyBuilder.copyType copyFn copyDefined copyFound copySig
    have enough : ¬ limits.locals < 4 := by omega
    simp [step, entered, symbolCopyReady, copyBase, copy, savedCopy, locals, destination, ReceiptSubtraction.frame,
      PauseKeyBuilder.symbolCopyEntry, PauseKeyBuilder.copyType, copyLayout, copyCode, enough,
      ValType.zero, SorobanLean.Wasm.Value.type] at called ⊢
    exact called
  have callerHasGlobal : 0 < caller.inst.globals.size := by
    simp [caller, AppVersionRead.getterKeyCall, atGlobal, hasGlobal]
  have stackValue : copyBase.inst.globals[0]? = some (.i32 scratch) :=
    Array.getElem?_setIfInBounds_self_of_lt callerHasGlobal
  let symbolHost := {start.host with objects := symbols}
  have roomSymbol : start.host.objects.size < 2^31 := by omega
  have copying := PauseKeyBuilder.loaded_symbol_copies_record artifact copyChecked callback limits
    copyBase scratch destination 18029 10 symbolWord symbolHost memory globalDecl foundGlobal mutable typed
    stackValue visible innerFits destinationFits capacity savedCopy entered.callers rfl
  have copies := copying (by
    intro base savedEncoder stackAtEncoder memoryAt hostAt
    have reads : SymbolCodec.newFromLinearMemory base.inst.memory 18029 10 = .ok appLabel := by
      rw [memoryAt, ← visible]
      exact literal
    have roomNow : base.host.objects.size < 2^31 := by
      rw [hostAt]
      exact roomSymbol
    obtain ⟨lo, hi, _, writtenLow, writtenHigh, trace⟩ :=
      SupplyFlashSymbol.loaded_long_symbol_writes_record artifact symbolChecked ctx nested limits
        base (scratch - 16) 18029 10 appLabel memory (by decide) memoryAt reads roomNow innerFits
        savedEncoder copyBase.callers stackAtEncoder
    refine ⟨lo, hi, writtenLow, ?_, ?_⟩
    · rw [hostAt] at writtenHigh
      exact writtenHigh
    · rw [hostAt] at trace
      exact trace)
  obtain ⟨source, payloadWritten, copied, storedHigh, storedLow, copiedSize, _, copiedTrace⟩ := copies
  have sourceSize : source.size = memory.bytes.size := by
    have highSize := (Memory.store_spec storedHigh).1
    have lowSize := (Memory.store_spec storedLow).1
    omega
  have statusFits : Memory.effectiveAddress destination 0 + 4 ≤ copied.size := by
    change (scratch + 8).toNat + 0 + 4 ≤ copied.size
    omega
  have status := app_status32 destination statusFits storedLow
  obtain ⟨_, symbolRead⟩ := PauseKeyBuilder.copied_record_reads source payloadWritten copied destination
    (by rw [sourceSize]; exact destinationFits) storedHigh storedLow
  have statusAddress : Memory.effectiveAddress scratch 8 = Memory.effectiveAddress destination 0 := by
    change scratch.toNat + 8 = (scratch + 8).toNat + 0
    omega
  have symbolAddress : Memory.effectiveAddress scratch 16 = Memory.effectiveAddress destination 8 := by
    change scratch.toNat + 16 = (scratch + 8).toNat + 8
    omega
  have statusAtScratch : Memory.loadU 32 4 copied scratch 8 = .ok 0 :=
    (app_load_equivalent statusAddress).trans status
  have symbolAtScratch : Memory.loadU 64 8 copied scratch 16 = .ok symbolWord :=
    (app_load_equivalent symbolAddress).trans symbolRead
  have symbolDecoded : GuestInt256.decode symbols symbolWord = .ok (.symbol appLabel) := by
    have found := GuestObjects.alloc_lookup start.host.objects (.symbol appLabel) roomSymbol
    change GuestObjects.lookup symbols symbolWord = .ok (.symbol appLabel) at found
    unfold GuestInt256.decode
    rw [show Value.rawTag symbolWord = 74 from GuestObjects.rawTag_reference _ _]
    change (GuestObjects.readSymbolObject symbols symbolWord).map RuntimeVal.symbol = _
    unfold GuestObjects.readSymbolObject
    rw [found]
    rfl
  let copiedMemory := {memory with bytes := copied}
  let afterCopy := {entered with
    frame := savedCopy
    «host» := symbolHost
    inst := {entered.inst with memory := some copiedMemory}}
  have callsCopy : VM.Advances step entered afterCopy := .next entersCopy copiedTrace
  let checkStatus : List Instr := [.brIf 17, .localGet 0, .localGet 1, load64 16, .call 333, .br 15]
  let atStatus := frame afterCopy locals (load32 8 :: checkStatus) [.i32 scratch]
  have pushesStatus : step afterCopy = .next atStatus := rfl
  let statusRead := frame afterCopy locals checkStatus [.i32 0]
  have loadsStatus : step atStatus = .next statusRead :=
    ReceiptSubtraction.step_load_i32 artifact.core callback limits (frame afterCopy locals [])
      copiedMemory scratch 8 4 2 0 [] checkStatus (by decide) rfl statusAtScratch
  let atSymbol := frame afterCopy locals [load64 16, .call 333, .br 15] [.i32 scratch, .i32 destination]
  have proceeds : VM.Advances step statusRead atSymbol := steps_advance (count := 3) rfl
  let atRecord := frame afterCopy locals [.call 333, .br 15] [.i64 symbolWord, .i32 destination]
  have loadsSymbol : step atSymbol = .next atRecord :=
    ReceiptSubtraction.step_load_i64 artifact.core callback limits (frame afterCopy locals [])
      copiedMemory scratch 16 symbolWord [.i32 destination] [.call 333, .br 15] rfl symbolAtScratch
  let savedRecord := (frame afterCopy locals [.br 15]).frame
  let recordBase := {afterCopy with callers := savedRecord :: entered.callers}
  let record := SupplyFlashRecord.recordEntry recordBase destination symbolWord
  obtain ⟨recordFn, recordDefined, recordType, recordFound, recordLayout, recordCode⟩ :=
    SupplyFlashRecord.checked_flash_record vectorChecked
  have entersRecord : step atRecord = .next record := by
    have called := VM.call_defined_step artifact.core callback limits atRecord [.br 15]
      333 ⟨#[.i32, .i64], none⟩ recordFn recordDefined recordFound recordType
    have enough : ¬ limits.locals < 3 := by omega
    simp [step, atRecord, record, recordBase, savedRecord, ReceiptSubtraction.frame, SupplyFlashRecord.recordEntry,
      SorobanLean.Wasm.Value.type, enough, recordLayout, recordCode, afterCopy, savedCopy, entered,
      symbolCopyReady, ValType.zero] at called ⊢
    exact called
  have keyRoom : recordBase.host.objects.size < 2^31 := by
    change symbols.size < 2^31
    simpa [symbols] using room
  obtain ⟨contents, size, decoded, zeroStatus, readKey, _, constructed⟩ :=
    SupplyFlashRecord.loaded_singleton_symbol_vector_writes_record artifact vectorChecked balance imported
      memoryVisible ctx nested limits recordBase scratch destination symbolWord appLabel copiedMemory
      globalDecl foundGlobal mutable typed stackValue rfl (by rw [copiedSize]; exact innerFits) wordAddress wordFits
      (by rw [copiedSize]; exact destinationFits) symbolDecoded (by omega) keyRoom savedRecord entered.callers rfl
  let finalMemory := {memory with bytes := contents}
  let withKey := {afterCopy with
    inst := {afterCopy.inst with memory := some finalMemory}
    «host» := {start.host with objects}}
  have buildVector : VM.Advances step atRecord (afterVectorCall withKey scratch outer) := .next entersRecord constructed
  have finishes := loaded_app_version_f68_returns_constructed_key artifact callback limits withKey scratch outer
    outerSize common finish failure wire finalMemory rfl ((app_load_equivalent statusAddress).trans zeroStatus)
    ((app_load_equivalent symbolAddress).trans readKey) globalDecl foundGlobal mutable typed savedReader caller.callers rfl
  have restored : scratch + (48#32) = callerScratch := by
    apply BitVec.sub_add_cancel
  have oldStack : caller.inst.globals[0]? = some (.i32 callerScratch) :=
    Array.getElem?_setIfInBounds_self_of_lt hasGlobal
  let reader := AppVersionRead.versionReaderAfterKey {caller with
    inst := {caller.inst with memory := some finalMemory}
    «host» := {caller.host with objects}} (callerScratch + 8) wire
  have returnsToReader : VM.Advances step (afterVectorCall withKey scratch outer) reader := by
    simpa [reader, AppVersionRead.versionReaderAfterKey, savedReader, caller, AppVersionRead.getterKeyCall, withKey,
      afterCopy, entered, symbolCopyReady, atGlobal, restored, PauseKeyBuilder.restore_globals oldStack] using finishes
  have untilVector := reachesCopy.trans (callsCopy.trans (.next pushesStatus
    (.next loadsStatus (proceeds.trans (.next loadsSymbol buildVector)))))
  exact ⟨contents, size.trans copiedSize, decoded, untilVector.trans returnsToReader⟩

/-- The checked AppVersion export follows the compiled getter, AppVersion
    key encoding, and linked Host storage through to its exact result.
    The admitted instance value is returned unchanged, or 1 for an absent
    key. The two key objects and read-normalization are the only Host
    differences from the supplied initial state. -/
theorem loaded_app_version_complete_getter_trace {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (getterChecked : AppVersionRead.controllerAppVersionReadChecked artifact.core = true)
    (keyChecked : controllerAppVersionKeyChecked artifact.core = true)
    (copyChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.core = true)
    (symbolChecked : SupplyFlashSymbol.controllerFlashSymbolChecked artifact.core = true)
    (vectorChecked : SupplyFlashRecord.controllerFlashRecordChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State)
    (globalDecl : Global) (foundGlobal : artifact.core.globals[0]? = some globalDecl)
    (mutable : globalDecl.mutable = true) (typed : globalDecl.init.type = .i32)
    (stack : inst.globals[0]? = some (.i32 16384))
    (memory : MemoryState) (visible : inst.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (descriptor : Memory.loadU 32 4 memory.bytes 16776 0 = .ok 6)
    (literal : SymbolCodec.newFromLinearMemory inst.memory 18029 10 = .ok appLabel)
    (capacity : 7 ≤ limits.locals) (room : initial.objects.size + 1 < 2^31)
    (value : Option (BitVec 32)) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (canonical : ∀ version, value = some version → AppVersionRead.CanonicalVersionSource version source)
    (stored : initial.store (ctx.storage.slot .instance AppVersionRead.key) =
      value.map (fun version => ⟨⟨.u32 version, source⟩, deadline⟩)) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let symbolWord := GuestObjects.reference initial.objects.size 74
    let objects := (initial.objects.push (.symbol appLabel)).push (.vector [⟨.symbol appLabel, some symbolWord⟩])
    let withKey := {initial with objects}
    ∃ count final,
      VM.Terminates (VM.step artifact.core callback limits) (AppVersionRead.getterEntry inst initial)
        count (.ok (some (.i64 (Value.fromU32 (value.getD 1))))) final ∧
      final.host = (if value.isSome then PauseStorage.afterRead (PauseStorage.afterRead withKey)
        else PauseStorage.afterRead withKey) := by
  intro callback symbolWord objects withKey
  let scratch : BitVec 32 := 16384 - 16
  let start := AppVersionRead.getterEntry inst initial
  let caller := AppVersionRead.getterKeyCall start scratch
  have starts := AppVersionRead.loaded_app_version_enters_key_builder artifact getterChecked ctx nested limits
    inst initial 16384 globalDecl foundGlobal mutable typed stack (by omega)
  have hasGlobal : 0 < start.inst.globals.size := (Array.getElem?_eq_some_iff.mp stack).1
  obtain ⟨contents, unchangedSize, keyDecoded, builds⟩ :=
    loaded_app_version_f68_builds_key artifact keyChecked copyChecked symbolChecked vectorChecked balance imported
      memoryVisible ctx nested limits start scratch globalDecl foundGlobal mutable typed hasGlobal memory visible
      descriptor literal capacity room (by decide) (by rw [memorySize]; decide)
      (by rw [memorySize]; decide) (by decide) (by decide)
  let wire := GuestObjects.reference (initial.objects.push (.symbol appLabel)).size 75
  let ready := {caller with
    inst := {caller.inst with memory := some {memory with bytes := contents}}
    «host» := withKey}
  have readySize : contents.size = 65536 := unchangedSize.trans memorySize
  obtain ⟨_, final, returns, finalHost⟩ :=
    AppVersionRead.loaded_app_version_from_decoded_key artifact getterChecked ctx nested limits ready scratch wire
      keyDecoded value source deadline canonical stored {memory with bytes := contents} rfl
      (by decide) (by rw [readySize]; decide) globalDecl foundGlobal mutable typed rfl (by omega)
  obtain ⟨count, trace⟩ := (starts.trans builds).thenTerminates returns
  exact ⟨count, final, trace, finalHost⟩

/-- The actual getter allocates a symbol and a singleton vector before instance storage. -/
def appVersionKeyObjects (objects : GuestObjects.Table) : GuestObjects.Table :=
  (objects.push (.symbol appLabel)).push
    (.vector [⟨.symbol appLabel, some (GuestObjects.reference objects.size 74)⟩])

/-- The checked public getter's actual key and ABI tag check through the first Wasm trap. -/
theorem loaded_app_version_complete_wrong_tag_trace {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (getterChecked : AppVersionRead.controllerAppVersionReadChecked artifact.core = true)
    (keyChecked : controllerAppVersionKeyChecked artifact.core = true)
    (copyChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.core = true)
    (symbolChecked : SupplyFlashSymbol.controllerFlashSymbolChecked artifact.core = true)
    (vectorChecked : SupplyFlashRecord.controllerFlashRecordChecked artifact.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.core = true)
    (imported : BalanceRequest.controllerBalanceVectorImportChecked artifact.core = true)
    (memoryVisible : artifact.core.exports.any (fun entry => entry.name == "memory" &&
      entry.kind == .memory && entry.index == 0) = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State)
    (globalDecl : Global) (foundGlobal : artifact.core.globals[0]? = some globalDecl)
    (mutable : globalDecl.mutable = true) (typed : globalDecl.init.type = .i32)
    (stack : inst.globals[0]? = some (.i32 16384))
    (memory : MemoryState) (visible : inst.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (descriptor : Memory.loadU 32 4 memory.bytes 16776 0 = .ok 6)
    (literal : SymbolCodec.newFromLinearMemory inst.memory 18029 10 = .ok appLabel)
    (capacity : 7 ≤ limits.locals) (room : initial.objects.size + 1 < 2^31)
    (entry : GuestObjects.VectorEntry) (deadline : Option UInt32)
    (stored : initial.store (ctx.storage.slot .instance AppVersionRead.key) = some ⟨entry, deadline⟩)
    (valueWire : BitVec 64) (resultObjects : GuestObjects.Table)
    (encoded : GuestLedger.returnStoredValue (appVersionKeyObjects initial.objects) .instance entry =
      .ok (valueWire, resultObjects)) (wrongTag : valueWire &&& 255 ≠ 4) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    let withKey := {initial with objects := appVersionKeyObjects initial.objects}
    ∃ count final,
      VM.Terminates (VM.step artifact.core callback limits) (AppVersionRead.getterEntry inst initial)
        count (.error .unreachable) final ∧
      final.host = {PauseStorage.afterRead (PauseStorage.afterRead withKey) with objects := resultObjects} := by
  intro callback withKey
  let scratch : BitVec 32 := 16384 - 16
  let start := AppVersionRead.getterEntry inst initial
  let caller := AppVersionRead.getterKeyCall start scratch
  have starts := AppVersionRead.loaded_app_version_enters_key_builder artifact getterChecked ctx nested limits
    inst initial 16384 globalDecl foundGlobal mutable typed stack (by omega)
  have hasGlobal : 0 < start.inst.globals.size := (Array.getElem?_eq_some_iff.mp stack).1
  obtain ⟨contents, _, keyDecoded, builds⟩ :=
    loaded_app_version_f68_builds_key artifact keyChecked copyChecked symbolChecked vectorChecked balance imported
      memoryVisible ctx nested limits start scratch globalDecl foundGlobal mutable typed hasGlobal memory visible
      descriptor literal capacity room (by decide) (by rw [memorySize]; decide)
      (by rw [memorySize]; decide) (by decide) (by decide)
  let wire := GuestObjects.reference (initial.objects.push (.symbol appLabel)).size 75
  let ready := {caller with
    inst := {caller.inst with memory := some {memory with bytes := contents}}
    «host» := withKey}
  obtain ⟨_, final, returns, finalHost⟩ :=
    AppVersionRead.loaded_app_version_reader_rejects_wrong_tag artifact getterChecked ctx nested limits ready (scratch + 8)
      wire keyDecoded entry deadline stored valueWire resultObjects encoded wrongTag (by omega)
  obtain ⟨count, trace⟩ := (starts.trans builds).thenTerminates returns
  exact ⟨count, final, trace, finalHost⟩

end LendingController.AppVersionKey

#audit_soroban_theorem LendingController.AppVersionKey.checked_app_version_key

#audit_soroban_theorem LendingController.AppVersionKey.loaded_app_version_f68_reaches_symbol_copy

#audit_soroban_theorem LendingController.AppVersionKey.loaded_app_version_f68_returns_constructed_key

#audit_soroban_theorem LendingController.AppVersionKey.loaded_app_version_f68_builds_key

#audit_soroban_theorem LendingController.AppVersionKey.loaded_app_version_complete_getter_trace

#audit_soroban_theorem LendingController.AppVersionKey.loaded_app_version_complete_wrong_tag_trace
