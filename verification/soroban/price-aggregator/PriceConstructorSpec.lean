import EndpointAudit
import LendingRelease

namespace LendingPriceAggregator.PriceConstructorSpec

open SorobanLean.Host

/-- An ordinary public invocation of the reserved constructor fails before the
    target, argument list, or authorization grants are used. A rejection
    carries no committed invocation result and preserves the entire ledger. -/
def direct_constructor_call : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
      (ledger : GuestLedger.LedgerState) (args : List RuntimeVal)
      (grants : List (Auth.Tree RuntimeVal)),
      Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth)
        ledger ⟨"__constructor", args, grants⟩ = (.error (.hostError 2 6), ledger)

end LendingPriceAggregator.PriceConstructorSpec
