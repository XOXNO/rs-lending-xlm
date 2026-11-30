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

private def batchMarkerStore : MemoryOp := .store .i32 4 2 48
private def batchMarkerLoad : MemoryOp := .load .i32 4 false 2 48

private def readDecodedAccount : List Instr :=
  [.localGet 3, .memory (.load .i64 8 false 3 48), .const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0,
    .localGet 3, .memory (.load .i64 8 false 3 56), .localSet 8]

private def markBatch : List Instr :=
  [.localGet 3, .const (.i32 4), .memory batchMarkerStore, .localGet 3, .memory batchMarkerLoad, .drop]

private def batchTagCode : List Instr :=
  [.localGet 2, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 75), .numeric (.rel .i64 .ne), .brIf 0]

private def postDecoder : List Instr := readDecodedAccount ++ markBatch ++ batchTagCode ++ [.localGet 0, .call 226]

private abbrev checkPrefix := LendingSupply.ReceiptSubtraction.checksPrefix

private def entryBlockChecked : List Instr → Bool
  | [.block none block, .unreachable] => checkPrefix (decoderPrefix ++ postDecoder) block
  | _ => false

private def entryBodyChecked (body : List Instr) : Bool :=
  checkPrefix allocate body && entryBlockChecked (body.drop allocate.length)

private theorem bodyShape {body : List Instr} (checked : entryBodyChecked body = true) :
    ∃ rest, body = allocate ++ [.block none (decoderPrefix ++ (postDecoder ++ rest)), .unreachable] := by
  obtain ⟨base, block⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨tail, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix base
  rw [List.drop_left] at block
  unfold entryBlockChecked at block
  split at block
  · obtain ⟨rest, rfl⟩ := LendingSupply.ReceiptSubtraction.checked_has_prefix block
    exact ⟨rest, by rw [List.append_assoc decoderPrefix postDecoder rest]⟩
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
        callers := decoderCaller caller wire repayments base (postDecoder ++ rest) :: start.callers }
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
  obtain ⟨tail, exactCode⟩ := bodyShape body
  let rest := postDecoder ++ tail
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
  refine ⟨fn.body, decoder.body, tail, ?_, ?_, ?_, ?_⟩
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
      frame := decoderCaller caller wire repayments base (postDecoder ++ rest)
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
  let resumed := decoderCaller caller wire repayments base (postDecoder ++ rest)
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

private theorem loadWrittenWord (before after : Memory.LinearMemory) (base offset : BitVec 32)
    (width : Nat) (word : BitVec (8 * width))
    (within : Memory.effectiveAddress base offset + width ≤ before.size)
    (written : Memory.store before base offset width word = .ok after) :
    Memory.loadU (8 * width) width after base offset = .ok word := by
  have inRange : word.toNat < 256 ^ width := by
    rw [show 256 = 2 ^ 8 by decide, ← Nat.pow_mul]
    exact word.isLt
  have roundtrip := Memory.store_load_roundtrip before base offset width word
  rw [written] at roundtrip
  simp only [Except.bind, ite_eq_left within, Nat.mod_eq_of_lt inRange] at roundtrip
  cases observed : Memory.load after base offset width with
  | error trap => simp [observed, Except.map] at roundtrip
  | ok observedWord =>
    have exactWord : observedWord.toNat = word.toNat := by
      simpa [observed, Except.map] using roundtrip
    simp [Memory.loadU, observed, BitVec.eq_of_toNat_eq exactWord, Except.map]

private theorem loadBeforeWrite (before after : Memory.LinearMemory) (base readOffset writeOffset : BitVec 32)
    (readWidth writeWidth resultWidth : Nat) (word : BitVec w)
    (written : Memory.store before base writeOffset writeWidth word = .ok after)
    (within : Memory.effectiveAddress base readOffset + readWidth ≤ before.size)
    (disjoint : Memory.effectiveAddress base readOffset + readWidth ≤ Memory.effectiveAddress base writeOffset) :
    Memory.loadU resultWidth readWidth after base readOffset = Memory.loadU resultWidth readWidth before base readOffset := by
  obtain ⟨size, _, outside⟩ := Memory.store_spec written
  let start := Memory.effectiveAddress base readOffset
  have afterFits : start + readWidth ≤ after.size := by rwa [size]
  have same : Memory.readBytes after start readWidth = Memory.readBytes before start readWidth := by
    apply List.ext_getElem?
    intro i
    by_cases index : i < readWidth
    · rw [Memory.readBytes_get afterFits index, Memory.readBytes_get within index]
      exact outside _ (.inl (by change start + i < _; omega))
    · rw [List.getElem?_eq_none (by rw [Memory.readBytes_length afterFits]; omega),
        List.getElem?_eq_none (by rw [Memory.readBytes_length within]; omega)]
  change Memory.loadU resultWidth readWidth after base readOffset = _
  simp only [Memory.loadU, Memory.load, size, ← show start = Memory.effectiveAddress base readOffset from rfl, same]

