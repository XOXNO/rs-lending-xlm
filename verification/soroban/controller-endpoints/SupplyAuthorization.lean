import SupplyUnpaused

namespace LendingController.SupplyAuthorization

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev Word := GuestObjects.Word
private abbrev frame := @ReceiptSubtraction.frame

private def authBody : List Instr := [.localGet 0, .call 18, .drop, .call 227]
private def authType : FuncType := ⟨#[.i64], none⟩
private def authImport : Import := ⟨"a", "0", 0⟩
private def importType : FuncType := ⟨#[.i64], some .i64⟩
private def memoryExported (wasm : Module) : Bool :=
  wasm.exports.any (fun item => item.name == "memory" && item.kind == .memory && item.index == 0)

def controllerSupplyAuthorizationChecked (wasm : Module) : Bool :=
  SupplyExport.controllerSupplyPauseEntryChecked wasm &&
  decide (memoryExported wasm = true ∧
    wasm.imports.size ≤ 226 ∧ (VM.functionType wasm 226).toOption = some authType ∧
    18 < wasm.imports.size ∧ wasm.imports[18]? = some authImport ∧
    (VM.functionType wasm 18).toOption = some importType) &&
  (wasm.functions[226 - wasm.imports.size]?).any (fun fn =>
    fn.locals.isEmpty && PauseSymbol.codeMatches 8 authBody fn.body)

private theorem type_checked {wasm : Module} {index : Nat} {ty : FuncType}
    (found : (VM.functionType wasm index).toOption = some ty) : VM.functionType wasm index = .ok ty := by
  cases checked : VM.functionType wasm index <;> simp_all [Except.toOption]

private theorem checked_helper {wasm : Module} (checked : controllerSupplyAuthorizationChecked wasm = true) :
    ∃ fn, memoryExported wasm = true ∧
      wasm.imports.size ≤ 226 ∧ VM.functionType wasm 226 = .ok authType ∧
      18 < wasm.imports.size ∧ wasm.imports[18]? = some authImport ∧
      VM.functionType wasm 18 = .ok importType ∧
      wasm.functions[226 - wasm.imports.size]? = some fn ∧
      fn.locals = #[] ∧ fn.body = authBody := by
  simp only [controllerSupplyAuthorizationChecked, Bool.and_eq_true] at checked
  obtain ⟨⟨_, abi⟩, body⟩ := checked
  obtain ⟨memory, defined, auth, available, imported, importSig⟩ := of_decide_eq_true abi
  cases found : wasm.functions[226 - wasm.imports.size]? with
  | none => simp [found] at body
  | some fn =>
    have accepted : (fn.locals.isEmpty && PauseSymbol.codeMatches 8 authBody fn.body) = true := by
      simpa [found] using body
    obtain ⟨locals, code⟩ := Bool.and_eq_true_iff.mp accepted
    exact ⟨fn, memory, defined, type_checked auth, available, imported, type_checked importSig, rfl,
      Array.isEmpty_iff.mp locals, PauseSymbol.code_matches code⟩

/-- The state entering the actual flash-loan guard call. Its saved Supply
    continuation retains its decoded account number and asset arguments. -/
