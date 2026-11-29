import AccountIdDecoder
import SorobanLean.ProofAudit

namespace LendingVerification.LiquidationEntry

open SorobanLean.Wasm
open LendingVerification.AccountIdDecoder
open LendingSupply.ReceiptSubtraction (checksPrefix checked_has_prefix step_store_i64)

private def exportIndex : Nat := 397
private def entryType : FuncType := ⟨#[.i64, .i64, .i64, .i64], some .i64⟩
private def decoderType : FuncType := ⟨#[.i32, .i64], none⟩

private def liquidationExport (wasm : Module) : Option Export :=
  wasm.exports.find? (fun item => item.name = "liquidate" && item.kind = .func)

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  wasm.functions[index - wasm.imports.size]?

private def modeStore : Instr := .memory (.store .i64 8 3 8)

private def setup : List Instr :=
  [.globalGet 0, .const (.i32 880), .numeric (.bin .i32 .sub), .localTee 4, .globalSet 0,
    .localGet 4, .localGet 3, modeStore]

private def callerGuard : List Instr :=
  [.localGet 0, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 77),
    .numeric (.rel .i64 .ne), .brIf 0]

private def decoderOperands : List Instr :=
  [.localGet 4, .const (.i32 688), .numeric (.bin .i32 .add), .localTee 5,
    .localGet 1, .call accountDecoderIndex]

/-- The continuation inside each of the export's five nested blocks. -/
structure EntryContinuations where
  afterDecoder : List Instr
  afterInner : List Instr
  afterFourth : List Instr
  afterThird : List Instr
  afterSecond : List Instr
  afterOuter : List Instr

private def blocks (code : EntryContinuations) : List Instr :=
  .block none
    (.block none
      (.block none
        (.block none
          (.block none (callerGuard ++ decoderOperands ++ code.afterDecoder) :: code.afterInner) ::
          code.afterFourth) :: code.afterThird) :: code.afterSecond) :: code.afterOuter

private def entryBody (code : EntryContinuations) : List Instr := setup ++ blocks code

private def guardedBodyChecked : List Instr → Bool
  | .block none (.block none (.block none (.block none (.block none body :: _) :: _) :: _) :: _) :: _ =>
    checksPrefix (callerGuard ++ decoderOperands) body
  | _ => false

private def bodyChecked (code : List Instr) : Bool :=
  checksPrefix setup (code.take setup.length) && guardedBodyChecked (code.drop setup.length)

private def entryLocals : Array (Nat × ValType) := #[(8, .i32), (22, .i64)]
private def decoderLocals : Array (Nat × ValType) := #[(1, .i32), (1, .i64)]

/-- Check the release export, scratch setup, caller-tag guard and decoder ABI. -/
def controllerLiquidationEntryChecked (wasm : Module) : Bool :=
  decide ((liquidationExport wasm).map (·.index) = some exportIndex ∧
    wasm.imports.size ≤ accountDecoderIndex ∧ wasm.imports.size ≤ exportIndex ∧
    (VM.functionType wasm exportIndex).toOption = some entryType ∧
    (VM.functionType wasm accountDecoderIndex).toOption = some decoderType) &&
  (wasm.globals[0]?).any (fun g => g.mutable && g.init.type == .i32) &&
  (functionAt wasm exportIndex).any (fun fn => fn.locals == entryLocals && bodyChecked fn.body) &&
  (functionAt wasm accountDecoderIndex).any (fun fn => fn.locals == decoderLocals)

private theorem checked_blocks {body : List Instr} (checked : guardedBodyChecked body = true) :
    ∃ code, body = blocks code := by
  unfold guardedBodyChecked at checked
  split at checked
  next guard afterInner afterFourth afterThird afterSecond afterOuter =>
    obtain ⟨afterDecoder, guardShape⟩ := checked_has_prefix checked
    refine ⟨⟨afterDecoder, afterInner, afterFourth, afterThird, afterSecond, afterOuter⟩, ?_⟩
    rw [guardShape]
    rfl
  next => contradiction

