import ControllerAeneas.Proofs.Estimate
import ControllerAeneas.Proofs.Plan
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.HealthAfter
import ControllerAeneas.Proofs.HealthAfterPlan
import ControllerAeneas.Proofs.RepayPlan
import ControllerAeneas.Proofs.ExistingCredit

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
open FixedPoint.HalfUpSpec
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

private theorem returned_wad_div_is_half_up
    (returned : math.fp.Wad.div weighted env collateral = ok proportion) :
    IsHalfUp (weighted.val * 10^18) collateral.val proportion.val := by
  unfold math.fp.Wad.div at returned
  obtain ⟨value, computed, same⟩ := pl_bind_ok returned
  have result := Result.ok_injective same
  subst value
  have run : math.fp_core.mul_div_half_up env weighted constants.production.shared.WAD
      collateral ⦃ _ => True ⦄ := by simp [computed, WP.spec_ok]
  obtain ⟨nonnegative, _, positive, q, rounded, fits⟩ :=
    (mul_div_half_up_returns_iff env weighted constants.production.shared.WAD collateral).mp run
  rw [WAD_val] at rounded
  have fit : huD (weighted.val * 10^18) collateral.val < 2^127 := by
    rw [← isHalfUp_eq positive rounded]
    exact fits
  have exactValue := pl_spec_ok (sz_wad_div_val env weighted collateral nonnegative positive fit)
    (show math.fp.Wad.div weighted env collateral = ok proportion from by
      simp [math.fp.Wad.div, computed])
  rw [exactValue]
  exact sz_isHalfUp_huD _ _ positive

/-- Successful extracted snapshot preparation supplies the exact proportion
rounding and threshold-derived maximum required by the quote proof. -/
theorem prepared_liquidation_snapshot_quote_inputs
    (prepared : positions.liquidation.plan.prepare_liquidation_snapshot env acc pays cache =
      ok ((snap, bounds), after)) :
    (0 < snap.total_collateral.val →
      IsHalfUp (snap.weighted_collateral.val * 10^18) snap.total_collateral.val snap.proportion_seized.val) ∧
    positions.liquidation.curve.max_bonus_for_threshold env snap.proportion_seized = ok bounds.max := by
  obtain ⟨totals, ctx, _, collateral, weighted, _, _, calculated, _⟩ :=
    prepared_liquidation_snapshot_uses_totals env acc pays cache _ prepared
  change snap.total_collateral = totals.total_collateral at collateral
  change snap.weighted_collateral = totals.weighted_collateral at weighted
  rw [← collateral, ← weighted] at calculated
  unfold positions.liquidation.math.calculate_seizure_proportions at calculated
  simp only [wad_gt, est_WAD_ZERO_val, bind_ok] at calculated
  obtain ⟨proportion, divided, result⟩ := pl_bind_ok calculated
  obtain ⟨⟨actualBounds, actualCache⟩, bounded, result⟩ := pl_bind_ok result
  change ok ((proportion, actualBounds), actualCache) = ok ((snap.proportion_seized, bounds), after) at result
  have ⟨⟨sameProportion, sameBounds⟩, _⟩ :
      (proportion = snap.proportion_seized ∧ actualBounds = bounds) ∧ actualCache = after :=
    by simpa only [Result.ok.injEq, Prod.mk.injEq] using result
  subst proportion actualBounds
  refine ⟨fun positive => ?_, ?_⟩
  · simp only [positive, decide_true, ↓reduceIte] at divided
    exact returned_wad_div_is_half_up divided
  · unfold positions.liquidation.math.get_account_bonus_params at bounded
    obtain ⟨maximum, read, result⟩ := pl_bind_ok bounded
    have same : bounds.max = maximum := by
      obtain ⟨_, _, result⟩ := pl_bind_ok result
      split at result
      · obtain ⟨_, _, returned⟩ := pl_bind_ok result
        exact congrArg (fun r => r.1.max) (Result.ok_injective returned).symm
      · obtain ⟨_, _, result⟩ := pl_bind_ok result
        obtain ⟨⟨_, _, _⟩, _, result⟩ := pl_bind_ok result
        obtain ⟨_, _, result⟩ := pl_bind_ok result
        obtain ⟨_, _, returned⟩ := pl_bind_ok result
        exact congrArg (fun r => r.1.max) (Result.ok_injective returned).symm
    rw [same]
    exact read

/-- The exact risk values used by the liquidation estimator. -/
structure LiquidationSnapshotValues (snap : positions.liquidation.curve.LiquidationSnapshot)
    (cache : context.Context) (acc : types.Account) : Prop where
  collateral :
    snap.total_collateral.val = lsum (rHU cache) acc.supply_positions
  weighted :
    snap.weighted_collateral.val = lsum (rLt cache) acc.supply_positions
  debt :
    snap.total_debt.val = lsum (rDebt .Ceil cache) acc.borrow_positions
  health :
    snap.hf.val =
      (if snap.total_debt.val = 0 then 2^127 - 1
       else min (2^127 - 1) (snap.weighted_collateral.val * 10^18 / snap.total_debt.val))

/-- Estimator premises supplied by portfolio valuation and bonus selection. -/
structure LiquidationSnapshotEstimateBounds (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds) : Prop where
  baseNonnegative : 0 ≤ bounds.base.val
  baseLeMaximum : bounds.base.val ≤ bounds.max.val
  maximumFits : bounds.max.val ≤ 10^4 * (10^4 - 1)
  maximumRate : (10^4 + bounds.max.val) * snap.proportion_seized.val ≤ 10^4 * 10^18
  healthNonnegative : 0 ≤ snap.hf.val
  proportionNonnegative : 0 ≤ snap.proportion_seized.val
  collateralNonnegative : 0 ≤ snap.total_collateral.val
  weightedNonnegative : 0 ≤ snap.weighted_collateral.val
  debtNonnegative : 0 ≤ snap.total_debt.val
  healthConsistent : snap.hf.val * snap.total_debt.val ≤ snap.weighted_collateral.val * 10^18

/-- Snapshot preparation values the borrower's own rows from its input cache.
Successful repayment listing checks preserve that cache in the extracted model. -/
theorem prepared_liquidation_snapshot_values
    (prepared : positions.liquidation.plan.prepare_liquidation_snapshot env acc pays cache =
      ok ((snap, bounds), after))
    (supply : ∀ row ∈ acc.supply_positions, RawSupplyOK cache row)
    (debt : ∀ row ∈ acc.borrow_positions, RawDebtOK cache row)
    (supplyFits : lsum (rCeil cache) acc.supply_positions < 2^127)
    (debtFits : lsum (rDebt .Ceil cache) acc.borrow_positions < 2^127) :
    after = cache ∧ LiquidationSnapshotValues snap cache acc ∧ LiquidationSnapshotEstimateBounds snap bounds := by
  obtain ⟨totals, totalsCache, returned, collateral, weighted, totalDebt, health, proportion, _⟩ :=
    prepared_liquidation_snapshot_uses_totals env acc pays cache _ prepared
  obtain ⟨sameCache, tc, _, wc, td, hf⟩ := pl_spec_ok
    (calculate_account_risk_totals_spec env cache acc.supply_positions acc.borrow_positions
      supply debt supplyFits debtFits) returned
  change snap.total_collateral = totals.total_collateral at collateral
  change snap.weighted_collateral = totals.weighted_collateral at weighted
  change snap.total_debt = totals.total_debt at totalDebt
  change snap.hf = totals.health_factor at health
  have values : LiquidationSnapshotValues snap cache acc := ⟨
    by rw [collateral]; exact tc, by rw [weighted]; exact wc, by rw [totalDebt]; exact td,
    by rw [health, weighted, totalDebt]; simpa only [td, wc] using hf⟩
  change totalsCache = cache at sameCache
  subst totalsCache
  rw [← collateral, ← weighted] at proportion
  have nonnegCollateralLeg : ∀ row ∈ acc.supply_positions, 0 ≤ rHU cache row := by
    intro row member
    obtain ⟨zero, bound, _⟩ := supply_leg_bounds cache row (supply row member)
    exact zero.trans bound
  have nonnegative (f : types.HubAssetKey × types.AccountPositionRaw → Int)
      (legs : ∀ row ∈ acc.supply_positions, 0 ≤ f row) : 0 ≤ lsum f acc.supply_positions := by
    unfold lsum
    apply List.sum_nonneg
    intro x member
    obtain ⟨row, present, rfl⟩ := List.mem_map.mp member
    exact legs row present
  have collateralNonnegative : 0 ≤ snap.total_collateral.val := by
    rw [values.collateral]
    exact nonnegative _ nonnegCollateralLeg
  have weightedNonnegative : 0 ≤ snap.weighted_collateral.val := by
    rw [values.weighted]
    apply nonnegative
    intro row member
    unfold rLt
    apply Int.ediv_nonneg _ (by norm_num)
    exact mul_nonneg (supply_leg_bounds cache row (supply row member)).1 (by unfold rLT; positivity)
  have weightedLeCollateral : snap.weighted_collateral.val ≤ snap.total_collateral.val := by
    rw [values.weighted, values.collateral]
    apply lsum_le
    intro row member
    obtain ⟨_, floorLe, _, _, _, _, weightedLe⟩ := supply_leg_bounds cache row (supply row member)
    exact weightedLe.trans floorLe
  have bonusFits : 0 < snap.total_collateral.val →
      lsum (rBonW cache) acc.supply_positions < (2^127 - 1) * snap.total_collateral.val := by
    intro positive
    have bound : lsum (rBonW cache) acc.supply_positions ≤
        lsum (fun row => rHU cache row * (2^32 : Int)) acc.supply_positions := by
      apply lsum_le
      intro row member
      have size := row.2.liquidation_bonus.hBounds
      simp only [UScalarTy.numBits] at size
      unfold rBonW
      exact mul_le_mul_of_nonneg_left (by omega) (nonnegCollateralLeg row member)
    rw [← lsum_mul_right, ← values.collateral] at bound
    exact bound.trans_lt (by
      simpa only [mul_comm] using mul_lt_mul_of_pos_left
        (by norm_num : (2^32 : Int) < 2^127 - 1) positive)
  have bonus := pl_spec_ok (calculate_seizure_proportions_spec env acc snap.total_collateral
    snap.weighted_collateral cache collateralNonnegative weightedNonnegative weightedLeCollateral
    (fun row member => ⟨(supply row member).1, (supply row member).2.1⟩) bonusFits) proportion
  obtain ⟨same, _, proportionNonnegative, _, _, _, _, baseNonnegative, baseLeMaximum, maxFits, maxRate⟩ := bonus
  have debtNonnegative : 0 ≤ snap.total_debt.val := by
    rw [values.debt]
    unfold lsum
    apply List.sum_nonneg
    intro x member
    obtain ⟨row, present, rfl⟩ := List.mem_map.mp member
    obtain ⟨_, zero, leCeil⟩ := debt_leg_bounds cache row (debt row present)
    exact zero.trans leCeil
  have healthNonnegative : 0 ≤ snap.hf.val := by
    rw [values.health]
    split
    · norm_num
    · exact le_min (by norm_num) (Int.ediv_nonneg (by positivity) debtNonnegative)
  have healthConsistent : snap.hf.val * snap.total_debt.val ≤ snap.weighted_collateral.val * 10^18 := by
    rw [values.health]
    split
    · rename_i debtZero
      rw [debtZero, mul_zero]
      positivity
    · exact (mul_le_mul_of_nonneg_right (min_le_right _ _) debtNonnegative).trans
        (Int.ediv_mul_le _ (by assumption))
  exact ⟨same, values, ⟨baseNonnegative, baseLeMaximum, maxFits, maxRate, healthNonnegative,
    proportionNonnegative, collateralNonnegative, weightedNonnegative, debtNonnegative, healthConsistent⟩⟩

