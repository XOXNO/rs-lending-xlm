import AccountIdDecoder
import SorobanLean.ProofAudit

namespace LendingVerification.LiquidationEntry

open SorobanLean.Wasm
open LendingVerification.AccountIdDecoder
open LendingSupply.ReceiptSubtraction
  (checksPrefix checked_has_prefix frame step_load_i32 step_load_i64 step_store_i64
    load_matches_store load_of_equal_bytes)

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

def modeDecoderIndex : Nat := 319
private def modeDecoderType : FuncType := ⟨#[.i32, .i32], none⟩
private def modeDecoderLocals : Array (Nat × ValType) := #[(1, .i32), (2, .i64)]

private def accountFlagLoad : Instr := .memory (.load .i64 8 false 3 688)
private def accountIdLoad : Instr := .memory (.load .i64 8 false 3 696)
private def markerStore : Instr := .memory (.store .i32 4 2 688)
private def markerLoad : Instr := .memory (.load .i32 4 false 2 688)

private def accountResult : List Instr :=
  [.localGet 4, accountFlagLoad, .const (.i64 1), .numeric (.rel .i64 .eq), .brIf 0,
    .localGet 4, accountIdLoad, .localSet 24]

private def paymentsGuard : List Instr :=
  [.localGet 2, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 75),
    .numeric (.rel .i64 .ne), .brIf 0]

private def modeOperands : List Instr :=
  [.localGet 5, .localGet 4, .const (.i32 8), .numeric (.bin .i32 .add)]

private def toModeDecoder : List Instr :=
  accountResult ++ [.localGet 4, .const (.i32 4), markerStore, .localGet 4, markerLoad, .drop] ++
    paymentsGuard ++ modeOperands ++ [.call modeDecoderIndex]

private def modeResult : List Instr :=
  [.localGet 4, accountFlagLoad, .localTee 28, .const (.i64 2), .numeric (.rel .i64 .eq),
    .brIf 0, .localGet 4, accountIdLoad, .localSet 15]

/-- The continuation inside each of the export's five nested blocks. -/
structure EntryContinuations where
  afterModeResult : List Instr
  afterInner : List Instr
  afterFourth : List Instr
  afterThird : List Instr
  afterSecond : List Instr
  afterOuter : List Instr

def EntryContinuations.afterModeDecoder (code : EntryContinuations) : List Instr :=
  modeResult ++ code.afterModeResult

private def EntryContinuations.afterDecoder (code : EntryContinuations) : List Instr :=
  toModeDecoder ++ code.afterModeDecoder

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
    checksPrefix (callerGuard ++ decoderOperands ++ toModeDecoder ++ modeResult) body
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
    obtain ⟨afterModeResult, guardShape⟩ := checked_has_prefix checked
    refine ⟨⟨afterModeResult, afterInner, afterFourth, afterThird, afterSecond, afterOuter⟩, ?_⟩
    rw [guardShape]
    simp only [blocks, EntryContinuations.afterDecoder, EntryContinuations.afterModeDecoder,
      List.append_assoc]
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

/-- Check that the call following account decoding enters the defined SeizeMode helper. -/
def controllerModeDecoderChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ modeDecoderIndex ∧
      (VM.functionType wasm modeDecoderIndex).toOption = some modeDecoderType) &&
    (functionAt wasm modeDecoderIndex).any (fun fn => fn.locals == modeDecoderLocals)

