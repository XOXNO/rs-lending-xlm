import AccountIdDecoder
import SorobanLean.ProofAudit

namespace LendingRepay.ControllerEntry

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingVerification.AccountIdDecoder

private abbrev Word := GuestObjects.Word

private def repayType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩
private def decoderType : FuncType := ⟨#[.i32, .i64], none⟩
private def repayLocals : Array (Nat × ValType) := #[(5, .i32), (5, .i64)]
private def decoderLocals : Array (Nat × ValType) := #[(1, .i32), (1, .i64)]

private def allocate : List Instr :=
  [.globalGet 0, .const (.i32 304), .numeric (.bin .i32 .sub), .localTee 3, .globalSet 0]

private def callerTagCode : List Instr :=
  [.localGet 0, .const (.i64 255), .numeric (.bin .i64 .and),
    .const (.i64 77), .numeric (.rel .i64 .ne), .brIf 0]

private def decoderOperands : List Instr :=
  [.localGet 3, .const (.i32 48), .numeric (.bin .i32 .add), .localTee 4, .localGet 1]

private def decoderPrefix : List Instr := callerTagCode ++ decoderOperands ++ [.call accountDecoderIndex]

private abbrev checkPrefix := LendingSupply.ReceiptSubtraction.checksPrefix

private def entryBlockChecked : List Instr → Bool
  | [.block none block, .unreachable] => checkPrefix decoderPrefix block
  | _ => false

private def entryBodyChecked (body : List Instr) : Bool :=
  checkPrefix allocate body && entryBlockChecked (body.drop allocate.length)

private theorem bodyShape {body : List Instr} (checked : entryBodyChecked body = true) :
    ∃ rest, body = allocate ++ [.block none (decoderPrefix ++ rest), .unreachable] := by
  obtain ⟨base, block⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨tail, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix base
  rw [List.drop_left] at block
  unfold entryBlockChecked at block
  split at block
  · obtain ⟨rest, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix block
    exact ⟨rest, rfl⟩
  · contradiction

private def repayExport (wasm : Module) : Option Export :=
  wasm.exports.find? fun entry => entry.name = "repay" && entry.kind = .func

private def functionChecked (wasm : Module) (index : Nat) (signature : FuncType)
    (locals : Array (Nat × ValType)) (bodyCheck : List Instr → Bool) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some signature) &&
  (wasm.functions[index - wasm.imports.size]?).any (fun fn => decide (fn.locals = locals) && bodyCheck fn.body)

private theorem checkedFunction {wasm : Module} {index : Nat} {signature : FuncType}
    {locals : Array (Nat × ValType)} {bodyCheck : List Instr → Bool}
    (checked : functionChecked wasm index signature locals bodyCheck = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ wasm.functions[index - wasm.imports.size]? = some fn ∧
      VM.functionType wasm index = .ok signature ∧ fn.locals = locals ∧ bodyCheck fn.body = true := by
  obtain ⟨abi, function⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  have declaration : VM.functionType wasm index = .ok signature := by
    cases type : VM.functionType wasm index <;> simp_all [Except.toOption]
  cases found : wasm.functions[index - wasm.imports.size]? with
  | none => simp [found] at function
  | some fn =>
    have ⟨declares, body⟩ : fn.locals = locals ∧ bodyCheck fn.body = true := by
      simpa [found, Bool.and_eq_true] using function
    exact ⟨fn, defined, rfl, declaration, declares, body⟩

/-- Check the Controller's public repay export and its call to the shared decoder. -/
def controllerRepayEntryChecked (wasm : Module) : Bool :=
  (repayExport wasm).any (fun entry => entry.index == 409) &&
  functionChecked wasm 409 repayType repayLocals entryBodyChecked &&
  functionChecked wasm accountDecoderIndex decoderType decoderLocals (fun _ => true) &&
  (wasm.globals[0]?).any (fun global => global.mutable && decide (global.init.type = .i32))

private def args (caller wire repayments : Word) : Array SorobanLean.Wasm.Value :=
  #[.i64 caller, .i64 wire, .i64 repayments]

private def outerFrame : VM.Frame := {result := some .i64}

private def locals (caller wire repayments : Word) : Array SorobanLean.Wasm.Value :=
  args caller wire repayments ++ #[.i32 0, .i32 0, .i32 0, .i32 0, .i32 0,
    .i64 0, .i64 0, .i64 0, .i64 0, .i64 0]

