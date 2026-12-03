import ControllerAeneas.Proofs.SpokeFlags
import ControllerAeneas.Proofs.Plan
import ControllerAeneas.Proofs.SupplyPayments

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.LiquidationFlags

local notation "plan" => positions.liquidation.plan.build_liquidation_plan
local notation "snapshotFor" => positions.liquidation.plan.prepare_liquidation_snapshot

/-- The two stored listing bits used by liquidation. An absent listing
allows both exit and seizure, and neither policy consults `frozen`. -/
structure ListingFlags where
  paused : Bool
  noSeize : Bool

abbrev Listings := types.HubAssetKey → Option ListingFlags

/-- The source-selected listing flag behavior that the extraction boundary
must implement for the reached spoke. -/
def Coherent (spoke : U32) (listings : Listings) : Prop :=
  (∀ key, spokeFlagsAllow spoke key .AllowOnExit = !(listings key).any ListingFlags.paused) ∧
  (∀ key, spokeFlagsAllow spoke key .SeizureLeg = !(listings key).any ListingFlags.noSeize)

private theorem denied_after_exit_prefix {env spoke cache}
    (prior : List (types.HubAssetKey × I128)) (blocked : types.HubAssetKey × I128)
    (later : List (types.HubAssetKey × I128))
    (allowed : ∀ row ∈ prior, spokeFlagsAllow spoke row.1 .AllowOnExit = true)
    (denied : spokeFlagsAllow spoke blocked.1 .AllowOnExit = false) :
    positions.liquidation.plan.prepare_liquidation_snapshot_loop
      (prior ++ blocked :: later) env spoke cache = fail .assertionFailure := by
  induction prior with
  | nil =>
    rcases blocked with ⟨key, amount⟩
    unfold positions.liquidation.plan.prepare_liquidation_snapshot_loop
    rw [loop]
    simp [positions.liquidation.plan.prepare_liquidation_snapshot_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      ControllerAeneas.Proofs.SpokeFlags.enforce_spoke_flags_exact, denied]
  | cons row rest ih =>
    rcases row with ⟨key, amount⟩
    have first := allowed (key, amount) (List.mem_cons_self ..)
    have tail : ∀ row ∈ rest, spokeFlagsAllow spoke row.1 .AllowOnExit = true :=
      fun row member => allowed row (List.mem_cons_of_mem _ member)
    have step : positions.liquidation.plan.prepare_liquidation_snapshot_loop.body env spoke
        ((key, amount) :: (rest ++ blocked :: later)) cache =
          ok (ControlFlow.cont (rest ++ blocked :: later, cache)) := by
      simp [positions.liquidation.plan.prepare_liquidation_snapshot_loop.body,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        ControllerAeneas.Proofs.SpokeFlags.enforce_spoke_flags_exact, first]
    rw [List.cons_append]
    conv => lhs; unfold positions.liquidation.plan.prepare_liquidation_snapshot_loop; rw [loop]
    simp only [step, bind_ok]
    exact ih tail

/-- With debt present, the first listed paused repayment market rejects
before portfolio valuation. Earlier allowed raw payment rows preserve cache. -/
def exitAssetPaused : Prop :=
  ∀ env account cache (listings : Listings) prior blocked later flags,
    (account.borrow_positions : List _).isEmpty = false →
    Coherent account.spoke_id listings →
    (∀ row ∈ prior, (listings row.1).any ListingFlags.paused = false) →
    listings blocked.1 = some flags → flags.paused = true →
    plan env account (prior ++ blocked :: later) cache = fail .assertionFailure

theorem exit_asset_paused : exitAssetPaused := by
  intro env account cache listings prior blocked later flags debt coherence prefixAllows listed paused
  have failed := denied_after_exit_prefix (env := env) (spoke := account.spoke_id) (cache := cache)
    prior blocked later (fun row member => by rw [coherence.1, prefixAllows row member]; rfl)
    (by rw [coherence.1, listed]; simp [paused])
  simp [positions.liquidation.plan.build_liquidation_plan,
    positions.liquidation.plan.prepare_liquidation_snapshot,
    aeneas_soroban_shim.Map.is_empty, aeneas_soroban_shim.Vec.iter, debt, massert, failed]

