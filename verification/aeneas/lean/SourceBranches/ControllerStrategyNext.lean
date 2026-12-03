import SourceBranches.ControllerStrategyMarketGuards

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerStrategyNext

/-- At collateral repayment's route split, a nonempty swap is invalid only
on the same market. The Bytes observation belongs to the typed SDK boundary. -/
def collateralRepaySwapPayload : Prop :=
  ∀ (collateral debt : types.HubAssetKey) (swapPayloadEmpty : Bool)
    (netSettle externalSwap : Result Unit),
    (do
      let sameMarket ← types.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq collateral debt
      if sameMarket then
        massert (swapPayloadEmpty = true)
        netSettle
      else externalSwap) =
    if collateral.hub_id = debt.hub_id ∧ collateral.asset = debt.asset then
      if swapPayloadEmpty then netSettle else fail .assertionFailure
    else externalSwap

theorem collateral_repay_swap_payload : collateralRepaySwapPayload := by
  intro collateral debt swapPayloadEmpty netSettle externalSwap
  by_cases same : collateral.hub_id = debt.hub_id ∧ collateral.asset = debt.asset <;>
    cases swapPayloadEmpty <;>
    simp [SourceBranches.ControllerStrategyMarketGuards.market_eq, same, massert]

end SourceBranches.ControllerStrategyNext
