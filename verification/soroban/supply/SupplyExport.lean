import AccountIdDecoder
import ReceiptSubtraction
import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit

namespace LendingSupply.SupplyExport

open SorobanLean.Wasm
open LendingVerification.AccountIdDecoder

private def exportIndex : Nat := 420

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

private def decoderEntryPrefix : List Instr :=
  callerTag ++ [.brIf 0, .localGet 4, .localGet 1, .call accountDecoderIndex]

private def entryBodyChecked (code : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix allocation (code.take allocation.length) &&
    match code.drop allocation.length with
    | [.block none body, .unreachable] =>
      ReceiptSubtraction.checksPrefix decoderEntryPrefix body
    | _ => false

/-- Validate the public export ABI, mutable stack pointer, caller-tag guard, and
    the argument decoder's actual call target and locals. -/
def controllerSupplyEntryChecked (wasm : Module) : Bool :=
  decide ((supplyExport wasm).map (·.index) = some exportIndex ∧ wasm.imports.size ≤ accountDecoderIndex ∧
    wasm.imports.size ≤ exportIndex ∧
    (VM.functionType wasm exportIndex).toOption = some entryType ∧
    (VM.functionType wasm accountDecoderIndex).toOption = some decoderType) &&
  (wasm.globals[0]?).any (fun declaration => declaration.mutable && declaration.init.type == .i32) &&
  (functionAt wasm exportIndex).any (fun fn => fn.locals == #[(2, .i32)] && entryBodyChecked fn.body) &&
  (functionAt wasm accountDecoderIndex).any (fun fn => fn.locals == #[(1, .i32), (1, .i64)])

private theorem type_of_option {wasm : Module} {index : Nat} {type : FuncType}
    (checked : (VM.functionType wasm index).toOption = some type) :
    VM.functionType wasm index = .ok type := by
  cases found : VM.functionType wasm index <;> simp_all [Except.toOption]

private def guardedBody (rest : List Instr) : List Instr :=
  decoderEntryPrefix ++ rest

private def entryBody (rest : List Instr) : List Instr :=
  allocation ++ [.block none (guardedBody rest), .unreachable]

private def spokeGuard : List Instr :=
  [.localGet 4, .memory (.load .i64 8 false 3 0), .const (.i64 1), .numeric (.rel .i64 .eq),
    .localGet 2, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 4), .numeric (.rel .i64 .ne),
    .numeric (.bin .i32 .or), .brIf 0]

/-- The original Supply export tests the shared decoder's status and the
    spoke word tag immediately after the checked account decoder call. -/
def controllerSupplySpokeGuardChecked (wasm : Module) : Bool :=
  (functionAt wasm exportIndex).any fun fn =>
    match fn.body.drop allocation.length with
    | [.block none body, .unreachable] =>
      ReceiptSubtraction.checksPrefix spokeGuard (body.drop decoderEntryPrefix.length)
    | _ => false

private def pauseIndex : Nat := 355
private def pauseType : FuncType := ⟨#[], none⟩

private def preparePause : List Instr :=
  [.localGet 4, .memory (.load .i64 8 false 3 8), .localSet 1,
    .localGet 4, .const (.i32 4), .memory (.store .i32 4 2 0),
    .localGet 4, .memory (.load .i32 4 false 2 0), .drop,
    .localGet 3, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 75),
    .numeric (.rel .i64 .ne), .brIf 0]

def postPauseAuthorizationPrefix : List Instr := [.localGet 0, .call 226]

/-- Check the released Supply post-decoder ABI guards, pause call site and
    pause helper frame signature, and caller-authorization continuation. -/
def controllerSupplyPauseEntryChecked (wasm : Module) : Bool :=
  (functionAt wasm exportIndex).any (fun fn =>
    match fn.body.drop allocation.length with
    | [.block none body, .unreachable] =>
      ReceiptSubtraction.checksPrefix
        (spokeGuard ++ preparePause ++ [.call pauseIndex] ++ postPauseAuthorizationPrefix)
        (body.drop decoderEntryPrefix.length)
    | _ => false) &&
    decide (wasm.imports.size ≤ pauseIndex ∧
      (VM.functionType wasm pauseIndex).toOption = some pauseType) &&
    (functionAt wasm pauseIndex).any (·.locals.isEmpty)

-- The first instructions after the released public Supply caller-auth return.
def afterSupplyAuthorization (wasm : Module) : Option (List Instr) := do
  let fn ← functionAt wasm exportIndex
  let [.block none body, .unreachable] := fn.body.drop allocation.length | none
  let throughAuthorization :=
    decoderEntryPrefix ++ spokeGuard ++ preparePause ++ [.call pauseIndex] ++ postPauseAuthorizationPrefix
  if ReceiptSubtraction.checksPrefix throughAuthorization body then
    some (body.drop throughAuthorization.length)
  else none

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
  decoderDefined : wasm.imports.size ≤ accountDecoderIndex
  decoderFunction : functionAt wasm accountDecoderIndex = some decoder
  decoderTypeMatches : VM.functionType wasm accountDecoderIndex = .ok decoderType
  decoderLocals : decoder.locals = #[(1, .i32), (1, .i64)]

private theorem exact_spoke_guard {wasm : Module}
    (abi : EntryShape wasm entry fn decoder stack rest)
    (checked : controllerSupplySpokeGuardChecked wasm = true) :
    ∃ tail, rest = spokeGuard ++ tail := by
  have found : functionAt wasm exportIndex = some fn := by
    rw [← abi.exportAtIndex]
    exact abi.exportFunction
  unfold controllerSupplySpokeGuardChecked at checked
  rw [found] at checked
  have body := abi.body
  simp only [Option.any_some, body] at checked
  change ReceiptSubtraction.checksPrefix spokeGuard rest = true at checked
  exact ReceiptSubtraction.checked_has_prefix checked

private theorem after_supply_authorization_of_shape {wasm : Module}
    {entry : Export} {fn decoder : Function} {stack : Global} {rest tail : List Instr}
    (abi : EntryShape wasm entry fn decoder stack rest)
    (cont : rest = spokeGuard ++ preparePause ++ (.call pauseIndex :: (postPauseAuthorizationPrefix ++ tail))) :
    afterSupplyAuthorization wasm = some tail := by
  have found : functionAt wasm exportIndex = some fn := by
    rw [← abi.exportAtIndex]
    exact abi.exportFunction
  let throughAuth := decoderEntryPrefix ++ spokeGuard ++ preparePause ++ [.call pauseIndex] ++ postPauseAuthorizationPrefix
  have shape : fn.body.drop allocation.length = [.block none (throughAuth ++ tail), .unreachable] := by
    rw [abi.body, cont]
    simp [entryBody, guardedBody, throughAuth, List.append_assoc]
  have throughAuthCheck : ReceiptSubtraction.checksPrefix throughAuth (throughAuth ++ tail) = true := by rfl
  unfold afterSupplyAuthorization
  rw [found]
  change (match fn.body.drop allocation.length with
    | [.block none body, .unreachable] =>
      if ReceiptSubtraction.checksPrefix throughAuth body then some (body.drop throughAuth.length) else none
    | _ => none) = some tail
  simp [shape, throughAuthCheck]

private theorem exact_pause_entry {wasm : Module}
    (abi : EntryShape wasm entry fn decoder stack rest)
    (checked : controllerSupplyPauseEntryChecked wasm = true) :
    ∃ tail pause,
      rest = spokeGuard ++ preparePause ++ (.call pauseIndex :: (postPauseAuthorizationPrefix ++ tail)) ∧
      wasm.imports.size ≤ pauseIndex ∧ functionAt wasm pauseIndex = some pause ∧
      VM.functionType wasm pauseIndex = .ok pauseType ∧ pause.locals = #[] := by
  simp only [controllerSupplyPauseEntryChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨prefixChecked, pauseAbi⟩, helperChecked⟩ := checked
  obtain ⟨defined, typed⟩ := of_decide_eq_true pauseAbi
  have found : functionAt wasm exportIndex = some fn := by
    rw [← abi.exportAtIndex]
    exact abi.exportFunction
  rw [found] at prefixChecked
  have shape := abi.body
  simp only [Option.any_some, shape] at prefixChecked
  change ReceiptSubtraction.checksPrefix
        (spokeGuard ++ preparePause ++ [.call pauseIndex] ++ postPauseAuthorizationPrefix) rest = true at prefixChecked
  obtain ⟨tail, remains⟩ := ReceiptSubtraction.checked_has_prefix prefixChecked
  cases pauseFn : functionAt wasm pauseIndex with
  | none => simp [pauseFn] at helperChecked
  | some pause =>
    have empty : pause.locals.isEmpty = true := by simpa [pauseFn] using helperChecked
    exact ⟨tail, pause, by simpa only [List.append_assoc, List.cons_append, List.nil_append] using remains, defined, rfl, type_of_option typed,
      Array.isEmpty_iff.mp empty⟩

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
      cases decoderFound : functionAt wasm accountDecoderIndex with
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

theorem checked_supply_stack_global {wasm : Module} (checked : controllerSupplyEntryChecked wasm = true) :
    ∃ stack, wasm.globals[0]? = some stack ∧ stack.mutable = true ∧ stack.init.type = .i32 := by
  obtain ⟨_, _, _, stack, _, abi⟩ := entry_shape checked
  exact ⟨stack, abi.stackGlobal, abi.stackMutable, abi.stackI32⟩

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
  .brIf 0 :: .localGet 4 :: .localGet 1 :: .call accountDecoderIndex :: rest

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

private theorem enters_decoder_at_checked_tail
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (abi : EntryShape wasm entry fn decoder stack rest) :
    VM.Advances (VM.step wasm guestHost limits) (entryState inst initial args rest)
      (accountDecoderState inst initial args sp rest decoder.body) := by
  let allocated := allocate inst (sp - 320)
  let scratch := sp - 320
  let afterGuard := .localGet 4 :: .localGet 1 :: .call accountDecoderIndex :: rest
  let pending := active allocated initial args scratch (.call accountDecoderIndex :: rest)
    [.i64 args.account, .i32 scratch] entryLabels
  have reachedGuard : VM.Advances (VM.step wasm guestHost limits)
      (entryState inst initial args rest) (callerGuardState inst initial args rest sp) :=
    replay_to_caller_guard wasm guestHost limits inst initial args rest sp stack
      stackValue abi.stackGlobal abi.stackMutable abi.stackI32
      (fun before _ => VM.Advances (VM.step wasm guestHost limits) before
        (callerGuardState inst initial args rest sp)) 0
      (fun transition trace => .next transition trace) .refl
  have condition : Integer.evalRel .ne (args.caller &&& 255) 77 = 0 := by rw [callerTagged]; rfl
  have skipped : VM.step wasm guestHost limits
      (active allocated initial args scratch (.brIf 0 :: afterGuard) [.i32 0] entryLabels) =
      .next (active allocated initial args scratch afterGuard [] entryLabels) := by
    exact VM.branch_if_zero wasm guestHost limits
      (active allocated initial args scratch [] [] entryLabels) 0 afterGuard
  have called : VM.step wasm guestHost limits pending =
      .next (entered allocated initial args scratch rest decoder.body) := by
    have advance := VM.call_defined_step wasm guestHost limits pending rest accountDecoderIndex decoderType decoder
      abi.decoderDefined abi.decoderFunction abi.decoderTypeMatches
    have enough : ¬ 4 > limits.locals := by omega
    simpa [pending, active, entered, decoderCaller, decoderType, abi.decoderLocals, Value.type, ValType.zero, enough]
      using advance
  simp only [callerGuardState, condition] at reachedGuard
  exact reachedGuard.trans (.next skipped (.next rfl (.next rfl (.next called .refl))))

private theorem checked_decoder_body
    (abi : EntryShape wasm entry fn decoder stack rest) :
    accountDecoderBody wasm = some decoder.body := by
  have found := abi.decoderFunction
  change wasm.functions[accountDecoderIndex - wasm.imports.size]? = some decoder at found
  simp [accountDecoderBody, abi.decoderDefined, found]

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
  obtain ⟨_, _, decoder, _, rest, abi⟩ := entry_shape checked
  exact ⟨rest, decoder.body, checked_decoder_body abi,
    run_export_root _ _ _ _ _ _ fuel localsRoom abi,
    enters_decoder_at_checked_tail _ _ _ _ _ _ _ stackValue localsRoom callerTagged abi⟩

/-- The resumed Supply entry frame after the account decoder writes its result. -/
def afterAccountDecoderState (inst : VM.Instance) (initial : σ) (args : Arguments) (sp : BitVec 32)
    (rest : List Instr) (memory : MemoryState) : VM.State σ :=
  let scratch := sp - 320
  let updated := { (allocate inst scratch) with memory := some memory }
  active updated initial args scratch rest [] entryLabels

private theorem decodes_inline_at_checked_tail
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (memory : MemoryState)
    (abi : EntryShape wasm entry fn decoder stack rest)
    (decoderChecked : inlineChecked wasm = true)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (inlineTag : Integer.wrapI64 args.account &&& 255 = 6)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size) :
    ∃ flagBytes valueBytes,
      Memory.store memory.bytes (sp - 320) 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes (sp - 320) 8 8 (args.account >>> 8) = .ok valueBytes ∧
      VM.Advances (VM.step wasm guestHost limits) (entryState inst initial args rest)
        (afterAccountDecoderState inst initial args sp rest {memory with bytes := valueBytes}) := by
  let scratch := sp - 320
  obtain ⟨flagBytes, valueBytes, flagged, saved⟩ :=
    store_result memory.bytes scratch (args.account >>> 8) bounds
  let entered := accountDecoderState inst initial args sp rest decoder.body
  have available : entered.inst.memory = some memory := visible
  obtain ⟨code, codeFound, decoded⟩ := inline_account_decoder_returns wasm guestHost limits
    entered (decoderCaller args scratch rest) [{ result := some .i64 }] memory scratch args.account
    flagBytes valueBytes decoderChecked inlineTag available flagged saved
  have sameCode := Option.some.inj (codeFound.symm.trans (checked_decoder_body abi))
  subst code
  have fromEntry := enters_decoder_at_checked_tail wasm guestHost limits inst initial args sp
    stackValue localsRoom callerTagged abi
  exact ⟨flagBytes, valueBytes, flagged, saved, fromEntry.trans decoded⟩

open SorobanLean.Host in
private theorem decodes_object_at_checked_tail
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : GuestLedger.State)
    (args : Arguments) (sp : BitVec 32) (memory : MemoryState) (account : BitVec 64)
    (abi : EntryShape wasm entry fn decoder stack rest)
    (decoderChecked : objectChecked wasm = true)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (objectTagged : SorobanLean.Host.Value.rawTag args.account = 64)
    (readValue : GuestObjects.readU64 initial.objects args.account = .ok account)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size) :
    let callback := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ flagBytes valueBytes,
      Memory.store memory.bytes (sp - 320) 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes (sp - 320) 8 8 account = .ok valueBytes ∧
      VM.Advances (VM.step wasm callback limits) (entryState inst initial args rest)
        (afterAccountDecoderState inst initial args sp rest {memory with bytes := valueBytes}) := by
  intro callback
  let scratch := sp - 320
  obtain ⟨flagBytes, valueBytes, flagged, saved⟩ := store_result memory.bytes scratch account bounds
  let entered := accountDecoderState inst initial args sp rest decoder.body
  have available : entered.inst.memory = some memory := visible
  obtain ⟨code, codeFound, decoded⟩ := object_account_decoder_returns protocol wasm ctx runChild limits
    entered (decoderCaller args scratch rest) [{ result := some .i64 }] memory scratch args.account account
    flagBytes valueBytes decoderChecked objectTagged readValue available flagged saved
  have sameCode := Option.some.inj (codeFound.symm.trans (checked_decoder_body abi))
  subst code
  have fromEntry := enters_decoder_at_checked_tail wasm callback limits inst initial args sp
    stackValue localsRoom callerTagged abi
  exact ⟨flagBytes, valueBytes, flagged, saved, fromEntry.trans decoded⟩