/-- The numeric requirements of the production curve configuration validator. -/
def ValidLiquidationCurveInputs (target maxBonusHealth : I128) (factor : U32) : Prop :=
  10^18 < target.val ∧ target.val ≤ 10 * 10^18 ∧
  0 < maxBonusHealth.val ∧ maxBonusHealth.val < target.val ∧
  0 < (factor.val : Int) ∧ (factor.val : Int) ≤ 10^4

def ValidLiquidationCurveConfig (config : types.SpokeConfig) : Prop :=
  ValidLiquidationCurveInputs config.liquidation_target_hf_wad config.hf_for_max_bonus_wad
    config.liquidation_bonus_factor_bps

private theorem liquidation_target_ceiling_spec :
    constants.production.shared.MAX_LIQUIDATION_TARGET_HF_WAD ⦃ r => r.val = 10 * 10^18 ⦄ := by
  unfold constants.production.shared.MAX_LIQUIDATION_TARGET_HF_WAD
  have wad := WAD_val
  step as ⟨ceiling, value⟩
  rw [value, wad]

open Classical in
/-- Every input to the extracted validator either satisfies the limits or
fails an assertion. The arithmetic around the limits fits for every input. -/
theorem validate_liquidation_curve_exact (env : Env) (target maxBonusHealth : I128) (factor : U32) :
    validation.liquidation_curve.validate_liquidation_curve env target maxBonusHealth factor =
      if ValidLiquidationCurveInputs target maxBonusHealth factor then ok () else fail .assertionFailure := by
  classical
  obtain ⟨ceiling, ceilingRead, ceilingValue⟩ := spec_imp_eq_ok liquidation_target_ceiling_spec
  obtain ⟨converted, conversion, factorValue⟩ := spec_imp_eq_ok (i128_from_u32_val factor)
  unfold validation.liquidation_curve.validate_liquidation_curve ValidLiquidationCurveInputs
  rw [ceilingRead, conversion]
  simp only [massert, IScalar.lt_equiv, IScalar.le_equiv, UScalar.lt_equiv, GT.gt,
    WAD_val, BPS_val, ceilingValue, factorValue, bind_ok]
  split_ifs <;> simp_all <;> omega

theorem validate_liquidation_curve_config_iff (env : Env) (config : types.SpokeConfig) :
    validation.liquidation_curve.validate_liquidation_curve env config.liquidation_target_hf_wad
      config.hf_for_max_bonus_wad config.liquidation_bonus_factor_bps = ok () ↔
    ValidLiquidationCurveConfig config := by
  unfold ValidLiquidationCurveConfig
  rw [validate_liquidation_curve_exact]
  split_ifs <;> simp_all

def defaultSpokeCurveConfig : types.SpokeConfig :=
  { is_deprecated := false
    liquidation_target_hf_wad := constants.controller.DEFAULT_LIQUIDATION_TARGET_HF_WAD
    hf_for_max_bonus_wad := constants.controller.DEFAULT_HF_FOR_MAX_BONUS_WAD
    liquidation_bonus_factor_bps := 10000#u32 }

theorem default_spoke_curve_config_valid : ValidLiquidationCurveConfig defaultSpokeCurveConfig := by
  norm_num [ValidLiquidationCurveConfig, ValidLiquidationCurveInputs, defaultSpokeCurveConfig,
    constants.controller.DEFAULT_LIQUIDATION_TARGET_HF_WAD,
    constants.controller.DEFAULT_HF_FOR_MAX_BONUS_WAD, I128.ofInt_val_eq]

/-- The source writes the configuration before publishing the same fields. -/
def writeSpokeConfigAndEvent (env : Env) (id : U32) (config : types.SpokeConfig) : Result Unit := do
  storage.set_spoke env id config
  events.UpdateSpokeEvent.publish
    { spoke := { spoke_id := id, is_deprecated := config.is_deprecated
                 liquidation_target_hf_wad := config.liquidation_target_hf_wad
                 hf_for_max_bonus_wad := config.hf_for_max_bonus_wad
                 liquidation_bonus_factor_bps := config.liquidation_bonus_factor_bps } } env

theorem add_spoke_exact (env : Env) :
    spoke_config.add_spoke env = (do
      let id ← storage.increment_spoke_id env
      writeSpokeConfigAndEvent env id defaultSpokeCurveConfig
      ok id) := by
  have factor : constants.controller.DEFAULT_LIQUIDATION_BONUS_FACTOR_BPS = ok 10000#u32 := by
    unfold constants.controller.DEFAULT_LIQUIDATION_BONUS_FACTOR_BPS constants.production.shared.BPS
    rfl
  simp only [spoke_config.add_spoke, factor, defaultSpokeCurveConfig, writeSpokeConfigAndEvent,
    events.EventSpoke.new, bind_ok, Aeneas.Std.bind_assoc]

open Classical in
theorem set_spoke_liquidation_curve_exact (env : Env) (id : U32)
    (target maxBonusHealth : I128) (factor : U32) :
    spoke_config.set_spoke_liquidation_curve env id target maxBonusHealth factor =
      if ValidLiquidationCurveInputs target maxBonusHealth factor then
        (do
          let previous ← storage.get_spoke env id
          writeSpokeConfigAndEvent env id
            { previous with liquidation_target_hf_wad := target
                            hf_for_max_bonus_wad := maxBonusHealth
                            liquidation_bonus_factor_bps := factor })
      else fail .assertionFailure := by
  unfold spoke_config.set_spoke_liquidation_curve
  rw [validate_liquidation_curve_exact]
  split_ifs <;> simp only [writeSpokeConfigAndEvent, events.EventSpoke.new, bind_ok, bind_fail]

theorem remove_spoke_exact (env : Env) (id : U32) :
    spoke_config.remove_spoke env id = (do
      let previous ← storage.get_spoke env id
      if previous.is_deprecated then fail .assertionFailure
      else writeSpokeConfigAndEvent env id { previous with is_deprecated := true }) := by
  unfold spoke_config.remove_spoke
  congr 1
  funext previous
  cases previous.is_deprecated <;>
    simp [writeSpokeConfigAndEvent, events.EventSpoke.new, massert]

theorem deprecated_spoke_curve_config_iff (config : types.SpokeConfig) :
    ValidLiquidationCurveConfig { config with is_deprecated := true } ↔
      ValidLiquidationCurveConfig config := Iff.rfl

private theorem from_u32_projection (f : U32 → Result I128) :
    core.convert.From.from (core.convert.From.mk f) = f := rfl

private theorem into_from_projection {T : Type} (f : core.convert.From I128 T) :
    (core.convert.IntoFrom f).into = f.from := rfl

private theorem bps_from_eq {T : Type} (f : core.convert.Into T I128) (x : T) :
    math.fp.Bps.from f x = f.into x := by
  unfold math.fp.Bps.from
  exact Aeneas.Std.bind_pure (f.into x)

private theorem bps_from_u32_eq (n : Std.U32) :
    math.fp.Bps.from (core.convert.IntoFrom controller_aeneas.I128.Insts.CoreConvertFromU32) n =
      _root_.I128.Insts.CoreConvertFromU32.from n := by
  have converter : (core.convert.IntoFrom controller_aeneas.I128.Insts.CoreConvertFromU32).into =
      _root_.I128.Insts.CoreConvertFromU32.from := by
    unfold controller_aeneas.I128.Insts.CoreConvertFromU32
    exact (into_from_projection _).trans (from_u32_projection _)
  exact (bps_from_eq _ _).trans (congrFun converter n)

private theorem liquidation_curve_uses_config
    (configured : positions.liquidation.curve.LiquidationCurve.from_config config = ok curve) :
    curve.target_hf.val = config.liquidation_target_hf_wad.val ∧
    curve.hf_for_max_bonus.val = config.hf_for_max_bonus_wad.val ∧
    curve.bonus_factor.val = config.liquidation_bonus_factor_bps.val := by
  unfold positions.liquidation.curve.LiquidationCurve.from_config at configured
  obtain ⟨target, targetRead, configured⟩ := pl_bind_ok configured
  obtain ⟨maxHealth, maxHealthRead, configured⟩ := pl_bind_ok configured
  obtain ⟨bps, bpsRead, configured⟩ := pl_bind_ok configured
  have factorRead := (bps_from_u32_eq config.liquidation_bonus_factor_bps).symm.trans bpsRead
  have factor := pl_spec_ok (i128_from_u32_val config.liquidation_bonus_factor_bps) factorRead
  rw [wad_from_same] at targetRead maxHealthRead
  have fields : { target_hf := target, hf_for_max_bonus := maxHealth, bonus_factor := bps } = curve :=
    Result.ok_injective configured
  rw [← fields, ← Result.ok_injective targetRead, ← Result.ok_injective maxHealthRead]
  exact ⟨rfl, rfl, factor⟩

/-- Construct the estimator domain from the snapshot, the configured
thresholds and bonus factor, and the portfolio debt cap. -/
theorem liquidation_estimate_domain_from_config
    (snapshot : LiquidationSnapshotEstimateBounds snap bounds)
    (configured : positions.liquidation.curve.LiquidationCurve.from_config config = ok curve)
    (validConfig : ValidLiquidationCurveConfig config)
    (debtCap : snap.total_debt.val ≤ 10^36) :
    EstDomain snap bounds curve := by
  obtain ⟨target, maxHealth, factor⟩ := liquidation_curve_uses_config configured
  obtain ⟨targetGt, targetLe, maxHealthPos, maxHealthLt, factorPos, factorLe⟩ := validConfig
  exact ⟨by rw [maxHealth]; exact maxHealthPos.le, by rw [maxHealth, target]; exact maxHealthLt,
    by rw [target]; exact targetGt, by rw [target]; exact targetLe,
    by rw [factor]; exact factorPos.le, by rw [factor]; exact factorLe,
    snapshot.baseNonnegative, snapshot.baseLeMaximum, snapshot.maximumFits, fun _ => snapshot.maximumRate,
    snapshot.healthNonnegative, snapshot.proportionNonnegative, snapshot.collateralNonnegative,
    snapshot.weightedNonnegative, snapshot.debtNonnegative, debtCap, snapshot.healthConsistent⟩

/-- On an insolvent snapshot with positive seizure proportion and health below one,
the returned quote is the floor of collateral divided by one plus the bonus.
The cap at total debt is inactive. -/
theorem liquidation_insolvent_quote_floor (env : Env)
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve)
    (domain : EstDomain snap bounds curve)
    (quote : math.fp.Wad) (bonus : math.fp.Bps)
    (returned : positions.liquidation.curve.estimate_liquidation_amount
      env snap bounds curve = ok (quote, bonus))
    (positiveProportion : 0 < snap.proportion_seized.val)
    (unhealthy : snap.hf.val < 10^18)
    (insolvent : snap.total_collateral.val < snap.total_debt.val) :
    IsFloor (snap.total_collateral.val * 10^18) (10^18 + bonus.val * 10^14) quote.val := by
  have verified := estimate_liquidation_amount_spec env snap bounds curve domain
  rw [returned] at verified
  obtain ⟨_, _, _, _, _, estimate⟩ := (WP.spec_ok (quote, bonus)).mp verified
  obtain ⟨_, _, insolventEstimate, _, _⟩ := estimate ⟨positiveProportion, unhealthy⟩
  obtain ⟨baseBonus, floor, floorCorrect, debtCapped⟩ := insolventEstimate insolvent
  have bonusNonnegative : 0 ≤ bonus.val := baseBonus.symm ▸ domain.base0
  have factor : 10^18 ≤ 10^18 + bonus.val * 10^14 := by omega
  rw [← baseBonus] at floorCorrect
  have factorPositive : 0 < 10^18 + bonus.val * 10^14 := by omega
  have lower := ((isFloor_pos factorPositive).mp floorCorrect).1
  have collateralNonnegative := domain.C0
  have floorLeCollateral : floor ≤ snap.total_collateral.val := by
    by_contra! greater
    have scaled := mul_le_mul_of_nonneg_left factor (show 0 ≤ floor by omega)
    linarith
  rwa [debtCapped, min_eq_left (by omega)]

