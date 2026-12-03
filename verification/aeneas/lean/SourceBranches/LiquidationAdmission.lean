import ControllerAeneas.Proofs.Plan
import SourceBranchPilot

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs
open SourceBranchPilot

namespace SourceBranches.LiquidationAdmission

local notation "plan" => positions.liquidation.plan.build_liquidation_plan
local notation "snapshotFor" => positions.liquidation.plan.prepare_liquidation_snapshot

def noDebt : Prop :=
  ∀ env account payments cache,
    (account.borrow_positions : List _).isEmpty = true →
    plan env account payments cache = fail .assertionFailure

theorem no_debt : noDebt := by
  intro env account payments cache empty
  simp [positions.liquidation.plan.build_liquidation_plan,
    positions.liquidation.plan.prepare_liquidation_snapshot, aeneas_soroban_shim.Map.is_empty, empty, massert]

def healthyTarget : Prop :=
  ∀ env account payments cache afterFlags totals afterTotals,
    (account.borrow_positions : List _).isEmpty = false →
    positions.liquidation.plan.prepare_liquidation_snapshot_loop
      payments env account.spoke_id cache = ok afterFlags →
    risk.totals.calculate_account_risk_totals env afterFlags
      account.supply_positions account.borrow_positions = ok (totals, afterTotals) →
    10^18 ≤ totals.health_factor.val →
    plan env account payments cache = fail .assertionFailure

theorem healthy_target : healthyTarget := by
  intro env account payments cache afterFlags totals afterTotals debt flags loaded healthy
  have above : ¬ totals.health_factor.val < 10^18 := not_lt_of_ge healthy
  change ¬ totals.health_factor.val < 1000000000000000000 at above
  simp [positions.liquidation.plan.build_liquidation_plan,
    positions.liquidation.plan.prepare_liquidation_snapshot, aeneas_soroban_shim.Map.is_empty, debt,
    aeneas_soroban_shim.Vec.iter, flags, loaded, wad_lt, est_WAD_ONE_val, above, massert]

private theorem aggregation_failure
    {env account payments cache snap bounds afterPrepare config afterConfig curve error}
    (snapshot : snapshotFor env account payments cache = ok ((snap, bounds), afterPrepare))
    (configured : context.Context.spoke_config afterPrepare account.spoke_id = ok (config, afterConfig))
    (curveReady : positions.liquidation.curve.LiquidationCurve.from_config config = ok curve)
    (rejected : payment_legs.aggregate_positive_payments env payments = fail error) :
    plan env account payments cache = fail error := by
  simp [positions.liquidation.plan.build_liquidation_plan, snapshot, configured, positions.liquidation.plan.finish_liquidation_plan,
    curveReady, positions.liquidation.math.normalize_repayment_plan,
    positions.liquidation.math.calculate_repayment_amounts, aeneas_soroban_shim.Vec.new,
    rejected]

open ControllerAeneas.Proofs.SupplyPayments in
def nonpositivePayment : Prop :=
  ∀ env account payments cache snap bounds afterPrepare config afterConfig curve,
    snapshotFor env account payments cache = ok ((snap, bounds), afterPrepare) →
    context.Context.spoke_config afterPrepare account.spoke_id = ok (config, afterConfig) →
    positions.liquidation.curve.LiquidationCurve.from_config config = ok curve →
    planSupplyPayments payments = .error .nonpositive →
    plan env account payments cache = fail .assertionFailure

theorem nonpositive_payment : nonpositivePayment := by
  intro env account payments cache snap bounds afterPrepare config afterConfig curve snapshot configured curveReady rejected
  exact aggregation_failure snapshot configured curveReady
    (controller_nonpositive_payment env payments rejected)

open ControllerAeneas.Proofs.SupplyPayments in
def duplicateSumOverflow : Prop :=
  ∀ env account payments cache snap bounds afterPrepare config afterConfig curve,
    snapshotFor env account payments cache = ok ((snap, bounds), afterPrepare) →
    context.Context.spoke_config afterPrepare account.spoke_id = ok (config, afterConfig) →
    positions.liquidation.curve.LiquidationCurve.from_config config = ok curve →
    planSupplyPayments payments = .error .overflow →
    plan env account payments cache = fail .panic

theorem duplicate_sum_overflow : duplicateSumOverflow := by
  intro env account payments cache snap bounds afterPrepare config afterConfig curve snapshot configured curveReady rejected
  exact aggregation_failure snapshot configured curveReady
    (controller_duplicate_overflow env payments rejected)

end SourceBranches.LiquidationAdmission
