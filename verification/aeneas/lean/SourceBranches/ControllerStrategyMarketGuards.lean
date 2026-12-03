import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerStrategyMarketGuards

/-- The extracted key comparison tests both the hub and the token. -/
theorem market_eq (left right : types.HubAssetKey) :
    types.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq left right =
      ok (decide (left.hub_id = right.hub_id ∧ left.asset = right.asset)) := by
  by_cases sameHub : left.hub_id = right.hub_id <;>
    by_cases sameAsset : left.asset = right.asset <;>
    simp [types.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq,
      aeneas_soroban_shim.Address.Insts.CoreCmpPartialEqAddress.eq, sameHub, sameAsset]

/-- The comparison underlying the reached swap and Multiply-mode market guards checks the
hub and the token. Equal keys reject before the route's continuation. -/
def distinctMarket : Prop :=
  ∀ (oldKey newKey : types.HubAssetKey) (continuation : Result Unit),
    (do
      let same ← types.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq oldKey newKey
      massert (same = false)
      continuation) =
    if oldKey.hub_id = newKey.hub_id ∧ oldKey.asset = newKey.asset
    then fail .assertionFailure
    else continuation

theorem distinct_market : distinctMarket := by
  intro oldKey newKey continuation
  by_cases same : oldKey.hub_id = newKey.hub_id ∧ oldKey.asset = newKey.asset <;>
    simp [market_eq, same, massert]

/-- Rust `!=` is the derived key trait's default negation of its equality
result, with that comparison's effects kept in order. -/
theorem market_ne_eq (oldKey newKey : types.HubAssetKey) :
    (types.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey).ne oldKey newKey =
      (do
        let same ← types.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq oldKey newKey
        ok (!same)) := rfl

end SourceBranches.ControllerStrategyMarketGuards
