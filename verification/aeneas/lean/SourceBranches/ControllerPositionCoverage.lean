import ControllerAeneas.Proofs.Repayment
import PoolAeneas.Proofs.RepayVertical

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs

namespace SourceBranches.ControllerPositionCoverage

private def poolAction (action : types.PoolAction) : pool_aeneas.types.pool.PoolAction :=
  ⟨⟨action.position.scaled_amount⟩, action.amount, ⟨action.hub_asset.hub_id, action.hub_asset.asset⟩⟩

private def controllerMutation (mutation : pool_aeneas.types.pool.PoolPositionMutation) :
    types.PoolPositionMutation :=
  ⟨⟨mutation.position.scaled_amount⟩,
    ⟨mutation.market_index.borrow_index, mutation.market_index.supply_index⟩,
    mutation.actual_amount, mutation.asset_decimals⟩

/-- The typed mutation returned for one Controller action comes from the
generated Pool accounting on the same position, asset and measured amount. -/
def PoolAccountedRepay (action : types.PoolAction) (mutation : types.PoolPositionMutation) : Prop :=
  ∃ env cache outcome,
    pool_aeneas.ops.synced_market env (poolAction action).hub_asset = ok cache ∧
    PoolAeneas.Proofs.PoolInv cache ∧ cache.params.asset_decimals.val ≤ 18 ∧
    pool_aeneas.ops.repay.accounting env (poolAction action) = ok outcome ∧
    mutation = controllerMutation outcome.mutation

/-- Successful Pool accounting determines the exact booked and refundable
shares of the measured receipt and cannot create borrower debt shares. -/
private theorem repay_receipt {action mutation} (linked : PoolAccountedRepay action mutation) :
    ∃ refund : I128,
      0 ≤ mutation.actual_amount.val ∧ 0 ≤ refund.val ∧
      mutation.actual_amount.val + refund.val = action.amount.val ∧
      0 ≤ mutation.position.scaled_amount.val ∧
      mutation.position.scaled_amount.val ≤ action.position.scaled_amount.val := by
  obtain ⟨env, cache, outcome, synced, valid, decimals, ran, rfl⟩ := linked
  have exactAmounts := PoolAeneas.Proofs.repay_accounting_summary_nofit
    env (poolAction action) cache synced valid decimals outcome ran
  exact ⟨outcome.overpayment, exactAmounts.bookedNonnegative, exactAmounts.overpaymentNonnegative,
    exactAmounts.receiptConservation, exactAmounts.newPositionNonnegative, exactAmounts.newPositionAtMostOld⟩

/-- The typed Controller batch applies exactly the linked Pool mutations.
The returned account changes only its debt map, and each measured receipt
is split into booked repayment and refund along the same ordered batch. -/
theorem linked_repay_batch_accounting {env payer action account cache pool beforeMerge after afterCache count}
    {actions : List types.PoolAction} {mutations : List types.PoolPositionMutation}
    (paired : List.Forall₂ PoolAccountedRepay actions mutations)
    (poolRead : context.Context.cached_pool_address cache = ok (pool, beforeMerge))
    (poolReturned : external.pool.pool_repay_call env pool payer actions = ok mutations)
    (typedLength : aeneas_soroban_shim.Vec.len actions = ok count)
    (merged : (actions.zip mutations).foldlM (mergeRepayMutation env action) (account, beforeMerge) =
      ok (after, afterCache)) :
    positions.debt_settlement.apply_repay_batch env account payer action actions cache =
      ok (mutations, after, afterCache) ∧
    after = { account with borrow_positions := after.borrow_positions } ∧
    (∃ debits, repaymentUsageDebits env account (actions.zip mutations) = ok (after, debits) ∧
      debits.map Prod.fst = (actions.zip mutations).map (fun leg => leg.1.hub_asset)) ∧
    List.Forall₂ (fun requested booked => ∃ refund : I128,
      0 ≤ booked.actual_amount.val ∧ 0 ≤ refund.val ∧
      booked.actual_amount.val + refund.val = requested.amount.val ∧
      0 ≤ booked.position.scaled_amount.val ∧
      booked.position.scaled_amount.val ≤ requested.position.scaled_amount.val) actions mutations := by
  have resultLength : aeneas_soroban_shim.Vec.len mutations = ok count := by
    simpa only [aeneas_soroban_shim.Vec.len, ← paired.length_eq] using typedLength
  refine ⟨?_, repayment_merge_account_frame env action _ account beforeMerge merged,
    repayment_usage_debits_from_merge env action _ account beforeMerge merged, paired.imp ?_⟩
  · simp [apply_repay_batch_results_eq, poolRead, poolReturned, resultLength, typedLength, massert, merged]
  · intro _ _ leg
    exact repay_receipt leg

/-- The generated debt-only finalizer persists usage first, then writes the
repaid account's debt map, renews its TTL and publishes its position batch. -/
theorem finalize_repay_effect_order (env : aeneas_soroban_shim.Env) (id : U64)
    (account : types.Account) (cache : context.Context) :
    positions.finalize.finalize_position_flow env id account cache .Debt false = (do
      let written ← context.Context.persist_spoke_usage cache
      storage.set_debt_positions env id account.borrow_positions
      storage.renew_user_account env id
      context.Context.emit_position_batch written id account) := by
  simp [positions.finalize.finalize_position_flow, positions.finalize.persist_account_positions,
    core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    positions.finalize.PositionSides.Insts.CoreCmpPartialEqPositionSides.eq,
    positions.finalize.PositionSides.read_discriminant, Std.bind_assoc]

end SourceBranches.ControllerPositionCoverage
