import EndpointAudit
import LendingRelease
import SupplyPublicBatch

namespace LendingController.SupplyEmptyPaymentsSpec

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply

/-- A prepared public Supply with an unsigned source-account grant, inactive
guards and a decoded empty vector reaches InvalidPayments. The trace witnesses
the modeled fuel required for the exact error and full outer rollback. -/
def source_account_empty_payments : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    ∀ (artifact : LinkedLedger.Artifact 28), artifact ∈ registry →
      artifact.bytes = LendingRelease.controller →
    ∀
    (_pinned : artifact.hash = SupplyPaused.releasedControllerHash)
    (_aggregationChecked : SupplyAggregation.controllerSupplyAggregationChecked artifact.loaded.core = true)
    (_failChecked : ContractError.failWrapperChecked ContractError.controllerSite artifact.loaded.core = true)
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
    (_literal : PauseSymbol.PauseBytes memory) (_room : initial.objects.size + 2 < 2^31)
    (_callerTagged : args.caller &&& 255 = 77)
    (_decodable : SupplyExport.DecodableAccountId artifact.loaded.core initial.objects args.account)
    (_spokeTagged : args.spoke &&& 255 = 4) (_assetsTagged : args.assets &&& 255 = 75)
    (_authorizationChecked : SupplyAuthorization.controllerSupplyAuthorizationChecked artifact.loaded.core = true)
    (_flashGuardChecked : SupplyFlashRead.controllerSupplyFlashGuardChecked artifact.loaded.core = true)
    (_flashBuilderChecked : SupplyFlashBuilder.controllerFlashBuilderChecked artifact.loaded.core = true)
    (_flashLiteral : SymbolCodec.newFromLinearMemory (some memory) 17423 16 = .ok SupplyFlashSymbol.label)
    (_flashReadable : Storage.enforce ctx.storage (ctx.storage.slot .temporary SupplyFlashSymbol.key) .readOnly = .ok ())
    (_flashAbsent : initial.store (ctx.storage.slot .temporary SupplyFlashSymbol.key) = none)
    (caller : GuestObjects.Account) (_callerAccount : GuestObjects.readAccount initial.objects args.caller = .ok caller)
    (_unsigned : initial.signedAuthorization = none)
    (authorized : SourceAccountAuth.State)
    (_grant : SourceAccountAuth.authorize initial.auth caller .current = .ok authorized)
    (flag : Option Bool) (source : Option (BitVec 64)) (deadline : Option UInt32)
    (_assetVector : GuestObjects.vectorEntries initial.objects args.assets = .ok [])
    (_unpaused : flag.getD false = false)
    (_canonical : ∀ value, flag = some value → PauseStorage.CanonicalBoolSource value source)
    (_stored : initial.store (ctx.storage.slot .instance PauseStorage.key) =
      flag.map (fun value => ⟨⟨.bool value, source⟩, deadline⟩)),
    let callback := LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx
      (LinkedLedger.runChild registry ctx fuel maxChildDepth)
    LinkedLedger.codeHash artifact.bytes = SupplyPaused.releasedControllerHash ∧
    ∃ entryTail steps final,
      VM.Terminates (VM.step artifact.loaded.core callback {})
        (SupplyExport.entryState inst initial args entryTail) steps (.error (.hostError 0 16)) final ∧
      final.host.auth = authorized ∧ final.host.events = initial.events ∧ final.host.classic = initial.classic ∧
      (steps ≤ fuel →
        LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 0 16) ∧
        Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
          (.error (.hostError 0 16), ledger))

end LendingController.SupplyEmptyPaymentsSpec
