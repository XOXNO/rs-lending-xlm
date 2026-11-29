import PoolRequest
import BalanceRequest

namespace LendingWithdraw

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private abbrev Word := GuestObjects.Word

private def callImport : Import := ⟨"d", "_", 6⟩

private def callType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private def loadArguments : List Instr := [.localGet 0, .localGet 1, .localGet 2]

private def resultGuard : Instr := .ite none [.unreachable] []

private def checkResult : List Instr :=
  [.localTee 0, .const (.i64 255), .numeric (.bin .i64 .and), .const (.i64 75),
    .numeric (.rel .i64 .ne), resultGuard, .localGet 0]

private def wrapperCode : List Instr := loadArguments ++ .call 10 :: checkResult

private def wrapperShape : List Instr → Bool
  | [.localGet 0, .localGet 1, .localGet 2, .call 10, .localTee 0,
      .const (.i64 mask), .numeric (.bin .i64 .and), .const (.i64 tag),
      .numeric (.rel .i64 .ne), .ite none [.unreachable] [], .localGet 0] =>
    mask == 255 && tag == 75
  | _ => false

private def functionAt (wasm : Module) (index : Nat) : Option Function :=
  if index < wasm.imports.size then none else wasm.functions[index - wasm.imports.size]?

private def wrapperBody (wasm : Module) : Option (List Instr) :=
  (functionAt wasm 263).map Function.body

private def exportsMemory (wasm : Module) : Bool :=
  wasm.exports.any fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0

def controllerWithdrawDispatchChecked (wasm : Module) : Bool :=
  controllerWithdrawCallChecked wasm &&
    (wrapperBody wasm).any wrapperShape &&
    decide (10 < wasm.imports.size ∧ wasm.imports[10]? = some callImport ∧
      (VM.functionType wasm 10).toOption = some callType ∧
      (VM.functionType wasm 263).toOption = some callType ∧ exportsMemory wasm = true)

private theorem checked_wrapper {wasm : Module} (checked : (wrapperBody wasm).any wrapperShape = true) :
    wrapperBody wasm = some wrapperCode := by
  cases found : wrapperBody wasm with
  | none => simp [found] at checked
  | some code =>
    have shapeOk : wrapperShape code = true := by simpa [found] using checked
    unfold wrapperShape at shapeOk
    split at shapeOk
    · simp only [Bool.and_eq_true, beq_iff_eq] at shapeOk
      rcases shapeOk with ⟨rfl, rfl⟩
      rfl
    · contradiction

private def frame (state : VM.State GuestLedger.State) (locals : Array SorobanLean.Wasm.Value)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State GuestLedger.State :=
  { state with frame := { state.frame with locals, code, stack } }

private def arguments (address vector : Word) : Array SorobanLean.Wasm.Value :=
  #[.i64 address, .i64 withdrawSymbol, .i64 vector]

private def dispatchStack (address vector : Word) : List SorobanLean.Wasm.Value :=
  [.i64 vector, .i64 withdrawSymbol, .i64 address]

