import ContractError
import SorobanLean.Host.LinkedLedger
import SorobanLean.ProofAudit

namespace LendingBorrow

open SorobanLean.Host
open SorobanLean.Wasm hiding Value

private def callerAuthImport : Import := ⟨"a", "0", 0⟩

private def callerAuthType : FuncType := ⟨#[.i64], some .i64⟩

private def callerAuthBody : List Instr := [.localGet 0, .call 18, .drop, .call 227]

private def bodyAt (wasm : Module) (index : Nat) : Option (List Instr) :=
  if index < wasm.imports.size then none
  else (wasm.functions[index - wasm.imports.size]?).map (·.body)

private def afterCallerAuthorization : List Instr → Option (List Instr)
  | .call 355 :: .localGet 0 :: .call 226 :: rest => some rest
  | _ :: tail => afterCallerAuthorization tail
  | [] => none

private def borrowSite (wasm : Module) : Option (List Instr) := do
  let body ← bodyAt wasm 358
  match body.drop 5 with
  | .block none code :: _ => afterCallerAuthorization code
  | _ => none

private def callerHelperType : FuncType := ⟨#[.i64], none⟩

private def callerHelper : Function := ⟨15, #[], callerAuthBody⟩

private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any (fun entry => entry.name == "memory" && entry.kind == .memory && entry.index == 0)

private def exactHelper : List Instr → Bool
  | [.localGet 0, .call 18, .drop, .call 227] => true
  | _ => false

/-- Check the released Controller's borrow export, caller-auth call site,
helper body and the ABI of the imported require_auth operation. -/
def controllerBorrowAuthorizationChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "borrow")).any (fun entry =>
    entry.kind == .func && entry.index == 358) &&
  (VM.functionType wasm 358).toOption == some ⟨#[.i64, .i64, .i64, .i64], some .i64⟩ &&
  (borrowSite wasm).isSome &&
  memoryExported wasm &&
  decide (wasm.imports.size ≤ 226 ∧ (VM.functionType wasm 226).toOption = some callerHelperType) &&
  (wasm.functions[226 - wasm.imports.size]?).any (fun fn =>
    decide (fn.typeIndex = callerHelper.typeIndex ∧ fn.locals = callerHelper.locals) && exactHelper fn.body) &&
  decide (18 < wasm.imports.size ∧ wasm.imports[18]? = some callerAuthImport ∧
    (VM.functionType wasm 18).toOption = some callerAuthType)

private theorem defined_helper_of_checked (wasm : Module)
    (checked : (wasm.functions[226 - wasm.imports.size]?).any (fun fn =>
      decide (fn.typeIndex = callerHelper.typeIndex ∧ fn.locals = callerHelper.locals) &&
        exactHelper fn.body) = true) :
    wasm.functions[226 - wasm.imports.size]? = some callerHelper := by
  cases found : wasm.functions[226 - wasm.imports.size]? with
  | none => simp [found] at checked
  | some fn =>
    obtain ⟨typeIndex, locals, body⟩ := fn
    simp only [found, Option.any_some, Bool.and_eq_true] at checked
    obtain ⟨same, shape⟩ := checked
    obtain ⟨rfl, rfl⟩ := of_decide_eq_true same
    unfold exactHelper at shape
    split at shape
    · rfl
    · contradiction

private theorem checkedType {wasm : Module} {index : Nat} {type : FuncType}
    (checked : (VM.functionType wasm index).toOption = some type) :
    VM.functionType wasm index = .ok type := by
  cases found : VM.functionType wasm index <;> simp_all [Except.toOption]

