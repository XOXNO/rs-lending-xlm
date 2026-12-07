/-
Validation gates and curve construction in `contracts/controller/src/positions/liquidation/`:
* `curve.rs::LiquidationCurve::from_config`: exact conversion from `SpokeConfig`,
  preservation of `validate_liquidation_curve` bounds into `EstDomain` / linear bonus
  bounds & antitonicity, and degenerate-range fallback (`bonus_scale = Wad::ONE`).
* `math.rs::NormalizedRepaymentPlan::validate`: exact pass/fail characterization,
  unconditional repayment-sum equality (`repay_usd = Σ usd_wad`), non-negativity/positivity
  corollaries, and automatic satisfaction for `normalize_repayment_plan` outputs.
* `math.rs::LiquidationPlan::validate`: exact pass/fail characterization of all seven
  per-entry seizure checks, positive-total and net-collateral invariants, direct discharge
  of `credited_shares_spec`, and unconditional satisfaction on every returning
  `build_liquidation_plan`.
-/
import SorobanLeanAeneas.ResultLemmas
import ControllerAeneas.Proofs.Sum
import ControllerAeneas.Proofs.Curve
import ControllerAeneas.Proofs.Shares
import ControllerAeneas.Proofs.Apply
import ControllerAeneas.Proofs.RepayPlan
import ControllerAeneas.Proofs.Plan

open Aeneas Aeneas.Std Result
open FixedPoint.Spec FixedPoint.HalfUpSpec
open controller_aeneas

set_option maxRecDepth 20000
set_option maxHeartbeats 2000000

namespace ControllerAeneas.Proofs

/-! ## Helper lemmas for fixed-point comparisons & unconditional sums -/

@[simp] theorem wad_ne (a b : math.fp.Wad) :
    core.cmp.PartialEq.ne.trait_default math.fp.Wad.Insts.CoreCmpPartialEqWad a b
      = ok (decide (a ≠ b)) := by
  simp [core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    math.fp.Wad.Insts.CoreCmpPartialEqWad.eq]
  exact ⟨fun h => by rw [h], fun h => IScalar.eq_of_val_eq h⟩

