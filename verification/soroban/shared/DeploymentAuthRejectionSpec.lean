import EndpointAudit
import LendingRelease

namespace LendingVerification.DeploymentAuthRejectionSpec

open SorobanLean.Host

/-- The deployer's source-account authorization is required before instance
    staging or any constructor invocation, for every decoded argument list. -/
private def deniesCreation (bytes : ByteArray) (registry : LinkedLedger.Registry 28) : Prop :=
  ∀ (artifact : LinkedLedger.Artifact 28), artifact ∈ registry → artifact.bytes = bytes →
  ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (deployer : SourceAccountAuth.Account)
    (salt : BitVec 256) (args : List RuntimeVal),
    Transaction.step (LinkedLedger.runHostFunction registry ctx fuel maxChildDepth) ledger
      (.createContractV2 ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, args⟩ []) =
    (.error (.hostError 9 6), ledger)

def controller : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (deniesCreation LendingRelease.controller)

def pool : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (deniesCreation LendingRelease.pool)

def positionNft : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (deniesCreation LendingRelease.positionNft)

end LendingVerification.DeploymentAuthRejectionSpec