/-- The checked public entry decodes an inline U64 account word and resumes
    with success at scratch offset zero and the exact U64 at offset eight.
    The Host state is unchanged at this boundary. -/
theorem loaded_supply_decodes_inline_account {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerSupplyEntryChecked artifact.core = true)
    (decoderChecked : inlineChecked artifact.core = true)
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
  obtain ⟨_, _, _, _, rest, abi⟩ := entry_shape entryChecked
  obtain ⟨flagBytes, valueBytes, flagged, saved, decoded⟩ := decodes_inline_at_checked_tail
    artifact.core guestHost limits inst initial args sp memory abi decoderChecked stackValue localsRoom
    callerTagged inlineTag visible bounds
  exact ⟨rest, flagBytes, valueBytes, run_export_root _ _ _ _ _ _ fuel localsRoom abi, flagged, saved, decoded⟩

open SorobanLean.Host in
/-- Starting at the checked public Supply entry, read the account ID from
    the linked Host's U64 object and resume the export with the exact ID in
    scratch memory. The object table and all other Host state are preserved. -/
theorem loaded_supply_decodes_object_account {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerSupplyEntryChecked artifact.core = true)
    (decoderChecked : objectChecked artifact.core = true)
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
  obtain ⟨_, _, _, _, rest, abi⟩ := entry_shape entryChecked
  obtain ⟨flagBytes, valueBytes, flagged, saved, decoded⟩ := decodes_object_at_checked_tail
    protocol artifact.core ctx runChild limits inst initial args sp memory account abi decoderChecked
    stackValue localsRoom callerTagged objectTagged readValue visible bounds
  exact ⟨rest, flagBytes, valueBytes, run_export_root _ _ _ _ _ _ fuel localsRoom abi, flagged, saved, decoded⟩

