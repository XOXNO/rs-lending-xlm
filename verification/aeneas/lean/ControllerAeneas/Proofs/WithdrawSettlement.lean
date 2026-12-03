import ControllerAeneas.Proofs.Model
import ControllerAeneas.Proofs.SpokeUsage

/-!
Controller withdrawal reconciliation after the Pool returns its mutation.
The SDK storage and event effects are supplied by the linked ledger model.
-/

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs

private theorem withdrawal_index_clone (index : types.MarketIndexRaw) :
    types.MarketIndexRaw.Insts.CoreCloneClone.clone index = ok index := by
  cases index
  simp [types.MarketIndexRaw.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneI128.clone]

theorem withdrawal_outcome_exact (mutation : types.PoolPositionMutation) :
    positions.LegOutcome.Insts.CoreConvertFromShared0PoolPositionMutation.from mutation =
      ok ⟨mutation.position.scaled_amount, mutation.market_index, mutation.actual_amount⟩ := by
  simp [positions.LegOutcome.Insts.CoreConvertFromShared0PoolPositionMutation.from,
    ray_from_same, withdrawal_index_clone]

/-- The extracted Controller merge caches the Pool's index and computes the
same share debit for the held position and the spoke's supply counter. -/
theorem prepare_withdraw_merge_exact (env : aeneas_soroban_shim.Env)
    (account : types.Account) (market : types.HubAssetKey) (outcome : positions.LegOutcome)
    (cache : context.Context) (raw : types.AccountPositionRaw) (usage : types.SpokeUsageRaw)
    (held : mapLookup account.supply_positions market = some raw)
    (remaining : 0 ≤ outcome.new_scaled.val)
    (withinHoldings : outcome.new_scaled.val ≤ raw.scaled_amount.val) :
    ∃ original debit indexes,
      positions.get_supply_position_or_panic env account market = ok original ∧
      positions.withdraw_settlement.prepare_withdraw_merge env account market outcome cache =
        ok (({ original with scaled_amount := outcome.new_scaled }, debit), { cache with market_indexes := indexes }) ∧
      aeneas_soroban_shim.Map.set cache.market_indexes market outcome.market_index = ok indexes ∧
      debit.val = raw.scaled_amount.val - outcome.new_scaled.val ∧
      ((usage.supplied_scaled_ray.val < debit.val →
        spoke_usage.exit_usage_row env .Supply usage debit = fail .assertionFailure) ∧
      (debit.val ≤ usage.supplied_scaled_ray.val →
        ∃ next, spoke_usage.exit_usage_row env .Supply usage debit = ok next ∧
          next.supplied_scaled_ray.val = usage.supplied_scaled_ray.val -
            (raw.scaled_amount.val - outcome.new_scaled.val) ∧
          next.borrowed_scaled_ray = usage.borrowed_scaled_ray)) := by
  have marketClone : types.HubAssetKey.Insts.CoreCloneClone.clone market = ok market := by
    cases market
    simp [types.HubAssetKey.Insts.CoreCloneClone.clone, lift, core.clone.impls.CloneU32.clone,
      aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone]
  obtain ⟨original, converted, shares, _⟩ := spec_imp_eq_ok (account_position_from_spec raw)
  have read : positions.get_supply_position_or_panic env account market = ok original := by
    simp [positions.get_supply_position_or_panic, marketClone, map_get_eq, held,
      core.option.Option.unwrap_or_else, core.convert.IntoFrom.into, converted]
  obtain ⟨debit, subtracted, difference⟩ := spec_imp_eq_ok
    (sz_ray_checked_sub_val env original.scaled_amount outcome.new_scaled remaining (shares ▸ withinHoldings))
  rw [shares] at difference
  obtain ⟨indexes, stored⟩ : ∃ indexes,
      aeneas_soroban_shim.Map.set cache.market_indexes market outcome.market_index = ok indexes := by
    unfold aeneas_soroban_shim.Map.set
    split <;> exact ⟨_, rfl⟩
  refine ⟨original, debit, indexes, read, ?_, stored, difference, ?_⟩
  · simp [positions.withdraw_settlement.prepare_withdraw_merge, read, context.Context.put_market_index,
      marketClone, withdrawal_index_clone, stored, subtracted]
  · obtain ⟨rejected, accepted⟩ := SpokeUsage.exit_usage_row_spec env .Supply usage debit (by omega)
    refine ⟨rejected, fun fits => ?_⟩
    obtain ⟨next, written, exactCounter, framedBorrow⟩ := spec_imp_eq_ok (accepted fits)
    exact ⟨next, written, by simpa only [SpokeUsage.selectedUsage, difference] using exactCounter, framedBorrow⟩

