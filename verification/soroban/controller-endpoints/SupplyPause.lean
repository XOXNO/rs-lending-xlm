import ContractError
import SupplyExport

namespace LendingSupply.SupplyPause

open SorobanLean.Host
open SorobanLean.Wasm

private def pausedTail : List Instr := ContractError.rejectCode ContractError.controllerSite 21966 1000

private def pauseBranch : List Instr :=
  .numeric (.eqz .i32) :: .ite none [.ret] [] :: pausedTail

def controllerSupplyPauseBranchChecked (wasm : Module) : Bool :=
  ContractError.failWrapperChecked ContractError.controllerSite wasm &&
    (SupplyExport.pauseHelperBody wasm).any fun body =>
      match body with
      | .call 427 :: .numeric (.eqz .i32) :: .ite none [.ret] [] :: tail =>
        ContractError.rejectCodeChecked ContractError.controllerSite 21966 1000 tail
      | _ => false

theorem checked_pause_body {wasm : Module} (checked : controllerSupplyPauseBranchChecked wasm = true) :
    SupplyExport.pauseHelperBody wasm = some (.call 427 :: pauseBranch) := by
  have matched := (Bool.and_eq_true_iff.mp checked).2
  cases code : SupplyExport.pauseHelperBody wasm with
  | none => simp [code] at matched
  | some body =>
    rw [code, Option.any_some] at matched
    split at matched
    · rw [ContractError.checked_reject_code matched]
      rfl
    · contradiction

/-- State at the first branch instruction after the actual pause reader has
    returned its Boolean Wasm word. The reader's changes to memory, globals,
    and Host state are explicit; they are not part of this branch lemma. -/
def pauseDecision (before after : VM.State σ) (flag : Bool) : VM.State σ :=
  { after with
    frame := { before.frame with code := pauseBranch, stack := [.i32 (if flag then 1 else 0)] }
    callers := before.callers }

/-- On the checked paused path, the failure helper raises contract error 1000.
    From the reader's return to the trap there are no state changes outside the
    guest frames. Whole-transaction rollback is handled at the public export. -/