private def helperFrame (state : VM.State GuestLedger.State) (caller : GuestObjects.Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State GuestLedger.State :=
  { state with frame := { state.frame with locals := #[.i64 caller], code, stack } }

private def callerAuthTransition (state : VM.State GuestLedger.State) (caller : GuestObjects.Word)
    (account : GuestObjects.Account) : VM.Step GuestLedger.State :=
  match SourceAccountAuth.authorize state.host.auth account .current with
  | .error error =>
    .done (.error (GuestAuth.authTrap error))
      (helperFrame state caller [.drop, .call 227] [.i64 caller])
  | .ok next =>
    .next (helperFrame { state with «host» := { state.host with auth := next } }
      caller [.drop, .call 227] [.i64 SorobanLean.Host.Value.fromVoid])

private theorem controllerBorrowCallerAuthorizationWithHost
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerBorrowAuthorizationChecked controller.core = true)
    (ctx : GuestLedger.Context) (guestHost : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : GuestObjects.Word)
    (account : GuestObjects.Account)
    (decoded : GuestObjects.readAccount state.host.objects caller = .ok account)
    (sameHost : guestHost callerAuthImport #[.i64 caller] state.inst.memory state.host =
      GuestLedger.invoke ctx callerAuthImport #[.i64 caller] state.inst.memory state.host) :
    let helper := helperFrame state caller callerAuthBody
    let atImport := helperFrame state caller [.call 18, .drop, .call 227] [.i64 caller]
    bodyAt controller.core 226 = some callerAuthBody ∧
    VM.step controller.core guestHost limits helper = .next atImport ∧
    VM.step controller.core guestHost limits atImport = callerAuthTransition state caller account := by
  simp only [controllerBorrowAuthorizationChecked, Bool.and_eq_true] at checked
  rcases checked with ⟨⟨⟨_, defined⟩, helperChecked⟩, importChecked⟩
  obtain ⟨isImport, foundImport, importSig⟩ := of_decide_eq_true importChecked
  obtain ⟨isDefined, _⟩ := of_decide_eq_true defined
  have helper := defined_helper_of_checked _ helperChecked
  have body : bodyAt controller.core 226 = some callerAuthBody := by
    simp [bodyAt, Nat.not_lt.mpr isDefined, helper, callerHelper]
  refine ⟨body, rfl, ?_⟩
  let atImport := helperFrame state caller [.call 18, .drop, .call 227] [.i64 caller]
  have imported := VM.call_import_step controller.core guestHost limits
    atImport [.drop, .call 227] 18 callerAuthType callerAuthImport isImport foundImport (checkedType importSig)
  have decodedReply := GuestAuth.require_auth_wire ⟨state.host.auth, state.host.objects⟩
    state.inst.memory caller account decoded
  have routed : GuestLedger.route callerAuthImport = some .authorization := rfl
  dsimp [atImport, callerAuthType, helperFrame] at imported ⊢
  rw [imported]
  have args : (List.take #[ValType.i64].size [SorobanLean.Wasm.Value.i64 caller]).reverse.toArray =
      #[SorobanLean.Wasm.Value.i64 caller] := rfl
  have types : #[SorobanLean.Wasm.Value.i64 caller].map SorobanLean.Wasm.Value.type = #[ValType.i64] := by
    simp [SorobanLean.Wasm.Value.type]
  simp only [args, types, not_true_eq_false, ite_false]
  rw [sameHost]
  simp only [GuestLedger.invoke, routed]
  change GuestAuth.invoke callerAuthImport #[.i64 caller] state.inst.memory
    ⟨state.host.auth, state.host.objects⟩ = _ at decodedReply
  rw [decodedReply]
  unfold callerAuthTransition
  cases SourceAccountAuth.authorize state.host.auth account .current <;> rfl

/-- In the checked Controller borrow authorization helper, the source-account
authorization step receives the same address word as the input local. A host
rejection retains the input host state. Acceptance updates only the
authorization tracker and returns Void to the helper's continuation.

The starting state is the caller authorization helper frame. The caller word
has already reached the helper, and the object table identifies its account.
The flash-loan guard follows this import. -/
theorem controllerBorrowCallerAuthorization
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerBorrowAuthorizationChecked controller.core = true)
    (ctx : GuestLedger.Context) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : GuestObjects.Word)
    (account : GuestObjects.Account)
    (decoded : GuestObjects.readAccount state.host.objects caller = .ok account) :
    let helper := helperFrame state caller callerAuthBody
    let atImport := helperFrame state caller [.call 18, .drop, .call 227] [.i64 caller]
    bodyAt controller.core 226 = some callerAuthBody ∧
    VM.step controller.core (GuestLedger.invoke ctx) limits helper = .next atImport ∧
    VM.step controller.core (GuestLedger.invoke ctx) limits atImport = callerAuthTransition state caller account :=
  controllerBorrowCallerAuthorizationWithHost controller checked ctx (GuestLedger.invoke ctx) limits
    state caller account decoded rfl

/-- When the transaction source differs from the claimed caller, the
borrow authorization helper traps with the original guestHost state. -/
theorem controllerBorrowRejectsWrongSource
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerBorrowAuthorizationChecked controller.core = true)
    (ctx : GuestLedger.Context) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : GuestObjects.Word)
    (account : GuestObjects.Account)
    (decoded : GuestObjects.readAccount state.host.objects caller = .ok account)
    (inFrame : state.host.auth.frames ≠ []) (wrongSource : account ≠ state.host.auth.source) :
    VM.step controller.core (GuestLedger.invoke ctx) limits
      (helperFrame state caller [.call 18, .drop, .call 227] [.i64 caller]) =
      .done (.error (GuestAuth.authTrap .invalidAction))
        (helperFrame state caller [.drop, .call 227] [.i64 caller]) := by
  have step := (controllerBorrowCallerAuthorization controller checked ctx limits
    state caller account decoded).2.2
  rw [callerAuthTransition, SourceAccountAuth.authorize_wrong_source inFrame wrongSource] at step
  exact step

