import ControllerAeneas.Proofs.Basic
import ControllerAeneas.Proofs.Scaling
import ControllerAeneas.Proofs.HalfUp

open Aeneas Aeneas.Std Result controller_aeneas ControllerAeneas.Proofs

namespace SourceBranches.ControllerPostPoolSolvency

local notation "riskGates" => risk.validation.require_post_pool_risk_gates
local notation "wholeFloor" => risk.validation.require_whole_unit_collateral_floor
local notation "floorRead" => storage.get_min_borrow_collateral_usd_wad

/-- The debt-free skip did not apply, and the post-Pool valuation returned. -/
structure Valued (env : aeneas_soroban_shim.Env) (before valued : context.Context)
    (account : types.Account) (totals : risk.totals.AccountRiskTotals) : Prop where
  indebted : types.Account.debt_free account = ok false
  evaluated : risk.totals.calculate_account_risk_totals env before
    account.supply_positions account.borrow_positions = ok (totals, valued)

private theorem wad_one : (math.fp.Wad.ONE : I128).val = 1000000000000000000 := by
  unfold math.fp.Wad.ONE constants.production.shared.WAD
  simp

private theorem floor_nonzero_test (floor : I128) :
    core.cmp.PartialEq.ne.trait_default math.fp.Wad.Insts.CoreCmpPartialEqWad
        floor math.fp.Wad.ZERO = ok (decide (floor.val ≠ 0)) := by
  have zero : (math.fp.Wad.ZERO : I128).val = 0 := by unfold math.fp.Wad.ZERO; rfl
  have eqZero : floor = math.fp.Wad.ZERO ↔ floor.val = 0 := by
    constructor
    · intro equal
      rw [equal, zero]
    · intro equal
      apply IScalar.eq_of_val_eq
      rw [equal, zero]
  simp [core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    math.fp.Wad.Insts.CoreCmpPartialEqWad.eq, eqZero]

private theorem failure_continuation {α : Type} (error : Error)
    (next : RustEffect.Output (.fail error) → Result α) :
    Result.vis (.fail error) next = fail error := by
  rw [Result.fail_eq_vis]
  congr 1
  funext impossible
  exact impossible.elim

/-- After valuation the generated code checks debt coverage, health, the
stored USD floor, and the per-market whole-unit floor in that order. -/
theorem risk_gates_after_valuation {env before valued account totals}
    (ran : Valued env before valued account totals) :
    riskGates env before account = (do
      massert (totals.total_debt.val ≤ totals.ltv_collateral.val)
      massert ((1000000000000000000 : Int) ≤ totals.health_factor.val)
      let floor ← floorRead env
      if floor.val ≠ 0 ∧ totals.ltv_collateral.val < floor.val then fail .assertionFailure
      else wholeFloor env valued account) := by
  by_cases coverage : totals.total_debt.val ≤ totals.ltv_collateral.val
  · by_cases health : (1000000000000000000 : Int) ≤ totals.health_factor.val
    · cases read : floorRead env using Result.cases with
      | ret floor =>
        by_cases zero : floor.val = 0
        · simp [risk.validation.require_post_pool_risk_gates, ran.indebted, ran.evaluated, wad_one,
            coverage, health, read, spec_hooks.solvency_gate_checked, math.fp.Wad.from,
            floor_nonzero_test, zero, massert]
        · by_cases adequate : floor.val ≤ totals.ltv_collateral.val
          · simp [risk.validation.require_post_pool_risk_gates, ran.indebted, ran.evaluated, wad_one,
              coverage, health, read, spec_hooks.solvency_gate_checked, math.fp.Wad.from,
              floor_nonzero_test, zero, adequate, not_lt.mpr adequate, massert]
          · simp [risk.validation.require_post_pool_risk_gates, ran.indebted, ran.evaluated, wad_one,
              coverage, health, read, spec_hooks.solvency_gate_checked, math.fp.Wad.from,
              floor_nonzero_test, zero, adequate, lt_of_not_ge adequate, massert]
      | vis effect continuation =>
        cases effect with
        | fail error =>
          rw [failure_continuation error continuation] at read ⊢
          simp [risk.validation.require_post_pool_risk_gates, ran.indebted, ran.evaluated, wad_one,
            coverage, health, read, spec_hooks.solvency_gate_checked, massert]
      | div =>
        simp [risk.validation.require_post_pool_risk_gates, ran.indebted, ran.evaluated, wad_one,
          coverage, health, read, spec_hooks.solvency_gate_checked, massert]
    · simp [risk.validation.require_post_pool_risk_gates, ran.indebted, ran.evaluated, wad_one,
        coverage, health, spec_hooks.solvency_gate_checked, massert]
  · simp [risk.validation.require_post_pool_risk_gates, ran.indebted, ran.evaluated, coverage, massert]

