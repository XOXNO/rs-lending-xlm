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

/-- A nonempty grant list whose roots differ from the exact creation frame
    cannot authorize this request. A matching child node is insufficient at
    the fresh root. -/
private def deniesUnmatched (bytes : ByteArray) (registry : LinkedLedger.Registry 28) : Prop :=
  ∀ (artifact : LinkedLedger.Artifact 28), artifact ∈ registry → artifact.bytes = bytes →
  ∀ (ctx : GuestLedger.Context) (fuel maxChildDepth : Nat)
    (ledger : GuestLedger.LedgerState) (deployer : SourceAccountAuth.Account)
    (salt : BitVec 256) (args : List RuntimeVal) (grants : List (Auth.Tree RuntimeVal)),
    let request : ContractCreation.Request :=
      ⟨.fromAddress (.account deployer) salt, .wasm artifact.hash, args⟩
    grants ≠ [] →
    (∀ grant ∈ grants, grant.invocation ≠ CreationAuth.frame request (.account deployer)) →
    Transaction.step (LinkedLedger.runHostFunction registry ctx fuel maxChildDepth) ledger
      (.createContractV2 request grants) = (.error (.hostError 9 6), ledger)

def controllerUnmatched : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (deniesUnmatched LendingRelease.controller)

def poolUnmatched : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (deniesUnmatched LendingRelease.pool)

def positionNftUnmatched : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (deniesUnmatched LendingRelease.positionNft)

def priceAggregatorUnmatched : Prop :=
  ForExactRegistry [LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
    LendingRelease.priceAggregator] 28 (deniesUnmatched LendingRelease.priceAggregator)

end LendingVerification.DeploymentAuthRejectionSpec