private def atBorrowCaller (state : VM.State GuestLedger.State) (rest : List Instr) :
    VM.State GuestLedger.State :=
  { state with frame := { state.frame with code := .localGet 0 :: .call 226 :: rest } }

private def enteredCallerHelper (state : VM.State GuestLedger.State) (word : GuestObjects.Word)
    (rest : List Instr) : VM.State GuestLedger.State :=
  { state with
    frame := { result := none, locals := #[.i64 word], code := callerAuthBody }
    callers := { state.frame with code := rest } :: state.callers }

private def callerAtHelperCall (state : VM.State GuestLedger.State) (caller : GuestObjects.Word)
    (rest : List Instr) : VM.State GuestLedger.State :=
  { state with frame := { state.frame with
    code := .call 226 :: rest, stack := .i64 caller :: state.frame.stack } }

private theorem caller_helper_entry
    {wasm : Module} (defined : wasm.imports.size ≤ 226)
    (found : wasm.functions[226 - wasm.imports.size]? = some callerHelper)
    (signature : VM.functionType wasm 226 = .ok callerHelperType)
    (guestHost : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : GuestObjects.Word) (rest : List Instr)
    (callerLocal : state.frame.locals[0]? = some (.i64 caller))
    (locals : 1 ≤ limits.locals) :
    let step := VM.step wasm guestHost limits
    let pushed := callerAtHelperCall state caller rest
    step (atBorrowCaller state rest) = .next pushed ∧
      step pushed = .next (enteredCallerHelper state caller rest) := by
  intro step pushed
  have loadsCaller : VM.step wasm guestHost limits (atBorrowCaller state rest) = .next pushed := by
    have loaded := VM.local_get_step wasm guestHost limits state (.call 226 :: rest) 0
    simpa [atBorrowCaller, pushed, callerAtHelperCall, callerLocal] using loaded
  have enter : VM.step wasm guestHost limits pushed = .next (enteredCallerHelper state caller rest) := by
    have step := VM.call_defined_step wasm guestHost limits pushed rest 226 callerHelperType callerHelper
      defined found signature
    have fit : ¬ limits.locals < 1 := Nat.not_lt.mpr locals
    simpa [pushed, callerAtHelperCall, enteredCallerHelper, callerHelperType, callerHelper,
      SorobanLean.Wasm.Value.type, fit]
      using step
  exact ⟨loadsCaller, enter⟩

/-- Starting at the checked caller authorization call site inside the released
Borrow export, the VM takes the address from its original parameter local,
enters the checked helper, and invokes linked Soroban authorization. Success
continues to the flash-loan check. A rejected host decision stops the VM while
preserving ledger and memory state. -/
theorem controllerBorrowLinkedCallerAuthorization
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerBorrowAuthorizationChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : GuestObjects.Word) (account : GuestObjects.Account)
    (callerLocal : state.frame.locals[0]? = some (.i64 caller))
    (decoded : GuestObjects.readAccount state.host.objects caller = .ok account)
    (unsigned : state.host.signedAuthorization = none) (locals : 1 ≤ limits.locals) :
    let step := VM.step controller.core (LinkedLedger.contractFrameHost 28 controller.core ctx nested) limits
    ∃ rest, borrowSite controller.core = some rest ∧
      match SourceAccountAuth.authorize state.host.auth account .current with
      | .error error => VM.Terminates step (atBorrowCaller state rest) 4
          (.error (GuestAuth.authTrap error))
          (helperFrame (enteredCallerHelper state caller rest) caller [.drop, .call 227] [.i64 caller])
      | .ok auth => VM.Advances step (atBorrowCaller state rest)
          (helperFrame { enteredCallerHelper state caller rest with «host» := { state.host with auth } }
            caller [.call 227]) := by
  intro step
  have shape := checked
  simp only [controllerBorrowAuthorizationChecked, Bool.and_eq_true] at shape
  obtain ⟨⟨⟨⟨⟨_, site⟩, exported⟩, defined⟩, helperChecked⟩, _⟩ := shape
  obtain ⟨defined, signature⟩ := of_decide_eq_true defined
  cases found : borrowSite controller.core with
  | none => simp [found] at site
  | some rest =>
    let guestHost := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    let entered := enteredCallerHelper state caller rest
    obtain ⟨loadCaller, enterHelper⟩ := caller_helper_entry defined (defined_helper_of_checked _ helperChecked)
      (checkedType signature) guestHost limits state caller rest callerLocal locals
    have linked := LinkedLedger.contractFrameHost_ledger 28 controller.core ctx nested callerAuthImport
      #[.i64 caller] state.inst.memory state.host exported rfl rfl (Or.inl (by decide)) rfl
      (by simp [unsigned])
    obtain ⟨_, push, requireAuth⟩ := controllerBorrowCallerAuthorizationWithHost controller checked
      ctx guestHost limits entered caller account decoded linked
    refine ⟨rest, rfl, ?_⟩
    have enteredAuth : entered.host.auth = state.host.auth := rfl
    rw [callerAuthTransition, enteredAuth] at requireAuth
    cases decision : SourceAccountAuth.authorize state.host.auth account .current with
    | error error =>
      rw [decision] at requireAuth
      exact .next loadCaller (.next enterHelper (.next push (.done requireAuth)))
    | ok auth =>
      rw [decision] at requireAuth
      exact .next loadCaller (.next enterHelper (.next push (.next requireAuth (.next rfl .refl))))

