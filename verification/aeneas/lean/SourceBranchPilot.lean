import ControllerAeneas.Proofs.SupplyPayments
import PoolAeneas.Proofs.SupplyVertical
import PoolAeneas.Proofs.RepayVertical

/-!
Reviewed contracts for the first financial source branches. The proofs bind
the production extraction, including Aeneas's abstract error tags. SDK
entry, storage and token behavior are outside these contracts.
-/

open Aeneas Aeneas.Std Result FixedPoint.Spec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranchPilot

def controllerEmptyPaymentsSpec : Prop :=
  ∀ env, controller_aeneas.payment_legs.aggregate_positive_payments env [] = fail .assertionFailure

theorem controller_empty_payments :
    ∀ env, controller_aeneas.payment_legs.aggregate_positive_payments env [] = fail .assertionFailure :=
  ControllerAeneas.Proofs.SupplyPayments.empty_batch_rejected

open ControllerAeneas.Proofs.SupplyPayments in
def controllerNonpositivePaymentSpec : Prop :=
  ∀ env payments, planSupplyPayments payments = .error .nonpositive →
    controller_aeneas.payment_legs.aggregate_positive_payments env payments = fail .assertionFailure

theorem controller_nonpositive_payment : controllerNonpositivePaymentSpec := by
  intro env payments branch
  have checked := ControllerAeneas.Proofs.SupplyPayments.aggregate_batch_matches_plan env payments
  simpa only [branch, ControllerAeneas.Proofs.SupplyPayments.PaymentRejection.extractedError] using checked

open ControllerAeneas.Proofs.SupplyPayments in
def controllerDuplicateOverflowSpec : Prop :=
  ∀ env payments, planSupplyPayments payments = .error .overflow →
    controller_aeneas.payment_legs.aggregate_positive_payments env payments = fail .panic

theorem controller_duplicate_overflow : controllerDuplicateOverflowSpec := by
  intro env payments branch
  have checked := ControllerAeneas.Proofs.SupplyPayments.aggregate_batch_matches_plan env payments
  simpa only [branch, ControllerAeneas.Proofs.SupplyPayments.PaymentRejection.extractedError] using checked

def supplyNegativeAmountSpec : Prop :=
  ∀ env (entry : types.pool.PoolSupplyEntry), entry.action.amount.val < 0 →
    ops.supply.apply env entry = fail .assertionFailure

theorem supply_negative_amount (env : aeneas_pool_shim.Env) (entry : types.pool.PoolSupplyEntry)
    (negative : entry.action.amount.val < 0) :
    ops.supply.apply env entry = fail .assertionFailure :=
  supply_rejects_negative_amount_first env entry negative

def supplyNegativeSharesSpec : Prop :=
  ∀ env (entry : types.pool.PoolSupplyEntry),
    0 ≤ entry.action.amount.val → entry.action.position.scaled_amount.val < 0 →
    ops.supply.apply env entry = fail .assertionFailure

theorem supply_negative_shares (env : aeneas_pool_shim.Env) (entry : types.pool.PoolSupplyEntry)
    (amount : 0 ≤ entry.action.amount.val) (negative : entry.action.position.scaled_amount.val < 0) :
    ops.supply.apply env entry = fail .assertionFailure :=
  supply_rejects_negative_position_first env entry amount negative

def repayNegativeAmountSpec : Prop :=
  ∀ env (action : types.pool.PoolAction), action.amount.val < 0 →
    ops.repay.accounting env action = fail .assertionFailure

