import SourceBranches.SettlementRange
import SourceBranches.ExitGuards

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolWithdrawAndNetSettlementRange

/-- Reconciled Net Settlement completes every checked arithmetic site after
market load. The two possible rejections are the modeled settlement guards. -/
def netSettleCheckedMath : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry) (initial : market_cache.Cache),
    market_cache.Cache.load env entry.hub_asset = ok initial →
    PoolInv initial → PoolAeneas.RatesProofs.ValidRateModel initial.params → ValueCeil initial →
    initial.params.asset_decimals.val ≤ 18 →
    0 ≤ entry.amount.val → 0 ≤ entry.supply_position.scaled_amount.val →
    0 ≤ entry.debt_position.scaled_amount.val →
    initial.revenue.val + entry.supply_position.scaled_amount.val ≤ initial.supplied.val →
    entry.debt_position.scaled_amount.val ≤ initial.borrowed.val →
    (∃ result, ops.net_settle.apply env entry = ok result) ∨
      ops.net_settle.apply env entry = fail .assertionFailure

theorem net_settle_checked_math : netSettleCheckedMath := by
  intro env entry initial load invariant model ceiling decimals amount supply debt supplyBound debtBound
  obtain ⟨_, _, _, _, _, _, outcome⟩ := SettlementRange.net_settle_arithmetic_in_range
    env entry initial load invariant model ceiling decimals amount supply debt supplyBound debtBound
  split at outcome
  · exact Or.inr outcome
  · split at outcome
    · exact Or.inr outcome
    · exact Or.inl outcome

private theorem guard_outcome (env : Env) (cache : market_cache.Cache) (invariant : PoolInv cache)
    (ceiling : ValueCeil cache) (limit : 0 ≤ cache.params.max_utilization.val) :
    guards.require_exit_utilization_below_max env cache = ok () ∨
      guards.require_exit_utilization_below_max env cache = fail .assertionFailure := by
  have nn := invariant.shares.1.trans invariant.shares.2.1
  obtain ⟨b, debt, debtFits⟩ := ceiling.2.fits_ceil invariant.bi_pos.le (le_refl _)
  obtain ⟨s, supply, supplyFits⟩ := ceiling.1.fits_floor invariant.si_pos.le (le_refl _)
  by_cases skipped : 10^27 ≤ cache.params.max_utilization.val
  · left
    unfold guards.require_exit_utilization_below_max
    simp only [market_cache.Cache.impl.params, bind_ok, ray_ge_eq, ray_one_val, skipped,
      decide_true, ↓reduceIte]
  · have enabled := lt_of_not_ge skipped
    by_cases passes : UtilPass cache b s
    · obtain ⟨⟨⟩, ran⟩ := (require_exit_utilization_below_max_spec env cache b s invariant.shares.2.2
        invariant.bi_pos.le nn invariant.si_pos.le limit enabled.le debt debtFits supply supplyFits).mpr
        (Or.inr passes)
      exact Or.inl ran
    · exact Or.inr (require_exit_utilization_rejects_above_max env cache b s invariant.shares.2.2
        invariant.bi_pos.le nn invariant.si_pos.le limit enabled debt debtFits supply supplyFits passes)

private theorem post_burn_debit {env cache net skip} (nonnegative : 0 ≤ (net : I128).val)
    (util : skip = false → guards.require_exit_utilization_below_max env cache = ok () ∨
      guards.require_exit_utilization_below_max env cache = fail .assertionFailure) :
    (∃ after, ops.withdraw.gate_and_debit env cache net skip = ok after) ∨
      ops.withdraw.gate_and_debit env cache net skip = fail .assertionFailure := by
  by_cases reserve : net.val ≤ cache.cash.val
  · obtain ⟨⟨⟩, reserves⟩ := (require_reserves_iff cache net).mpr reserve
    have utilOutcome : (if skip then ok () else guards.require_exit_utilization_below_max env cache) = ok () ∨
        (if skip then ok () else guards.require_exit_utilization_below_max env cache) = fail .assertionFailure := by
      cases skip
      · exact util rfl
      · exact Or.inl rfl
    rcases utilOutcome with passes | rejected
    · unfold ops.withdraw.gate_and_debit
      rw [reserves, bind_ok, passes, bind_ok]
      by_cases backs : ¬ (cache.supplied.val = 0 ∧ cache.borrowed.val ≠ 0)
      · obtain ⟨⟨⟩, backed⟩ := (require_supply_for_debt_spec env cache).mpr backs
        rw [backed, bind_ok]
        exact Or.inl ((debit_cash_spec cache net).1.mpr ⟨nonnegative, reserve⟩)
      · have bad : cache.supplied.val = 0 ∧ cache.borrowed.val ≠ 0 := by tauto
        right
        simp [guards.require_supply_for_debt, market_cache.Cache.impl.supplied,
          market_cache.Cache.impl.borrowed, ray_eq_eq, ray_ne_eq, zero_val, bad.1, bad.2, massert]
    · right
      unfold ops.withdraw.gate_and_debit
      rw [reserves, bind_ok, rejected, bind_fail]
  · right
    simp [ops.withdraw.gate_and_debit, market_cache.cash.Cache.require_reserves, reserve, massert]

