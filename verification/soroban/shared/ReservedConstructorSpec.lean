import EndpointAudit
import LendingRelease

namespace LendingVerification.ReservedConstructorSpec

open SorobanLean.Host

/-- A public call using the constructor symbol is rejected even when the
    target instance is bound to the checked release executable. The error
    precedes guest argument decoding and any use of the supplied grants. -/
private def rejects (bytes : ByteArray) (registry : LinkedLedger.Registry 28) : Prop :=
  ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (args : List RuntimeVal)
    (grants : List (Auth.Tree RuntimeVal)),
    Storage.valueAt ledger.contractTtl (ContractTtl.slot (.instance ctx.contractId)) =
      some (.instance (.wasm (LinkedLedger.codeHash bytes))) →
    Transaction.step (LinkedLedger.runExport registry ctx fuel maxChildDepth)
      ledger ⟨"__constructor", args, grants⟩ = (.error (.hostError 2 6), ledger)

def controller : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (rejects LendingRelease.controller)

def pool : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (rejects LendingRelease.pool)

def positionNft : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (rejects LendingRelease.positionNft)

end LendingVerification.ReservedConstructorSpec
