import ReceiptSubtraction
import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit

namespace LendingSupply.SupplyExport

open SorobanLean.Wasm

private def exportIndex : Nat := 420
private def decoderIndex : Nat := 249

private def entryType : FuncType := ⟨#[.i64, .i64, .i64, .i64], some .i64⟩
private def decoderType : FuncType := ⟨#[.i32, .i64], none⟩

private def supplyExport (wasm : Module) : Option Export :=
  wasm.exports.find? (fun item => item.name = "supply" && item.kind = .func)

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  wasm.functions[index - wasm.imports.size]?

private def allocation : List Instr :=
  [.globalGet 0, .const (.i32 320), .numeric (.bin .i32 .sub), .localTee 4, .globalSet 0]

private def callerTag : List Instr :=
  [.localGet 0, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 77),
    .numeric (.rel .i64 .ne)]

private def entryBodyChecked (code : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix allocation (code.take allocation.length) &&
    match code.drop allocation.length with
    | [.block none body, .unreachable] =>
      ReceiptSubtraction.checksPrefix (callerTag ++ [.brIf 0, .localGet 4, .localGet 1,
        .call decoderIndex]) body
    | _ => false

/-- Validate the public export ABI, mutable stack pointer, caller-tag guard, and
    the argument decoder's actual call target and locals. -/
def controllerSupplyEntryChecked (wasm : Module) : Bool :=
  decide ((supplyExport wasm).map (·.index) = some exportIndex ∧ wasm.imports.size ≤ decoderIndex ∧
    wasm.imports.size ≤ exportIndex ∧
    (VM.functionType wasm exportIndex).toOption = some entryType ∧
    (VM.functionType wasm decoderIndex).toOption = some decoderType) &&
  (wasm.globals[0]?).any (fun declaration => declaration.mutable && declaration.init.type == .i32) &&
  (functionAt wasm exportIndex).any (fun fn => fn.locals == #[(2, .i32)] && entryBodyChecked fn.body) &&
  (functionAt wasm decoderIndex).any (fun fn => fn.locals == #[(1, .i32), (1, .i64)])

private theorem type_of_option {wasm : Module} {index : Nat} {type : FuncType}
    (checked : (VM.functionType wasm index).toOption = some type) :
    VM.functionType wasm index = .ok type := by
  cases found : VM.functionType wasm index <;> simp_all [Except.toOption]

private def guardedBody (rest : List Instr) : List Instr :=
  callerTag ++ [.brIf 0, .localGet 4, .localGet 1, .call decoderIndex] ++ rest

private def entryBody (rest : List Instr) : List Instr :=
  allocation ++ [.block none (guardedBody rest), .unreachable]

private theorem entry_body_shape {code : List Instr} (checked : entryBodyChecked code = true) :
    ∃ rest, code = entryBody rest := by
  obtain ⟨allocationMatches, branchMatches⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨extra, takeShape⟩ := ReceiptSubtraction.checked_has_prefix allocationMatches
  have extraEmpty : extra = [] := by
    have length := congrArg List.length takeShape
    rw [List.length_take, List.length_append] at length
    exact List.length_eq_zero_iff.mp (by omega)
  split at branchMatches
  next body dropped =>
    obtain ⟨rest, bodyShape⟩ := ReceiptSubtraction.checked_has_prefix branchMatches
    have join := List.take_append_drop allocation.length code
    rw [takeShape, extraEmpty, List.append_nil, dropped, bodyShape] at join
    exact ⟨rest, join.symm⟩
  next => contradiction

private structure EntryShape (wasm : Module) (entry : Export)
    (fn decoder : Function) (stack : Global) (rest : List Instr) : Prop where
  foundExport : supplyExport wasm = some entry
  exportAtIndex : entry.index = exportIndex
  exportedType : VM.functionType wasm entry.index = .ok entryType
  exportDefined : wasm.imports.size ≤ entry.index
  exportFunction : functionAt wasm entry.index = some fn
  exportLocals : fn.locals = #[(2, .i32)]
  body : fn.body = entryBody rest
  stackGlobal : wasm.globals[0]? = some stack
  stackMutable : stack.mutable = true
  stackI32 : stack.init.type = .i32
  decoderDefined : wasm.imports.size ≤ decoderIndex
  decoderFunction : functionAt wasm decoderIndex = some decoder
  decoderTypeMatches : VM.functionType wasm decoderIndex = .ok decoderType
  decoderLocals : decoder.locals = #[(1, .i32), (1, .i64)]

private theorem entry_shape {wasm : Module} (checked : controllerSupplyEntryChecked wasm = true) :
    ∃ entry fn decoder stack rest, EntryShape wasm entry fn decoder stack rest := by
  unfold controllerSupplyEntryChecked at checked
  simp only [Bool.and_eq_true] at checked
  obtain ⟨⟨⟨abi, stackChecked⟩, exportChecked⟩, decoderChecked⟩ := checked
  obtain ⟨atIndex, decoderDefined, exportDefined, typed, decoderTyped⟩ := of_decide_eq_true abi
  cases found : supplyExport wasm with
  | none => simp [found] at atIndex
  | some entry =>
    have indexEq : entry.index = exportIndex := by simpa [found] using atIndex
    cases fnFound : functionAt wasm exportIndex with
    | none => simp [fnFound] at exportChecked
    | some fn =>
      cases decoderFound : functionAt wasm decoderIndex with
      | none => simp [decoderFound] at decoderChecked
      | some decoder =>
        cases stackFound : wasm.globals[0]? with
        | none => simp [stackFound] at stackChecked
        | some stack =>
          obtain ⟨mutable, stackType⟩ : stack.mutable = true ∧ stack.init.type = .i32 := by
            simpa [stackFound, Bool.and_eq_true] using stackChecked
          obtain ⟨localsEq, bodyChecked⟩ : fn.locals = #[(2, .i32)] ∧ entryBodyChecked fn.body = true := by
            simpa [fnFound, Bool.and_eq_true] using exportChecked
          have decoderEq : decoder.locals = #[(1, .i32), (1, .i64)] := by
            simpa [decoderFound] using decoderChecked
          obtain ⟨rest, matched⟩ := entry_body_shape bodyChecked
          exact ⟨entry, fn, decoder, stack, rest, found, indexEq,
            indexEq.symm ▸ type_of_option typed, indexEq.symm ▸ exportDefined,
            indexEq.symm ▸ fnFound, localsEq, matched, stackFound, mutable, stackType,
            decoderDefined, decoderFound, type_of_option decoderTyped, decoderEq⟩

/-- Raw Soroban value words received by the Wasm export. -/
structure Arguments where
  caller : BitVec 64
  account : BitVec 64
  spoke : BitVec 64
  assets : BitVec 64

def Arguments.words (args : Arguments) : Array Value :=
  #[.i64 args.caller, .i64 args.account, .i64 args.spoke, .i64 args.assets]

private def locals (args : Arguments) (scratch : BitVec 32) : Array Value :=
  args.words ++ #[.i32 scratch, .i32 0]

/-- Initial frame selected by SorobanLean for the checked Supply export. -/
def entryState (inst : VM.Instance) (initial : σ) (args : Arguments)
    (rest : List Instr) : VM.State σ :=
  { frame := { result := some .i64, locals := locals args 0, code := entryBody rest }
    callers := [{ result := some .i64 }]
    inst
    «host» := initial }

private def allocate (inst : VM.Instance) (scratch : BitVec 32) : VM.Instance :=
  { inst with globals := inst.globals.setIfInBounds 0 (.i32 scratch) }

private def active (inst : VM.Instance) (initial : σ) (args : Arguments) (scratch : BitVec 32)
    (code : List Instr) (stack : List Value := []) (labels : List VM.Label := []) : VM.State σ :=
  { frame := { result := some .i64, locals := locals args scratch, code, stack, labels }
    callers := [{ result := some .i64 }]
    inst
    «host» := initial }

private def onCallerGuard (rest : List Instr) : List Instr :=
  .brIf 0 :: .localGet 4 :: .localGet 1 :: .call decoderIndex :: rest

private def entryLabels : List VM.Label :=
  [⟨.block, none, [], [.unreachable]⟩]

private def callerGuardState (inst : VM.Instance) (initial : σ) (args : Arguments)
    (rest : List Instr) (sp : BitVec 32) : VM.State σ :=
  active (allocate inst (sp - 320)) initial args (sp - 320) (onCallerGuard rest)
    [.i32 (Integer.evalRel .ne (args.caller &&& 255) 77)] entryLabels

/-- Prepend the eleven real export-entry transitions to a continuation from
    the caller guard. The count is used for terminal proofs and ignored by
    proofs that only advance to a later frame. -/
private theorem replay_to_caller_guard
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (rest : List Instr) (sp : BitVec 32) (stack : Global)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (stackGlobal : wasm.globals[0]? = some stack)
    (stackMutable : stack.mutable = true) (stackI32 : stack.init.type = .i32)
    (execution : VM.State σ → Nat → Prop) (count : Nat)
    (prepend : ∀ {before after n}, VM.step wasm guestHost limits before = .next after →
      execution after n → execution before (n + 1))
    (atGuard : execution (callerGuardState inst initial args rest sp) count) :
    execution (entryState inst initial args rest) (count + 11) := by
  let step := VM.step wasm guestHost limits
  let scratch := sp - 320
  let outer : List Instr := [.block none (guardedBody rest), .unreachable]
  let setStack := .globalSet 0 :: outer
  let save := .localTee 4 :: setStack
  let afterSub := active inst initial args 0 save [.i32 scratch]
  let afterTee := active inst initial args scratch setStack [.i32 scratch]
  let allocated := allocate inst scratch
  have readStack : step (entryState inst initial args rest) =
      .next (active inst initial args 0
        (.const (.i32 320) :: .numeric (.bin .i32 .sub) :: save) [.i32 sp]) := by
    simpa [step, entryState, entryBody, allocation, active, save, setStack, outer, stackValue] using
      VM.global_get_step wasm guestHost limits (entryState inst initial args rest)
        (.const (.i32 320) :: .numeric (.bin .i32 .sub) :: save) 0
  have subStack : step (active inst initial args 0 (.numeric (.bin .i32 .sub) :: save)
      [.i32 320, .i32 sp]) = .next afterSub := rfl
  have teeStack : step afterSub = .next afterTee := rfl
  have writeStack : step afterTee = .next (active allocated initial args scratch outer) := by
    have effect := VM.global_set_step wasm guestHost limits afterTee outer 0
    have typed : stack.init.type = (.i32 scratch : Value).type := stackI32
    simpa [step, afterTee, active, allocated, allocate, setStack, stackGlobal, stackMutable, typed]
      using effect
  exact prepend readStack (prepend rfl (prepend subStack (prepend teeStack (prepend writeStack
    (prepend rfl (prepend rfl (prepend rfl (prepend rfl (prepend rfl (prepend rfl atGuard))))))))))

private def decoderCaller (args : Arguments) (scratch : BitVec 32) (rest : List Instr) : VM.Frame :=
  { result := some .i64, locals := locals args scratch, code := rest, labels := entryLabels }

private def entered (inst : VM.Instance) (initial : σ) (args : Arguments) (scratch : BitVec 32)
    (rest decoderBody : List Instr) : VM.State σ :=
  { frame := { result := none, locals := #[.i32 scratch, .i64 args.account, .i32 0, .i64 0], code := decoderBody }
    callers := [decoderCaller args scratch rest, { result := some .i64 }]
    inst
    «host» := initial }

/-- Defined body selected by the released Supply account decoder call. -/
def accountDecoderBody (wasm : Module) : Option (List Instr) :=
  if wasm.imports.size ≤ decoderIndex then (functionAt wasm decoderIndex).map (·.body)
  else none

/-- The decoder executes as a nested Wasm frame and resumes the original
    Supply export on return. -/
def accountDecoderState (inst : VM.Instance) (initial : σ) (args : Arguments) (sp : BitVec 32)
    (rest decoderBody : List Instr) : VM.State σ :=
  entered (allocate inst (sp - 320)) initial args (sp - 320) rest decoderBody

private theorem run_export_root
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (fuel : Nat) (localsRoom : 6 ≤ limits.locals)
    (abi : EntryShape wasm entry fn decoder stack rest) :
    VM.runExportOnInstance wasm inst guestHost initial "supply" args.words fuel limits =
      (let (result, updated) := VM.run wasm guestHost limits fuel (entryState inst initial args rest)
       (result, updated.host)) := by
  have capacity : fn.locals.foldl (fun n (count, _) => n + count) args.words.size ≤ limits.locals := by
    simpa [abi.exportLocals, Arguments.words] using localsRoom
  have argumentTypes : args.words.map Value.type = entryType.params := by
    simp [Arguments.words, entryType, Value.type]
  have publicRun := VM.runExportOnInstance_defined wasm guestHost initial "supply" args.words fuel limits
    entry entryType fn inst abi.foundExport abi.exportedType argumentTypes abi.exportDefined abi.exportFunction capacity
  have zeros : Array.replicate 2 ValType.i32.zero = #[Value.i32 0, Value.i32 0] := rfl
  simpa [abi.exportLocals, abi.body, locals, entryState, entryType, zeros] using publicRun

/-- The released public function's actual defined export frame descends to
    helper 249 with the untouched account word and its allocated output pointer.
    The caller guard checks the wire tag. Address resolution belongs to the
    later authorization call. -/
theorem loaded_supply_enters_account_decoder {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSupplyEntryChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (fuel : Nat)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals)
    (callerTagged : args.caller &&& 255 = 77) :
    ∃ rest decoderBody,
      accountDecoderBody artifact.core = some decoderBody ∧
      VM.runExportOnInstance artifact.core inst guestHost initial "supply" args.words fuel limits =
        (let (result, updated) := VM.run artifact.core guestHost limits fuel (entryState inst initial args rest)
         (result, updated.host)) ∧
      VM.Advances (VM.step artifact.core guestHost limits) (entryState inst initial args rest)
        (accountDecoderState inst initial args sp rest decoderBody) := by
  obtain ⟨entry, fn, decoder, stack, rest, abi⟩ := entry_shape checked
  have bodyFound : accountDecoderBody artifact.core = some decoder.body := by
    simp [accountDecoderBody, abi.decoderDefined, abi.decoderFunction]
  refine ⟨rest, decoder.body, bodyFound, run_export_root _ _ _ _ _ _ fuel localsRoom abi, ?_⟩
  let allocated := allocate inst (sp - 320)
  let scratch := sp - 320
  let afterGuard := .localGet 4 :: .localGet 1 :: .call decoderIndex :: rest
  let pending := active allocated initial args scratch (.call decoderIndex :: rest)
    [.i64 args.account, .i32 scratch] entryLabels
  have reachedGuard : VM.Advances (VM.step artifact.core guestHost limits)
      (entryState inst initial args rest) (callerGuardState inst initial args rest sp) :=
    replay_to_caller_guard artifact.core guestHost limits inst initial args rest sp stack
      stackValue abi.stackGlobal abi.stackMutable abi.stackI32
      (fun before _ => VM.Advances (VM.step artifact.core guestHost limits) before
        (callerGuardState inst initial args rest sp)) 0
      (fun transition trace => .next transition trace) .refl
  have condition : Integer.evalRel .ne (args.caller &&& 255) 77 = 0 := by rw [callerTagged]; rfl
  have skipped : VM.step artifact.core guestHost limits
      (active allocated initial args scratch (.brIf 0 :: afterGuard) [.i32 0] entryLabels) =
      .next (active allocated initial args scratch afterGuard [] entryLabels) := by
    exact VM.branch_if_zero artifact.core guestHost limits
      (active allocated initial args scratch [] [] entryLabels) 0 afterGuard
  have called : VM.step artifact.core guestHost limits pending =
      .next (entered allocated initial args scratch rest decoder.body) := by
    have advance := VM.call_defined_step artifact.core guestHost limits pending rest decoderIndex decoderType decoder
      abi.decoderDefined abi.decoderFunction abi.decoderTypeMatches
    have enough : ¬ 4 > limits.locals := by omega
    simpa [pending, active, entered, decoderCaller, decoderType, abi.decoderLocals, Value.type, ValType.zero, enough]
      using advance
  simp only [callerGuardState, condition] at reachedGuard
  exact reachedGuard.trans (.next skipped (.next rfl (.next rfl (.next called .refl))))

private def writeDecodedAccount : List Instr :=
  [.localSet 1, .localGet 0, .localGet 3, .memory (.store .i64 8 3 0),
    .localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]

private def accountObjectIndex : Nat := 59

private def readAccountObject : List Instr := [.localGet 1, .call accountObjectIndex]

private def inlineAccount : List Instr :=
  [.localGet 1, .const (.i64 8), .numeric (.bin .i64 .shrU), .br 1]

private def wrongAccountTag : List Instr :=
  [.const (.i64 1), .localSet 3, .const (.i64 34359740419), .br 2]

private def inlineAccountGuard : List Instr :=
  [.localGet 2, .const (.i32 6), .numeric (.rel .i32 .ne), .ite none wrongAccountTag []]

private def accountTagCode : List Instr :=
  [.localGet 1, .numeric .wrapI64, .const (.i32 255), .numeric (.bin .i32 .and),
    .localTee 2, .const (.i32 64), .numeric (.rel .i32 .ne)]

private def accountDecoderCode : List Instr :=
  .block (some .i64) (accountTagCode ++ .ite none (inlineAccountGuard ++ inlineAccount) [] :: readAccountObject)
    :: writeDecodedAccount

private def accountDecoderCodeChecked : List Instr → Bool
  | [.block (some .i64) [
      .localGet 1, .numeric .wrapI64, .const (.i32 tagMask), .numeric (.bin .i32 .and),
      .localTee 2, .const (.i32 objectTag), .numeric (.rel .i32 .ne),
      .ite none [
        .localGet 2, .const (.i32 smallTag), .numeric (.rel .i32 .ne),
        .ite none [.const (.i64 flag), .localSet 3, .const (.i64 errorValue), .br 2] [],
        .localGet 1, .const (.i64 shift), .numeric (.bin .i64 .shrU), .br 1] [],
      .localGet 1, .call 59],
    .localSet 1, .localGet 0, .localGet 3, .memory (.store .i64 8 3 flagOffset),
    .localGet 0, .localGet 1, .memory (.store .i64 8 3 valueOffset)] =>
      decide (tagMask = 255 ∧ objectTag = 64 ∧ smallTag = 6 ∧ flag = 1 ∧
        errorValue = 34359740419 ∧ shift = 8 ∧ flagOffset = 0 ∧ valueOffset = 8)
  | _ => false

private theorem account_decoder_code_shape {code : List Instr}
    (checked : accountDecoderCodeChecked code = true) : code = accountDecoderCode := by
  unfold accountDecoderCodeChecked at checked
  split at checked
  · obtain ⟨rfl, rfl, rfl, rfl, rfl, rfl, rfl, rfl⟩ := of_decide_eq_true checked
    rfl
  · contradiction

/-- Check the complete body of the released shared account decoder. -/
def controllerSupplyInlineDecoderChecked (wasm : Module) : Bool :=
  (accountDecoderBody wasm).any accountDecoderCodeChecked

private def decoderFrame (ptr : BitVec 32) (account : BitVec 64) (tag : BitVec 32)
    (code : List Instr) (stack : List Value := []) (labels : List VM.Label := []) : VM.Frame :=
  { result := none, locals := #[.i32 ptr, .i64 account, .i32 tag, .i64 0], code, stack, labels }

private def decoderResultLabel : VM.Label := ⟨.block, some .i64, [], writeDecodedAccount⟩

private def accountTagResultFrame (ptr : BitVec 32) (wire : BitVec 64) (tag : BitVec 32) : VM.Frame :=
  decoderFrame ptr wire tag (.ite none (inlineAccountGuard ++ inlineAccount) [] :: readAccountObject)
    [.i32 (Integer.evalRel .ne tag 64)] [decoderResultLabel]

/-- Both encodings share the Wasm prefix that extracts the low-byte tag and
    tests whether the account uses an object handle. -/
private theorem reaches_account_tag_result
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (ptr : BitVec 32) (wire : BitVec 64) (tag : BitVec 32)
    (tagged : Integer.wrapI64 wire &&& 255 = tag) :
    VM.Advances (VM.step wasm guestHost limits)
      {state with frame := decoderFrame ptr wire 0 accountDecoderCode}
      {state with frame := accountTagResultFrame ptr wire tag} := by
  let step := VM.step wasm guestHost limits
  let objectCheckRest := .localTee 2 :: .const (.i32 64) :: .numeric (.rel .i32 .ne) ::
    .ite none (inlineAccountGuard ++ inlineAccount) [] :: readAccountObject
  let inResult := fun tag code stack =>
    {state with frame := decoderFrame ptr wire tag code stack [decoderResultLabel]}
  have masked : step (inResult 0 (.numeric (.bin .i32 .and) :: objectCheckRest)
      [.i32 255, .i32 (Integer.wrapI64 wire)]) =
      .next (inResult 0 objectCheckRest [.i32 tag]) := by
    change (.next (inResult 0 objectCheckRest [.i32 (Integer.wrapI64 wire &&& 255)]) : VM.Step σ) = _
    rw [tagged]
  exact .next rfl (.next rfl (.next rfl (.next rfl (.next masked
    (.next rfl (.next rfl (.next rfl .refl)))))))

private theorem selects_inline_account
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (ptr : BitVec 32) (wire : BitVec 64)
    (inlineTag : Integer.wrapI64 wire &&& 255 = 6) :
    VM.Advances (VM.step wasm guestHost limits)
      {state with frame := decoderFrame ptr wire 0 accountDecoderCode}
      {state with frame := decoderFrame ptr wire 6 writeDecodedAccount [.i64 (wire >>> 8)]} := by
  let step := VM.step wasm guestHost limits
  let resultLabel := decoderResultLabel
  let nonObjectLabel : VM.Label := ⟨.block, none, [], readAccountObject⟩
  let inSmallCheck := fun code stack =>
    {state with frame := decoderFrame ptr wire 6 code stack [nonObjectLabel, resultLabel]}
  let inner := .ite none wrongAccountTag [] :: inlineAccount
  let emptyLabels := (⟨.block, none, [], inlineAccount⟩ : VM.Label) :: nonObjectLabel :: [resultLabel]
  let afterEmptyBranch := {state with frame := decoderFrame ptr wire 6 [] [] emptyLabels}
  have smallTest : step (inSmallCheck (.numeric (.rel .i32 .ne) :: inner) [.i32 6, .i32 6]) =
      .next (inSmallCheck inner [.i32 0]) := rfl
  have takesSmall : step (inSmallCheck inner [.i32 0]) = .next afterEmptyBranch := rfl
  have doneCheck : step afterEmptyBranch = .next (inSmallCheck inlineAccount []) := rfl
  have decoded : step (inSmallCheck [.numeric (.bin .i64 .shrU), .br 1]
      [.i64 8, .i64 wire]) = .next (inSmallCheck [.br 1] [.i64 (wire >>> 8)]) := rfl
  have leavesBlock : step (inSmallCheck [.br 1] [.i64 (wire >>> 8)]) =
      .next {state with frame := decoderFrame ptr wire 6 writeDecodedAccount [.i64 (wire >>> 8)]} :=
    rfl
  have inlinePath : VM.Advances step (inSmallCheck (inlineAccountGuard ++ inlineAccount) [])
      {state with frame := decoderFrame ptr wire 6 writeDecodedAccount [.i64 (wire >>> 8)]} :=
    .next rfl (.next rfl (.next smallTest (.next takesSmall (.next doneCheck
      (.next rfl (.next rfl (.next decoded (.next leavesBlock .refl))))))))
  exact (reaches_account_tag_result wasm guestHost limits state ptr wire 6 inlineTag).trans
    (.next rfl inlinePath)

private theorem writes_decoded_account
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire decoded : BitVec 64) (tag : BitVec 32) (flagBytes valueBytes : Memory.LinearMemory)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 decoded = .ok valueBytes) :
    let active := {state with callers := caller :: outer}
    VM.Advances (VM.step wasm guestHost limits)
      {active with frame := decoderFrame ptr wire tag writeDecodedAccount [.i64 decoded]}
      { state with
        frame := caller
        callers := outer
        inst := {state.inst with memory := some {memory with bytes := valueBytes}} } := by
  intro active
  let step := VM.step wasm guestHost limits
  let flagMemory := {memory with bytes := flagBytes}
  let valueMemory := {memory with bytes := valueBytes}
  let afterFlag := {active with inst := {state.inst with memory := some flagMemory}}
  let afterValue := {active with inst := {state.inst with memory := some valueMemory}}
  let afterFlagCode : List Instr := [.localGet 0, .localGet 1, .memory (.store .i64 8 3 8)]
  let beforeFlag := decoderFrame ptr decoded tag (.memory (.store .i64 8 3 0) :: afterFlagCode)
    [.i64 0, .i32 ptr]
  have wroteFlag : step {active with frame := beforeFlag} =
      .next {afterFlag with frame := decoderFrame ptr decoded tag afterFlagCode} :=
    ReceiptSubtraction.step_store_i64 wasm guestHost limits
      {active with frame := decoderFrame ptr decoded tag []} memory ptr 0 0 flagBytes afterFlagCode visible flagStored
  let beforeValue := decoderFrame ptr decoded tag [.memory (.store .i64 8 3 8)] [.i64 decoded, .i32 ptr]
  have wroteValue : step {afterFlag with frame := beforeValue} =
      .next {afterValue with frame := decoderFrame ptr decoded tag []} :=
    ReceiptSubtraction.step_store_i64 wasm guestHost limits
      {afterFlag with frame := decoderFrame ptr decoded tag []} flagMemory ptr 8 decoded valueBytes [] rfl valueStored
  have returns : step {afterValue with frame := decoderFrame ptr decoded tag []} =
      .next {afterValue with frame := caller, callers := outer} := rfl
  exact .next rfl (.next rfl (.next rfl (.next wroteFlag
    (.next rfl (.next rfl (.next wroteValue (.next returns .refl)))))))

/-- On an inline unsigned account ID, the shared decoder writes success and
    the exact decoded account ID into its two-word result and resumes its
    caller. The frame inputs and memory stores are the Wasm-level interface. -/
theorem inline_account_decoder_returns
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire : BitVec 64) (flagBytes valueBytes : Memory.LinearMemory)
    (checked : controllerSupplyInlineDecoderChecked wasm = true)
    (inlineTag : Integer.wrapI64 wire &&& 255 = 6)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 (wire >>> 8) = .ok valueBytes) :
    ∃ code, accountDecoderBody wasm = some code ∧
      VM.Advances (VM.step wasm guestHost limits)
        {state with frame := decoderFrame ptr wire 0 code, callers := caller :: outer}
        { state with
          frame := caller
          callers := outer
          inst := {state.inst with memory := some {memory with bytes := valueBytes}} } := by
  cases found : accountDecoderBody wasm with
  | none => simp [controllerSupplyInlineDecoderChecked, found] at checked
  | some code =>
    have accepted : accountDecoderCodeChecked code = true := by
      simpa [controllerSupplyInlineDecoderChecked, found] using checked
    have exactCode := account_decoder_code_shape accepted
    refine ⟨code, rfl, ?_⟩
    rw [exactCode]
    have chosen := selects_inline_account wasm guestHost limits
      {state with callers := caller :: outer} ptr wire inlineTag
    exact chosen.trans (writes_decoded_account wasm guestHost limits state caller outer memory
      ptr wire (wire >>> 8) 6 flagBytes valueBytes visible flagStored valueStored)

private def accountObjectImport : Import := ⟨"i", "0", 0⟩
private def accountObjectType : FuncType := ⟨#[.i64], some .i64⟩

private def decoderMemoryExported (wasm : Module) : Bool :=
  wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

/-- Check the shared decoder, its object-to-U64 import and the linked Host's
    memory visibility for this Controller artifact. -/
def controllerSupplyObjectDecoderChecked (wasm : Module) : Bool :=
  controllerSupplyInlineDecoderChecked wasm &&
    decide (accountObjectIndex < wasm.imports.size ∧
      wasm.imports[accountObjectIndex]? = some accountObjectImport ∧
      (VM.functionType wasm accountObjectIndex).toOption = some accountObjectType) &&
    decoderMemoryExported wasm

private theorem object_tag_matches_wasm (wire : BitVec 64)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64) :
    Integer.wrapI64 wire &&& 255 = 64 := by
  have lowByte := congrArg BitVec.toNat tagged
  change wire.toNat % 2^8 = 64 at lowByte
  apply BitVec.eq_of_toNat_eq
  simp only [Integer.wrapI64, BitVec.toNat_and, BitVec.toNat_setWidth]
  change (wire.toNat % 2^32) &&& (2^8 - 1) = 64
  rw [Nat.and_two_pow_sub_one_eq_mod, Nat.mod_mod_of_dvd _ (by decide : 2^8 ∣ 2^32)]
  exact lowByte

