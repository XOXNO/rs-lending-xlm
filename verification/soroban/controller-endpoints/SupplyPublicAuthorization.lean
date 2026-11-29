import SupplyPublicUnpaused
import SupplyPaused

namespace LendingController.SupplyPublicAuthorization

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private theorem run_before_trace_end {m : Module} {«host» : VM.Host σ} {limits : VM.LimitsConfig}
    (execution : VM.Terminates (VM.step m «host» limits) initial count result final)
    (short : fuel < count) : (VM.run m «host» limits fuel initial).1 = .error .outOfFuel := by
  induction execution generalizing fuel with
  | done stopped =>
    have zero : fuel = 0 := by omega
    rw [zero, VM.run]
  | next advanced rest ih =>
    cases fuel with
    | zero => rfl
    | succ fuel =>
      rw [VM.run, advanced]
      exact ih (by omega)

/-- An unpaused public Supply stops at the caller authorization import when the
    unsigned source-account decision rejects its current invocation. -/
theorem linked_supply_source_account_rejects_authorization
    (registry : LinkedLedger.Registry 28) (artifact : LinkedLedger.Artifact 28)
    (pinned : artifact.hash = SupplyPaused.releasedControllerHash)
    (entryChecked : SupplyExport.controllerSupplyEntryChecked artifact.loaded.core = true)
    (pauseChecked : SupplyExport.controllerSupplyPauseEntryChecked artifact.loaded.core = true)
    (branchChecked : SupplyPause.controllerSupplyPauseBranchChecked artifact.loaded.core = true)
    (readerChecked : PauseReader.controllerPauseReaderChecked artifact.loaded.core = true)
    (builderChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.loaded.core = true)
    (balance : BalanceRequest.controllerBalanceRequestsChecked artifact.loaded.core = true)
    (vectorImport : BalanceRequest.controllerBalanceVectorImportChecked artifact.loaded.core = true)
    (memoryExport : artifact.loaded.core.exports.any (fun item => item.name == "memory" &&
      item.kind == .memory && item.index == 0) = true)
    (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request)
    (inst : VM.Instance) (initial : GuestLedger.State) (args : SupplyExport.Arguments) (memory : MemoryState)
    (name : request.functionName = "supply")
    (prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (args.words, initial))
    (resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (initialized : VM.instantiate artifact.loaded.core = .ok inst)
    (abi : LinkedLedger.checkExport artifact.loaded.core request.functionName args.words.size = .ok ())
    (stack : inst.globals[0]? = some (.i32 16384))
    (visible : inst.memory = some memory) (memorySize : memory.bytes.size = 65536)
    (literal : PauseSymbol.PauseBytes memory) (room : initial.objects.size < 2^31)
    (callerTagged : args.caller &&& 255 = 77)
    (decodable : SupplyExport.DecodableAccountId artifact.loaded.core initial.objects args.account)
    (spokeTagged : args.spoke &&& 255 = 4) (assetsTagged : args.assets &&& 255 = 75)
    (authorizationChecked : SupplyAuthorization.controllerSupplyAuthorizationChecked artifact.loaded.core = true)
    (caller : GuestObjects.Account) (callerAccount : GuestObjects.readAccount initial.objects args.caller = .ok caller)
    (unsigned : initial.signedAuthorization = none)
    (denied : SourceAccountAuth.authorize initial.auth caller .current = .error .invalidAction)
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (unpaused : flag.getD false = false)
    (canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)) :
    let callback := LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx
      (LinkedLedger.runChild registry ctx fuel maxChildDepth)
    LinkedLedger.codeHash artifact.bytes = SupplyPaused.releasedControllerHash ∧
    ∃ entryTail count final,
      VM.Terminates (VM.step artifact.loaded.core callback {})
        (SupplyExport.entryState inst initial args entryTail) count (.error (.hostError 9 6)) final ∧
      final.host.auth = initial.auth ∧ final.host.events = initial.events ∧ final.host.classic = initial.classic ∧
      (count ≤ fuel →
        LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 9 6) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error (.hostError 9 6), ledger)) ∧
      (fuel < count →
        LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error .outOfFuel ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error .outOfFuel, ledger)) := by
  intro callback
  let nested := LinkedLedger.runChild registry ctx fuel maxChildDepth
  obtain ⟨entryTail, authorizationTail, account, afterPause, _, _, evaluation, throughPause,
    code, callerLocal, _, _, _, _, _, _, _, appended, auth, signed, _, events, classic⟩ :=
    SupplyPublicUnpaused.loaded_supply_unpaused_enters_authorization artifact.loaded entryChecked pauseChecked
      branchChecked readerChecked builderChecked balance vectorImport memoryExport ctx nested {} inst initial args
      fuel memory stack visible memorySize literal (by decide) room callerTagged decodable spokeTagged assetsTagged
      flag source deadline unpaused canonical stored
  have callerStillDecodes : GuestObjects.readAccount afterPause.host.objects args.caller = .ok caller := by
    rw [appended]
    exact SupplyUnpaused.caller_account_survives_append _ _ _ _ callerAccount
  obtain ⟨_, final, stopped, unchanged⟩ := SupplyAuthorization.loaded_supply_source_authorization_rejects
    artifact.loaded authorizationChecked ctx nested {} afterPause authorizationTail args.caller caller code
    callerLocal callerStillDecodes (signed.trans unsigned) (by rw [auth]; exact denied) (by decide)
  obtain ⟨count, trace⟩ := throughPause.thenTerminates stopped
  have validName : SymbolCodec.validateObject request.functionName.toUTF8 = .ok "supply".toUTF8 := by
    rw [name]
    rfl
  have publicName : request.functionName.startsWith "__" = false := by
    rw [name, String.startsWith_string_eq_false_iff]
    decide
  have invocation := LinkedLedger.runExport_resolvedWasm registry ctx fuel maxChildDepth ledger
    request artifact args.words initial inst "supply".toUTF8 validName publicName prepared resolved linked initialized abi
  dsimp only at invocation
  rw [name, evaluation] at invocation
  refine ⟨artifact.hash_matches.symm.trans pinned, entryTail, count, final, trace,
    unchanged ▸ auth, unchanged ▸ events, unchanged ▸ classic, ?_, ?_⟩
  · intro enough
    rw [trace.run_eq enough] at invocation
    exact ⟨invocation, Transaction.step_error _ _ _ _ invocation⟩
  · intro short
    rw [run_before_trace_end trace short] at invocation
    exact ⟨invocation, Transaction.step_error _ _ _ _ invocation⟩

end LendingController.SupplyPublicAuthorization

#audit_soroban_theorem LendingController.SupplyPublicAuthorization.linked_supply_source_account_rejects_authorization
