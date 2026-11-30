import EndpointAudit
import LendingRelease
import DeploymentCreation

namespace LendingPriceAggregator.PriceDeploymentNoGrantSpec

open SorobanLean.Host

/-- In decoded source-account creation, an account deployer with no grant
    cannot reach the selected release artifact's constructor. -/
def deployment_no_deployer_grant : Prop :=
  LendingVerification.ForExactRegistry
    [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
      LendingRelease.priceAggregator] 28 fun registry =>
    ∀ (artifact : LinkedLedger.Artifact 28), artifact ∈ registry →
      artifact.bytes = LendingRelease.priceAggregator →
    ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
      (ledger : GuestLedger.LedgerState) (deployer : SourceAccountAuth.Account)
      (salt : BitVec 256) (owner : StrKey.Address),
      Transaction.step (LinkedLedger.runHostFunction registry ctx fuel maxChildDepth) ledger
        (.createContractV2 (DeploymentCreation.request deployer salt artifact owner) []) =
      (.error (.hostError 9 6), ledger)

end LendingPriceAggregator.PriceDeploymentNoGrantSpec
