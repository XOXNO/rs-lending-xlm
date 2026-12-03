import ControllerAeneas.Proofs.SeizeBasic
import ControllerAeneas.Proofs.Saturating

/-!
The arithmetic leaf of the Controller's spoke usage update. The extraction
includes the production guard directly. It takes the usage row, configuration
and live Pool index as inputs. The caller supplies the position delta.
-/

open Aeneas Aeneas.Std Result FixedPoint.Spec controller_aeneas
open ControllerAeneas.Proofs

set_option maxRecDepth 20000

namespace ControllerAeneas.Proofs.SpokeUsage

/-- The buffered usage counter for the selected market side. -/
def selectedUsage
    (side : spoke_usage.UsageSide) (usage : types.SpokeUsageRaw) : I128 :=
  match side with
  | .Supply => usage.supplied_scaled_ray
  | .Borrow => usage.borrowed_scaled_ray

private theorem ray_le (a b : math.fp.Ray) :
    core.cmp.PartialOrd.le.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay a b
      = ok (decide (a.val ≤ b.val)) := by
  simp only [core.cmp.PartialOrd.le.trait_default, core.cmp.PartialOrd.le.default,
    core.cmp.PartialOrd.le_body,
    math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp,
    math.fp.Ray.Insts.CoreCmpOrd.cmp, core.cmp.impls.OrdI128.cmp, bind_ok]
  rcases lt_trichotomy a.val b.val with h | h | h
  · simp [compare_lt_iff_lt.mpr h, h.le]
  · simp [compare_eq_iff_eq.mpr h, h.le]
  · simp [compare_gt_iff_gt.mpr h, not_le.mpr h]

private theorem ray_ge (a b : math.fp.Ray) :
    core.cmp.PartialOrd.ge.trait_default math.fp.Ray.Insts.CoreCmpPartialOrdRay a b
      = ok (decide (b.val ≤ a.val)) := by
  simp only [core.cmp.PartialOrd.ge.trait_default, core.cmp.PartialOrd.ge.default,
    core.cmp.PartialOrd.ge_body,
    math.fp.Ray.Insts.CoreCmpPartialOrdRay.partial_cmp,
    math.fp.Ray.Insts.CoreCmpOrd.cmp, core.cmp.impls.OrdI128.cmp, bind_ok]
  rcases lt_trichotomy a.val b.val with h | h | h
  · simp [compare_lt_iff_lt.mpr h, not_le.mpr h]
  · simp [compare_eq_iff_eq.mpr h, h.ge]
  · simp [compare_gt_iff_gt.mpr h, h.le]

/-- A nonnegative exit debit is rejected when it exceeds the selected
counter. Otherwise it subtracts exactly and preserves the other counter. -/
theorem exit_usage_row_spec (env : Env) (side : spoke_usage.UsageSide)
    (usage : types.SpokeUsageRaw) (delta : math.fp.Ray) (nonnegative : 0 ≤ delta.val) :
    let old := (selectedUsage side usage).val
    (old < delta.val → spoke_usage.exit_usage_row env side usage delta = fail .assertionFailure) ∧
      (delta.val ≤ old → spoke_usage.exit_usage_row env side usage delta ⦃ row =>
        (selectedUsage side row).val = old - delta.val ∧
          (match side with
           | .Supply => row.borrowed_scaled_ray = usage.borrowed_scaled_ray
           | .Borrow => row.supplied_scaled_ray = usage.supplied_scaled_ray) ⦄) := by
  dsimp only
  have readUsage : spoke_usage.UsageSide.scaled side usage = ok (selectedUsage side usage) := by
    cases side <;> rfl
  unfold spoke_usage.exit_usage_row
  simp only [readUsage, bind_ok, ray_from_same, ray_ge]
  constructor
  · intro exceeds
    simp [not_le.mpr exceeds]
  · intro admitted
    obtain ⟨next, subtracted, value⟩ := spec_imp_eq_ok
      (sz_ray_checked_sub_val env (selectedUsage side usage) delta nonnegative admitted)
    cases side <;> simp only [selectedUsage] at admitted subtracted value ⊢ <;>
      simpa [admitted, subtracted, math.fp.Ray.raw, spoke_usage.UsageSide.set_scaled] using value

