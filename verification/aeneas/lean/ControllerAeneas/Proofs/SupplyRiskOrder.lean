import ControllerAeneas.Proofs.Totals

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.SupplyRiskOrder

private theorem lsum_perm {α : Type} {first second : List α}
    (permuted : first.Perm second) (value : α → Int) :
    lsum value first = lsum value second :=
  (permuted.map value).sum_eq

/-- Both contexts answer the same price and index lookups for this market. -/
def MarketValuesAgree (first second : context.Context) (key : types.HubAssetKey) : Prop :=
  mapLookup first.token_prices key.asset = mapLookup second.token_prices key.asset ∧
    mapLookup first.market_indexes key = mapLookup second.market_indexes key

theorem MarketValuesAgree.serves {first second : context.Context} {key : types.HubAssetKey}
    (agree : MarketValuesAgree first second key) (ready : Serves first key) :
    Serves second key := by
  simpa only [Serves, ← agree.1, ← agree.2] using ready

private theorem MarketValuesAgree.projections {first second : context.Context} {key : types.HubAssetKey}
    (agree : MarketValuesAgree first second key) :
    priceOf first key.asset = priceOf second key.asset ∧
      supplyIndexOf first key = supplyIndexOf second key ∧
      borrowIndexOf first key = borrowIndexOf second key := by
  simp only [priceOf, supplyIndexOf, borrowIndexOf, agree.1, agree.2, and_self]

private theorem lsum_agrees {α : Type} {first second : List α} (order : first.Perm second)
    {left right : α → Int} (values : ∀ row ∈ first, left row = right row) :
    lsum left first = lsum right second := by
  unfold lsum
  rw [List.map_congr_left values]
  exact lsum_perm order right