/-- An unsigned invocation with a nonempty frame and a different transaction
source traps at `require_auth` before the flash-loan check. The linked host
state and Wasm instance are preserved at the trap. -/
theorem controllerBorrowLinkedRejectsWrongSource
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (checked : controllerBorrowAuthorizationChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : GuestObjects.Word) (account : GuestObjects.Account)
    (callerLocal : state.frame.locals[0]? = some (.i64 caller))
    (decoded : GuestObjects.readAccount state.host.objects caller = .ok account)
    (unsigned : state.host.signedAuthorization = none) (locals : 1 ≤ limits.locals)
    (inFrame : state.host.auth.frames ≠ []) (wrongSource : account ≠ state.host.auth.source) :
    let step := VM.step controller.core (LinkedLedger.contractFrameHost 28 controller.core ctx nested) limits
    ∃ rest final, borrowSite controller.core = some rest ∧
      VM.Terminates step (atBorrowCaller state rest) 4 (.error (GuestAuth.authTrap .invalidAction)) final ∧
      final.host = state.host ∧ final.inst = state.inst := by
  intro step
  obtain ⟨rest, site, ran⟩ := controllerBorrowLinkedCallerAuthorization controller checked ctx nested limits
    state caller account callerLocal decoded unsigned locals
  rw [SourceAccountAuth.authorize_wrong_source inFrame wrongSource] at ran
  exact ⟨rest, _, site, ran, rfl, rfl⟩