private theorem withdrawal_resolver {cache : market_cache.Cache} {position amount : I128}
    (invariant : PoolInv cache) (ceiling : ValueCeil cache) (decimals : cache.params.asset_decimals.val < 27)
    (amountNonnegative : 0 ≤ amount.val) (positionNonnegative : 0 ≤ position.val)
    (reconciled : cache.revenue.val + position.val ≤ cache.supplied.val) :
    ∃ (burned : math.fp.Ray) (gross : I128),
      ops.withdraw.resolve_close_or_partial cache amount position = ok (burned, gross) ∧
      0 ≤ burned.val ∧ burned.val ≤ position.val ∧ 0 ≤ gross.val := by
  have placed : position.val ≤ cache.supplied.val := by have := invariant.shares.1; omega
  obtain ⟨q, halfUp, valueFits⟩ := ceiling.1.fits_half_up invariant.si_pos.le placed
  have fits : ∃ q : Int, IsHalfUp (position.val * cache.supply_index.val) (10^27) q ∧ q < 2^127 :=
    ⟨q, halfUp, valueFits⟩
  obtain ⟨⟨burned, gross⟩, resolved, bounds⟩ := spec_imp_eq_ok
    (resolve_withdrawal_spec cache.env amount position cache.supply_index cache.params.asset_decimals
      decimals invariant.si_pos positionNonnegative amountNonnegative fits)
  have exactResolve : market_cache.scale.Cache.resolve_withdrawal cache amount position = ok (burned, gross) := resolved
  obtain ⟨H, Hrounded⟩ := isHalfUp_exists q (10^(27 - cache.params.asset_decimals.val)) (by positivity)
  obtain ⟨F, Ffloor⟩ := exists_isFloor (position.val * cache.supply_index.val)
    (10^27 * 10^(27 - cache.params.asset_decimals.val)) (by positivity)
  obtain ⟨⟨burnNonnegative, within⟩, ⟨grossNonnegative, _, _⟩, _, _⟩ := bounds q H F halfUp Hrounded Ffloor
  change 0 ≤ burned.val at burnNonnegative
  change burned.val ≤ position.val at within
  change 0 ≤ gross.val at grossNonnegative
  have safe : gross = 0#i128 ∨ 0 < burned.val := by
    by_cases zero : gross = 0#i128
    · exact Or.inl zero
    · right
      by_contra notPositive
      have zeroBurn : burned.val = 0 := by omega
      have nonzero : gross.val ≠ 0 := fun h => zero (IScalar.eq_of_val_eq (by simpa using h))
      exact (ExitGuards.withdraw_burn_rounds_to_zero cache amount position burned gross
        exactResolve nonzero zeroBurn).2 ⟨decimals, invariant.si_pos, positionNonnegative, amountNonnegative, fits⟩
  refine ⟨burned, gross, ?_, burnNonnegative, within, grossNonnegative⟩
  rcases safe with zero | positive
  · simp [ops.withdraw.resolve_close_or_partial, exactResolve, zero]
  · simp [ops.withdraw.resolve_close_or_partial, exactResolve, math.fp.Ray.raw, positive]

