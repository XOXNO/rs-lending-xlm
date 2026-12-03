import ControllerAeneas.Proofs.Model
import ControllerAeneas.Proofs.SupplyPayments
import ControllerAeneas.Proofs.SupplyRefresh
import ControllerAeneas.Proofs.SupplyRiskOrder

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.SupplyRiskLoad

/-- Market keys requested by the generated valuation, in supply then debt
order. A key held on both sides is included twice. -/
def portfolioKeys
    (supply : aeneas_soroban_shim.Map types.HubAssetKey types.AccountPositionRaw)
    (debt : aeneas_soroban_shim.Map types.HubAssetKey types.DebtPositionRaw) :
    List types.HubAssetKey :=
  supply.map Prod.fst ++ debt.map Prod.fst

/-- Once production's initial cache load supplies every portfolio key,
valuation from the initial cache is exactly valuation from the loaded
cache. This equality preserves all valuation outcomes, including errors. -/
theorem risk_totals_after_load (env start loaded supply debt)
    (loadedFromStart :
      context.Context.load_markets start (portfolioKeys supply debt) = ok loaded)
    (serves : ∀ key ∈ portfolioKeys supply debt, Serves loaded key) :
    risk.totals.calculate_account_risk_totals env start supply debt =
      risk.totals.calculate_account_risk_totals env loaded supply debt := by
  have loadedAgain := load_markets_cached loaded (portfolioKeys supply debt) serves
  unfold portfolioKeys at loadedFromStart loadedAgain
  simp only [risk.totals.calculate_account_risk_totals,
    risk.totals.calculate_account_risk_totals_body, aeneas_soroban_shim.Map.keys,
    risk.totals.portfolio_hub_keys, aeneas_soroban_shim.Vec.append, bind_ok,
    loadedFromStart, loadedAgain]

/-- The extracted health decision values the supply map with exactly the
provided threshold override and the original debt map. The context it
returns is the one returned by that valuation. -/
theorem clears_min_hf_exact
    {env cache account market position threshold row hypothetical totals valued}
    (encoded :
      types.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
        { position with liquidation_threshold := threshold } = ok row)
    (inserted : aeneas_soroban_shim.Map.set account.supply_positions market row = ok hypothetical)
    (valuation :
      risk.totals.calculate_account_risk_totals env cache hypothetical account.borrow_positions =
        ok (totals, valued)) :
    risk.supply_refresh.clears_min_hf env cache account market position threshold =
      ok (decide (1050000000000000000 ≤ totals.health_factor.val), valued) := by
  simp [risk.supply_refresh.clears_min_hf, aeneas_soroban_shim.Map.Insts.CoreCloneClone.clone,
    SupplyPayments.clone_key, core.convert.IntoFrom.into, encoded, inserted,
    risk.supply_refresh.health_factor, valuation, SupplyRefresh.hypothetical_health_gate]

/-- The valuation theorem can be supplied for a fully loaded cache, while
the production call still starts from the original cache. -/
theorem clears_min_hf_after_load
    {env start loaded account market position threshold row hypothetical totals valued}
    (encoded :
      types.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
        { position with liquidation_threshold := threshold } = ok row)
    (inserted : aeneas_soroban_shim.Map.set account.supply_positions market row = ok hypothetical)
    (loadedFromStart :
      context.Context.load_markets start (portfolioKeys hypothetical account.borrow_positions) =
        ok loaded)
    (serves : ∀ key ∈ portfolioKeys hypothetical account.borrow_positions, Serves loaded key)
    (valuation :
      risk.totals.calculate_account_risk_totals env loaded hypothetical account.borrow_positions =
        ok (totals, valued)) :
    risk.supply_refresh.clears_min_hf env start account market position threshold =
      ok (decide (1050000000000000000 ≤ totals.health_factor.val), valued) := by
  apply clears_min_hf_exact encoded inserted
  rwa [risk_totals_after_load env start loaded hypothetical account.borrow_positions
    loadedFromStart serves]

/-- The extracted health decision agrees with an observed valuation when
both caches serve the same portfolio values, irrespective of row order. -/
theorem clears_min_hf_after_matching_load
    {env observedEnv start loaded observed account market position threshold row hypothetical supply debt
      totals valued}
    (encoded :
      types.AccountPositionRaw.Insts.CoreConvertFromShared0AccountPosition.from
        { position with liquidation_threshold := threshold } = ok row)
    (inserted : aeneas_soroban_shim.Map.set account.supply_positions market row = ok hypothetical)
    (loadedFromStart :
      context.Context.load_markets start (portfolioKeys hypothetical account.borrow_positions) =
        ok loaded)
    (serves : ∀ key ∈ portfolioKeys hypothetical account.borrow_positions, Serves loaded key)
    (supplyOrder : List.Perm supply hypothetical)
    (debtOrder : List.Perm debt account.borrow_positions)
    (sameMarkets : ∀ key ∈ portfolioKeys supply debt, SupplyRiskOrder.MarketValuesAgree observed loaded key)
    (supplyOK : ∀ entry ∈ supply, RawSupplyOK observed entry)
    (debtOK : ∀ entry ∈ debt, RawDebtOK observed entry)
    (supplyFits : lsum (rCeil observed) supply < 2^127)
    (debtFits : lsum (rDebt .Ceil observed) debt < 2^127)
    (valuation :
      risk.totals.calculate_account_risk_totals observedEnv observed supply debt = ok (totals, valued)) :
    risk.supply_refresh.clears_min_hf env start account market position threshold =
      ok (decide (1050000000000000000 ≤ totals.health_factor.val), loaded) ∧ valued = observed := by
  have onSupply entry (member : entry ∈ supply) :
      SupplyRiskOrder.MarketValuesAgree observed loaded entry.1 :=
    sameMarkets _ (List.mem_append_left _ (List.mem_map_of_mem member))
  have onDebt entry (member : entry ∈ debt) :
      SupplyRiskOrder.MarketValuesAgree observed loaded entry.1 :=
    sameMarkets _ (List.mem_append_right _ (List.mem_map_of_mem member))
  obtain ⟨_, observedRun, sourceRun⟩ :=
    SupplyRiskOrder.risk_totals_matching_markets observedEnv env observed loaded supplyOrder debtOrder
      onSupply onDebt supplyOK debtOK supplyFits debtFits
  obtain ⟨sameTotals, sameCache⟩ := Prod.mk.inj (Result.ok_injective (observedRun.symm.trans valuation))
  rw [sameTotals] at sourceRun
  exact ⟨clears_min_hf_after_load encoded inserted loadedFromStart serves sourceRun, sameCache.symm⟩

end ControllerAeneas.Proofs.SupplyRiskLoad