private theorem checked_body {body : List Instr} (checked : bodyChecked body = true) :
    ∃ code, body = entryBody code := by
  obtain ⟨prelude, nested⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨extra, taken⟩ := checked_has_prefix prelude
  have len := congrArg List.length taken
  rw [List.length_take, List.length_append] at len
  have emptyExtra := List.length_eq_zero_iff.mp (by omega : extra.length = 0)
  obtain ⟨code, dropped⟩ := checked_blocks nested
  refine ⟨code, ?_⟩
  have joined := List.take_append_drop setup.length body
  rw [taken, emptyExtra, List.append_nil, dropped] at joined
  exact joined.symm

private theorem checked_type {wasm : Module} {index : Nat} {signature : FuncType}
    (checked : (VM.functionType wasm index).toOption = some signature) :
    VM.functionType wasm index = .ok signature := by
  cases found : VM.functionType wasm index <;> simp_all [Except.toOption]

private structure EntryShape (wasm : Module) (entry : Export)
    (fn decoder : Function) (spGlobal : Global) (code : EntryContinuations) : Prop where
  located : liquidationExport wasm = some entry
  entryDefined : wasm.imports.size ≤ entry.index
  entryTyped : VM.functionType wasm entry.index = .ok entryType
  entryFound : functionAt wasm entry.index = some fn
  locals : fn.locals = entryLocals
  body : fn.body = entryBody code
  stackGlobal : wasm.globals[0]? = some spGlobal
  stackMutable : spGlobal.mutable = true
  stackI32 : spGlobal.init.type = .i32
  decoderDefined : wasm.imports.size ≤ accountDecoderIndex
  decoderFound : functionAt wasm accountDecoderIndex = some decoder
  decoderTyped : VM.functionType wasm accountDecoderIndex = .ok decoderType
  decoderLocalShape : decoder.locals = decoderLocals

private theorem checked_entry {wasm : Module} (checked : controllerLiquidationEntryChecked wasm = true) :
    ∃ entry fn decoder spGlobal code, EntryShape wasm entry fn decoder spGlobal code := by
  unfold controllerLiquidationEntryChecked at checked
  obtain ⟨⟨⟨abi, stackCheck⟩, functionCheck⟩, decoderCheck⟩ := by
    simpa only [Bool.and_eq_true] using checked
  obtain ⟨index, decoderDefined, entryDefined, entryTyped, decoderTyped⟩ := of_decide_eq_true abi
  cases located : liquidationExport wasm with
  | none => simp [located] at index
  | some entry =>
    have index : entry.index = exportIndex := by simpa [located] using index
    cases entryFound : functionAt wasm exportIndex with
    | none => simp [entryFound] at functionCheck
    | some fn =>
      cases decoderFound : functionAt wasm accountDecoderIndex with
      | none => simp [decoderFound] at decoderCheck
      | some decoder =>
        cases stackFound : wasm.globals[0]? with
        | none => simp [stackFound] at stackCheck
        | some spGlobal =>
          have decoderLocalShape : decoder.locals = decoderLocals := by
            simpa [decoderFound] using decoderCheck
          obtain ⟨stackMutable, stackI32⟩ : spGlobal.mutable = true ∧ spGlobal.init.type = .i32 := by
            simpa [stackFound, Bool.and_eq_true] using stackCheck
          obtain ⟨locals, body⟩ : fn.locals = entryLocals ∧ bodyChecked fn.body = true := by
            simpa [entryFound, Bool.and_eq_true] using functionCheck
          obtain ⟨code, exactBody⟩ := checked_body body
          exact ⟨entry, fn, decoder, spGlobal, code, located, index.symm ▸ entryDefined,
            index.symm ▸ checked_type entryTyped, index.symm ▸ entryFound, locals, exactBody,
            stackFound, stackMutable, stackI32, decoderDefined, decoderFound,
            checked_type decoderTyped, decoderLocalShape⟩