open Classical in
/-- The extracted finish removes a fully closed position or writes the
remaining position with its final risk parameters. The accounting context
is unchanged by the event-recording extraction shim. -/
theorem finish_withdraw_merge_exact (account : types.Account) (action : events.PositionAction)
    (market : types.HubAssetKey) (outcome : positions.LegOutcome)
    (position : types.AccountPosition) (cache : context.Context) :
    positions.withdraw_settlement.finish_withdraw_merge account action market outcome position cache =
      (do
        let row ← supply_position.supply_position_row position
        let entries ← match row with
          | none => ok ((account.supply_positions : List _).filter (fun entry => decide (entry.1 ≠ market)))
          | some value => aeneas_soroban_shim.Map.set account.supply_positions market value
        ok ({ account with supply_positions := entries }, cache)) := by
  simp only [positions.withdraw_settlement.finish_withdraw_merge, update_or_remove_supply_position_exact,
    context.Context.record_supply_position_update, Std.bind_assoc, bind_ok]
  rfl

open Classical in
/-- Settling one market leaves the opening share row of every other market
available to the next withdrawal leg. -/
theorem updated_supply_preserves_other_market
    {account after : types.Account} {market other : types.HubAssetKey} {position : types.AccountPosition}
    (distinct : market ≠ other)
    (ran : supply_position.update_or_remove_supply_position account market position = ok after) :
    mapLookup after.supply_positions other = mapLookup account.supply_positions other := by
  rw [update_or_remove_supply_position_exact, supply_position_row_exact] at ran
  by_cases zero : position.scaled_amount = 0#i128
  · simp only [zero, ite_true, bind_ok, ok.injEq] at ran
    subst after
    unfold mapLookup
    rw [List.find?_filter]
    congr 2
    funext row
    by_cases queried : row.1 = other
    · simp [queried, distinct.symm]
    · simp [queried]
  · simp only [zero, ite_false, bind_ok, aeneas_soroban_shim.Map.set] at ran
    split at ran
    · simp only [bind_ok, ok.injEq] at ran
      subst after
      unfold mapLookup
      rw [List.find?_map]
      have predicate (raw : types.AccountPositionRaw) :
          ((fun row : types.HubAssetKey × types.AccountPositionRaw => decide (row.1 = other)) ∘
            (fun row => if row.1 = market then (market, raw) else row)) =
            (fun row => decide (row.1 = other)) := by
        funext row
        by_cases edited : row.1 = market <;> simp [edited, distinct]
      rw [predicate]
      cases found : (account.supply_positions : List _).find? (fun row => decide (row.1 = other)) with
      | none => rfl
      | some row =>
        have matched : row.1 = other := by simpa using List.find?_some found
        simp [matched, distinct.symm]
    · simp only [bind_ok, ok.injEq] at ran
      subst after
      simp [mapLookup, List.find?_append, distinct]

noncomputable def heldSupplyShares (account : types.Account) (market : types.HubAssetKey) : I128 :=
  ((mapLookup account.supply_positions market).map (·.scaled_amount)).getD 0#i128