def atFlashGuard (state : VM.State GuestLedger.State) (wire : Word)
    (rest : List Instr) (next : GuestLedger.State) : VM.State GuestLedger.State :=
  {state with
    «host» := next
    frame := {result := none, locals := #[.i64 wire], code := [.call 227]}
    callers := {state.frame with code := rest} :: state.callers }

private theorem source_account_grant (ctx : GuestLedger.Context) (state : GuestLedger.State)
    (memory : Option MemoryState) (wire : Word) (account : GuestObjects.Account)
    (next : SourceAccountAuth.State)
    (decoded : GuestObjects.readAccount state.objects wire = .ok account)
    (grant : SourceAccountAuth.authorize state.auth account .current = .ok next) :
    GuestLedger.invoke ctx authImport #[.i64 wire] memory state =
      ⟨.ok (some (.i64 Value.fromVoid)), memory, {state with auth := next}⟩ := by
  have route : GuestLedger.route authImport = some .authorization := rfl
  have decision := GuestAuth.require_auth_wire ⟨state.auth, state.objects⟩ memory wire account decoded
  change GuestAuth.invoke authImport #[.i64 wire] memory ⟨state.auth, state.objects⟩ = _ at decision
  simp only [GuestLedger.invoke, route, decision, grant]

private def authorizationImportState (state : VM.State GuestLedger.State) (rest : List Instr)
    (wire : Word) : VM.State GuestLedger.State :=
  {state with
    frame := {result := none, locals := #[.i64 wire], code := [.call 18, .drop, .call 227], stack := [.i64 wire]}
    callers := {state.frame with code := rest} :: state.callers}

private theorem reaches_authorization_import {bytes : ByteArray} (artifact : Contract.Loaded bytes 28)
    (checked : controllerSupplyAuthorizationChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (rest : List Instr) (wire : Word)
    (code : state.frame.code = SupplyExport.postPauseAuthorizationPrefix ++ rest)
    (callerLocal : state.frame.locals[0]? = some (.i64 wire)) (room : 1 ≤ limits.locals) :
    VM.Advances (VM.step artifact.core (LinkedLedger.contractFrameHost 28 artifact.core ctx nested) limits)
      state (authorizationImportState state rest wire) := by
  let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
  let step := VM.step artifact.core callback limits
  obtain ⟨helper, _, defined, signature, _, _, _, found, locals, helperCode⟩ := checked_helper checked
  let push := frame state state.frame.locals (.call 226 :: rest) (.i64 wire :: state.frame.stack)
  have loads : step state = .next push := by
    have load := VM.local_get_step artifact.core callback limits state (.call 226 :: rest) 0
    have exactFrame : {state with frame := {state.frame with code := .localGet 0 :: .call 226 :: rest}} = state := by
      rw [show .localGet 0 :: .call 226 :: rest = state.frame.code from code.symm]
    rw [exactFrame, callerLocal] at load
    exact load
  let entered := {state with
    frame := {result := none, locals := #[.i64 wire], code := authBody}
    callers := {state.frame with code := rest} :: state.callers}
  have enters : step push = .next entered := by
    have call := VM.call_defined_step artifact.core callback limits push rest 226 authType helper
      defined found signature
    simp [step, push, entered, ReceiptSubtraction.frame, authType,
      SorobanLean.Wasm.Value.type, Nat.not_lt.mpr room, locals, helperCode] at call ⊢
    exact call
  have importReady : step entered = .next (authorizationImportState state rest wire) := rfl
  exact .next loads (.next enters (.next importReady .refl))

/-- The released Supply continuation takes the original caller from local zero,
    consumes the grant for its current source-account invocation through the
    linked Host, and reaches the flash-loan guard. This trace preserves
    memory, storage, and all saved arguments. -/
theorem loaded_supply_source_authorization_reaches_flash_guard {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (checked : controllerSupplyAuthorizationChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (rest : List Instr) (wire : Word) (account : GuestObjects.Account)
    (next : SourceAccountAuth.State)
    (continuation : SupplyExport.afterSupplyAuthorization artifact.core = some rest)
    (code : state.frame.code = SupplyExport.postPauseAuthorizationPrefix ++ rest)
    (callerLocal : state.frame.locals[0]? = some (.i64 wire))
    (decoded : GuestObjects.readAccount state.host.objects wire = .ok account)
    (unsigned : state.host.signedAuthorization = none)
    (grant : SourceAccountAuth.authorize state.host.auth account .current = .ok next)
    (room : 1 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    SupplyExport.afterSupplyAuthorization artifact.core = some rest ∧
    VM.Advances (VM.step artifact.core callback limits) state
      (atFlashGuard state wire rest {state.host with auth := next}) := by
  intro callback
  let step := VM.step artifact.core callback limits
  obtain ⟨_, memExport, _, _, available, imported, importSig, _, _, _⟩ :=
    checked_helper checked
  let afterImport : List Instr := [.drop, .call 227]
  let atImport := authorizationImportState state rest wire
  have reached := reaches_authorization_import artifact checked ctx nested limits state rest wire code callerLocal room
  let afterAuth := frame {atImport with «host» := {state.host with auth := next}}
    atImport.frame.locals afterImport [.i64 Value.fromVoid]
  have imports : step atImport = .next afterAuth := by
    have importStep := VM.call_import_step artifact.core callback limits atImport afterImport
      18 importType authImport available imported importSig
    have linked := LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested authImport
      #[.i64 wire] state.inst.memory state.host memExport rfl rfl (.inl (by decide)) rfl
      (by simp [unsigned])
    have actual : callback authImport #[.i64 wire] state.inst.memory state.host =
        ⟨.ok (some (.i64 Value.fromVoid)), state.inst.memory, {state.host with auth := next}⟩ :=
      linked.trans (source_account_grant ctx state.host state.inst.memory wire account next decoded grant)
    simp [step, atImport, authorizationImportState, afterAuth, ReceiptSubtraction.frame, importType, SorobanLean.Wasm.Value.type, actual] at importStep ⊢
    exact importStep
  exact ⟨continuation, reached.trans (.next imports (.next rfl .refl))⟩

/-- The linked account authorization rejects before invoking the flash guard. -/
theorem loaded_supply_source_authorization_rejects {bytes : ByteArray}
    (artifact : Contract.Loaded bytes 28)
    (checked : controllerSupplyAuthorizationChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (state : VM.State GuestLedger.State) (rest : List Instr) (wire : Word) (account : GuestObjects.Account)
    (code : state.frame.code = SupplyExport.postPauseAuthorizationPrefix ++ rest)
    (callerLocal : state.frame.locals[0]? = some (.i64 wire))
    (decoded : GuestObjects.readAccount state.host.objects wire = .ok account)
    (unsigned : state.host.signedAuthorization = none)
    (denied : SourceAccountAuth.authorize state.host.auth account .current = .error .invalidAction)
    (room : 1 ≤ limits.locals) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.core ctx nested
    ∃ count final,
      VM.Terminates (VM.step artifact.core callback limits) state count (.error (.hostError 9 6)) final ∧
      final.host = state.host := by
  intro callback
  let step := VM.step artifact.core callback limits
  obtain ⟨_, memExport, _, _, available, imported, importSig, _, _, _⟩ :=
    checked_helper checked
  let afterImport : List Instr := [.drop, .call 227]
  let atImport := authorizationImportState state rest wire
  have reached := reaches_authorization_import artifact checked ctx nested limits state rest wire code callerLocal room
  let rejected := frame atImport atImport.frame.locals afterImport [.i64 wire]
  have imports : step atImport = .done (.error (.hostError 9 6)) rejected := by
    have importStep := VM.call_import_step artifact.core callback limits atImport afterImport
      18 importType authImport available imported importSig
    have linked := LinkedLedger.contractFrameHost_ledger 28 artifact.core ctx nested authImport
      #[.i64 wire] state.inst.memory state.host memExport rfl rfl (.inl (by decide)) rfl
      (by simp [unsigned])
    have decision := GuestAuth.require_auth_wire ⟨state.host.auth, state.host.objects⟩
      state.inst.memory wire account decoded
    have rejectedHost : GuestLedger.invoke ctx authImport #[.i64 wire] state.inst.memory state.host =
        ⟨.error (.hostError 9 6), state.inst.memory, state.host⟩ := by
      have route : GuestLedger.route authImport = some .authorization := rfl
      change GuestAuth.invoke authImport #[.i64 wire] state.inst.memory ⟨state.host.auth, state.host.objects⟩ = _ at decision
      simp only [GuestLedger.invoke, route, decision, denied, GuestAuth.authTrap]
    have actual : callback authImport #[.i64 wire] state.inst.memory state.host =
        ⟨.error (.hostError 9 6), state.inst.memory, state.host⟩ := linked.trans rejectedHost
    simp [step, atImport, authorizationImportState, rejected, ReceiptSubtraction.frame, importType,
      SorobanLean.Wasm.Value.type, actual] at importStep ⊢
    exact importStep
  obtain ⟨count, trace⟩ := reached.thenTerminates (.done imports)
  exact ⟨count, rejected, trace, rfl⟩

end LendingController.SupplyAuthorization

#audit_soroban_theorem LendingController.SupplyAuthorization.loaded_supply_source_authorization_reaches_flash_guard

#audit_soroban_theorem LendingController.SupplyAuthorization.loaded_supply_source_authorization_rejects
