import ControllerAeneas.Proofs.Basic

open Aeneas Aeneas.Std Result controller_aeneas

namespace ControllerAeneas.Proofs.SupplyRefresh

theorem returned_from_bind {α β : Type} {step : Result α}
    {next : α → Result β} {output : β}
    (returned : Std.bind step next = ok output) :
    ∃ value, step = ok value ∧ next value = ok output := by
  cases step using Result.cases with
  | ret value => exact ⟨value, rfl, by simpa only [bind_ok] using returned⟩
  | vis effect continuation => simp at returned
  | div => simp at returned

/-- The extracted pure refresh preserves the share balance and selects the
liquidation tuple from either the listing or the stored position. -/
theorem listed_params_preserve_shares {env position listing permit refreshed}
    (returned : risk.position_params.refresh_listed_supply_params
      env position listing permit = ok refreshed) :
    refreshed.scaled_amount = position.scaled_amount ∧
      (refreshed.liquidation_threshold, refreshed.liquidation_bonus, refreshed.liquidation_fees) =
        if permit then
          (listing.liquidation_threshold, listing.liquidation_bonus, listing.liquidation_fees)
        else
          (position.liquidation_threshold, position.liquidation_bonus, position.liquidation_fees) := by
  cases permit <;>
    simp only [risk.position_params.refresh_listed_supply_params,
      Bool.false_eq_true, ↓reduceIte, bind_ok] at returned
  all_goals
    obtain ⟨_, _, exactResult⟩ := returned_from_bind returned
    have same := Result.ok_injective exactResult
    subst refreshed
    simp

/-- Refreshing the stored tuple and clamping its LTV uses only arithmetic.
It returns the same result, including errors, in either environment. -/
theorem listed_params_env_independent (env replay : aeneas_soroban_shim.Env)
    (position : types.AccountPosition) (listing : types.AssetConfig) (permit : Bool) :
    risk.position_params.refresh_listed_supply_params env position listing permit =
      risk.position_params.refresh_listed_supply_params replay position listing permit := by
  unfold risk.position_params.refresh_listed_supply_params risk.position_params.ltv_under_stored_threshold
    math.fp.Bps.checked_sub math.fp.checked_sub_nonneg
  rfl

open Classical in
/-- The extracted position comparison is total and detects precisely whether
any of the five stored fields changed. -/
theorem account_position_ne_exact (first second : types.AccountPosition) :
    core.cmp.PartialEq.ne.trait_default types.AccountPosition.Insts.CoreCmpPartialEqAccountPosition
      first second = ok (decide (first ≠ second)) := by
  cases first
  cases second
  simp [core.cmp.PartialEq.ne.trait_default, core.cmp.PartialEq.ne.default,
    types.AccountPosition.Insts.CoreCmpPartialEqAccountPosition.eq,
    math.fp.Ray.Insts.CoreCmpPartialEqRay.eq, math.fp.Bps.Insts.CoreCmpPartialEqBps.eq]
  repeat' first | split | simp_all
  exact ⟨congrArg IScalar.val, IScalar.eq_of_val_eq⟩

/-- The extracted hypothetical-health gate accepts exactly at or above 1.05. -/
theorem hypothetical_health_gate (health : I128) :
    risk.position_params.clears_refresh_health_gate health =
      ok (decide (1050000000000000000 ≤ health.val)) := by
  simp [risk.position_params.clears_refresh_health_gate, math.fp.Wad.from,
    core.convert.IntoFrom.into, constants.controller.THRESHOLD_UPDATE_MIN_HF_RAW,
    ControllerAeneas.Proofs.wad_ge]

/-- The production decision short-circuits in source order. The hypothetical
health path is reached only for a full refresh that favors liquidators on
an account with debt. -/
theorem refresh_execution (env cache account market position listing scope) :
    risk.supply_refresh.refresh_supply_risk_params env cache account market position listing scope =
      (do
        let (permit, afterGate) ← match scope with
          | .LtvOnly => ok (false, cache)
          | .FullTuple => do
            let favors ← risk.position_params.favors_liquidator position listing
            if favors then
              let debtFree ← types.Account.debt_free account
              if debtFree then ok (true, cache)
              else
                risk.supply_refresh.clears_min_hf env cache account market position
                  listing.liquidation_threshold
            else ok (true, cache)
        let refreshed ← risk.position_params.refresh_listed_supply_params env position listing permit
        let changed ← core.cmp.PartialEq.ne.trait_default
          types.AccountPosition.Insts.CoreCmpPartialEqAccountPosition refreshed position
        ok (changed, afterGate, refreshed)) := by
  cases scope <;>
    simp [risk.supply_refresh.refresh_supply_risk_params,
      risk.supply_refresh.RiskRefreshScope.Insts.CoreCmpPartialEqRiskRefreshScope.eq,
      risk.supply_refresh.RiskRefreshScope.read_discriminant, Std.bind_assoc]
  congr 1
  funext favors
  cases favors <;> simp [Std.bind_assoc]
  congr 1
  funext debtFree
  cases debtFree <;> simp [Std.bind_assoc]
  congr 1
  funext pair
  obtain ⟨permit, afterGate⟩ := pair
  change Std.bind (ok (afterGate, listing, permit)) _ = _
  rw [bind_ok]
  rfl

/-- Every successful production refresh preserves the share balance, across
both scopes and whether or not the hypothetical health gate runs. -/
theorem refresh_preserves_shares {env cache account market position listing scope changed afterCache refreshed}
    (returned : risk.supply_refresh.refresh_supply_risk_params env cache account market position
      listing scope = ok (changed, afterCache, refreshed)) :
    refreshed.scaled_amount = position.scaled_amount := by
  unfold risk.supply_refresh.refresh_supply_risk_params at returned
  obtain ⟨_, _, returned⟩ := returned_from_bind returned
  obtain ⟨⟨_, _, _⟩, _, returned⟩ := returned_from_bind returned
  obtain ⟨updated, refresh, returned⟩ := returned_from_bind returned
  obtain ⟨_, _, returned⟩ := returned_from_bind returned
  have same : updated = refreshed :=
    congrArg (fun (result : Bool × context.Context × types.AccountPosition) => result.2.2)
      (Result.ok_injective returned)
  rw [← same]
  exact (listed_params_preserve_shares refresh).1

end ControllerAeneas.Proofs.SupplyRefresh