theorem repay_negative_amount (env : aeneas_pool_shim.Env) (action : types.pool.PoolAction)
    (negative : action.amount.val < 0) :
    ops.repay.accounting env action = fail .assertionFailure := by
  have rejects : ¬ (action.amount >= 0#i128) := by
    simpa [IScalar.le_equiv] using negative
  simp [ops.repay.accounting, ops.load_leg, validation.require_nonneg_amount, rejects, massert]

def repayNegativeSharesSpec : Prop :=
  ∀ env (action : types.pool.PoolAction), 0 ≤ action.amount.val →
    action.position.scaled_amount.val < 0 → ops.repay.accounting env action = fail .assertionFailure

theorem repay_negative_shares (env : aeneas_pool_shim.Env) (action : types.pool.PoolAction)
    (amount : 0 ≤ action.amount.val) (negative : action.position.scaled_amount.val < 0) :
    ops.repay.accounting env action = fail .assertionFailure := by
  have accepts : action.amount >= 0#i128 := by simpa [IScalar.le_equiv] using amount
  have rejects : ¬ (action.position.scaled_amount >= 0#i128) := by
    simpa [IScalar.le_equiv] using negative
  simp [ops.repay.accounting, ops.load_leg, validation.require_nonneg_amount, accepts, rejects, massert]

def repayPartialSpec : Prop :=
  ∀ env action (cache : market_cache.Cache) (result : ops.repay.RepayOutcome) debt,
    ops.synced_market env action.hub_asset = ok cache → PoolInv cache →
    cache.params.asset_decimals.val ≤ 18 → ops.repay.accounting env action = ok result →
    IsCeil (action.position.scaled_amount.val * cache.borrow_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) debt →
    action.amount.val < debt →
    result.mutation.actual_amount = action.amount ∧ result.overpayment.val = 0 ∧
    IsFloor (action.amount.val * 10^(27 - cache.params.asset_decimals.val) * 10^27) cache.borrow_index.val
      (action.position.scaled_amount.val - result.mutation.position.scaled_amount.val) ∧
    result.cache.cash.val - cache.cash.val = action.amount.val

theorem repay_partial : repayPartialSpec := by
  intro env action cache result debt synced invariant decimals returned threshold below
  have summary := repay_accounting_summary_nofit env action cache synced invariant decimals result returned
  obtain ⟨booked, rounding⟩ := (summary.exactBranches debt threshold).2 below
  refine ⟨booked, ?_, rounding, summary.cashConservation.trans (congrArg IScalar.val booked)⟩
  simp [summary.overpaymentExact, booked]

def repayExactSpec : Prop :=
  ∀ env action (cache : market_cache.Cache) (result : ops.repay.RepayOutcome),
    ops.synced_market env action.hub_asset = ok cache → PoolInv cache →
    cache.params.asset_decimals.val ≤ 18 → ops.repay.accounting env action = ok result →
    IsCeil (action.position.scaled_amount.val * cache.borrow_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) action.amount.val →
    result.mutation.position.scaled_amount.val = 0 ∧ result.mutation.actual_amount.val = action.amount.val ∧
    result.overpayment.val = 0 ∧ result.cache.cash.val - cache.cash.val = action.amount.val

theorem repay_exact : repayExactSpec := by
  intro env action cache result synced invariant decimals returned threshold
  have summary := repay_accounting_summary_nofit env action cache synced invariant decimals result returned
  obtain ⟨closed, booked⟩ := (summary.exactBranches action.amount.val threshold).1 le_rfl
  exact ⟨closed, booked, by simp [summary.overpaymentExact, booked], summary.cashConservation.trans booked⟩

def repayRefundSpec : Prop :=
  ∀ env action (cache : market_cache.Cache) (result : ops.repay.RepayOutcome) debt,
    ops.synced_market env action.hub_asset = ok cache → PoolInv cache →
    cache.params.asset_decimals.val ≤ 18 → ops.repay.accounting env action = ok result →
    IsCeil (action.position.scaled_amount.val * cache.borrow_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) debt →
    debt < action.amount.val →
    result.mutation.position.scaled_amount.val = 0 ∧ result.mutation.actual_amount.val = debt ∧
    result.overpayment.val = action.amount.val - debt ∧ 0 < result.overpayment.val ∧
    result.cache.cash.val - cache.cash.val = debt

theorem repay_refund : repayRefundSpec := by
  intro env action cache result debt synced invariant decimals returned threshold above
  have summary := repay_accounting_summary_nofit env action cache synced invariant decimals result returned
  obtain ⟨closed, booked⟩ := (summary.exactBranches debt threshold).1 above.le
  have refund := summary.overpaymentExact
  rw [booked] at refund
  exact ⟨closed, booked, refund, by omega, summary.cashConservation.trans booked⟩

end SourceBranchPilot
