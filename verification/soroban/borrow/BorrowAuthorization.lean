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

private def usesCallerAuth : List Instr → Bool
  | .call 355 :: .localGet 0 :: .call 226 :: _ => true
  | _ :: tail => usesCallerAuth tail
  | [] => false

private def borrowSite (body : List Instr) : Bool :=
  match body.drop 5 with
  | .block none code :: _ => usesCallerAuth code
  | _ => false

private def exactHelper : List Instr → Bool
  | [.localGet 0, .call 18, .drop, .call 227] => true
  | _ => false

/-- Check the released Controller's borrow export, caller-auth call site,
helper body and the ABI of the imported require_auth operation. -/
def controllerBorrowAuthorizationChecked (wasm : Module) : Bool :=
  (wasm.exports.find? (·.name == "borrow")).any (fun entry =>
    entry.kind == .func && entry.index == 358) &&
  (VM.functionType wasm 358).toOption == some ⟨#[.i64, .i64, .i64, .i64], some .i64⟩ &&
  (bodyAt wasm 358).any borrowSite &&
  (bodyAt wasm 226).any exactHelper &&
  decide (18 < wasm.imports.size ∧ wasm.imports[18]? = some callerAuthImport ∧
    (VM.functionType wasm 18).toOption = some callerAuthType)

private theorem helper_of_checked (wasm : Module)
    (checked : (bodyAt wasm 226).any exactHelper = true) :
    bodyAt wasm 226 = some callerAuthBody := by
  cases found : bodyAt wasm 226 with
  | none => simp [found] at checked
  | some body =>
    have shape : exactHelper body = true := by simpa [found] using checked
    unfold exactHelper at shape
    split at shape
    · rfl
    · contradiction

private def helperFrame (state : VM.State GuestLedger.State) (caller : GuestObjects.Word)
    (code : List Instr) (stack : List SorobanLean.Wasm.Value := []) : VM.State GuestLedger.State :=
  { state with frame := { state.frame with locals := #[.i64 caller], code, stack } }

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
    VM.step controller.core (GuestLedger.invoke ctx) limits atImport =
      match SourceAccountAuth.authorize state.host.auth account .current with
      | .error error =>
        .done (.error (GuestAuth.authTrap error))
          (helperFrame state caller [.drop, .call 227] [.i64 caller])
      | .ok next =>
        .next (helperFrame { state with «host» := { state.host with auth := next } }
          caller [.drop, .call 227] [.i64 SorobanLean.Host.Value.fromVoid]) := by
  simp only [controllerBorrowAuthorizationChecked, Bool.and_eq_true] at checked
  rcases checked with ⟨⟨_, helperChecked⟩, importChecked⟩
  obtain ⟨isImport, foundImport, checkedType⟩ := of_decide_eq_true importChecked
  have foundType : VM.functionType controller.core 18 = .ok callerAuthType := by
    cases found : VM.functionType controller.core 18 with
    | error _ => simp [found, Except.toOption] at checkedType
    | ok value =>
      simpa [found, Except.toOption] using checkedType
  refine ⟨helper_of_checked _ helperChecked, rfl, ?_⟩
  let atImport := helperFrame state caller [.call 18, .drop, .call 227] [.i64 caller]
  have imported := VM.call_import_step controller.core (GuestLedger.invoke ctx) limits
    atImport [.drop, .call 227] 18 callerAuthType callerAuthImport isImport foundImport foundType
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
  simp only [GuestLedger.invoke, routed]
  change GuestAuth.invoke callerAuthImport #[.i64 caller] state.inst.memory
    ⟨state.host.auth, state.host.objects⟩ = _ at decodedReply
  rw [decodedReply]
  cases SourceAccountAuth.authorize state.host.auth account .current <;> rfl

/-- When the transaction source differs from the claimed caller, the
borrow authorization helper traps with the original host state. -/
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
  rw [SourceAccountAuth.authorize_wrong_source inFrame wrongSource] at step
  exact step

end LendingBorrow

#audit_soroban_theorem LendingBorrow.controllerBorrowCallerAuthorization
#audit_soroban_theorem LendingBorrow.controllerBorrowRejectsWrongSource

open SorobanLean.Wasm in
def main (args : List String) : IO Unit := do
  let [controllerPath] := args | throw (IO.userError "expected Controller Wasm path")
  let bytes ← IO.FS.readBinFile controllerPath
  let .ok controller := Contract.load bytes 28 | throw (IO.userError "invalid Controller Wasm")
  unless LendingBorrow.controllerBorrowAuthorizationChecked controller.core do
    throw (IO.userError "Controller borrow authorization differs from the checked release shape")
  IO.println "Controller borrow caller authorization matches."
