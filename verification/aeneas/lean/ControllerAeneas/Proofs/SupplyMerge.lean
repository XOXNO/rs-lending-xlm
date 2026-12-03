import ControllerAeneas.Proofs.WithdrawSettlement
import ControllerAeneas.Proofs.SupplyRefresh
import ControllerAeneas.Proofs.SupplyMergeBatch

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.SupplyMerge

/-- The source computes usage from the Pool's new shares and the old
Controller holding. The event uses the entry's measured amount and the
returned index. The same refreshed position feeds the event and map update. -/
theorem merge_supply_leg_effects (env callerAccount action mutation cache) :
    positions.supply_deposit.merge_supply_leg env callerAccount action mutation cache = (do
      let (listing, listed) ← context.Context.require_spoke_asset cache
        callerAccount.spoke_id action.hub_asset
      let old ← types.Account.get_or_create_supply_position callerAccount action.hub_asset listing
      let indexed ← context.Context.put_market_index listed action.hub_asset mutation.market_index
      let (_, riskCache, riskPosition) ← risk.supply_refresh.refresh_supply_risk_params env
        indexed callerAccount action.hub_asset
        { old with scaled_amount := mutation.position.scaled_amount } listing .FullTuple
      let delta ← math.fp.Ray.checked_sub mutation.position.scaled_amount env old.scaled_amount
      let usage ← context.Context.apply_spoke_entry riskCache callerAccount.spoke_id .Supply
        action.hub_asset delta mutation.market_index mutation.asset_decimals
      let buffered ← context.Context.record_supply_position_update usage .Supply action.hub_asset
        mutation.market_index.supply_index action.amount riskPosition
      let stored ← supply_position.update_or_remove_supply_position callerAccount
        action.hub_asset riskPosition
      ok (stored, buffered)) := by
  simp only [positions.supply_deposit.merge_supply_leg,
    withdrawal_outcome_exact, positions.apply_leg_usage, Std.bind_assoc, bind_ok]

/-- Accounting after a successful source merge. A zero Pool balance means
the row can be removed. Other market balances are preserved. -/
theorem merge_supply_leg_credits_pool
    {env account action mutation cache after afterCache}
    (merged : positions.supply_deposit.merge_supply_leg env account action mutation cache =
      ok (after, afterCache)) :
    ∃ position, position.scaled_amount = mutation.position.scaled_amount ∧
    supply_position.update_or_remove_supply_position account action.hub_asset position = ok after ∧
    heldSupplyShares after action.hub_asset = mutation.position.scaled_amount ∧
    (∀ other, action.hub_asset ≠ other →
      mapLookup after.supply_positions other = mapLookup account.supply_positions other) := by
  rw [merge_supply_leg_effects] at merged
  obtain ⟨⟨listing, listed⟩, _, merged⟩ := SupplyRefresh.returned_from_bind merged
  obtain ⟨old, _, merged⟩ := SupplyRefresh.returned_from_bind merged
  obtain ⟨indexed, _, merged⟩ := SupplyRefresh.returned_from_bind merged
  obtain ⟨⟨changed, riskCache, riskPosition⟩, refreshed, merged⟩ := SupplyRefresh.returned_from_bind merged
  obtain ⟨delta, _, merged⟩ := SupplyRefresh.returned_from_bind merged
  obtain ⟨usage, _, merged⟩ := SupplyRefresh.returned_from_bind merged
  obtain ⟨buffered, _, merged⟩ := SupplyRefresh.returned_from_bind merged
  obtain ⟨stored, written, merged⟩ := SupplyRefresh.returned_from_bind merged
  have same := congrArg Prod.fst (Result.ok_injective merged)
  dsimp at same
  subst after
  have shares := SupplyRefresh.refresh_preserves_shares refreshed
  exact ⟨riskPosition, shares, written, (updated_supply_has_scaled_shares written).trans shares,
    fun _ different => updated_supply_preserves_other_market different written⟩

open SupplyMergeBatch

private theorem fold_preserves_unrelated_market
    {env start finish} (rows : List MergePair) (market : types.HubAssetKey)
    (other : ∀ row ∈ rows, row.1.action.hub_asset ≠ market)
    (ran : rows.foldlM (mergeSupplyRow env) start = ok finish) :
    mapLookup finish.1.supply_positions market = mapLookup start.1.supply_positions market := by
  induction rows generalizing start with
  | nil =>
    simp [List.foldlM_nil, pure] at ran
    subst finish
    rfl
  | cons row rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨next, merged, tail⟩ := SupplyRefresh.returned_from_bind ran
    obtain ⟨_, _, _, _, unchanged⟩ := merge_supply_leg_credits_pool
      (show positions.supply_deposit.merge_supply_leg env start.1 row.1.action row.2 start.2 = ok next
        from merged)
    exact (ih (fun otherRow member => other otherRow (List.mem_cons_of_mem _ member)) tail).trans
      (unchanged market (other row (List.mem_cons_self ..)))

private theorem fold_credits_each_market {env start finish}
    (rows : List MergePair) (unique : (rows.map (·.1.action.hub_asset)).Nodup)
    (ran : rows.foldlM (mergeSupplyRow env) start = ok finish) :
    ∀ row ∈ rows, heldSupplyShares finish.1 row.1.action.hub_asset = row.2.position.scaled_amount := by
  induction rows generalizing start with
  | nil => simp
  | cons head rest ih =>
    rw [List.foldlM_cons] at ran
    obtain ⟨next, merged, tail⟩ := SupplyRefresh.returned_from_bind ran
    have ⟨distinct, restUnique⟩ := List.nodup_cons.mp unique
    intro row member
    rcases List.mem_cons.mp member with rfl | inRest
    · obtain ⟨_, _, _, shares, _⟩ := merge_supply_leg_credits_pool
        (show positions.supply_deposit.merge_supply_leg env start.1 row.1.action row.2 start.2 = ok next
          from merged)
      have frame := fold_preserves_unrelated_market rest row.1.action.hub_asset
        (fun later inside same => by
          apply distinct
          simpa only [same] using List.mem_map_of_mem (f := fun row : MergePair => row.1.action.hub_asset) inside)
        tail
      simpa only [heldSupplyShares, frame] using shares
    · exact ih restUnique tail row inRest

/-- After a successful merge of distinct markets, every returned Pool balance
is the Controller balance for its paired funded market. -/
theorem merge_supply_batch_credits_pool
    {env account cache after afterCache}
    {entries : List types.PoolSupplyEntry} {results : List types.PoolPositionMutation}
    (fits : entries.length < 2 ^ 32) (aligned : results.length = entries.length)
    (unique : ((entries.zip results).map (·.1.action.hub_asset)).Nodup)
    (ran : positions.supply_deposit.merge_supply_batch env account entries results cache =
      ok (after, afterCache)) :
    ∀ row ∈ entries.zip results,
      heldSupplyShares after row.1.action.hub_asset = row.2.position.scaled_amount := by
  rw [merge_supply_batch_outcome fits (aligned.trans_lt fits), ite_eq_left aligned] at ran
  exact fold_credits_each_market _ unique ran

end ControllerAeneas.Proofs.SupplyMerge
