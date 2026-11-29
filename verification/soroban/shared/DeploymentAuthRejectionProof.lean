import DeploymentCreation
import DeploymentAuthRejectionSpec

namespace LendingVerification.DeploymentAuthRejectionProof

theorem controller : DeploymentAuthRejectionSpec.controller := by
  intro registry _ artifact _ _ ctx fuel depth ledger deployer salt args
  exact LendingPriceAggregator.DeploymentCreation.account_creation_without_grant
    registry ctx fuel depth ledger deployer salt artifact args

theorem pool : DeploymentAuthRejectionSpec.pool := by
  intro registry _ artifact _ _ ctx fuel depth ledger deployer salt args
  exact LendingPriceAggregator.DeploymentCreation.account_creation_without_grant
    registry ctx fuel depth ledger deployer salt artifact args

theorem positionNft : DeploymentAuthRejectionSpec.positionNft := by
  intro registry _ artifact _ _ ctx fuel depth ledger deployer salt args
  exact LendingPriceAggregator.DeploymentCreation.account_creation_without_grant
    registry ctx fuel depth ledger deployer salt artifact args

end LendingVerification.DeploymentAuthRejectionProof
