import SupplyExport
import ContractError

namespace LendingSupply.SupplyAggregation

open SorobanLean.Wasm
open SorobanLean.Host

private def aggregationIndex : Nat := 181
private def guardIndex : Nat := 81
private def lenIndex : Nat := 5
private def aggregationType : FuncType := ⟨#[.i64], some .i64⟩
private def guardType : FuncType := ⟨#[.i64], none⟩
private def lenImport : Import := ⟨"v", "3", 0⟩
private def localsDecl : Array (Nat × ValType) := #[(3, .i32), (8, .i64)]

private def aggregationCall : List Instr := [.localGet 3, .call aggregationIndex]
private def batchEntry : List Instr :=
  [.globalGet 0, .const (.i32 112), .numeric (.bin .i32 .sub), .localTee 1, .globalSet 0,
    .localGet 0, .call guardIndex]
private def lengthCode : List Instr :=
  [.localGet 0, .call lenIndex, .const (.i64 4294967296), .numeric (.rel .i64 .geU)]
private def rejectEmpty : List Instr := ContractError.rejectCode ContractError.controllerSite 19000 16

private def guardResultChecked : List Instr → Bool
  | .ite none [.ret] [] :: rest => ContractError.rejectCodeChecked ContractError.controllerSite 19000 16 rest
  | _ => false

private def guardCodeChecked (body : List Instr) : Bool :=
  ReceiptSubtraction.checksPrefix lengthCode body && guardResultChecked (body.drop lengthCode.length)

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  wasm.functions[index - wasm.imports.size]?

/-- The actual f181 instructions immediately after the nonempty guard. -/
def nonemptyContinuation (wasm : Module) : Option (List Instr) := do
  guard (wasm.imports.size ≤ aggregationIndex)
  let fn ← functionAt wasm aggregationIndex
  return fn.body.drop batchEntry.length

private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0)

/-- Check the released post-authorization call and the actual nonempty-vector
    guard through the Soroban vector-length import. -/
def controllerSupplyAggregationChecked (wasm : Module) : Bool :=
  SupplyExport.controllerSupplyEntryChecked wasm &&
  (SupplyExport.afterSupplyAuthorization wasm).any (ReceiptSubtraction.checksPrefix aggregationCall) &&
  decide (wasm.imports.size ≤ aggregationIndex ∧
    (VM.functionType wasm aggregationIndex).toOption = some aggregationType ∧
    wasm.imports.size ≤ guardIndex ∧ (VM.functionType wasm guardIndex).toOption = some guardType ∧
    lenIndex < wasm.imports.size ∧ wasm.imports[lenIndex]? = some lenImport ∧
    (VM.functionType wasm lenIndex).toOption = some aggregationType) &&
  (functionAt wasm aggregationIndex).any (fun fn =>
    fn.locals == localsDecl && ReceiptSubtraction.checksPrefix (batchEntry ++ [.call 7]) fn.body) &&
  (functionAt wasm guardIndex).any (fun fn => fn.locals.isEmpty && guardCodeChecked fn.body) &&
  memoryExported wasm

private theorem type_of_option {wasm : Module} {index : Nat} {type : FuncType}
    (found : (VM.functionType wasm index).toOption = some type) :
    VM.functionType wasm index = .ok type := by
  cases actual : VM.functionType wasm index <;> simp_all [Except.toOption]

private def lengthDecision : List Instr := .ite none [.ret] [] :: rejectEmpty

private theorem checked_guard_code {body : List Instr} (checked : guardCodeChecked body = true) :
    body = lengthCode ++ lengthDecision := by
  obtain ⟨start, stop⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨rest, rfl⟩ := ReceiptSubtraction.checked_has_prefix start
  change guardResultChecked rest = true at stop
  unfold guardResultChecked at stop
  split at stop
  · rw [ContractError.checked_reject_code stop]
    rfl
  · contradiction

