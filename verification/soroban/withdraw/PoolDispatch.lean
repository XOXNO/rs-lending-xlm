import PoolRequest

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
  LinkedLedger.contractFrameHost controller.interfaceVersion.protocol controller.core ctx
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
  have routed := LinkedLedger.contractFrameHost_call controller.interfaceVersion.protocol controller.core ctx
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

def checkPoolDispatchFiles (controllerPath poolPath : System.FilePath) : IO Unit := do
  let controllerBytes ← IO.FS.readBinFile controllerPath
  let poolBytes ← IO.FS.readBinFile poolPath
  let .ok controller := Contract.load controllerBytes 28 | throw (IO.userError "invalid Controller Wasm")
  let .ok pool := Contract.load poolBytes 28 | throw (IO.userError "invalid Pool Wasm")
  unless controllerWithdrawDispatchChecked controller.core && poolWithdrawExportChecked pool.core do
    throw (IO.userError "withdraw dispatcher differs from the checked release shape")
  IO.println "Controller withdraw dispatcher and Pool export match."

end LendingWithdraw

#audit_soroban_theorem LendingWithdraw.loaded_withdraw_pool_call
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_pool_child_rejects
#audit_soroban_theorem LendingWithdraw.loaded_withdraw_pool_vector_returns