theorem loaded_supply_pause_branch_rejects {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (checked : controllerSupplyPauseBranchChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (before after : VM.State GuestLedger.State) (memory : MemoryState) (diagnostic : BitVec 32)
    (visible : after.inst.memory = some memory)
    (read : Memory.loadU 32 1 memory.bytes 21966 0 = .ok diagnostic)
    (capacity : 1 ≤ limits.locals) :
    let guestHost := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    ∃ final, VM.Terminates (VM.step artifact.core guestHost limits)
        (pauseDecision before after true) 10 (.error (.hostError 0 1000)) final ∧
      final.host = after.host ∧ final.inst = after.inst := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  let start := pauseDecision before after true
  let test := { start with frame := { start.frame with code := .ite none [.ret] [] :: pausedTail, stack := [.i32 0] } }
  let skipped := { start with frame := { start.frame with code := [], stack := [], labels := ⟨.block, none, [], pausedTail⟩ :: start.frame.labels } }
  let rejected := { start with frame := { start.frame with code := pausedTail, stack := [] } }
  have compares : step start = .next test := rfl
  have selects : step test = .next skipped := rfl
  have exits : step skipped = .next rejected := rfl
  obtain ⟨final, terminated, sameHost, sameInst⟩ := ContractError.loaded_contract_error_traps
    artifact ContractError.controllerSite (Bool.and_eq_true_iff.mp checked).1
    ctx nested limits rejected 21966 1000 memory diagnostic rfl rfl visible read capacity
  exact ⟨final, .next compares (.next selects (.next exits terminated)), sameHost, sameInst⟩

/-- A successful pause check returns to the saved caller with unchanged Host
    and instance after the pause reader's return. -/
theorem loaded_supply_unpaused_resumes {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (before after : VM.State GuestLedger.State) (caller : VM.Frame) (callers : List VM.Frame)
    (returnsVoid : before.frame.result = none)
    (saved : before.callers = caller :: callers) :
    let guestHost := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    VM.Advances (VM.step artifact.core guestHost limits) (pauseDecision before after false)
      { after with frame := caller, callers } := by
  intro guestHost
  let step := VM.step artifact.core guestHost limits
  let start := pauseDecision before after false
  let test := { start with frame := { start.frame with code := .ite none [.ret] [] :: pausedTail, stack := [.i32 1] } }
  let entered := { start with frame := { start.frame with code := [.ret], stack := [], labels := ⟨.block, none, [], pausedTail⟩ :: start.frame.labels } }
  have compares : step start = .next test := rfl
  have selects : step test = .next entered := rfl
  have returns : step entered = .next { after with frame := caller, callers } := by
    have returned := VM.return_step artifact.core guestHost limits entered []
    have branched := VM.branch_to_function artifact.core guestHost limits entered []
    have noResult : entered.frame.result = none := returnsVoid
    have hasCaller : entered.callers = caller :: callers := saved
    have sameCode : { entered with frame := { entered.frame with code := [.ret] } } = entered := rfl
    dsimp only at returned branched
    rw [sameCode, branched, noResult, hasCaller] at returned
    exact returned
  exact .next compares (.next selects (.next returns .refl))

/-- The remaining premise for the public rejection proof. It refers only to
    states reached by the released Supply prefix. Function 427 must execute
    through the linked VM and return true, with its exact effects carried by
    the successor state. -/
def PausedReaderTrace {bytes : ByteArray} (artifact : Contract.Loaded bytes protocol)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State) (args : SupplyExport.Arguments)
    (sp : BitVec 32) (memory : MemoryState) : Prop :=
  let callback := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
  ∀ rest tail account written,
    let before := SupplyExport.pauseHelperState inst initial args sp account
      (SupplyExport.postPauseAuthorizationPrefix ++ tail) (.call 427 :: pauseBranch)
      {memory with bytes := written}
    VM.Advances (VM.step artifact.core callback limits)
      (SupplyExport.entryState inst initial args rest) before →
    ∃ after diagnosticMemory diagnostic,
      VM.Advances (VM.step artifact.core callback limits) before (pauseDecision before after true) ∧
      after.inst.memory = some diagnosticMemory ∧
      Memory.loadU 32 1 diagnosticMemory.bytes 21966 0 = .ok diagnostic

/-- Compose the public ABI prefix, a successful pause-reader trace, and the
    released paused rejection. The remaining premise identifies the execution
    of the reader and the readable diagnostic byte at its return. -/
theorem loaded_supply_rejects_when_pause_reader_returns_true {bytes : ByteArray}
    (artifact : Contract.Loaded bytes protocol)
    (entryChecked : SupplyExport.controllerSupplyEntryChecked artifact.core = true)
    (pauseChecked : SupplyExport.controllerSupplyPauseEntryChecked artifact.core = true)
    (branchChecked : controllerSupplyPauseBranchChecked artifact.core = true)
    (ctx : GuestLedger.Context) (nested : LinkedLedger.Nested) (limits : VM.LimitsConfig)
    (inst : VM.Instance) (initial : GuestLedger.State) (args : SupplyExport.Arguments)
    (sp : BitVec 32) (fuel : Nat) (memory : MemoryState)
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (localsRoom : 6 ≤ limits.locals) (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.core initial.objects args.account)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (reader : PausedReaderTrace artifact ctx nested limits inst initial args sp memory) :
    let callback := LinkedLedger.contractFrameHost protocol artifact.core ctx nested
    ∃ rest steps final,
      VM.Terminates (VM.step artifact.core callback limits)
        (SupplyExport.entryState inst initial args rest) steps
        (.error (.hostError 0 1000)) final ∧
      (steps ≤ fuel →
        VM.runExportOnInstance artifact.core inst callback initial "supply" args.words fuel limits =
          (.error (.hostError 0 1000), final.host)) := by
  intro callback
  obtain ⟨rest, tail, body, account, _, _, written, _, bodyFound, _, evaluation, _, _, _, reached⟩ :=
    SupplyExport.loaded_supply_enters_pause_helper artifact entryChecked pauseChecked ctx nested limits
      inst initial args sp fuel memory stackValue localsRoom callerTagged decodable visible bounds
      spokeTagged assetsTagged
  have actualBody := Option.some.inj (bodyFound.symm.trans (checked_pause_body branchChecked))
  subst body
  let before := SupplyExport.pauseHelperState inst initial args sp account
    (SupplyExport.postPauseAuthorizationPrefix ++ tail) (.call 427 :: pauseBranch)
    {memory with bytes := written}
  obtain ⟨after, diagnosticMemory, diagnostic, advances, visibleAfter, byte⟩ :=
    reader rest tail account written reached
  obtain ⟨final, rejected, _, _⟩ := loaded_supply_pause_branch_rejects artifact branchChecked ctx nested limits
    before after diagnosticMemory diagnostic visibleAfter byte (by omega)
  obtain ⟨steps, terminates⟩ := (reached.trans advances).thenTerminates rejected
  refine ⟨rest, steps, final, terminates, ?_⟩
  intro enough
  rw [evaluation, terminates.run_eq enough]

/-- Lift the checked public-export rejection into the linked transaction.
    Once the reader returns true and execution has sufficient modeled fuel,
    the exact contract error is returned and the input ledger is restored. -/
theorem linked_supply_rejects_when_pause_reader_returns_true
    (registry : LinkedLedger.Registry protocol) (ctx : GuestLedger.Context)
    (fuel maxChildDepth : Nat) (ledger : GuestLedger.LedgerState)
    (request : GuestLedger.Request) (artifact : LinkedLedger.Artifact protocol)
    (initial : GuestLedger.State) (args : SupplyExport.Arguments) (inst : VM.Instance)
    (sp : BitVec 32) (memory : MemoryState)
    (name : request.functionName = "supply")
    (entryChecked : SupplyExport.controllerSupplyEntryChecked artifact.loaded.core = true)
    (pauseChecked : SupplyExport.controllerSupplyPauseEntryChecked artifact.loaded.core = true)
    (branchChecked : controllerSupplyPauseBranchChecked artifact.loaded.core = true)
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic =
      .ok (args.words, initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (instantiated : VM.instantiate artifact.loaded.core = .ok inst)
    (checkedAbi : LinkedLedger.checkExport artifact.loaded.core request.functionName args.words.size = .ok ())
    (stackValue : inst.globals[0]? = some (.i32 sp))
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.loaded.core initial.objects args.account)
    (visible : inst.memory = some memory) (bounds : (sp - 320).toNat + 16 ≤ memory.bytes.size)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (reader : PausedReaderTrace artifact.loaded ctx (LinkedLedger.runChild registry ctx fuel maxChildDepth)
      {} inst initial args sp memory) :
    let callback := LinkedLedger.contractFrameHost protocol artifact.loaded.core ctx
      (LinkedLedger.runChild registry ctx fuel maxChildDepth)
    ∃ rest steps final,
      VM.Terminates (VM.step artifact.loaded.core callback {})
        (SupplyExport.entryState inst initial args rest) steps
        (.error (.hostError 0 1000)) final ∧
      (steps ≤ fuel →
        LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 0 1000) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error (.hostError 0 1000), ledger)) := by
  intro callback
  let nested := LinkedLedger.runChild registry ctx fuel maxChildDepth
  obtain ⟨rest, steps, final, trace, evaluation⟩ :=
    loaded_supply_rejects_when_pause_reader_returns_true artifact.loaded entryChecked pauseChecked branchChecked
      ctx nested {} inst initial args sp fuel memory stackValue (by decide) callerTagged decodable visible bounds
      spokeTagged assetsTagged reader
  refine ⟨rest, steps, final, trace, ?_⟩
  intro enough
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
  let execution := VM.runExportOnInstance artifact.loaded.core inst callback initial "supply" args.words fuel
  change _ = (execution.1.mapError LinkedLedger.vmTrap).bind
    (fun returned => GuestLedger.finishInvocation returned execution.2) at invoked
  have result : execution.1 = .error (.hostError 0 1000) :=
    congrArg Prod.fst (evaluation enough)
  rw [result] at invoked
  have failed : LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request =
      .error (.hostError 0 1000) := by
    simpa [LinkedLedger.vmTrap, Except.mapError, Except.bind] using invoked
  exact ⟨failed, Transaction.step_error _ _ _ _ failed⟩

end LendingSupply.SupplyPause

#audit_soroban_theorem LendingSupply.SupplyPause.checked_pause_body
#audit_soroban_theorem LendingSupply.SupplyPause.loaded_supply_pause_branch_rejects
#audit_soroban_theorem LendingSupply.SupplyPause.loaded_supply_unpaused_resumes

#audit_soroban_theorem LendingSupply.SupplyPause.loaded_supply_rejects_when_pause_reader_returns_true
#audit_soroban_theorem LendingSupply.SupplyPause.linked_supply_rejects_when_pause_reader_returns_true