theorem asset_cap_value (env : Env) (cap : I128) (d : U32) (index : math.fp.Ray)
    (decimals : d.val < 27) (positive : 0 < index.val) (nonneg : 0 ≤ cap.val)
    (rescaleFits : cap.val * 10^(27 - d.val) < 2^127) :
    rates.scaling.calculate_scaled_cap env cap d index ⦃ q =>
      q.val = min (2^127 - 1) (cap.val * 10^(27 - d.val) * 10^27 / index.val) ⦄ := by
  unfold rates.scaling.calculate_scaled_cap
  have rescaleNonnegative : 0 ≤ cap.val * 10^(27 - d.val) := by positivity
  step with sz_from_asset_val env cap d decimals ⟨by omega, rescaleFits⟩ as ⟨a, ha⟩
  unfold math.fp.Ray.div_floor_saturating
  step with mul_div_floor_saturating_spec env a constants.production.shared.RAY index
    (by omega) as ⟨q, hq⟩
  rw [ha, ray_val] at hq
  let n := cap.val * 10^(27 - d.val) * 10^27
  have quotient : IsFloor n index.val (n / index.val) := by
    rw [isFloor_pos positive]
    exact ⟨Int.ediv_mul_le _ (by omega),
      by simpa [add_mul] using Int.lt_ediv_add_one_mul_self n positive⟩
  have qNonnegative : 0 ≤ n / index.val :=
    Int.ediv_nonneg (by dsimp [n]; positivity) positive.le
  rw [hq _ quotient, max_eq_right (by omega)]

private theorem cap_comparison
    (r : I128) {index n : Int} (positive : 0 < index) :
    r.val ≤ min (2^127 - 1) (n / index) ↔ r.val * index ≤ n := by
  have rBound := r.hBounds
  simp only [IScalarTy.numBits] at rBound
  rw [le_min_iff]
  constructor
  · intro h
    exact (mul_le_mul_of_nonneg_right h.2 positive.le).trans
      (Int.ediv_mul_le n (by omega))
  · intro h
    refine ⟨by omega, ?_⟩
    by_contra hn
    have hstep := mul_le_mul_of_nonneg_right (by omega : n / index + 1 ≤ r.val)
      positive.le
    exact (not_lt_of_ge (hstep.trans h)) (Int.lt_ediv_add_one_mul_self n positive)