private def entryState (inst : VM.Instance) (initial : σ) (locals : Array SorobanLean.Wasm.Value)
    (code : List Instr) (labels : List VM.Label := []) (stack : List SorobanLean.Wasm.Value := []) : VM.State σ :=
  { inst
    «host» := initial
    frame := {result := some .i64, locals, code, stack, labels}
    callers := [outerFrame] }

private def scratch (inst : VM.Instance) (base : BitVec 32) : VM.Instance :=
  {inst with globals := inst.globals.setIfInBounds 0 (.i32 base)}

private def entryLabel : VM.Label := ⟨.block, none, [], [.unreachable]⟩

private def decoderCaller (caller wire repayments : Word) (base : BitVec 32) (rest : List Instr) : VM.Frame :=
  { result := some .i64
    locals := ((locals caller wire repayments).setIfInBounds 3 (.i32 base)).setIfInBounds 4 (.i32 (base + 48))
    code := rest
    labels := [entryLabel] }

private def decoderFrame (ptr : BitVec 32) (wire : Word) (body : List Instr) : VM.Frame :=
  {result := none, locals := #[.i32 ptr, .i64 wire, .i32 0, .i64 0], code := body}

set_option maxHeartbeats 1200000 in
/-- Starting at the loaded public `repay` export, execute the scratch
allocation and caller tag guard. An Address tag enters the checked `f249`
decoder. A different tag reaches `unreachable` with the original Host state. -/
theorem loaded_controller_repay_enters_decoder
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerRepayEntryChecked controller.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : σ) (top : BitVec 32) (caller wire repayments : Word)
    (stackTop : inst.globals[0]? = some (.i32 top))
    (room : 13 ≤ limits.locals) :
    ∃ exportBody decoderBody rest,
      controller.core.functions[409 - controller.core.imports.size]?.map (·.body) = some exportBody ∧
      accountDecoderBody controller.core = some decoderBody ∧
      let start := entryState inst initial (locals caller wire repayments) exportBody
      let base := top - 304
      let inner := {start with
        inst := scratch inst base
        frame := decoderFrame (base + 48) wire decoderBody
        callers := decoderCaller caller wire repayments base rest :: start.callers }
      let trapped := entryState (scratch inst base) initial
        ((locals caller wire repayments).setIfInBounds 3 (.i32 base)) [.unreachable]
      (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "repay"
          (args caller wire repayments) fuel limits =
        let (result, updated) := VM.run controller.core guestHost limits fuel start
        (result, updated.host)) ∧
      (caller &&& 255 = 77 → VM.Advances (VM.step controller.core guestHost limits) start inner) ∧
      (caller &&& 255 ≠ 77 → ∃ count,
        VM.Terminates (VM.step controller.core guestHost limits) start count (.error .unreachable) trapped) := by
  let wasm := controller.core
  obtain ⟨⟨⟨exportOk, entryOk⟩, decoderOk⟩, globalOk⟩ := by
    simpa only [controllerRepayEntryChecked, Bool.and_eq_true] using checked
  obtain ⟨fn, defined, found, signature, entries, body⟩ := checkedFunction entryOk
  obtain ⟨decoder, decoderDefined, decoderFound, decoderSignature, decoderEntries, _⟩ := checkedFunction decoderOk
  obtain ⟨rest, exactCode⟩ := bodyShape body
  obtain ⟨entry, exported, atEntry⟩ : ∃ entry, repayExport wasm = some entry ∧ entry.index = 409 := by
    change (repayExport wasm).any (fun entry => entry.index == 409) = true at exportOk
    cases foundExport : repayExport wasm with
    | none => simp [foundExport] at exportOk
    | some entry => exact ⟨entry, rfl, by simpa [foundExport] using exportOk⟩
  obtain ⟨global, globalFound, mutable, globalType⟩ : ∃ global,
      wasm.globals[0]? = some global ∧ global.mutable = true ∧ global.init.type = .i32 := by
    change (wasm.globals[0]?).any (fun global => global.mutable && decide (global.init.type = .i32)) = true at globalOk
    cases foundGlobal : wasm.globals[0]? with
    | none => simp [foundGlobal] at globalOk
    | some global =>
      have flags : global.mutable = true ∧ global.init.type = .i32 := by
        simpa [foundGlobal, Bool.and_eq_true] using globalOk
      exact ⟨global, rfl, flags⟩
  refine ⟨fn.body, decoder.body, rest, ?_, ?_, ?_, ?_⟩
  · change (wasm.functions[409 - wasm.imports.size]?).map (·.body) = some fn.body
    rw [found]
    rfl
  · change (if wasm.imports.size ≤ accountDecoderIndex then
      (wasm.functions[accountDecoderIndex - wasm.imports.size]?).map (·.body) else none) = some decoder.body
    rw [ite_eq_left decoderDefined, decoderFound]
    rfl
  · intro fuel
    have types : (args caller wire repayments).map SorobanLean.Wasm.Value.type = repayType.params := by
      simp [args, repayType, SorobanLean.Wasm.Value.type]
    have exportRun := VM.runExportOnInstance_defined wasm guestHost initial "repay" (args caller wire repayments)
      fuel limits entry repayType fn inst exported (atEntry.symm ▸ signature) types (atEntry.symm ▸ defined)
      (atEntry.symm ▸ found) (by rw [entries]; exact room)
    dsimp only at exportRun
    rw [entries] at exportRun
    have zeroes : Array.replicate 5 (SorobanLean.Wasm.Value.i32 0#32) ++
        Array.replicate 5 (SorobanLean.Wasm.Value.i64 0#64) =
        #[.i32 0, .i32 0, .i32 0, .i32 0, .i32 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0] := by decide
    simp [repayLocals, repayType, ValType.zero, Array.append_assoc] at exportRun
    rw [zeroes] at exportRun
    simpa [entryState, locals, outerFrame] using exportRun
  · let step := VM.step wasm guestHost limits
    let base := top - 304
    let allocated := scratch inst base
    let initialLocals := locals caller wire repayments
    let baseLocals := initialLocals.setIfInBounds 3 (.i32 base)
    let ptr := base + 48
    let ptrLocals := baseLocals.setIfInBounds 4 (.i32 ptr)
    let outer : List Instr := [.block none (decoderPrefix ++ rest), .unreachable]
    let afterGlobal := [.const (.i32 304), .numeric (.bin .i32 .sub), .localTee 3, .globalSet 0] ++ outer
    let first := entryState inst initial initialLocals (allocate ++ outer)
    let staged := entryState allocated initial baseLocals outer
    let pending := entryState allocated initial ptrLocals (.call accountDecoderIndex :: rest) [entryLabel]
      [.i64 wire, .i32 ptr]
    have begins : step first = .next (entryState inst initial initialLocals afterGlobal [] [.i32 top]) := by
      have read := VM.global_get_step wasm guestHost limits (entryState inst initial initialLocals []) afterGlobal 0
      simpa only [step, first, entryState, allocate, afterGlobal, stackTop, List.cons_append, List.nil_append] using read
    have globalSet : step (entryState inst initial baseLocals (.globalSet 0 :: outer) [] [.i32 base]) = .next staged := by
      have write := VM.global_set_step wasm guestHost limits (entryState inst initial baseLocals [] [] [.i32 base]) outer 0
      have typeMatches : global.init.type = (SorobanLean.Wasm.Value.i32 base).type := globalType
      simpa only [step, entryState, staged, allocated, scratch, globalFound, mutable, typeMatches, ite_true] using write
    have stackTrace : VM.Advances step first staged :=
      .next begins (.next rfl (.next rfl (.next rfl (.next globalSet .refl))))
    let insideBlock := entryState allocated initial baseLocals (decoderPrefix ++ rest) [entryLabel]
    let afterGuardCode := decoderOperands ++ .call accountDecoderIndex :: rest
    let compareState := entryState allocated initial baseLocals
      (.numeric (.rel .i64 .ne) :: .brIf 0 :: afterGuardCode) [entryLabel] [.i64 77, .i64 (caller &&& 255)]
    let atGuard := entryState allocated initial baseLocals (.brIf 0 :: afterGuardCode) [entryLabel] [.i32 0]
    let preparesPointer := entryState allocated initial baseLocals afterGuardCode [entryLabel]
    have enters : step staged = .next insideBlock := rfl
    have callerBits : VM.Advances step insideBlock compareState :=
      .next rfl (.next rfl (.next rfl (.next rfl .refl)))
    have compareTag (callerTag : caller &&& 255 = 77) : step compareState = .next atGuard := by
      dsimp only [compareState]
      rw [callerTag]
      rfl
    have guardPassed : step atGuard = .next preparesPointer := rfl
    let atWireCode := .localGet 1 :: .call accountDecoderIndex :: rest
    let atTeeCode := .localTee 4 :: atWireCode
    let atAddCode := .numeric (.bin .i32 .add) :: atTeeCode
    let atConstantCode := .const (.i32 48) :: atAddCode
    let atConstant := entryState allocated initial baseLocals atConstantCode [entryLabel] [.i32 base]
    let atAdd := entryState allocated initial baseLocals atAddCode [entryLabel] [.i32 48, .i32 base]
    let atTee := entryState allocated initial baseLocals atTeeCode [entryLabel] [.i32 ptr]
    let atWire := entryState allocated initial ptrLocals atWireCode [entryLabel] [.i32 ptr]
    have baseFound : baseLocals[3]? = some (.i32 base) := rfl
    have loadsBase : step preparesPointer = .next atConstant := by
      have read := VM.local_get_step wasm guestHost limits (entryState allocated initial baseLocals [] [entryLabel])
        atConstantCode 3
      simpa only [step, entryState, preparesPointer, afterGuardCode, decoderOperands, atConstant,
        atConstantCode, atAddCode, atTeeCode, atWireCode, baseFound, List.cons_append, List.nil_append] using read
    have sizePushed : step atConstant = .next atAdd := rfl
    have pointerAdded : step atAdd = .next atTee := rfl
    have oldPointer : baseLocals[4]? = some (.i32 0) := rfl
    have savesPointer : step atTee = .next atWire := by
      have save := VM.local_write_step wasm guestHost limits
        (entryState allocated initial baseLocals [] [entryLabel] [.i32 ptr]) atWireCode 4 true
      simpa only [step, entryState, atTee, atTeeCode, atWire, ptrLocals, oldPointer,
        SorobanLean.Wasm.Value.type, ite_true] using save
    have wireFound : ptrLocals[1]? = some (.i64 wire) := by
      change (baseLocals.setIfInBounds 4 (.i32 ptr))[1]? = _
      rw [Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 1)]
      change (initialLocals.setIfInBounds 3 (.i32 base))[1]? = _
      rw [Array.getElem?_setIfInBounds_ne (by decide : 3 ≠ 1)]
      rfl
    have loadsWire : step atWire = .next pending := by
      have read := VM.local_get_step wasm guestHost limits
        (entryState allocated initial ptrLocals [] [entryLabel] [.i32 ptr]) (.call accountDecoderIndex :: rest) 1
      simpa only [step, entryState, atWire, atWireCode, pending, wireFound] using read
    have prepareOperands : VM.Advances step preparesPointer pending :=
      .next loadsBase (.next sizePushed (.next pointerAdded (.next savesPointer (.next loadsWire .refl))))
    have calls : step pending = .next {pending with
        frame := decoderFrame ptr wire decoder.body
        callers := decoderCaller caller wire repayments base rest :: pending.callers} := by
      have call := VM.call_defined_step wasm guestHost limits pending rest accountDecoderIndex decoderType decoder
        decoderDefined decoderFound decoderSignature
      have decoderRoom : ¬ 4 > limits.locals := by omega
      dsimp only at call
      rw [decoderEntries] at call
      simpa [step, pending, entryState, decoderType, decoderFrame, decoderCaller, decoderLocals,
        ptrLocals, baseLocals, initialLocals, ptr, SorobanLean.Wasm.Value.type, ValType.zero, decoderRoom] using call
    have initialCode : entryState inst initial initialLocals fn.body = first := by
      rw [exactCode]
    have common : VM.Advances step (entryState inst initial initialLocals fn.body) compareState :=
      initialCode ▸ stackTrace.trans (.next enters callerBits)
    constructor
    · intro valid
      exact common.trans (.next (compareTag valid) (.next guardPassed (prepareOperands.trans (.next calls .refl))))
    · intro invalid
      let reject := entryState allocated initial baseLocals (.brIf 0 :: afterGuardCode) [entryLabel] [.i32 1]
      let trapped := entryState allocated initial baseLocals [.unreachable]
      have flag : Integer.evalRel .ne (caller &&& 255) 77 = 1 := by
        have different : ((caller &&& 255) != (77 : Word)) = true := bne_iff_ne.mpr invalid
        change (BitVec.ofBool ((caller &&& 255) != (77 : Word))).setWidth 32 = 1
        rw [different]
        rfl
      have choosesRejection : step compareState = .next reject := by
        change VM.Step.next (entryState allocated initial baseLocals (.brIf 0 :: afterGuardCode)
          [entryLabel] [.i32 (Integer.evalRel .ne (caller &&& 255) 77)]) = _
        rw [flag]
      have skipsDecoder : step reject = .next trapped := rfl
      have rejected : step trapped = .done (.error .unreachable) trapped := rfl
      exact common.thenTerminates (.next choosesRejection (.next skipsDecoder (.done rejected)))

/-- The public repay frame resumes with an exact account ID in its result
pair at frame offsets 48 and 56. The decoder preserves live Host state. -/
def RepayAccountDecoded {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : σ)
    (top : BitVec 32) (caller wire repayments account : Word) (memory : MemoryState) : Prop :=
  ∃ exportBody rest flagBytes valueBytes,
    let start := entryState inst initial (locals caller wire repayments) exportBody
    let base := top - 304
    let ptr := base + 48
    let resumed := {start with
      frame := decoderCaller caller wire repayments base rest
      inst := {scratch inst base with memory := some {memory with bytes := valueBytes}} }
    (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "repay"
        (args caller wire repayments) fuel limits =
      let (result, updated) := VM.run controller.core guestHost limits fuel start
      (result, updated.host)) ∧
    Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes ∧
    Memory.store flagBytes ptr 8 8 account = .ok valueBytes ∧
    VM.Advances (VM.step controller.core guestHost limits) start resumed

set_option maxHeartbeats 1150000 in
/-- The checked public Controller repay export decodes either an inline U64
or a linked Host U64 object and returns from the same shared decoder. -/
theorem loaded_controller_repay_decodes_account
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (entryChecked : controllerRepayEntryChecked controller.core = true)
    (inlineShape : inlineChecked controller.core = true)
    (objectShape : objectChecked controller.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State) (top : BitVec 32)
    (caller wire repayments account : Word) (memory : MemoryState)
    (stackTop : inst.globals[0]? = some (.i32 top)) (callerTag : caller &&& 255 = 77)
    (room : 13 ≤ limits.locals) (visible : inst.memory = some memory)
    (bounds : ((top - 304) + 48 : BitVec 32).toNat + 16 ≤ memory.bytes.size)
    (decoded : (Integer.wrapI64 wire &&& 255 = 6 ∧ account = wire >>> 8) ∨
      (Value.rawTag wire = 64 ∧ GuestObjects.readU64 initial.objects wire = .ok account)) :
    let guestHost := LinkedLedger.contractFrameHost controller.interfaceVersion.protocol controller.core ctx runChild
    RepayAccountDecoded controller guestHost limits inst initial top caller wire repayments account memory := by
  let guestHost := LinkedLedger.contractFrameHost controller.interfaceVersion.protocol controller.core ctx runChild
  obtain ⟨exportBody, body, rest, _, decoderFound, fromExport, entered, _⟩ :=
    loaded_controller_repay_enters_decoder controller entryChecked guestHost limits inst initial top caller wire repayments
      stackTop room
  let start := entryState inst initial (locals caller wire repayments) exportBody
  let base := top - 304
  let ptr := base + 48
  let state := {start with inst := scratch inst base}
  let resumed := decoderCaller caller wire repayments base rest
  have memoryPresent : state.inst.memory = some memory := visible
  obtain ⟨flagBytes, valueBytes, flagStored, valueStored⟩ := store_result memory.bytes ptr account bounds
  have returns : ∃ code, accountDecoderBody controller.core = some code ∧
      VM.Advances (VM.step controller.core guestHost limits)
        {state with frame := decoderFrame ptr wire code, callers := resumed :: start.callers}
        {state with
          frame := resumed
          callers := start.callers
          inst := {state.inst with memory := some {memory with bytes := valueBytes}}} := by
    rcases decoded with ⟨tag, rfl⟩ | ⟨tag, read⟩
    · exact inline_account_decoder_returns controller.core guestHost limits state resumed start.callers memory
        ptr wire flagBytes valueBytes inlineShape tag memoryPresent flagStored valueStored
    · exact object_account_decoder_returns controller.interfaceVersion.protocol controller.core ctx runChild limits
        state resumed start.callers memory ptr wire account flagBytes valueBytes objectShape tag read
        memoryPresent flagStored valueStored
  obtain ⟨code, sameCode, advances⟩ := returns
  have selected : code = body := Option.some.inj (sameCode.symm.trans decoderFound)
  subst code
  exact ⟨exportBody, rest, flagBytes, valueBytes, fromExport, flagStored, valueStored, (entered callerTag).trans advances⟩

end LendingRepay.ControllerEntry

#audit_soroban_theorem LendingRepay.ControllerEntry.loaded_controller_repay_enters_decoder
#audit_soroban_theorem LendingRepay.ControllerEntry.loaded_controller_repay_decodes_account