private theorem withdrawal_burn {env cache position burned}
    (invariant : PoolInv cache) (ceiling : ValueCeil cache) (nonnegative : 0 ≤ (burned : I128).val)
    (within : burned.val ≤ (position : I128).val)
    (reconciled : cache.revenue.val + position.val ≤ cache.supplied.val) :
    ∃ remaining after, ops.withdraw.burn_position env cache position burned = ok (remaining, after) ∧
      PoolInv after ∧ ValueCeil after ∧ after.params = cache.params := by
  have revenue := invariant.shares.1
  obtain ⟨supply, reduced, exactAmount⟩ := spec_imp_eq_ok
    (ray_checked_sub_spec cache.env cache.supplied burned nonnegative (by omega))
  let after := { cache with supplied := supply }
  have backed : after.revenue.val ≤ after.supplied.val := by
    change cache.revenue.val ≤ supply.val
    omega
  have burn : market_cache.shares.Cache.burn_supply cache burned = ok after := by
    simp [market_cache.shares.Cache.burn_supply, reduced, market_cache.shares.Cache.require_revenue_backed,
      ray_le_eq, show cache.revenue.val ≤ supply.val from backed, massert, after]
  obtain ⟨remaining, sub, _⟩ := spec_imp_eq_ok (ray_checked_sub_spec env position burned nonnegative within)
  have stays := (burn_supply_preserves cache after burned invariant.shares burn).1
  refine ⟨remaining, after, by simp [ops.withdraw.burn_position, burn, sub],
    invariant.of_eq stays invariant.cash rfl rfl, ceiling.of_le ?_ (le_refl _), rfl⟩
  exact mul_le_mul_of_nonneg_right (show supply.val ≤ cache.supplied.val by omega) invariant.si_pos.le

private theorem scalar_sub_returns {x y : I128} (nonnegative : 0 ≤ y.val) (within : y.val ≤ x.val) :
    ∃ sub, I128.checked_sub x y = some sub ∧ sub.val = x.val - y.val := by
  have bound := i128_bounds x
  have spec := I128.checked_sub_bv_spec x y
  cases h : core.num.checked_sub_IScalar x y with
  | none =>
    rw [h] at spec
    simp only [I128.min_eq, I128.max_eq] at spec
    exact (spec ⟨by omega, by omega⟩).elim
  | some value =>
    rw [h] at spec
    exact ⟨value, h, spec.2.2.1⟩

private theorem withdrawal_fee_outcome {env cache gross fee} (invariant : PoolInv cache)
    (decimals : cache.params.asset_decimals.val < 27) (nonnegative : 0 ≤ (fee : I128).val)
    (grossNonnegative : 0 ≤ (gross : I128).val) :
    if gross.val < fee.val then
      ops.withdraw.withhold_liquidation_fee env cache gross true fee = fail .assertionFailure
    else if 2^127 ≤ fee.val * 10^(27 - cache.params.asset_decimals.val) then
      ops.withdraw.withhold_liquidation_fee env cache gross true fee = fail .panic
    else ∃ net next, ops.withdraw.withhold_liquidation_fee env cache gross true fee = ok (net, next) ∧
      0 ≤ net.val := by
  by_cases less : gross.val < fee.val
  · have nonzero : fee ≠ 0#i128 := fun h => by rw [h] at less; simp at less; omega
    have order : ¬ gross >= fee := by simpa [IScalar.le_equiv] using less
    simp [less, nonzero, order, ops.withdraw.withhold_liquidation_fee, massert]
  · have order : gross >= fee := by simpa [IScalar.le_equiv] using less
    simp only [less, ite_false]
    by_cases zero : fee = 0#i128
    · have value : fee.val = 0 := by simp [zero]
      simp only [value, zero_mul, show ¬ (2^127 : Int) ≤ 0 by norm_num, ite_false]
      exact ⟨gross, cache, by simp [ops.withdraw.withhold_liquidation_fee, zero, massert],
        grossNonnegative⟩
    · have product : 0 ≤ fee.val * 10^(27 - cache.params.asset_decimals.val) := by positivity
      by_cases tooLarge : 2^127 ≤ fee.val * 10^(27 - cache.params.asset_decimals.val)
      · have digits : constants.shared.RAY_DECIMALS.val = 27 := by simp [constants.shared.RAY_DECIMALS]
        have rejected := rescale_up_overflow
          math.fp_core.rescale_half_up.closure.Insts.CoreOpsFunctionFnPairI128OptionI128I128
          env fee cache.params.asset_decimals constants.shared.RAY_DECIMALS env
          (by simpa only [digits] using decimals)
          (Or.inr (by simpa only [digits] using
            (show ¬ (-2^127 ≤ fee.val * 10^(27 - cache.params.asset_decimals.val) ∧
              fee.val * 10^(27 - cache.params.asset_decimals.val) < 2^127) by omega)))
        rw [ite_eq_left tooLarge]
        simp [ops.withdraw.withhold_liquidation_fee, zero, order, massert,
          market_cache.Cache.impl.params, math.fp.Ray.from_asset, math.fp_core.rescale_half_up, rejected]
      · simp only [tooLarge, ite_false]
        obtain ⟨scaled, rescaled, value⟩ := spec_imp_eq_ok
          (from_asset_spec env fee cache.params.asset_decimals decimals ⟨by omega, by omega⟩)
        obtain ⟨next, booked, _⟩ := spec_imp_eq_ok
          (add_protocol_revenue_spec cache scaled invariant.shares invariant.si_pos (by rw [value]; exact product))
        obtain ⟨net, sub, exactNet⟩ := scalar_sub_returns nonnegative (le_of_not_gt less)
        exact ⟨net, next, by simp [ops.withdraw.withhold_liquidation_fee, zero, order, massert,
          market_cache.Cache.impl.params, rescaled, booked, sub, lift, core.option.Option.unwrap_or_else], by omega⟩