/-- Insufficient LTV backing rejects at the first valuation assertion. -/
def ltvDebtCoverage : Prop :=
  ∀ env before valued account totals, Valued env before valued account totals →
    totals.ltv_collateral.val < totals.total_debt.val →
    riskGates env before account = fail .assertionFailure

theorem ltv_debt_coverage : ltvDebtCoverage := by
  intro env before valued account totals ran below
  simp [risk_gates_after_valuation ran, massert, not_le.mpr below]

/-- With adequate LTV backing, a health factor below one WAD rejects. -/
def healthFactor : Prop :=
  ∀ env before valued account totals, Valued env before valued account totals →
    totals.total_debt.val ≤ totals.ltv_collateral.val →
    totals.health_factor.val < (1000000000000000000 : Int) →
    riskGates env before account = fail .assertionFailure

theorem health_factor : healthFactor := by
  intro env before valued account totals ran coverage below
  simp [risk_gates_after_valuation ran, massert, coverage, not_le.mpr below]

/-- An enabled USD collateral floor rejects below its exact boundary only
after the debt and health checks pass and the instance read returns. -/
def borrowCollateralFloor : Prop :=
  ∀ env before valued account totals floor, Valued env before valued account totals →
    totals.total_debt.val ≤ totals.ltv_collateral.val →
    (1000000000000000000 : Int) ≤ totals.health_factor.val →
    floorRead env = ok floor →
    floor.val ≠ 0 → totals.ltv_collateral.val < floor.val →
    riskGates env before account = fail .assertionFailure

theorem borrow_collateral_floor : borrowCollateralFloor := by
  intro env before valued account totals floor ran coverage health read enabled below
  simp [risk_gates_after_valuation ran, massert, coverage, health, read, enabled, below]

abbrev SupplyLeg := types.HubAssetKey × types.AccountPosition

/-- The order within one extracted whole-unit check. A high-decimal leg
does not read its index or perform the whole-unit conversion. -/
noncomputable def checkWholeUnitLeg (env : aeneas_soroban_shim.Env) (cache : context.Context)
    (leg : SupplyLeg) : Result context.Context := do
  let (price, priced) ← context.Context.cached_price cache leg.1.asset
  if price.asset_decimals ≥ constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS then
    ok priced
  else
    let (index, indexed) ← context.Context.cached_market_index priced leg.1
    let unscaled ← math.fp.Ray.mul leg.2.scaled_amount env index.supply_index
    let units ← math.fp.Ray.to_asset_floor unscaled env price.asset_decimals
    massert (units ≥ constants.production.shared.MIN_WHOLE_UNIT_COLLATERAL)
    ok indexed

local notation "wholeLoop" => risk.validation.require_whole_unit_collateral_floor_loop

private theorem whole_loop_step (env cache rows) :
    wholeLoop rows env cache = (do
      let step ← risk.validation.require_whole_unit_collateral_floor_loop.body env rows cache
      match step with
      | .done result => ok result
      | .cont (rest, next) => wholeLoop rest env next) := by
  conv => lhs; unfold risk.validation.require_whole_unit_collateral_floor_loop; rw [loop]
  congr 1
  funext step
  cases step with
  | done result => rfl
  | cont args => rcases args with ⟨_, _⟩; rfl