private theorem checked_mode_decoder {wasm : Module} (checked : controllerModeDecoderChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ modeDecoderIndex ∧
      VM.functionType wasm modeDecoderIndex = .ok modeDecoderType ∧
      functionAt wasm modeDecoderIndex = some fn ∧ fn.locals = modeDecoderLocals := by
  obtain ⟨abi, locals⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true abi
  cases found : functionAt wasm modeDecoderIndex with
  | none => simp [found] at locals
  | some fn =>
    exact ⟨fn, defined, checked_type typed, rfl, by
      simpa only [found, Option.any_some, beq_iff_eq] using locals⟩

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

private def resultFrame (inst : VM.Instance) (initial : σ) (args : Arguments) (scratch : BitVec 32)
    (code : EntryContinuations) (memory : MemoryState) : VM.State σ :=
  { frame := decoderCaller args scratch code
    callers := [{result := some .i64}]
    inst := {allocate inst scratch with memory := some memory}
    «host» := initial }

private def inputPointer (scratch : BitVec 32) : BitVec 32 := scratch + 8
private def resultPointer (scratch : BitVec 32) : BitVec 32 := scratch + 688

private theorem offset_matches (pointer : BitVec 32) (delta offset : Nat)
    (fits : pointer.toNat + delta + offset < 2^32) :
    Memory.effectiveAddress (pointer + BitVec.ofNat 32 delta) (BitVec.ofNat 32 offset) =
      Memory.effectiveAddress pointer (BitVec.ofNat 32 (delta + offset)) := by
  have deltaFits : delta < 2^32 := by omega
  have offsetFits : offset < 2^32 := by omega
  have sumFits : delta + offset < 2^32 := by omega
  unfold Memory.effectiveAddress
  simp only [BitVec.toNat_add, BitVec.toNat_ofNat, Nat.mod_eq_of_lt deltaFits,
    Nat.mod_eq_of_lt offsetFits, Nat.mod_eq_of_lt sumFits]
  rw [Nat.mod_eq_of_lt (by omega : pointer.toNat + delta < 2^32)]
  omega

private theorem load64_alias (bytes : Memory.LinearMemory) (left base right offset : BitVec 32)
    (same : Memory.effectiveAddress left base = Memory.effectiveAddress right offset) :
    Memory.loadU 64 8 bytes left base = Memory.loadU 64 8 bytes right offset := by
  simp only [Memory.loadU, Memory.load, same]

private theorem store_in_bounds {bytes written : Memory.LinearMemory} {ptr offset : BitVec 32}
    {width count : Nat} {word : BitVec width}
    (stored : Memory.store bytes ptr offset count word = .ok written) :
    Memory.effectiveAddress ptr offset + count ≤ bytes.size := by
  by_cases fit : Memory.effectiveAddress ptr offset + count ≤ bytes.size
  · exact fit
  · have trap := (Memory.store_trap_iff bytes ptr offset count word).mpr (Nat.lt_of_not_ge fit)
    rw [trap] at stored
    contradiction

private theorem account_result_loads (bytes flagBytes valueBytes : Memory.LinearMemory)
    (scratch : BitVec 32) (account : BitVec 64)
    (fits : scratch.toNat + 704 < 2^32)
    (flagged : Memory.store bytes (resultPointer scratch) 0 8 (0#64) = .ok flagBytes)
    (saved : Memory.store flagBytes (resultPointer scratch) 8 8 account = .ok valueBytes) :
    Memory.loadU 64 8 valueBytes scratch 688 = .ok 0 ∧
    Memory.loadU 64 8 valueBytes scratch 696 = .ok account := by
  have outputRange : (resultPointer scratch).toNat + 16 ≤ bytes.size := by
    have highStored := store_in_bounds saved
    have sameSize := (Memory.store_spec flagged).1
    change (resultPointer scratch).toNat + 8 + 8 ≤ flagBytes.size at highStored
    omega
  have accountLow : (BitVec.append account (0#64)).extractLsb' 0 64 = (0#64) :=
    BitVec.extractLsb'_append_eq_right
  have accountHigh : (BitVec.append account (0#64)).extractLsb' 64 64 = account :=
    BitVec.extractLsb'_append_eq_left
  have loads := LendingSupply.ReceiptSubtraction.reads_written_receipt bytes flagBytes valueBytes
    (resultPointer scratch) (BitVec.append account (0#64)) outputRange
    (by simpa only [accountLow] using flagged) (by simpa only [accountHigh] using saved)
  rw [accountLow, accountHigh] at loads
  have flagAddress : Memory.effectiveAddress (resultPointer scratch) 0 =
      Memory.effectiveAddress scratch 688 := offset_matches scratch 688 0 (by omega)
  have valueAddress : Memory.effectiveAddress (resultPointer scratch) 8 =
      Memory.effectiveAddress scratch 696 := offset_matches scratch 688 8 (by omega)
  exact ⟨(load64_alias valueBytes _ _ _ _ flagAddress).symm.trans loads.1,
    (load64_alias valueBytes _ _ _ _ valueAddress).symm.trans loads.2⟩

private theorem stable_mode_word {width bytesWritten : Nat}
    (before after : Memory.LinearMemory) (readPointer readOffset writePointer writeOffset : BitVec 32)
    (value : BitVec width)
    (stored : Memory.store before writePointer writeOffset bytesWritten value = .ok after)
    (fits : Memory.effectiveAddress readPointer readOffset + 8 ≤ before.size)
    (separate : Memory.effectiveAddress readPointer readOffset + 8 ≤
      Memory.effectiveAddress writePointer writeOffset) :
    Memory.loadU 64 8 after readPointer readOffset = Memory.loadU 64 8 before readPointer readOffset := by
  obtain ⟨sameSize, _, untouched⟩ := Memory.store_spec stored
  apply load_of_equal_bytes before after readPointer readOffset fits (by rwa [sameSize])
  intro index within
  exact untouched _ (.inl (by omega))

private theorem store_marker (bytes : Memory.LinearMemory) (scratch : BitVec 32)
    (fits : Memory.effectiveAddress scratch 688 + 4 ≤ bytes.size) :
    ∃ marked, Memory.store bytes scratch 688 4 (4#32) = .ok marked ∧
      Memory.loadU 32 4 marked scratch 688 = .ok 4 := by
  let marked := Memory.writeBytes bytes (Memory.effectiveAddress scratch 688) (Memory.disassembleLE 4 4)
  have wrote : Memory.store bytes scratch 688 4 (4#32) = .ok marked := by
    simp only [Memory.store, fits, ↓reduceIte, marked]
    rfl
  refine ⟨marked, wrote, ?_⟩
  have loaded := Memory.store_load_roundtrip bytes scratch 688 4 (4#32)
  rw [wrote, ite_eq_left fits] at loaded
  change (Memory.load marked scratch (688#32) 4).map BitVec.toNat = .ok 4 at loaded
  cases read : Memory.load marked scratch (688#32) 4 with
  | error trap =>
    rw [read] at loaded
    contradiction
  | ok value =>
    rw [read] at loaded
    have exactWord : value = 4 := BitVec.eq_of_toNat_eq (Except.ok.inj loaded)
    subst value
    change (Memory.load marked scratch (688#32) 4).map (BitVec.setWidth 32) = _
    rw [read]
    rfl

private theorem marker_store_step
    (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (memory : MemoryState) (scratch : BitVec 32) (marked : Memory.LinearMemory) (rest : List Instr)
    (visible : state.inst.memory = some memory)
    (wrote : Memory.store memory.bytes scratch 688 4 (4#32) = .ok marked) :
    VM.step wasm callback limits
      {state with frame := {state.frame with
        code := markerStore :: rest
        stack := [.i32 4, .i32 scratch]}} =
      .next {state with
        inst := {state.inst with memory := some {memory with bytes := marked}}
        frame := {state.frame with code := rest, stack := []}} := by
  let operation := MemoryOp.store .i32 4 2 688
  have evaluated : Operands.evalMemory operation state.inst.memory
      [.i32 4, .i32 scratch] = .ok (some {memory with bytes := marked}, []) := by
    rw [visible]
    change (do
      let bytes ← (Memory.store memory.bytes scratch 688 4 (4#32)).mapError Trap.memory
      pure (some {memory with bytes}, [])) = _
    rw [wrote]
    rfl
  let before := {state with frame := {state.frame with
    code := .memory operation :: rest
    stack := [.i32 4, .i32 scratch]}}
  let executed : Except Trap (VM.Step σ) := do
    let (out, stack) ← Operands.evalMemory operation state.inst.memory [.i32 4, .i32 scratch]
    return .next {state with
      inst := {state.inst with memory := out}
      frame := {state.frame with code := rest, stack}}
  change (match executed with
    | .error err => VM.Step.done (.error err) before
    | .ok out => out) = _
  unfold executed
  rw [evaluated]
  rfl

private def modeCaller (args : Arguments) (scratch : BitVec 32) (code : EntryContinuations)
    (account : BitVec 64) : VM.Frame :=
  let caller := decoderCaller args scratch code
  {caller with
    locals := caller.locals.setIfInBounds 24 (.i64 account)
    code := code.afterModeDecoder}

/-- The real helper frame reached by f397 after forwarding the mode word pointer. -/
def modeDecoderState (inst : VM.Instance) (initial : σ) (args : Arguments) (scratch : BitVec 32)
    (code : EntryContinuations) (body : List Instr) (memory : MemoryState) (account : BitVec 64) :
    VM.State σ :=
  { frame := {
      result := none
      locals := #[.i32 (resultPointer scratch), .i32 (inputPointer scratch), .i32 0] ++ Array.replicate 2 (.i64 0)
      code := body}
    callers := [modeCaller args scratch code account, {result := some .i64}]
    inst := {allocate inst scratch with memory := some memory}
    «host» := initial }

set_option maxHeartbeats 1200000 in
private theorem account_to_mode_steps
    (wasm : Module) (callback : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (scratch : BitVec 32) (code : EntryContinuations)
    (memory : MemoryState) (marked : Memory.LinearMemory) (account : BitVec 64) (decoder : Function)
    (decoderDefined : wasm.imports.size ≤ modeDecoderIndex)
    (decoderFound : functionAt wasm modeDecoderIndex = some decoder)
    (decoderTyped : VM.functionType wasm modeDecoderIndex = .ok modeDecoderType)
    (decoderLocals : decoder.locals = modeDecoderLocals)
    (localsRoom : 5 ≤ limits.locals)
    (loadedFlag : Memory.loadU 64 8 memory.bytes scratch 688 = .ok 0)
    (loadedId : Memory.loadU 64 8 memory.bytes scratch 696 = .ok account)
    (markedAt : Memory.store memory.bytes scratch 688 4 (4#32) = .ok marked)
    (readMarker : Memory.loadU 32 4 marked scratch 688 = .ok 4)
    (paymentsTag : args.payments &&& 255 = 75) :
    VM.Advances (VM.step wasm callback limits) (resultFrame inst initial args scratch code memory)
      (modeDecoderState inst initial args scratch code decoder.body {memory with bytes := marked} account) := by
  let step := VM.step wasm callback limits
  let base := resultFrame inst initial args scratch code memory
  let localsBefore := base.frame.locals
  let localsAfter := (modeCaller args scratch code account).locals
  let updated := {base with inst := {base.inst with memory := some {memory with bytes := marked}}}
  let callCode := .call modeDecoderIndex :: code.afterModeDecoder
  let startMode := modeOperands ++ callCode
  let checkPayments := paymentsGuard ++ startMode
  let afterMarker := .localGet 4 :: markerLoad :: .drop :: checkPayments
  let writeMarker := .localGet 4 :: .const (.i32 4) :: markerStore :: afterMarker
  let afterAccount := .localSet 24 :: writeMarker
  let readAccount := accountIdLoad :: afterAccount
  let afterFlag := .const (.i64 1) :: .numeric (.rel .i64 .eq) :: .brIf 0 :: .localGet 4 :: readAccount
  let readFlag := accountFlagLoad :: afterFlag
  have flag := step_load_i64 wasm callback limits (frame base localsBefore []) memory scratch 688 0 []
    afterFlag rfl loadedFlag
  have idWord := step_load_i64 wasm callback limits (frame base localsBefore []) memory scratch 696 account []
    afterAccount rfl loadedId
  have written := marker_store_step wasm callback limits (frame base localsAfter []) memory scratch marked
    afterMarker rfl markedAt
  have loaded := step_load_i32 wasm callback limits (frame updated localsAfter []) {memory with bytes := marked}
    scratch 688 4 2 4 [] (.drop :: checkPayments) (by decide) rfl readMarker
  have toMarker : VM.Advances step base (frame base localsAfter writeMarker) := by
    have body : base = frame base localsBefore (.localGet 4 :: readFlag) := by
      change resultFrame inst initial args scratch code memory = _
      rfl
    rw [body]
    exact .next rfl (.next flag (.next rfl (.next rfl (.next rfl
      (.next rfl (.next idWord (.next rfl .refl)))))))
  have toPayments : VM.Advances step (frame base localsAfter writeMarker)
      (frame updated localsAfter checkPayments) :=
    .next rfl (.next rfl (.next written (.next rfl (.next loaded (.next rfl .refl)))))
  let pending := frame updated localsAfter callCode
    [.i32 (inputPointer scratch), .i32 (resultPointer scratch)]
  have tagStep : step (frame updated localsAfter
      (.numeric (.rel .i64 .ne) :: .brIf 0 :: startMode) [.i64 75, .i64 (args.payments &&& 255)]) =
      .next (frame updated localsAfter (.brIf 0 :: startMode) [.i32 0]) := by
    rw [paymentsTag]
    rfl
  have prepare : VM.Advances step (frame updated localsAfter checkPayments) pending :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next tagStep
      (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl .refl)))))))))
  have entered : step pending =
      .next (modeDecoderState inst initial args scratch code decoder.body
        {memory with bytes := marked} account) := by
    have transition := VM.call_defined_step wasm callback limits pending code.afterModeDecoder
      modeDecoderIndex modeDecoderType decoder decoderDefined decoderFound decoderTyped
    dsimp only at transition
    rw [decoderLocals] at transition
    have enough : ¬ 5 > limits.locals := Nat.not_lt.mpr localsRoom
    simpa [step, pending, frame, base, updated, modeDecoderState, modeCaller, resultFrame,
      callCode, modeDecoderType, modeDecoderLocals, Value.type, ValType.zero, enough,
      decoderCaller, localsAfter] using transition
  exact toMarker.trans (toPayments.trans (prepare.trans (.next entered .refl)))

set_option maxHeartbeats 1000000 in
/-- Continue either successful liquidated-account decoder to the real f319
    call. The source account is in local 24, and f319 receives the same saved
    mode word at scratch+8. This theorem reaches mode decoding before any
    liquidator authorization or settlement. -/
theorem loaded_liquidation_enters_mode_decoder
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (modeChecked : controllerModeDecoderChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : σ)
    (args : Arguments) (sp : BitVec 32) (fuel : Nat) (original modeMemory : MemoryState)
    (account : BitVec 64)
    (decoded : AccountDecoded artifact callback limits inst initial args sp fuel modeMemory account)
    (range : (sp - 880).toNat + 704 < 2^32)
    (modeStored : Memory.store original.bytes (sp - 880) 8 8 args.mode = .ok modeMemory.bytes)
    (paymentsTag : args.payments &&& 255 = 75) (localsRoom : 5 ≤ limits.locals) :
    let scratch := sp - 880
    ∃ code body memory,
      (functionAt artifact.core modeDecoderIndex).map (·.body) = some body ∧
      VM.runExportOnInstance artifact.core inst callback initial "liquidate" args.words fuel limits =
        (let (result, next) := VM.run artifact.core callback limits fuel
          (entryState inst initial args code)
         (result, next.host)) ∧
      Memory.loadU 64 8 memory.bytes (inputPointer scratch) 0 = .ok args.mode ∧
      VM.Advances (VM.step artifact.core callback limits) (entryState inst initial args code)
        (modeDecoderState inst initial args scratch code body memory account) := by
  let scratch := sp - 880
  obtain ⟨code, flagBytes, valueBytes, fromExport, flagged, saved, accountTrace⟩ := decoded
  obtain ⟨decoder, defined, typed, located, localsEq⟩ := checked_mode_decoder modeChecked
  obtain ⟨flagRead, idRead⟩ := account_result_loads modeMemory.bytes flagBytes valueBytes
    scratch account range flagged saved
  have modeFits := store_in_bounds modeStored
  have savedMode := load_matches_store scratch 8 args.mode modeFits modeStored
  have modeSize := (Memory.store_spec modeStored).1
  have visibleMode : Memory.effectiveAddress scratch 8 + 8 ≤ modeMemory.bytes.size := by
    rwa [modeSize]
  have sameFlagSize := (Memory.store_spec flagged).1
  have sameValueSize := (Memory.store_spec saved).1
  have scratchRange : scratch.toNat + 704 < 2^32 := range
  have resultAddr : (resultPointer scratch).toNat = scratch.toNat + 688 := by
    unfold resultPointer
    rw [BitVec.toNat_add, Nat.mod_eq_of_lt (by change scratch.toNat + 688 < 2^32; omega)]
    rfl
  have resultFits : Memory.effectiveAddress scratch 688 + 4 ≤ valueBytes.size := by
    have fitsValue := store_in_bounds saved
    change (resultPointer scratch).toNat + 8 + 8 ≤ flagBytes.size at fitsValue
    rw [resultAddr] at fitsValue
    change scratch.toNat + 688 + 4 ≤ valueBytes.size
    omega
  obtain ⟨marked, markedAt, readMarker⟩ := store_marker valueBytes scratch resultFits
  have afterFlag := stable_mode_word modeMemory.bytes flagBytes scratch 8 (resultPointer scratch) 0
    (0#64) flagged visibleMode (by simp [Memory.effectiveAddress, resultAddr])
  have postFlagFits : Memory.effectiveAddress scratch 8 + 8 ≤ flagBytes.size := by rwa [sameFlagSize]
  have afterValue := stable_mode_word flagBytes valueBytes scratch 8 (resultPointer scratch) 8
    account saved postFlagFits (by simp [Memory.effectiveAddress, resultAddr])
  have postValueFits : Memory.effectiveAddress scratch 8 + 8 ≤ valueBytes.size := by
    rwa [sameValueSize]
  have afterMarker := stable_mode_word valueBytes marked scratch 8 scratch 688
    (4#32) markedAt postValueFits (by simp [Memory.effectiveAddress])
  have addresses : Memory.effectiveAddress (inputPointer scratch) 0 = Memory.effectiveAddress scratch 8 :=
    offset_matches scratch 8 0 (by omega)
  have preserved : Memory.loadU 64 8 marked (inputPointer scratch) 0 = .ok args.mode := by
    rw [load64_alias marked _ _ _ _ addresses, afterMarker, afterValue, afterFlag, savedMode]
  have steps := account_to_mode_steps artifact.core callback limits inst initial args scratch code
    {modeMemory with bytes := valueBytes} marked account decoder defined located typed localsEq
    localsRoom flagRead idRead markedAt readMarker paymentsTag
  exact ⟨code, decoder.body, {modeMemory with bytes := marked}, by rw [located]; rfl,
    fromExport, preserved, accountTrace.trans steps⟩

/-- The f397 frame restored when the void f319 mode decoder returns. -/
def modeReturned (inst : VM.Instance) (initial : σ) (args : Arguments) (scratch : BitVec 32)
    (code : EntryContinuations) (account : BitVec 64) : VM.State σ :=
  { frame := modeCaller args scratch code account
    callers := [{result := some .i64}]
    inst
    «host» := initial }

private def modeLocals (resumed : VM.State σ) (tag receiver : BitVec 64) : Array Value :=
  (resumed.frame.locals.setIfInBounds 28 (.i64 tag)).setIfInBounds 15 (.i64 receiver)

set_option maxHeartbeats 1000000 in
/-- On a successful f319 return, f397 keeps the mode discriminant in local 28
    and the decoded payload in local 15. Local 24 retains the liquidated
    account. The f319 symbol and payload decoding are separate obligations. -/
theorem loaded_liquidation_consumes_mode_result
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (scratch : BitVec 32) (code : EntryContinuations)
    (account tag receiver : BitVec 64) (memory : MemoryState)
    (visible : inst.memory = some memory)
    (readTag : Memory.loadU 64 8 memory.bytes scratch 688 = .ok tag)
    (validTag : tag = 0 ∨ tag = 1)
    (readReceiver : Memory.loadU 64 8 memory.bytes scratch 696 = .ok receiver) :
    let resumed := modeReturned inst initial args scratch code account
    let next := frame resumed (modeLocals resumed tag receiver) code.afterModeResult
    VM.Advances (VM.step artifact.core callback limits) resumed next ∧
      next.frame.locals[24]? = some (.i64 account) ∧
      next.frame.locals[28]? = some (.i64 tag) ∧
      next.frame.locals[15]? = some (.i64 receiver) ∧ next.host = initial := by
  intro resumed next
  let step := VM.step artifact.core callback limits
  let previous := resumed.frame.locals
  let tagged := previous.setIfInBounds 28 (.i64 tag)
  let setReceiver := .localSet 15 :: code.afterModeResult
  let loadReceiver := accountIdLoad :: setReceiver
  let afterGuard := .localGet 4 :: loadReceiver
  let checkTag := .const (.i64 2) :: .numeric (.rel .i64 .eq) :: .brIf 0 :: afterGuard
  let afterTag := .localTee 28 :: checkTag
  let readFirst := accountFlagLoad :: afterTag
  have start : resumed = frame resumed previous (.localGet 4 :: readFirst) := rfl
  have readsTag := step_load_i64 artifact.core callback limits (frame resumed previous [])
    memory scratch 688 tag [] afterTag visible readTag
  have readsReceiver := step_load_i64 artifact.core callback limits (frame resumed tagged [])
    memory scratch 696 receiver [] setReceiver visible readReceiver
  have equalTest : Integer.evalRel .eq tag 2 = 0 := by
    rcases validTag with rfl | rfl <;> rfl
  have condition : step (frame resumed tagged (.numeric (.rel .i64 .eq) :: .brIf 0 :: afterGuard)
      [.i64 2, .i64 tag]) = .next (frame resumed tagged (.brIf 0 :: afterGuard) [.i32 0]) := by
    rw [← equalTest]
    rfl
  have trace : VM.Advances step (frame resumed previous (.localGet 4 :: readFirst)) next :=
    .next rfl (.next readsTag (.next rfl (.next rfl (.next condition
      (.next rfl (.next rfl (.next readsReceiver (.next rfl .refl))))))))
  exact ⟨start.symm ▸ trace, rfl, rfl, rfl, rfl⟩

private def modePreparation : List Instr :=
  [.localGet 0, .call 18, .drop, .call 227, .localGet 4, .const (.i32 16),
    .numeric (.bin .i32 .add), .localGet 24, .call 156, .localGet 4, .const (.i32 48),
    .numeric (.bin .i32 .add), .localTee 5, .call 141, .localGet 2, .call 81]

def modeCondition : List Instr := [.localGet 28, .const (.i64 1), .numeric (.rel .i64 .eq)]

private def transferContinuation : List Instr :=
  [.localGet 4, .const (.i32 (-1)), .memory (.store .i32 4 2 236)]

private def existingCredit : List Instr :=
  [.localGet 4, .const (.i32 688), .numeric (.bin .i32 .add), .localGet 24, .localGet 4,
    .memory (.load .i32 4 false 2 40), .localGet 15, .call 269]

private def creditCodeChecked : List Instr → Bool
  | .localGet 15 :: .numeric (.eqz .i64) :: .ite none _ [] :: existing =>
    checksPrefix existingCredit existing
  | _ => false

def modeRoutingCode (wasm : Module) : Option (List Instr) := do
  let entry ← functionAt wasm exportIndex
  let .block none (.block none (.block none (.block none (.block none inside :: _) :: _) :: _) :: _) :: _ :=
    entry.body.drop setup.length | none
  let beforePreparation := callerGuard ++ decoderOperands ++ toModeDecoder ++ modeResult
  let preparation := inside.drop beforePreparation.length
  if checksPrefix modePreparation preparation then
    let .block none body :: _ := preparation.drop modePreparation.length | none
    some body
  else none

private def checkedRoute : List Instr → Bool
  | .localGet 28 :: .const (.i64 one) :: .numeric (.rel .i64 .eq) :: .ite none credit [] :: rest =>
    one == 1 && creditCodeChecked credit && checksPrefix transferContinuation rest
  | _ => false

/-- Check the real route in f397 following the authorization, account, and
    context setup calls, including the f269 continuation for existing Credit. -/
def controllerModeRoutingChecked (wasm : Module) : Bool :=
  (modeRoutingCode wasm).any checkedRoute

private theorem checked_route_shape {body : List Instr} (checked : checkedRoute body = true) :
    ∃ credit rest, body = modeCondition ++ .ite none credit [] :: rest := by
  unfold checkedRoute at checked
  split at checked
  · rename_i one credit rest
    have oneEq : one = 1 := by
      have tested := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
      exact beq_iff_eq.mp tested
    subst one
    exact ⟨credit, rest, rfl⟩
  · contradiction

def creditFrame (state : VM.State σ) (credit rest : List Instr) : VM.State σ :=
  { state with frame := {state.frame with
    code := credit
    stack := []
    labels := ⟨.block, none, [], rest⟩ :: state.frame.labels} }

/-- From the checked f397 selector, discriminant 0 falls through to the
    Transfer continuation and discriminant 1 enters the Credit branch. This
    starts after the intervening authorization, account, and context setup. -/
theorem loaded_liquidation_routes_decoded_mode
    {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (checked : controllerModeRoutingChecked artifact.core = true)
    (callback : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ) (tag : BitVec 64)
    (readTag : state.frame.locals[28]? = some (.i64 tag)) :
    ∃ body credit rest,
      modeRoutingCode artifact.core = some body ∧
      body = modeCondition ++ .ite none credit [] :: rest ∧
      let start := frame state state.frame.locals body
      (tag = 0 → VM.Advances (VM.step artifact.core callback limits) start (frame state state.frame.locals rest)) ∧
      (tag = 1 → VM.Advances (VM.step artifact.core callback limits) start (creditFrame state credit rest)) := by
  cases found : modeRoutingCode artifact.core with
  | none => simp [controllerModeRoutingChecked, found] at checked
  | some body =>
    have route : checkedRoute body = true := by simpa [controllerModeRoutingChecked, found] using checked
    obtain ⟨credit, rest, shape⟩ := checked_route_shape route
    subst body
    refine ⟨_, credit, rest, rfl, rfl, ?_⟩
    dsimp only
    let remaining := .ite none credit [] :: rest
    let afterGet := .const (.i64 1) :: .numeric (.rel .i64 .eq) :: remaining
    have first : VM.step artifact.core callback limits
        (frame state state.frame.locals (modeCondition ++ remaining)) =
        .next (frame state state.frame.locals afterGet [.i64 tag]) := by
      have load := VM.local_get_step artifact.core callback limits
        (frame state state.frame.locals []) afterGet 28
      simpa only [frame, readTag, modeCondition, afterGet, List.cons_append, List.nil_append] using load
    constructor
    · intro zero
      subst tag
      have returnEmpty :
          VM.step artifact.core callback limits (creditFrame state [] rest) =
            .next (frame state state.frame.locals rest) := rfl
      exact .next first (.next rfl (.next rfl (.next rfl (.next returnEmpty .refl))))
    · intro one
      subst tag
      exact .next first (.next rfl (.next rfl (.next rfl .refl)))

end LendingVerification.LiquidationEntry

#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_enters_account_decoder
#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_decodes_inline_account
#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_decodes_object_account
#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_enters_mode_decoder
#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_consumes_mode_result
#audit_soroban_theorem LendingVerification.LiquidationEntry.loaded_liquidation_routes_decoded_mode

/-- Check the matching release Wasm against the instruction and import predicates. -/
def LendingVerification.LiquidationEntry.checkControllerFile (path : System.FilePath) : IO Unit := do
  let bytes ← IO.FS.readBinFile path
  let .ok artifact := SorobanLean.Wasm.Contract.load bytes 28
    | throw (IO.userError "Controller Wasm failed to load")
  unless controllerLiquidationEntryChecked artifact.core &&
      controllerModeDecoderChecked artifact.core &&
      controllerModeRoutingChecked artifact.core &&
      LendingVerification.AccountIdDecoder.objectChecked artifact.core do
    throw (IO.userError "Controller liquidation entry or account decoder differs from the checked release")
  IO.println "Controller liquidation entry, account decoder, SeizeMode call, result, and selector match."

def main (args : List String) : IO UInt32 := do
  let [path] := args | throw (IO.userError "expected the Controller Wasm file")
  LendingVerification.LiquidationEntry.checkControllerFile path
  return 0
