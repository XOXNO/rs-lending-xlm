import EndpointAudit
import LendingRelease
import SupplyPaused

namespace LendingController.SupplyPausedSpec

open SorobanLean.Host
open SorobanLean.Wasm hiding Value
open LendingSupply
open LendingVerification.AccountIdDecoder

/-- For a successfully prepared public Supply invocation with an admitted
    account id and canonical true pause slot, the checked release stops
    before caller authorization and validates full transaction rollback. -/
def controller_paused : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    ∀ (artifact : LinkedLedger.Artifact 28), artifact ∈ registry →
      artifact.bytes = LendingRelease.controller →
      artifact.hash = 0x53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b →
      SupplyPaused.controllerSupplyPausedChecked artifact.loaded.core = true →
    ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
      (ledger : GuestLedger.LedgerState) (request : GuestLedger.Request)
      (initial : GuestLedger.State) (args : SupplyExport.Arguments) (inst : VM.Instance),
      request.functionName = "supply" →
      GuestLedger.prepare ctx ledger.store request ledger.contractTtl ledger.classic =
        .ok (args.words, initial) →
      LinkedLedger.resolve registry ctx initial = .ok (.wasm artifact) →
      LinkedLedger.link artifact.loaded.core = .ok () →
      VM.instantiate artifact.loaded.core = .ok inst →
      LinkedLedger.checkExport artifact.loaded.core request.functionName args.words.size = .ok () →
      initial.objects.size < 2^31 →
      args.caller &&& 255 = 77 →
      ((inlineChecked artifact.loaded.core = true ∧ Integer.wrapI64 args.account &&& 255 = 6) ∨
        ∃ account, objectChecked artifact.loaded.core = true ∧ Value.rawTag args.account = 64 ∧
          GuestObjects.readU64 initial.objects args.account = .ok account) →
      args.spoke &&& 255 = 4 →
      args.assets &&& 255 = 75 →
    ∀ (source : Option (BitVec 64)) (deadline : Option UInt32),
      (source = none ∨ source = some (Value.fromBool true)) →
      initial.store (ctx.storage.slot .instance (.vector [.symbol "Paused".toUTF8])) =
        some ⟨⟨.bool true, source⟩, deadline⟩ →
      let callback := LinkedLedger.contractFrameHost 28 artifact.loaded.core ctx
        (LinkedLedger.runChild registry ctx fuel maxChildDepth)
      ∃ entryTail requiredFuel stopped,
        VM.Terminates (VM.step artifact.loaded.core callback {})
          (SupplyExport.entryState inst initial args entryTail) requiredFuel (.error (.hostError 0 1000)) stopped ∧
        stopped.host.auth = initial.auth ∧
        stopped.host.signedAuthorization = initial.signedAuthorization ∧
        stopped.host.delegatedAuth = initial.delegatedAuth ∧
        stopped.host.events = initial.events ∧
        stopped.host.classic = initial.classic ∧
        (requiredFuel ≤ fuel →
          LinkedLedger.runExport registry ctx fuel maxChildDepth ledger request = .error (.hostError 0 1000) ∧
          Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth) ledger request =
            (.error (.hostError 0 1000), ledger))

end LendingController.SupplyPausedSpec
