import SourceBranches.WaveControllerAccountGuards

open Aeneas Aeneas.Std Result controller_aeneas
open controller_aeneas.paused_entry.operations.positions (settle_borrow settle_borrow_loop0 settle_borrow_loop1)

namespace SourceBranches.WaveControllerBorrowSettlement

/-- Borrow lowers each normalized request against the live debt map, calls
the selected Pool with the exact recipient, checks the response length,
then merges mutations in the same order as the request. -/
theorem borrow_batch_order (env : aeneas_soroban_shim.Env) (account : types.Account)
    (recipient : aeneas_soroban_shim.Address) (payments : List (types.HubAssetKey × I128))
    (cache : context.Context) :
    settle_borrow env account recipient payments cache = (do
      let (pool, ready) ← context.Context.cached_pool_address cache
      let requests ← settle_borrow_loop0 payments account []
      let replies ← external.pool.pool_borrow_call env pool recipient requests
      let replyCount ← aeneas_soroban_shim.Vec.len replies
      let requestCount ← aeneas_soroban_shim.Vec.len requests
      massert (replyCount = requestCount)
      let requested ← aeneas_soroban_shim.Vec.iter requests
      let received ← aeneas_soroban_shim.Vec.iter replies
      let paired ← core.iter.traits.iterator.Iterator.zip.trait_default
        (aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator types.PoolBorrowEntry)
        (core.iter.traits.collect.IntoIterator.Blanket
          (aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator types.PoolPositionMutation))
        requested received
      settle_borrow_loop1 paired env account ready) := by
  simp [settle_borrow, aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Vec.iter]

/-- Every public Borrow outcome follows this checked source sequence. The
recipient is resolved from the public argument and the same recipient
receives the Pool payout. Only post-Borrow solvency success reaches final
writes. A risk restamp persists both portfolios, otherwise only debt. -/
def admittedBorrowOutcome : Prop :=
  ∀ env caller id payments recipientArg,
    paused_entry.borrow env caller id payments recipientArg = (do
      pausable.when_not_paused env
      risk.validation.entry_auth.require_authorized_caller env caller
      let account ← storage.get_account env id
      account_store.require_owner_or_delegate env id caller account.owner
      let recipient := recipientArg.getD caller
      let cache ← context.Context.new env
      let ready ← positions.recipient.require_external_recipient env cache recipient
      let normalized ← payment_legs.aggregate_positive_payments env payments
      let listed ← positions.validate_position_entry_gates env account normalized ready .Borrow
      let (borrowed, next) ← settle_borrow env account recipient normalized listed
      let (restamped, finalCache, finalAccount) ← positions.enforce_post_pool_solvency env next borrowed
      let sides ← if restamped then ok positions.finalize.PositionSides.Both else ok positions.finalize.PositionSides.Debt
      let _ ← positions.finalize.finalize_position_flow env id finalAccount finalCache sides false
      ok ())

theorem admitted_borrow_outcome : admittedBorrowOutcome := by
  intro env caller id payments recipientArg
  cases recipientArg <;>
    simp [paused_entry.borrow, paused_entry.operations.positions.process_borrow,
      core.option.Option.unwrap_or_else,
      paused_entry.operations.positions.process_borrow.closure.Insts.CoreOpsFunctionFnOnceTupleAddress.call_once,
      aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, Option.getD]

end SourceBranches.WaveControllerBorrowSettlement
