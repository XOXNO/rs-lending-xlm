import ControllerAeneas.Proofs.Estimate
import ControllerAeneas.Proofs.Plan
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.HealthAfter
import ControllerAeneas.Proofs.HealthAfterPlan

/-!
Review-facing source theorem surface for Controller liquidation.

This module composes the extracted estimate, plan, measured-repayment,
underdelivery, Credit-mode and post-liquidation health proofs.  It deliberately
stops at the Rust/Aeneas boundary: public dispatch and authorization, oracle
and external Pool semantics, token movement, Host storage and events, exact
Soroban errors, transaction rollback and artifact correspondence remain linked
Wasm/Host obligations.
-/

open Aeneas Aeneas.Std Result
open FixedPoint.Spec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 2000000

namespace ControllerAeneas.Proofs

/-- The review-facing contract of a successful liquidation estimate. -/
structure LiquidationEstimateSummary
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds)
    (res : math.fp.Wad × math.fp.Bps) : Prop where
  repaymentNonnegative : 0 ≤ res.1.val
  repaymentAtMostDebt : res.1.val ≤ snap.total_debt.val
  bonusNonnegative : 0 ≤ res.2.val
  bonusAtMostMaximum : res.2.val ≤ bounds.max.val
  noSubthresholdDust :
    ¬ (0 < snap.proportion_seized.val ∧ snap.hf.val < 10^18 ∧
        snap.total_collateral.val < snap.total_debt.val) →
      res.1.val = snap.total_debt.val ∨
        res.1.val + 5 * 10^18 ≤ snap.total_debt.val
  solventRateOrFullClose :
    (0 < snap.proportion_seized.val ∧ snap.hf.val < 10^18 ∧
        snap.total_debt.val ≤ snap.total_collateral.val) →
      (10^4 + res.2.val) * snap.proportion_seized.val ≤ snap.hf.val * 10^4 ∨
        (res.1.val = snap.total_debt.val ∧ res.2.val = 0)

/-- Every successful extracted estimate satisfies the debt cap, bonus cap,
dust rule and the HF-preserving-rate-or-full-close split. -/
theorem liquidation_estimate_vertical_spec (env : Env)
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve)
    (domain : EstDomain snap bounds curve)
    (res : math.fp.Wad × math.fp.Bps)
    (returned : positions.liquidation.curve.estimate_liquidation_amount
      env snap bounds curve = ok res) :
    LiquidationEstimateSummary snap bounds res := by
  have verified := estimate_liquidation_amount_contract env snap bounds curve domain
  rw [returned] at verified
  obtain ⟨r0, rD, b0, bmax, dust, rate⟩ := (WP.spec_ok res).mp verified
  exact {
    repaymentNonnegative := r0
    repaymentAtMostDebt := rD
    bonusNonnegative := b0
    bonusAtMostMaximum := bmax
    noSubthresholdDust := dust
    solventRateOrFullClose := rate
  }

