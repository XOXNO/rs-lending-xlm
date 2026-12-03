import ControllerAeneas.Proofs.SupplyRefresh
import SourceBranches.BorrowWithdraw

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.SupplyRefresh (returned_from_bind)
open FixedPoint.Spec FixedPoint.HalfUpSpec

namespace SourceBranches.WaveWithdrawPayout

abbrev Payment := types.HubAssetKey × I128

/-- Controller pairs the original Pool market with the returned actual payout. -/
def paidRow (pair : types.PoolWithdrawEntry × types.PoolPositionMutation) : Payment :=
  (pair.1.action.hub_asset, pair.2.actual_amount)

private theorem paid_loop_step iter paid :
    positions.withdraw_entry.settle_withdraw_loop1 iter paid = (do
      let step ← positions.withdraw_entry.settle_withdraw_loop1.body iter paid
      match step with
      | .done rows => ok rows
      | .cont (rest, rows) => positions.withdraw_entry.settle_withdraw_loop1 rest rows) := by
  conv => lhs; unfold positions.withdraw_entry.settle_withdraw_loop1; rw [loop]
  congr 1
  funext step
  cases step with
  | done rows => rfl
  | cont args => rcases args with ⟨_, _⟩; rfl

theorem payouts_in_order
    (entries : List types.PoolWithdrawEntry) (results : List types.PoolPositionMutation)
    (earlier : List Payment) :
    positions.withdraw_entry.settle_withdraw_loop1 ⟨entries, results⟩ earlier =
      ok (earlier ++ (entries.zip results).map paidRow) := by
  induction entries generalizing results earlier with
  | nil =>
    rw [paid_loop_step]
    simp [positions.withdraw_entry.settle_withdraw_loop1.body,
      core.iter.adapters.zip.Zip.Insts.CoreIterTraitsIteratorIteratorPair.next,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  | cons entry rest ih =>
    rw [paid_loop_step]
    cases results with
    | nil =>
      simp [positions.withdraw_entry.settle_withdraw_loop1.body,
        core.iter.adapters.zip.Zip.Insts.CoreIterTraitsIteratorIteratorPair.next,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
    | cons result tail =>
      simp [positions.withdraw_entry.settle_withdraw_loop1.body,
        core.iter.adapters.zip.Zip.Insts.CoreIterTraitsIteratorIteratorPair.next,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        aeneas_soroban_shim.Vec.push_back, ih, paidRow, List.append_assoc]

private theorem vec_size {α : Type} {rows : List α} {count : U32}
    (ran : aeneas_soroban_shim.Vec.len rows = ok count) :
    count.val = rows.length := by
  unfold aeneas_soroban_shim.Vec.len UScalar.tryMk at ran
  have bound := UScalar.tryMkOpt_eq .U32 rows.length
  cases decoded : UScalar.tryMkOpt .U32 rows.length with
  | none => simp [decoded, Result.ofOption] at ran
  | some value =>
    rw [decoded] at bound
    simp only [decoded, Result.ofOption, ok.injEq] at ran
    subst count
    exact bound.1

/-- Correspondence for one typed Pool leg. The Controller result must decode
the same successful Pool accounting outcome, including its amount and shares. -/
structure PoolLeg (entry : types.PoolWithdrawEntry) (mutation : types.PoolPositionMutation) where
  env : aeneas_pool_shim.Env
  request : pool_aeneas.types.pool.PoolWithdrawEntry
  cache : pool_aeneas.market_cache.Cache
  outcome : pool_aeneas.ops.withdraw.WithdrawOutcome
  rayValue : Int
  fullValue : Int
  floorValue : Int
  market : request.action.hub_asset.hub_id = entry.action.hub_asset.hub_id ∧
    request.action.hub_asset.asset = entry.action.hub_asset.asset
  requested : request.action.amount.val = entry.action.amount.val
  originalShares : request.action.position.scaled_amount.val = entry.action.position.scaled_amount.val
  fees : request.protocol_fee.val = entry.protocol_fee.val
  payout : outcome.mutation.actual_amount.val = mutation.actual_amount.val
  remainingShares : outcome.mutation.position.scaled_amount.val = mutation.position.scaled_amount.val
  synced : pool_aeneas.ops.synced_market env request.action.hub_asset = ok cache
  invariant : PoolAeneas.Proofs.PoolInv cache
  decimals : cache.params.asset_decimals.val ≤ 18
  evaluated : pool_aeneas.ops.withdraw.accounting env false request = ok outcome
  rayRounded : IsHalfUp
    (request.action.position.scaled_amount.val * cache.supply_index.val) (10 ^ 27) rayValue
  valueRounded : IsHalfUp rayValue (10 ^ (27 - cache.params.asset_decimals.val)) fullValue
  floored : IsFloor (request.action.position.scaled_amount.val * cache.supply_index.val)
    (10 ^ 27 * 10 ^ (27 - cache.params.asset_decimals.val)) floorValue

/-- On a paired child reply, the Controller forwards the Pool's partial
amount or the full position's floored payout. The full reply clears shares. -/
def PayoutCases (entries : List types.PoolWithdrawEntry) (results : List types.PoolPositionMutation)
    (paid : List Payment) : Prop :=
  ∀ entry mutation, (entry, mutation) ∈ entries.zip results → ∀ leg : PoolLeg entry mutation,
    paidRow (entry, mutation) ∈ paid ∧
    (entry.action.amount.val < leg.fullValue → mutation.actual_amount.val = entry.action.amount.val) ∧
    (leg.fullValue ≤ entry.action.amount.val →
      mutation.actual_amount.val = leg.floorValue ∧ mutation.position.scaled_amount.val = 0)

private theorem paired_payout_cases {entries results paid}
    (ordered : paid = (entries.zip results).map paidRow) : PayoutCases entries results paid := by
  intro entry mutation member leg
  refine ⟨ordered ▸ List.mem_map_of_mem member, ?_, ?_⟩
  · intro belowFull
    have below : leg.request.action.amount.val < leg.fullValue := leg.requested ▸ belowFull
    have payout := (SourceBranches.BorrowWithdraw.withdraw_partial leg.env false leg.request leg.cache
      leg.outcome leg.rayValue leg.fullValue leg.floorValue leg.synced leg.invariant leg.decimals
      leg.evaluated leg.rayRounded leg.valueRounded leg.floored below).1
    exact leg.payout.symm.trans (payout.trans leg.requested)
  · intro full
    have closes : leg.fullValue ≤ leg.request.action.amount.val := leg.requested ▸ full
    obtain ⟨shares, payout⟩ :=
      SourceBranches.BorrowWithdraw.withdraw_full_close leg.env false leg.request leg.cache
        leg.outcome leg.rayValue leg.fullValue leg.floorValue leg.synced leg.invariant leg.decimals
        leg.evaluated leg.rayRounded leg.valueRounded leg.floored closes
    exact ⟨leg.payout.symm.trans payout, leg.remainingShares.symm.trans shares⟩

/-- A returned settlement determines the prepared entries, the actual child
reply and the exactly paired Controller output. -/
def Settlement (env : aeneas_soroban_shim.Env) (account : types.Account)
    (recipient : aeneas_soroban_shim.Address) (aggregate : List Payment)
    (cache : context.Context) (paid : List Payment) (after : types.Account) (ready : context.Context) :
    Prop :=
  ∃ (before : types.Account) (beforeCache : context.Context)
    (entries : List types.PoolWithdrawEntry) (results : List types.PoolPositionMutation),
    positions.withdraw_entry.settle_withdraw_loop0 aggregate env account cache [] =
      ok (before, beforeCache, entries) ∧
    positions.apply_withdraw_batch env before recipient .Normal .Withdraw entries beforeCache =
      ok (results, after, ready) ∧
    results.length = entries.length ∧
    paid = (entries.zip results).map paidRow ∧
    PayoutCases entries results paid

theorem settled_payouts {env account recipient aggregate cache paid after ready}
    (ran : positions.withdraw_entry.settle_withdraw env account recipient aggregate cache =
      ok (paid, after, ready)) : Settlement env account recipient aggregate cache paid after ready := by
  simp only [positions.withdraw_entry.settle_withdraw, aeneas_soroban_shim.Vec.new,
    aeneas_soroban_shim.Vec.iter, bind_ok] at ran
  obtain ⟨⟨before, beforeCache, entries⟩, prepared, ran⟩ := returned_from_bind ran
  obtain ⟨⟨results, nextAccount, nextCache⟩, settled, ran⟩ := returned_from_bind ran
  obtain ⟨resultCount, resultSize, ran⟩ := returned_from_bind ran
  obtain ⟨entryCount, entrySize, ran⟩ := returned_from_bind ran
  obtain ⟨_, asserted, ran⟩ := returned_from_bind ran
  have countEqual : resultCount = entryCount := by
    by_contra mismatch
    simp [massert, mismatch] at asserted
  have paired : results.length = entries.length :=
    (vec_size resultSize).symm.trans (countEqual ▸ vec_size entrySize)
  simp only [core.iter.traits.iterator.Iterator.zip.trait_default,
    core.iter.traits.iterator.Iterator.zip.default,
    core.iter.traits.collect.IntoIterator.Blanket.into_iter,
    bind_ok, payouts_in_order, List.nil_append] at ran
  simp only [ok.injEq, Prod.mk.injEq] at ran
  obtain ⟨rfl, rfl, rfl⟩ := ran
  exact ⟨before, beforeCache, entries, results, prepared, settled, paired, rfl, paired_payout_cases rfl⟩

/-- Successful typed Withdraw passes caller and recipient checks, settles
the ordered Pool batch, then passes post-Pool solvency and finalization
before returning the measured Pool payout list. -/
def admitted : Prop :=
  ∀ env caller id (withdrawals : List Payment) recipient paid,
    positions.withdraw_entry.process_withdraw env caller id withdrawals recipient = ok paid →
    ∃ (original settled finalAccount : types.Account) (started ready merged finalCache : context.Context)
      (aggregated : List Payment) (restamped : Bool),
      let destination := recipient.getD caller
      risk.validation.entry_auth.require_authorized_caller env caller = ok () ∧
      storage.get_account env id = ok original ∧
      account_store.require_owner_or_delegate env id caller original.owner = ok () ∧
      context.Context.new env = ok started ∧
      positions.recipient.require_external_recipient env started destination = ok ready ∧
      payment_legs.aggregate_positive_payments env withdrawals = ok aggregated ∧
      Settlement env original destination aggregated ready paid settled merged ∧
      positions.enforce_post_pool_solvency env merged settled = ok (restamped, finalCache, finalAccount) ∧
      (∃ cache, positions.finalize.finalize_position_flow env id finalAccount finalCache .Supply true = ok cache)

theorem admitted_from_typed_success : admitted := by
  intro env caller id withdrawals recipient paid ran
  have recipientExact :
      core.option.Option.unwrap_or_else
        positions.withdraw_entry.process_withdraw.closure.Insts.CoreOpsFunctionFnOnceTupleAddress
        recipient caller = ok (recipient.getD caller) := by
    cases recipient <;> simp [core.option.Option.unwrap_or_else,
      positions.withdraw_entry.process_withdraw.closure.Insts.CoreOpsFunctionFnOnceTupleAddress.call_once,
      aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone]
  rw [positions.withdraw_entry.process_withdraw] at ran
  obtain ⟨⟨⟩, callerOk, ran⟩ := returned_from_bind ran
  obtain ⟨original, loaded, ran⟩ := returned_from_bind ran
  obtain ⟨⟨⟩, entitled, ran⟩ := returned_from_bind ran
  simp only [recipientExact, bind_ok] at ran
  obtain ⟨started, initialized, ran⟩ := returned_from_bind ran
  obtain ⟨ready, recipientOk, ran⟩ := returned_from_bind ran
  obtain ⟨aggregate, normalized, ran⟩ := returned_from_bind ran
  obtain ⟨⟨payout, settled, merged⟩, settlement, ran⟩ := returned_from_bind ran
  obtain ⟨⟨restamped, finalCache, finalAccount⟩, solvent, ran⟩ := returned_from_bind ran
  obtain ⟨cache, finalized, ran⟩ := returned_from_bind ran
  have same := Result.ok_injective ran
  subst paid
  exact ⟨original, settled, finalAccount, started, ready, merged, finalCache, aggregate, restamped,
    callerOk, loaded, entitled, initialized, recipientOk, normalized, settled_payouts settlement,
    solvent, cache, finalized⟩

end SourceBranches.WaveWithdrawPayout