/-- The four wire values supplied to the public `liquidate` export. -/
structure Arguments where
  liquidator : BitVec 64
  account : BitVec 64
  payments : BitVec 64
  mode : BitVec 64

def Arguments.words (args : Arguments) : Array Value :=
  #[.i64 args.liquidator, .i64 args.account, .i64 args.payments, .i64 args.mode]

private def locals (args : Arguments) (scratch output : BitVec 32) : Array Value :=
  #[.i64 args.liquidator, .i64 args.account, .i64 args.payments, .i64 args.mode,
    .i32 scratch, .i32 output, .i32 0, .i32 0, .i32 0, .i32 0, .i32 0, .i32 0,
    .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0,
    .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0,
    .i64 0, .i64 0]

private def active (inst : VM.Instance) (initial : σ) (args : Arguments) (scratch output : BitVec 32)
    (code : List Instr) (stack : List Value := []) (labels : List VM.Label := []) : VM.State σ :=
  { frame := { result := some .i64, locals := locals args scratch output, code, stack, labels }
    callers := [{ result := some .i64 }]
    inst
    «host» := initial }

/-- The Wasm frame constructed by the VM for the public export. -/
def entryState (inst : VM.Instance) (initial : σ) (args : Arguments)
    (code : EntryContinuations) : VM.State σ :=
  active inst initial args 0 0 (entryBody code)

private def allocate (inst : VM.Instance) (scratch : BitVec 32) : VM.Instance :=
  { inst with globals := inst.globals.setIfInBounds 0 (.i32 scratch) }

private def labels (code : EntryContinuations) : List VM.Label :=
  [⟨.block, none, [], code.afterInner⟩, ⟨.block, none, [], code.afterFourth⟩,
   ⟨.block, none, [], code.afterThird⟩, ⟨.block, none, [], code.afterSecond⟩,
   ⟨.block, none, [], code.afterOuter⟩]

private def decoderCaller (args : Arguments) (scratch : BitVec 32) (code : EntryContinuations) :
    VM.Frame :=
  { result := some .i64, locals := locals args scratch (scratch + 688),
    code := code.afterDecoder, labels := labels code }

/-- The original entry frame waits for the shared account decoder to return. -/
def decoderState (inst : VM.Instance) (initial : σ) (args : Arguments) (sp : BitVec 32)
    (code : EntryContinuations) (decoderBody : List Instr) (modeMemory : MemoryState) : VM.State σ :=
  let scratch := sp - 880
  { frame := { result := none, locals := #[.i32 (scratch + 688), .i64 args.account, .i32 0, .i64 0],
               code := decoderBody }
    callers := [decoderCaller args scratch code, { result := some .i64 }]
    inst := { allocate inst scratch with memory := some modeMemory }
    «host» := initial }

private theorem run_export_root
    (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (fuel : Nat) (localsRoom : 34 ≤ limits.locals)
    (abi : EntryShape wasm entry fn decoder spGlobal code) :
    VM.runExportOnInstance wasm inst callback initial "liquidate" args.words fuel limits =
      (let (result, updated) := VM.run wasm callback limits fuel (entryState inst initial args code)
       (result, updated.host)) := by
  have capacity : fn.locals.foldl (fun n (count, _) => n + count) args.words.size ≤ limits.locals := by
    rw [abi.locals]
    exact localsRoom
  have argsTyped : args.words.map Value.type = entryType.params := by
    simp [Arguments.words, entryType, Value.type]
  have run := VM.runExportOnInstance_defined wasm callback initial "liquidate" args.words fuel limits
    entry entryType fn inst abi.located abi.entryTyped argsTyped abi.entryDefined abi.entryFound capacity
  dsimp only at run
  rw [abi.locals, abi.body] at run
  have initialized :
      entryLocals.foldl (fun acc (count, kind) => acc ++ Array.replicate count kind.zero) args.words =
        locals args 0 0 := by
    rw [← Array.foldl_toList]
    change [(8, ValType.i32), (22, ValType.i64)].foldl
      (fun acc (count, kind) => acc ++ Array.replicate count kind.zero) args.words = _
    simp only [List.foldl_cons, List.foldl_nil, ValType.zero]
    have zeros :
        Array.replicate 8 (Value.i32 0) ++ Array.replicate 22 (Value.i64 0) = #[
          .i32 0, .i32 0, .i32 0, .i32 0, .i32 0, .i32 0, .i32 0, .i32 0,
          .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0,
          .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0, .i64 0,
          .i64 0, .i64 0] := by decide
    rw [Array.append_assoc, zeros]
    apply Array.toList_inj.mp
    rw [Array.toList_append]
    rfl
  rw [initialized] at run
  exact run