/-- A zero rounded seizure proportion forces zero bonus when the planner
uses the threshold-derived maximum. If the target quote falls below
collateral, the residual debt is below the dust threshold and the estimator
promotes the quote to the entire debt. -/
theorem liquidation_zero_proportion_quote_bound (env : Env)
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bounds : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve)
    (domain : EstDomain snap bounds curve)
    (quote : math.fp.Wad) (bonus : math.fp.Bps)
    (returned : positions.liquidation.curve.estimate_liquidation_amount
      env snap bounds curve = ok (quote, bonus))
    (zeroProportion : snap.proportion_seized.val = 0)
    (proportionRounded : 0 < snap.total_collateral.val →
      IsHalfUp (snap.weighted_collateral.val * 10^18) snap.total_collateral.val snap.proportion_seized.val)
    (maximum : positions.liquidation.curve.max_bonus_for_threshold env snap.proportion_seized = ok bounds.max)
    (insolvent : snap.total_collateral.val < snap.total_debt.val) :
    bonus.val = 0 ∧ snap.total_collateral.val ≤ quote.val := by
  have maxSpec := max_bonus_for_threshold_spec env snap.proportion_seized
  rw [maximum, WP.spec_ok] at maxSpec
  have zeroMaximum := maxSpec.1 zeroProportion.le
  have verified := estimate_liquidation_amount_spec env snap bounds curve domain
  rw [returned] at verified
  obtain ⟨scaled, _, scaledLower, scaledUpper, estimate⟩ :=
    (WP.spec_ok (quote, bonus)).mp verified
  obtain ⟨bonusEq, ideal, target, dust⟩ := estimate.1 (Or.inl zeroProportion.le)
  have scaledZero : scaled.val = 0 := by
    have := domain.base0
    omega
  refine ⟨bonusEq.trans scaledZero, ?_⟩
  by_cases collateralPositive : 0 < snap.total_collateral.val
  · have rounded := (proportionRounded collateralPositive).lt_mul
    rw [zeroProportion, zero_mul] at rounded
    have weightedSmall : snap.weighted_collateral.val < 5 * 10^18 := by
      have := domain.Dmax
      omega
    obtain ⟨cap, rate, targetDebt, capRounded, rateRounded, targetRounded, direct, solved⟩ := target
    rw [scaledZero] at capRounded
    norm_num at capRounded
    have capEq : cap = snap.total_collateral.val :=
      capRounded.unique (by norm_num) (IsHalfUp.mul_self _ _ (by norm_num))
    rw [zeroProportion] at rateRounded
    simp only [zero_mul] at rateRounded
    have rateEq : rate = 0 :=
      rateRounded.unique (by norm_num) (by norm_num [IsHalfUp])
    have targetPos := domain.tW
    have weightedNonneg := domain.Wc0
    have idealBound : ideal = snap.total_collateral.val ∨
        snap.total_debt.val - snap.weighted_collateral.val ≤ ideal := by
      by_cases early : curve.target_hf.val ≤ rate ∨ targetDebt ≤ snap.weighted_collateral.val
      · exact Or.inl (by rw [direct early, capEq, min_eq_left insolvent.le])
      · obtain ⟨q, rounded, eq⟩ := solved (by omega) (by omega)
        rw [rateEq, sub_zero] at rounded
        have qBound : snap.total_debt.val - snap.weighted_collateral.val ≤ q := by
          by_contra! h
          have qProduct := mul_le_mul_of_nonneg_right
            (show q + 1 ≤ snap.total_debt.val - snap.weighted_collateral.val by omega)
            (show 0 ≤ curve.target_hf.val by omega)
          have weightedProduct := mul_le_mul_of_nonneg_left
            (show (10^18 : Int) ≤ curve.target_hf.val by omega) weightedNonneg
          have targetError := targetRounded.lt_mul
          have solveError := rounded.lt_mul
          nlinarith only [qProduct, weightedProduct, targetError, solveError, targetPos]
        rw [eq, capEq]
        by_cases capReached : snap.total_collateral.val ≤ q
        · exact Or.inl (by rw [min_eq_right capReached, min_eq_left insolvent.le])
        · exact Or.inr (by rwa [min_eq_left (le_of_not_ge capReached),
            min_eq_left (by omega : q ≤ snap.total_debt.val)])
    by_cases tail : 0 < snap.total_debt.val - ideal ∧ snap.total_debt.val - ideal < 5 * 10^18
    · rw [dust.1 tail]
      omega
    · rw [dust.2 tail]
      rcases idealBound with eq | nearDebt
      · omega
      · omega
  · have estimateSummary := liquidation_estimate_vertical_spec env snap bounds curve domain (quote, bonus) returned
    have nonnegative : 0 ≤ quote.val := estimateSummary.repaymentNonnegative
    omega