theorem whole_loop_exact (env cache) (rows : List SupplyLeg) :
    wholeLoop rows env cache = rows.foldlM (checkWholeUnitLeg env) cache := by
  induction rows generalizing cache with
  | nil =>
    rw [whole_loop_step]
    simp [risk.validation.require_whole_unit_collateral_floor_loop.body,
      aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
    rfl
  | cons row rest ih =>
    obtain ⟨key, position⟩ := row
    rw [whole_loop_step]
    cases read : context.Context.cached_price cache key.asset using Result.cases with
    | ret item =>
      obtain ⟨price, priced⟩ := item
      by_cases high : constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val ≤ price.asset_decimals.val
      · simp [risk.validation.require_whole_unit_collateral_floor_loop.body,
          aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, List.foldlM_cons,
          checkWholeUnitLeg, read, high, ih]
      · simp [risk.validation.require_whole_unit_collateral_floor_loop.body,
          aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, List.foldlM_cons,
          checkWholeUnitLeg, read, high, Std.bind_assoc]
        change _ = Std.bind (Std.bind (priced.cached_market_index key) (fun (market, indexed) => do
          let unscaled ← math.fp.Ray.mul position.scaled_amount env market.supply_index
          let units ← math.fp.Ray.to_asset_floor unscaled env price.asset_decimals
          massert (constants.production.shared.MIN_WHOLE_UNIT_COLLATERAL.val ≤ units.val)
          ok indexed)) (fun next => rest.foldlM (checkWholeUnitLeg env) next)
        rw [Std.bind_assoc]
        congr 1
        funext indexRead
        obtain ⟨index, indexed⟩ := indexRead
        simp [Std.bind_assoc, ih]

    | vis effect continuation =>
      cases effect with
      | fail error =>
        rw [failure_continuation error continuation] at read
        simp [risk.validation.require_whole_unit_collateral_floor_loop.body,
          aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, List.foldlM_cons,
          checkWholeUnitLeg, read]
    | div =>
      simp [risk.validation.require_whole_unit_collateral_floor_loop.body,
        aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next, List.foldlM_cons,
        checkWholeUnitLeg, read]

open FixedPoint.Spec FixedPoint.HalfUpSpec

private theorem returned_spec {α : Type} {result : Result α} {p : α → Prop}
    (proven : WP.spec result p) : ∃ value, result = ok value ∧ p value := by
  cases result <;> simp_all

private theorem checked_units_below_floor
    {env cache priced indexed leg price index rounded}
    (priceRead : context.Context.cached_price cache (leg : SupplyLeg).1.asset = ok (price, priced))
    (indexRead : context.Context.cached_market_index priced leg.1 = ok (index, indexed))
    (low : price.asset_decimals.val < 3)
    (scaledNonnegative : 0 ≤ leg.2.scaled_amount.val)
    (indexNonnegative : 0 ≤ index.supply_index.val)
    (roundedProduct : IsHalfUp
      (leg.2.scaled_amount.val * index.supply_index.val) (10 ^ 27) rounded)
    (fits : rounded < 2 ^ 127)
    (below : rounded < 2 * 10 ^ (27 - price.asset_decimals.val)) :
    checkWholeUnitLeg env cache leg = fail .assertionFailure := by
  have minDecimals : constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS.val = 3 := by unfold constants.production.shared.MIN_BORROWABLE_ASSET_DECIMALS; rfl
  have minUnits : constants.production.shared.MIN_WHOLE_UNIT_COLLATERAL.val = 2 := by unfold constants.production.shared.MIN_WHOLE_UNIT_COLLATERAL; rfl
  have decRange : price.asset_decimals.val ≤ 27 := by omega
  have rayVal : constants.production.shared.RAY.val = (10 : Int) ^ 27 := by unfold constants.production.shared.RAY; simp
  have arithmetic := mul_div_half_up_spec env leg.2.scaled_amount index.supply_index
    constants.production.shared.RAY scaledNonnegative indexNonnegative
    (by rw [rayVal]; norm_num) ⟨rounded, by rw [rayVal]; exact roundedProduct, fits⟩
  rw [rayVal] at arithmetic
  obtain ⟨unscaled, mul, halfUp⟩ := returned_spec arithmetic
  have same := IsHalfUp.unique (by norm_num : (0 : Int) < 10 ^ 27) halfUp roundedProduct
  have nonnegative : 0 ≤ unscaled.val :=
    IsHalfUp.nonneg (by norm_num : (0 : Int) < 10 ^ 27)
      (mul_nonneg scaledNonnegative indexNonnegative) halfUp
  obtain ⟨units, converted, floor⟩ :=
    returned_spec (ray_to_asset_floor_spec env unscaled price.asset_decimals decRange)
  have positive : (0 : Int) < 10 ^ (27 - price.asset_decimals.val) := pow_pos (by decide) _
  have floorLower : units.val * 10 ^ (27 - price.asset_decimals.val) ≤ unscaled.val := by
    have roundedFloor := floor.1 nonnegative
    simp [IsFloor, positive] at roundedFloor
    exact roundedFloor.1
  have unitsBelow : units.val < 2 := by
    by_contra enough
    have lower := mul_le_mul_of_nonneg_right (not_lt.mp enough) positive.le
    rw [same] at floorLower
    exact (not_le_of_gt below) (lower.trans floorLower)
  simp [checkWholeUnitLeg, priceRead, indexRead, minDecimals, low, math.fp.Ray.mul, mul,
    converted, massert, IScalar.le_equiv, minUnits, not_le.mpr unitsBelow]

/-- At the first reached low-decimal leg whose checked valuation is below
two whole units, the actual ordered post-Pool gate rejects. -/
def wholeUnitFloor : Prop :=
  ∀ env before valued reached account totals floor (earlier : List SupplyLeg) (leg : SupplyLeg)
      later price priced index indexed rounded,
    Valued env before valued account totals →
    totals.total_debt.val ≤ totals.ltv_collateral.val →
    (1000000000000000000 : Int) ≤ totals.health_factor.val →
    floorRead env = ok floor →
    (floor.val = 0 ∨ floor.val ≤ totals.ltv_collateral.val) →
    storage.iter_typed_positions account.supply_positions = ok (earlier ++ leg :: later) →
    earlier.foldlM (checkWholeUnitLeg env) valued = ok reached →
    context.Context.cached_price reached leg.1.asset = ok (price, priced) →
    context.Context.cached_market_index priced leg.1 = ok (index, indexed) →
    price.asset_decimals.val < 3 →
    0 ≤ leg.2.scaled_amount.val → 0 ≤ index.supply_index.val →
    IsHalfUp (leg.2.scaled_amount.val * index.supply_index.val) (10 ^ 27) rounded →
    rounded < 2 ^ 127 → rounded < 2 * 10 ^ (27 - price.asset_decimals.val) →
    riskGates env before account = fail .assertionFailure

theorem whole_unit_floor : wholeUnitFloor := by
  intro env before valued reached account totals floor earlier leg later price priced index indexed
    rounded ran coverage health read usd pass previous priceRead indexRead low scaled indexPos
    halfUp fits below
  have denied := checked_units_below_floor (env := env) priceRead indexRead low scaled indexPos
    halfUp fits below
  have usdPass : ¬ (floor.val ≠ 0 ∧ totals.ltv_collateral.val < floor.val) := by
    rcases usd with zero | above
    · simp [zero]
    · simp [not_lt.mpr above]
  rw [risk_gates_after_valuation ran]
  simp only [massert, coverage, health, ↓reduceIte, bind_ok, read, usdPass]
  simp [
    risk.validation.require_whole_unit_collateral_floor, pass, whole_loop_exact,
    List.foldlM_append, previous, denied]

end SourceBranches.ControllerPostPoolSolvency
