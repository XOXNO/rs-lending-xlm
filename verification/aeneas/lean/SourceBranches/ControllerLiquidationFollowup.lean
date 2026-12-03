import ControllerAeneas.Proofs.LiquidationVertical
import ControllerAeneas.Proofs.TransferSeizure
import ControllerAeneas.Proofs.SupplyRefresh

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs

namespace SourceBranches.ControllerLiquidationFollowup

private theorem repayment_preserves_collateral
    {env account liquidator actions cache mutations afterAccount afterCache}
    (returned : positions.debt_settlement.apply_repay_batch env account liquidator
      events.PositionAction.LiqRepay actions cache = ok (mutations, afterAccount, afterCache)) :
    afterAccount.supply_positions = account.supply_positions ∧
      afterAccount.spoke_id = account.spoke_id := by
  rw [apply_repay_batch_results_eq] at returned
  obtain ⟨⟨_, beforeMerge⟩, _, returned⟩ := SupplyRefresh.returned_from_bind returned
  obtain ⟨poolMutations, _, returned⟩ := SupplyRefresh.returned_from_bind returned
  obtain ⟨_, _, returned⟩ := SupplyRefresh.returned_from_bind returned
  obtain ⟨_, _, returned⟩ := SupplyRefresh.returned_from_bind returned
  obtain ⟨_, _, returned⟩ := SupplyRefresh.returned_from_bind returned
  obtain ⟨⟨merged, nextCache⟩, mergedBatch, returned⟩ := SupplyRefresh.returned_from_bind returned
  have accountExact : merged = afterAccount :=
    congrArg (fun (result : List types.PoolPositionMutation × types.Account × context.Context) =>
      result.2.1) (Result.ok_injective returned)
  have frame := repayment_merge_account_frame env events.PositionAction.LiqRepay
    (actions.zip poolMutations) account beforeMerge (out := (merged, nextCache)) mergedBatch
  subst afterAccount
  have collateral := congrArg types.Account.supply_positions frame
  have spoke := congrArg types.Account.spoke_id frame
  exact ⟨collateral, spoke⟩

private theorem scaled_market_is_planned {received planned : Int}
    {original permitted : List types.SeizeEntry}
    (scaled : List.Forall₂ (ScaledEntry received planned) original permitted) :
    ∀ entry ∈ permitted, ∃ prior ∈ original, entry.hub_asset = prior.hub_asset := by
  induction scaled with
  | nil => simp
  | @cons prior entry originals permitted head _ ih =>
    intro selected member
    rcases List.mem_cons.mp member with rfl | inTail
    · exact ⟨prior, by simp, head.1⟩
    · obtain ⟨earlier, found, key⟩ := ih selected inTail
      exact ⟨earlier, List.mem_cons_of_mem _ found, key⟩

private noncomputable abbrev repayAndScale (env : aeneas_soroban_shim.Env)
    (liquidator : aeneas_soroban_shim.Address) (account : types.Account) (cache : context.Context)
    (repaid : List types.RepayEntry) (seized : List types.SeizeEntry)
    (offered : Option (List (types.HubAssetKey × I128))) :
    Result (math.fp.Wad × types.Account × context.Context × List types.SeizeEntry) := do
  let (received, after, next) ← positions.liquidation.apply.apply_liquidation_repayments
    env liquidator account repaid offered cache
  let planned ← positions.liquidation.math.sum_repaid_usd env repaid
  let permitted ← positions.liquidation.math.scale_seizures_to_received env seized received planned
  ok (received, after, next, permitted)

