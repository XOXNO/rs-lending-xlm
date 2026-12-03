import ControllerAeneas.Proofs.SupplyRefresh
import SourceBranches.ControllerRepayEntry

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.SupplyRefresh (returned_from_bind)
open SourceBranches.ControllerRepayEntry (fundRepayAction fundRepayActions)

namespace SourceBranches.ControllerRepayAdmission

private theorem funded_market {env account caller pool cache payment next action}
    (ran : fundRepayAction env account caller pool cache payment = ok (next, action)) :
    action.hub_asset = payment.1 := by
  unfold fundRepayAction at ran
  obtain ⟨_, _, ran⟩ := returned_from_bind ran
  obtain ⟨_, _, ran⟩ := returned_from_bind ran
  obtain ⟨_, _, ran⟩ := returned_from_bind ran
  exact (congrArg (fun (result : context.Context × types.PoolAction) => result.2.hub_asset)
    (Result.ok_injective ran)).symm

private theorem funded_markets {env account caller pool after funded actions}
    (payments : List (types.HubAssetKey × I128)) (cache : context.Context)
    (prior : List types.PoolAction)
    (ran : fundRepayActions env account caller pool payments cache prior = ok (after, funded, actions)) :
    actions.map types.PoolAction.hub_asset = prior.map types.PoolAction.hub_asset ++ payments.map Prod.fst := by
  induction payments generalizing cache prior with
  | nil =>
    have same := congrArg (fun (result : types.Account × context.Context × List types.PoolAction) => result.2.2)
      (Result.ok_injective ran)
    change prior = actions at same
    simp [← same]
  | cons payment rest ih =>
    rw [fundRepayActions] at ran
    obtain ⟨⟨next, action⟩, reached, ran⟩ := returned_from_bind ran
    rw [ih next (prior ++ [action]) ran]
    simp [funded_market reached, List.append_assoc]

/-- Ordinary Repay with admitted typed observations succeeds, settles every
normalized market in order, and preserves the account outside its debt rows.
The linked Pool accounting splits each measured receipt into its booked
amount and refundable excess. -/
def repayAdmitted : Prop :=
  ∀ env caller id payments aggregated account cache funded actions mutations after afterCache
    usageWritten emitted,
    aeneas_soroban_shim.Address.require_auth caller = ok () →
    storage.is_flash_loan_ongoing env = ok false →
    payment_legs.aggregate_positive_payments env payments = ok aggregated →
    storage.get_account_borrow_only env id = ok account →
    context.Context.new env = ok cache →
    aggregated.length < 2 ^ 32 →
    fundRepayActions env account caller poolAddress aggregated cache [] = ok (account, funded, actions) →
    List.Forall₂ ControllerPositionCoverage.PoolAccountedRepay actions mutations →
    external.pool.pool_repay_call env poolAddress caller actions = ok mutations →
    (actions.zip mutations).foldlM
      (ControllerAeneas.Proofs.mergeRepayMutation env .Repay) (account, funded) = ok (after, afterCache) →
    context.Context.persist_spoke_usage afterCache = ok usageWritten →
    storage.set_debt_positions env id after.borrow_positions = ok () →
    storage.renew_user_account env id = ok () →
    context.Context.emit_position_batch usageWritten id after = ok emitted →
    positions.repay_entry.process_repay env caller id payments = ok () ∧
    after = { account with borrow_positions := after.borrow_positions } ∧
    (∃ debits, ControllerAeneas.Proofs.repaymentUsageDebits env account (actions.zip mutations) =
      ok (after, debits) ∧ debits.map Prod.fst = aggregated.map Prod.fst) ∧
    List.Forall₂ (fun action mutation => ∃ refund : I128,
      0 ≤ mutation.actual_amount.val ∧ 0 ≤ refund.val ∧
      mutation.actual_amount.val + refund.val = action.amount.val ∧
      0 ≤ mutation.position.scaled_amount.val ∧
      mutation.position.scaled_amount.val ≤ action.position.scaled_amount.val) actions mutations

theorem repay_admitted : repayAdmitted := by
  intro env caller id payments aggregated account cache funded actions mutations after afterCache
    usageWritten emitted authorized inactive normalized loaded opened bounds measured linked
    poolReturned merged usage debt renewed published
  have keys : actions.map types.PoolAction.hub_asset = aggregated.map Prod.fst := by
    simpa using funded_markets aggregated cache [] measured
  have lengthEq : actions.length = aggregated.length := by simpa using congrArg List.length keys
  have authorizedEntry : risk.validation.entry_auth.require_authorized_caller env caller = ok () := by
    simp [risk.validation.entry_auth.require_authorized_caller,
      risk.validation.entry_auth.require_not_flash_loaning, authorized, inactive, massert]
  have encodedLength : ∃ size, aeneas_soroban_shim.Vec.len actions = ok size := by
    unfold aeneas_soroban_shim.Vec.len UScalar.tryMk
    have fits := UScalar.tryMkOpt_eq .U32 actions.length
    cases converted : UScalar.tryMkOpt .U32 actions.length with
    | none =>
      rw [converted] at fits
      exact (fits (by simpa [UScalar.inBounds, UScalarTy.numBits, lengthEq] using bounds)).elim
    | some size => exact ⟨size, rfl⟩
  obtain ⟨size, typedLength⟩ := encodedLength
  obtain ⟨accepted, frame, ⟨debits, replayed, ordered⟩, amounts⟩ :=
    ControllerRepayEntry.admitted_repay authorizedEntry normalized loaded opened
      rfl measured linked rfl poolReturned typedLength merged usage debt renewed published
  exact ⟨accepted, frame, ⟨debits, replayed, ordered.trans keys⟩, amounts⟩

end SourceBranches.ControllerRepayAdmission