private theorem withdrawal_of_admitted_market {env entry cache liquidation}
    (synced : ops.synced_market env entry.action.hub_asset = ok cache)
    (invariant : PoolInv cache) (ceiling : ValueCeil cache)
    (decimals : cache.params.asset_decimals.val < 27)
    (limit : 0 ≤ cache.params.max_utilization.val)
    (amountNonnegative : 0 ≤ entry.action.amount.val) (positionNonnegative : 0 ≤ entry.action.position.scaled_amount.val)
    (feeNonnegative : 0 ≤ entry.protocol_fee.val)
    (reconciled : cache.revenue.val + entry.action.position.scaled_amount.val ≤ cache.supplied.val) :
    ∃ gross : math.fp.Ray × I128,
      ops.withdraw.resolve_close_or_partial cache entry.action.amount entry.action.position.scaled_amount =
        ok (gross.1, gross.2) ∧
      (if liquidation = true ∧ entry.protocol_fee.val ≤ gross.2.val ∧
          2^127 ≤ entry.protocol_fee.val * 10^(27 - cache.params.asset_decimals.val) then
        ops.withdraw.accounting env liquidation entry = fail .panic
      else (∃ result, ops.withdraw.accounting env liquidation entry = ok result) ∨
        ops.withdraw.accounting env liquidation entry = fail .assertionFailure) := by
  obtain ⟨⟨⟩, feeOk⟩ := (require_nonneg_amount_iff env entry.protocol_fee).mpr feeNonnegative
  obtain ⟨⟨⟩, amountOk⟩ := (require_nonneg_amount_iff env entry.action.amount).mpr amountNonnegative
  obtain ⟨⟨⟩, positionOk⟩ := (require_nonneg_amount_iff env entry.action.position.scaled_amount).mpr positionNonnegative
  have leg : ops.load_leg env entry.action = ok (cache, entry.action.position.scaled_amount) := by
    simp [ops.load_leg, amountOk, positionOk, synced, ray_from_same]
  obtain ⟨burned, gross, resolved, bn, within, gn⟩ :=
    withdrawal_resolver invariant ceiling decimals amountNonnegative positionNonnegative reconciled
  obtain ⟨remain, after, burnedOk, afterInv, afterCeil, params⟩ :=
    withdrawal_burn (env := env) invariant ceiling bn within reconciled
  refine ⟨(burned, gross), resolved, ?_⟩
  have continueAfterFee (final : market_cache.Cache) (net : I128)
      (fee : ops.withdraw.withhold_liquidation_fee env after gross liquidation entry.protocol_fee = ok (net, final))
      (gate : (∃ afterDebit, ops.withdraw.gate_and_debit env final net
        (if liquidation then true else decide (entry.action.position.scaled_amount = 0#i128 ∧
          entry.action.amount = core.num.I128.MAX)) = ok afterDebit) ∨
        ops.withdraw.gate_and_debit env final net
        (if liquidation then true else decide (entry.action.position.scaled_amount = 0#i128 ∧
          entry.action.amount = core.num.I128.MAX)) = fail .assertionFailure) :
      (∃ result, ops.withdraw.accounting env liquidation entry = ok result) ∨
        ops.withdraw.accounting env liquidation entry = fail .assertionFailure := by
    rcases gate with ⟨debited, ran⟩ | ran
    · left
      cases liquidation <;> by_cases zero : entry.action.position.scaled_amount = 0#i128 <;>
        simp_all [ops.withdraw.accounting, math.fp.Ray.raw, commit_eq, position_mutation_eq]
    · right
      cases liquidation <;> by_cases zero : entry.action.position.scaled_amount = 0#i128 <;>
        simp_all [ops.withdraw.accounting, math.fp.Ray.raw]
  cases liquidation
  · simp only [Bool.false_eq_true, false_and, ite_false]
    apply continueAfterFee after gross (by simp [ops.withdraw.withhold_liquidation_fee, massert])
    exact post_burn_debit gn (fun _ => guard_outcome env after afterInv afterCeil (params ▸ limit))
  · have fee := withdrawal_fee_outcome (env := env) (gross := gross) afterInv (params ▸ decimals)
      feeNonnegative gn
    rw [params] at fee
    by_cases short : gross.val < entry.protocol_fee.val
    · simp [short, not_le_of_gt short] at fee ⊢
      exact Or.inr (by simp [ops.withdraw.accounting, feeOk, leg, resolved, burnedOk, fee])
    · have allowed := le_of_not_gt short
      by_cases overflow : 2^127 ≤ entry.protocol_fee.val * 10^(27 - cache.params.asset_decimals.val)
      · rw [ite_eq_right short, ite_eq_left overflow] at fee
        rw [ite_eq_left ⟨rfl, allowed, overflow⟩]
        simp [ops.withdraw.accounting, feeOk, leg, resolved, burnedOk, fee]
      · rw [ite_eq_right short, ite_eq_right overflow] at fee
        rw [ite_eq_right (fun h => overflow h.2.2)]
        obtain ⟨net, final, withheld, nonnegative⟩ := fee
        exact continueAfterFee final net withheld (post_burn_debit nonnegative (fun impossible => by cases impossible))

