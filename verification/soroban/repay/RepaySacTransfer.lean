import SacSupply

namespace LendingRepay.SacCalls

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

private abbrev frame := @ReceiptSubtraction.frame
private abbrev Word := GuestObjects.Word
private def transferImport : Import := ⟨"d", "_", 6⟩
private def transferImportType : FuncType := ⟨#[.i64, .i64, .i64], some .i64⟩

private theorem transfer_checks_payer
    (ctx : GuestLedger.Context) (state after : GuestLedger.State)
    (payer : SacClassic.AccountId) (pool : Auth.ContractId) (quantity : Int)
    (sent : StellarAsset.transfer ctx state (.account payer) (.contract pool) none quantity = .ok after) :
    0 ≤ quantity ∧ ∃ authState, StellarAsset.authorize state (.account payer) = .ok authState := by
  unfold StellarAsset.transfer at sent
  by_cases negative : quantity < 0
  · simp [negative, Bind.bind, Except.bind, throw, throwThe, MonadExceptOf.throw] at sent
  · rw [ite_eq_right negative] at sent
    refine ⟨Int.not_lt.mp negative, ?_⟩
    cases authorized : StellarAsset.authorize state (.account payer) with
    | error trap => simp [Bind.bind, Except.bind, authorized] at sent
    | ok accepted => exact ⟨accepted, rfl⟩