open Classical in
/-- The modeled map returns the exact encoded row, or absence after removal. -/
theorem updated_supply_has_exact_row {account after : types.Account} {market : types.HubAssetKey}
    {position : types.AccountPosition} {row : Option types.AccountPositionRaw}
    (encoded : supply_position.supply_position_row position = ok row)
    (ran : supply_position.update_or_remove_supply_position account market position = ok after) :
    mapLookup after.supply_positions market = row := by
  rw [update_or_remove_supply_position_exact, encoded, bind_ok] at ran
  cases row with
  | none =>
    simp only [bind_ok, ok.injEq] at ran
    subst after
    simp [mapLookup, List.find?_eq_none.mpr]
  | some raw =>
    simp only [aeneas_soroban_shim.Map.set] at ran
    split at ran
    · rename_i present
      simp only [bind_ok, ok.injEq] at ran
      subst after
      simp only [mapLookup, List.find?_map]
      have predicate :
          ((fun row : types.HubAssetKey × types.AccountPositionRaw => decide (row.1 = market)) ∘
            (fun row => if row.1 = market then (market, raw) else row)) =
            (fun row => decide (row.1 = market)) := by
        funext row
        by_cases edited : row.1 = market <;> simp [edited]
      rw [predicate]
      cases found : (account.supply_positions : List _).find? (fun row => decide (row.1 = market)) with
      | none =>
        obtain ⟨entry, member, matched⟩ := List.any_eq_true.mp present
        exact False.elim (List.find?_eq_none.mp found entry member matched)
      | some entry =>
        have same : entry.1 = market := by simpa using List.find?_some found
        simp [same]
    · rename_i absent
      simp only [bind_ok, ok.injEq] at ran
      subst after
      have empty := List.find?_eq_none.mpr (List.any_eq_false.mp (Bool.eq_false_of_not_eq_true absent))
      simp [mapLookup, List.find?_append, empty]


/-- Reading a settled market gives the returned balance, with a deleted
position representing zero shares. -/
theorem updated_supply_has_scaled_shares
    {account after : types.Account} {market : types.HubAssetKey} {position : types.AccountPosition}
    (ran : supply_position.update_or_remove_supply_position account market position = ok after) :
    heldSupplyShares after market = position.scaled_amount := by
  unfold heldSupplyShares
  rw [updated_supply_has_exact_row (supply_position_row_exact position) ran]
  split <;> simp_all

open Classical in
theorem updated_supply_preserves_unique_markets
    {account after : types.Account} {market : types.HubAssetKey} {position : types.AccountPosition}
    (ran : supply_position.update_or_remove_supply_position account market position = ok after)
    (unique : ((account.supply_positions : List _).map Prod.fst).Nodup) :
    ((after.supply_positions : List _).map Prod.fst).Nodup := by
  rw [update_or_remove_supply_position_exact, supply_position_row_exact] at ran
  by_cases zero : position.scaled_amount = 0#i128
  · simp only [zero, ite_true, bind_ok, ok.injEq] at ran
    subst after
    exact unique.sublist (List.filter_sublist.map Prod.fst)
  · simp only [zero, ite_false, bind_ok, aeneas_soroban_shim.Map.set] at ran
    split at ran
    · simp only [bind_ok, ok.injEq] at ran
      subst after
      change (List.map Prod.fst (List.map _ _)).Nodup
      rw [List.map_map]
      convert unique using 2
      funext row
      by_cases same : row.1 = market <;> simp [same]
    · rename_i absent
      simp only [bind_ok, ok.injEq] at ran
      subst after
      simp only [List.map_append, List.map_cons, List.map_nil]
      apply List.nodup_append'.mpr
      refine ⟨unique, by simp, ?_⟩
      intro key existsKey single
      have same : key = market := by simpa using single
      subst key
      obtain ⟨row, member, matching⟩ := List.mem_map.mp existsKey
      exact absent (List.any_eq_true.mpr ⟨row, member, by simp [matching]⟩)

end ControllerAeneas.Proofs
