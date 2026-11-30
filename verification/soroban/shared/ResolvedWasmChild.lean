import SorobanLean.ProofAudit

namespace LendingVerification.ResolvedWasmChild

open SorobanLean Host Wasm
open Lean in
local macro "linked_private% " name:ident : term => do
  let moduleName := `SorobanLean.Host.LinkedLedger
  return mkIdent ((Name.num (`_private ++ moduleName) 0 ++ moduleName) ++ name.getId)

open Lean Elab Tactic in
local macro "rewrite_child_execution" available:ident resolved:ident linked:ident
    instantiated:ident encoded:ident modern:ident present:ident checked:ident : tactic => do
  let moduleName := `SorobanLean.Host.LinkedLedger
  let privateName := Name.num (`_private ++ moduleName) 0 ++ moduleName
  let id := fun name => mkIdent (Name.str privateName name)
  let declarations := #[id "runChildFrame", id "reentryBlocked", id "ready", id "runFrame",
    id "runWasmFrame", id "checkAuthReturn",
    mkIdent (Name.str (Name.str privateName "FrameMode") "authContext"),
    available, resolved, linked, instantiated, encoded, modern, present, checked]
  let lemmas ← declarations.mapM fun declaration => do
    let term : Lean.Term := ⟨declaration.raw⟩
    `(Lean.Parser.Tactic.simpLemma| $term:term)
  `(tactic| simp only [LinkedLedger.runChild, List.any_filter, $lemmas,*,
    decide_false, Bool.false_eq_true, Bool.true_eq_false, Bool.not_true, Bool.and_false, ↓reduceIte,
    Bind.bind, Except.bind, Except.mapError, Pure.pure, Except.pure])

open Lean Meta Elab Tactic in
elab "generalize_child_vm " name:ident : tactic => withMainContext do
  let target ← getMainTarget
  let vmCall (expr : Expr) := expr.isAppOfArity ``VM.runExportOnInstance 8
  let some run := target.getAppArgs[1]!.find? vmCall
    | throwError "expected a linked Wasm execution"
  let some specified := target.getAppArgs[2]!.find? vmCall
    | throwError "expected a specified Wasm execution"
  unless ← withTransparency .all (isDefEq run specified) do
    throwError "linked VM execution differs from the specified one"
  let unified := target.replace fun expr => if expr == specified then some run else none
  let goal ← (← getMainGoal).change unified
  let (_, vars, goal) ← goal.generalizeHyp #[{expr := run, xName? := some name.getId}] #[]
  goal.withContext do
    Term.addLocalVarInfo name (.fvar vars[0]!)
    replaceMainGoal [goal]

/-- After exact resolution, instantiation and argument admission, the linked
child runs the selected Wasm instance with the ordinary contract frame Host.
The successful and failed VM executions use the corresponding child commit
and rollback operations. The callbacks belong to the linked child and can
be preserved symbolically when the proven import path does not invoke them. -/
theorem run_child_resolved_wasm {protocol : UInt32}
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel depth : Nat) (request : GuestCall.Request) (parent : GuestLedger.State)
    (artifact : LinkedLedger.Artifact protocol) (instanceState : VM.Instance)
    (argv : Array Value) (objects : GuestObjects.Table)
    (available : parent.auth.frames.any
      (fun frame => frame.isContractCall && frame.contract == request.contractId) = false)
    (resolved : LinkedLedger.resolve registry
      { ctx with storage := { ctx.storage with currentContract := request.contractId } }
      parent = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok instanceState)
    (encoded : GuestLedger.encodeArgs request.args = .ok (argv, objects))
    (modern : ¬ artifact.loaded.interfaceVersion.protocol < 22)
    (present : (artifact.loaded.core.exports.any (·.name == request.functionName)) = true)
    (checked : LinkedLedger.checkExport artifact.loaded.core request.functionName argv.size = .ok ()) :
    let childCtx := { ctx with storage := { ctx.storage with currentContract := request.contractId } }
    let initial := LinkedLedger.enterChild parent request objects
    ∃ (authorize : LinkedLedger.Authorize)
      (runCheck : GuestDelegatedAccountAuth.CheckCallback GuestLedger.State),
      let callback := LinkedLedger.wasmFrameHost protocol artifact.loaded.core childCtx .contract
        (LinkedLedger.runChild registry childCtx fuel depth) authorize runCheck
      let (result, next) := VM.runExportOnInstance artifact.loaded.core instanceState
        callback initial request.functionName argv fuel
      let value := (result.mapError LinkedLedger.vmTrap).bind fun returned =>
        (GuestLedger.finishInvocation returned next).map fun (receipt, _) => receipt.value
      LinkedLedger.runChild registry ctx fuel (depth + 1) request parent =
        match value with
        | .ok value => (.ok value, LinkedLedger.leaveChild parent next request.contractId)
        | .error trap => (.error trap, LinkedLedger.rollbackChild parent next) := by
  let childCtx := { ctx with storage := { ctx.storage with currentContract := request.contractId } }
  let childFrame := (linked_private% runChildFrame) registry fuel (linked_private% inactiveClassicCheck)
    depth childCtx
  let authorize := (linked_private% authorizeFrame) childCtx (childFrame (linked_private% FrameMode.primaryAuth))
  let runCheck : GuestDelegatedAccountAuth.CheckCallback GuestLedger.State :=
    fun check frame state => match check.target with
      | .classicAccount id => ⟨(linked_private% inactiveClassicCheck) state.classic id check, frame, state⟩
      | .customAccount id =>
        let entered := { state with delegatedAuth := frame :: state.delegatedAuth.drop 1 }
        let (result, next) := childFrame (linked_private% FrameMode.delegatedAuth) ⟨id, "__check_auth", check.arguments⟩ entered
        ⟨result, next.delegatedAuth.head?.getD frame, next⟩
  refine ⟨authorize, runCheck, ?_⟩
  dsimp only [authorize, runCheck, childFrame, childCtx]
  rewrite_child_execution available resolved linked instantiated encoded modern present checked
  generalize_child_vm execution
  rcases execution with ⟨result, next⟩
  cases result with
  | error trap => rfl
  | ok returned =>
    dsimp only
    cases GuestLedger.finishInvocation returned next <;> rfl

end LendingVerification.ResolvedWasmChild

#audit_soroban_theorem LendingVerification.ResolvedWasmChild.run_child_resolved_wasm