/-- From the actual f177 wrapper, the linked native SAC authenticates the
payer, debits the payer's trustline and credits the existing Pool balance.
The guest checks the Void response and returns to the suspended f187 frame. -/
theorem loaded_repay_transfer_wrapper_returns_with_effects {bytes : ByteArray}
    (controller : Contract.Loaded bytes 28)
    (wrapperCheck : TransferRequest.transferHelpersChecked controller.core = true)
    (importCheck : controllerSacImportChecked controller.core = true)
    (memoryExported : controller.core.exports.any (fun entry =>
      entry.name == "memory" && entry.kind == .memory && entry.index == 0) = true)
    (registry : LinkedLedger.Registry 28) (ctx : GuestLedger.Context) (fuel depth : Nat)
    (limits : VM.LimitsConfig) (state : VM.State GuestLedger.State)
    (caller : VM.Frame) (ancestors : List VM.Frame)
    (callerFrame : state.callers = caller :: ancestors)
    (noResult : state.frame.result = none) (noLabels : state.frame.labels = [])
    (token : Auth.ContractId) (payer issuer : SacClassic.AccountId) (pool : Auth.ContractId)
    (amount : BitVec 128) (tokenWire vectorWire : Word)
    (available : sacAlreadyOnStack state.host token = false)
    (resolved : LinkedLedger.resolve registry (sacContext ctx token) state.host = .ok .stellarAsset)
    (sourceAuth : state.host.signedAuthorization = none)
    (decoded : GuestCall.decodeRequest state.host.objects
      [.i64 tokenWire, .i64 TransferRequest.transferSymbol, .i64 vectorWire] =
        .ok (sacSupplyRequest token payer pool amount))
    (asset : ContractId.Asset) (line : SacClassic.Trustline) (balance : SacContractBalance.BalanceValue)
    (identified : SacMetadata.asset (sacContext ctx token).storage state.host.store = .ok asset)
    (issued : SacClassic.issuer asset = some issuer) (different : issuer ≠ payer)
    (trustline : state.host.classic.trustlines asset payer = some line)
    (existing : SacContractBalance.read (sacContext ctx token).storage state.host.store pool = .ok (some balance)) :
    let nested := LinkedLedger.runChild registry ctx fuel (depth + 1)
    let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
    let argv : Array SorobanLean.Wasm.Value := #[.i64 tokenWire, .i64 TransferRequest.transferSymbol, .i64 vectorWire]
    let slot := (sacContext ctx token).storage.slot .persistent (SacContractBalance.key pool)
    TransferRequest.helperBody controller.core 177 = some TransferRequest.transferWrapperCode ∧
    ∃ childObjects, ∀ childAfter,
      let child := LinkedLedger.enterChild state.host (sacSupplyRequest token payer pool amount) childObjects
      let transferred := LinkedLedger.leaveChild state.host childAfter token
      StellarAsset.transfer (sacContext ctx token) child (.account payer) (.contract pool) none amount.toInt =
        .ok childAfter →
      VM.Advances (VM.step controller.core callback limits)
        (frame state argv TransferRequest.transferWrapperCode)
        {state with frame := caller, callers := ancestors, «host» := transferred} ∧
      (0 ≤ amount.toInt ∧ ∃ authState, StellarAsset.authorize child (.account payer) = .ok authState) ∧
      transferred.events = childAfter.events ∧
      transferred.classic = state.host.classic.putTrustline asset payer {line with balance := line.balance - amount.toInt} ∧
      Storage.valueAt (GuestLedger.commitStorageFrame transferred.store) slot =
        some (SacContractBalance.encode {balance with amount := balance.amount + amount.toInt}) ∧
      ∀ other, other ≠ slot →
        GuestLedger.commitStorageFrame transferred.store other = GuestLedger.commitStorageFrame state.host.store other := by
  dsimp only
  let nested := LinkedLedger.runChild registry ctx fuel (depth + 1)
  let callback := LinkedLedger.contractFrameHost 28 controller.core ctx nested
  let argv : Array SorobanLean.Wasm.Value := #[.i64 tokenWire, .i64 TransferRequest.transferSymbol, .i64 vectorWire]
  let step := VM.step controller.core callback limits
  let checkedRest := TransferRequest.transferResultCheck
  obtain ⟨body, operandsTrace⟩ := TransferRequest.loaded_transfer_call_operands controller wrapperCheck
    callback limits state tokenWire vectorWire
  obtain ⟨childObjects, response⟩ := linked_sac_supply_call_step registry ctx fuel depth 6 state.host
    token payer pool amount argv state.inst.memory available resolved sourceAuth decoded
  refine ⟨body, childObjects, ?_⟩
  intro childAfter sent
  let child := LinkedLedger.enterChild state.host (sacSupplyRequest token payer pool amount) childObjects
  let transferred := LinkedLedger.leaveChild state.host childAfter token
  have routed := LinkedLedger.contractFrameHost_call 28 controller.core ctx nested transferImport argv
    state.inst.memory state.host memoryExported (by decide)
  have result : invokeSupplyChild registry ctx fuel depth ⟨"d", "_", 6⟩ argv state.inst.memory state.host =
      ⟨.ok (some (.i64 SorobanLean.Host.Value.fromVoid)), state.inst.memory, transferred⟩ := by
    rw [response]
    change (match StellarAsset.transfer (sacContext ctx token) child (.account payer)
      (.contract pool) none amount.toInt with
        | .ok next => ⟨.ok (some (.i64 SorobanLean.Host.Value.fromVoid)), state.inst.memory,
            LinkedLedger.leaveChild state.host next token⟩
        | .error trap => ⟨.error trap, state.inst.memory, LinkedLedger.rollbackChild state.host child⟩
        : VM.HostReply GuestLedger.State) = _
    rw [sent]
  have reply : callback transferImport argv state.inst.memory state.host =
      ⟨.ok (some (.i64 SorobanLean.Host.Value.fromVoid)), state.inst.memory, transferred⟩ :=
    routed.trans result
  let importFrame := frame state argv [] [.i64 vectorWire, .i64 TransferRequest.transferSymbol, .i64 tokenWire]
  let live := {state with «host» := transferred}
  obtain ⟨defined, found, sig⟩ := of_decide_eq_true importCheck
  change (VM.functionType controller.core 10).toOption = some transferImportType at sig
  have signature : VM.functionType controller.core 10 = .ok transferImportType := by
    cases h : VM.functionType controller.core 10 <;> simp_all [Except.toOption]
  have called : step (frame state argv (.call 10 :: checkedRest) importFrame.frame.stack) =
      .next (frame live argv checkedRest [.i64 SorobanLean.Host.Value.fromVoid]) := by
    have invoke := VM.call_import_step controller.core callback limits importFrame checkedRest 10 transferImportType
      transferImport defined found signature
    simpa [step, importFrame, live, argv, transferImportType, ReceiptSubtraction.frame,
      SorobanLean.Wasm.Value.type, reply] using invoke
  have accepts := TransferRequest.transfer_accepts_void controller.core callback limits (frame live argv [])
  let done := frame live argv []
  have returns : step done = .next {state with frame := caller, callers := ancestors, «host» := transferred} := by
    have resume := VM.end_function_step controller.core callback limits done noLabels
    simpa [step, done, live, ReceiptSubtraction.frame, callerFrame, noResult] using resume
  have effects := linked_sac_supply_call_effect registry ctx fuel depth 6 state.host
    token payer issuer pool amount argv state.inst.memory asset line balance available resolved sourceAuth
    decoded identified issued different trustline existing
  dsimp only at effects
  rw [result] at effects
  exact ⟨operandsTrace.trans (.next called (accepts.trans (.next returns .refl))),
    transfer_checks_payer (sacContext ctx token) child childAfter payer pool amount.toInt sent,
    (LinkedLedger.leaveChild_commits_ledger_and_events state.host childAfter token).2.2,
    effects.2.2.2.1, effects.2.2.2.2.1, effects.2.2.2.2.2⟩

end LendingRepay.SacCalls

#audit_soroban_theorem LendingRepay.SacCalls.loaded_repay_transfer_wrapper_returns_with_effects