open LendingSupply in
private def pauseRejection : List Instr :=
  ContractError.rejectCode ContractError.controllerSite 21966 1000

private def pauseDecision : List Instr :=
  [.numeric (.eqz .i32), .ite none [.ret] []] ++ pauseRejection

private def pauseGuardBody : List Instr := .call 427 :: pauseDecision

private def pauseGuardType : FuncType := ⟨#[], none⟩

open LendingSupply in
private def matchesPauseGuard : List Instr → Bool
  | .call 427 :: .numeric (.eqz .i32) :: .ite none [.ret] [] :: rejection =>
    ContractError.rejectCodeChecked ContractError.controllerSite 21966 1000 rejection
  | _ => false

/-- The pre-authorization pause guard reads f427's result and either returns
or invokes the checked contract-error wrapper. -/
def controllerBorrowPauseGuardChecked (wasm : Module) : Bool :=
  decide (wasm.imports.size ≤ 355 ∧ (VM.functionType wasm 355).toOption = some pauseGuardType ∧
    wasm.imports.size ≤ 427 ∧ (VM.functionType wasm 427).toOption = some ⟨#[], some .i32⟩) &&
  (wasm.functions[355 - wasm.imports.size]?).any (fun fn => fn.locals.isEmpty && matchesPauseGuard fn.body) &&
  LendingSupply.ContractError.failWrapperChecked LendingSupply.ContractError.controllerSite wasm

private theorem pause_guard_of_checked (wasm : Module)
    (checked : controllerBorrowPauseGuardChecked wasm = true) :
    ∃ fn, wasm.imports.size ≤ 355 ∧ VM.functionType wasm 355 = .ok pauseGuardType ∧
      wasm.functions[355 - wasm.imports.size]? = some fn ∧ fn.locals = #[] ∧ fn.body = pauseGuardBody := by
  simp only [controllerBorrowPauseGuardChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨abi, code⟩, _⟩ := checked
  obtain ⟨defined, signature, _, _⟩ := of_decide_eq_true abi
  cases found : wasm.functions[355 - wasm.imports.size]? with
  | none => simp [found] at code
  | some fn =>
    simp only [found, Option.any_some, Bool.and_eq_true] at code
    obtain ⟨empty, shape⟩ := code
    unfold matchesPauseGuard at shape
    split at shape
    · rename_i rejection _
      have errorShape := LendingSupply.ContractError.checked_reject_code shape
      refine ⟨fn, defined, checkedType signature, rfl, Array.isEmpty_iff.mp empty, ?_⟩
      simp_all [pauseGuardBody, pauseDecision, pauseRejection]
    · contradiction

private def beforePauseGuard (state : VM.State GuestLedger.State) (rest : List Instr) :
    VM.State GuestLedger.State :=
  { state with frame := { state.frame with code := .call 355 :: (atBorrowCaller state rest).frame.code } }

private def pauseGuardFrame (state : VM.State GuestLedger.State) (rest code : List Instr)
    (stack : List SorobanLean.Wasm.Value := []) (labels : List VM.Label := []) :
    VM.State GuestLedger.State :=
  { state with
    frame := { result := none, code, stack, labels }
    callers := (atBorrowCaller state rest).frame :: state.callers }

/-- The checked pre-authorization call in f358 enters f355 with no arguments
and the exact original Borrow continuation saved on the call stack. -/
theorem controllerBorrowEntersPauseGuard
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (authChecked : controllerBorrowAuthorizationChecked controller.core = true)
    (guardChecked : controllerBorrowPauseGuardChecked controller.core = true)
    (guestHost : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) :
    ∃ rest, borrowSite controller.core = some rest ∧
      VM.step controller.core guestHost limits (beforePauseGuard state rest) =
        .next (pauseGuardFrame state rest pauseGuardBody) := by
  simp only [controllerBorrowAuthorizationChecked, Bool.and_eq_true] at authChecked
  obtain ⟨⟨⟨⟨⟨_, site⟩, _⟩, _⟩, _⟩, _⟩ := authChecked
  obtain ⟨fn, defined, signature, found, empty, body⟩ := pause_guard_of_checked _ guardChecked
  cases located : borrowSite controller.core with
  | none => simp [located] at site
  | some rest =>
    refine ⟨rest, rfl, ?_⟩
    have call := VM.call_defined_step controller.core guestHost limits state
      (atBorrowCaller state rest).frame.code 355 pauseGuardType fn defined found signature
    simpa [beforePauseGuard, pauseGuardFrame, atBorrowCaller, pauseGuardType, empty, body] using call

private theorem pause_guard_returns
    (wasm : Module) (guestHost : VM.Host GuestLedger.State) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (rest : List Instr) :
    let step := VM.step wasm guestHost limits
    VM.Advances step (pauseGuardFrame state rest pauseDecision [.i32 0]) (atBorrowCaller state rest) := by
  intro step
  let entered := pauseGuardFrame state rest [] [] [⟨.block, none, [], pauseRejection⟩]
  have returns : step { entered with frame := { entered.frame with code := [.ret] } } =
      .next (atBorrowCaller state rest) := rfl
  exact .next rfl (.next rfl (.next returns .refl))

/-- Once the checked pause reader returns zero, f355 returns to Borrow and the
linked authorization step receives the original caller local. -/
theorem controllerBorrowUnpausedReachesAuthorization
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (authChecked : controllerBorrowAuthorizationChecked controller.core = true)
    (guardChecked : controllerBorrowPauseGuardChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (caller : GuestObjects.Word) (account : GuestObjects.Account)
    (callerLocal : state.frame.locals[0]? = some (.i64 caller))
    (decoded : GuestObjects.readAccount state.host.objects caller = .ok account)
    (unsigned : state.host.signedAuthorization = none) (locals : 1 ≤ limits.locals) :
    let step := VM.step controller.core (LinkedLedger.contractFrameHost 28 controller.core ctx nested) limits
    ∃ rest, borrowSite controller.core = some rest ∧
      bodyAt controller.core 355 = some pauseGuardBody ∧
      match SourceAccountAuth.authorize state.host.auth account .current with
      | .error error => ∃ steps, VM.Terminates step (pauseGuardFrame state rest pauseDecision [.i32 0]) steps
          (.error (GuestAuth.authTrap error))
          (helperFrame (enteredCallerHelper state caller rest) caller [.drop, .call 227] [.i64 caller])
      | .ok auth => VM.Advances step (pauseGuardFrame state rest pauseDecision [.i32 0])
          (helperFrame { enteredCallerHelper state caller rest with «host» := { state.host with auth } }
            caller [.call 227]) := by
  intro step
  obtain ⟨fn, defined, _, found, _, body⟩ := pause_guard_of_checked _ guardChecked
  have guardBody : bodyAt controller.core 355 = some pauseGuardBody := by
    simp [bodyAt, Nat.not_lt.mpr defined, found, body]
  obtain ⟨rest, site, auth⟩ := controllerBorrowLinkedCallerAuthorization controller authChecked ctx nested limits
    state caller account callerLocal decoded unsigned locals
  let guestHost := LinkedLedger.contractFrameHost 28 controller.core ctx nested
  have returned := pause_guard_returns controller.core guestHost limits state rest
  refine ⟨rest, site, guardBody, ?_⟩
  cases decision : SourceAccountAuth.authorize state.host.auth account .current with
  | error error =>
    rw [decision] at auth
    exact returned.thenTerminates auth
  | ok tracker =>
    rw [decision] at auth
    exact returned.trans auth

/-- Once the checked pause reader returns one, f355 raises Controller error
1000 before entering Borrow caller authorization. -/
theorem controllerBorrowPausedRejectsBeforeAuthorization
    {bytes : ByteArray} (controller : Contract.Loaded bytes 28)
    (authChecked : controllerBorrowAuthorizationChecked controller.core = true)
    (guardChecked : controllerBorrowPauseGuardChecked controller.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (mem : MemoryState) (byte : BitVec 32)
    (visible : state.inst.memory = some mem)
    (marker : Memory.loadU 32 1 mem.bytes 21966 0 = .ok byte) (locals : 1 ≤ limits.locals) :
    let step := VM.step controller.core (LinkedLedger.contractFrameHost 28 controller.core ctx nested) limits
    ∃ rest final, borrowSite controller.core = some rest ∧
      VM.Terminates step (pauseGuardFrame state rest pauseDecision [.i32 1])
        10 (.error (.hostError 0 1000)) final ∧ final.host = state.host ∧ final.inst = state.inst := by
  intro step
  have errorCheck := (Bool.and_eq_true_iff.mp guardChecked).2
  simp only [controllerBorrowAuthorizationChecked, Bool.and_eq_true] at authChecked
  obtain ⟨⟨⟨⟨⟨_, site⟩, _⟩, _⟩, _⟩, _⟩ := authChecked
  cases located : borrowSite controller.core with
  | none => simp [located] at site
  | some rest =>
    let rejection := pauseGuardFrame state rest pauseRejection
    obtain ⟨final, trapped, sameHost, sameInstance⟩ := LendingSupply.ContractError.loaded_contract_error_traps
      controller LendingSupply.ContractError.controllerSite errorCheck ctx nested limits rejection
      21966 1000 mem byte rfl rfl visible marker locals
    exact ⟨rest, final, rfl, .next rfl (.next rfl (.next rfl trapped)), sameHost, sameInstance⟩

end LendingBorrow

#audit_soroban_theorem LendingBorrow.controllerBorrowEntersPauseGuard
#audit_soroban_theorem LendingBorrow.controllerBorrowUnpausedReachesAuthorization
#audit_soroban_theorem LendingBorrow.controllerBorrowPausedRejectsBeforeAuthorization
#audit_soroban_theorem LendingBorrow.controllerBorrowLinkedCallerAuthorization
#audit_soroban_theorem LendingBorrow.controllerBorrowLinkedRejectsWrongSource
#audit_soroban_theorem LendingBorrow.controllerBorrowCallerAuthorization
#audit_soroban_theorem LendingBorrow.controllerBorrowRejectsWrongSource

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controllerPath] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile controllerPath
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingBorrow.controllerBorrowAuthorizationChecked controller.core do
    throw (IO.userError "Controller borrow authorization differs from the checked release shape")
  unless LendingBorrow.controllerBorrowPauseGuardChecked controller.core do
    throw (IO.userError "Controller borrow pause guard differs from the checked release shape")
  IO.println "Controller borrow pause guard and caller authorization match."