private theorem denied_after_seizure_prefix {env account cache}
    (prior : List types.SeizeEntry) (blocked : types.SeizeEntry) (later : List types.SeizeEntry)
    (allowed : ∀ row ∈ prior, spokeFlagsAllow account.spoke_id row.hub_asset .SeizureLeg = true)
    (denied : spokeFlagsAllow account.spoke_id blocked.hub_asset .SeizureLeg = false) :
    positions.liquidation.plan.finish_liquidation_plan_loop
      (prior ++ blocked :: later) env account cache = fail .assertionFailure := by
  induction prior with
  | nil =>
    unfold positions.liquidation.plan.finish_liquidation_plan_loop
    rw [loop]
    simp [positions.liquidation.plan.finish_liquidation_plan_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
      ControllerAeneas.Proofs.SpokeFlags.enforce_spoke_flags_exact, denied]
  | cons first rest ih =>
    have head := allowed first (List.mem_cons_self ..)
    have tail : ∀ row ∈ rest, spokeFlagsAllow account.spoke_id row.hub_asset .SeizureLeg = true :=
      fun row member => allowed row (List.mem_cons_of_mem _ member)
    have step : positions.liquidation.plan.finish_liquidation_plan_loop.body env account
        (first :: (rest ++ blocked :: later)) cache =
          ok (ControlFlow.cont (rest ++ blocked :: later, cache)) := by
      simp [positions.liquidation.plan.finish_liquidation_plan_loop.body,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        ControllerAeneas.Proofs.SpokeFlags.enforce_spoke_flags_exact, head]
    rw [List.cons_append]
    conv => lhs; unfold positions.liquidation.plan.finish_liquidation_plan_loop; rw [loop]
    simp only [step, bind_ok]
    exact ih tail

/-- A no-seize listing rejects after normalization, collateral selection
and unbacked-payment release, before the assembled plan is validated. -/
def seizureHalted : Prop :=
  ∀ env account payments initial (listings : Listings) snap bounds ready config configured curve
      repayment normalized prior blocked later unbacked seized released flags,
    Coherent account.spoke_id listings →
    snapshotFor env account payments initial = ok ((snap, bounds), ready) →
    context.Context.spoke_config ready account.spoke_id = ok (config, configured) →
    positions.liquidation.curve.LiquidationCurve.from_config config = ok curve →
    positions.liquidation.math.normalize_repayment_plan env account payments snap bounds curve configured =
      ok (repayment, normalized) →
    positions.liquidation.math.calculate_seized_collateral env account snap.total_collateral repayment normalized =
      ok ((prior ++ blocked :: later, unbacked), seized) →
    positions.liquidation.math.release_unbacked_repayment env repayment unbacked = ok released →
    (∀ row ∈ prior, (listings row.hub_asset).any ListingFlags.noSeize = false) →
    listings blocked.hub_asset = some flags → flags.noSeize = true →
    plan env account payments initial = fail .assertionFailure

theorem seizure_halted : seizureHalted := by
  intro env account payments initial listings snap bounds ready config configured curve
    repayment normalized prior blocked later unbacked seized released flags coherence
    snapReady spokeReady curveReady normalizedOk selected releaseOk prefixAllows listed halted
  have denied := denied_after_seizure_prefix (env := env) (account := account) (cache := seized)
    prior blocked later (fun row member => by rw [coherence.2, prefixAllows row member]; rfl)
    (by rw [coherence.2, listed]; simp [halted])
  simp [positions.liquidation.plan.build_liquidation_plan,
    positions.liquidation.plan.finish_liquidation_plan,
    snapReady, spokeReady, curveReady, normalizedOk, selected, releaseOk,
    aeneas_soroban_shim.Vec.is_empty, aeneas_soroban_shim.Vec.iter, denied]

/-- Empty raw payments reject in the generated aggregation after the
snapshot and curve succeed. Earlier liquidation guards can still reject. -/
def emptyPayments : Prop :=
  ∀ env account cache snapshot bounds afterSnapshot config afterConfig curve,
    snapshotFor env account [] cache = ok ((snapshot, bounds), afterSnapshot) →
    context.Context.spoke_config afterSnapshot account.spoke_id = ok (config, afterConfig) →
    positions.liquidation.curve.LiquidationCurve.from_config config = ok curve →
    plan env account [] cache = fail .assertionFailure

theorem empty_payments : emptyPayments := by
  intro env account cache snapshot bounds afterSnapshot config afterConfig curve
    snapshotReady configReady curveReady
  simp [positions.liquidation.plan.build_liquidation_plan, snapshotReady, configReady,
    positions.liquidation.plan.finish_liquidation_plan, curveReady,
    positions.liquidation.math.normalize_repayment_plan,
    positions.liquidation.math.calculate_repayment_amounts, aeneas_soroban_shim.Vec.new,
    ControllerAeneas.Proofs.SupplyPayments.empty_batch_rejected]

end SourceBranches.LiquidationFlags