/-- A successfully built source plan names only supplied assets, seizes a
strictly positive amount no greater than the held shares, and never repeats a
seizure key. -/
theorem liquidation_plan_vertical_spec (env : Env) (acc : types.Account)
    (payments : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (ctx ctx' : context.Context)
    (plan : positions.liquidation.math.LiquidationPlan)
    (distinctSupplyKeys : ((acc.supply_positions :
      List (types.HubAssetKey × types.AccountPositionRaw)).map Prod.fst).Nodup)
    (returned : positions.liquidation.plan.build_liquidation_plan
      env acc payments ctx = ok (plan, ctx')) :
    (∀ entry ∈ (plan.seized : List types.SeizeEntry),
      ∃ position : types.AccountPositionRaw,
        mapLookup acc.supply_positions entry.hub_asset = some position ∧
        0 < entry.scaled_amount.val ∧
        entry.scaled_amount.val ≤ position.scaled_amount.val) ∧
    ((plan.seized : List types.SeizeEntry).map (fun entry => entry.hub_asset)).Nodup :=
  build_liquidation_plan_seized_le_held env acc payments ctx ctx' plan
    distinctSupplyKeys returned

/-- The common source path used by both transfer and Credit liquidation modes
builds repayments from measured receipts, caps credited USD at the planned
total, and returns either the original seizure plan or its exact floored
underdelivery scaling. -/
theorem liquidation_measured_repayment_vertical_spec (env : Env)
    (liquidator : aeneas_soroban_shim.Address) (acc : types.Account)
    (ctx : context.Context) (repaid : List types.RepayEntry)
    (seized : List types.SeizeEntry)
    (offered : Option (List (types.HubAssetKey × Std.I128)))
    (pull : types.RepayEntry → Std.I128)
    (admitted : ∀ entry ∈ repaid,
      ApplyLegWithPullOK acc liquidator offered pull entry)
    (fits : usdSum repaid < 2^127)
    (validSeizures :
      lsum (fun entry => creditForPull liquidator entry (pull entry)) repaid <
          usdSum repaid →
        ∀ entry ∈ seized, SeizeEntryOk entry) :
    ∃ (received : math.fp.Wad) (actions : List types.PoolAction)
        (permitted : List types.SeizeEntry),
      received.val =
        lsum (fun entry => creditForPull liquidator entry (pull entry)) repaid ∧
      0 ≤ received.val ∧ received.val ≤ usdSum repaid ∧
      List.Forall₂ (ActionFromPull liquidator pull) repaid actions ∧
      (received.val = usdSum repaid → permitted = seized) ∧
      (received.val < usdSum repaid →
        List.Forall₂ (ScaledEntry received.val (usdSum repaid)) seized permitted) ∧
      (do
        let (received', afterAccount, afterContext) ←
          positions.liquidation.apply.apply_liquidation_repayments
            env liquidator acc repaid offered ctx
        let planned ← positions.liquidation.math.sum_repaid_usd env repaid
        let permitted' ← positions.liquidation.math.scale_seizures_to_received
          env seized received' planned
        ok (received', afterAccount, afterContext, permitted')) =
      (do
        let (_, afterAccount, afterContext) ←
          positions.apply_repay_batch env acc liquidator
            events.PositionAction.LiqRepay actions ctx
        ok (received, afterAccount, afterContext, permitted)) :=
  liquidation_measured_seizures_with_offers_eq env liquidator acc ctx repaid seized
    offered pull admitted fits validSeizures

/-- A successful nonempty Credit-mode seizure requires the receiver and
liquidated account to be in the same spoke. -/
theorem liquidation_credit_success_requires_same_spoke (env : Env)
    (account receiver : types.Account) (entry : types.SeizeEntry)
    (remaining : List types.SeizeEntry) (ctx : context.Context)
    (result : types.Account × types.Account × context.Context)
    (returned : positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver (entry :: remaining) ctx = ok result) :
    receiver.spoke_id = account.spoke_id :=
  applied_share_credit_requires_same_spoke env account receiver entry remaining ctx
    result returned

/-- Once the first Credit leg's freeze and share-split checks have succeeded,
a wrong-spoke receiver is the exact next source-level assertion failure.  No
account or context value has yet been returned from the loop. -/
theorem liquidation_credit_rejects_wrong_spoke_after_leg_checks (env : Env)
    (account receiver : types.Account) (entry : types.SeizeEntry)
    (remaining : List types.SeizeEntry) (ctx ctx' : context.Context)
    (fee credit : math.fp.Ray)
    (flags : positions.enforce_spoke_asset_flags env ctx account.spoke_id
      entry.hub_asset positions.FreezePolicy.SeizureLeg = ok ctx')
    (split : positions.liquidation.math.split_seized_shares env
      entry.scaled_amount entry.bonus_scaled entry.liquidation_fees = ok (fee, credit))
    (wrongSpoke : receiver.spoke_id ≠ account.spoke_id) :
    positions.liquidation.apply.apply_liquidation_share_credit
      env account receiver (entry :: remaining) ctx = fail .assertionFailure := by
  unfold positions.liquidation.apply.apply_liquidation_share_credit
  simp only [aeneas_soroban_shim.Vec.new, aeneas_soroban_shim.Vec.iter, bind_ok]
  unfold positions.liquidation.apply.apply_liquidation_share_credit_loop
  rw [loop]
  simp [positions.liquidation.apply.apply_liquidation_share_credit_loop.body,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
    flags, split, wrongSpoke, massert]

/-- The Credit split after an underdelivery applies a ceiling only to the
floored bonus shares and conserves every permitted scaled share exactly
between protocol fee and receiver credit. -/
theorem liquidation_credit_fee_vertical_spec (env : Env)
    {received planned : Int} {entry permitted : types.SeizeEntry}
    (scaled : ScaledEntry received planned entry permitted)
    (receivedNonnegative : 0 ≤ received) (under : received < planned)
    (amountNonnegative : 0 ≤ entry.amount.val)
    (bonusNonnegative : 0 ≤ entry.bonus_scaled.val)
    (bonusBounded : entry.bonus_scaled.val ≤ entry.scaled_amount.val)
    (feeAdmitted : (entry.liquidation_fees.val : Int) < 10^4) :
    ∃ fee credit : math.fp.Ray,
      positions.liquidation.math.split_seized_shares env
        permitted.scaled_amount permitted.bonus_scaled permitted.liquidation_fees =
          ok (fee, credit) ∧
      IsCeil (permitted.bonus_scaled.val * entry.liquidation_fees.val)
        (10^4) fee.val ∧
      fee.val + credit.val = permitted.scaled_amount.val ∧
      0 ≤ fee.val ∧ fee.val ≤ permitted.bonus_scaled.val ∧
      0 ≤ credit.val ∧ credit.val ≤ permitted.scaled_amount.val :=
  scaled_entry_credit_fee_exact env scaled receivedNonnegative under
    amountNonnegative bonusNonnegative bonusBounded feeAdmitted

/-- Bad-debt cleanup has exactly the extracted three-way branch: empty debt,
socializable debt below the five-WAD collateral threshold, or no change. -/
theorem liquidation_bad_debt_vertical_eq (env : Env) (ctx : context.Context)
    (accountId : Std.U64) (acc : types.Account)
    (totals : risk.totals.AccountRiskTotals) :
    positions.liquidation.apply.check_bad_debt_after_liquidation
      env ctx accountId acc totals =
      if (acc.borrow_positions : List _) = [] then
        (do account_store.cleanup_account_if_empty env acc accountId; ok ctx)
      else if totals.total_collateral.val < totals.total_debt.val ∧
          totals.total_collateral.val ≤ 5 * 10^18 then
        positions.liquidation.bad_debt.execute_bad_debt_cleanup
          env ctx accountId acc totals
      else ok ctx :=
  check_bad_debt_after_liquidation_eq env ctx accountId acc totals

/-- The HF-preserving rate emitted by the estimate preserves the exact
division-free collateral/debt ratio for every nonnegative repayment.  The
full post-state branches remain the imported `health_after_hf_preserving`,
`health_after_target` and `health_after_executed_plan` theorem types. -/
theorem liquidation_hf_preserving_rate_vertical
    (weightedCollateral debt proportion hf bonus repayment : Int)
    (repaymentNonnegative : 0 ≤ repayment) (proportionNonnegative : 0 ≤ proportion)
    (bonusFactorNonnegative : 0 ≤ 10^4 + bonus) (debtNonnegative : 0 ≤ debt)
    (rate : (10^4 + bonus) * proportion ≤ hf * 10^4)
    (snapshotConsistent : hf * debt ≤ weightedCollateral * 10^18) :
    10^4 * 10^18 * weightedCollateral * (debt - repayment) ≤
      (10^4 * 10^18 * weightedCollateral -
        proportion * (10^4 + bonus) * repayment) * debt :=
  hf_preserved_of_rate weightedCollateral debt proportion hf bonus repayment
    repaymentNonnegative proportionNonnegative bonusFactorNonnegative
    debtNonnegative rate snapshotConsistent

end ControllerAeneas.Proofs
