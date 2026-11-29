import PriceDeploymentNoGrantSpec

namespace LendingPriceAggregator.PriceDeploymentNoGrantProof

theorem deployment_no_deployer_grant :
    PriceDeploymentNoGrantSpec.deployment_no_deployer_grant := by
  intro registry _ artifact _ _ ctx fuel depth ledger deployer salt owner
  exact DeploymentCreation.no_deployer_grant registry ctx fuel depth ledger deployer salt artifact owner

end LendingPriceAggregator.PriceDeploymentNoGrantProof
