import PoolAeneas.Proofs.Legs

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.ExitGuards

/-- The successful generated accounting steps leading to payout admission. -/
def WithdrawPayoutPrefix (env : Env) (liquidation : Bool) (entry : types.pool.PoolWithdrawEntry)
    (cache afterBurn afterFee : market_cache.Cache) (position burned remaining : math.fp.Ray)
    (gross net : I128) : Prop :=
  validation.require_nonneg_amount env entry.protocol_fee = ok () ∧
  ops.load_leg env entry.action = ok (cache, position) ∧
  ops.withdraw.resolve_close_or_partial cache entry.action.amount position = ok (burned, gross) ∧
  ops.withdraw.burn_position env cache position burned = ok (remaining, afterBurn) ∧
  ops.withdraw.withhold_liquidation_fee env afterBurn gross liquidation entry.protocol_fee = ok (net, afterFee)

private def skipsUtilization (liquidation : Bool) (position : math.fp.Ray) (amount : I128) : Bool :=
  liquidation || (if position = 0#i128 then decide (amount = core.num.I128.MAX) else false)

private def remainingWithdraw (env : Env) (cache : market_cache.Cache) (remaining : math.fp.Ray)
    (gross net : I128) (skip : Bool) : Result ops.withdraw.WithdrawOutcome := do
  let finalCache ← ops.withdraw.gate_and_debit env cache net skip
  let snapshot ← market_cache.Cache.commit finalCache
  let mutation ← market_cache.report.Cache.position_mutation finalCache remaining gross
  ok ⟨finalCache, mutation, snapshot, net⟩

private theorem after_withholding
    {env liquidation entry cache afterBurn afterFee position burned remaining gross net}
    (reached : WithdrawPayoutPrefix env liquidation entry cache afterBurn afterFee position burned remaining gross net) :
    ops.withdraw.accounting env liquidation entry =
      remainingWithdraw env afterFee remaining gross net (skipsUtilization liquidation position entry.action.amount) := by
  obtain ⟨nonnegative, loaded, resolved, removed, withheld⟩ := reached
  by_cases empty : position = 0#i128
  · subst position
    cases liquidation <;>
      simp [ops.withdraw.accounting, nonnegative, loaded, resolved, removed, withheld, math.fp.Ray.raw,
        skipsUtilization, remainingWithdraw]
  · cases liquidation <;>
      simp [ops.withdraw.accounting, nonnegative, loaded, resolved, removed, withheld, math.fp.Ray.raw,
        empty, skipsUtilization, remainingWithdraw]

/-- Reserves are checked on the actual net payable amount before either
utilization or solvency and before the cash debit. -/
def withdrawInsufficientReserves : Prop :=
  ∀ env liquidation entry cache afterBurn afterFee position burned remaining gross net,
    WithdrawPayoutPrefix env liquidation entry cache afterBurn afterFee position burned remaining gross net →
    afterFee.cash.val < net.val →
    ops.withdraw.accounting env liquidation entry = fail .assertionFailure

theorem withdraw_insufficient_reserves : withdrawInsufficientReserves := by
  intro env liquidation entry cache afterBurn afterFee position burned remaining gross net reached short
  rw [after_withholding reached]
  simp [remainingWithdraw, ops.withdraw.gate_and_debit, market_cache.cash.Cache.require_reserves,
    massert, not_le_of_gt short]

/-- A normal exit that is subject to the utilization check rejects above
the conservative cap once reserves and the valuation calculations pass. -/
def withdrawUtilizationAboveMax : Prop :=
  ∀ env entry cache afterBurn afterFee position burned remaining gross net B S,
    WithdrawPayoutPrefix env false entry cache afterBurn afterFee position burned remaining gross net →
    (position ≠ 0#i128 ∨ entry.action.amount ≠ core.num.I128.MAX) →
    net.val ≤ afterFee.cash.val →
    0 ≤ afterFee.borrowed.val → 0 ≤ afterFee.borrow_index.val →
    0 ≤ afterFee.supplied.val → 0 ≤ afterFee.supply_index.val →
    0 ≤ afterFee.params.max_utilization.val → afterFee.params.max_utilization.val < 10^27 →
    IsCeil (afterFee.borrowed.val * afterFee.borrow_index.val) (10^27) B → B < 2^127 →
    IsFloor (afterFee.supplied.val * afterFee.supply_index.val) (10^27) S → S < 2^127 →
    ¬ UtilPass afterFee B S →
    ops.withdraw.accounting env false entry = fail .assertionFailure

theorem withdraw_utilization_above_max : withdrawUtilizationAboveMax := by
  intro env entry cache afterBurn afterFee position burned remaining gross net B S
    reached checked enough debt debtIndex supply supplyIndex cap enabled debtVal debtFits
    supplyVal supplyFits tooHigh
  have rejection := require_exit_utilization_rejects_above_max env afterFee B S debt debtIndex
    supply supplyIndex cap enabled debtVal debtFits supplyVal supplyFits tooHigh
  have doesCheck : skipsUtilization false position entry.action.amount = false := by
    rcases checked with nonempty | notMax
    · simp [skipsUtilization, nonempty]
    · simp [skipsUtilization, notMax]
  rw [after_withholding reached, doesCheck]
  simp [remainingWithdraw, ops.withdraw.gate_and_debit, market_cache.cash.Cache.require_reserves,
    massert, enough, rejection]

/-- A zero supply total passes or bypasses utilization. The next guard
rejects nonzero debt before debiting cash or committing. -/
def withdrawDebtWithoutSupply : Prop :=
  ∀ env liquidation entry cache afterBurn afterFee position burned remaining gross net,
    WithdrawPayoutPrefix env liquidation entry cache afterBurn afterFee position burned remaining gross net →
    net.val ≤ afterFee.cash.val → afterFee.supplied.val = 0 → afterFee.borrowed.val ≠ 0 →
    ops.withdraw.accounting env liquidation entry = fail .assertionFailure

theorem withdraw_debt_without_supply : withdrawDebtWithoutSupply := by
  intro env liquidation entry cache afterBurn afterFee position burned remaining gross net reached enough zero debt
  have passesUtilization : guards.require_utilization_below_max env afterFee = ok () := by
    simp [guards.require_utilization_below_max, market_cache.Cache.impl.supplied, ray_eq_eq, zero_val, zero]
  have passesExit : guards.require_exit_utilization_below_max env afterFee = ok () := by
    unfold guards.require_exit_utilization_below_max
    simp only [market_cache.Cache.impl.params, bind_ok, ray_ge_eq]
    split <;> simp [passesUtilization]
  have rejection : guards.require_supply_for_debt env afterFee = fail .assertionFailure := by
    simp [guards.require_supply_for_debt, market_cache.Cache.impl.supplied, market_cache.Cache.impl.borrowed,
      ray_eq_eq, ray_ne_eq, zero_val, zero, debt, massert]
  rw [after_withholding reached]
  cases skipsUtilization liquidation position entry.action.amount <;>
    simp [remainingWithdraw, ops.withdraw.gate_and_debit, market_cache.cash.Cache.require_reserves,
      massert, enough, passesExit, rejection]

/-- The accounting helper panics if valuation produces nonzero gross and zero
burn. Valid fixed-point inputs exclude that combination. -/
def withdrawBurnRoundsToZero : Prop :=
  ∀ (cache : market_cache.Cache) (amount : I128) (position burned : math.fp.Ray) (gross : I128),
    market_cache.scale.Cache.resolve_withdrawal cache amount position = ok (burned, gross) →
    gross.val ≠ 0 → burned.val = 0 →
    ops.withdraw.resolve_close_or_partial cache amount position = fail .panic ∧
    ¬ (cache.params.asset_decimals.val < 27 ∧ 0 < cache.supply_index.val ∧
      0 ≤ position.val ∧ 0 ≤ amount.val ∧
      ∃ q : Int, IsHalfUp (position.val * cache.supply_index.val) (10^27) q ∧ q < 2^127)

theorem withdraw_burn_rounds_to_zero : withdrawBurnRoundsToZero := by
  intro cache amount position burned gross scaled nonzero zero
  have grossNotZero : gross ≠ 0#i128 := fun eq => nonzero (by simp [eq])
  refine ⟨by simp [ops.withdraw.resolve_close_or_partial, scaled, grossNotZero,
    math.fp.Ray.raw, zero, market_cache.Cache.impl.env], ?_⟩
  rintro ⟨decimals, index, nonnegativePosition, nonnegativeAmount, valuationFits⟩
  unfold market_cache.scale.Cache.resolve_withdrawal at scaled
  have rounding := spec_ok_eq (resolve_withdrawal_spec cache.env amount position cache.supply_index
    cache.params.asset_decimals decimals index nonnegativePosition nonnegativeAmount valuationFits) scaled
  obtain ⟨r, hr, _⟩ := valuationFits
  have scalePositive : (0 : Int) < 10^(27 - cache.params.asset_decimals.val) := by positivity
  obtain ⟨H, hH⟩ := isHalfUp_exists r _ scalePositive
  have denominatorPositive : (0 : Int) < 10^27 * 10^(27 - cache.params.asset_decimals.val) := by positivity
  obtain ⟨F, hF⟩ := exists_isFloor (position.val * cache.supply_index.val) _ (ne_of_gt denominatorPositive)
  obtain ⟨_, ⟨grossNonnegative, _, _⟩, full, partialBurn⟩ := rounding r H F hr hH hF
  by_cases closes : H ≤ amount.val
  · obtain ⟨burnsPosition, grossFloor⟩ := full closes
    have positionZero : position.val = 0 := by rw [← burnsPosition, zero]
    rw [positionZero, zero_mul] at hF
    have floorZero : IsFloor 0 (10^27 * 10^(27 - cache.params.asset_decimals.val)) 0 := by
      simp [IsFloor]
    exact nonzero (grossFloor.trans (IsFloor.unique (ne_of_gt denominatorPositive) hF floorZero))
  · obtain ⟨grossAmount, _, burnCovers, _⟩ := partialBurn (by omega)
    change 0 ≤ gross.val at grossNonnegative
    change gross = amount at grossAmount
    change amount.val * 10^(27 - cache.params.asset_decimals.val) * 10^27 ≤
      burned.val * cache.supply_index.val at burnCovers
    have amountPositive : 0 < amount.val := by rw [← grossAmount]; omega
    rw [zero, zero_mul] at burnCovers
    have numeratorPositive : 0 < amount.val * 10^(27 - cache.params.asset_decimals.val) * 10^27 := by positivity
    omega

/-- Repay rejects before burning debt or updating cash when the resolved
net repayment is nonzero and the rounded burn is zero. -/
def repayBurnRoundsToZero : Prop :=
  ∀ env (action : types.pool.PoolAction) cache position (burned : math.fp.Ray) (overpayment net : I128),
    ops.load_leg env action = ok (cache, position) →
    market_cache.scale.Cache.resolve_repay cache action.amount position = ok (burned, overpayment) →
    I128.checked_sub action.amount overpayment = some net →
    net.val ≠ 0 → burned.val = 0 →
    ops.repay.accounting env action = fail .assertionFailure

theorem repay_burn_rounds_to_zero : repayBurnRoundsToZero := by
  intro env action cache position burned overpayment net loaded resolved subtracted nonzero zero
  have netNotZero : net ≠ 0#i128 := fun eq => nonzero (by simp [eq])
  simp [ops.repay.accounting, loaded, resolved, lift, subtracted, core.option.Option.unwrap_or_else,
    netNotZero, math.fp.Ray.raw, massert, zero]

/-- A positive liquidation fee mints the conservatively rounded number of
shares that fits the post-burn supply headroom. It reduces the payout while
the reported mutation retains the gross amount. -/
def withdrawLiquidationFee : Prop :=
  ∀ env entry cache afterBurn afterFee position burned remaining gross net outcome,
    WithdrawPayoutPrefix env true entry cache afterBurn afterFee position burned remaining gross net →
    ops.withdraw.accounting env true entry = ok outcome →
    SharesInv afterBurn → 0 < afterBurn.supply_index.val → 0 < entry.protocol_fee.val →
    afterBurn.params.asset_decimals.val < 27 →
    gross.val * 10^(27 - afterBurn.params.asset_decimals.val) < 2^127 →
    let numerator := entry.protocol_fee.val * 10^(27 - afterBurn.params.asset_decimals.val) * 10^27
    let shares := min (min (2^127 - 1) (numerator / afterBurn.supply_index.val))
      (2^127 - 1 - afterBurn.supplied.val)
    afterFee.revenue.val = afterBurn.revenue.val + shares ∧
    afterFee.supplied.val = afterBurn.supplied.val + shares ∧
    outcome.net_transfer.val = gross.val - entry.protocol_fee.val ∧
    outcome.mutation.actual_amount = gross ∧
    ops.withdraw.accounting env true entry = remainingWithdraw env afterFee remaining gross net true

theorem withdraw_liquidation_fee : withdrawLiquidationFee := by
  intro env entry cache afterBurn afterFee position burned remaining gross net outcome reached accounted
    sharesInv index fee decimals grossFits
  have feeNonzero : entry.protocol_fee.val ≠ 0 := ne_of_gt fee
  have feeNotZero : entry.protocol_fee ≠ 0#i128 := fun eq => feeNonzero (by simp [eq])
  have withheld := reached.2.2.2.2
  obtain ⟨feeWithinGross, netValue⟩ :=
    (withhold_liquidation_fee_ok env afterBurn gross entry.protocol_fee true sharesInv index
      (le_of_lt fee) decimals grossFits net afterFee withheld).2.1 ⟨rfl, feeNonzero⟩
  have effect := withheld
  unfold ops.withdraw.withhold_liquidation_fee at effect
  obtain ⟨_, _, effect⟩ := bind_eq_ok effect
  simp only [↓reduceIte, feeNotZero, market_cache.Cache.impl.params, bind_ok] at effect
  obtain ⟨scaledFee, scaled, effect⟩ := bind_eq_ok effect
  obtain ⟨feeCache, received, effect⟩ := bind_eq_ok effect
  obtain ⟨_, _, effect⟩ := bind_eq_ok effect
  obtain ⟨_, _, effect⟩ := bind_eq_ok effect
  simp only [ok.injEq, Prod.mk.injEq] at effect
  have cacheMatches := effect.2
  subst feeCache
  have feeFits := mul_le_mul_of_nonneg_right feeWithinGross
    (show (0 : Int) ≤ 10^(27 - afterBurn.params.asset_decimals.val) by positivity)
  have feeNonnegative : 0 ≤ entry.protocol_fee.val * 10^(27 - afterBurn.params.asset_decimals.val) := by
    positivity
  have scaledValue := spec_ok_eq (from_asset_spec env entry.protocol_fee afterBurn.params.asset_decimals
    decimals ⟨by omega, by omega⟩) scaled
  have positiveScaled : 0 < scaledFee.val := by rw [scaledValue]; positivity
  obtain ⟨minted, _, capped, revenue, supply, _⟩ :=
    (spec_ok_eq (add_protocol_revenue_spec afterBurn scaledFee sharesInv index (le_of_lt positiveScaled))
      received).2.2 (ne_of_gt positiveScaled)
  have exactMint := capped _ (isFloor_ediv (scaledFee.val * 10^27) _ index)
  rw [scaledValue] at exactMint
  have continuation : ops.withdraw.accounting env true entry =
      remainingWithdraw env afterFee remaining gross net true := by
    simpa [skipsUtilization] using after_withholding reached
  rw [continuation] at accounted
  unfold remainingWithdraw at accounted
  obtain ⟨_, _, accounted⟩ := bind_eq_ok accounted
  obtain ⟨_, _, accounted⟩ := bind_eq_ok accounted
  simp only [market_cache.report.Cache.position_mutation, market_cache.report.Cache.market_index,
    math.fp.Ray.raw, bind_ok, ok.injEq] at accounted
  subst outcome
  exact ⟨revenue.trans (congrArg (afterBurn.revenue.val + ·) exactMint),
    supply.trans (congrArg (afterBurn.supplied.val + ·) exactMint), netValue, rfl, continuation⟩

end SourceBranches.ExitGuards