/-- Full measured credit bounds the snapshot's collateral by bonus-adjusted
repayment, the capped quote allowance, and one raw WAD unit for quote flooring. -/
theorem liquidation_seize_all_collateral_bound
    (verified : NormSpec planCtx acc payments env snap bounds curve plan)
    (seizeAll : plan.seize_all = true)
    (domain : EstDomain snap bounds curve)
    (proportionRounded : 0 < snap.total_collateral.val →
      IsHalfUp (snap.weighted_collateral.val * 10^18) snap.total_collateral.val snap.proportion_seized.val)
    (maximum : positions.liquidation.curve.max_bonus_for_threshold env snap.proportion_seized = ok bounds.max)
    (unhealthy : snap.hf.val < 10^18)
    (fullyCredited : received = usdSum plan.repaid) :
    snap.total_collateral.val * 10^18 <
      (received + min (lsum legUnit plan.repaid) (10^16) + 1) *
        (10^18 + plan.bonus.val * 10^14) := by
  obtain ⟨quote, returned, insolvent, _, quoteCovered⟩ :=
    verified.seize_all_measured_quote_coverage seizeAll fullyCredited
  obtain ⟨_, _, _, _, _, _, _, _, _, _, _, _, _, _, _, _, bonusNonnegative, _⟩ := verified
  have factorPositive : 0 < 10^18 + plan.bonus.val * 10^14 := by omega
  have withRounding : quote.val + 1 ≤ received + min (lsum legUnit plan.repaid) (10^16) + 1 := by
    omega
  have covered := mul_le_mul_of_nonneg_right withRounding factorPositive.le
  apply lt_of_lt_of_le _ covered
  by_cases positive : 0 < snap.proportion_seized.val
  · have floor := liquidation_insolvent_quote_floor env snap bounds curve domain quote plan.bonus
      returned positive unhealthy insolvent
    simpa only [add_mul, one_mul] using ((isFloor_pos factorPositive).mp floor).2
  · have zero : snap.proportion_seized.val = 0 := le_antisymm (le_of_not_gt positive) domain.p0
    obtain ⟨bonusZero, collateralBound⟩ := liquidation_zero_proportion_quote_bound
      env snap bounds curve domain quote plan.bonus returned zero proportionRounded maximum insolvent
    rw [bonusZero]
    simp only [zero_mul, add_zero]
    exact mul_lt_mul_of_pos_right (by omega) (by norm_num)

/-- Gross value of the unscaled seize-all legs, using the exact share, index
and price products. The snapshot uses the same context and half-up valuation.
Both sides are scaled by twice the exact-value denominator. -/
theorem liquidation_seize_all_share_value_bound
    (verified : NormSpec planCtx acc payments env snap bounds curve plan)
    (seizeAll : plan.seize_all = true)
    (domain : EstDomain snap bounds curve)
    (proportionRounded : 0 < snap.total_collateral.val →
      IsHalfUp (snap.weighted_collateral.val * 10^18) snap.total_collateral.val snap.proportion_seized.val)
    (maximum : positions.liquidation.curve.max_bonus_for_threshold env snap.proportion_seized = ok bounds.max)
    (unhealthy : snap.hf.val < 10^18)
    (fullyCredited : received = usdSum plan.repaid)
    (ctx : context.Context)
    (supply : List (types.HubAssetKey × types.AccountPositionRaw))
    (seized : List types.SeizeEntry)
    (snapshotValue : snap.total_collateral.val = lsum (rHU ctx) supply)
    (supplyDomain : ∀ e ∈ supply, RawSupplyOK ctx e)
    (out : SzOut (planLeg ctx snap.total_collateral.val plan) Prod.fst ctx supply seized) :
    2 * lsum (fun e => e.scaled_amount.val * e.market_index.supply_index.val *
      e.feed.price_wad.val) seized <
      2 * (10^27 * 10^9) *
        ((received + min (lsum legUnit plan.repaid) (10^16) + 1) *
          (10^18 + plan.bonus.val * 10^14)) +
      supply.length * (10^27 * 10^9 * 10^18 : Int) +
      10^27 * (10^9 + 1) * lsum (fun e => priceOf ctx e.1.asset) supply := by
  have rounding (legs : List (types.HubAssetKey × types.AccountPositionRaw))
      (valid : ∀ e ∈ legs, RawSupplyOK ctx e)
      (entries : List types.SeizeEntry)
      (outputs : SzOut (planLeg ctx snap.total_collateral.val plan) Prod.fst ctx legs entries) :
      2 * lsum (fun e => e.scaled_amount.val * e.market_index.supply_index.val *
        e.feed.price_wad.val) entries ≤
        (2 * lsum (rHU ctx) legs + legs.length) * (10^27 * 10^9 * 10^18 : Int) +
        10^27 * (10^9 + 1) * lsum (fun e => priceOf ctx e.1.asset) legs := by
    induction legs generalizing entries with
    | nil =>
      change entries = [] at outputs
      subst entries
      simp [lsum]
    | cons e rest ih =>
      obtain ⟨_, ⟨shares, index, price, _, _⟩, _⟩ := valid e (List.mem_cons_self ..)
      have exactNonnegative : 0 ≤ rExact ctx e :=
        mul_nonneg (mul_nonneg shares index) price
      have legBound := exact_le_half_up_with_rounding e.2.scaled_amount.val
        (supplyIndexOf ctx e.1) (priceOf ctx e.1.asset) price
      change 2 * rExact ctx e ≤
        (2 * rHU ctx e + 1) * (10^27 * 10^9 * 10^18) +
          10^27 * (10^9 + 1) * priceOf ctx e.1.asset at legBound
      have restValid := fun x mem => valid x (List.mem_cons_of_mem _ mem)
      unfold SzOut at outputs
      split at outputs
      · obtain ⟨entry, remaining, rfl, fields, remainingOut⟩ := outputs
        obtain ⟨_, _, _, seizedShares, _, _, entryPrice, _, entryIndex⟩ := fields
        have exactValue : entry.scaled_amount.val * entry.market_index.supply_index.val *
            entry.feed.price_wad.val = rExact ctx e := by
          rw [seizedShares, entryIndex, entryPrice]
          simp [rExact, SzLeg.Seized, SzLeg.Capped, planLeg, legOfRaw, seizeAll]
        have restBound := ih restValid remaining remainingOut
        simp only [lsum_cons, List.length_cons, Nat.cast_add, Nat.cast_one, exactValue]
        linear_combination legBound + restBound
      · have restBound := ih restValid entries outputs
        simp only [lsum_cons, List.length_cons, Nat.cast_add, Nat.cast_one]
        linear_combination 2 * exactNonnegative + legBound + restBound
  have aggregate := rounding supply supplyDomain seized out
  rw [← snapshotValue] at aggregate
  have collateral := liquidation_seize_all_collateral_bound verified seizeAll domain
    proportionRounded maximum unhealthy fullyCredited
  linear_combination aggregate + (2 * (10^27 * 10^9)) * collateral

/-- Sum of seized shares times the corresponding supply index and price.
Divide by RAY and the share-to-WAD and price scales for the value in raw WAD. -/
def seizedShareValueNumerator (entries : List types.SeizeEntry) : Int :=
  lsum (fun e => e.scaled_amount.val * e.market_index.supply_index.val *
    e.feed.price_wad.val) entries

/-- Zero measured credit zeros every permitted seizure field, independently
of prices and indexes. This covers both the asset and Credit amounts. -/
theorem zero_credit_seizure_amounts {planned : Int} (plannedPositive : 0 < planned)
    {seized permitted : List types.SeizeEntry}
    (adjusted : (0 = planned ∧ permitted = seized) ∨
      List.Forall₂ (ScaledEntry 0 planned) seized permitted) :
    ∀ e ∈ permitted, e.scaled_amount.val = 0 ∧ e.bonus_scaled.val = 0 ∧
      e.amount.val = 0 ∧ e.protocol_fee.val = 0 := by
  have zeroFloor {d q : Int} (positive : 0 < d) (floor : IsFloor 0 d q) : q = 0 := by
    exact le_antisymm (IsFloor.le_of positive floor (by simp))
      (IsFloor.nonneg_of positive floor le_rfl)
  rcases adjusted with ⟨eq, _⟩ | scaled
  · omega
  induction scaled with
  | nil => simp
  | @cons original scaledEntry originals scaledEntries entry _ ih =>
    intro e member
    rcases List.mem_cons.mp member with rfl | tail
    · obtain ⟨_, _, _, _, shares, bonus, ⟨a, sh, m, requested, underlying, units, amount⟩,
        ⟨f, fee, cappedFee⟩⟩ := entry
      have sharesZero := zeroFloor plannedPositive (by simpa using shares)
      have bonusZero := zeroFloor plannedPositive (by simpa using bonus)
      have requestedZero : a = 0 := zeroFloor plannedPositive (by simpa using requested)
      have underlyingZero : m = 0 := zeroFloor (by norm_num : (0 : Int) < 10^27)
        (by simpa [sharesZero] using underlying)
      have unitsZero : sh = 0 := zeroFloor (pow_pos (by decide : (0 : Int) < 10) _)
        (by simpa [underlyingZero] using units)
      have amountZero : e.amount.val = 0 := by simpa [requestedZero, unitsZero] using amount
      have feeZero : f = 0 := zeroFloor plannedPositive (by simpa using fee)
      exact ⟨sharesZero, bonusZero, amountZero, by simpa [feeZero, amountZero] using cappedFee⟩
    · exact ih e tail