/-- In the extracted Transfer component the successful repayment determines
the permitted seizures. Those rows carry into each ordered withdrawal the
target's actual collateral position and the exact requested amount and fee.
Pool execution begins at the liquidation-kind withdrawal boundary. -/
def transfer : Prop :=
  ∀ env liquidator account payments planCache plannedCache repayCache
    (plan : positions.liquidation.math.LiquidationPlan) offered pull,
    ((account.supply_positions : List (types.HubAssetKey × types.AccountPositionRaw)).map
      Prod.fst).Nodup →
    positions.liquidation.plan.build_liquidation_plan env account payments planCache =
      ok (plan, plannedCache) →
    (∀ entry ∈ plan.seized, spokeFlagsAllow account.spoke_id entry.hub_asset .SeizureLeg = true) →
    (∀ entry ∈ plan.repayment.repaid, ApplyLegWithPullOK account liquidator offered pull entry) →
    usdSum plan.repayment.repaid < 2^127 →
    (lsum (fun entry => creditForPull liquidator entry (pull entry)) plan.repayment.repaid <
      usdSum plan.repayment.repaid → ∀ entry ∈ plan.seized, SeizeEntryOk entry) →
    ∃ (received : math.fp.Wad) (actions : List types.PoolAction)
      (permitted : List types.SeizeEntry),
      received.val = lsum (fun entry => creditForPull liquidator entry (pull entry))
        plan.repayment.repaid ∧
      0 ≤ received.val ∧ received.val ≤ usdSum plan.repayment.repaid ∧
      List.Forall₂ (ActionFromPull liquidator pull) plan.repayment.repaid actions ∧
      (received.val = usdSum plan.repayment.repaid → permitted = plan.seized) ∧
      (received.val < usdSum plan.repayment.repaid →
        List.Forall₂ (ScaledEntry received.val (usdSum plan.repayment.repaid)) plan.seized permitted) ∧
      ∀ mutations afterRepay afterCache,
        positions.debt_settlement.apply_repay_batch env account liquidator events.PositionAction.LiqRepay
          actions repayCache = ok (mutations, afterRepay, afterCache) →
        ∃ withdrawals,
          List.Forall₂ (TransferActionOf account) permitted withdrawals ∧
          (do
            let (receipt, after, next, seized) ←
              repayAndScale env liquidator account repayCache plan.repayment.repaid plan.seized offered
            let (final, finalCache) ← positions.liquidation.apply.apply_liquidation_seizures
              env liquidator after seized next
            ok (receipt, final, finalCache)) =
          (do
            let (_, final, finalCache) ← positions.apply_withdraw_batch env afterRepay liquidator
              .Liquidation .LiqSeize withdrawals afterCache
            ok (received, final, finalCache))

theorem transfer_from_measured_plan : transfer := by
  intro env liquidator account payments planCache plannedCache repayCache plan offered pull
    keysUnique planned flags admitted fits validSeizures
  obtain ⟨received, actions, permitted, credit, nonnegative, capped, actionRows,
      full, short, prefixEq⟩ :=
    liquidation_measured_repayment_vertical_spec env liquidator account repayCache
      plan.repayment.repaid plan.seized offered pull admitted fits validSeizures
  refine ⟨received, actions, permitted, credit, nonnegative, capped, actionRows, full, short, ?_⟩
  intro mutations afterRepay afterCache returned
  obtain ⟨sameSupply, sameSpoke⟩ := repayment_preserves_collateral returned
  obtain ⟨plannedHoldings, _⟩ := build_liquidation_plan_seized_le_held env account payments
    planCache plannedCache plan keysUnique planned
  have origin : ∀ entry ∈ permitted, ∃ prior ∈ plan.seized, entry.hub_asset = prior.hub_asset := by
    by_cases fullyReceived : received.val = usdSum plan.repayment.repaid
    · intro entry member
      exact ⟨entry, full fullyReceived ▸ member, rfl⟩
    · exact scaled_market_is_planned (short (by omega))
  have flagsAfter : ∀ entry ∈ permitted,
      spokeFlagsAllow afterRepay.spoke_id entry.hub_asset .SeizureLeg = true := by
    intro entry member
    obtain ⟨prior, fromPlan, sameMarket⟩ := origin entry member
    rw [sameSpoke, sameMarket]
    exact flags prior fromPlan
  have holdingsAfter : ∀ entry ∈ permitted, ∃ position,
      mapLookup afterRepay.supply_positions entry.hub_asset = some position := by
    intro entry member
    obtain ⟨prior, fromPlan, sameMarket⟩ := origin entry member
    obtain ⟨position, found, _, _⟩ := plannedHoldings prior fromPlan
    exact ⟨position, by rwa [sameSupply, sameMarket]⟩
  obtain ⟨withdrawals, exactRows, transferEq⟩ :=
    apply_liquidation_seizures_eq env liquidator afterRepay permitted afterCache flagsAfter holdingsAfter
  have prefixReturned : repayAndScale env liquidator account repayCache plan.repayment.repaid
      plan.seized offered = ok (received, afterRepay, afterCache, permitted) := by
    exact prefixEq.trans (by simp [returned])
  refine ⟨withdrawals, ?_, ?_⟩
  · have sameRelation : TransferActionOf afterRepay = TransferActionOf account := by
      funext entry withdrawal
      unfold TransferActionOf
      rw [sameSupply]
    exact sameRelation ▸ exactRows
  · change Std.bind (repayAndScale env liquidator account repayCache plan.repayment.repaid
      plan.seized offered) _ = _
    rw [prefixReturned, bind_ok]
    change Std.bind (positions.liquidation.apply.apply_liquidation_seizures
      env liquidator afterRepay permitted afterCache) _ = _
    rw [transferEq, Std.bind_assoc]
    congr 1
    funext result
    obtain ⟨_, final, next⟩ := result
    change Std.bind (ok (final, next)) _ = _
    rw [bind_ok]
    rfl

end SourceBranches.ControllerLiquidationFollowup