private theorem addition_overflow (env : Env) (a b : I128)
    (overflow : 2^127 ≤ a.val + b.val) :
    math.fp.Ray.checked_add a env b = .fail .panic := by
  unfold math.fp.Ray.checked_add math.fp.checked_add_raw
  have hs := core.num.checked_add_IScalar_bv_spec a b
  rw [show I128.checked_add a b = core.num.checked_add_IScalar a b from rfl]
  cases hc : core.num.checked_add_IScalar a b with
  | none =>
    simp [lift, core.option.Option.unwrap_or_else,
      math.fp.checked_add_raw.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
  | some c =>
    rw [hc] at hs
    obtain ⟨_, _, hv, _⟩ := hs
    have hb := c.hBounds
    simp only [IScalarTy.numBits] at hb
    omega

/-- The extracted production cap guard returns the exact updated usage when
its checked sum fits and meets the rational cap. For admitted cap configuration,
the two remaining outcomes are the overflow and cap predicates. The extraction
shim represents both aborts as `panic`. -/
theorem enforce_spoke_cap_admitted
    (env : Env) (side : spoke_usage.UsageSide) (usage : types.SpokeUsageRaw)
    (delta : math.fp.Ray) (cap : I128) (index : math.fp.Ray) (d : U32)
    (decimals : d.val < 27) (positive : 0 < index.val)
    (capNonnegative : 0 ≤ cap.val) (rescaleFits : cap.val * 10^(27 - d.val) < 2^127)
    (usageNonnegative : 0 ≤ (selectedUsage side usage).val)
    (deltaNonnegative : 0 ≤ delta.val) :
    let next := (selectedUsage side usage).val + delta.val
    let numerator := cap.val * 10^(27 - d.val) * 10^27
    let result := spoke_usage.enforce_spoke_cap env side usage delta cap index d
    (∀ r : math.fp.Ray, result = ok r ↔ r.val = next ∧ next * index.val ≤ numerator) ∧
      (result = fail .panic ↔
        2^127 ≤ next ∨ (next < 2^127 ∧ numerator < next * index.val)) := by
  dsimp only
  have ⟨capScaled, capReturns, capValue⟩ := spec_imp_eq_ok
    (asset_cap_value env cap d index decimals positive capNonnegative rescaleFits)
  let old := selectedUsage side usage
  let sum := old.val + delta.val
  let n := cap.val * 10^(27 - d.val) * 10^27
  change
    (∀ r : math.fp.Ray, spoke_usage.enforce_spoke_cap env side usage delta cap index d = ok r ↔
      r.val = sum ∧ sum * index.val ≤ n) ∧
      (spoke_usage.enforce_spoke_cap env side usage delta cap index d = fail .panic ↔
        2^127 ≤ sum ∨ (sum < 2^127 ∧ n < sum * index.val))
  have readUsage : spoke_usage.UsageSide.scaled side usage = ok old := by
    cases side <;> rfl
  have rejected : (do
    let _ ← spoke_usage.UsageSide.cap_error side
    fail .panic : Result math.fp.Ray) = fail .panic := by
    cases side <;> simp [spoke_usage.UsageSide.cap_error]
  unfold spoke_usage.enforce_spoke_cap
  simp only [capReturns, bind_ok, readUsage, ray_from_same, rejected]
  by_cases fits : sum < 2^127
  · have sumNonnegative : 0 ≤ sum := by
      dsimp [sum, old]; omega
    have checkedSpec : math.fp.checked_add_raw env old delta ⦃ r => r.val = sum ⦄ :=
      checked_add_raw_spec env old delta ⟨by omega, fits⟩
    obtain ⟨new, hAdd, hNew⟩ := spec_imp_eq_ok checkedSpec
    have rayAdd : math.fp.Ray.checked_add old env delta = ok new := by
      simp [math.fp.Ray.checked_add, hAdd]
    have hCompare : new.val ≤ capScaled.val ↔ sum * index.val ≤ n := by
      rw [capValue]
      change new.val ≤ min (2^127 - 1) (n / index.val) ↔ _
      rw [cap_comparison new positive, hNew]
    simp only [rayAdd, bind_ok, ray_le]
    by_cases hCap : sum * index.val ≤ n
    · have accepted := hCompare.mpr hCap
      have eqResult (r : math.fp.Ray) : new = r ↔ r.val = sum := by
        constructor
        · intro h; simpa [← h] using hNew
        · intro h; exact IScalar.eq_of_val_eq (hNew.trans h.symm)
      simp [accepted, hCap, hCap.not_gt, eqResult]; omega
    · have rejectedCap : ¬ new.val ≤ capScaled.val := fun h => hCap (hCompare.mp h)
      simp [rejectedCap, hCap, lt_of_not_ge hCap]; omega
  · have overflow : 2^127 ≤ sum := by omega
    rw [addition_overflow env old delta overflow, bind_fail]
    constructor
    · intro r
      have noResult : r.val ≠ sum := by
        have hr := r.hBounds
        simp only [IScalarTy.numBits] at hr
        omega
      simp [noResult]
    · exact ⟨fun _ => Or.inl overflow, fun _ => rfl⟩

/-- The buffered supply row comes from the cap guard and preserves debt usage. -/
theorem supply_entry_usage_row_admitted
    (env : Env) (usage : types.SpokeUsageRaw) (delta : math.fp.Ray)
    (cap : I128) (index : math.fp.Ray) (d : U32)
    (decimals : d.val < 27) (positive : 0 < index.val)
    (capNonnegative : 0 ≤ cap.val) (rescaleFits : cap.val * 10^(27 - d.val) < 2^127)
    (usageNonnegative : 0 ≤ usage.supplied_scaled_ray.val)
    (deltaNonnegative : 0 ≤ delta.val) :
    let next := usage.supplied_scaled_ray.val + delta.val
    let numerator := cap.val * 10^(27 - d.val) * 10^27
    let result := spoke_usage.entry_usage_row env .Supply usage delta cap index d
    (∀ row : types.SpokeUsageRaw, result = ok row ↔
      row.supplied_scaled_ray.val = next ∧ row.borrowed_scaled_ray = usage.borrowed_scaled_ray ∧
      next * index.val ≤ numerator) ∧
    (result = fail .panic ↔ 2^127 ≤ next ∨ (next < 2^127 ∧ numerator < next * index.val)) := by
  dsimp only
  have ⟨accepted, rejected⟩ := enforce_spoke_cap_admitted env .Supply usage delta cap index d
    decimals positive capNonnegative rescaleFits usageNonnegative deltaNonnegative
  simp only [selectedUsage] at accepted rejected
  let guarded := spoke_usage.enforce_spoke_cap env .Supply usage delta cap index d
  let updated := spoke_usage.entry_usage_row env .Supply usage delta cap index d
  have compute : updated = (do
      let shares ← guarded
      ok { usage with supplied_scaled_ray := shares }) := by
    simp [updated, guarded, spoke_usage.entry_usage_row, math.fp.Ray.raw,
      spoke_usage.UsageSide.set_scaled]
  change (∀ row : types.SpokeUsageRaw, updated = ok row ↔ _) ∧ (updated = fail .panic ↔ _)
  rw [← rejected, compute]
  refine ⟨fun row => ?_, ?_⟩
  · have fromGuard : (do
        let shares ← guarded
        ok { usage with supplied_scaled_ray := shares }) = ok row ↔
      guarded = ok row.supplied_scaled_ray ∧ row.borrowed_scaled_ray = usage.borrowed_scaled_ray := by
      cases guarded <;> cases row <;> simp [eq_comm]
    rw [fromGuard, accepted]
    tauto
  · change ((do
      let shares ← guarded
      ok { usage with supplied_scaled_ray := shares }) = fail .panic) ↔ guarded = fail .panic
    cases guarded with
    | ret _ => simp
    | div => simp
    | vis input continuation =>
      cases input with
      | fail error =>
        have failure : Result.vis (.fail error) continuation = (.fail error : Result I128) := by
          rw [Result.fail_eq_vis]
          congr
          funext impossible
          exact PEmpty.elim impossible
        simp [failure]

end ControllerAeneas.Proofs.SpokeUsage