private theorem scaled_share_value_bound {received planned : Int}
    (plannedPositive : 0 < planned) {seized permitted : List types.SeizeEntry}
    (scaled : List.Forall₂ (ScaledEntry received planned) seized permitted)
    (marketValues : ∀ e ∈ seized, 0 ≤ e.market_index.supply_index.val ∧ 0 ≤ e.feed.price_wad.val) :
    planned * seizedShareValueNumerator permitted ≤ received * seizedShareValueNumerator seized := by
  induction scaled with
  | nil => simp [seizedShareValueNumerator, lsum]
  | @cons e e' es es' step rest ih =>
    obtain ⟨indexNonneg, priceNonneg⟩ := marketValues e (by simp)
    obtain ⟨_, feed, index, _, floor, _⟩ := step
    have shares := ((isFloor_pos plannedPositive).mp floor).1
    have leg := mul_le_mul_of_nonneg_right
      (mul_le_mul_of_nonneg_right shares indexNonneg) priceNonneg
    rw [seizedShareValueNumerator, seizedShareValueNumerator, lsum_cons, lsum_cons,
      mul_add, mul_add, feed, index]
    exact add_le_add (by simpa only [mul_assoc, mul_comm, mul_left_comm] using leg)
      (ih fun leg member => marketValues leg (List.mem_cons_of_mem _ member))

/-- The ceiling for twice the planned share-value numerator, including
the quote and snapshot valuation allowances. -/
noncomputable def seizeAllValueCeiling (ctx : context.Context)
    (supply : List (types.HubAssetKey × types.AccountPositionRaw))
    (plan : positions.liquidation.math.NormalizedRepaymentPlan) : Int :=
  2 * (10^27 * 10^9) *
    ((usdSum plan.repaid + min (lsum legUnit plan.repaid) (10^16) + 1) *
      (10^18 + plan.bonus.val * 10^14)) +
    supply.length * (10^27 * 10^9 * 10^18 : Int) +
    10^27 * (10^9 + 1) * lsum (fun e => priceOf ctx e.1.asset) supply

/-- The value ceiling for permitted gross seizure shares, multiplied through
by the positive planned repayment and the valuation denominator. -/
def SeizeAllRepaymentBacked (ctx : context.Context)
    (supply : List (types.HubAssetKey × types.AccountPositionRaw))
    (plan : positions.liquidation.math.NormalizedRepaymentPlan)
    (received : Int) (permitted : List types.SeizeEntry) : Prop :=
  usdSum plan.repaid * (2 * seizedShareValueNumerator permitted) ≤
    received * seizeAllValueCeiling ctx supply plan

/-- Gross share value after receipt adjustment, for both full and short credit.
With short credit the entire planned bound, including its rounding allowance,
is multiplied by the measured/planned ratio. With zero credit the bound is zero.
This statement applies to the source seizure list before external settlement. -/
theorem liquidation_measured_seize_all_share_value_bound
    (verified : NormSpec planCtx acc payments env snap bounds curve plan)
    (seizeAll : plan.seize_all = true)
    (domain : EstDomain snap bounds curve)
    (proportionRounded : 0 < snap.total_collateral.val →
      IsHalfUp (snap.weighted_collateral.val * 10^18) snap.total_collateral.val snap.proportion_seized.val)
    (maximum : positions.liquidation.curve.max_bonus_for_threshold env snap.proportion_seized = ok bounds.max)
    (unhealthy : snap.hf.val < 10^18)
    (ctx : context.Context)
    (supply : List (types.HubAssetKey × types.AccountPositionRaw))
    (seized permitted : List types.SeizeEntry)
    (snapshotValue : snap.total_collateral.val = lsum (rHU ctx) supply)
    (supplyDomain : ∀ e ∈ supply, RawSupplyOK ctx e)
    (out : SzOut (planLeg ctx snap.total_collateral.val plan) Prod.fst ctx supply seized)
    (receivedNonneg : 0 ≤ received)
    (receiptAdjustment : (received = usdSum plan.repaid ∧ permitted = seized) ∨
      List.Forall₂ (ScaledEntry received (usdSum plan.repaid)) seized permitted) :
    SeizeAllRepaymentBacked ctx supply plan received permitted := by
  unfold SeizeAllRepaymentBacked seizeAllValueCeiling
  obtain ⟨_, _, _, plannedPositive, _⟩ :=
    verified.seize_all_measured_quote_coverage seizeAll (rfl : usdSum plan.repaid = _)
  have plannedBound := liquidation_seize_all_share_value_bound verified seizeAll domain
    proportionRounded maximum unhealthy (rfl : usdSum plan.repaid = _) ctx supply seized
    snapshotValue supplyDomain out
  have receiptBound : usdSum plan.repaid * seizedShareValueNumerator permitted ≤
      received * seizedShareValueNumerator seized := by
    rcases receiptAdjustment with ⟨rfl, rfl⟩ | scaled
    · exact le_rfl
    · apply scaled_share_value_bound plannedPositive scaled
      intro entry member
      obtain ⟨leg, legMember, _, fields⟩ := out.mem entry member
      obtain ⟨_, ⟨_, indexNonneg, priceNonneg, _, _⟩, _⟩ := supplyDomain leg legMember
      obtain ⟨_, _, _, _, _, _, price, _, index⟩ := fields
      rw [index, price]
      exact ⟨indexNonneg, priceNonneg⟩
  refine (le_trans ?_ (mul_le_mul_of_nonneg_left plannedBound.le receivedNonneg))
  simpa only [seizedShareValueNumerator, mul_assoc, mul_comm, mul_left_comm] using
    (mul_le_mul_of_nonneg_left receiptBound (by norm_num : (0 : Int) ≤ 2))

/-- Value of one native unit, in the same numerator units as
`seizedShareValueNumerator`. The common denominator for raw USD WAD
is RAY times the RAY-to-WAD factor times the price scale. -/
def seizureNativeQuote (entry : types.SeizeEntry) : Int :=
  10^27 * 10^(27 - entry.feed.asset_decimals.val) * entry.feed.price_wad.val

/-- The two half-up conversions can each round upward on a full receipt.
Short receipts floor both conversions and require zero extra allowance. -/
def seizureRequestRounding (planned received : Int) (entries : List types.SeizeEntry) : Int :=
  if received = planned then
    lsum (fun entry => 10^27 * (10^(27 - entry.feed.asset_decimals.val) + 1) * entry.feed.price_wad.val) entries
  else 0