private theorem decoderPointerNat (base : BitVec 32) (noWrap : base.toNat + 48 < 2^32) :
    (base + 48).toNat = base.toNat + 48 := by
  rw [BitVec.toNat_add]
  exact Nat.mod_eq_of_lt noWrap

private theorem decodedPairLoads (memory : MemoryState) (base : BitVec 32) (account : Word)
    (flagBytes valueBytes : Memory.LinearMemory)
    (noWrap : base.toNat + 48 < 2^32)
    (bounds : (base + 48).toNat + 16 ≤ memory.bytes.size)
    (flag : Memory.store memory.bytes (base + 48) 0 8 (0#64) = .ok flagBytes)
    (value : Memory.store flagBytes (base + 48) 8 8 account = .ok valueBytes) :
    Memory.loadU 64 8 valueBytes base 48 = .ok 0 ∧
    Memory.loadU 64 8 valueBytes base 56 = .ok account := by
  let ptr := base + 48
  have addr : ptr.toNat = base.toNat + 48 := decoderPointerNat base noWrap
  have firstAddr : Memory.effectiveAddress base 48 = Memory.effectiveAddress ptr 0 := by
    change base.toNat + 48 = ptr.toNat + 0
    rw [addr, Nat.add_zero]
  have secondAddr : Memory.effectiveAddress base 56 = Memory.effectiveAddress ptr 8 := by
    change base.toNat + 56 = ptr.toNat + 8
    rw [addr]
  have fitsFlag : Memory.effectiveAddress ptr 0 + 8 ≤ memory.bytes.size := by
    change ptr.toNat + 0 + 8 ≤ _
    change ptr.toNat + 16 ≤ _ at bounds
    omega
  have earlierFits : Memory.effectiveAddress ptr 0 + 8 ≤ flagBytes.size := by
    rw [(Memory.store_spec flag).1]
    exact fitsFlag
  have fitsValue : Memory.effectiveAddress ptr 8 + 8 ≤ flagBytes.size := by
    rw [(Memory.store_spec flag).1]
    exact bounds
  have readsFlag := loadWrittenWord memory.bytes flagBytes ptr 0 8 0 fitsFlag flag
  have preserved := loadBeforeWrite flagBytes valueBytes ptr 0 8 8 8 64 account value earlierFits
    (by change ptr.toNat + 0 + 8 ≤ ptr.toNat + 8; omega)
  have readsValue := loadWrittenWord flagBytes valueBytes ptr 8 8 account fitsValue value
  constructor
  · simpa only [Memory.loadU, Memory.load, firstAddr] using preserved.trans readsFlag
  · simpa only [Memory.loadU, Memory.load, secondAddr] using readsValue

private abbrev frame := @LendingSupply.ReceiptSubtraction.frame

private theorem getsLocal (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (index : Nat) (value : SorobanLean.Wasm.Value)
    (rest : List Instr) (stack : List SorobanLean.Wasm.Value)
    (found : state.frame.locals[index]? = some value) :
    VM.step wasm guestHost limits (frame state state.frame.locals (.localGet index :: rest) stack) =
      .next (frame state state.frame.locals rest (value :: stack)) := by
  have read := VM.local_get_step wasm guestHost limits (frame state state.frame.locals [] stack) rest index
  simpa only [LendingSupply.ReceiptSubtraction.frame, found] using read

private theorem readsAccount (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (base : BitVec 32) (old account : Word) (memory : MemoryState) (rest : List Instr)
    (baseLocal : state.frame.locals[3]? = some (.i32 base))
    (oldAccount : state.frame.locals[8]? = some (.i64 old))
    (visible : state.inst.memory = some memory)
    (flag : Memory.loadU 64 8 memory.bytes base 48 = .ok 0)
    (value : Memory.loadU 64 8 memory.bytes base 56 = .ok account) :
    VM.Advances (VM.step wasm guestHost limits) (frame state state.frame.locals (readDecodedAccount ++ rest))
      (frame state (state.frame.locals.setIfInBounds 8 (.i64 account)) rest) := by
  let step := VM.step wasm guestHost limits
  let live := state.frame.locals
  let saveCode := .localSet 8 :: rest
  let accountCode := .memory (.load .i64 8 false 3 56) :: saveCode
  let accountAddress := .localGet 3 :: accountCode
  let flagRest := [.const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0] ++ accountAddress
  let flagCode := .memory (.load .i64 8 false 3 48) :: flagRest
  have readFlag := LendingSupply.ReceiptSubtraction.step_load_i64 wasm guestHost limits (frame state live [])
    memory base 48 0 [] flagRest visible flag
  have passed : VM.Advances step (frame state live flagRest [.i64 0]) (frame state live accountAddress) :=
    .next rfl (.next rfl (.next rfl .refl))
  have readValue := LendingSupply.ReceiptSubtraction.step_load_i64 wasm guestHost limits (frame state live [])
    memory base 56 account [] saveCode visible value
  have storesLocal : step (frame state live saveCode [.i64 account]) =
      .next (frame state (live.setIfInBounds 8 (.i64 account)) rest) := by
    have writes := VM.local_write_step wasm guestHost limits (frame state live [] [.i64 account]) rest 8 false
    simpa only [step, live, saveCode, LendingSupply.ReceiptSubtraction.frame, oldAccount,
      SorobanLean.Wasm.Value.type, ite_true, ite_false, Bool.false_eq_true] using writes
  exact .next (getsLocal wasm guestHost limits state 3 (.i32 base) flagCode [] baseLocal)
    (.next readFlag (passed.trans (.next (getsLocal wasm guestHost limits state 3 (.i32 base) accountCode [] baseLocal)
      (.next readValue (.next storesLocal .refl)))))

private theorem storesMarker (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (base : BitVec 32) (memory : MemoryState) (bytes : Memory.LinearMemory)
    (rest : List Instr) (visible : state.inst.memory = some memory)
    (written : Memory.store memory.bytes base 48 4 (4#32) = .ok bytes) :
    VM.step wasm guestHost limits
      (frame state state.frame.locals (.memory batchMarkerStore :: rest) [.i32 4, .i32 base]) =
      .next (frame {state with inst := {state.inst with memory := some {memory with bytes}}}
        state.frame.locals rest) := by
  have evaluated : Operands.evalMemory batchMarkerStore state.inst.memory [.i32 4, .i32 base] =
      .ok (some {memory with bytes}, []) := by
    rw [visible]
    change Operands.evalMemory (.store .i32 4 2 48) (some memory)
      (Operands.pack .i32 (4#32) :: .i32 base :: []) = _
    rw [Operands.store_step memory base 48 .i32 4 2 (4#32) [] (by decide), written]
    rfl
  let exec : Except Trap (VM.Step σ) := do
    let (memory, stack) ← Operands.evalMemory batchMarkerStore state.inst.memory [.i32 4, .i32 base]
    return .next (frame {state with inst := {state.inst with memory}} state.frame.locals rest stack)
  change (match exec with
    | .error trap => VM.Step.done (.error trap) (frame state state.frame.locals
        (.memory batchMarkerStore :: rest) [.i32 4, .i32 base])
    | .ok result => result) = _
  unfold exec
  rw [evaluated]
  rfl

private theorem writesBatchMarker (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (base : BitVec 32) (memory : MemoryState) (bytes : Memory.LinearMemory) (rest : List Instr)
    (baseLocal : state.frame.locals[3]? = some (.i32 base)) (visible : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes base 48 4 (4#32) = .ok bytes)
    (loaded : Memory.loadU 32 4 bytes base 48 = .ok 4) :
    VM.Advances (VM.step wasm guestHost limits) (frame state state.frame.locals (markBatch ++ rest))
      (frame {state with inst := {state.inst with memory := some {memory with bytes}}} state.frame.locals rest) := by
  let step := VM.step wasm guestHost limits
  let live := state.frame.locals
  let updated := {state with inst := {state.inst with memory := some {memory with bytes}}}
  let readCode := .memory batchMarkerLoad :: .drop :: rest
  let afterStore := .localGet 3 :: readCode
  let beforeStore := .memory batchMarkerStore :: afterStore
  let afterGet := .const (.i32 4) :: beforeStore
  have pushesMarker : step (frame state live afterGet [.i32 base]) =
      .next (frame state live beforeStore [.i32 4, .i32 base]) := rfl
  have doesStore := storesMarker wasm guestHost limits state base memory bytes afterStore visible stored
  have markerRead := LendingSupply.ReceiptSubtraction.step_load_i32 wasm guestHost limits (frame updated live [])
    {memory with bytes} base 48 4 2 4 [] (.drop :: rest) (by decide) rfl loaded
  have drops : step (frame updated live (.drop :: rest) [.i32 4]) = .next (frame updated live rest) := rfl
  exact .next (getsLocal wasm guestHost limits state 3 (.i32 base) afterGet [] baseLocal)
    (.next pushesMarker (.next doesStore (.next (getsLocal wasm guestHost limits updated 3 (.i32 base)
      readCode [] baseLocal) (.next markerRead (.next drops .refl)))))

private theorem selectsBatch (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (caller repayments : Word) (rest : List Instr)
    (callerLocal : state.frame.locals[0]? = some (.i64 caller))
    (batchLocal : state.frame.locals[2]? = some (.i64 repayments))
    (active : state.frame.labels = [entryLabel]) :
    let step := VM.step wasm guestHost limits
    let live := state.frame.locals
    let start := frame state live (batchTagCode ++ .localGet 0 :: .call 226 :: rest)
    let selected := frame state live (.call 226 :: rest) [.i64 caller]
    let trapped := frame {state with frame := {state.frame with labels := []}} live [.unreachable]
    (repayments &&& 255 = 75 → VM.Advances step start selected) ∧
    (repayments &&& 255 ≠ 75 → ∃ count, VM.Terminates step start count (.error .unreachable) trapped) := by
  dsimp only
  let step := VM.step wasm guestHost limits
  let live := state.frame.locals
  let acceptedCode := .localGet 0 :: .call 226 :: rest
  let testedCode := .brIf 0 :: acceptedCode
  let compareCode := .numeric (.rel .i64 .ne) :: testedCode
  let beforeConstant := .const (.i64 75) :: compareCode
  let afterBatch := [.const (.i64 255), .numeric (.bin .i64 .and)] ++ beforeConstant
  let compare := frame state live compareCode [.i64 75, .i64 (repayments &&& 255)]
  have reachesCompare : VM.Advances step (frame state live (batchTagCode ++ acceptedCode)) compare :=
    .next (getsLocal wasm guestHost limits state 2 (.i64 repayments) afterBatch [] batchLocal)
      (.next rfl (.next rfl (.next rfl .refl)))
  constructor
  · intro tag
    let accepted := frame state live testedCode [.i32 0]
    have passed : step compare = .next accepted := by
      dsimp only [compare]
      rw [tag]
      rfl
    have continues : step accepted = .next (frame state live acceptedCode) := rfl
    exact reachesCompare.trans (.next passed (.next continues
      (.next (getsLocal wasm guestHost limits state 0 (.i64 caller) (.call 226 :: rest) [] callerLocal) .refl)))
  · intro wrong
    let rejected := frame state live testedCode [.i32 1]
    let trapped := frame {state with frame := {state.frame with labels := []}} live [.unreachable]
    have flag : Integer.evalRel .ne (repayments &&& 255) 75 = 1 := by
      have different : ((repayments &&& 255) != (75 : Word)) = true := bne_iff_ne.mpr wrong
      change (BitVec.ofBool ((repayments &&& 255) != (75 : Word))).setWidth 32 = 1
      rw [different]
      rfl
    have choosesRejection : step compare = .next rejected := by
      change VM.Step.next (frame state live testedCode [.i32 (Integer.evalRel .ne (repayments &&& 255) 75)]) = _
      rw [flag]
    have jumps : step rejected = .next trapped := by
      change step {state with frame := {state.frame with code := testedCode, stack := [.i32 1]}} =
        .next {state with frame := {state.frame with code := [.unreachable], stack := [], labels := []}}
      dsimp only
      rw [active]
      rfl
    have stops : step trapped = .done (.error .unreachable) trapped := rfl
    exact reachesCompare.thenTerminates (.next choosesRejection (.next jumps (.done stops)))

private theorem decoderLocalUnchanged (caller wire repayments : Word) (base : BitVec 32) (rest : List Instr)
    (index : Nat) (notBase : 3 ≠ index) (notPointer : 4 ≠ index) :
    (decoderCaller caller wire repayments base rest).locals[index]? = (locals caller wire repayments)[index]? := by
  simp only [decoderCaller, Array.getElem?_setIfInBounds_ne notBase, Array.getElem?_setIfInBounds_ne notPointer]

set_option maxHeartbeats 1000000 in
private theorem postDecoderSelectsBatch (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (base : BitVec 32) (oldAccount account caller repayments : Word)
    (memory : MemoryState) (markedBytes : Memory.LinearMemory) (rest : List Instr)
    (code : state.frame.code = postDecoder ++ rest) (empty : state.frame.stack = [])
    (active : state.frame.labels = [entryLabel])
    (baseAt : state.frame.locals[3]? = some (.i32 base))
    (accountAt : state.frame.locals[8]? = some (.i64 oldAccount))
    (callerAt : state.frame.locals[0]? = some (.i64 caller))
    (batchAt : state.frame.locals[2]? = some (.i64 repayments))
    (visible : state.inst.memory = some memory)
    (readFlag : Memory.loadU 64 8 memory.bytes base 48 = .ok 0)
    (readValue : Memory.loadU 64 8 memory.bytes base 56 = .ok account)
    (wroteMarker : Memory.store memory.bytes base 48 4 (4#32) = .ok markedBytes)
    (markerLoaded : Memory.loadU 32 4 markedBytes base 48 = .ok 4) :
    let step := VM.step wasm guestHost limits
    let updated := {state with inst := {state.inst with memory := some {memory with bytes := markedBytes}}}
    let live := state.frame.locals.setIfInBounds 8 (.i64 account)
    let accepted := frame updated live (.call 226 :: rest) [.i64 caller]
    let trapped := frame {updated with frame := {updated.frame with labels := []}} live [.unreachable]
    (repayments &&& 255 = 75 → VM.Advances step state accepted) ∧
    (repayments &&& 255 ≠ 75 → ∃ count, VM.Terminates step state count (.error .unreachable) trapped) := by
  dsimp only
  let step := VM.step wasm guestHost limits
  let live := state.frame.locals.setIfInBounds 8 (.i64 account)
  let markedCode := batchTagCode ++ .localGet 0 :: .call 226 :: rest
  let afterRead := frame state live (markBatch ++ markedCode)
  let atBatch := frame {state with inst := {state.inst with memory := some {memory with bytes := markedBytes}}}
    live markedCode
  have reads := readsAccount wasm guestHost limits state base oldAccount account memory (markBatch ++ markedCode)
    baseAt accountAt visible readFlag readValue
  have original : frame state state.frame.locals (readDecodedAccount ++ (markBatch ++ markedCode)) = state := by
    have combined : readDecodedAccount ++ (markBatch ++ markedCode) = postDecoder ++ rest := rfl
    simp only [combined, ← code, frame, LendingSupply.ReceiptSubtraction.frame, ← empty]
  have baseKeeps : live[3]? = some (.i32 base) := by
    simpa only [live, Array.getElem?_setIfInBounds_ne (by decide : 8 ≠ 3)] using baseAt
  have marked : VM.Advances step afterRead atBatch :=
    writesBatchMarker wasm guestHost limits afterRead base memory markedBytes markedCode
      baseKeeps visible wroteMarker markerLoaded
  have callerKeeps : live[0]? = some (.i64 caller) := by
    simpa only [live, Array.getElem?_setIfInBounds_ne (by decide : 8 ≠ 0)] using callerAt
  have batchKeeps : live[2]? = some (.i64 repayments) := by
    simpa only [live, Array.getElem?_setIfInBounds_ne (by decide : 8 ≠ 2)] using batchAt
  obtain ⟨selected, rejected⟩ := selectsBatch wasm guestHost limits atBatch caller repayments rest
    callerKeeps batchKeeps active
  have prepared : VM.Advances step state atBatch := original ▸ reads.trans marked
  exact ⟨fun tag => prepared.trans (selected tag), fun wrong => by
    obtain ⟨_, stops⟩ := rejected wrong
    exact prepared.thenTerminates stops⟩

set_option maxHeartbeats 1100000 in
/-- Continue the public repay execution after the shared account decoder.
The Controller saves the exact account ID in local 8 and checks its batch
word. A Vec-tagged batch reaches `f226` with the original caller. Another
tag traps before `f226`, preserving Host state. -/
theorem loaded_controller_repay_checks_batch
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : σ)
    (top : BitVec 32) (caller wire repayments account : Word) (memory : MemoryState)
    (decoded : RepayAccountDecoded controller guestHost limits inst initial top caller wire repayments account memory)
    (noWrap : (top - 304 : BitVec 32).toNat + 48 < 2^32)
    (bounds : ((top - 304) + 48 : BitVec 32).toNat + 16 ≤ memory.bytes.size) :
    ∃ body rest flagBytes valueBytes markerBytes,
      let start := entryState inst initial (locals caller wire repayments) body
      let base := top - 304
      let ptr := base + 48
      let live := ((decoderCaller caller wire repayments base rest).locals).setIfInBounds 8 (.i64 account)
      let finalInstance := {scratch inst base with memory := some {memory with bytes := markerBytes}}
      let atAuth := entryState finalInstance initial live (.call 226 :: rest) [entryLabel] [.i64 caller]
      let trapped := entryState finalInstance initial live [.unreachable]
      let step := VM.step controller.core guestHost limits
      (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "repay"
          (args caller wire repayments) fuel limits =
        let (result, updated) := VM.run controller.core guestHost limits fuel start
        (result, updated.host)) ∧
      Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes ptr 8 8 account = .ok valueBytes ∧
      Memory.store valueBytes base 48 4 (4#32) = .ok markerBytes ∧
      (repayments &&& 255 = 75 → VM.Advances step start atAuth) ∧
      (repayments &&& 255 ≠ 75 → ∃ count, VM.Terminates step start count (.error .unreachable) trapped) := by
  obtain ⟨body, rest, flagBytes, valueBytes, fromExport, flag, value, decoderTrace⟩ := decoded
  let base := top - 304
  let ptr := base + 48
  let afterDecoder := decoderCaller caller wire repayments base (postDecoder ++ rest)
  let decodedMemory := {memory with bytes := valueBytes}
  let state : VM.State σ := {
    frame := afterDecoder
    callers := [outerFrame]
    inst := {scratch inst base with memory := some decodedMemory}
    «host» := initial }
  have baseAt : afterDecoder.locals[3]? = some (.i32 base) := by
    change (((locals caller wire repayments).setIfInBounds 3 (.i32 base)).setIfInBounds 4 (.i32 ptr))[3]? = _
    rw [Array.getElem?_setIfInBounds_ne (by decide : 4 ≠ 3)]
    rfl
  have accountAt : afterDecoder.locals[8]? = some (.i64 0) := by
    rw [show afterDecoder = decoderCaller caller wire repayments base (postDecoder ++ rest) from rfl,
      decoderLocalUnchanged caller wire repayments base _ 8 (by decide) (by decide)]
    rfl
  obtain ⟨readFlag, readValue⟩ := decodedPairLoads memory base account flagBytes valueBytes noWrap bounds flag value
  have bytesSame : valueBytes.size = memory.bytes.size := (Memory.store_spec value).1.trans (Memory.store_spec flag).1
  have address : ptr.toNat = base.toNat + 48 := decoderPointerNat base noWrap
  have markerFits : Memory.effectiveAddress base 48 + 4 ≤ valueBytes.size := by
    change base.toNat + 48 + 4 ≤ _
    rw [bytesSame, ← address]
    exact Nat.le_trans (Nat.add_le_add_left (by decide : 4 ≤ 16) ptr.toNat) bounds
  obtain ⟨markerBytes, wroteMarker⟩ : ∃ bytes, Memory.store valueBytes base 48 4 (4#32) = .ok bytes := by
    cases store : Memory.store valueBytes base 48 4 (4#32) with
    | ok bytes => exact ⟨bytes, rfl⟩
    | error trap =>
      cases trap
      exact False.elim (Nat.not_lt_of_ge markerFits ((Memory.store_trap_iff valueBytes base 48 4 (4#32)).mp store))
  have markerLoaded := loadWrittenWord valueBytes markerBytes base 48 4 4 markerFits wroteMarker
  have callerAt : afterDecoder.locals[0]? = some (.i64 caller) := by
    simp only [afterDecoder, decoderLocalUnchanged caller wire repayments base _ 0 (by decide) (by decide)]
    rfl
  have batchAt : afterDecoder.locals[2]? = some (.i64 repayments) := by
    simp only [afterDecoder, decoderLocalUnchanged caller wire repayments base _ 2 (by decide) (by decide)]
    rfl
  obtain ⟨accepted, rejected⟩ := postDecoderSelectsBatch controller.core guestHost limits state
    base 0 account caller repayments decodedMemory markerBytes rest rfl rfl rfl baseAt accountAt callerAt batchAt
    rfl readFlag readValue wroteMarker markerLoaded
  exact ⟨body, rest, flagBytes, valueBytes, markerBytes, fromExport, flag, value, wroteMarker,
    fun tag => decoderTrace.trans (accepted tag), fun wrong => by
      obtain ⟨_, stops⟩ := rejected wrong
      exact decoderTrace.thenTerminates stops⟩

private def requireAuthImport : Import := ⟨"a", "0", 0⟩
private def requireAuthType : FuncType := ⟨#[.i64], some .i64⟩
private def callerAuthType : FuncType := ⟨#[.i64], none⟩
private def callerAuthBody : List Instr := [.localGet 0, .call 18, .drop, .call 227]

private def callerAuthBodyChecked : List Instr → Bool
  | [.localGet 0, .call 18, .drop, .call 227] => true
  | _ => false

private theorem callerAuthBodyShape {code : List Instr} (checked : callerAuthBodyChecked code = true) :
    code = callerAuthBody := by
  unfold callerAuthBodyChecked at checked
  split at checked
  · rfl
  · contradiction

/-- Bind the shared Controller caller-auth helper and its actual Soroban import. -/
def controllerRepayAuthorizationChecked (wasm : Module) : Bool :=
  functionChecked wasm 226 callerAuthType #[] callerAuthBodyChecked &&
  decide (18 < wasm.imports.size ∧ wasm.imports[18]? = some requireAuthImport ∧
    (VM.functionType wasm 18).toOption = some requireAuthType) &&
  wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

private def callerAuthFrame (state : VM.State GuestLedger.State) (caller : Word)
    (rest code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State GuestLedger.State :=
  { state with
    frame := { result := none, locals := #[.i64 caller], code, stack }
    callers := { state.frame with code := rest, stack := [] } :: state.callers }

set_option maxHeartbeats 800000 in
private theorem linkedCallerAuthorization
    (wasm : Module) (protocol : UInt32) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State) (caller : Word)
    (account : GuestObjects.Account) (rest : List Instr)
    (checked : controllerRepayAuthorizationChecked wasm = true)
    (atCall : state.frame.code = .call 226 :: rest) (stack : state.frame.stack = [.i64 caller])
    (decoded : GuestObjects.readAccount state.host.objects caller = .ok account)
    (unsigned : state.host.signedAuthorization = none) (room : 1 ≤ limits.locals) :
    let step := VM.step wasm (LinkedLedger.contractFrameHost protocol wasm ctx nested) limits
    match SourceAccountAuth.authorize state.host.auth account .current with
    | .ok auth =>
      VM.Advances step state
        (callerAuthFrame {state with «host» := {state.host with auth}} caller rest [.call 227])
    | .error error =>
      VM.Terminates step state 3 (.error (GuestAuth.authTrap error))
        (callerAuthFrame state caller rest [.drop, .call 227] [.i64 caller]) := by
  let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx nested
  let helper := callerAuthFrame state caller rest callerAuthBody
  let pending := callerAuthFrame state caller rest [.call 18, .drop, .call 227] [.i64 caller]
  simp only [controllerRepayAuthorizationChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨helperChecked, importChecked⟩, memoryExported⟩ := checked
  obtain ⟨fn, defined, found, signature, declarations, body⟩ := checkedFunction helperChecked
  obtain ⟨imported, foundImport, importType⟩ := of_decide_eq_true importChecked
  have importSignature : VM.functionType wasm 18 = .ok requireAuthType := by
    cases hint : VM.functionType wasm 18 <;> simp_all [Except.toOption]
  have enters : VM.step wasm guestHost limits state = .next helper := by
    have call := VM.call_defined_step wasm guestHost limits state rest 226 callerAuthType fn defined found signature
    have before : {state with frame := {state.frame with code := .call 226 :: rest}} = state := by
      rw [← atCall]
    dsimp only at call
    rw [before] at call
    have fits : ¬ limits.locals < 1 := Nat.not_lt.mpr room
    simpa [stack, callerAuthType, SorobanLean.Wasm.Value.type, declarations,
      callerAuthBodyShape body, helper, callerAuthFrame, fits] using call
  have pushes : VM.step wasm guestHost limits helper = .next pending := rfl
  have routed := LinkedLedger.contractFrameHost_ledger protocol wasm ctx nested requireAuthImport
    #[.i64 caller] state.inst.memory state.host memoryExported rfl rfl (Or.inl (by decide)) rfl
    (by simp [unsigned])
  have reply := GuestAuth.require_auth_wire ⟨state.host.auth, state.host.objects⟩
    state.inst.memory caller account decoded
  change GuestAuth.invoke requireAuthImport #[.i64 caller] state.inst.memory
    ⟨state.host.auth, state.host.objects⟩ = _ at reply
  have importStep := VM.call_import_step wasm guestHost limits pending [.drop, .call 227] 18 requireAuthType
    requireAuthImport imported foundImport importSignature
  have received :
      VM.step wasm guestHost limits pending =
        match SourceAccountAuth.authorize state.host.auth account .current with
        | .ok auth =>
          .next (callerAuthFrame {state with «host» := {state.host with auth}} caller rest
            [.drop, .call 227] [.i64 Value.fromVoid])
        | .error error =>
          .done (.error (GuestAuth.authTrap error))
            (callerAuthFrame state caller rest [.drop, .call 227] [.i64 caller]) := by
    dsimp [pending, callerAuthFrame, requireAuthType] at importStep
    dsimp [pending, callerAuthFrame]
    rw [importStep]
    have args : (List.take #[ValType.i64].size [SorobanLean.Wasm.Value.i64 caller]).reverse.toArray =
        #[SorobanLean.Wasm.Value.i64 caller] := rfl
    have types : #[SorobanLean.Wasm.Value.i64 caller].map SorobanLean.Wasm.Value.type = #[ValType.i64] := by
      simp [SorobanLean.Wasm.Value.type]
    simp only [args, types, not_true_eq_false, ite_false]
    change guestHost requireAuthImport #[.i64 caller] state.inst.memory state.host = _ at routed
    rw [routed]
    simp only [GuestLedger.invoke, show GuestLedger.route requireAuthImport = some .authorization from rfl]
    rw [reply]
    cases SourceAccountAuth.authorize state.host.auth account .current <;> rfl
  dsimp only
  cases decision : SourceAccountAuth.authorize state.host.auth account .current with
  | error error =>
    rw [decision] at received
    exact .next enters (.next pushes (.done received))
  | ok auth =>
    rw [decision] at received
    exact .next enters (.next pushes (.next received (.next rfl .refl)))

set_option maxHeartbeats 1500000 in
/-- Execute the loaded Controller's public `repay` export through account-ID
decoding, the Vec-tag check, and linked source-account authorization.
Authorization success reaches the flash-loan guard with the decoded account ID
in the suspended repay frame. Authorization failure traps with the original
Host state. The premises describe a valid caller object, the decoder's input,
and the Wasm frame resources. -/
theorem loaded_controller_repay_authorizes_caller
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (entryChecked : controllerRepayEntryChecked controller.core = true)
    (objectShape : objectChecked controller.core = true)
    (authChecked : controllerRepayAuthorizationChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State) (top : BitVec 32)
    (caller wire repayments accountId : Word) (memory : MemoryState) (account : GuestObjects.Account)
    (stackTop : inst.globals[0]? = some (.i32 top))
    (callerTag : caller &&& 255 = 77) (batchTag : repayments &&& 255 = 75)
    (room : 13 ≤ limits.locals) (visible : inst.memory = some memory)
    (noWrap : (top - 304 : BitVec 32).toNat + 48 < 2^32)
    (bounds : ((top - 304) + 48 : BitVec 32).toNat + 16 ≤ memory.bytes.size)
    (decodedId : (Integer.wrapI64 wire &&& 255 = 6 ∧ accountId = wire >>> 8) ∨
      (Value.rawTag wire = 64 ∧ GuestObjects.readU64 initial.objects wire = .ok accountId))
    (decodedCaller : GuestObjects.readAccount initial.objects caller = .ok account)
    (unsigned : initial.signedAuthorization = none) :
    let guestHost := LinkedLedger.contractFrameHost controller.interfaceVersion.protocol controller.core ctx nested
    let step := VM.step controller.core guestHost limits
    ∃ start,
      (∀ fuel, VM.runExportOnInstance controller.core inst guestHost initial "repay"
          (args caller wire repayments) fuel limits =
        let (result, updated) := VM.run controller.core guestHost limits fuel start
        (result, updated.host)) ∧
      match SourceAccountAuth.authorize initial.auth account .current with
      | .ok auth =>
        ∃ final, VM.Advances step start final ∧ final.host = {initial with auth} ∧
          final.frame.code = [.call 227] ∧ final.frame.stack = [] ∧ final.frame.locals = #[.i64 caller] ∧
          final.callers.head?.bind (fun repay => repay.locals[8]?) = some (.i64 accountId)
      | .error error =>
        ∃ count final, VM.Terminates step start count (.error (GuestAuth.authTrap error)) final ∧
          final.host = initial := by
  let guestHost := LinkedLedger.contractFrameHost controller.interfaceVersion.protocol controller.core ctx nested
  let step := VM.step controller.core guestHost limits
  have inlineShape : inlineChecked controller.core = true :=
    (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp objectShape).1).1
  have decoded := loaded_controller_repay_decodes_account controller entryChecked inlineShape objectShape
    ctx nested limits inst initial top caller wire repayments accountId memory stackTop callerTag room visible
    bounds decodedId
  obtain ⟨body, rest, _, _, markerBytes, fromExport, _, _, _, advances, _⟩ :=
    loaded_controller_repay_checks_batch controller guestHost limits inst initial top caller wire repayments
      accountId memory decoded noWrap bounds
  let start := entryState inst initial (locals caller wire repayments) body
  let base := top - 304
  let live := (decoderCaller caller wire repayments base rest).locals.setIfInBounds 8 (.i64 accountId)
  let atAuth := entryState {scratch inst base with memory := some {memory with bytes := markerBytes}}
    initial live (.call 226 :: rest) [entryLabel] [.i64 caller]
  have arrived : VM.Advances step start atAuth := advances batchTag
  have authorization := linkedCallerAuthorization controller.core controller.interfaceVersion.protocol ctx
    nested limits atAuth caller account rest authChecked rfl rfl decodedCaller unsigned (by omega)
  refine ⟨start, fromExport, ?_⟩
  have originalAuth : atAuth.host.auth = initial.auth := rfl
  simp only [originalAuth] at authorization
  cases decision : SourceAccountAuth.authorize initial.auth account .current with
  | error error =>
    rw [decision] at authorization
    obtain ⟨count, stopped⟩ := arrived.thenTerminates authorization
    exact ⟨count, _, stopped, rfl⟩
  | ok auth =>
    rw [decision] at authorization
    let final := callerAuthFrame {atAuth with «host» := {atAuth.host with auth}} caller rest [.call 227]
    have accountAt : live[8]? = some (.i64 accountId) := by
      apply Array.getElem?_setIfInBounds_self_of_lt
      simp [decoderCaller, locals, args]
    have preserved : final.callers.head?.bind (fun repay => repay.locals[8]?) = some (.i64 accountId) := by
      simpa only [final, callerAuthFrame, atAuth, entryState, List.head?_cons, Option.bind_some] using accountAt
    exact ⟨final, arrived.trans authorization, rfl, rfl, rfl, rfl, preserved⟩

end LendingRepay.ControllerEntry

#audit_soroban_theorem LendingRepay.ControllerEntry.loaded_controller_repay_enters_decoder
#audit_soroban_theorem LendingRepay.ControllerEntry.loaded_controller_repay_decodes_account
#audit_soroban_theorem LendingRepay.ControllerEntry.loaded_controller_repay_checks_batch
#audit_soroban_theorem LendingRepay.ControllerEntry.loaded_controller_repay_authorizes_caller