private structure CheckedPath (wasm : Module) (aggregation guard : Function) (decl : Global)
    (publicRest aggregationRest : List Instr) : Prop where
  afterAuthorization : SupplyExport.afterSupplyAuthorization wasm = some (aggregationCall ++ publicRest)
  aggregatorDefined : wasm.imports.size ≤ aggregationIndex
  aggregatorTyped : VM.functionType wasm aggregationIndex = .ok aggregationType
  aggregatorFound : functionAt wasm aggregationIndex = some aggregation
  aggregatorLocals : aggregation.locals = localsDecl
  aggregatorBody : aggregation.body = batchEntry ++ .call 7 :: aggregationRest
  guardDefined : wasm.imports.size ≤ guardIndex
  guardTyped : VM.functionType wasm guardIndex = .ok guardType
  guardFound : functionAt wasm guardIndex = some guard
  guardLocals : guard.locals = #[]
  guardBody : guard.body = lengthCode ++ lengthDecision
  lenImported : lenIndex < wasm.imports.size
  lenFound : wasm.imports[lenIndex]? = some lenImport
  lenTyped : VM.functionType wasm lenIndex = .ok aggregationType
  stackDecl : wasm.globals[0]? = some decl
  stackMutable : decl.mutable = true
  stackTyped : decl.init.type = .i32
  visibleMemory : memoryExported wasm = true