/-- Convert the Controller's actual native withdrawal requests to the
same value numerator used in the measured-repayment share ceiling. -/
theorem liquidation_seize_all_request_value_bound
    {ctx : context.Context} {total received : Int} {supply : List (types.HubAssetKey × types.AccountPositionRaw)}
    {plan : positions.liquidation.math.NormalizedRepaymentPlan} {seized permitted : List types.SeizeEntry}
    (seizeAll : plan.seize_all = true)
    (positive : 0 < usdSum plan.repaid)
    (domain : ∀ e ∈ supply, RawSupplyOK ctx e)
    (out : SzOut (planLeg ctx total plan) Prod.fst ctx supply seized)
    (adjusted : (received = usdSum plan.repaid ∧ permitted = seized) ∨
      List.Forall₂ (ScaledEntry received (usdSum plan.repaid)) seized permitted)
    (backed : SeizeAllRepaymentBacked ctx supply plan received permitted) :
    (∀ entry ∈ permitted, 0 ≤ seizureNativeQuote entry) ∧
      usdSum plan.repaid * (2 * lsum (fun entry => entry.amount.val * seizureNativeQuote entry) permitted) ≤
        received * seizeAllValueCeiling ctx supply plan +
          usdSum plan.repaid * seizureRequestRounding (usdSum plan.repaid) received permitted := by
  let value := fun (e : types.SeizeEntry) => e.scaled_amount.val * e.market_index.supply_index.val * e.feed.price_wad.val
  let rounding := fun (e : types.SeizeEntry) => 10^27 * (10^(27 - e.feed.asset_decimals.val) + 1) * e.feed.price_wad.val
  have prices (entry : types.SeizeEntry) (member : entry ∈ seized) : 0 ≤ entry.feed.price_wad.val := by
    obtain ⟨row, inSupply, _, fields⟩ := out.mem entry member
    obtain ⟨_, ⟨_, _, price, _, _⟩, _⟩ := domain row inSupply
    have priceEq : entry.feed.price_wad.val = priceOf ctx row.1.asset := fields.2.2.2.2.2.2.1
    rwa [priceEq]
  have permittedPrices : ∀ entry ∈ permitted, 0 ≤ entry.feed.price_wad.val := by
    rcases adjusted with ⟨_, equal⟩ | scaled
    · simpa only [equal] using prices
    · clear out backed
      induction scaled with
      | nil => simp
      | @cons entry next rest tail step aligned ih =>
        intro e member
        rcases List.mem_cons.mp member with rfl | inTail
        · rw [step.2.1]
          exact prices entry (by simp)
        · exact ih (fun original mem => prices original (List.mem_cons_of_mem _ mem)) e inTail
  have converted :
      2 * lsum (fun entry => entry.amount.val * seizureNativeQuote entry) permitted ≤
        2 * seizedShareValueNumerator permitted + seizureRequestRounding (usdSum plan.repaid) received permitted := by
    rw [← sz_lsum_mul_left]
    rcases adjusted with ⟨same, equal⟩ | scaled
    · subst permitted
      have leg (entry : types.SeizeEntry) (member : entry ∈ seized) :
          2 * (entry.amount.val * seizureNativeQuote entry) ≤ 2 * value entry + rounding entry := by
        obtain ⟨row, _, _, fields⟩ := out.mem entry member
        obtain ⟨_, amount, _, shares, _, _, _, decimals, index⟩ := fields
        have full : (planLeg ctx total plan row).sa = true := seizeAll
        have sharesEq : entry.scaled_amount.val = row.2.scaled_amount.val := by
          simpa [SzLeg.Seized, SzLeg.Capped, full, planLeg, legOfRaw, seizeAll] using shares
        let d : Int := 10^(27 - entry.feed.asset_decimals.val)
        have dPos : 0 < d := by dsimp [d]; positivity
        have amountEq : entry.amount.val = huD (huD (entry.scaled_amount.val * entry.market_index.supply_index.val) (10^27)) d := by
          dsimp only [d]
          rw [sharesEq, index, decimals]
          simpa [SzLeg.Amt, SzLeg.Capped, SzLeg.A, SzLeg.Dd, planLeg, legOfRaw, seizeAll] using amount
        have ray := (sz_huD_bounds (entry.scaled_amount.val * entry.market_index.supply_index.val) (10^27) (by norm_num)).1
        have native := (sz_huD_bounds (huD (entry.scaled_amount.val * entry.market_index.supply_index.val) (10^27)) d dPos).1
        rw [← amountEq] at native
        have converted := calc
          2 * entry.amount.val * d * 10^27
              ≤ (2 * huD (entry.scaled_amount.val * entry.market_index.supply_index.val) (10^27) + d) * 10^27 :=
            mul_le_mul_of_nonneg_right native (by norm_num)
          _ ≤ 2 * (entry.scaled_amount.val * entry.market_index.supply_index.val) + 10^27 * (d + 1) := by
            linear_combination ray
        simpa only [value, rounding, seizureNativeQuote, d, mul_add, add_mul, mul_assoc, mul_comm, mul_left_comm]
          using mul_le_mul_of_nonneg_right converted (prices entry member)
      rw [seizureRequestRounding, ite_eq_left same, seizedShareValueNumerator, ← sz_lsum_lin value rounding]
      exact lsum_le leg
    · have shortBound : lsum (fun entry => 2 * (entry.amount.val * seizureNativeQuote entry)) permitted ≤
          2 * seizedShareValueNumerator permitted ∧
          0 ≤ lsum rounding permitted := by
        clear out backed permittedPrices
        induction scaled with
        | nil => simp [seizedShareValueNumerator]
        | @cons entry next rest tail step aligned ih =>
          obtain ⟨_, feed, index, _, _, _, ⟨a, units, ray, _, rayFloor, unitsFloor, amount⟩, _⟩ := step
          have p := prices entry (by simp)
          have dPos : 0 < (10 : Int)^(27 - entry.feed.asset_decimals.val) := by positivity
          have unitsBound := ((isFloor_pos dPos).mp unitsFloor).1
          have rayBound := ((isFloor_pos (by norm_num : (0 : Int) < 10^27)).mp rayFloor).1
          have native := calc
            next.amount.val * 10^(27 - entry.feed.asset_decimals.val) * 10^27
                ≤ units * 10^(27 - entry.feed.asset_decimals.val) * 10^27 := by
              exact mul_le_mul_of_nonneg_right (mul_le_mul_of_nonneg_right (amount.trans_le (min_le_right a units)) dPos.le) (by norm_num)
            _ ≤ ray * 10^27 := mul_le_mul_of_nonneg_right unitsBound (by norm_num)
            _ ≤ next.scaled_amount.val * entry.market_index.supply_index.val := rayBound
          have leg : 2 * (next.amount.val * seizureNativeQuote next) ≤ 2 * value next := by
            simpa only [value, seizureNativeQuote, feed, index, mul_assoc, mul_comm, mul_left_comm] using
              mul_le_mul_of_nonneg_left (mul_le_mul_of_nonneg_right native p) (by norm_num : (0 : Int) ≤ 2)
          have nextRounding : 0 ≤ rounding next := by
            simp only [rounding, feed]
            positivity
          obtain ⟨tailBound, tailRounding⟩ := ih (fun e member => prices e (List.mem_cons_of_mem _ member))
          simp only [seizedShareValueNumerator, lsum_cons] at tailBound ⊢
          constructor
          · change 2 * (next.amount.val * seizureNativeQuote next) + _ ≤ 2 * (value next + _)
            omega
          · exact add_nonneg nextRounding tailRounding
      obtain ⟨shortBound, roundingNonnegative⟩ := shortBound
      have allowance : 0 ≤ seizureRequestRounding (usdSum plan.repaid) received permitted := by
        unfold seizureRequestRounding
        split
        · exact roundingNonnegative
        · rfl
      omega
  have bound := mul_le_mul_of_nonneg_left converted positive.le
  unfold SeizeAllRepaymentBacked at backed
  rw [mul_add] at bound
  refine ⟨?_, bound.trans (add_le_add backed le_rfl)⟩
  intro entry member
  have p := permittedPrices entry member
  unfold seizureNativeQuote
  positivity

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

/-- Seize-all skips the partial whole-unit branch that can create a
repayment release. The normalized repayment reaches execution unchanged. -/
theorem liquidation_seize_all_preserves_normalized_repayment
    (env : Env) (acc : types.Account) (tc : math.fp.Wad)
    (rep : positions.liquidation.math.NormalizedRepaymentPlan) (ctx : context.Context)
    (seizeAll : rep.seize_all = true)
    (positiveCollateral : 0 < tc.val) (repayNonnegative : 0 ≤ rep.repay_usd.val)
    (bonusNonnegative : 0 ≤ rep.bonus.val) (bonusFits : rep.bonus.val ≤ 10^8)
    (budgetFits : szBudget rep.repay_usd.val rep.bonus.val < 2^127)
    (legs : ∀ e ∈ acc.supply_positions, Serves ctx e.1 ∧ SzLegOK (planLeg ctx tc.val rep e)) :
    (do
      let ((seized, unbacked), next) ←
        positions.liquidation.math.calculate_seized_collateral env acc tc rep ctx
      let repayment ← positions.liquidation.math.release_unbacked_repayment env rep unbacked
      ok ((seized, repayment), next)) ⦃ r =>
        r.2 = ctx ∧ r.1.2 = rep ∧
        SzOut (planLeg ctx tc.val rep) Prod.fst ctx acc.supply_positions r.1.1 ⦄ := by
  have zero : lsum (fun e => (planLeg ctx tc.val rep e).Uns) acc.supply_positions = 0 := by
    simp [lsum, planLeg, legOfRaw, SzLeg.Uns, SzLeg.WU, seizeAll]
  apply WP.spec_bind (calculate_seized_collateral_spec env acc tc rep ctx positiveCollateral
    repayNonnegative bonusNonnegative bonusFits budgetFits legs (by rw [zero]; norm_num))
  rintro ⟨⟨seized, unbacked⟩, next⟩ ⟨unchanged, built, amount⟩
  have releasedZero : unbacked.val = 0 := by simpa [zero] using amount
  simpa [positions.liquidation.math.release_unbacked_repayment, wad_le, est_WAD_ZERO_val,
    releasedZero, bind_ok, WP.spec_ok] using And.intro unchanged built

private theorem release_preserves_seize_all (env : Env)
    (rep : positions.liquidation.math.NormalizedRepaymentPlan) (excess : math.fp.Wad) :
    Rets (positions.liquidation.math.release_unbacked_repayment env rep excess)
      (fun released => released.seize_all = rep.seize_all) := by
  unfold positions.liquidation.math.release_unbacked_repayment
  rets_all (exact Rets.ok rfl)

/-- Range and market conditions for the seizure calculation on the
repayment and cache returned by normalization. -/
def SeizureCalculationDomain (acc : types.Account) (tc : math.fp.Wad)
    (rep : positions.liquidation.math.NormalizedRepaymentPlan) (ctx : context.Context) : Prop :=
  0 ≤ rep.repay_usd.val ∧ 0 ≤ rep.bonus.val ∧ rep.bonus.val ≤ 10^8 ∧
  szBudget rep.repay_usd.val rep.bonus.val < 2^127 ∧
  ∀ e ∈ acc.supply_positions, Serves ctx e.1 ∧ SzLegOK (planLeg ctx tc.val rep e)

/-- On every successful normalization, a seize-all flag implies insolvency.
This follows from the extracted branch before any valuation assumptions. -/
theorem normalized_seize_all_implies_insolvent
    (returned : positions.liquidation.math.normalize_repayment_plan
      env acc pays snap bounds curve ctx = ok (repayment, after))
    (seizeAll : repayment.seize_all = true) :
    snap.total_collateral.val < snap.total_debt.val := by
  by_contra! solvent
  have flag : Rets
      (positions.liquidation.math.normalize_repayment_plan env acc pays snap bounds curve ctx)
      (fun r => r.1.seize_all = false) := by
    unfold positions.liquidation.math.normalize_repayment_plan
    simp only [wad_lt, not_lt.mpr solvent, decide_false, bind_ok, Bool.false_eq_true, ↓reduceIte]
    rets_all (exact Rets.ok rfl)
  have mismatch : repayment.seize_all = false := flag _ returned
  simp [seizeAll] at mismatch

/-- Bounds on the actual merged repayment rows. -/
structure LiquidationRepaymentBounds (ctx : context.Context) (acc : types.Account)
    (merged : List (types.HubAssetKey × I128)) : Prop where
  legs : ∀ leg ∈ merged, RepayLegOK ctx acc leg
  trimming : ∀ leg ∈ merged, RepayLegTrimOK ctx acc leg
  lengthFits : merged.length < 2^32
  valueFits : lsum (legUsd ctx acc) merged + lsum (legUnitP ctx) merged < 2^127