open SorobanLean.Host in
private theorem linked_object_account_reply
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (wire decoded : BitVec 64)
    (memoryExported : decoderMemoryExported wasm = true)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (readValue : GuestObjects.readU64 state.objects wire = .ok decoded) :
    LinkedLedger.contractFrameHost protocol wasm ctx runChild accountObjectImport #[.i64 wire] memory state =
      ⟨.ok (some (.i64 decoded)), memory, state⟩ := by
  have unsigned : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects accountObjectImport #[.i64 wire]) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger protocol wasm ctx runChild accountObjectImport #[.i64 wire]
    memory state memoryExported rfl rfl (Or.inl (by change "i" ≠ "l"; decide)) rfl unsigned]
  have routed : GuestLedger.route accountObjectImport = some .integer := rfl
  have imported : GuestInt256.invoke accountObjectImport #[.i64 wire] memory state.objects =
      ⟨.ok (some (.i64 decoded)), memory, state.objects⟩ := by
    let read : Except Trap (BitVec 64) :=
      if SorobanLean.Host.Value.rawTag wire = 64 then GuestObjects.readU64 state.objects wire
      else .error GuestObjects.unexpectedType
    change (match read.map (fun result => (result, state.objects)) with
      | .error trap => (⟨.error trap, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
      | .ok (result, objects) => ⟨.ok (some (.i64 result)), memory, objects⟩) = _
    simp only [read, tagged, ite_true, readValue]
    rfl
  simp only [GuestLedger.invoke, routed, imported]

open SorobanLean.Host in
private theorem reads_object_account
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (ptr : BitVec 32) (wire decoded : BitVec 64)
    (checked : controllerSupplyObjectDecoderChecked wasm = true)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (readValue : GuestObjects.readU64 state.host.objects wire = .ok decoded) :
    let callback := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    VM.Advances (VM.step wasm callback limits)
      {state with frame := decoderFrame ptr wire 0 accountDecoderCode}
      {state with frame := decoderFrame ptr wire 64 writeDecodedAccount [.i64 decoded]} := by
  intro callback
  have tests := (Bool.and_eq_true_iff.mp checked)
  obtain ⟨imported, found, typed⟩ := of_decide_eq_true (Bool.and_eq_true_iff.mp tests.1).2
  have importType := type_of_option typed
  let step := VM.step wasm callback limits
  let objectBlock : VM.Label := ⟨.block, none, [], readAccountObject⟩
  let emptyElse := {state with frame := decoderFrame ptr wire 64 [] [] [objectBlock, decoderResultLabel]}
  let atObjectRead := {state with frame := decoderFrame ptr wire 64 readAccountObject [] [decoderResultLabel]}
  let importFrame := decoderFrame ptr wire 64 [.call accountObjectIndex] [.i64 wire] [decoderResultLabel]
  let atImport := {state with frame := importFrame}
  let afterImport := {state with frame := decoderFrame ptr wire 64 [] [.i64 decoded] [decoderResultLabel]}
  have selection := reaches_account_tag_result wasm callback limits state ptr wire 64
    (object_tag_matches_wasm wire tagged)
  have skipInline : step {state with frame := accountTagResultFrame ptr wire 64} = .next emptyElse := rfl
  have atRead : step emptyElse = .next atObjectRead := rfl
  have reply := linked_object_account_reply protocol wasm ctx runChild state.host state.inst.memory
    wire decoded tests.2 tagged readValue
  have called : step atImport = .next afterImport := by
    have effect := VM.call_import_step wasm callback limits atImport [] accountObjectIndex
      accountObjectType accountObjectImport imported found importType
    simpa [step, atImport, afterImport, importFrame, decoderFrame, accountObjectType, SorobanLean.Wasm.Value.type, callback, reply]
      using effect
  have exits : step afterImport =
      .next {state with frame := decoderFrame ptr wire 64 writeDecodedAccount [.i64 decoded]} := by
    have ended := VM.end_label_step wasm callback limits afterImport decoderResultLabel [] rfl
    simpa [step, afterImport, decoderFrame, decoderResultLabel, SorobanLean.Wasm.Value.type] using ended
  exact selection.trans (.next skipInline (.next atRead (.next rfl (.next called (.next exits .refl)))))

open SorobanLean.Host in
/-- The checked object-backed account decoder calls the linked object-to-U64
    import and returns the exact bits of the validated invocation-local U64. -/
theorem object_account_decoder_returns
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (caller : VM.Frame) (outer : List VM.Frame) (memory : MemoryState)
    (ptr : BitVec 32) (wire decoded : BitVec 64) (flagBytes valueBytes : Memory.LinearMemory)
    (checked : controllerSupplyObjectDecoderChecked wasm = true)
    (tagged : SorobanLean.Host.Value.rawTag wire = 64)
    (readValue : GuestObjects.readU64 state.host.objects wire = .ok decoded)
    (visible : state.inst.memory = some memory)
    (flagStored : Memory.store memory.bytes ptr 0 8 (0#64) = .ok flagBytes)
    (valueStored : Memory.store flagBytes ptr 8 8 decoded = .ok valueBytes) :
    let callback := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ code, accountDecoderBody wasm = some code ∧
      VM.Advances (VM.step wasm callback limits)
        {state with frame := decoderFrame ptr wire 0 code, callers := caller :: outer}
        { state with
          frame := caller
          callers := outer
          inst := {state.inst with memory := some {memory with bytes := valueBytes}} } := by
  intro callback
  have bodyChecked := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  cases found : accountDecoderBody wasm with
  | none => simp [controllerSupplyInlineDecoderChecked, found] at bodyChecked
  | some code =>
    have accepted : accountDecoderCodeChecked code = true := by
      simpa [controllerSupplyInlineDecoderChecked, found] using bodyChecked
    have exactCode := account_decoder_code_shape accepted
    refine ⟨code, rfl, ?_⟩
    rw [exactCode]
    have readObject := reads_object_account protocol wasm ctx runChild limits
      {state with callers := caller :: outer} ptr wire decoded checked tagged readValue
    exact readObject.trans (writes_decoded_account wasm callback limits state caller outer memory
      ptr wire decoded 64 flagBytes valueBytes visible flagStored valueStored)

private theorem store_account_word
    (bytes : Memory.LinearMemory) (ptr offset : BitVec 32) (word : BitVec 64)
    (withinMemory : Memory.effectiveAddress ptr offset + 8 ≤ bytes.size) :
    ∃ updated, Memory.store bytes ptr offset 8 word = .ok updated := by
  cases stored : Memory.store bytes ptr offset 8 word with
  | ok updated => exact ⟨updated, rfl⟩
  | error trap =>
    cases trap
    have outside := (Memory.store_trap_iff bytes ptr offset 8 word).mp stored
    exact False.elim (Nat.not_lt_of_ge withinMemory outside)

private theorem store_account_result
    (bytes : Memory.LinearMemory) (ptr : BitVec 32) (account : BitVec 64)
    (bounds : ptr.toNat + 16 ≤ bytes.size) :
    ∃ flagBytes valueBytes,
      Memory.store bytes ptr 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes ptr 8 8 account = .ok valueBytes := by
  have flagFits : Memory.effectiveAddress ptr 0 + 8 ≤ bytes.size := by
    change ptr.toNat + 0 + 8 ≤ bytes.size
    omega
  obtain ⟨flagBytes, flagged⟩ := store_account_word bytes ptr 0 0 flagFits
  have valueFits : Memory.effectiveAddress ptr 8 + 8 ≤ flagBytes.size := by
    have sameSize : flagBytes.size = bytes.size := (Memory.store_spec flagged).1
    rw [sameSize]
    change ptr.toNat + 8 + 8 ≤ bytes.size
    omega
  obtain ⟨valueBytes, saved⟩ := store_account_word flagBytes ptr 8 account valueFits
  exact ⟨flagBytes, valueBytes, flagged, saved⟩

/-- The resumed Supply entry frame after the account decoder writes its result. -/
def afterAccountDecoderState (inst : VM.Instance) (initial : σ) (args : Arguments) (sp : BitVec 32)
    (rest : List Instr) (memory : MemoryState) : VM.State σ :=
  let scratch := sp - 320
  let updated := { (allocate inst scratch) with memory := some memory }
  active updated initial args scratch rest [] entryLabels

/-- The checked public entry decodes an inline U64 account word and resumes
    with success at scratch offset zero and the exact U64 at offset eight.
    The Host state is unchanged at this boundary. -/
theorem loaded_supply_decodes_inline_account {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerSupplyEntryChecked artifact.core = true)
    (decoderChecked : controllerSupplyInlineDecoderChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (fuel : Nat) (memory : MemoryState)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (inlineTag : Integer.wrapI64 args.account &&& 255 = 6)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size) :
    ∃ rest flagBytes valueBytes,
      VM.runExportOnInstance artifact.core inst guestHost initial "supply" args.words fuel limits =
        (let (result, updated) := VM.run artifact.core guestHost limits fuel (entryState inst initial args rest)
         (result, updated.host)) ∧
      Memory.store memory.bytes (sp - 320) 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes (sp - 320) 8 8 (args.account >>> 8) = .ok valueBytes ∧
      VM.Advances (VM.step artifact.core guestHost limits) (entryState inst initial args rest)
        (afterAccountDecoderState inst initial args sp rest {memory with bytes := valueBytes}) := by
  obtain ⟨rest, body, bodyFound, fromExport, reachesDecoder⟩ :=
    loaded_supply_enters_account_decoder artifact entryChecked guestHost limits inst initial args sp fuel
      stackValue localsRoom callerTagged
  let scratch := sp - 320
  obtain ⟨flagBytes, valueBytes, flagged, saved⟩ :=
    store_account_result memory.bytes scratch (args.account >>> 8) bounds
  let entered := accountDecoderState inst initial args sp rest body
  have available : entered.inst.memory = some memory := visible
  obtain ⟨code, codeFound, decoded⟩ := inline_account_decoder_returns artifact.core guestHost limits
    entered (decoderCaller args scratch rest) [{ result := some .i64 }] memory scratch args.account
    flagBytes valueBytes decoderChecked inlineTag available flagged saved
  have sameCode := Option.some.inj (codeFound.symm.trans bodyFound)
  subst code
  exact ⟨rest, flagBytes, valueBytes, fromExport, flagged, saved, reachesDecoder.trans decoded⟩

open SorobanLean.Host in
/-- Starting at the checked public Supply entry, read the account ID from
    the linked Host's U64 object and resume the export with the exact ID in
    scratch memory. The object table and all other Host state are preserved. -/
theorem loaded_supply_decodes_object_account {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerSupplyEntryChecked artifact.core = true)
    (decoderChecked : controllerSupplyObjectDecoderChecked artifact.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : GuestLedger.State)
    (args : Arguments) (sp : BitVec 32) (fuel : Nat) (memory : MemoryState) (account : BitVec 64)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (objectTagged : SorobanLean.Host.Value.rawTag args.account = 64)
    (readValue : GuestObjects.readU64 initial.objects args.account = .ok account)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size) :
    let callback := LinkedLedger.contractFrameHost protocol artifact.core ctx runChild
    ∃ rest flagBytes valueBytes,
      VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits =
        (let (result, updated) := VM.run artifact.core callback limits fuel (entryState inst initial args rest)
         (result, updated.host)) ∧
      Memory.store memory.bytes (sp - 320) 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes (sp - 320) 8 8 account = .ok valueBytes ∧
      VM.Advances (VM.step artifact.core callback limits) (entryState inst initial args rest)
        (afterAccountDecoderState inst initial args sp rest {memory with bytes := valueBytes}) := by
  intro callback
  obtain ⟨rest, body, bodyFound, fromExport, reachesDecoder⟩ :=
    loaded_supply_enters_account_decoder artifact entryChecked callback limits inst initial args sp fuel
      stackValue localsRoom callerTagged
  let scratch := sp - 320
  obtain ⟨flagBytes, valueBytes, flagged, saved⟩ := store_account_result memory.bytes scratch account bounds
  let entered := accountDecoderState inst initial args sp rest body
  have available : entered.inst.memory = some memory := visible
  obtain ⟨code, codeFound, decoded⟩ := object_account_decoder_returns protocol artifact.core ctx runChild limits
    entered (decoderCaller args scratch rest) [{ result := some .i64 }] memory scratch args.account account
    flagBytes valueBytes decoderChecked objectTagged readValue available flagged saved
  have sameCode := Option.some.inj (codeFound.symm.trans bodyFound)
  subst code
  exact ⟨rest, flagBytes, valueBytes, fromExport, flagged, saved, reachesDecoder.trans decoded⟩

private theorem wrong_caller_tag_terminates
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (rest : List Instr) (sp : BitVec 32) (stack : Global)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (stackGlobal : wasm.globals[0]? = some stack)
    (stackMutable : stack.mutable = true) (stackI32 : stack.init.type = .i32)
    (callerMalformed : args.caller &&& 255 ≠ 77) :
    let stopped := active (allocate inst (sp - 320)) initial args (sp - 320) [.unreachable]
    VM.Terminates (VM.step wasm guestHost limits) (entryState inst initial args rest)
      13 (.error .unreachable) stopped := by
  let stopped := active (allocate inst (sp - 320)) initial args (sp - 320) [.unreachable]
  have taggedFalse : (args.caller &&& 255 == 77) = false := beq_eq_false_iff_ne.mpr callerMalformed
  have condition : Integer.evalRel .ne (args.caller &&& 255) 77 = 1 := by
    change (BitVec.ofBool (!((args.caller &&& 255) == 77))).setWidth 32 = 1
    rw [taggedFalse]
    rfl
  have rejected : VM.step wasm guestHost limits (callerGuardState inst initial args rest sp) =
      .next stopped := by
    rw [callerGuardState, condition]
    rfl
  have terminal : VM.Terminates (VM.step wasm guestHost limits) stopped 1
      (.error .unreachable) stopped := .done rfl
  exact replay_to_caller_guard wasm guestHost limits inst initial args rest sp stack
    stackValue stackGlobal stackMutable stackI32
    (fun before n => VM.Terminates (VM.step wasm guestHost limits) before n (.error .unreachable) stopped)
    2 (fun transition trace => .next transition trace) (.next rejected terminal)

/-- An incorrectly tagged caller traps in thirteen evaluator steps. More fuel
    yields the same trap and unchanged host state for any callback. -/
theorem loaded_supply_rejects_caller_tag_with_fuel {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSupplyEntryChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (fuel : Nat)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals)
    (callerMalformed : args.caller &&& 255 ≠ 77) (enoughFuel : 13 ≤ fuel) :
    VM.runExportOnInstance artifact.core inst guestHost initial "supply" args.words fuel limits =
      (.error .unreachable, initial) := by
  obtain ⟨_, _, _, stack, rest, abi⟩ := entry_shape checked
  have terminal := wrong_caller_tag_terminates artifact.core guestHost limits inst initial args rest sp stack
    stackValue abi.stackGlobal abi.stackMutable abi.stackI32 callerMalformed
  rw [run_export_root _ _ _ _ _ _ fuel localsRoom abi, terminal.run_eq enoughFuel]
  rfl

/-- A malformed caller tag traps before account decoding, pause checks or
    authorization. The rejected run preserves the host state. -/
theorem loaded_supply_rejects_caller_tag {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSupplyEntryChecked artifact.core = true)
    (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals)
    (callerMalformed : args.caller &&& 255 ≠ 77) :
    ∃ requiredFuel, ∀ fuel ≥ requiredFuel,
      VM.runExportOnInstance artifact.core inst guestHost initial "supply" args.words fuel limits =
        (.error .unreachable, initial) :=
  ⟨13, fun fuel enough =>
    loaded_supply_rejects_caller_tag_with_fuel artifact checked guestHost limits inst initial args sp fuel
      stackValue localsRoom callerMalformed enough⟩

open SorobanLean.Host in
/-- A linked Controller Supply invocation that reaches the caller-tag guard
    returns the Host Wasm invalid-action error on a malformed caller. The
    outer transaction retains the entire input ledger. -/
theorem linked_supply_rejects_caller_tag
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel maxChildDepth : Nat) (ledger : GuestLedger.LedgerState)
    (request : GuestLedger.Request)
    (artifact : LinkedLedger.Artifact protocol)
    (initial : GuestLedger.State) (args : Arguments) (inst : VM.Instance)
    (sp : BitVec 32)
    (name : request.functionName = "supply")
    (checked : controllerSupplyEntryChecked artifact.loaded.core = true)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic =
      .ok (args.words, initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok inst)
    (checkedAbi : LinkedLedger.checkExport artifact.loaded.core request.functionName
      args.words.size = .ok ())
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (callerMalformed : args.caller &&& 255 ≠ 77) (enoughFuel : 13 ≤ fuel) :
    LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request =
      .error (.hostError 1 6) ∧
    Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth)
      ledger request = (.error (.hostError 1 6), ledger) := by
  have validName : SymbolCodec.validateObject request.functionName.toUTF8 =
      .ok "supply".toUTF8 := by rw [name]; rfl
  have publicName : request.functionName.startsWith "__" = false := by
    rw [name, String.startsWith_string_eq_false_iff]
    decide
  let callback := LinkedLedger.contractFrameHost protocol artifact.loaded.core ctx
    (LinkedLedger.runChild registry ctx fuel maxChildDepth)
  have invoked := LinkedLedger.runExport_resolvedWasm registry ctx fuel maxChildDepth ledger
    request artifact args.words initial inst "supply".toUTF8 validName publicName prepared resolved linked
    instantiated checkedAbi
  dsimp only at invoked
  rw [name] at invoked
  let execution := VM.runExportOnInstance artifact.loaded.core inst callback initial "supply" args.words fuel
  change _ = (execution.1.mapError LinkedLedger.vmTrap).bind
    (fun returned => GuestLedger.finishInvocation returned execution.2) at invoked
  have executionRejected : execution = (.error .unreachable, initial) :=
    loaded_supply_rejects_caller_tag_with_fuel artifact.loaded checked callback {} inst initial args sp fuel
      stackValue (by decide) callerMalformed enoughFuel
  rw [executionRejected] at invoked
  have failed : LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request =
      .error (.hostError 1 6) := invoked
  exact ⟨failed, Transaction.step_error _ _ _ _ failed⟩

end LendingSupply.SupplyExport

#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_enters_account_decoder
#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_rejects_caller_tag
#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_rejects_caller_tag_with_fuel
#audit_soroban_theorem LendingSupply.SupplyExport.linked_supply_rejects_caller_tag

#audit_soroban_theorem LendingSupply.SupplyExport.inline_account_decoder_returns
#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_decodes_inline_account

#audit_soroban_theorem LendingSupply.SupplyExport.object_account_decoder_returns
#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_decodes_object_account