private theorem checked_path {wasm : Module} (checked : controllerSupplyAggregationChecked wasm = true) :
    ∃ aggregation guard decl publicRest aggregationRest, CheckedPath wasm aggregation guard decl publicRest aggregationRest := by
  simp only [controllerSupplyAggregationChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨⟨⟨⟨entry, site⟩, abi⟩, aggregatorCode⟩, guardCode⟩, visible⟩ := checked
  obtain ⟨aggDefined, aggType, guardDefined, guardTypeMatch, isImport, importFound, importType⟩ := of_decide_eq_true abi
  obtain ⟨decl, declFound, mutable, stackType⟩ := SupplyExport.checked_supply_stack_global entry
  cases continuation : SupplyExport.afterSupplyAuthorization wasm with
  | none => simp [continuation] at site
  | some code =>
    have prefixChecked : ReceiptSubtraction.checksPrefix aggregationCall code = true := by simpa [continuation] using site
    obtain ⟨publicRest, rfl⟩ := ReceiptSubtraction.checked_has_prefix prefixChecked
    cases aggFound : functionAt wasm aggregationIndex with
    | none => simp [aggFound] at aggregatorCode
    | some aggregation =>
      have matched : aggregation.locals = localsDecl ∧
          ReceiptSubtraction.checksPrefix (batchEntry ++ [.call 7]) aggregation.body = true := by
        simpa [aggFound, Bool.and_eq_true] using aggregatorCode
      obtain ⟨aggRest, body⟩ := ReceiptSubtraction.checked_has_prefix matched.2
      have shaped : aggregation.body = batchEntry ++ .call 7 :: aggRest := by
        simpa only [List.append_assoc, List.cons_append, List.nil_append] using body
      cases guardFound : functionAt wasm guardIndex with
      | none => simp [guardFound] at guardCode
      | some guard =>
        have guardShape : guard.locals = #[] ∧ guardCodeChecked guard.body = true := by
          simpa [guardFound, Bool.and_eq_true, Array.isEmpty_iff] using guardCode
        exact ⟨aggregation, guard, decl, publicRest, aggRest, continuation, aggDefined,
          type_of_option aggType, aggFound, matched.1, shaped, guardDefined, type_of_option guardTypeMatch,
          guardFound, guardShape.1, checked_guard_code guardShape.2, isImport, importFound,
          type_of_option importType, declFound, mutable, stackType, visible⟩

private def aggregationLocals (wire : BitVec 64) (scratch : BitVec 32) : Array SorobanLean.Wasm.Value :=
  #[.i64 wire, .i32 scratch, .i32 0, .i32 0] ++ Array.replicate 8 (.i64 0)

private def aggregationFrame (wire : BitVec 64) (scratch : BitVec 32) (code : List Instr)
    (stack : List SorobanLean.Wasm.Value := []) : VM.Frame :=
  {result := some .i64, locals := aggregationLocals wire scratch, code, stack}

private def guardFrame (wire : BitVec 64) (code : List Instr)
    (stack : List SorobanLean.Wasm.Value := []) (labels : List VM.Label := []) : VM.Frame :=
  {result := none, locals := #[.i64 wire], code, stack, labels}

private def reserve (inst : VM.Instance) (scratch : BitVec 32) : VM.Instance :=
  {inst with globals := inst.globals.setIfInBounds 0 (.i32 scratch)}

private def afterAuthorizationState (state : VM.State σ) (rest : List Instr) : VM.State σ :=
  {state with frame := {state.frame with code := aggregationCall ++ rest}}

def aggregationState (state : VM.State σ) (wire : BitVec 64) (scratch : BitVec 32)
    (publicRest aggregationCode : List Instr) : VM.State σ :=
  { state with
    inst := reserve state.inst scratch
    frame := aggregationFrame wire scratch aggregationCode
    callers := {state.frame with code := publicRest} :: state.callers }

theorem aggregation_stack_pointer (state : VM.State σ) (wire : BitVec 64) (scratch : BitVec 32)
    (publicRest aggregationCode : List Instr) (sp : BitVec 32)
    (present : state.inst.globals[0]? = some (.i32 sp)) :
    (aggregationState state wire scratch publicRest aggregationCode).inst.globals[0]? = some (.i32 scratch) :=
  Array.getElem?_setIfInBounds_self_of_lt (Array.getElem?_eq_some_iff.mp present).1

/-- At the actual released f420 continuation following successful caller auth,
    the physical local at index three is passed unchanged to f181 and f81. -/
private theorem enters_batch_guard
    (wasm : Module) (guestHost : VM.Host σ) (limits : VM.LimitsConfig) (state : VM.State σ)
    (wire : BitVec 64) (sp : BitVec 32) {guard : Function}
    (path : CheckedPath wasm aggregation guard decl publicRest aggregationRest)
    (assets : state.frame.locals[3]? = some (.i64 wire))
    (empty : state.frame.stack = []) (globalValue : state.inst.globals[0]? = some (.i32 sp))
    (capacity : 12 ≤ limits.locals) :
    let afterGuard := aggregationState state wire (sp - 112) publicRest (.call 7 :: aggregationRest)
    VM.Advances (VM.step wasm guestHost limits) (afterAuthorizationState state publicRest)
      { afterGuard with
        frame := guardFrame wire (lengthCode ++ lengthDecision)
        callers := afterGuard.frame :: afterGuard.callers } := by
  intro afterGuard
  let step := VM.step wasm guestHost limits
  let scratch := sp - 112
  let atCall := {state with frame := {state.frame with code := .call aggregationIndex :: publicRest, stack := [.i64 wire]}}
  let entered := { state with
    frame := aggregationFrame wire 0 (batchEntry ++ Instr.call 7 :: aggregationRest)
    callers := {state.frame with code := publicRest} :: state.callers }
  have pushed : step (afterAuthorizationState state publicRest) = .next atCall := by
    simpa [step, afterAuthorizationState, aggregationCall, atCall, assets, empty] using
      VM.local_get_step wasm guestHost limits state (.call aggregationIndex :: publicRest) 3
  have called : step atCall = .next entered := by
    have advance := VM.call_defined_step wasm guestHost limits atCall publicRest aggregationIndex aggregationType
      aggregation path.aggregatorDefined path.aggregatorFound path.aggregatorTyped
    have enough : ¬ limits.locals < 12 := Nat.not_lt.mpr capacity
    rw [path.aggregatorLocals, path.aggregatorBody] at advance
    have count : localsDecl.foldl (fun n (length, _) => n + length) 1 = 12 := rfl
    have zeroed : localsDecl.foldl (fun acc (length, kind) =>
        acc ++ Array.replicate length kind.zero) #[SorobanLean.Wasm.Value.i64 wire] =
        aggregationLocals wire 0 := rfl
    simpa [step, atCall, entered, aggregationType, aggregationFrame, empty, SorobanLean.Wasm.Value.type,
      count, zeroed, enough] using advance
  let reserveTail := .localGet 0 :: .call guardIndex :: .call 7 :: aggregationRest
  let afterTee := {entered with frame := aggregationFrame wire scratch (.globalSet 0 :: reserveTail) [.i32 scratch]}
  let afterSet := {afterGuard with frame := aggregationFrame wire scratch reserveTail}
  let subtractStack := .const (.i32 112) :: .numeric (.bin .i32 .sub) ::
    .localTee 1 :: .globalSet 0 :: reserveTail
  have gotStack : step entered =
      .next {entered with frame := aggregationFrame wire 0 subtractStack [.i32 sp]} := by
    simpa [step, entered, aggregationFrame, batchEntry, reserveTail, subtractStack, globalValue] using
      VM.global_get_step wasm guestHost limits entered subtractStack 0
  have setStack : step afterTee = .next afterSet := by
    have update := VM.global_set_step wasm guestHost limits afterTee reserveTail 0
    have typed : decl.init.type = (SorobanLean.Wasm.Value.i32 scratch).type := path.stackTyped
    simpa [step, afterTee, afterSet, entered, afterGuard, aggregationState, aggregationFrame,
      path.stackDecl, path.stackMutable, typed, reserve, scratch] using update
  let callGuardFrame := aggregationFrame wire scratch (.call guardIndex :: .call 7 :: aggregationRest) [.i64 wire]
  let atGuard := {afterGuard with frame := callGuardFrame}
  have calledGuard : step atGuard =
      .next { afterGuard with
        frame := guardFrame wire (lengthCode ++ lengthDecision)
        callers := afterGuard.frame :: afterGuard.callers } := by
    have advance := VM.call_defined_step wasm guestHost limits atGuard (.call 7 :: aggregationRest)
      guardIndex guardType guard path.guardDefined path.guardFound path.guardTyped
    have enough : ¬ limits.locals < 1 := by omega
    simpa [step, atGuard, callGuardFrame, afterGuard, aggregationState, aggregationFrame, guardFrame,
      guardType, path.guardLocals, path.guardBody, SorobanLean.Wasm.Value.type, enough, scratch] using advance
  exact .next pushed (.next called (.next gotStack (.next rfl (.next rfl (.next rfl
    (.next setStack (.next rfl (.next calledGuard .refl))))))))

theorem length_reply
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (state : GuestLedger.State) (memory : Option MemoryState) (wire : BitVec 64)
    (entries : List GuestObjects.VectorEntry)
    (exported : memoryExported wasm = true)
    (decoded : GuestObjects.vectorEntries state.objects wire = .ok entries) (fits : entries.length < 2^32) :
    LinkedLedger.contractFrameHost protocol wasm ctx nested lenImport #[.i64 wire] memory state =
      ⟨.ok (some (.i64 (SorobanLean.Host.Value.fromU32 (BitVec.ofNat 32 entries.length)))), memory, state⟩ := by
  have notAuth : state.signedAuthorization.bind (fun _ =>
      GuestAuth.decodeRequest state.objects lenImport #[.i64 wire]) = none := by
    cases state.signedAuthorization <;> rfl
  rw [LinkedLedger.contractFrameHost_ledger protocol wasm ctx nested lenImport #[.i64 wire] memory state
    exported rfl rfl (Or.inl (by change "v" ≠ "l"; decide)) rfl notAuth]
  have routed : GuestLedger.route lenImport = some .vector := rfl
  have count : VectorModel.len entries = .ok entries.length := (VectorModel.len_spec _ _).mpr ⟨fits, rfl⟩
  have result : GuestVector.invoke lenImport #[.i64 wire] memory state.objects =
      ⟨.ok (some (.i64 (SorobanLean.Host.Value.fromU32 (BitVec.ofNat 32 entries.length)))), memory, state.objects⟩ := by
    let lengthResult : Except Trap (BitVec 64 × GuestObjects.Table × Option MemoryState) := do
      let vector ← GuestObjects.vectorEntries state.objects wire
      let count ← (VectorModel.len vector).mapError GuestVector.errorTrap
      return (SorobanLean.Host.Value.fromU32 (BitVec.ofNat 32 count), state.objects, memory)
    change (match lengthResult with
      | .error error => (⟨.error error, memory, state.objects⟩ : VM.HostReply GuestObjects.Table)
      | .ok (wire, objects, visible) => ⟨.ok (some (.i64 wire)), visible, objects⟩) = _
    simp [lengthResult, decoded, count, Bind.bind, Except.bind, Pure.pure, Except.pure, Except.mapError]
  simp only [GuestLedger.invoke, routed, result]

private def guardState (afterGuard : VM.State σ) (wire : BitVec 64) (code : List Instr)
    (stack : List SorobanLean.Wasm.Value := []) (labels : List VM.Label := []) : VM.State σ :=
  {afterGuard with frame := guardFrame wire code stack labels, callers := afterGuard.frame :: afterGuard.callers}

private def vectorCountWord (entries : List GuestObjects.VectorEntry) : BitVec 64 :=
  SorobanLean.Host.Value.fromU32 (BitVec.ofNat 32 entries.length)

private def lengthTest (entries : List GuestObjects.VectorEntry) : BitVec 32 :=
  Integer.evalRel .geU (vectorCountWord entries) 4294967296

private theorem reaches_batch_decision
    (protocol : UInt32) (wasm : Module) (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (wire : BitVec 64) (sp : BitVec 32) (entries : List GuestObjects.VectorEntry)
    {guard : Function} (path : CheckedPath wasm aggregation guard decl publicRest aggregationRest)
    (atContinuation : SupplyExport.afterSupplyAuthorization wasm = some state.frame.code)
    (assets : state.frame.locals[3]? = some (.i64 wire))
    (empty : state.frame.stack = []) (stackValue : state.inst.globals[0]? = some (.i32 sp))
    (capacity : 12 ≤ limits.locals)
    (decoded : GuestObjects.vectorEntries state.host.objects wire = .ok entries) (fits : entries.length < 2^32) :
    let guestHost := LinkedLedger.contractFrameHost protocol wasm ctx nested
    let resumed := aggregationState state wire (sp - 112) publicRest (.call 7 :: aggregationRest)
    VM.Advances (VM.step wasm guestHost limits) state
      (guardState resumed wire lengthDecision [.i32 (lengthTest entries)]) := by
  intro guestHost resumed
  let step := VM.step wasm guestHost limits
  have entered := enters_batch_guard wasm guestHost limits state wire sp path assets empty stackValue capacity
  have original := Option.some.inj (atContinuation.symm.trans path.afterAuthorization)
  have exactStart : afterAuthorizationState state publicRest = state := by
    simp [afterAuthorizationState, ← original]
  rw [exactStart] at entered
  let afterImport := .const (.i64 4294967296) :: .numeric (.rel .i64 .geU) :: lengthDecision
  let atLen := guardState resumed wire (.call lenIndex :: afterImport) [.i64 wire]
  have gotLength : step atLen =
      .next (guardState resumed wire afterImport [.i64 (vectorCountWord entries)]) := by
    have called := VM.call_import_step wasm guestHost limits atLen afterImport lenIndex aggregationType lenImport
      path.lenImported path.lenFound path.lenTyped
    have replied := length_reply protocol wasm ctx nested state.host state.inst.memory wire entries
      path.visibleMemory decoded fits
    simpa [step, atLen, guardState, guardFrame, guestHost, resumed, aggregationState, reserve,
      aggregationType, SorobanLean.Wasm.Value.type, vectorCountWord, replied] using called
  exact entered.trans (.next rfl (.next gotLength (.next rfl (.next rfl .refl))))

private theorem count_test_accepts (entries : List GuestObjects.VectorEntry)
    (fits : entries.length < 2^32) (nonempty : 0 < entries.length) :
    lengthTest entries = 1 := by
  have count : (vectorCountWord entries).toNat = entries.length * 2^32 + 4 := by
    rw [vectorCountWord, SorobanLean.Host.Value.fromU32_nat]
    change entries.length % 2^32 * 2^32 + 4 = _
    rw [Nat.mod_eq_of_lt fits]
  have accepted : (4294967296 : BitVec 64).ule (vectorCountWord entries) := by
    apply BitVec.ule_iff_toNat_le.mpr
    rw [count]
    change 2^32 ≤ entries.length * 2^32 + 4
    omega
  change (BitVec.ofBool ((4294967296 : BitVec 64).ule (vectorCountWord entries))).setWidth 32 = 1
  rw [accepted]
  rfl

/-- Starting at the exact released Supply continuation after caller
    authorization returns, the original assets word in local 3 reaches f181
    and its f81 batch guard. The linked Host measures the actual vector. A
    nonempty vector returns to f181 before allocating the aggregation map. -/
theorem loaded_supply_nonempty_batch_reaches_checked_aggregation {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSupplyAggregationChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : BitVec 64) (sp : BitVec 32)
    (entries : List GuestObjects.VectorEntry)
    (atContinuation : SupplyExport.afterSupplyAuthorization artifact.core = some state.frame.code)
    (assets : state.frame.locals[3]? = some (.i64 wire))
    (empty : state.frame.stack = []) (stackValue : state.inst.globals[0]? = some (.i32 sp))
    (capacity : 12 ≤ limits.locals)
    (decoded : GuestObjects.vectorEntries state.host.objects wire = .ok entries)
    (fits : entries.length < 2^32) (nonempty : 0 < entries.length) :
    let guestHost := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    ∃ publicRest aggregationRest,
      nonemptyContinuation artifact.core = some (.call 7 :: aggregationRest) ∧
      state.frame.code = aggregationCall ++ publicRest ∧
      VM.Advances (VM.step artifact.core guestHost limits) state
        (aggregationState state wire (sp - 112) publicRest (.call 7 :: aggregationRest)) := by
  intro guestHost
  obtain ⟨_, _, _, publicRest, aggregationRest, path⟩ := checked_path checked
  have reaches := reaches_batch_decision protocol artifact.core ctx nested limits state wire sp entries
    path atContinuation assets empty stackValue capacity decoded fits
  dsimp only at reaches
  rw [count_test_accepts entries fits nonempty] at reaches
  let resumed := aggregationState state wire (sp - 112) publicRest (.call 7 :: aggregationRest)
  let entered := guardState resumed wire [.ret] [] [⟨.block, none, [], rejectEmpty⟩]
  let step := VM.step artifact.core guestHost limits
  have takesBranch : step (guardState resumed wire lengthDecision [.i32 1]) = .next entered := rfl
  have returns : step entered = .next resumed := rfl
  have tail : nonemptyContinuation artifact.core = some (.call 7 :: aggregationRest) := by
    simp [nonemptyContinuation, path.aggregatorDefined, path.aggregatorFound, path.aggregatorBody,
      batchEntry, Bind.bind, Option.bind, Pure.pure] <;> rfl
  exact ⟨publicRest, aggregationRest, tail, Option.some.inj (atContinuation.symm.trans path.afterAuthorization),
    reaches.trans (.next takesBranch (.next returns .refl))⟩

theorem loaded_supply_nonempty_batch_reaches_aggregation {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSupplyAggregationChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : BitVec 64) (sp : BitVec 32)
    (entries : List GuestObjects.VectorEntry)
    (atContinuation : SupplyExport.afterSupplyAuthorization artifact.core = some state.frame.code)
    (assets : state.frame.locals[3]? = some (.i64 wire))
    (empty : state.frame.stack = []) (stackValue : state.inst.globals[0]? = some (.i32 sp))
    (capacity : 12 ≤ limits.locals)
    (decoded : GuestObjects.vectorEntries state.host.objects wire = .ok entries)
    (fits : entries.length < 2^32) (nonempty : 0 < entries.length) :
    let guestHost := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    ∃ publicRest aggregationRest,
      state.frame.code = aggregationCall ++ publicRest ∧
      VM.Advances (VM.step artifact.core guestHost limits) state
        (aggregationState state wire (sp - 112) publicRest (.call 7 :: aggregationRest)) := by
  intro guestHost
  obtain ⟨publicRest, aggregationRest, _, code, advanced⟩ :=
    loaded_supply_nonempty_batch_reaches_checked_aggregation artifact checked ctx nested limits state wire sp
      entries atContinuation assets empty stackValue capacity decoded fits nonempty
  exact ⟨publicRest, aggregationRest, code, advanced⟩

/-- From the same post-authorization boundary, an empty assets vector
    reaches the released batch rejection with unchanged ledger and memory. -/
theorem loaded_supply_empty_batch_rejects {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSupplyAggregationChecked artifact.core = true)
    (failChecked : ContractError.failWrapperChecked ContractError.controllerSite artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (wire : BitVec 64) (sp : BitVec 32)
    (memory : MemoryState) (diagnostic : BitVec 32)
    (atContinuation : SupplyExport.afterSupplyAuthorization artifact.core = some state.frame.code)
    (assets : state.frame.locals[3]? = some (.i64 wire))
    (empty : state.frame.stack = []) (stackValue : state.inst.globals[0]? = some (.i32 sp))
    (capacity : 12 ≤ limits.locals)
    (decoded : GuestObjects.vectorEntries state.host.objects wire = .ok [])
    (visible : state.inst.memory = some memory)
    (read : Memory.loadU 32 1 memory.bytes 19000 0 = .ok diagnostic) :
    let guestHost := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    ∃ steps final, VM.Terminates (VM.step artifact.core guestHost limits) state
      steps (.error (.hostError 0 16)) final ∧
      final.host = state.host ∧ final.inst.memory = state.inst.memory := by
  intro guestHost
  obtain ⟨_, _, _, publicRest, aggregationRest, path⟩ := checked_path checked
  have reaches := reaches_batch_decision protocol artifact.core ctx nested limits state wire sp []
    path atContinuation assets empty stackValue capacity decoded (by decide)
  let resumed := aggregationState state wire (sp - 112) publicRest (.call 7 :: aggregationRest)
  let fallthrough := guardState resumed wire [] [] [⟨.block, none, [], rejectEmpty⟩]
  let rejects := guardState resumed wire rejectEmpty
  let step := VM.step artifact.core guestHost limits
  have failsTest : step (guardState resumed wire lengthDecision [.i32 (lengthTest [])]) =
      .next fallthrough := rfl
  have atFailure : step fallthrough = .next rejects := rfl
  obtain ⟨final, trapped, hostStable, instanceStable⟩ := ContractError.loaded_contract_error_traps artifact
    ContractError.controllerSite failChecked ctx nested limits rejects 19000 16 memory diagnostic
    rfl rfl visible read (by omega)
  obtain ⟨steps, terminated⟩ := reaches.thenTerminates (.next failsTest (.next atFailure trapped))
  have memoryStable : final.inst.memory = rejects.inst.memory :=
    congrArg VM.Instance.memory instanceStable
  exact ⟨steps, final, terminated, hostStable, memoryStable⟩


end LendingSupply.SupplyAggregation

#audit_soroban_theorem LendingSupply.SupplyAggregation.loaded_supply_nonempty_batch_reaches_aggregation
#audit_soroban_theorem LendingSupply.SupplyAggregation.loaded_supply_empty_batch_rejects

#audit_soroban_theorem LendingSupply.SupplyAggregation.loaded_supply_nonempty_batch_reaches_checked_aggregation