/-- A successful seize-all normalization supplies the actual merged rows
and reuses the non-aborting normalization proof on those rows. Insolvency
rules out the whole-unit raise. -/
theorem normalized_seize_all_uses_repayment_bounds
    (returned : positions.liquidation.math.normalize_repayment_plan
      env acc pays snap bounds curve ctx = ok (repayment, after))
    (seizeAll : repayment.seize_all = true)
    (estimate : EstDomain snap bounds curve)
    (debtFits : (acc.borrow_positions : List _).length < 2^32)
    (admitted : ∀ merged, payment_legs.aggregate_positive_payments env pays = ok merged →
      LiquidationRepaymentBounds ctx acc merged) :
    ∃ merged, payment_legs.aggregate_positive_payments env pays = ok merged ∧
      after = ctx ∧
      (repayment.repays_all_debt = true ↔ repayment.full_close = true ∧ RepayCoversDebt ctx acc repayment.repaid) ∧
      NormSpec ctx acc merged env snap bounds curve repayment := by
  have insolvent := normalized_seize_all_implies_insolvent returned seizeAll
  have planning := returned
  unfold positions.liquidation.math.normalize_repayment_plan at planning
  simp only [aeneas_soroban_shim.Vec.new, bind_ok] at planning
  obtain ⟨_, repaid, _⟩ := pl_bind_ok planning
  unfold positions.liquidation.math.calculate_repayment_amounts at repaid
  simp only [aeneas_soroban_shim.Vec.new, bind_ok] at repaid
  obtain ⟨merged, aggregated, _⟩ := pl_bind_ok repaid
  obtain ⟨legs, trimming, length, fits⟩ := admitted merged aggregated
  obtain ⟨same, coverage, spec⟩ := pl_spec_ok
    (normalize_repayment_plan_spec env acc pays snap bounds curve ctx merged aggregated
      legs trimming length fits estimate (fun _ _ _ _ solvent => (not_le_of_gt insolvent solvent).elim)
      debtFits) returned
  exact ⟨merged, aggregated, same, coverage, spec⟩

/-- In a returned seize-all plan with a nonempty seizure list, settlement
uses the original normalized repayment and the exact calculated share rows.
The separate empty-list release must be accounted for before using this result. -/
theorem finished_liquidation_seize_all_witness
    (finished : positions.liquidation.plan.finish_liquidation_plan
      env acc pays snap bounds config ctx = ok (plan, after))
    (seizeAll : plan.repayment.seize_all = true)
    (nonempty : (plan.seized : List _).isEmpty = false)
    (domain : ∀ curve repayment ready,
      positions.liquidation.curve.LiquidationCurve.from_config config = ok curve →
      positions.liquidation.math.normalize_repayment_plan env acc pays snap bounds curve ctx =
        ok (repayment, ready) →
      SeizureCalculationDomain acc snap.total_collateral repayment ready) :
    ∃ curve ready,
      positions.liquidation.curve.LiquidationCurve.from_config config = ok curve ∧
      positions.liquidation.math.normalize_repayment_plan env acc pays snap bounds curve ctx =
        ok (plan.repayment, ready) ∧
      SzOut (planLeg ready snap.total_collateral.val plan.repayment) Prod.fst ready
        acc.supply_positions plan.seized ∧ after = ready := by
  obtain ⟨curve, repayment, ready, unbacked, next, configured, normalized, calculated, release, finalCache⟩ :=
    finished_liquidation_plan_uses_config env acc pays snap bounds config ctx _ finished
  have positiveCollateral : 0 < snap.total_collateral.val := by
    by_contra! nonpositive
    have empty := calculated
    simp only [positions.liquidation.math.calculate_seized_collateral, aeneas_soroban_shim.Vec.new,
      wad_le, est_WAD_ZERO_val, nonpositive, decide_true, ↓reduceIte, bind_ok,
      Result.ok.injEq, Prod.mk.injEq] at empty
    have rows : (plan.seized : List _) = [] := empty.1.1.symm
    simp [rows] at nonempty
  change (if (plan.seized : List _).isEmpty then
    positions.liquidation.math.release_all_repayment env repayment
    else positions.liquidation.math.release_unbacked_repayment env repayment unbacked) =
    ok plan.repayment at release
  simp only [nonempty, Bool.false_eq_true, ↓reduceIte] at release
  have flag := release_preserves_seize_all env repayment unbacked _ release
  have originalSeizeAll : repayment.seize_all = true := flag.symm.trans seizeAll
  obtain ⟨repayNonneg, bonusNonneg, bonusFits, budgetFits, legs⟩ := domain curve repayment ready configured normalized
  have verified := liquidation_seize_all_preserves_normalized_repayment env acc snap.total_collateral
    repayment ready originalSeizeAll positiveCollateral repayNonneg bonusNonneg bonusFits budgetFits legs
  rw [calculated] at verified
  simp only [bind_ok, Std.uncurry_apply_pair, release, WP.spec_ok] at verified
  obtain ⟨unchangedCache, unchanged, seizures⟩ := verified
  rw [unchanged]
  exact ⟨curve, ready, configured, normalized, seizures, finalCache.trans unchangedCache⟩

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
          positions.debt_settlement.apply_repay_batch env acc liquidator
            events.PositionAction.LiqRepay actions ctx
        ok (received, afterAccount, afterContext, permitted)) :=
  liquidation_measured_seizures_with_offers_eq env liquidator acc ctx repaid seized
    offered pull admitted fits validSeizures

/-- In the source path, full measured credit backs the seize-all quote
within the cap. Any short receipt takes the floored scaling branch. -/
theorem liquidation_measured_seize_all_vertical_spec
    (verified : NormSpec planCtx acc payments env snap bounds curve plan)
    (seizeAll : plan.seize_all = true)
    (liquidator : aeneas_soroban_shim.Address) (ctx : context.Context)
    (seized : List types.SeizeEntry) (offered : Option (List (types.HubAssetKey × Std.I128)))
    (pull : types.RepayEntry → Std.I128)
    (admitted : ∀ entry ∈ plan.repaid, ApplyLegWithPullOK acc liquidator offered pull entry)
    (fits : usdSum plan.repaid < 2^127)
    (validSeizures : lsum (fun entry => creditForPull liquidator entry (pull entry)) plan.repaid <
      usdSum plan.repaid → ∀ entry ∈ seized, SeizeEntryOk entry) :
    ∃ (received : math.fp.Wad) (actions : List types.PoolAction)
        (permitted : List types.SeizeEntry),
      received.val = lsum (fun entry => creditForPull liquidator entry (pull entry)) plan.repaid ∧
      0 ≤ received.val ∧ received.val ≤ usdSum plan.repaid ∧ 0 < usdSum plan.repaid ∧
      ((received.val = usdSum plan.repaid ∧ permitted = seized) ∨
        List.Forall₂ (ScaledEntry received.val (usdSum plan.repaid)) seized permitted) ∧
      (received.val = usdSum plan.repaid →
        permitted = seized ∧ ∃ quote : math.fp.Wad,
          positions.liquidation.curve.estimate_liquidation_amount env snap bounds curve = ok (quote, plan.bonus) ∧
          snap.total_collateral.val < snap.total_debt.val ∧ 0 < received.val ∧
          quote.val ≤ received.val + min (lsum legUnit plan.repaid) (10^16)) ∧
      (received.val < usdSum plan.repaid →
        List.Forall₂ (ScaledEntry received.val (usdSum plan.repaid)) seized permitted) ∧
      (do
        let (actual, afterAccount, afterContext) ← positions.liquidation.apply.apply_liquidation_repayments
          env liquidator acc plan.repaid offered ctx
        let planned ← positions.liquidation.math.sum_repaid_usd env plan.repaid
        let collateral ← positions.liquidation.math.scale_seizures_to_received env seized actual planned
        ok (actual, afterAccount, afterContext, collateral)) =
      (do
        let (_, afterAccount, afterContext) ← positions.debt_settlement.apply_repay_batch env acc liquidator
          events.PositionAction.LiqRepay actions ctx
        ok (received, afterAccount, afterContext, permitted)) := by
  obtain ⟨received, actions, permitted, measured, nonneg, capped, _, full, short, source⟩ :=
    liquidation_measured_repayment_vertical_spec env liquidator acc ctx plan.repaid seized offered
      pull admitted fits validSeizures
  obtain ⟨_, _, _, plannedPositive, _⟩ :=
    verified.seize_all_measured_quote_coverage seizeAll (rfl : usdSum plan.repaid = _)
  have adjusted := (capped.lt_or_eq.imp short (fun eq => And.intro eq (full eq))).symm
  exact ⟨received, actions, permitted, measured, nonneg, capped, plannedPositive, adjusted,
    fun covered => ⟨full covered, verified.seize_all_measured_quote_coverage seizeAll covered⟩,
    short, source⟩

/-- The receipt-adjusted floor on an emitted leg determines its remaining
shares for either full or short credit. -/
theorem liquidation_seize_all_leg_debit
    (ctx : context.Context) (tc received planned : Int)
    (rep : positions.liquidation.math.NormalizedRepaymentPlan)
    (seizeAll : rep.seize_all = true) (plannedPositive : 0 < planned)
    (position : types.HubAssetKey × types.AccountPositionRaw)
    (emitted : (planLeg ctx tc rep position).Emit)
    {seized permitted : types.SeizeEntry}
    (entry : EntryOf ctx position.1 (planLeg ctx tc rep position) seized)
    (sameKey : permitted.hub_asset = seized.hub_asset)
    (floor : IsFloor (seized.scaled_amount.val * received) planned permitted.scaled_amount.val) :
    permitted.hub_asset = position.1 ∧
      position.2.scaled_amount.val - permitted.scaled_amount.val =
        seizeAllRemainingShares ctx tc received planned rep position := by
  obtain ⟨key, _, _, shares, _⟩ := entry
  have full : (planLeg ctx tc rep position).Seized = position.2.scaled_amount.val := by
    simp [SzLeg.Seized, SzLeg.Capped, planLeg, legOfRaw, seizeAll]
  rw [shares, full] at floor
  have debit := IsFloor.unique (ne_of_gt plannedPositive) floor (sz_isFloor_div _ _ plannedPositive)
  exact ⟨sameKey.trans key, by simp [seizeAllRemainingShares, emitted, debit]⟩