private def withdrawChild (poolCode : Contract.Loaded bytes 28)
    (ctx : GuestLedger.Context) (fuel depth : Nat) : LinkedLedger.Nested :=
  LinkedLedger.runChild [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel depth

private def withdrawHost (controller : Contract.Loaded bytes 28) (poolCode : Contract.Loaded poolBytes 28)
    (ctx : GuestLedger.Context) (fuel depth : Nat) : VM.Host GuestLedger.State :=
  LinkedLedger.contractFrameHost 28 controller.core ctx
    (withdrawChild poolCode ctx fuel depth)

private def withdrawReply (runChild : LinkedLedger.Nested) (request : GuestCall.Request)
    (state : GuestLedger.State) (memory : Option MemoryState) : VM.HostReply GuestLedger.State :=
  match runChild request state with
  | (.error trap, after) => ⟨.error trap, memory, after⟩
  | (.ok result, after) =>
    match (GuestError.checkReturn result).bind (GuestInt256.encode state.objects) with
    | .error trap => ⟨.error trap, memory, state⟩
    | .ok (wire, objects) => ⟨.ok (some (.i64 wire)), memory, { after with objects }⟩

/-- The real Controller wrapper loads its three arguments and calls d/_. With
a typed withdraw request at its entry, the actual linked Pool child's reply
determines the caller's continuation or the exact trap. The Pool ledger
lookup and child execution are supplied by the linked evaluator. -/
theorem loaded_withdraw_pool_call
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (address vector : Word) (pool : Auth.ContractId)
    (recipient : StrKey.Address) (entries : List RuntimeVal)
    (decoded : GuestCall.decodeRequest state.host.objects (arguments address vector).toList =
      .ok (poolWithdrawRequest pool recipient entries)) :
    let guestHost := withdrawHost controller poolCode ctx fuel depth
    let atImport := frame state (arguments address vector) (.call 10 :: checkResult)
      (dispatchStack address vector)
    let reply := withdrawReply (withdrawChild poolCode ctx fuel depth)
      (poolWithdrawRequest pool recipient entries) state.host state.inst.memory
    let updated := { state with «host» := reply.state, inst := { state.inst with memory := reply.memory } }
    let continuation := fun stack => frame updated (arguments address vector) checkResult stack
    wrapperBody controller.core = some wrapperCode ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame state (arguments address vector) wrapperCode) atImport ∧
      VM.step controller.core guestHost limits atImport =
        match reply.result with
        | .error trap => .done (.error trap) (continuation (dispatchStack address vector))
        | .ok word => .next (continuation word.toList) := by
  dsimp only
  have accepted := Bool.and_eq_true_iff.mp checked
  have wrapper := (Bool.and_eq_true_iff.mp accepted.1).2
  obtain ⟨inImports, foundImport, signature, _, memory⟩ := of_decide_eq_true accepted.2
  have foundType : VM.functionType controller.core 10 = .ok callType := by
    cases found : VM.functionType controller.core 10 <;> simp_all [Except.toOption]
  let runChild := withdrawChild poolCode ctx fuel depth
  let guestHost := withdrawHost controller poolCode ctx fuel depth
  let atImport := frame state (arguments address vector) (.call 10 :: checkResult)
    (dispatchStack address vector)
  let request := poolWithdrawRequest pool recipient entries
  have external : request.functionName.startsWith "__" = false := by
    change "withdraw".startsWith "__" = false
    rw [String.startsWith_string_eq_false_iff]
    decide
  have routed := LinkedLedger.contractFrameHost_call 28 controller.core ctx
    runChild callImport (arguments address vector) state.inst.memory state.host memory (by decide)
  have replyEq : guestHost callImport (arguments address vector) state.inst.memory state.host =
      withdrawReply runChild request state.host state.inst.memory := by
    rw [show guestHost callImport (arguments address vector) state.inst.memory state.host = _ from routed]
    change GuestCall.invokeKeepingState (·.objects) (fun after objects => { after with objects })
      runChild ⟨"d", "_", 6⟩ (arguments address vector) state.inst.memory state.host = _
    rw [GuestCall.call_public_request (·.objects) (fun after objects => { after with objects })
      runChild (arguments address vector) state.inst.memory state.host request decoded external]
    unfold withdrawReply
    rcases runChild request state.host with ⟨result, after⟩
    cases result <;> rfl
  have step := VM.call_import_step controller.core guestHost limits atImport checkResult 10 callType
    callImport inImports foundImport foundType
  refine ⟨checked_wrapper wrapper, .next rfl (.next rfl (.next rfl .refl)), ?_⟩
  dsimp [atImport, frame, callType] at step
  have typed : (arguments address vector).map SorobanLean.Wasm.Value.type = #[ValType.i64, .i64, .i64] := by
    simp [arguments, SorobanLean.Wasm.Value.type]
  have args : ((dispatchStack address vector).take #[ValType.i64, .i64, .i64].size).reverse.toArray =
      arguments address vector := rfl
  have count : (arguments address vector).size = #[ValType.i64, .i64, .i64].size := rfl
  change VM.step controller.core guestHost limits atImport = _
  dsimp [atImport, frame]
  rw [step]
  simp only [args, typed, count, not_true_eq_false, ite_false]
  rw [replyEq]
  dsimp only [runChild, request]
  unfold withdrawReply
  cases withdrawChild poolCode ctx fuel depth (poolWithdrawRequest pool recipient entries) state.host with
  | mk result after =>
    cases result with
    | error trap => rfl
    | ok result =>
      dsimp only
      cases (GuestError.checkReturn result).bind (GuestInt256.encode state.host.objects) with
      | error trap => rfl
      | ok returned => cases returned; rfl

/-- Before the result guard can run, a Pool child rejection terminates the
checked call wrapper with the child's rollback state. -/
theorem loaded_withdraw_pool_child_rejects
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (address vector : Word) (pool : Auth.ContractId)
    (recipient : StrKey.Address) (entries : List RuntimeVal) (trap : Trap)
    (rolledBack : GuestLedger.State)
    (decoded : GuestCall.decodeRequest state.host.objects (arguments address vector).toList =
      .ok (poolWithdrawRequest pool recipient entries))
    (rejected : withdrawChild poolCode ctx fuel depth (poolWithdrawRequest pool recipient entries)
      state.host = (.error trap, rolledBack)) :
    ∃ steps, VM.Terminates (VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits)
      (frame state (arguments address vector) wrapperCode) steps (.error trap)
      (frame {state with «host» := rolledBack} (arguments address vector) checkResult
        (dispatchStack address vector)) := by
  obtain ⟨_, advanced, finished⟩ :=
    loaded_withdraw_pool_call controller poolCode checked ctx fuel depth limits state address vector
      pool recipient entries decoded
  simp only [withdrawReply, rejected] at finished
  exact advanced.thenTerminates (.done finished)

/-- A successful linked Pool withdrawal returns its encoded mutation vector
through the compiled wrapper's tag guard and restores the saved Controller
caller frame. The child computation and successful encoding remain explicit. -/
theorem loaded_withdraw_pool_vector_returns
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (address vector : Word) (pool : Auth.ContractId)
    (recipient : StrKey.Address) (entries mutations : List RuntimeVal)
    (after : GuestLedger.State) (resultWire : Word) (objects : GuestObjects.Table)
    (caller : VM.Frame) (callers : List VM.Frame)
    (saved : state.callers = caller :: callers)
    (returnType : state.frame.result = some .i64) (noLabels : state.frame.labels = [])
    (decoded : GuestCall.decodeRequest state.host.objects (arguments address vector).toList =
      .ok (poolWithdrawRequest pool recipient entries))
    (returned : withdrawChild poolCode ctx fuel depth (poolWithdrawRequest pool recipient entries)
      state.host = (.ok (.vector mutations), after))
    (encoded : GuestInt256.encode state.host.objects (.vector mutations) = .ok (resultWire, objects)) :
    let step := VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits
    let resumed := {
      state with
      «host» := { after with objects }
      callers := callers
      frame := { caller with stack := .i64 resultWire :: caller.stack } }

    VM.Advances step (frame state (arguments address vector) wrapperCode) resumed := by
  dsimp only
  let guestHost := withdrawHost controller poolCode ctx fuel depth
  let step := VM.step controller.core guestHost limits
  let afterCall := { state with «host» := { after with objects } }
  let newLocals := arguments resultWire vector
  let lastRead : List Instr := [.localGet 0]
  let branch := frame afterCall newLocals (resultGuard :: lastRead) [.i32 0]
  have vectorTag := GuestInt256.encoded_vector_tag state.host.objects objects mutations resultWire encoded
  have compareTag : step (frame afterCall newLocals
      (.numeric (.rel .i64 .ne) :: resultGuard :: lastRead)
      [.i64 75, .i64 (resultWire &&& 255)]) = .next branch := by
    rw [vectorTag]
    rfl
  let label : VM.Label := ⟨.block, none, [], lastRead⟩
  let entered := { (frame afterCall newLocals []) with
    frame := { (frame afterCall newLocals []).frame with labels := label :: state.frame.labels } }
  have guarded : step branch = .next entered := rfl
  have leaveGuard : step entered = .next (frame afterCall newLocals lastRead) := by
    have leave := VM.end_label_step controller.core guestHost limits entered label state.frame.labels rfl
    simpa [step, entered, frame, label] using leave
  let finished := frame afterCall newLocals [] [.i64 resultWire]
  have guardTrace : VM.Advances step
      (frame afterCall (arguments address vector) checkResult [.i64 resultWire]) finished :=
    .next rfl (.next rfl (.next rfl (.next rfl (.next compareTag
      (.next guarded (.next leaveGuard (.next rfl .refl)))))))
  obtain ⟨_, atImport, called⟩ :=
    loaded_withdraw_pool_call controller poolCode checked ctx fuel depth limits state address vector
      pool recipient entries decoded
  simp only [withdrawReply, returned, GuestError.checkReturn, Except.bind, encoded] at called
  have ended := VM.end_function_step controller.core guestHost limits finished noLabels
  have resume : step finished = .next
      { state with
        «host» := { after with objects }
        callers := callers
        frame := { caller with stack := .i64 resultWire :: caller.stack } } := by
    simpa [step, finished, frame, afterCall, saved, returnType, SorobanLean.Wasm.Value.type] using ended
  exact atImport.trans (.next called (guardTrace.trans (.next resume .refl)))

private def vectorHelperType : FuncType := ⟨#[.i32, .i32], some .i64⟩

private def emptyHelperChecked (wasm : Module) (index : Nat) (expected : FuncType) : Bool :=
  decide (wasm.imports.size ≤ index ∧ (VM.functionType wasm index).toOption = some expected) &&
    (wasm.functions[index - wasm.imports.size]?).any (·.locals.isEmpty)

private theorem checked_empty_helper {wasm : Module} {index : Nat} {expected : FuncType}
    (checked : emptyHelperChecked wasm index expected = true) :
    ∃ fn, wasm.imports.size ≤ index ∧ VM.functionType wasm index = .ok expected ∧
      wasm.functions[index - wasm.imports.size]? = some fn ∧ fn.locals = #[] := by
  obtain ⟨signature, noLocals⟩ := Bool.and_eq_true_iff.mp checked
  obtain ⟨defined, typeChecked⟩ := of_decide_eq_true signature
  have foundType : VM.functionType wasm index = .ok expected := by
    cases found : VM.functionType wasm index <;> simp_all [Except.toOption]
  cases found : wasm.functions[index - wasm.imports.size]? with
  | none => simp [found] at noLocals
  | some fn =>
    exact ⟨fn, defined, foundType, rfl, by simpa [found, Array.isEmpty_iff] using noLocals⟩

def controllerWithdrawFramesChecked (wasm : Module) : Bool :=
  emptyHelperChecked wasm 95 vectorHelperType &&
    emptyHelperChecked wasm 263 callType &&
    (functionAt wasm 95).any (fun fn => fn.body.length == 13) &&
    LendingSupply.BalanceRequest.controllerBalanceRequestsChecked wasm

/-- The typed arguments and wire representation in the Controller call frame. -/
structure WithdrawWireArguments (state : VM.State GuestLedger.State) where
  base : BitVec 32
  poolIndex : Nat
  pool : Auth.ContractId
  recipient : StrKey.Address
  entries : List RuntimeVal
  recipientWire : Word
  entriesWire : Word
  baseLocal : state.frame.locals[4]? = some (.i32 base)
  targetLocal : state.frame.locals[0]? = some (.i64 (GuestObjects.reference poolIndex 77))
  poolPresent : state.host.objects[poolIndex]? = some (.contractAddress pool)
  recipientDecoded : GuestInt256.decode state.host.objects recipientWire = .ok (recipientValue recipient)
  entriesDecoded : GuestInt256.decode state.host.objects entriesWire = .ok (.vector entries)
  room : state.host.objects.size < 2^31

/-- After the checked copy, the typed wires are present at the guest vector pointer. -/
structure PreparedWithdraw (state : VM.State GuestLedger.State) extends WithdrawWireArguments state where
  stored : GuestValueMemory.readWords state.inst.memory (base + 24).toNat 3 =
    .ok [recipientWire, SorobanLean.Host.Value.fromBool false, entriesWire]

def WithdrawWireArguments.request {state : VM.State GuestLedger.State} (prepared : WithdrawWireArguments state) :
    GuestCall.Request :=
  poolWithdrawRequest prepared.pool prepared.recipient prepared.entries

def WithdrawWireArguments.argumentState {state : VM.State GuestLedger.State}
    (prepared : WithdrawWireArguments state) : GuestLedger.State :=
  let objects := withdrawArgumentObjects state.host.objects prepared.recipient prepared.entries
    prepared.recipientWire prepared.entriesWire
  { state.host with objects }

def PreparedWithdraw.request {state : VM.State GuestLedger.State} (prepared : PreparedWithdraw state) :
    GuestCall.Request :=
  prepared.toWithdrawWireArguments.request

def PreparedWithdraw.argumentState {state : VM.State GuestLedger.State} (prepared : PreparedWithdraw state) :
    GuestLedger.State :=
  prepared.toWithdrawWireArguments.argumentState

private def PreparedWithdraw.target {state : VM.State GuestLedger.State}
    (prepared : PreparedWithdraw state) : Word :=
  GuestObjects.reference prepared.poolIndex 77

private def WithdrawWireArguments.inState {before after : VM.State GuestLedger.State}
    (input : WithdrawWireArguments before)
    (baseLocal : after.frame.locals[4]? = some (.i32 input.base))
    (targetLocal : after.frame.locals[0]? = some (.i64 (GuestObjects.reference input.poolIndex 77)))
    (sameObjects : after.host.objects = before.host.objects) : WithdrawWireArguments after :=
  { input with
    baseLocal
    targetLocal
    poolPresent := sameObjects.symm ▸ input.poolPresent
    recipientDecoded := sameObjects.symm ▸ input.recipientDecoded
    entriesDecoded := sameObjects.symm ▸ input.entriesDecoded
    room := sameObjects.symm ▸ input.room }

private def withdrawPreparedCode (rest : List Instr) : List Instr :=
  withdrawVectorOperands ++ .call 95 :: .call 263 :: rest

private def wrapperCaller (state : VM.State GuestLedger.State) (rest : List Instr) : VM.Frame :=
  { state.frame with code := rest, stack := [] }

private def wrapperEntry (state : VM.State GuestLedger.State) (prepared : PreparedWithdraw state)
    (rest : List Instr) : VM.State GuestLedger.State := {
  state with
  «host» := prepared.argumentState
  frame := {
    result := some .i64
    locals := arguments prepared.target (GuestObjects.reference state.host.objects.size 75)
    code := wrapperCode }
  callers := wrapperCaller state rest :: state.callers }

/-- One trace starts after the copy loop, enters helper 95, builds the typed
withdrawal vector through v/g, returns to the original frame, and enters
helper 263 with the vector it just built. -/
theorem loaded_withdraw_enters_pool_wrapper
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (framesChecked : controllerWithdrawFramesChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (localRoom : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (prepared : PreparedWithdraw state) :
    let guestHost := withdrawHost controller poolCode ctx fuel depth
    let vectorWire := GuestObjects.reference state.host.objects.size 75
    ∃ rest,
      withdrawAfterCopy controller.core = some (withdrawPreparedCode rest) ∧
      VM.Advances (VM.step controller.core guestHost limits)
        (frame state state.frame.locals (withdrawPreparedCode rest)) (wrapperEntry state prepared rest) ∧
      GuestCall.decodeRequest prepared.argumentState.objects (arguments prepared.target vectorWire).toList =
        .ok prepared.request := by
  dsimp only
  let wasm := controller.core
  let guestHost := withdrawHost controller poolCode ctx fuel depth
  let step := VM.step wasm guestHost limits
  let start := prepared.base + 24
  let vectorWire := GuestObjects.reference state.host.objects.size 75
  let argState := prepared.argumentState
  have checkedRequest := (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).1
  have checkedVector := Bool.and_eq_true_iff.mp framesChecked
  have checkedLength := Bool.and_eq_true_iff.mp checkedVector.1
  have checkedFrames := Bool.and_eq_true_iff.mp checkedLength.1
  obtain ⟨rest, copyPath, placed⟩ :=
    loaded_withdraw_vector_operands controller checkedRequest guestHost limits state state.frame.locals
      prepared.base prepared.target prepared.targetLocal prepared.baseLocal
  let continuation := .call 95 :: .call 263 :: rest
  let atVector := frame state state.frame.locals continuation
    [.i32 3, .i32 start, .i64 withdrawSymbol, .i64 prepared.target]
  let vectorCaller := { state.frame with code := .call 263 :: rest, stack := [.i64 withdrawSymbol, .i64 prepared.target] }
  obtain ⟨vectorFn, vectorDefined, vectorType, vectorFunction, vectorNoLocals⟩ :=
    checked_empty_helper checkedFrames.1
  let vectorState : VM.State GuestLedger.State := {
    state with
    frame := { result := some .i64, locals := #[.i32 start, .i32 3], code := vectorFn.body }
    callers := vectorCaller :: state.callers }
  have enterVector : step atVector = .next vectorState := by
    have trace := VM.call_defined_step wasm guestHost limits atVector (.call 263 :: rest) 95
      vectorHelperType vectorFn vectorDefined vectorFunction vectorType
    have enough : ¬ 2 > limits.locals := by omega
    simpa [step, atVector, frame, continuation, vectorState, vectorCaller, vectorNoLocals,
      vectorHelperType, SorobanLean.Wasm.Value.type, enough] using trace
  obtain ⟨vectorRest, vectorShape, packed⟩ :=
    LendingSupply.BalanceRequest.loaded_vector_helper_count controller checkedVector.2 guestHost
      limits vectorState start 3
  have exactVectorFn : functionAt controller.core 95 = some vectorFn := by
    simp [functionAt, Nat.not_lt.mpr vectorDefined, vectorFunction]
  have exactVectorLength : vectorFn.body.length = 13 := by
    simpa [exactVectorFn] using checkedLength.2
  change (if 95 < controller.core.imports.size then none
    else controller.core.functions[95 - controller.core.imports.size]?.map Function.body) = _ at vectorShape
  rw [ite_eq_right (Nat.not_lt.mpr vectorDefined), vectorFunction] at vectorShape
  have exactVectorCode := Option.some.inj vectorShape
  have restLength := congrArg List.length exactVectorCode
  simp only [List.length_append, List.length_cons] at restLength
  change vectorFn.body.length = 12 + (vectorRest.length + 1) at restLength
  have emptyRest : vectorRest = [] := List.length_eq_zero_iff.mp (by omega)
  let atVectorImport := frame vectorState #[.i32 start, .i32 3] [.call 39]
    [.i64 (SorobanLean.Host.Value.fromU32 3), .i64 (SorobanLean.Host.Value.fromU32 start)]
  have packedVector : VM.Advances step vectorState atVectorImport := by
    rw [← exactVectorCode, emptyRest] at packed
    exact packed
  let vectorDone := frame {vectorState with «host» := argState} #[.i32 start, .i32 3] [] [.i64 vectorWire]
  obtain ⟨callVector, decoded⟩ :=
    loaded_withdraw_builds_pool_request controller checkedRequest ctx (withdrawChild poolCode ctx fuel depth)
      limits vectorState start prepared.pool prepared.poolIndex prepared.recipient prepared.entries
      prepared.recipientWire prepared.entriesWire prepared.poolPresent prepared.recipientDecoded
      prepared.entriesDecoded prepared.room prepared.stored
  have builtVector : step atVectorImport = .next vectorDone := callVector
  let atPool := frame {state with «host» := argState} state.frame.locals (.call 263 :: rest)
    [.i64 vectorWire, .i64 withdrawSymbol, .i64 prepared.target]
  have leaveVector : step vectorDone = .next atPool := by
    have trace := VM.end_function_step wasm guestHost limits vectorDone rfl
    simpa [step, atPool, vectorDone, vectorState, vectorCaller, frame, SorobanLean.Wasm.Value.type]
      using trace
  obtain ⟨poolFn, poolDefined, poolType, poolFunction, poolNoLocals⟩ :=
    checked_empty_helper checkedFrames.2
  have wrapper : (wrapperBody wasm).any wrapperShape = true :=
    (Bool.and_eq_true_iff.mp (Bool.and_eq_true_iff.mp checked).1).2
  have exactPoolFn : wrapperBody wasm = some poolFn.body := by
    simp [wrapperBody, functionAt, wasm, Nat.not_lt.mpr poolDefined, poolFunction]
  have exactPoolCode : poolFn.body = wrapperCode :=
    Option.some.inj (exactPoolFn.symm.trans (checked_wrapper wrapper))
  have enterPool : step atPool = .next (wrapperEntry state prepared rest) := by
    have trace := VM.call_defined_step wasm guestHost limits atPool rest 263 callType poolFn
      poolDefined poolFunction poolType
    have enough : ¬ 3 > limits.locals := by omega
    simp only [exactPoolCode] at trace
    simpa [step, atPool, frame, wrapperEntry, wrapperCaller, arguments, poolNoLocals,
      callType, vectorWire, argState, SorobanLean.Wasm.Value.type, enough] using trace
  exact ⟨rest, copyPath, placed.trans
    (.next enterVector (packedVector.trans (.next builtVector (.next leaveVector (.next enterPool .refl))))),
    decoded⟩

/-- The prepared scratch words drive a single Controller trace through both
helpers and the linked Pool. On a successful child return, the exact mutation
vector reaches the same continuation with the child's effects. -/
theorem loaded_withdraw_prepared_pool_returns
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (framesChecked : controllerWithdrawFramesChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (localRoom : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (prepared : PreparedWithdraw state)
    (mutations : List RuntimeVal) (after : GuestLedger.State) (resultWire : Word)
    (objects : GuestObjects.Table)
    (returned : LinkedLedger.runChild [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel depth
      prepared.request prepared.argumentState = (.ok (.vector mutations), after))
    (encoded : GuestInt256.encode prepared.argumentState.objects (.vector mutations) =
      .ok (resultWire, objects)) :
    ∃ rest,
      withdrawAfterCopy controller.core = some (withdrawPreparedCode rest) ∧
      VM.Advances (VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits)
        (frame state state.frame.locals (withdrawPreparedCode rest))
        (frame {state with «host» := {after with objects}} state.frame.locals rest [.i64 resultWire]) := by
  obtain ⟨rest, copyPath, entered, decoded⟩ :=
    loaded_withdraw_enters_pool_wrapper controller poolCode checked framesChecked ctx fuel depth
      limits localRoom state prepared
  let vectorWire := GuestObjects.reference state.host.objects.size 75
  have resumed :=
    loaded_withdraw_pool_vector_returns controller poolCode checked ctx fuel depth limits
      (wrapperEntry state prepared rest) prepared.target vectorWire prepared.pool prepared.recipient
      prepared.entries mutations after resultWire objects (wrapperCaller state rest) state.callers
      rfl rfl rfl decoded returned encoded
  exact ⟨rest, copyPath, entered.trans resumed⟩

/-- A child rejection in the composed trace carries the exact linked trap
and rollback state to the Controller VM. The transaction boundary is
separate from this child-call rollback. -/
theorem loaded_withdraw_prepared_pool_rejects
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (framesChecked : controllerWithdrawFramesChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (localRoom : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (prepared : PreparedWithdraw state)
    (trap : Trap) (rolledBack : GuestLedger.State)
    (rejected : LinkedLedger.runChild [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel depth
      prepared.request prepared.argumentState = (.error trap, rolledBack)) :
    ∃ rest steps terminal,
      withdrawAfterCopy controller.core = some (withdrawPreparedCode rest) ∧
      VM.Terminates (VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits)
        (frame state state.frame.locals (withdrawPreparedCode rest)) steps (.error trap) terminal ∧
      terminal.host = rolledBack ∧ terminal.inst = state.inst := by
  obtain ⟨rest, copyPath, entered, decoded⟩ :=
    loaded_withdraw_enters_pool_wrapper controller poolCode checked framesChecked ctx fuel depth
      limits localRoom state prepared
  let vectorWire := GuestObjects.reference state.host.objects.size 75
  obtain ⟨_, terminal⟩ :=
    loaded_withdraw_pool_child_rejects controller poolCode checked ctx fuel depth limits
      (wrapperEntry state prepared rest) prepared.target vectorWire prepared.pool prepared.recipient
      prepared.entries trap rolledBack decoded rejected
  obtain ⟨steps, composed⟩ := entered.thenTerminates terminal
  exact ⟨rest, steps, _, copyPath, composed, rfl, rfl⟩

private def copiedPoolState (state : VM.State GuestLedger.State) (tail : List Instr)
    (written : MemoryState) : VM.State GuestLedger.State :=
  { state with
    inst := { state.inst with memory := some written }
    frame := { state.frame with
      code := tail
      locals := state.frame.locals.setIfInBounds 2 (.i32 24) } }

private theorem copied_frame_matches_continuation
    (wasm : Module) (state : VM.State GuestLedger.State) (rest : List Instr)
    (copyPath : withdrawAfterCopy wasm = some state.frame.code)
    (preparedPath : withdrawAfterCopy wasm = some (withdrawPreparedCode rest))
    (emptyStack : state.frame.stack = []) :
    frame state state.frame.locals (withdrawPreparedCode rest) = state := by
  have sameCode := Option.some.inj (preparedPath.symm.trans copyPath)
  simp only [frame, sameCode, ← emptyStack]

private theorem loaded_withdraw_prepares_copied_pool
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (copyChecked : controllerWithdrawScratchCopyChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (input : WithdrawWireArguments state)
    (memory : MemoryState)
    (located : withdrawCopySegment controller.core = some state.frame.code)
    (emptyStack : state.frame.stack = [])
    (cursor : state.frame.locals[2]? = some (.i32 0))
    (visible : state.inst.memory = some memory)
    (bounds : input.base.toNat + 48 ≤ memory.bytes.size) (range : input.base.toNat + 48 < 2^32)
    (source : GuestValueMemory.readWords (some memory) input.base.toNat 3 =
      .ok [input.recipientWire, SorobanLean.Host.Value.fromBool false, input.entriesWire]) :
    ∃ (tail : List Instr) (written : MemoryState) (prepared : PreparedWithdraw (copiedPoolState state tail written)),
      withdrawAfterCopy controller.core = some tail ∧
      prepared.request = input.request ∧ prepared.argumentState = input.argumentState ∧
      GuestValueMemory.readWords (some written) (input.base + 24).toNat 3 =
        .ok [input.recipientWire, SorobanLean.Host.Value.fromBool false, input.entriesWire] ∧
      VM.Advances (VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits)
        state (copiedPoolState state tail written) := by
  obtain ⟨tail, written, afterCopy, words, copied⟩ :=
    loaded_withdraw_copies_scratch controller copyChecked
      (withdrawHost controller poolCode ctx fuel depth) limits state memory input.base
      input.recipientWire input.entriesWire located emptyStack cursor input.baseLocal visible bounds range source
  let prepared : PreparedWithdraw (copiedPoolState state tail written) := {
    toWithdrawWireArguments := input.inState
      ((Array.getElem?_setIfInBounds_ne (by decide : 2 ≠ 4)).trans input.baseLocal)
      ((Array.getElem?_setIfInBounds_ne (by decide : 2 ≠ 0)).trans input.targetLocal) rfl
    stored := words }
  exact ⟨tail, written, prepared, afterCopy, rfl, rfl, words, copied⟩

/-- The checked copy loop feeds the same Controller call and continuation.
The source buffer and the linked child's result still come from adjacent proofs. -/
theorem loaded_withdraw_copy_pool_returns
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (framesChecked : controllerWithdrawFramesChecked controller.core = true)
    (copyChecked : controllerWithdrawScratchCopyChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (localRoom : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (input : WithdrawWireArguments state)
    (memory : MemoryState)
    (located : withdrawCopySegment controller.core = some state.frame.code)
    (emptyStack : state.frame.stack = [])
    (cursor : state.frame.locals[2]? = some (.i32 0))
    (visible : state.inst.memory = some memory)
    (bounds : input.base.toNat + 48 ≤ memory.bytes.size) (range : input.base.toNat + 48 < 2^32)
    (source : GuestValueMemory.readWords (some memory) input.base.toNat 3 =
      .ok [input.recipientWire, SorobanLean.Host.Value.fromBool false, input.entriesWire])
    (mutations : List RuntimeVal) (after : GuestLedger.State) (resultWire : Word)
    (objects : GuestObjects.Table)
    (returned : LinkedLedger.runChild [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel depth
      input.request input.argumentState = (.ok (.vector mutations), after))
    (encoded : GuestInt256.encode input.argumentState.objects (.vector mutations) =
      .ok (resultWire, objects)) :
    ∃ rest written,
      withdrawAfterCopy controller.core = some (withdrawPreparedCode rest) ∧
      VM.Advances (VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits)
        state
        { state with
          «host» := { after with objects }
          inst := { state.inst with memory := some written }
          frame := { state.frame with
            locals := state.frame.locals.setIfInBounds 2 (.i32 24)
            code := rest
            stack := [.i64 resultWire] } } := by
  obtain ⟨tail, written, prepared, copyPath, request, argumentState, _, copied⟩ :=
    loaded_withdraw_prepares_copied_pool controller poolCode copyChecked ctx fuel depth limits
      state input memory located emptyStack cursor visible bounds range source
  rw [← request, ← argumentState] at returned
  rw [← argumentState] at encoded
  obtain ⟨rest, preparedPath, resumed⟩ :=
    loaded_withdraw_prepared_pool_returns controller poolCode checked framesChecked ctx fuel depth limits
      localRoom (copiedPoolState state tail written) prepared mutations after resultWire objects returned encoded
  rw [copied_frame_matches_continuation controller.core (copiedPoolState state tail written)
    rest copyPath preparedPath emptyStack] at resumed
  exact ⟨rest, written, preparedPath, copied.trans resumed⟩

private theorem loaded_withdraw_prepares_scratch_pool
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (sourceChecked : controllerWithdrawScratchSourceChecked controller.core = true)
    (initChecked : controllerWithdrawScratchInitChecked controller.core = true)
    (copyChecked : controllerWithdrawScratchCopyChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (input : WithdrawWireArguments state)
    (memory : MemoryState)
    (located : withdrawScratchSourceSegment controller.core = some state.frame.code)
    (locals : state.frame.locals = scratchSourceLocals input.base
      (GuestObjects.reference input.poolIndex 77) input.recipientWire input.entriesWire)
    (emptyStack : state.frame.stack = []) (visible : state.inst.memory = some memory)
    (bounds : input.base.toNat + 48 ≤ memory.bytes.size) (range : input.base.toNat + 48 < 2^32) :
    ∃ copyTail outerTail tail written,
      let inner := LendingSupply.ThreeWordCopy.innerCopyEntry state 2 4 (some .i64) copyTail outerTail written
      let copied := copiedPoolState inner tail written
      ∃ prepared : PreparedWithdraw copied,
        withdrawAfterCopy controller.core = some tail ∧
        prepared.request = input.request ∧ prepared.argumentState = input.argumentState ∧
        GuestValueMemory.readWords (some written) (input.base + 24).toNat 3 =
          .ok [input.recipientWire, SorobanLean.Host.Value.fromBool false, input.entriesWire] ∧
        VM.Advances (VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits) state copied := by
  obtain ⟨copyTail, outerTail, initialized, copyLocated, sameSize, source, initializedTrace⟩ :=
    loaded_withdraw_initializes_scratch controller sourceChecked initChecked
      (withdrawHost controller poolCode ctx fuel depth) limits state memory input.base
      (GuestObjects.reference input.poolIndex 77) input.recipientWire input.entriesWire
      located locals emptyStack visible bounds range
  let inner := LendingSupply.ThreeWordCopy.innerCopyEntry state 2 4 (some .i64) copyTail outerTail initialized
  let innerInput : WithdrawWireArguments inner := input.inState input.baseLocal input.targetLocal rfl
  have cursor : inner.frame.locals[2]? = some (.i32 0) := by
    change state.frame.locals[2]? = _
    rw [locals]
    rfl
  obtain ⟨tail, written, prepared, copyPath, request, argumentState, words, copied⟩ :=
    loaded_withdraw_prepares_copied_pool controller poolCode copyChecked ctx fuel depth limits
      inner innerInput initialized copyLocated emptyStack cursor rfl
      (by change input.base.toNat + 48 ≤ initialized.bytes.size; rwa [sameSize]) range source
  exact ⟨copyTail, outerTail, tail, written, prepared, copyPath, request, argumentState, words,
    initializedTrace.trans copied⟩

/-- From the released helper's source stores, one VM trace initializes and
copies the scratch words, constructs the Pool arguments, then resumes the same
Controller frame with the linked Pool's encoded mutation vector. -/
theorem loaded_withdraw_scratch_pool_returns
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (framesChecked : controllerWithdrawFramesChecked controller.core = true)
    (sourceChecked : controllerWithdrawScratchSourceChecked controller.core = true)
    (initChecked : controllerWithdrawScratchInitChecked controller.core = true)
    (copyChecked : controllerWithdrawScratchCopyChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (localRoom : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (input : WithdrawWireArguments state)
    (memory : MemoryState)
    (located : withdrawScratchSourceSegment controller.core = some state.frame.code)
    (locals : state.frame.locals = scratchSourceLocals input.base
      (GuestObjects.reference input.poolIndex 77) input.recipientWire input.entriesWire)
    (emptyStack : state.frame.stack = []) (visible : state.inst.memory = some memory)
    (bounds : input.base.toNat + 48 ≤ memory.bytes.size) (range : input.base.toNat + 48 < 2^32)
    (mutations : List RuntimeVal) (after : GuestLedger.State) (resultWire : Word)
    (objects : GuestObjects.Table)
    (returned : LinkedLedger.runChild [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel depth
      input.request input.argumentState = (.ok (.vector mutations), after))
    (encoded : GuestInt256.encode input.argumentState.objects (.vector mutations) =
      .ok (resultWire, objects)) :
    ∃ copyTail outerTail rest written,
      withdrawAfterCopy controller.core = some (withdrawPreparedCode rest) ∧
      let inner := LendingSupply.ThreeWordCopy.innerCopyEntry state 2 4 (some .i64) copyTail outerTail written
      VM.Advances (VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits)
        state
        { inner with
          «host» := { after with objects }
          frame := { inner.frame with
            locals := state.frame.locals.setIfInBounds 2 (.i32 24)
            code := rest
            stack := [.i64 resultWire] } } := by
  obtain ⟨copyTail, outerTail, tail, written, prepared, copyPath, request, argumentState, _, copied⟩ :=
    loaded_withdraw_prepares_scratch_pool controller poolCode sourceChecked initChecked copyChecked
      ctx fuel depth limits state input memory located locals emptyStack visible bounds range
  rw [← request, ← argumentState] at returned
  rw [← argumentState] at encoded
  obtain ⟨rest, preparedPath, resumed⟩ :=
    loaded_withdraw_prepared_pool_returns controller poolCode checked framesChecked ctx fuel depth limits
      localRoom _ prepared mutations after resultWire objects returned encoded
  let inner := LendingSupply.ThreeWordCopy.innerCopyEntry state 2 4 (some .i64) copyTail outerTail written
  rw [copied_frame_matches_continuation controller.core (copiedPoolState inner tail written)
    rest copyPath preparedPath emptyStack] at resumed
  exact ⟨copyTail, outerTail, rest, written, preparedPath, copied.trans resumed⟩

/-- From the same checked source stores, a linked Pool rejection traps the
Controller with the exact child-call rollback state. The caller's guest
memory retains the prepared buffer. The enclosing invocation's ledger
rollback is a separate transaction-boundary property. -/
theorem loaded_withdraw_scratch_pool_rejects
    {bytes poolBytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (poolCode : Contract.Loaded poolBytes 28)
    (checked : controllerWithdrawDispatchChecked controller.core = true)
    (framesChecked : controllerWithdrawFramesChecked controller.core = true)
    (sourceChecked : controllerWithdrawScratchSourceChecked controller.core = true)
    (initChecked : controllerWithdrawScratchInitChecked controller.core = true)
    (copyChecked : controllerWithdrawScratchCopyChecked controller.core = true)
    (ctx : GuestLedger.Context) (fuel depth : Nat) (limits : VM.LimitsConfig)
    (localRoom : 3 ≤ limits.locals)
    (state : VM.State GuestLedger.State) (input : WithdrawWireArguments state)
    (memory : MemoryState)
    (located : withdrawScratchSourceSegment controller.core = some state.frame.code)
    (locals : state.frame.locals = scratchSourceLocals input.base
      (GuestObjects.reference input.poolIndex 77) input.recipientWire input.entriesWire)
    (emptyStack : state.frame.stack = []) (visible : state.inst.memory = some memory)
    (bounds : input.base.toNat + 48 ≤ memory.bytes.size) (range : input.base.toNat + 48 < 2^32)
    (trap : Trap) (rolledBack : GuestLedger.State)
    (rejected : LinkedLedger.runChild [LinkedLedger.Artifact.ofLoaded poolCode] ctx fuel depth
      input.request input.argumentState = (.error trap, rolledBack)) :
    ∃ rest written steps terminal,
      withdrawAfterCopy controller.core = some (withdrawPreparedCode rest) ∧
      VM.Terminates (VM.step controller.core (withdrawHost controller poolCode ctx fuel depth) limits)
        state steps (.error trap) terminal ∧
      terminal.host = rolledBack ∧ terminal.inst = { state.inst with memory := some written } ∧
      GuestValueMemory.readWords terminal.inst.memory (input.base + 24).toNat 3 =
        .ok [input.recipientWire, SorobanLean.Host.Value.fromBool false, input.entriesWire] := by
  obtain ⟨copyTail, outerTail, tail, written, prepared, copyPath, request, argumentState, words, copied⟩ :=
    loaded_withdraw_prepares_scratch_pool controller poolCode sourceChecked initChecked copyChecked
      ctx fuel depth limits state input memory located locals emptyStack visible bounds range
  rw [← request, ← argumentState] at rejected
  obtain ⟨rest, _, terminal, preparedPath, trapped, exactHost, exactInst⟩ :=
    loaded_withdraw_prepared_pool_rejects controller poolCode checked framesChecked ctx fuel depth limits
      localRoom _ prepared trap rolledBack rejected
  let inner := LendingSupply.ThreeWordCopy.innerCopyEntry state 2 4 (some .i64) copyTail outerTail written
  rw [copied_frame_matches_continuation controller.core (copiedPoolState inner tail written)
    rest copyPath preparedPath emptyStack] at trapped
  obtain ⟨steps, composed⟩ := copied.thenTerminates trapped
  refine ⟨rest, written, steps, terminal, preparedPath, composed, exactHost, exactInst, ?_⟩
  rw [exactInst]
  exact words

def checkPoolDispatchFiles (controllerPath poolPath : System.FilePath) : IO Unit := do
  let controllerBytes ← IO.FS.readBinFile controllerPath
  let poolBytes ← IO.FS.readBinFile poolPath
  let .ok controller := Contract.load controllerBytes 28 | throw (IO.userError "invalid Controller Wasm")
  let .ok pool := Contract.load poolBytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless controllerWithdrawDispatchChecked controller.core && controllerWithdrawFramesChecked controller.core &&
      poolWithdrawExportChecked pool.core do
    throw (IO.userError "withdraw dispatcher differs from the checked release shape")
  IO.println "Controller withdraw dispatcher and Pool export match."

end LendingWithdraw

#audit_soroban_theorem LendingWithdraw.loaded_withdraw_pool_call
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_pool_child_rejects
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_pool_vector_returns
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_enters_pool_wrapper
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_prepared_pool_returns
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_prepared_pool_rejects
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_copy_pool_returns
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_scratch_pool_returns
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_scratch_pool_rejects