/-- Generated risk valuation depends on the price and index lookups for
the portfolio. Each run retains its own cache, including its row order. -/
theorem risk_totals_matching_markets (env otherEnv : aeneas_soroban_shim.Env)
    (cache other : context.Context)
    {supply reorderedSupply : aeneas_soroban_shim.Map types.HubAssetKey types.AccountPositionRaw}
    {debt reorderedDebt : aeneas_soroban_shim.Map types.HubAssetKey types.DebtPositionRaw}
    (supplyOrder : List.Perm supply reorderedSupply)
    (debtOrder : List.Perm debt reorderedDebt)
    (supplyMarkets : ∀ row ∈ supply, MarketValuesAgree cache other row.1)
    (debtMarkets : ∀ row ∈ debt, MarketValuesAgree cache other row.1)
    (supplyOK : ∀ row ∈ supply, RawSupplyOK cache row)
    (debtOK : ∀ row ∈ debt, RawDebtOK cache row)
    (supplyFits : lsum (rCeil cache) supply < 2^127)
    (debtFits : lsum (rDebt .Ceil cache) debt < 2^127) :
    ∃ totals,
      risk.totals.calculate_account_risk_totals env cache supply debt = ok (totals, cache) ∧
      risk.totals.calculate_account_risk_totals otherEnv other reorderedSupply reorderedDebt =
        ok (totals, other) := by
  have reorderedSupplyOK : ∀ row ∈ reorderedSupply, RawSupplyOK other row := by
    intro row member
    have original := supplyOrder.mem_iff.mpr member
    have agree := supplyMarkets row original
    obtain ⟨price, supplyIndex, _⟩ := agree.projections
    obtain ⟨ready, value, bounds⟩ := supplyOK row original
    exact ⟨agree.serves ready, by rwa [← price, ← supplyIndex], bounds⟩
  have reorderedDebtOK : ∀ row ∈ reorderedDebt, RawDebtOK other row := by
    intro row member
    have original := debtOrder.mem_iff.mpr member
    have agree := debtMarkets row original
    obtain ⟨price, _, borrowIndex⟩ := agree.projections
    obtain ⟨ready, value⟩ := debtOK row original
    exact ⟨agree.serves ready, by rwa [← price, ← borrowIndex]⟩
  have supplyBound : lsum (rCeil other) reorderedSupply < 2^127 := by
    rw [← lsum_agrees supplyOrder (left := rCeil cache)]
    · exact supplyFits
    · intro row member
      obtain ⟨price, index, _⟩ := (supplyMarkets row member).projections
      simp only [rCeil, price, index]
  have debtSum : lsum (rDebt .Ceil cache) debt = lsum (rDebt .Ceil other) reorderedDebt := by
    apply lsum_agrees debtOrder
    intro row member
    obtain ⟨price, _, index⟩ := (debtMarkets row member).projections
    simp only [rDebt, price, index]
  have debtBound : lsum (rDebt .Ceil other) reorderedDebt < 2^127 :=
    debtSum ▸ debtFits
  obtain ⟨⟨before, beforeCache⟩, beforeRan, beforeSameCache, beforeCollateral, beforeLtv,
      beforeWeighted, beforeDebt, beforeHealth⟩ :=
    spec_imp_eq_ok (calculate_account_risk_totals_spec env cache supply debt
      supplyOK debtOK supplyFits debtFits)
  obtain ⟨⟨after, afterCache⟩, afterRan, afterSameCache, afterCollateral, afterLtv,
      afterWeighted, afterDebt, afterHealth⟩ :=
    spec_imp_eq_ok (calculate_account_risk_totals_spec otherEnv other reorderedSupply reorderedDebt
      reorderedSupplyOK reorderedDebtOK supplyBound debtBound)
  have collateralSum : lsum (rHU cache) supply = lsum (rHU other) reorderedSupply := by
    apply lsum_agrees supplyOrder
    intro row member
    obtain ⟨price, index, _⟩ := (supplyMarkets row member).projections
    simp only [rHU, price, index]
  have ltvSum : lsum (rLtv cache) supply = lsum (rLtv other) reorderedSupply := by
    apply lsum_agrees supplyOrder
    intro row member
    obtain ⟨price, index, _⟩ := (supplyMarkets row member).projections
    simp only [rLtv, rFloor, price, index]
  have weightedSum : lsum (rLt cache) supply = lsum (rLt other) reorderedSupply := by
    apply lsum_agrees supplyOrder
    intro row member
    obtain ⟨price, index, _⟩ := (supplyMarkets row member).projections
    simp only [rLt, rFloor, price, index]
  have collateral : before.total_collateral = after.total_collateral :=
    IScalar.eq_of_val_eq (beforeCollateral.trans
      (collateralSum.trans afterCollateral.symm))
  have ltv : before.ltv_collateral = after.ltv_collateral :=
    IScalar.eq_of_val_eq (beforeLtv.trans
      (ltvSum.trans afterLtv.symm))
  have weighted : before.weighted_collateral = after.weighted_collateral :=
    IScalar.eq_of_val_eq (beforeWeighted.trans
      (weightedSum.trans afterWeighted.symm))
  have owed : before.total_debt = after.total_debt :=
    IScalar.eq_of_val_eq (beforeDebt.trans (debtSum.trans afterDebt.symm))
  have health : before.health_factor = after.health_factor := by
    apply IScalar.eq_of_val_eq
    rw [beforeHealth, afterHealth, debtSum, weightedSum]
  have totalsEqual : before = after := by
    cases before
    cases after
    simpa only [risk.totals.AccountRiskTotals.mk.injEq] using
      And.intro collateral ⟨ltv, weighted, owed, health⟩
  change beforeCache = cache at beforeSameCache
  change afterCache = other at afterSameCache
  exact ⟨before, by simpa only [beforeSameCache] using beforeRan,
    by simpa only [afterSameCache, ← totalsEqual] using afterRan⟩

/-- Reordering a portfolio in one cache preserves all valuation totals. -/
theorem risk_totals_permuted (env : aeneas_soroban_shim.Env) (cache : context.Context)
    {supply reorderedSupply : aeneas_soroban_shim.Map types.HubAssetKey types.AccountPositionRaw}
    {debt reorderedDebt : aeneas_soroban_shim.Map types.HubAssetKey types.DebtPositionRaw}
    (supplyOrder : List.Perm supply reorderedSupply)
    (debtOrder : List.Perm debt reorderedDebt)
    (supplyOK : ∀ row ∈ supply, RawSupplyOK cache row)
    (debtOK : ∀ row ∈ debt, RawDebtOK cache row)
    (supplyFits : lsum (rCeil cache) supply < 2^127)
    (debtFits : lsum (rDebt .Ceil cache) debt < 2^127) :
    ∃ totals,
      risk.totals.calculate_account_risk_totals env cache supply debt = ok (totals, cache) ∧
      risk.totals.calculate_account_risk_totals env cache reorderedSupply reorderedDebt =
        ok (totals, cache) :=
  risk_totals_matching_markets env env cache cache supplyOrder debtOrder (fun _ _ => ⟨rfl, rfl⟩)
    (fun _ _ => ⟨rfl, rfl⟩) supplyOK debtOK supplyFits debtFits

end ControllerAeneas.Proofs.SupplyRiskOrder