/-- After a valid market loads, the source classifies every checked
Withdrawal operation. On the reconciled domain the only arithmetic
rejection is a reached liquidation fee rescale above i128. -/
def withdrawArithmeticOutcome : Prop :=
  ∀ env (entry : types.pool.PoolWithdrawEntry) liquidation (initial : market_cache.Cache),
    market_cache.Cache.load env entry.action.hub_asset = ok initial →
    PoolInv initial → PoolAeneas.RatesProofs.ValidRateModel initial.params → ValueCeil initial →
    initial.params.asset_decimals.val ≤ 18 →
    0 ≤ entry.action.amount.val → 0 ≤ entry.action.position.scaled_amount.val →
    0 ≤ entry.protocol_fee.val →
    initial.revenue.val + entry.action.position.scaled_amount.val ≤ initial.supplied.val →
    ∃ (cache : market_cache.Cache) (burned : math.fp.Ray) (gross : I128),
      ops.synced_market env entry.action.hub_asset = ok cache ∧
      ops.withdraw.resolve_close_or_partial cache entry.action.amount entry.action.position.scaled_amount =
        ok (burned, gross) ∧
      (if liquidation = true ∧ entry.protocol_fee.val ≤ gross.val ∧
          2^127 ≤ entry.protocol_fee.val * 10^(27 - cache.params.asset_decimals.val) then
        ops.withdraw.accounting env liquidation entry = fail .panic
      else (∃ result, ops.withdraw.accounting env liquidation entry = ok result) ∨
        ops.withdraw.accounting env liquidation entry = fail .assertionFailure)

theorem withdraw_arithmetic_outcome : withdrawArithmeticOutcome := by
  intro env entry liquidation initial loaded invariant model ceiling decimals amount position fee reconciled
  obtain ⟨cache, synced, afterInv, _, params, _, _, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env _ initial loaded invariant model)
  have afterCeiling := spec_ok_eq (synced_market_keeps_ceiling env _ initial loaded invariant model ceiling) synced
  have afterDecimals : cache.params.asset_decimals.val < 27 := by rw [params]; omega
  have limit : 0 ≤ cache.params.max_utilization.val := by
    rw [params]
    exact (lt_of_lt_of_le (lt_trans model.mid_pos model.mid_lt_opt) model.opt_le_maxu).le
  have netSupply : cache.supplied.val - cache.revenue.val =
      initial.supplied.val - initial.revenue.val := by
    have ran : interest.global_sync env initial = ok cache := by
      simpa [ops.synced_market, loaded] using synced
    have accrued := spec_ok_eq (global_sync_spec env initial (AccrualDomain.of_poolInv invariant model)) ran
    rcases accrued with ⟨_, rfl⟩ | ⟨_, _, after, chunk, _, rfl⟩
    · rfl
    · obtain ⟨_, _, _, _, _, _, _, revenue, supply, _⟩ := chunk
      change after.supplied.val - after.revenue.val = _
      omega
  obtain ⟨⟨burned, gross⟩, resolved, outcome⟩ :=
    withdrawal_of_admitted_market synced afterInv afterCeiling afterDecimals limit amount position fee (by omega)
  exact ⟨cache, burned, gross, synced, resolved, outcome⟩

end SourceBranches.PoolWithdrawAndNetSettlementRange