private theorem load_successful_account_status
    (original flagged decoded : Memory.LinearMemory) (scratch : BitVec 32) (account : BitVec 64)
    (bounds : scratch.toNat + 16 ≤ original.size)
    (flagStored : Memory.store original scratch 0 8 (0#64) = .ok flagged)
    (accountStored : Memory.store flagged scratch 8 8 account = .ok decoded) :
    Memory.loadU 64 8 decoded scratch 0 = .ok 0 := by
  have flagFits : Memory.effectiveAddress scratch 0 + 8 ≤ original.size := by
    change scratch.toNat + 0 + 8 ≤ original.size
    omega
  have firstLoad := ReceiptSubtraction.load_matches_store scratch 0 0 flagFits flagStored
  have flagWrite := Memory.store_spec flagStored
  have accountWrite := Memory.store_spec accountStored
  have flagReadFits : Memory.effectiveAddress scratch 0 + 8 ≤ flagged.size := by
    rw [flagWrite.1]
    exact flagFits
  have finalReadFits : Memory.effectiveAddress scratch 0 + 8 ≤ decoded.size := by
    rw [accountWrite.1]
    exact flagReadFits
  have disjoint := ReceiptSubtraction.load_of_equal_bytes flagged decoded scratch 0
    flagReadFits finalReadFits
  apply (disjoint ?_).trans firstLoad
  intro index less
  apply accountWrite.2.2
  left
  change scratch.toNat + 0 + index < scratch.toNat + 8
  omega

private def spokeBranchState
    (inst : VM.Instance) (initial : σ) (args : Arguments) (sp : BitVec 32)
    (tail : List Instr) (memory : MemoryState) (condition : BitVec 32) : VM.State σ :=
  let base := afterAccountDecoderState inst initial args sp (.brIf 0 :: tail) memory
  {base with frame := {base.frame with stack := [.i32 condition]}}

/-- Prepend the ten nonbranch instructions shared by the admitted and
    rejected spoke-tag paths. -/
private theorem replay_to_spoke_branch
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (tail : List Instr) (memory : MemoryState)
    (condition : BitVec 32)
    (status : Memory.loadU 64 8 memory.bytes (sp - 320) 0 = .ok 0)
    (comparedTag : Integer.evalRel .ne (args.spoke &&& 255) 4 = condition)
    (execution : VM.State σ → Nat → Prop) (count : Nat)
    (prepend : ∀ {before after n}, VM.step wasm guestHost limits before = .next after →
      execution after n → execution before (n + 1))
    (atBranch : execution (spokeBranchState inst initial args sp tail memory condition) count) :
    execution (afterAccountDecoderState inst initial args sp (spokeGuard ++ tail) memory) (count + 10) := by
  let step := VM.step wasm guestHost limits
  let base := afterAccountDecoderState inst initial args sp [] memory
  let on := fun code stack => {base with frame := {base.frame with code, stack}}
  let afterCompare := .numeric (.bin .i32 .or) :: .brIf 0 :: tail
  let loadTail := [.const (.i64 1), .numeric (.rel .i64 .eq), .localGet 2, .const (.i64 255),
    .numeric (.bin .i64 .and), .const (.i64 4), .numeric (.rel .i64 .ne)] ++ afterCompare
  let loadOp := MemoryOp.load .i64 8 false 3 0
  have loaded : step (on (.memory loadOp :: loadTail) [.i32 (sp - 320)]) =
      .next (on loadTail [.i64 0]) :=
    ReceiptSubtraction.step_load_i64 wasm guestHost limits base memory (sp - 320) 0 0 [] loadTail rfl status
  have compared : step (on (.numeric (.rel .i64 .ne) :: afterCompare)
      [.i64 4, .i64 (args.spoke &&& 255), .i32 0]) =
      .next (on afterCompare [.i32 condition, .i32 0]) := by
    change (.next (on afterCompare [.i32 (Integer.evalRel .ne (args.spoke &&& 255) 4), .i32 0]) :
      VM.Step σ) = _
    rw [comparedTag]
  have combined : step (on afterCompare [.i32 condition, .i32 0]) =
      .next (spokeBranchState inst initial args sp tail memory condition) := by
    change (.next (on (.brIf 0 :: tail) [.i32 (0#32 ||| condition)]) : VM.Step σ) = _
    rw [show (0#32) ||| condition = condition from BitVec.zero_or]
    rfl
  exact prepend rfl (prepend loaded (prepend rfl (prepend rfl (prepend rfl (prepend rfl (prepend rfl
    (prepend rfl (prepend compared (prepend combined atBranch)))))))))

private theorem wrong_spoke_tag_terminates_after_decode
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (inst : VM.Instance)
    (initial : σ) (args : Arguments) (sp : BitVec 32) (tail : List Instr) (memory : MemoryState)
    (status : Memory.loadU 64 8 memory.bytes (sp - 320) 0 = .ok 0)
    (malformed : args.spoke &&& 255 ≠ 4) :
    ∃ final, VM.Terminates (VM.step wasm guestHost limits)
      (afterAccountDecoderState inst initial args sp (spokeGuard ++ tail) memory)
      12 (.error .unreachable) final ∧ final.host = initial := by
  have tagFalse : (args.spoke &&& 255 == 4) = false := beq_eq_false_iff_ne.mpr malformed
  have badTag : Integer.evalRel .ne (args.spoke &&& 255) 4 = 1 := by
    change (BitVec.ofBool (!((args.spoke &&& 255) == 4))).setWidth 32 = 1
    rw [tagFalse]
    rfl
  let base := afterAccountDecoderState inst initial args sp [] memory
  let stopped := {base with frame := {base.frame with code := [.unreachable], labels := []}}
  let step := VM.step wasm guestHost limits
  have escapes : step (spokeBranchState inst initial args sp tail memory 1) = .next stopped := rfl
  refine ⟨stopped, ?_, rfl⟩
  exact replay_to_spoke_branch wasm guestHost limits inst initial args sp tail memory 1 status badTag
    (fun before n => VM.Terminates step before n (.error .unreachable) stopped) 2
    (fun advance trace => .next advance trace) (.next escapes (.done rfl))

private theorem write_and_reload_pause_marker (memory : MemoryState) (scratch : BitVec 32)
    (bounds : Memory.effectiveAddress scratch 0 + 4 ≤ memory.bytes.size) :
    ∃ written, Memory.store memory.bytes scratch 0 4 (4#32) = .ok written ∧
      Memory.loadU 32 4 written scratch 0 = .ok 4 := by
  cases stored : Memory.store memory.bytes scratch 0 4 (4#32) with
  | error trap =>
    cases trap
    have outside := (Memory.store_trap_iff memory.bytes scratch 0 4 (4#32)).mp stored
    exact False.elim (Nat.not_lt_of_ge bounds outside)
  | ok written =>
    have load := Memory.store_load_roundtrip memory.bytes scratch 0 4 (4#32)
    rw [stored, ite_eq_left bounds] at load
    change (Memory.load written scratch 0 4).map BitVec.toNat = .ok 4 at load
    rw [← Memory.loadU_spec written scratch 0 32 4 (by decide)] at load
    change (Memory.loadU 32 4 written scratch 0#32).map BitVec.toNat = .ok 4 at load
    refine ⟨written, rfl, ?_⟩
    cases found : Memory.loadU 32 4 written scratch 0#32 with
    | error trap =>
      rw [found] at load
      contradiction
    | ok bits =>
      rw [found] at load
      exact congrArg Except.ok (BitVec.eq_of_toNat_eq (Except.ok.inj load))

private theorem step_store_pause_marker
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (state : VM.State σ) (memory : MemoryState) (scratch : BitVec 32)
    (written : Memory.LinearMemory) (rest : List Instr)
    (visible : state.inst.memory = some memory)
    (stored : Memory.store memory.bytes scratch 0 4 (4#32) = .ok written) :
    VM.step wasm guestHost limits {state with frame := {state.frame with
      code := .memory (.store .i32 4 2 0) :: rest, stack := [.i32 4, .i32 scratch]}} =
      .next {state with
        inst := {state.inst with memory := some {memory with bytes := written}}
        frame := {state.frame with code := rest, stack := []}} := by
  let op := MemoryOp.store .i32 4 2 0
  have evaluated : Operands.evalMemory op state.inst.memory [.i32 4, .i32 scratch] =
      .ok (some {memory with bytes := written}, []) := by
    rw [visible]
    have transition := Operands.store_step memory scratch 0 .i32 4 2 (4#32) [] (by decide)
    rw [stored] at transition
    exact transition
  let before := {state with frame := {state.frame with
    code := .memory op :: rest, stack := [.i32 4, .i32 scratch]}}
  let execute : Except Trap (VM.Step σ) := do
    let (newMemory, stack) ← Operands.evalMemory op state.inst.memory [.i32 4, .i32 scratch]
    return .next {
      state with
      inst := {state.inst with memory := newMemory}
      frame := {state.frame with code := rest, stack} }
  change (match execute with
    | .error trap => VM.Step.done (.error trap) before
    | .ok next => next) = _
  unfold execute
  rw [evaluated]
  rfl

/-- State at the first instruction of the actual Supply pause helper. Its
    saved caller contains the decoded account ID in local 1. -/
def pauseHelperState (inst : VM.Instance) (initial : σ) (args : Arguments) (sp : BitVec 32)
    (account : BitVec 64) (rest helperBody : List Instr) (memory : MemoryState) : VM.State σ :=
  let caller := afterAccountDecoderState inst initial {args with account} sp rest memory
  {caller with frame := {result := none, code := helperBody}, callers := caller.frame :: caller.callers}

private theorem advances_through_admitted_abi
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : σ) (args : Arguments) (sp : BitVec 32) (account : BitVec 64)
    (memory : MemoryState) (written : Memory.LinearMemory) (tail : List Instr) (pause : Function)
    (defined : wasm.imports.size ≤ pauseIndex) (pauseFound : functionAt wasm pauseIndex = some pause)
    (pauseTyped : VM.functionType wasm pauseIndex = .ok pauseType) (pauseLocals : pause.locals = #[])
    (status : Memory.loadU 64 8 memory.bytes (sp - 320) 0 = .ok 0)
    (accountLoaded : Memory.loadU 64 8 memory.bytes (sp - 320) 8 = .ok account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (markerStored : Memory.store memory.bytes (sp - 320) 0 4 (4#32) = .ok written)
    (markerLoaded : Memory.loadU 32 4 written (sp - 320) 0 = .ok 4) :
    VM.Advances (VM.step wasm guestHost limits)
      (afterAccountDecoderState inst initial args sp
        (spokeGuard ++ preparePause ++ .call pauseIndex :: tail) memory)
      (pauseHelperState inst initial args sp account tail pause.body {memory with bytes := written}) := by
  let step := VM.step wasm guestHost limits
  let scratch := sp - 320
  let afterCall := .call pauseIndex :: tail
  let guardRest := preparePause ++ afterCall
  let base := afterAccountDecoderState inst initial args sp [] memory
  let frameAt := fun words mem code stack =>
    let state := afterAccountDecoderState inst initial words sp code mem
    {state with frame := {state.frame with stack}}
  have comparison : Integer.evalRel .ne (args.spoke &&& 255) 4 = 0 := by rw [spokeTagged]; rfl
  let atGuard := spokeBranchState inst initial args sp guardRest memory 0
  have admitSpoke : step atGuard = .next (frameAt args memory guardRest []) := rfl
  have reachesGuard : VM.Advances step
      (afterAccountDecoderState inst initial args sp (spokeGuard ++ guardRest) memory) atGuard :=
    replay_to_spoke_branch wasm guestHost limits inst initial args sp guardRest memory 0 status comparison
      (fun before _ => VM.Advances step before atGuard) 0
      (fun advance trace => .next advance trace) .refl
  let decodedArgs := {args with account}
  let updated := {memory with bytes := written}
  let afterAssets := .brIf 0 :: afterCall
  let assetsTest := .numeric (.rel .i64 .ne) :: afterAssets
  let checkAssets := [.localGet 3, .const (.i64 255), .numeric (.bin .i64 .and),
    .const (.i64 75)] ++ assetsTest
  let dropMarker := .drop :: checkAssets
  let readMarker := .memory (.load .i32 4 false 2 0) :: dropMarker
  let storeTail := .localGet 4 :: readMarker
  let putMarker := .memory (.store .i32 4 2 0) :: storeTail
  let writeMarker := .localGet 4 :: .const (.i32 4) :: putMarker
  let readTail := .localSet 1 :: writeMarker
  have foundAccount : step (frameAt args memory (.memory (.load .i64 8 false 3 8) :: readTail)
      [.i32 scratch]) = .next (frameAt args memory readTail [.i64 account]) :=
    ReceiptSubtraction.step_load_i64 wasm guestHost limits base memory scratch 8 account [] readTail
      rfl accountLoaded
  have setAccount : step (frameAt args memory readTail [.i64 account]) =
      .next (frameAt decodedArgs memory writeMarker []) := rfl
  have wroteMarker : step (frameAt decodedArgs memory putMarker [.i32 4, .i32 scratch]) =
      .next (frameAt decodedArgs updated storeTail []) :=
    step_store_pause_marker wasm guestHost limits (frameAt decodedArgs memory [] []) memory
      scratch written storeTail rfl markerStored
  have loadedMarker : step (frameAt decodedArgs updated readMarker [.i32 scratch]) =
      .next (frameAt decodedArgs updated dropMarker [.i32 4]) :=
    ReceiptSubtraction.step_load_i32 wasm guestHost limits (frameAt decodedArgs updated [] [])
      updated scratch 0 4 2 4 [] dropMarker (by decide) rfl markerLoaded
  have assetComparison : Integer.evalRel .ne (args.assets &&& 255) 75 = 0 := by rw [assetsTagged]; rfl
  have tested : step (frameAt decodedArgs updated assetsTest [.i64 75, .i64 (args.assets &&& 255)]) =
      .next (frameAt decodedArgs updated afterAssets [.i32 0]) := by
    change (.next (frameAt decodedArgs updated afterAssets
      [.i32 (Integer.evalRel .ne (args.assets &&& 255) 75)]) : VM.Step σ) = _
    rw [assetComparison]
  let pending := frameAt decodedArgs updated afterCall []
  have opened : step pending = .next (pauseHelperState inst initial args sp account tail pause.body updated) := by
    have called := VM.call_defined_step wasm guestHost limits pending tail pauseIndex pauseType pause
      defined pauseFound pauseTyped
    simpa [step, pending, frameAt, afterCall, pauseHelperState, afterAccountDecoderState, active,
      pauseType, pauseLocals] using called
  have admitted : VM.Advances step (frameAt args memory guardRest [])
      (pauseHelperState inst initial args sp account tail pause.body updated) :=
    .next rfl (.next foundAccount (.next setAccount (.next rfl (.next rfl (.next wroteMarker
      (.next rfl (.next loadedMarker (.next rfl (.next rfl (.next rfl (.next rfl (.next rfl
      (.next tested (.next rfl (.next opened .refl)))))))))))))))
  simpa only [guardRest, afterCall, List.append_assoc] using reachesGuard.trans (.next admitSpoke admitted)

private theorem terminates_out_of_fuel
    {wasm : Module} {guestHost : VM.Host σ} {limits : VM.LimitsConfig}
    (trace : VM.Terminates (VM.step wasm guestHost limits) start count result final)
    (short : fuel < count) :
    (VM.run wasm guestHost limits fuel start).1 = .error .outOfFuel := by
  induction trace generalizing fuel with
  | done terminal =>
    cases fuel with
    | zero => rfl
    | succ fuel => omega
  | next advance rest ih =>
    cases fuel with
    | zero => rfl
    | succ fuel =>
      rw [VM.run, advance]
      exact ih (by omega)

open SorobanLean.Host in
/-- The two supported account ID encodings accepted by the released helper. -/
inductive DecodableAccountId (wasm : Module) (objects : GuestObjects.Table)
    (wire : BitVec 64) : Prop where
  | inline (checked : inlineChecked wasm = true) (tagged : Integer.wrapI64 wire &&& 255 = 6)
  | object (account : BitVec 64) (checked : objectChecked wasm = true)
      (tagged : SorobanLean.Host.Value.rawTag wire = 64)
      (readValue : GuestObjects.readU64 objects wire = .ok account)

open SorobanLean.Host in
/-- The numeric value represented by an admitted inline word or a U64 object
    in the invocation-local table. -/
def AccountIdValue (objects : GuestObjects.Table) (wire account : BitVec 64) : Prop :=
  (Integer.wrapI64 wire &&& 255 = 6 ∧ account = wire >>> 8) ∨
  (SorobanLean.Host.Value.rawTag wire = 64 ∧ GuestObjects.readU64 objects wire = .ok account)

open SorobanLean.Host in
private theorem decodes_account_at_checked_tail
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : GuestLedger.State)
    (args : Arguments) (sp : BitVec 32) (memory : MemoryState)
    (abi : EntryShape wasm entry fn decoder stack rest)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (decodable : DecodableAccountId wasm initial.objects args.account)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size) :
    let callback := LinkedLedger.contractFrameHost protocol wasm ctx runChild
    ∃ account flagBytes valueBytes,
      AccountIdValue initial.objects args.account account ∧
      Memory.store memory.bytes (sp - 320) 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes (sp - 320) 8 8 account = .ok valueBytes ∧
      VM.Advances (VM.step wasm callback limits) (entryState inst initial args rest)
        (afterAccountDecoderState inst initial args sp rest {memory with bytes := valueBytes}) := by
  intro callback
  cases decodable with
  | inline checked tagged =>
    obtain ⟨flagBytes, valueBytes, flagged, saved, advanced⟩ :=
      decodes_inline_at_checked_tail wasm callback limits inst initial args sp memory abi
        checked stackValue localsRoom callerTagged tagged visible bounds
    exact ⟨args.account >>> 8, flagBytes, valueBytes, .inl ⟨tagged, rfl⟩, flagged, saved, advanced⟩
  | object account checked tagged readValue =>
    obtain ⟨flagBytes, valueBytes, flagged, saved, advanced⟩ :=
      decodes_object_at_checked_tail protocol wasm ctx runChild limits inst initial args sp memory
        account abi checked stackValue localsRoom callerTagged tagged readValue visible bounds
    exact ⟨account, flagBytes, valueBytes, .inr ⟨tagged, readValue⟩, flagged, saved, advanced⟩

def pauseHelperBody (wasm : Module) : Option (List Instr) :=
  (functionAt wasm pauseIndex).map (·.body)

open SorobanLean.Host in
/-- The released Supply export reaches its actual pause helper after
    accepting the decoder result and the spoke and vector tags. The saved
    caller has the exact decoded account in local 1, and the ledger is
    unchanged at this boundary. -/
theorem loaded_supply_enters_pause_helper {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerSupplyEntryChecked artifact.core = true)
    (pauseChecked : controllerSupplyPauseEntryChecked artifact.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : GuestLedger.State)
    (args : Arguments) (sp : BitVec 32) (fuel : Nat) (memory : MemoryState)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (decodable : DecodableAccountId artifact.core initial.objects args.account)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75) :
    let callback := LinkedLedger.contractFrameHost protocol artifact.core ctx runChild
    ∃ rest tail body account flagBytes valueBytes written,
      afterSupplyAuthorization artifact.core = some tail ∧
      pauseHelperBody artifact.core = some body ∧
      AccountIdValue initial.objects args.account account ∧
      VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits =
        (let (result, updated) := VM.run artifact.core callback limits fuel (entryState inst initial args rest)
         (result, updated.host)) ∧
      Memory.store memory.bytes (sp - 320) 0 8 (0#64) = .ok flagBytes ∧
      Memory.store flagBytes (sp - 320) 8 8 account = .ok valueBytes ∧
      Memory.store valueBytes (sp - 320) 0 4 (4#32) = .ok written ∧
      VM.Advances (VM.step artifact.core callback limits) (entryState inst initial args rest)
        (pauseHelperState inst initial args sp account (postPauseAuthorizationPrefix ++ tail)
      body {memory with bytes := written}) := by
  intro callback
  obtain ⟨_, _, _, _, rest, abi⟩ := entry_shape entryChecked
  obtain ⟨tail, pause, continuation, defined, found, typed, empty⟩ := exact_pause_entry abi pauseChecked
  obtain ⟨account, flagBytes, valueBytes, accountValue, flagged, saved, decoded⟩ :=
    decodes_account_at_checked_tail protocol artifact.core ctx runChild limits inst initial args sp memory
      abi stackValue localsRoom callerTagged decodable visible bounds
  let scratch := sp - 320
  let decodedMemory := {memory with bytes := valueBytes}
  have status := load_successful_account_status memory.bytes flagBytes valueBytes scratch account bounds flagged saved
  have flagSize : flagBytes.size = memory.bytes.size := (Memory.store_spec flagged).1
  have valueSize : valueBytes.size = flagBytes.size := (Memory.store_spec saved).1
  have accountFits : Memory.effectiveAddress scratch 8 + 8 ≤ flagBytes.size := by
    rw [flagSize]
    exact bounds
  have accountLoaded := ReceiptSubtraction.load_matches_store scratch 8 account accountFits saved
  have markerFits : Memory.effectiveAddress scratch 0 + 4 ≤ decodedMemory.bytes.size := by
    change (sp - 320).toNat + 0 + 4 ≤ valueBytes.size
    rw [valueSize, flagSize]
    omega
  obtain ⟨written, markerStored, markerLoaded⟩ := write_and_reload_pause_marker decodedMemory scratch markerFits
  have entersPause := advances_through_admitted_abi artifact.core callback limits inst initial args sp account
    decodedMemory written (postPauseAuthorizationPrefix ++ tail) pause defined found typed empty status accountLoaded
    spokeTagged assetsTagged markerStored markerLoaded
  have helperBody : pauseHelperBody artifact.core = some pause.body := by
    simp [pauseHelperBody, found]
  rw [← continuation] at entersPause
  exact ⟨rest, tail, pause.body, account, flagBytes, valueBytes, written,
    after_supply_authorization_of_shape abi continuation, helperBody, accountValue,
    run_export_root _ _ _ _ _ _ fuel localsRoom abi, flagged, saved, markerStored, decoded.trans entersPause⟩

open SorobanLean.Host in
/-- Starting at the checked public Supply entry with a decodable account,
    the released spoke wire guard traps at `unreachable` before pause or
    authorization. The same checked export body supplies the decoder return
    address and the guard. The result exposes the exact terminal trace and
    the evaluator's fuel boundary for the chosen Host callback. -/
theorem loaded_supply_rejects_malformed_spoke {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (entryChecked : controllerSupplyEntryChecked artifact.core = true)
    (spokeChecked : controllerSupplySpokeGuardChecked artifact.core = true)
    (ctx : GuestLedger.Context) (runChild : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (inst : VM.Instance) (initial : GuestLedger.State)
    (args : Arguments) (sp : BitVec 32) (memory : MemoryState)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (decodable : DecodableAccountId artifact.core initial.objects args.account)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size)
    (malformed : args.spoke &&& 255 ≠ 4) :
    let callback := LinkedLedger.contractFrameHost protocol artifact.core ctx runChild
    ∃ rest steps final,
      VM.Terminates (VM.step artifact.core callback limits) (entryState inst initial args rest)
        steps (.error .unreachable) final ∧ final.host = initial ∧
      ∀ fuel, (VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits).1 =
        if steps ≤ fuel then .error .unreachable else .error .outOfFuel := by
  intro callback
  obtain ⟨_, _, _, _, rest, abi⟩ := entry_shape entryChecked
  obtain ⟨tail, guardShape⟩ := exact_spoke_guard abi spokeChecked
  obtain ⟨account, flagBytes, valueBytes, _, flagged, saved, prefixTrace⟩ :=
    decodes_account_at_checked_tail protocol artifact.core ctx runChild limits inst initial args sp memory
      abi stackValue localsRoom callerTagged decodable visible bounds
  let resultMemory := {memory with bytes := valueBytes}
  have status := load_successful_account_status memory.bytes flagBytes valueBytes
    (sp - 320) account bounds flagged saved
  obtain ⟨final, rejected, preserved⟩ := wrong_spoke_tag_terminates_after_decode
    artifact.core callback limits inst initial args sp tail resultMemory status malformed
  rw [← guardShape] at rejected
  obtain ⟨steps, terminal⟩ := prefixTrace.thenTerminates rejected
  refine ⟨rest, steps, final, terminal, preserved, fun fuel => ?_⟩
  rw [run_export_root _ _ _ _ _ _ fuel localsRoom abi]
  by_cases enough : steps ≤ fuel
  · rw [terminal.run_eq enough]
    simp [enough]
  · have shortage := terminates_out_of_fuel terminal (Nat.lt_of_not_ge enough)
    simpa [enough] using shortage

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

open SorobanLean.Host in
/-- The public linked Supply invocation with a malformed spoke tag rolls back.
    If execution has enough fuel to reach the guard, the exact error is the
    Host's Wasm invalid-action error. A shorter budget yields fuel exhaustion. -/
theorem linked_supply_rejects_malformed_spoke
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel maxChildDepth : Nat) (ledger : GuestLedger.LedgerState)
    (request : GuestLedger.Request) (artifact : LinkedLedger.Artifact protocol)
    (initial : GuestLedger.State) (args : Arguments) (inst : VM.Instance)
    (sp : BitVec 32) (memory : MemoryState)
    (name : request.functionName = "supply")
    (entryChecked : controllerSupplyEntryChecked artifact.loaded.core = true)
    (spokeChecked : controllerSupplySpokeGuardChecked artifact.loaded.core = true)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic =
      .ok (args.words, initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok inst)
    (checkedAbi : LinkedLedger.checkExport artifact.loaded.core request.functionName args.words.size = .ok ())
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : DecodableAccountId artifact.loaded.core initial.objects args.account)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size)
    (malformed : args.spoke &&& 255 ≠ 4) :
    ∃ steps,
      let trap : Trap := if steps ≤ fuel then .hostError 1 6 else .outOfFuel
      LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error trap ∧
      Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
        (.error trap, ledger) := by
  let runChild := LinkedLedger.runChild registry ctx fuel maxChildDepth
  obtain ⟨_, steps, _, _, _, evaluate⟩ := loaded_supply_rejects_malformed_spoke artifact.loaded
    entryChecked spokeChecked ctx runChild {} inst initial args sp memory stackValue (by decide)
    callerTagged decodable visible bounds malformed
  have validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok "supply".toUTF8 := by
    rw [name]
    rfl
  have publicName : request.functionName.startsWith "__" = false := by
    rw [name, String.startsWith_string_eq_false_iff]
    decide
  have invoked := LinkedLedger.runExport_resolvedWasm registry ctx fuel maxChildDepth ledger
    request artifact args.words initial inst "supply".toUTF8 validName publicName prepared resolved linked
    instantiated checkedAbi
  dsimp only at invoked
  rw [name] at invoked
  let callback := LinkedLedger.contractFrameHost protocol artifact.loaded.core ctx runChild
  let execution := VM.runExportOnInstance artifact.loaded.core inst callback initial "supply" args.words fuel
  change _ = (execution.1.mapError LinkedLedger.vmTrap).bind
    (fun returned => GuestLedger.finishInvocation returned execution.2) at invoked
  have result : execution.1 = if steps ≤ fuel then .error .unreachable else .error .outOfFuel :=
    evaluate fuel
  rw [result] at invoked
  let trap : Trap := if steps ≤ fuel then .hostError 1 6 else .outOfFuel
  have failed : LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error trap := by
    by_cases enough : steps ≤ fuel <;>
      simpa [enough, trap, LinkedLedger.vmTrap, Except.mapError, Except.bind] using invoked
  exact ⟨steps, failed, Transaction.step_error _ _ _ trap failed⟩

end LendingSupply.SupplyExport

#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_enters_account_decoder
#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_rejects_caller_tag
#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_rejects_caller_tag_with_fuel
#audit_soroban_theorem LendingSupply.SupplyExport.linked_supply_rejects_caller_tag

#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_decodes_inline_account
#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_decodes_object_account

#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_rejects_malformed_spoke
#audit_soroban_theorem LendingSupply.SupplyExport.linked_supply_rejects_malformed_spoke

#audit_soroban_theorem LendingSupply.SupplyExport.loaded_supply_enters_pause_helper