private theorem credit_seize_all_rows (env : Env) (planCtx : context.Context)
    (tc received planned : Int) (rep : positions.liquidation.math.NormalizedRepaymentPlan)
    (seizeAll : rep.seize_all = true) (receivedNonneg : 0 ≤ received)
    (receiptBound : received ≤ planned) (plannedPositive : 0 < planned) (account : types.Account)
    (kept rows : List (types.HubAssetKey × types.AccountPositionRaw))
    (layout : account.supply_positions = kept ++ rows)
    (keys : (rows.map Prod.fst).Nodup)
    (fresh : ∀ row ∈ rows, row.1 ∉ kept.map Prod.fst)
    (positive : ∀ row ∈ rows, 0 < row.2.scaled_amount.val)
    (seized permitted : List types.SeizeEntry)
    (output : SzOut (planLeg planCtx tc rep) Prod.fst planCtx rows seized)
    (scaled : List.Forall₂ (fun e p => p.hub_asset = e.hub_asset ∧
      IsFloor (e.scaled_amount.val * received) planned p.scaled_amount.val) seized permitted) :
    ∃ debited,
      List.Forall₂ (fun old new =>
        new.1 = old.1 ∧
        new.2.scaled_amount.val = seizeAllRemainingShares planCtx tc received planned rep old ∧
        new.2.liquidation_threshold = old.2.liquidation_threshold) rows debited ∧
      permitted.foldlM (creditShareDebit env) account =
        ok {account with supply_positions :=
          kept ++ debited.filter (fun row => row.2.scaled_amount != 0#i128)} := by
  induction rows generalizing account kept seized permitted with
  | nil =>
    change seized = [] at output
    subst seized
    cases scaled
    exact ⟨[], .nil, by cases account; simp_all; rfl⟩
  | cons row rest ih =>
    have ⟨headFresh, tailKeys⟩ := List.nodup_cons.mp keys
    have prefixFresh := fresh row (by simp)
    have tailPositive := fun item member => positive item (List.mem_cons_of_mem _ member)
    have tailFresh (processed : types.HubAssetKey × types.AccountPositionRaw)
        (sameKey : processed.1 = row.1) :
        ∀ item ∈ rest, item.1 ∉
          (kept ++ [processed].filter (fun x => x.2.scaled_amount != 0#i128)).map Prod.fst := by
      intro item member
      simp only [List.map_append, List.mem_append, not_or]
      refine ⟨fresh item (List.mem_cons_of_mem _ member), ?_⟩
      intro inProcessed
      obtain ⟨r, hr, key⟩ := List.mem_map.mp inProcessed
      have same : r = processed := by simpa using (List.mem_of_mem_filter hr)
      exact headFresh (List.mem_map.mpr ⟨item, member, by rw [← key, same, sameKey]⟩)
    unfold SzOut at output
    by_cases emits : (planLeg planCtx tc rep row).Emit
    · rw [ite_eq_left emits] at output
      obtain ⟨entry, tail, rfl, fields, tailOutput⟩ := output
      obtain ⟨permit, permits, headScale, tailScale, rfl⟩ := List.forall₂_cons_left_iff.mp scaled
      obtain ⟨key, balance⟩ := liquidation_seize_all_leg_debit planCtx tc received planned rep
        seizeAll plannedPositive row emits fields headScale.1 headScale.2
      have debitVal : permit.scaled_amount.val = row.2.scaled_amount.val * received / planned := by
        simp only [seizeAllRemainingShares, ite_eq_left emits] at balance
        omega
      have held := positive row (by simp)
      have debitNonneg : 0 ≤ permit.scaled_amount.val := by
        rw [debitVal]
        exact sz_div_nonneg _ _ plannedPositive (mul_nonneg held.le receivedNonneg)
      have debitWithin : permit.scaled_amount.val ≤ row.2.scaled_amount.val := by
        rw [debitVal]
        exact sz_div_le_of _ _ _ plannedPositive (mul_le_mul_of_nonneg_left receiptBound held.le)
      obtain ⟨updated, difference, stamp, debitedHead⟩ :=
        creditShareDebit_at_row env account permit row.2 kept rest
          (by simpa only [key, Prod.mk.eta] using layout)
          (by simp [key, prefixFresh, headFresh]) debitNonneg debitWithin
      let head := (permit.hub_asset, updated)
      let nextPrefix := kept ++ [head].filter (fun x => x.2.scaled_amount != 0#i128)
      let next := {account with supply_positions := nextPrefix ++ rest}
      obtain ⟨debited, related, computation⟩ :=
        ih next nextPrefix rfl tailKeys (tailFresh head key) tailPositive tail permits tailOutput tailScale
      refine ⟨head :: debited, .cons ⟨key, difference.trans balance, stamp⟩ related, ?_⟩
      simp only [List.foldlM_cons, debitedHead, bind_tc_ok]
      rw [show head :: debited = [head] ++ debited from rfl, List.filter_append]
      simpa only [next, nextPrefix, head, List.append_assoc]
        using computation
    · rw [ite_eq_right emits] at output
      have nonzero : row.2.scaled_amount ≠ 0#i128 :=
        fun zero => by have h := positive row (by simp); simp [zero] at h
      let nextPrefix := kept ++ [row].filter (fun x => x.2.scaled_amount != 0#i128)
      have nextLayout : account.supply_positions = nextPrefix ++ rest := by
        simpa [nextPrefix, nonzero] using layout
      obtain ⟨debited, related, computation⟩ :=
        ih account nextPrefix nextLayout tailKeys (tailFresh row rfl) tailPositive
          seized permitted output scaled
      refine ⟨row :: debited, .cons ⟨rfl, ?_, rfl⟩ related, ?_⟩
      · simp [seizeAllRemainingShares, emits]
      · rw [show row :: debited = [row] ++ debited from rfl, List.filter_append]
        simpa only [nextPrefix, List.append_assoc]
          using computation

/-- Take post-health directly on the account returned by successful Credit
application with full or short receipts. Seizure preserves the debt from
repayment. The ordered plan and receipt adjustment determine the supply rows. -/
theorem liquidation_credit_seize_all_health (env : Env) (planCtx : context.Context)
    (tc received planned : Int) (rep : positions.liquidation.math.NormalizedRepaymentPlan)
    (seizeAll : rep.seize_all = true) (receivedNonneg : 0 ≤ received)
    (receiptBound : received ≤ planned) (plannedPositive : 0 < planned)
    (account : types.Account) (seized permitted : List types.SeizeEntry)
    (keys : ((account.supply_positions : List _).map Prod.fst).Nodup)
    (positive : ∀ row ∈ account.supply_positions, 0 < row.2.scaled_amount.val)
    (output : SzOut (planLeg planCtx tc rep) Prod.fst planCtx account.supply_positions seized)
    (adjusted : (received = planned ∧ permitted = seized) ∨
      List.Forall₂ (ScaledEntry received planned) seized permitted)
    (out : types.Account × types.Account × context.Context)
    (folded : permitted.foldlM (creditShareDebit env) account = ok out.1)
    (hs : ∀ row ∈ out.1.supply_positions, RawSupplyOK out.2.2 row)
    (hb : ∀ row ∈ out.1.borrow_positions, RawDebtOK out.2.2 row)
    (hsfit : lsum (rCeil out.2.2) out.1.supply_positions < 2^127)
    (hbfit : lsum (rDebt .Ceil out.2.2) out.1.borrow_positions < 2^127) :
    ∃ post : risk.totals.AccountRiskTotals,
      risk.totals.calculate_account_risk_totals env out.2.2 out.1.supply_positions
        out.1.borrow_positions = ok (post, out.2.2) ∧
      post.weighted_collateral.val = lsum (fun row =>
        fv (seizeAllRemainingShares planCtx tc received planned rep row) (supplyIndexOf out.2.2 row.1)
          (priceOf out.2.2 row.1.asset) * rLT row / 10^4) account.supply_positions ∧
      post.total_debt.val = lsum (rDebt .Ceil out.2.2) account.borrow_positions ∧
      post.health_factor.val =
        (if post.total_debt.val = 0 then 2^127 - 1
         else min (2^127 - 1) (post.weighted_collateral.val * 10^18 / post.total_debt.val)) ∧
      (received = 0 → post.weighted_collateral.val = lsum (rLt out.2.2) account.supply_positions) := by
  have debits : List.Forall₂ (fun (e p : types.SeizeEntry) => p.hub_asset = e.hub_asset ∧
      IsFloor (e.scaled_amount.val * received) planned p.scaled_amount.val) seized permitted := by
    rcases adjusted with ⟨rfl, rfl⟩ | scaled
    · apply List.forall₂_same.mpr
      intro entry _
      refine ⟨rfl, (isFloor_pos plannedPositive).mpr ⟨le_rfl, ?_⟩⟩
      omega
    · exact scaled.imp (fun _ _ h => ⟨h.1, h.2.2.2.2.1⟩)
  obtain ⟨debited, related, computation⟩ :=
    credit_seize_all_rows env planCtx tc received planned rep seizeAll receivedNonneg receiptBound
      plannedPositive account [] account.supply_positions rfl keys (by simp) positive seized permitted
      output debits
  have states := folded.symm.trans computation
  have equal := ok.injEq.mp states
  have supply : out.1.supply_positions = debited.filter (fun row => row.2.scaled_amount != 0#i128) := by
    simpa only [List.nil_append] using congrArg types.Account.supply_positions equal
  have borrowed := congrArg types.Account.borrow_positions equal
  obtain ⟨post, returns, weighted, debt, health, zero⟩ :=
    health_after_credit_seize_all env planCtx out.2.2 tc received planned rep
      account.supply_positions out.1.supply_positions out.1.borrow_positions debited related
      supply hs hb hsfit hbfit
  exact ⟨post, returns, weighted, by simpa only [borrowed] using debt, health, zero⟩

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
