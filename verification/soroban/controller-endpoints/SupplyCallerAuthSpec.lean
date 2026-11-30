import EndpointAudit
import LendingRelease
import SupplyPublicAuthorization

namespace LendingController.SupplyCallerAuthSpec

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

/-- For an admitted unpaused invocation, the unsigned account's failed current
    authorization is the first error. The outer transaction rolls back the full
    ledger, including when model fuel runs out before the authorization decision. -/
def source_account_caller_rejected : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    ∀ (artifact : LinkedLedger.Artifact 28), artifact ∈ registry →
      artifact.bytes = LendingRelease.controller →
    ∀
    (_pinned : artifact.hash = SupplyPaused.releasedControllerHash)
    (_entryChecked : SupplyExport.controllerSupplyEntryChecked artifact.loaded.core = true)
    (_pauseChecked : SupplyExport.controllerSupplyPauseEntryChecked artifact.loaded.core = true)
    (_branchChecked : SupplyPause.controllerSupplyPauseBranchChecked artifact.loaded.core = true)
    (_readerChecked : PauseReader.controllerPauseReaderChecked artifact.loaded.core = true)
    (_builderChecked : PauseKeyBuilder.controllerPauseKeyBuilderChecked artifact.loaded.core = true)
    (_balance : BalanceRequest.controllerBalanceRequestsChecked artifact.loaded.core = true)
    (_vectorImport : BalanceRequest.controllerBalanceVectorImportChecked artifact.loaded.core = true)
    (_memoryExport : artifact.loaded.core.exports.any (fun item => item.name == "memory" &&
      item.kind == .memory && item.index == 0) = true)
    (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request)
    (inst : VM.Instance) (initial : GuestLedger.State) (args : SupplyExport.Arguments) (memory : MemoryState)
    (_name : request.functionName = "supply")
    (_prepared : GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic = .ok (args.words, initial))
    (_resolved : LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact))
    (_linked : LinkedLedger.link artifact.loaded.core = .ok ())
    (_initialized : VM.instantiate artifact.loaded.core = .ok inst)
    (_abi : LinkedLedger.checkExport artifact.loaded.core request.functionName args.words.size = .ok ())
    (_stack : inst.globals[0]? = some (.i32 16384))
    (_visible : inst.memory = some memory) (_memorySize : memory.bytes.size = 65536)
    (_literal : PauseSymbol.PauseBytes memory) (_room : initial.objects.size < 2^31)
    (_callerTagged : args.caller &&& 255 = 77)
    (_decodable : SupplyExport.DecodableAccountId artifact.loaded.core initial.objects args.account)
    (_spokeTagged : args.spoke &&& 255 = 4) (_assetsTagged : args.assets &&& 255 = 75)
    (_authorizationChecked : SupplyAuthorization.controllerSupplyAuthorizationChecked artifact.loaded.core = true)
    (caller : GuestObjects.Account) (_callerAccount : GuestObjects.readAccount initial.objects args.caller = .ok caller)
    (_unsigned : initial.signedAuthorization = none)
    (_denied : SourceAccountAuth.authorize initial.auth caller .current = .error .invalidAction)
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (_unpaused : flag.getD false = false)
    (_canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (_stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)),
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
          (.error .outOfFuel, ledger))

end LendingController.SupplyCallerAuthSpec