set_option maxHeartbeats 1000000 in
/-- Entry f397 saves the unmodified mode word and reaches f249 with the
    original account word and scratch+688. The conditional only checks the
    liquidator's address tag. No authorization or mode interpretation occurs. -/
theorem loaded_liquidation_enters_account_decoder {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerLiquidationEntryChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (fuel : Nat) (memory : MemoryState)
    (stackValue : inst.globals[0]? = some (.i32 sp)) (localsRoom : 34 ≤ limits.locals)
    (callerTagged : args.liquidator &&& 255 = 77) (visible : inst.memory = some memory)
    (modeBytes : Memory.LinearMemory)
    (modeStored : Memory.store memory.bytes (sp - 880) 8 8 args.mode = .ok modeBytes) :
    ∃ code decoderBody,
      accountDecoderBody artifact.core = some decoderBody ∧
      VM.runExportOnInstance artifact.core inst callback initial "liquidate" args.words fuel limits =
        (let (result, next) := VM.run artifact.core callback limits fuel (entryState inst initial args code)
         (result, next.host)) ∧
      VM.Advances (VM.step artifact.core callback limits) (entryState inst initial args code)
        (decoderState inst initial args sp code decoderBody {memory with bytes := modeBytes}) := by
  obtain ⟨entry, fn, decoder, spGlobal, code, abi⟩ := checked_entry entryChecked
  have decoderBodyFound : accountDecoderBody artifact.core = some decoder.body := by
    have located := abi.decoderFound
    unfold functionAt at located
    simp [accountDecoderBody, abi.decoderDefined, located]
  refine ⟨code, decoder.body, decoderBodyFound, run_export_root _ _ _ _ _ _ fuel localsRoom abi, ?_⟩
  let step := VM.step artifact.core callback limits
  let scratch := sp - 880
  let output := scratch + 688
  let allocated := allocate inst scratch
  let afterMode := { allocated with memory := some {memory with bytes := modeBytes} }
  let storeCode := [.localGet 4, .localGet 3, modeStore] ++ blocks code
  let writeSP := .globalSet 0 :: storeCode
  let teeSP := .localTee 4 :: writeSP
  let subSP := .numeric (.bin .i32 .sub) :: teeSP
  have loadSP : step (entryState inst initial args code) =
      .next (active inst initial args 0 0 (.const (.i32 880) :: subSP) [.i32 sp]) := by
    have transition := VM.global_get_step artifact.core callback limits
      (active inst initial args 0 0 []) (.const (.i32 880) :: subSP) 0
    simpa only [step, entryState, entryBody, setup, subSP, teeSP, writeSP, storeCode,
      active, stackValue, List.cons_append, List.nil_append] using transition
  have saveSP : step (active inst initial args scratch 0 writeSP [.i32 scratch]) =
      .next (active allocated initial args scratch 0 storeCode) := by
    have typed : spGlobal.init.type = (.i32 scratch : Value).type := abi.stackI32
    simpa [step, active, allocated, allocate, writeSP, abi.stackGlobal, abi.stackMutable, typed] using
      VM.global_set_step artifact.core callback limits
        (active inst initial args scratch 0 writeSP [.i32 scratch]) storeCode 0
  have saveMode :
      step (active allocated initial args scratch 0 (modeStore :: blocks code)
        [.i64 args.mode, .i32 scratch]) =
      .next (active afterMode initial args scratch 0 (blocks code)) := by
    exact step_store_i64 artifact.core callback limits
      (active allocated initial args scratch 0 []) memory scratch 8 args.mode modeBytes
      (blocks code) visible modeStored
  let guardRest := decoderOperands ++ code.afterDecoder
  have callerCondition : Integer.evalRel .ne (args.liquidator &&& 255) 77 = 0 := by
    rw [callerTagged]
    rfl
  have evaluateCaller : step (active afterMode initial args scratch 0
      (.numeric (.rel .i64 .ne) :: .brIf 0 :: guardRest)
      [.i64 77, .i64 (args.liquidator &&& 255)] (labels code)) =
      .next (active afterMode initial args scratch 0 (.brIf 0 :: guardRest) [.i32 0] (labels code)) := by
    rw [← callerCondition]
    rfl
  have acceptsCaller : step (active afterMode initial args scratch 0
      (.brIf 0 :: guardRest) [.i32 0] (labels code)) =
      .next (active afterMode initial args scratch 0 guardRest [] (labels code)) :=
    VM.branch_if_zero artifact.core callback limits
      (active afterMode initial args scratch 0 [] [] (labels code)) 0 guardRest
  let pending := active afterMode initial args scratch output
    (.call accountDecoderIndex :: code.afterDecoder) [.i64 args.account, .i32 output] (labels code)
  have entersDecoder : step pending =
      .next (decoderState inst initial args sp code decoder.body {memory with bytes := modeBytes}) := by
    have advance := VM.call_defined_step artifact.core callback limits pending code.afterDecoder
      accountDecoderIndex decoderType decoder abi.decoderDefined abi.decoderFound abi.decoderTyped
    dsimp only at advance
    rw [abi.decoderLocalShape] at advance
    have enough : ¬ 4 > limits.locals := by omega
    simpa [step, pending, active, decoderState, decoderCaller, decoderType, decoderLocals,
      Value.type, ValType.zero, enough, scratch, output, afterMode, allocated] using advance
  have prelude : VM.Advances step (entryState inst initial args code)
      (active afterMode initial args scratch 0 (blocks code)) :=
    .next loadSP (.next rfl (.next rfl (.next rfl (.next saveSP
      (.next rfl (.next rfl (.next saveMode .refl)))))))
  have reachesGuard : VM.Advances step (active afterMode initial args scratch 0 (blocks code))
      (active afterMode initial args scratch 0
        (.numeric (.rel .i64 .ne) :: .brIf 0 :: guardRest)
        [.i64 77, .i64 (args.liquidator &&& 255)] (labels code)) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl
      (.next rfl (.next rfl (.next rfl (.next rfl .refl))))))))
  have decoderCall : VM.Advances step
      (active afterMode initial args scratch 0 guardRest [] (labels code))
      (decoderState inst initial args sp code decoder.body {memory with bytes := modeBytes}) :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next rfl (.next entersDecoder .refl)))))
  exact prelude.trans (reachesGuard.trans (.next evaluateCaller (.next acceptsCaller decoderCall)))