/-- `checked_add_raw` only returns `ok c` when `c.val = a.val + b.val` (no hypothesis). -/
theorem checked_add_raw_ok_val (env : Env) (a b c : Std.I128)
    (h : math.fp.checked_add_raw env a b = ok c) : c.val = a.val + b.val := by
  by_cases hfit : -2^127 ≤ a.val + b.val ∧ a.val + b.val < 2^127
  · obtain ⟨c', hc', hv⟩ := spec_imp_eq_ok (checked_add_raw_spec env a b hfit)
    rw [h] at hc'; simp only [ok.injEq] at hc'; rw [hc', hv]
  · exact absurd h (checked_add_raw_fail env a b hfit c)

/-- Unconditional inversion for `sum_repaid_usd_loop`: whenever it returns `ok r`,
`r.val = acc.val + usdSum l` with no `FitsI128` hypothesis. -/
theorem sum_repaid_usd_loop_ok_val (env : Env) :
    ∀ (l : List types.RepayEntry) (acc r : math.fp.Wad),
      positions.liquidation.math.sum_repaid_usd_loop l env acc = ok r →
      r.val = acc.val + usdSum l := by
  intro l
  induction l with
  | nil => intro acc r hr; rw [sum_repaid_usd_loop_nil] at hr; simp only [ok.injEq] at hr; subst hr; simp [usdSum]
  | cons e l ih =>
    intro acc r hr
    rw [sum_repaid_usd_loop_cons] at hr
    obtain ⟨t, ht, hrest⟩ := pl_bind_ok hr
    rw [ih t r hrest, checked_add_raw_ok_val env acc e.usd_wad t ht, usdSum_cons]; ring

/-- Unconditional inversion for `sum_repaid_usd`: whenever it returns `ok r`,
`r.val = usdSum l`. -/
theorem sum_repaid_usd_ok_val (env : Env) (l : List types.RepayEntry) (r : math.fp.Wad)
    (h : positions.liquidation.math.sum_repaid_usd env l = ok r) :
    r.val = usdSum l := by
  unfold positions.liquidation.math.sum_repaid_usd at h
  simp only [aeneas_soroban_shim.Vec.iter, bind_ok] at h
  have hv := sum_repaid_usd_loop_ok_val env l math.fp.Wad.ZERO r h
  have hz : (math.fp.Wad.ZERO : Std.I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  rwa [hz, zero_add] at hv

private theorem bps_from_into_eq {T : Type _} (f : T → Result Std.I128) (x : T) :
    math.fp.Bps.from (core.convert.IntoFrom ⟨f⟩) x = (do let i ← f x; ok i) := rfl

/-- `Bps::from(x : u32)` never aborts and preserves the numeric value `x.val`. -/
theorem bps_from_u32_spec (x : Std.U32) :
    math.fp.Bps.from (core.convert.IntoFrom I128.Insts.CoreConvertFromU32) x ⦃ r =>
      r.val = (x.val : Int) ⦄ := by
  have hx := SorobanLeanAeneas.ResultLemmas.u32_bounds x
  obtain ⟨y, -, hyv⟩ := SorobanLeanAeneas.ResultLemmas.tryMkOpt_i128_of_bounds
    (v := (x.val : Int)) (by omega) (by omega)
  rw [I128.Insts.CoreConvertFromU32.eq_def, bps_from_into_eq,
    show _root_.I128.Insts.CoreConvertFromU32.from x = IScalar.tryMk .I128 (x.val : Int) from rfl,
    SorobanLeanAeneas.ResultLemmas.i128_from_u32_ok x y hyv.symm, bind_ok, WP.spec_ok]
  exact hyv

/-! ## 1. `LiquidationCurve::from_config` -/

/-- Exact total specification of `LiquidationCurve::from_config`: never aborts, preserves
`target_hf` and `hf_for_max_bonus` identically, and widens `liquidation_bonus_factor_bps : u32`
losslessly to `Bps` (`i128` in `[0, 2^32)`). -/
theorem liquidation_curve_from_config_spec (cfg : types.SpokeConfig) :
    positions.liquidation.curve.LiquidationCurve.from_config cfg ⦃ curve =>
      curve.target_hf = cfg.liquidation_target_hf_wad ∧
      curve.hf_for_max_bonus = cfg.hf_for_max_bonus_wad ∧
      curve.bonus_factor.val = (cfg.liquidation_bonus_factor_bps.val : Int) ∧
      0 ≤ curve.bonus_factor.val ∧ curve.bonus_factor.val < 2^32 ⦄ := by
  unfold positions.liquidation.curve.LiquidationCurve.from_config
  obtain ⟨b, hb, hbv⟩ := spec_imp_eq_ok (bps_from_u32_spec cfg.liquidation_bonus_factor_bps)
  rw [wad_from_same, bind_ok, wad_from_same, bind_ok, hb, bind_ok, WP.spec_ok]
  have hxb := cfg.liquidation_bonus_factor_bps.hBounds
  simp only [UScalarTy.numBits] at hxb
  dsimp only
  refine ⟨rfl, rfl, hbv, by omega, by omega⟩

/-- Exact spoke curve validation predicate matching `common::validation::validate_liquidation_curve`
(`common/src/validation.rs`, lines 116-137) with `WAD = 10^18`,
`MAX_LIQUIDATION_TARGET_HF_WAD = 10 * WAD`, and `BPS = 10^4`. -/
structure ValidSpokeCurveConfig (cfg : types.SpokeConfig) : Prop where
  target_gt_one : 10^18 < cfg.liquidation_target_hf_wad.val
  target_le_max : cfg.liquidation_target_hf_wad.val ≤ 10 * 10^18
  max_bonus_hf_pos : 0 < cfg.hf_for_max_bonus_wad.val
  max_bonus_hf_lt_target : cfg.hf_for_max_bonus_wad.val < cfg.liquidation_target_hf_wad.val
  factor_pos : 0 < cfg.liquidation_bonus_factor_bps.val
  factor_le_bps : (cfg.liquidation_bonus_factor_bps.val : Int) ≤ 10^4

/-- A validated `SpokeConfig` builds a `LiquidationCurve` that satisfies every curve bound
required by `bonus_scale_spec`, `calculate_linear_bonus_spec`,
`calculate_linear_bonus_antitone`, and `EstDomain`. -/
theorem liquidation_curve_from_config_valid_bounds (cfg : types.SpokeConfig)
    (hvalid : ValidSpokeCurveConfig cfg) :
    positions.liquidation.curve.LiquidationCurve.from_config cfg ⦃ curve =>
      0 < curve.hf_for_max_bonus.val ∧
      curve.hf_for_max_bonus.val < curve.target_hf.val ∧
      10^18 < curve.target_hf.val ∧
      curve.target_hf.val ≤ 10 * 10^18 ∧
      0 < curve.bonus_factor.val ∧
      curve.bonus_factor.val ≤ 10^4 ⦄ := by
  apply WP.spec_mono (liquidation_curve_from_config_spec cfg)
  rintro curve ⟨ht, hm, hf, -⟩
  rw [ht, hm, hf]
  exact ⟨hvalid.max_bonus_hf_pos, hvalid.max_bonus_hf_lt_target, hvalid.target_gt_one,
    hvalid.target_le_max, by exact_mod_cast hvalid.factor_pos, hvalid.factor_le_bps⟩

/-- End-to-end curve bounds & monotonicity from `SpokeConfig`: for any validated
`SpokeConfig`, `LiquidationCurve::from_config` yields a curve whose linear bonus
for `0 ≤ hf₁ ≤ hf₂` and `0 ≤ base ≤ max`:
* returns for both health factors without aborting,
* stays within `[base, max]`,
* equals `base` whenever `hf ≥ target_hf`, and
* is antitone in the health factor (`b₂ ≤ b₁`: lower HF never gets a smaller bonus). -/
theorem liquidation_curve_from_config_linear_bonus_antitone (env : Env)
    (cfg : types.SpokeConfig) (hvalid : ValidSpokeCurveConfig cfg)
    (hf₁ hf₂ : math.fp.Wad) (base max : math.fp.Bps)
    (hf0 : 0 ≤ hf₁.val) (h12 : hf₁.val ≤ hf₂.val)
    (hb0 : 0 ≤ base.val) (hbm : base.val ≤ max.val) :
    ∃ curve b₁ b₂,
      positions.liquidation.curve.LiquidationCurve.from_config cfg = ok curve ∧
      positions.liquidation.curve.calculate_linear_bonus_with_target env hf₁ base max curve
        curve.target_hf = ok b₁ ∧
      positions.liquidation.curve.calculate_linear_bonus_with_target env hf₂ base max curve
        curve.target_hf = ok b₂ ∧
      base.val ≤ b₁.val ∧ b₁.val ≤ max.val ∧
      base.val ≤ b₂.val ∧ b₂.val ≤ max.val ∧
      (curve.target_hf.val ≤ hf₁.val → b₁.val = base.val) ∧
      (curve.target_hf.val ≤ hf₂.val → b₂.val = base.val) ∧
      b₂.val ≤ b₁.val := by
  obtain ⟨curve, hCurve, hm0, hmt, -, ht, hfac0, hfac⟩ :=
    spec_imp_eq_ok (liquidation_curve_from_config_valid_bounds cfg hvalid)
  obtain ⟨b₁, hb1, hge1, -, hlo1, hhi1⟩ := spec_imp_eq_ok
    (calculate_linear_bonus_spec env hf₁ base max curve curve.target_hf hm0.le hmt ht hfac0.le hfac hf0 hb0 hbm)
  obtain ⟨b₂, hb2, hge2, -, hlo2, hhi2⟩ := spec_imp_eq_ok
    (calculate_linear_bonus_spec env hf₂ base max curve curve.target_hf hm0.le hmt ht hfac0.le hfac (by omega) hb0 hbm)
  obtain ⟨b₁', b₂', hb1', hb2', hanti⟩ :=
    calculate_linear_bonus_antitone env hf₁ hf₂ base max curve curve.target_hf hm0.le hmt ht hfac0.le hfac hf0 h12 hb0 hbm
  rw [hb1] at hb1'; rw [hb2] at hb2'
  simp only [ok.injEq] at hb1' hb2'
  subst hb1' hb2'
  exact ⟨curve, b₁, b₂, hCurve, hb1, hb2, hlo1, hhi1, hlo2, hhi2, hge1, hge2, hanti⟩

/-- Degenerate or reversed curve ranges (`target_hf ≤ hf_for_max_bonus`) return
`bonus_scale = Wad::ONE` (`10^18`), matching `curve.rs:62-65`. -/
theorem liquidation_curve_from_config_degenerate_scale (env : Env) (cfg : types.SpokeConfig)
    (hdeg : cfg.liquidation_target_hf_wad.val ≤ cfg.hf_for_max_bonus_wad.val)
    (hf : math.fp.Wad) :
    ∃ curve,
      positions.liquidation.curve.LiquidationCurve.from_config cfg = ok curve ∧
      positions.liquidation.curve.LiquidationCurve.bonus_scale curve env hf curve.target_hf =
        ok math.fp.Wad.ONE := by
  obtain ⟨curve, hCurve, ht, hm, -⟩ := spec_imp_eq_ok (liquidation_curve_from_config_spec cfg)
  exact ⟨curve, hCurve, by unfold positions.liquidation.curve.LiquidationCurve.bonus_scale; simp [wad_le, ht, hm, hdeg]⟩

/-! ## 2. `NormalizedRepaymentPlan::validate` -/

/-- Exact characterization of `NormalizedRepaymentPlan::validate`: it returns `ok ()` if and
only if `sum_repaid_usd` returns `ok self.repay_usd`. Zero extra hypotheses. -/
theorem normalized_repayment_plan_validate_ok_iff
    (self : positions.liquidation.math.NormalizedRepaymentPlan) (env : Env) :
    positions.liquidation.math.NormalizedRepaymentPlan.validate self env = ok () ↔
      positions.liquidation.math.sum_repaid_usd env self.repaid = ok self.repay_usd := by
  unfold positions.liquidation.math.NormalizedRepaymentPlan.validate
  constructor
  · intro h
    obtain ⟨w, hw, hrest⟩ := pl_bind_ok h
    simp only [wad_ne, bind_ok, massert] at hrest
    by_cases hne : w ≠ self.repay_usd
    · simp [hne, Result.fail_eq_vis] at hrest
    · rwa [not_ne_iff.mp hne] at hw
  · intro h; simp [h, wad_ne, massert]

/-- Unconditional soundness of `NormalizedRepaymentPlan::validate`: if validation succeeds,
then `self.repay_usd.val = usdSum self.repaid`. -/
theorem normalized_repayment_plan_validate_ok_eq_usdSum
    (self : positions.liquidation.math.NormalizedRepaymentPlan) (env : Env)
    (h : positions.liquidation.math.NormalizedRepaymentPlan.validate self env = ok ()) :
    self.repay_usd.val = usdSum self.repaid :=
  sum_repaid_usd_ok_val env self.repaid self.repay_usd
    ((normalized_repayment_plan_validate_ok_iff self env).mp h)

private theorem lsum_nonneg_pos {α : Type} (f : α → Int) (l : List α) (hnn : ∀ e ∈ l, 0 ≤ f e) :
    0 ≤ (l.map f).sum ∧ ((∃ e ∈ l, 0 < f e) → 0 < (l.map f).sum) := by
  have hmem : ∀ x ∈ l.map f, 0 ≤ x := by
    simp only [List.mem_map]; rintro _ ⟨e, he, rfl⟩; exact hnn e he
  exact ⟨List.sum_nonneg hmem, fun ⟨e0, he0, hp⟩ => by
    have := List.single_le_sum hmem (f e0) (List.mem_map.mpr ⟨e0, he0, rfl⟩); linarith⟩

/-- Non-negativity and strict positivity corollary for a validated repayment plan:
if every repayment leg has `0 ≤ usd_wad` and validation succeeds, then `0 ≤ repay_usd`;
if moreover some leg has `0 < usd_wad`, then `0 < repay_usd`. -/
theorem normalized_repayment_plan_validate_nonneg_and_pos
    (self : positions.liquidation.math.NormalizedRepaymentPlan) (env : Env)
    (h : positions.liquidation.math.NormalizedRepaymentPlan.validate self env = ok ())
    (hnn : ∀ e ∈ (self.repaid : List types.RepayEntry), 0 ≤ e.usd_wad.val) :
    0 ≤ self.repay_usd.val ∧
    ((∃ e ∈ (self.repaid : List types.RepayEntry), 0 < e.usd_wad.val) →
      0 < self.repay_usd.val) := by
  have hsum := normalized_repayment_plan_validate_ok_eq_usdSum self env h
  simpa [usdSum, hsum] using lsum_nonneg_pos (fun e : types.RepayEntry => e.usd_wad.val) self.repaid hnn

/-- Exact pass/fail specification of `NormalizedRepaymentPlan::validate` whenever every
prefix sum of `self.repaid` fits `i128`:
* passes (`ok ()`) iff `self.repay_usd.val = usdSum self.repaid`;
* aborts (`fail .assertionFailure`) when `self.repay_usd.val ≠ usdSum self.repaid`. -/
theorem normalized_repayment_plan_validate_spec_iff
    (self : positions.liquidation.math.NormalizedRepaymentPlan) (env : Env)
    (hfit : ∀ k, k ≤ (self.repaid : List types.RepayEntry).length →
      FitsI128 (usdSum ((self.repaid : List types.RepayEntry).take k))) :
    (positions.liquidation.math.NormalizedRepaymentPlan.validate self env = ok () ↔
      self.repay_usd.val = usdSum self.repaid) ∧
    (self.repay_usd.val ≠ usdSum self.repaid →
      positions.liquidation.math.NormalizedRepaymentPlan.validate self env =
        fail .assertionFailure) := by
  obtain ⟨w, hw, hwv⟩ := spec_imp_eq_ok (sum_repaid_usd_spec env self.repaid hfit)
  constructor
  · rw [normalized_repayment_plan_validate_ok_iff, hw]
    exact ⟨fun heq => by simp only [ok.injEq] at heq; rw [← heq, hwv],
      fun hval => by congr 1; exact IScalar.eq_of_val_eq (by rw [hwv, hval])⟩
  · intro hne
    unfold positions.liquidation.math.NormalizedRepaymentPlan.validate
    rw [hw, bind_ok, wad_ne, bind_ok]
    have hneq : w ≠ self.repay_usd := fun heq => hne (by rw [← heq, hwv])
    simp [hneq, massert]

/-- Every repayment plan returned by `normalize_repayment_plan` on the `repayment_plan_spec`
domain passes `NormalizedRepaymentPlan::validate` with `0 ≤ repay_usd`. -/
theorem normalized_repayment_plan_validate_of_normalize (env : Env) (acc : types.Account)
    (raw : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128))
    (snap : positions.liquidation.curve.LiquidationSnapshot)
    (bb : positions.liquidation.curve.BonusBounds)
    (curve : positions.liquidation.curve.LiquidationCurve) (ctx : context.Context)
    (P : List (types.HubAssetKey × Std.I128))
    (hagg : payment_legs.aggregate_positive_payments env raw = ok P)
    (hok : ∀ l ∈ P, RepayLegOK ctx acc l) (htrim : ∀ l ∈ P, RepayLegTrimOK ctx acc l)
    (hlen : P.length < 2^32)
    (hfit : lsum (legUsd ctx acc) P + lsum (legUnitP ctx) P < 2^127)
    (hd : EstDomain snap bb curve)
    (hwu : ∀ (q : math.fp.Wad) (b : math.fp.Bps), 0 ≤ q.val → q.val < snap.total_debt.val →
      snap.total_debt.val ≤ snap.total_collateral.val → 0 ≤ b.val → b.val ≤ bb.max.val →
      ∃ r : math.fp.Wad × context.Context,
        positions.liquidation.math.whole_unit_repayment env acc snap q b ctx = ok r ∧ 0 ≤ r.1.val)
    (hrep : ∀ l c, ∃ r, positions.liquidation.math.repays_every_debt_leg env acc l c = ok r)
    (res : positions.liquidation.math.NormalizedRepaymentPlan × context.Context)
    (hnorm : positions.liquidation.math.normalize_repayment_plan env acc raw snap bb curve ctx
      = ok res) :
    positions.liquidation.math.NormalizedRepaymentPlan.validate res.1 env = ok () ∧
    0 ≤ res.1.repay_usd.val ∧ res.1.repay_usd.val = usdSum res.1.repaid := by
  obtain ⟨hlegs, -, husd, h0, hle, -, -⟩ := pl_spec_ok
    (repayment_plan_spec env acc raw snap bb curve ctx P hagg hok htrim hlen hfit hd hwu hrep) hnorm
  have hnn : ∀ e ∈ (res.1.repaid : List types.RepayEntry), 0 ≤ e.usd_wad.val := fun e he => by
    obtain ⟨-, -, -, -, -, -, hu0, -⟩ := hlegs e he; exact hu0
  have hU0 : 0 ≤ lsum (legUnitP ctx) P := List.sum_nonneg
    (by simp only [List.mem_map]; rintro _ ⟨y, hy, rfl⟩; exact unitUsd_nonneg _ _ (hok y hy).2.2.1.2.2.1)
  have hb := usdSum_take_bounds res.1.repaid hnn
  have hfit_res : ∀ k, k ≤ (res.1.repaid : List types.RepayEntry).length →
      FitsI128 (usdSum ((res.1.repaid : List types.RepayEntry).take k)) :=
    fun k _ => ⟨by linarith [(hb k).1], by linarith [(hb k).2]⟩
  exact ⟨(normalized_repayment_plan_validate_spec_iff res.1 env hfit_res).1.mpr husd, h0, husd⟩

/-! ## 3. `LiquidationPlan::validate` -/

/-- Exact per-entry invariant enforced by `LiquidationPlan::validate`
(`contracts/controller/src/positions/liquidation/math.rs`, lines 58-71):
* positive asset amount `0 < amount`,
* non-negative protocol fee bounded by gross seizure `0 ≤ protocol_fee ≤ amount`,
* positive seized shares `0 < scaled_amount`,
* non-negative bonus shares bounded by seized shares `0 ≤ bonus_scaled ≤ scaled_amount`,
* liquidation fee rate strictly below 100% (`liquidation_fees < BPS = 10^4`). -/
def SeizeEntryValid (e : types.SeizeEntry) : Prop :=
  0 < e.amount.val ∧
  0 ≤ e.protocol_fee.val ∧
  e.protocol_fee.val ≤ e.amount.val ∧
  0 < e.scaled_amount.val ∧
  0 ≤ e.bonus_scaled.val ∧
  e.bonus_scaled.val ≤ e.scaled_amount.val ∧
  (e.liquidation_fees.val : Int) < 10^4

instance (e : types.SeizeEntry) : Decidable (SeizeEntryValid e) := by
  unfold SeizeEntryValid; infer_instance

theorem validate_loop_nil :
    positions.liquidation.math.LiquidationPlan.validate_loop [] = ok () := by
  unfold positions.liquidation.math.LiquidationPlan.validate_loop
  rw [loop]
  simp [positions.liquidation.math.LiquidationPlan.validate_loop.body,
    aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]

private theorem fail_bind_eq {α β : Type} (err : Error) (k : α → Result β) :
    Std.bind (fail err) k = fail err := by
  simp only [Result.fail_eq_vis, Std.bind_vis]; congr 1; funext x; exact PEmpty.elim x

private theorem massert_bind_ite (P : Prop) [Decidable P] {α : Type} (k : Result α) :
    (do massert P; k) = if P then k else fail .assertionFailure := by
  by_cases h : P <;> simp [massert, h]

private theorem ite_fail_and (P Q : Prop) [Decidable P] [Decidable Q] {α : Type} (r : Result α) :
    (if P then if Q then r else fail .assertionFailure else fail .assertionFailure) =
      if P ∧ Q then r else fail .assertionFailure := by
  by_cases hp : P <;> by_cases hq : Q <;> simp [hp, hq]

/-- Exact one-step behavior of `LiquidationPlan::validate_loop.body`:
returns `ok (ControlFlow.cont l)` if `SeizeEntryValid e`, and `fail .assertionFailure`
otherwise. -/
theorem validate_loop_body_cons (e : types.SeizeEntry) (l : List types.SeizeEntry) :
    positions.liquidation.math.LiquidationPlan.validate_loop.body (e :: l) =
      if SeizeEntryValid e then ok (ControlFlow.cont l) else fail .assertionFailure := by
  unfold positions.liquidation.math.LiquidationPlan.validate_loop.body
  rw [aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, bind_ok]
  simp only [Std.uncurry_apply_pair]
  have hZ : (math.fp.Ray.ZERO : Std.I128).val = 0 := by unfold math.fp.Ray.ZERO; rfl
  have hB : (math.fp.Bps.ONE : Std.I128).val = 10^4 := by
    unfold math.fp.Bps.ONE; exact BPS_val
  obtain ⟨b3, hbps, hb3v⟩ := spec_imp_eq_ok (bps_from_u32_spec e.liquidation_fees)
  simp only [massert_bind_ite, ray_from_same, sz_ray_le, ray_lt, ray_gt, bind_ok, hbps,
    bps_ge, hZ, hB, hb3v, ite_fail_and]
  by_cases hv : SeizeEntryValid e
  · have ⟨h1, h2, h3, h4, h5, h6, h7⟩ := hv
    simp [hv, IScalar.le_equiv, IScalar.lt_equiv, show (0#i128 : Std.I128).val = 0 from rfl,
      h1, h2, h3, h4, h5, h6]
    exact_mod_cast h7
  · simp [hv, IScalar.le_equiv, IScalar.lt_equiv, show (0#i128 : Std.I128).val = 0 from rfl]
    intro h1 h2 h3 h4 h5 h6
    by_contra h7
    exact hv ⟨h1, h2, h3, h4, h5, h6, by exact_mod_cast (not_le.mp h7)⟩

/-- Exact pass/fail behavior of `LiquidationPlan::validate_loop`:
returns `ok ()` if every entry satisfies `SeizeEntryValid`, and `fail .assertionFailure`
otherwise. -/
theorem liquidation_plan_validate_loop_eq (l : List types.SeizeEntry) :
    positions.liquidation.math.LiquidationPlan.validate_loop l =
      if ∀ e ∈ l, SeizeEntryValid e then ok () else fail .assertionFailure := by
  induction l with
  | nil => simp [validate_loop_nil]
  | cons e l ih =>
    conv => lhs; unfold positions.liquidation.math.LiquidationPlan.validate_loop; rw [loop]
    rw [validate_loop_body_cons]
    by_cases he : SeizeEntryValid e
    · simp only [he, ↓reduceIte, bind_ok]
      change positions.liquidation.math.LiquidationPlan.validate_loop l = _
      rw [ih]
      by_cases hl : ∀ x ∈ l, SeizeEntryValid x <;> simp [he, hl]
    · simp [he]

theorem liquidation_plan_validate_loop_ok_iff (l : List types.SeizeEntry) :
    positions.liquidation.math.LiquidationPlan.validate_loop l = ok () ↔
      ∀ e ∈ l, SeizeEntryValid e := by
  rw [liquidation_plan_validate_loop_eq]
  split
  · simp_all
  · simp [Result.fail_eq_vis, *]

/-- Exact characterization of `LiquidationPlan::validate` with zero extra hypotheses:
it returns `ok ()` iff `sum_repaid_usd` returns `ok plan.repayment.repay_usd` and every
seizure entry satisfies `SeizeEntryValid`. -/
theorem liquidation_plan_validate_ok_iff
    (plan : positions.liquidation.math.LiquidationPlan) (env : Env) :
    positions.liquidation.math.LiquidationPlan.validate plan env = ok () ↔
      positions.liquidation.math.sum_repaid_usd env plan.repayment.repaid =
        ok plan.repayment.repay_usd ∧
      ∀ e ∈ (plan.seized : List types.SeizeEntry), SeizeEntryValid e := by
  unfold positions.liquidation.math.LiquidationPlan.validate
  constructor
  · intro h
    obtain ⟨⟨⟩, hrep, hrest⟩ := pl_bind_ok h
    simp only [aeneas_soroban_shim.Vec.iter, bind_ok] at hrest
    exact ⟨(normalized_repayment_plan_validate_ok_iff plan.repayment env).mp hrep,
      (liquidation_plan_validate_loop_ok_iff plan.seized).mp hrest⟩
  · rintro ⟨hrep, hsz⟩
    simp [(normalized_repayment_plan_validate_ok_iff plan.repayment env).mpr hrep,
      aeneas_soroban_shim.Vec.iter, (liquidation_plan_validate_loop_ok_iff plan.seized).mpr hsz]

/-- Exact pass/fail specification of `LiquidationPlan::validate` whenever every prefix sum
of `plan.repayment.repaid` fits `i128`:
* returns `ok ()` iff `repay_usd = usdSum repaid` and every seizure entry satisfies
  `SeizeEntryValid`;
* returns `fail .assertionFailure` whenever either condition is violated. -/
theorem liquidation_plan_validate_spec_iff
    (plan : positions.liquidation.math.LiquidationPlan) (env : Env)
    (hfit : ∀ k, k ≤ (plan.repayment.repaid : List types.RepayEntry).length →
      FitsI128 (usdSum ((plan.repayment.repaid : List types.RepayEntry).take k))) :
    (positions.liquidation.math.LiquidationPlan.validate plan env = ok () ↔
      plan.repayment.repay_usd.val = usdSum plan.repayment.repaid ∧
      ∀ e ∈ (plan.seized : List types.SeizeEntry), SeizeEntryValid e) ∧
    (¬ (plan.repayment.repay_usd.val = usdSum plan.repayment.repaid ∧
        ∀ e ∈ (plan.seized : List types.SeizeEntry), SeizeEntryValid e) →
      positions.liquidation.math.LiquidationPlan.validate plan env =
        fail .assertionFailure) := by
  have hrepSpec := normalized_repayment_plan_validate_spec_iff plan.repayment env hfit
  constructor
  · rw [liquidation_plan_validate_ok_iff, ← normalized_repayment_plan_validate_ok_iff, hrepSpec.1]
  · intro hnot
    unfold positions.liquidation.math.LiquidationPlan.validate
    by_cases hsum : plan.repayment.repay_usd.val = usdSum plan.repayment.repaid
    · have hsz : ¬ ∀ e ∈ (plan.seized : List types.SeizeEntry), SeizeEntryValid e := fun hs => hnot ⟨hsum, hs⟩
      simp [hrepSpec.1.mpr hsum, aeneas_soroban_shim.Vec.iter, liquidation_plan_validate_loop_eq, hsz]
    · rw [hrepSpec.2 hsum, fail_bind_eq]

/-- Downstream invariants guaranteed whenever `LiquidationPlan::validate` succeeds:
1. `plan.repayment.repay_usd.val = usdSum plan.repayment.repaid`;
2. Every seizure entry satisfies `SeizeEntryValid` and has non-negative net collateral
   `0 ≤ amount - protocol_fee`;
3. Total seized asset amount and total seized shares are non-negative, and strictly positive
   whenever `plan.seized` is non-empty;
4. `credited_shares` never aborts on any entry and returns `c` with `0 ≤ c ≤ scaled_amount`
   (directly discharging `credited_shares_spec`). -/
theorem liquidation_plan_validate_ok_invariants
    (plan : positions.liquidation.math.LiquidationPlan) (env : Env)
    (h : positions.liquidation.math.LiquidationPlan.validate plan env = ok ()) :
    plan.repayment.repay_usd.val = usdSum plan.repayment.repaid ∧
    (∀ e ∈ (plan.seized : List types.SeizeEntry),
      SeizeEntryValid e ∧ 0 ≤ e.amount.val - e.protocol_fee.val) ∧
    0 ≤ lsum (fun e : types.SeizeEntry => e.amount.val) plan.seized ∧
    0 ≤ lsum (fun e : types.SeizeEntry => e.scaled_amount.val) plan.seized ∧
    ((plan.seized : List types.SeizeEntry) ≠ [] →
      0 < lsum (fun e : types.SeizeEntry => e.amount.val) plan.seized ∧
      0 < lsum (fun e : types.SeizeEntry => e.scaled_amount.val) plan.seized) ∧
    (∀ e ∈ (plan.seized : List types.SeizeEntry),
      ∃ c, positions.liquidation.apply.credited_shares env e = ok c ∧
        0 ≤ c.val ∧ c.val ≤ e.scaled_amount.val) := by
  obtain ⟨hsum_ok, hsz⟩ := (liquidation_plan_validate_ok_iff plan env).mp h
  have hsum := sum_repaid_usd_ok_val env plan.repayment.repaid plan.repayment.repay_usd hsum_ok
  have hpos_lsum : ∀ (f : types.SeizeEntry → Int) (l : List types.SeizeEntry),
      (∀ e ∈ l, 0 < f e) → 0 ≤ lsum f l ∧ (l ≠ [] → 0 < lsum f l) := fun f l hf => by
    have hp := lsum_nonneg_pos f l (fun e he => (hf e he).le)
    exact ⟨hp.1, fun hne => hp.2 (let ⟨e, he⟩ := List.exists_mem_of_ne_nil l hne; ⟨e, he, hf e he⟩)⟩
  have hamt := hpos_lsum (fun e => e.amount.val) plan.seized (fun e he => (hsz e he).1)
  have hsc := hpos_lsum (fun e => e.scaled_amount.val) plan.seized
    (fun e he => (hsz e he).2.2.2.1)
  refine ⟨hsum, fun e he => ⟨hsz e he, by have := (hsz e he).2.2.1; omega⟩,
    hamt.1, hsc.1, fun hne => ⟨hamt.2 hne, hsc.2 hne⟩, fun e he => ?_⟩
  have hv := hsz e he
  obtain ⟨c, hc, -, -, -, hc0, hcle⟩ := spec_imp_eq_ok
    (credited_shares_spec env e hv.2.2.2.2.1 hv.2.2.2.2.2.1 hv.2.2.2.2.2.2)
  exact ⟨c, hc, hc0, hcle⟩

/-- Every plan returned by `build_liquidation_plan` has unconditionally passed
`LiquidationPlan::validate` (zero extra hypotheses), so its repayment total matches
`usdSum`, every seizure entry satisfies `SeizeEntryValid`, and `credited_shares` never
aborts on any entry. -/
theorem build_liquidation_plan_valid (env : Env) (acc : types.Account)
    (pays : aeneas_soroban_shim.Vec (types.HubAssetKey × Std.I128)) (ctx ctx' : context.Context)
    (plan : positions.liquidation.math.LiquidationPlan)
    (hret : positions.liquidation.plan.build_liquidation_plan env acc pays ctx = ok (plan, ctx')) :
    positions.liquidation.math.LiquidationPlan.validate plan env = ok () ∧
    plan.repayment.repay_usd.val = usdSum plan.repayment.repaid ∧
    ∀ e ∈ (plan.seized : List types.SeizeEntry), SeizeEntryValid e := by
  have hVal : Rets (positions.liquidation.plan.build_liquidation_plan env acc pays ctx)
      (fun r => positions.liquidation.math.LiquidationPlan.validate r.1 env = ok ()) := by
    unfold positions.liquidation.plan.build_liquidation_plan
    iterate 17 (refine Rets.bind_any fun _ => ?_)
    refine Rets.bind (fun _ => positions.liquidation.math.LiquidationPlan.validate _ env = ok ())
      (fun u hu => by cases u; exact hu) (fun _ hok => Rets.ok hok)
  have hv := hVal (plan, ctx') hret
  obtain ⟨hsum, hsz⟩ := (liquidation_plan_validate_ok_iff plan env).mp hv
  exact ⟨hv, sum_repaid_usd_ok_val env plan.repayment.repaid plan.repayment.repay_usd hsum, hsz⟩

/-! ## 4. Non-Vacuity Witnesses (Pass & Fail) -/

/-- Concrete valid `SpokeConfig`: target HF 1.25 WAD, max-bonus HF 0.80 WAD, factor 100% BPS. -/
def exSpokeConfig : types.SpokeConfig :=
  { is_deprecated := false, liquidation_target_hf_wad := 1250000000000000000#i128,
    hf_for_max_bonus_wad := 800000000000000000#i128, liquidation_bonus_factor_bps := 10000#u32 }

/-- Concrete valid repayment entry worth 100 USD WAD. -/
def exRepayEntry : types.RepayEntry :=
  { hub_asset := exKey, amount := 1000000000#i128, usd_wad := 100000000000000000000#i128,
    feed := exFeed, market_index := exIndex }

/-- Concrete valid normalized repayment plan matching `exRepayEntry`. -/
def exValidRepayment : positions.liquidation.math.NormalizedRepaymentPlan :=
  { repaid := [exRepayEntry], refunds := [], repay_usd := 100000000000000000000#i128,
    bonus := 500#i128, full_close := false, repays_all_debt := false, seize_all := false }

/-- Concrete valid seizure entry: 105 tokens seized, 0.5 token fee, 105e27 shares,
5e27 bonus shares, 10% liquidation fee rate (1000 bps). -/
def exValidSeizeEntry : types.SeizeEntry :=
  { hub_asset := exKey, amount := 1050000000#i128, protocol_fee := 5000000#i128,
    scaled_amount := 105000000000000000000000000000#i128,
    bonus_scaled := 5000000000000000000000000000#i128,
    liquidation_fees := 1000#u32, feed := exFeed, market_index := exIndex }

/-- Concrete valid `LiquidationPlan`. -/
def exValidPlan : positions.liquidation.math.LiquidationPlan :=
  { repayment := exValidRepayment, seized := [exValidSeizeEntry] }

/-- Non-vacuity witness for `ValidSpokeCurveConfig` and `LiquidationCurve::from_config`. -/
theorem valid_spoke_curve_nonvacuous :
    ValidSpokeCurveConfig exSpokeConfig ∧
    ∃ curve,
      positions.liquidation.curve.LiquidationCurve.from_config exSpokeConfig = ok curve ∧
      curve.target_hf.val = 125 * 10^16 ∧
      curve.hf_for_max_bonus.val = 80 * 10^16 ∧
      curve.bonus_factor.val = 10^4 := by
  obtain ⟨curve, hc, ht, hm, hf, -, -⟩ :=
    spec_imp_eq_ok (liquidation_curve_from_config_spec exSpokeConfig)
  refine ⟨⟨by simp [exSpokeConfig], by simp [exSpokeConfig], by simp [exSpokeConfig],
      by simp [exSpokeConfig], by simp [exSpokeConfig], by simp [exSpokeConfig]⟩,
    curve, hc, ?_, ?_, ?_⟩ <;> simp [exSpokeConfig, ht, hm, hf]

/-- Non-vacuity witness for both passing and failing `LiquidationPlan::validate` and
`NormalizedRepaymentPlan::validate`. -/
theorem validate_gates_nonvacuous :
    positions.liquidation.math.NormalizedRepaymentPlan.validate exValidRepayment () = ok () ∧
    positions.liquidation.math.LiquidationPlan.validate exValidPlan () = ok () ∧
    positions.liquidation.math.NormalizedRepaymentPlan.validate
      { exValidRepayment with repay_usd := 1#i128 } () = fail .assertionFailure ∧
    positions.liquidation.math.LiquidationPlan.validate
      { exValidPlan with seized := [{ exValidSeizeEntry with liquidation_fees := 10000#u32 }] } () =
        fail .assertionFailure := by
  have hfit : ∀ k, k ≤ (exValidRepayment.repaid : List types.RepayEntry).length →
      FitsI128 (usdSum ((exValidRepayment.repaid : List types.RepayEntry).take k)) := by
    intro k hk
    simp only [exValidRepayment, List.length_singleton] at hk
    rcases Nat.le_one_iff_eq_zero_or_eq_one.mp hk with rfl | rfl <;>
      simp [FitsI128, usdSum, exValidRepayment]; norm_num [exRepayEntry]
  have hrepSpec := normalized_repayment_plan_validate_spec_iff exValidRepayment () hfit
  have hplanSpec := liquidation_plan_validate_spec_iff exValidPlan () hfit
  refine ⟨hrepSpec.1.mpr (by simp [exValidRepayment, exRepayEntry, usdSum]),
    hplanSpec.1.mpr ⟨by simp [exValidPlan, exValidRepayment, exRepayEntry, usdSum],
      by simp [exValidPlan, SeizeEntryValid, exValidSeizeEntry]⟩,
    (normalized_repayment_plan_validate_spec_iff
      { exValidRepayment with repay_usd := 1#i128 } () hfit).2
      (by simp [exValidRepayment, exRepayEntry, usdSum]),
    (liquidation_plan_validate_spec_iff
      { exValidPlan with seized := [{ exValidSeizeEntry with liquidation_fees := 10000#u32 }] }
      () hfit).2 (fun h => by
        have := h.2 { exValidSeizeEntry with liquidation_fees := 10000#u32 } (by simp)
        simp [SeizeEntryValid] at this)⟩

end ControllerAeneas.Proofs