/-- Public liquidation has resumed with the decoder's flag and exact account
    ID in scratch. Its already-saved mode word is part of the preceding write. -/
def AccountDecoded {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : σ)
    (args : Arguments) (sp : BitVec 32) (fuel : Nat) (modeMemory : MemoryState)
    (account : BitVec 64) : Prop :=
  let scratch := sp - 880
  let output := scratch + 688
  ∃ code flagBytes valueBytes,
    VM.runExportOnInstance artifact.core inst callback initial "liquidate" args.words fuel limits =
      (let (result, next) := VM.run artifact.core callback limits fuel (entryState inst initial args code)
       (result, next.host)) ∧
    Memory.store modeMemory.bytes output 0 8 (0#64) = .ok flagBytes ∧
    Memory.store flagBytes output 8 8 account = .ok valueBytes ∧
    VM.Advances (VM.step artifact.core callback limits) (entryState inst initial args code)
      { frame := decoderCaller args scratch code
        callers := [{result := some .i64}]
        inst := { allocate inst scratch with memory := some {modeMemory with bytes := valueBytes} }
        «host» := initial }

private def nestedDecoderFrame (ptr : BitVec 32) (account : BitVec 64) (code : List Instr) : VM.Frame :=
  { result := none, locals := #[.i32 ptr, .i64 account, .i32 0, .i64 0], code }

private theorem loaded_liquidation_decodes_account
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerLiquidationEntryChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (fuel : Nat) (memory : MemoryState)
    (stackValue : inst.globals[0]? = some (.i32 sp)) (localsRoom : 34 ≤ limits.locals)
    (callerTagged : args.liquidator &&& 255 = 77) (visible : inst.memory = some memory)
    (modeBytes : Memory.LinearMemory)
    (modeStored : Memory.store memory.bytes (sp - 880) 8 8 args.mode = .ok modeBytes)
    (account : BitVec 64) (bounds : ((sp - 880) + 688 : BitVec 32).toNat + 16 ≤ modeBytes.size)
    (decode : ∀ (state : VM.State σ) (caller : VM.Frame) (outer : List VM.Frame)
      (flagBytes valueBytes : Memory.LinearMemory),
      let output := (sp - 880) + 688
      let modeMemory := {memory with bytes := modeBytes}
      state.host = initial → state.inst.memory = some modeMemory →
      Memory.store modeBytes output 0 8 (0#64) = .ok flagBytes →
      Memory.store flagBytes output 8 8 account = .ok valueBytes →
      ∃ decoderBody, accountDecoderBody artifact.core = some decoderBody ∧
        VM.Advances (VM.step artifact.core callback limits)
          {state with frame := nestedDecoderFrame output args.account decoderBody, callers := caller :: outer}
          { state with
            frame := caller
            callers := outer
            inst := {state.inst with memory := some {modeMemory with bytes := valueBytes}} }) :
    AccountDecoded artifact callback limits inst initial args sp fuel {memory with bytes := modeBytes} account := by
  obtain ⟨code, decoderBody, actualBody, fromExport, enters⟩ :=
    loaded_liquidation_enters_account_decoder artifact entryChecked callback limits inst initial args sp fuel
      memory stackValue localsRoom callerTagged visible modeBytes modeStored
  let scratch := sp - 880
  let modeMemory := {memory with bytes := modeBytes}
  let state := decoderState inst initial args sp code decoderBody modeMemory
  obtain ⟨flagBytes, valueBytes, flagged, written⟩ := store_result modeBytes (scratch + 688) account bounds
  obtain ⟨decoder, found, returns⟩ := decode state (decoderCaller args scratch code)
    [{result := some .i64}] flagBytes valueBytes rfl rfl flagged written
  have sameBody := Option.some.inj (found.symm.trans actualBody)
  subst decoder
  exact ⟨code, flagBytes, valueBytes, fromExport, flagged, written, enters.trans returns⟩

/-- The compiled public export decodes an inline U64 and resumes at its
    original continuation. The Host state has not changed. -/
theorem loaded_liquidation_decodes_inline_account
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerLiquidationEntryChecked artifact.core = true)
    (decoderChecked : inlineChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (fuel : Nat) (memory : MemoryState)
    (stackValue : inst.globals[0]? = some (.i32 sp)) (localsRoom : 34 ≤ limits.locals)
    (callerTagged : args.liquidator &&& 255 = 77) (visible : inst.memory = some memory)
    (modeBytes : Memory.LinearMemory)
    (modeStored : Memory.store memory.bytes (sp - 880) 8 8 args.mode = .ok modeBytes)
    (inlineTag : Integer.wrapI64 args.account &&& 255 = 6)
    (bounds : ((sp - 880) + 688 : BitVec 32).toNat + 16 ≤ modeBytes.size) :
    AccountDecoded artifact callback limits inst initial args sp fuel
      {memory with bytes := modeBytes} (args.account >>> 8) := by
  refine loaded_liquidation_decodes_account artifact entryChecked callback limits inst initial args sp fuel
    memory stackValue localsRoom callerTagged visible modeBytes modeStored (args.account >>> 8) bounds ?_
  intro state caller outer flagBytes valueBytes output modeMemory _ memoryAvailable flagged stored
  exact inline_account_decoder_returns artifact.core callback limits state caller outer modeMemory output
    args.account flagBytes valueBytes decoderChecked inlineTag memoryAvailable flagged stored

open SorobanLean.Host in
/-- The compiled public export decodes a linked Host U64 object and resumes
    with the exact account ID in scratch. It preserves the caller's Host state. -/
theorem loaded_liquidation_decodes_object_account
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerLiquidationEntryChecked artifact.core = true)
    (decoderChecked : objectChecked artifact.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : GuestLedger.State)
    (args : Arguments) (sp : BitVec 32) (fuel : Nat) (memory : MemoryState)
    (stackValue : inst.globals[0]? = some (.i32 sp)) (localsRoom : 34 ≤ limits.locals)
    (callerTagged : args.liquidator &&& 255 = 77) (visible : inst.memory = some memory)
    (modeBytes : Memory.LinearMemory)
    (modeStored : Memory.store memory.bytes (sp - 880) 8 8 args.mode = .ok modeBytes)
    (account : BitVec 64) (objectTag : SorobanLean.Host.Value.rawTag args.account = 64)
    (readAccount : GuestObjects.readU64 initial.objects args.account = .ok account)
    (bounds : ((sp - 880) + 688 : BitVec 32).toNat + 16 ≤ modeBytes.size) :
    let callback := LinkedLedger.contractFrameHost protocol artifact.core ctx runChild
    AccountDecoded artifact callback limits inst initial args sp fuel {memory with bytes := modeBytes} account := by
  intro callback
  refine loaded_liquidation_decodes_account artifact entryChecked callback limits inst initial args sp fuel
    memory stackValue localsRoom callerTagged visible modeBytes modeStored account bounds ?_
  intro state caller outer flagBytes valueBytes output modeMemory sameHost memoryAvailable flagged stored
  have readAt : GuestObjects.readU64 state.host.objects args.account = .ok account := by
    rw [sameHost]
    exact readAccount
  exact object_account_decoder_returns protocol artifact.core ctx runChild limits state caller outer
    modeMemory output args.account account flagBytes valueBytes decoderChecked objectTag readAt
    memoryAvailable flagged stored

end LendingVerification.LiquidationEntry

#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_enters_account_decoder
#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_decodes_inline_account
#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_decodes_object_account

/-- Check the matching release Wasm against the instruction and import predicates. -/
def LendingVerification.LiquidationEntry.checkControllerFile (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  let .ok artifact := SorobanLean.Wasm.Contract.load bytes 28
    | throw (IO.userError "Controller Wasm failed to load")
  unless controllerLiquidationEntryChecked artifact.core &&
      LendingVerification.AccountIdDecoder.objectChecked artifact.core do
    throw (IO.userError "Controller liquidation entry or account decoder differs from the checked release")
  IO.println "Controller liquidate export, argument scratch store, and shared account decoder match."

def main (args : List String) : IO UInt32 := do
  let [path] := args | throw (IO.userError "expected the Controller Wasm file")
  LendingVerification.LiquidationEntry.checkControllerFile path
  return 0
