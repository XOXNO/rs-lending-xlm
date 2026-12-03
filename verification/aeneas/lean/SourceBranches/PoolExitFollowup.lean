import PoolAeneas.Proofs.RepayVertical
import PoolAeneas.Proofs.ValueCeiling

open Aeneas Aeneas.Std Result FixedPoint.Spec FixedPoint.HalfUpSpec
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolExitFollowup

/-- In the accounting component of a normal maximum-amount close, a zero
position produces zero gross and net payout, leaves the synchronized cache
unchanged, and bypasses exit utilization. Cash and supply-for-debt guards
still apply. -/
def withdrawEmptyMaximumClose : Prop :=
  ∀ env (entry : types.pool.PoolWithdrawEntry) cache,
    validation.require_nonneg_amount env entry.protocol_fee = ok () →
    ops.load_leg env entry.action = ok (cache, 0#i128) →
    entry.action.amount = core.num.I128.MAX →
    PoolInv cache → cache.params.asset_decimals.val ≤ 18 →
    ¬ (cache.supplied.val = 0 ∧ cache.borrowed.val ≠ 0) →
    ops.withdraw.accounting env false entry = ok {
      cache := cache
      mutation := {
        position := { scaled_amount := 0#i128 }, market_index := indexOf cache,
        actual_amount := 0#i128, asset_decimals := cache.params.asset_decimals }
      snapshot := snapOf cache
      net_transfer := 0#i128 }

theorem withdraw_empty_maximum_close : withdrawEmptyMaximumClose := by
  intro env entry cache fee loaded maximum invariant decimals debtBacked
  have zero : (0#i128 : I128).val = 0 := by simp
  have amountNonnegative : 0 ≤ entry.action.amount.val := by
    rw [maximum, i128_max_val]
    norm_num
  have rayValuation : IsHalfUp
      ((0#i128 : I128).val * cache.supply_index.val) (10^27) 0 := by
    norm_num [zero, IsHalfUp]
  obtain ⟨pair, resolved, branches⟩ := spec_imp_eq_ok
    (resolve_withdrawal_spec cache.env entry.action.amount (0#i128) cache.supply_index
      cache.params.asset_decimals (by omega) invariant.si_pos (by simp) amountNonnegative
      ⟨0, rayValuation, by norm_num⟩)
  have loanUnits : IsHalfUp 0 (10^(27 - cache.params.asset_decimals.val)) 0 := by
    simp [IsHalfUp]
  have floorZero : IsFloor ((0#i128 : I128).val * cache.supply_index.val)
      (10^27 * 10^(27 - cache.params.asset_decimals.val)) 0 := by
    simp [IsFloor, zero]
  obtain ⟨noBurn, noGross⟩ := (branches 0 0 0 rayValuation loanUnits floorZero).2.2.1
    amountNonnegative
  have resolveZero : ops.withdraw.resolve_close_or_partial cache entry.action.amount (0#i128) =
      ok (0#i128, 0#i128) := by
    have same : pair = (0#i128, 0#i128) :=
      Prod.ext noBurn (IScalar.eq_of_val_eq (noGross.trans zero.symm))
    simp [ops.withdraw.resolve_close_or_partial, market_cache.scale.Cache.resolve_withdrawal,
      resolved, same]
  have resolveMaximum : ops.withdraw.resolve_close_or_partial cache core.num.I128.MAX (0#i128) =
      ok (0#i128, 0#i128) := by
    simpa only [maximum] using resolveZero
  have subZero (e : aeneas_pool_shim.Env) (a : I128) (nonnegative : 0 ≤ a.val) :
      math.fp.Ray.checked_sub a e (0#i128) = ok a := by
    obtain ⟨r, computed, exactSub⟩ := spec_imp_eq_ok
      (ray_checked_sub_spec e a (0#i128) (by simp) (by simpa using nonnegative))
    have same : r = a := IScalar.eq_of_val_eq (by simpa using exactSub)
    rw [same] at computed
    exact computed
  have supplyNonnegative : 0 ≤ cache.supplied.val := invariant.shares.1.trans invariant.shares.2.1
  have burnZero : market_cache.shares.Cache.burn_supply cache (0#i128) = ok cache := by
    simp [market_cache.shares.Cache.burn_supply, subZero _ _ supplyNonnegative,
      market_cache.shares.Cache.require_revenue_backed, ray_le_eq, invariant.shares.2.1, massert]
  have zeroDiff := subZero env (0#i128) (by simp)
  obtain ⟨⟨⟩, reserves⟩ := (require_reserves_iff cache (0#i128)).2 (by simpa using invariant.cash)
  obtain ⟨⟨⟩, backed⟩ := (require_supply_for_debt_spec env cache).2 debtBacked
  obtain ⟨after, debited⟩ := (debit_cash_spec cache (0#i128)).1.2
    ⟨by simp, by simpa using invariant.cash⟩
  obtain ⟨cash, _, frame⟩ := (debit_cash_spec cache (0#i128)).2 after debited
  have cashUnchanged : after.cash = cache.cash := IScalar.eq_of_val_eq (by simpa using cash)
  have cacheUnchanged : after = cache := by rw [frame, cashUnchanged]
  simp [ops.withdraw.accounting, fee, loaded, maximum, resolveMaximum, math.fp.Ray.raw,
    ops.withdraw.burn_position, burnZero, zeroDiff, ops.withdraw.withhold_liquidation_fee,
    massert, ops.withdraw.gate_and_debit, reserves, backed, debited, cacheUnchanged, commit_eq,
    position_mutation_eq]

/-- Once withdrawal resolves the burn, a burn above market supply fails
the checked subtraction before the liquidation fee, cash debit or commit. -/
def withdrawCheckedShareUnderflow : Prop :=
  ∀ env liquidation (entry : types.pool.PoolWithdrawEntry) cache position burned gross,
    validation.require_nonneg_amount env entry.protocol_fee = ok () →
    ops.load_leg env entry.action = ok (cache, position) →
    ops.withdraw.resolve_close_or_partial cache entry.action.amount position = ok (burned, gross) →
    0 ≤ cache.supplied.val → cache.supplied.val < burned.val →
    ops.withdraw.accounting env liquidation entry = fail .assertionFailure

theorem withdraw_checked_share_underflow : withdrawCheckedShareUnderflow := by
  intro env liquidation entry cache position burned gross fee loaded resolved supply excess
  have failure : math.fp.Ray.checked_sub cache.supplied cache.env burned = fail .assertionFailure := by
    have burnNonnegative : 0 ≤ burned.val := by omega
    simp [math.fp.Ray.checked_sub, math.fp.checked_sub_nonneg, massert, gt_iff_lt,
      IScalar.lt_equiv, not_lt_of_ge supply, not_lt_of_ge burnNonnegative, excess]
  simp [ops.withdraw.accounting, fee, loaded, resolved, ops.withdraw.burn_position,
    market_cache.shares.Cache.burn_supply, failure]

/-- A reached repay cash credit rejects a signed overflow before the cache
commit. The hypotheses fix the successful arithmetic prefix and positive
repayment branch of the generated accounting function. -/
def repayCheckedCashOverflow : Prop :=
  ∀ env (action : types.pool.PoolAction) cache afterBurn position burned
    (overpayment net : I128) remaining,
    ops.load_leg env action = ok (cache, position) →
    market_cache.scale.Cache.resolve_repay cache action.amount position = ok (burned, overpayment) →
    I128.checked_sub action.amount overpayment = some net →
    0 < net.val → 0 < burned.val →
    math.fp.Ray.checked_sub position env burned = ok remaining →
    market_cache.shares.Cache.burn_debt cache burned = ok afterBurn →
    2^127 ≤ afterBurn.cash.val + net.val →
    ops.repay.accounting env action = fail .panic

theorem repay_checked_cash_overflow : repayCheckedCashOverflow := by
  intro env action cache afterBurn position burned overpayment net remaining
    loaded resolved subtracted netPositive burnPositive subPosition burnDebt overflow
  obtain ⟨⟨⟩, nonnegative⟩ := (require_nonneg_amount_iff afterBurn.env net).2 netPositive.le
  have addition : I128.checked_add afterBurn.cash net = none := by
    change core.num.checked_add_IScalar afterBurn.cash net = none
    have range := I128.checked_add_bv_spec afterBurn.cash net
    cases added : core.num.checked_add_IScalar afterBurn.cash net with
    | none => rfl
    | some result =>
      rw [added, I128.max_eq] at range
      have upper := range.2.1
      omega
  have credit : market_cache.cash.Cache.credit_cash afterBurn net = fail .panic := by
    simp [market_cache.cash.Cache.credit_cash, nonnegative, addition, lift,
      core.option.Option.unwrap_or_else,
      market_cache.cash.Cache.credit_cash.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]
  simp [ops.repay.accounting, loaded, resolved, lift, subtracted, core.option.Option.unwrap_or_else,
    math.fp.Ray.raw, massert, burnPositive, subPosition, burnDebt, credit]

/-- In the synchronized repayment domain, the only arithmetic rejection is
cash overflow. The booked payment is the lesser of the offer and the
ceiling-valued debt. The market value ceiling and position-to-market bound
give the intermediate valuation range, including for partial repayments. -/
def repayAccountingRange : Prop :=
  ∀ env (action : types.pool.PoolAction) cache,
    ops.synced_market env action.hub_asset = ok cache →
    PoolInv cache → ValueCeil cache → cache.params.asset_decimals.val ≤ 18 →
    0 ≤ action.amount.val → 0 ≤ action.position.scaled_amount.val →
    action.position.scaled_amount.val ≤ cache.borrowed.val →
    ∃ debt : Int,
      IsCeil (action.position.scaled_amount.val * cache.borrow_index.val)
        (10^27 * 10^(27 - cache.params.asset_decimals.val)) debt ∧
      let booked := min action.amount.val debt
      (cache.cash.val + booked < 2^127 →
        ∃ outcome, ops.repay.accounting env action = ok outcome ∧
          outcome.mutation.actual_amount.val = booked ∧ RepayAccountingSummary action cache outcome) ∧
      (2^127 ≤ cache.cash.val + booked → ops.repay.accounting env action = fail .panic)

theorem repay_accounting_range : repayAccountingRange := by
  intro env action cache synced invariant ceiling decimals offerNonnegative positionNonnegative
    positionInMarket
  have divisorPositive : (0 : Int) < 10^27 * 10^(27 - cache.params.asset_decimals.val) := by
    positivity
  obtain ⟨debt, debtValue⟩ := isCeil_exists
    (action.position.scaled_amount.val * cache.borrow_index.val) _ divisorPositive
  refine ⟨debt, debtValue, ?_⟩
  intro booked
  let position := action.position.scaled_amount
  have indexPositive := invariant.bi_pos
  have debtNonnegative : 0 ≤ debt := by
    have rawNonnegative : 0 ≤ action.position.scaled_amount.val * cache.borrow_index.val :=
      mul_nonneg positionNonnegative indexPositive.le
    unfold IsCeil at debtValue
    rw [ite_eq_left divisorPositive] at debtValue
    by_contra! negative
    have := mul_neg_of_neg_of_pos negative divisorPositive
    omega
  obtain ⟨rayDebt, rayValue, rayFits⟩ :=
    ceiling.2.fits_ceil indexPositive.le positionInMarket
  have rayNonnegative : 0 ≤ rayDebt := by
    unfold IsCeil at rayValue
    rw [ite_eq_left (by norm_num)] at rayValue
    have := mul_nonneg positionNonnegative indexPositive.le
    nlinarith only [rayValue.1, this]
  obtain ⟨⟨⟩, offerOk⟩ := (require_nonneg_amount_iff env action.amount).2 offerNonnegative
  obtain ⟨⟨⟩, positionOk⟩ :=
    (require_nonneg_amount_iff env action.position.scaled_amount).2 positionNonnegative
  have loaded : ops.load_leg env action = ok (cache, position) := by
    simp [ops.load_leg, offerOk, positionOk, synced, ray_from_same, position]
  obtain ⟨⟨burned, refund⟩, resolved, resolver⟩ := spec_imp_eq_ok
    (resolve_repay_spec cache.env action.amount position cache.borrow_index cache.params.asset_decimals
      (by omega) indexPositive positionNonnegative offerNonnegative
      ⟨rayDebt, rayValue, by omega, rayFits⟩)
  have resolved' : market_cache.scale.Cache.resolve_repay cache action.amount position =
      ok (burned, refund) := resolved
  obtain ⟨full, partialRepayment⟩ := resolver debt debtValue
  have bookedNonnegative : 0 ≤ booked := le_min offerNonnegative debtNonnegative
  have bookedAtMostOffer : booked ≤ action.amount.val := min_le_left _ _
  have amounts : refund.val = action.amount.val - booked ∧
      0 ≤ burned.val ∧ burned.val ≤ position.val ∧ (0 < booked → 0 < burned.val) := by
    by_cases closes : debt ≤ action.amount.val
    · obtain ⟨burnFull, refundFull, _⟩ := full closes
      change burned = position at burnFull
      have bookedDebt : booked = debt := min_eq_right closes
      rw [burnFull, bookedDebt]
      refine ⟨refundFull, positionNonnegative, le_rfl, ?_⟩
      intro debtPositive
      by_contra! positionZero
      change action.position.scaled_amount.val ≤ 0 at positionZero
      have zero : action.position.scaled_amount.val = 0 := by omega
      rw [zero, zero_mul] at debtValue
      have zeroCeil : IsCeil 0 (10^27 * 10^(27 - cache.params.asset_decimals.val)) 0 := by
        simp [IsCeil]
      have := IsCeil.unique (by positivity) debtValue zeroCeil
      omega
    · have offeredBelow : action.amount.val < debt := by omega
      obtain ⟨noRefund, floor, nonnegative, smaller⟩ := partialRepayment offeredBelow
      change refund.val = 0 at noRefund
      have bookedOffer : booked = action.amount.val := min_eq_left offeredBelow.le
      rw [bookedOffer]
      refine ⟨by omega, nonnegative, smaller.le, fun positive => ?_⟩
      exact SupplyAdmission.positive_receipt_has_positive_share_floor action.amount
        cache.params.asset_decimals cache.borrow_index burned.val positive decimals
        indexPositive invariant.bi_hi floor
  obtain ⟨refundValue, burnNonnegative, burnAtMostPosition, burnPositive⟩ := amounts
  have offerBounds := i128_bounds action.amount
  obtain ⟨net, subtracted, netValue⟩ :
      ∃ net, I128.checked_sub action.amount refund = some net ∧ net.val = booked := by
    have checked := I128.checked_sub_bv_spec action.amount refund
    cases reduced : core.num.checked_sub_IScalar action.amount refund with
    | none =>
      rw [reduced, I128.min_eq, I128.max_eq] at checked
      exfalso
      exact checked ⟨by omega, by omega⟩
    | some net =>
      rw [reduced] at checked
      exact ⟨net, reduced, by have := checked.2.2.1; omega⟩
  obtain ⟨remaining, subPosition, _⟩ := spec_imp_eq_ok
    (ray_checked_sub_spec env position burned burnNonnegative burnAtMostPosition)
  obtain ⟨totalDebt, subDebt, _⟩ := spec_imp_eq_ok
    (ray_checked_sub_spec cache.env cache.borrowed burned burnNonnegative
      (burnAtMostPosition.trans positionInMarket))
  let afterBurn : market_cache.Cache := { cache with borrowed := totalDebt }
  have burnDebt : market_cache.shares.Cache.burn_debt cache burned = ok afterBurn := by
    simp [market_cache.shares.Cache.burn_debt, subDebt, afterBurn]
  constructor
  · intro cashFits
    obtain ⟨committed, credit⟩ := (credit_cash_spec afterBurn net).1.2
      ⟨by omega, by change cache.cash.val + net.val < _; omega⟩
    have check : (if net = 0#i128 then ok () else
        (do let raw ← math.fp.Ray.raw burned; massert (0 < raw.val))) = ok () := by
      by_cases zero : net = 0#i128
      · simp [zero]
      · have positive : 0 < booked := by
          by_contra! notPositive
          exact zero (IScalar.eq_of_val_eq (by simp; omega))
        simp [zero, math.fp.Ray.raw, massert, burnPositive positive]
    let outcome : ops.repay.RepayOutcome := {
      cache := committed
      mutation := {
        position := { scaled_amount := remaining }
        market_index := indexOf committed
        actual_amount := net
        asset_decimals := committed.params.asset_decimals }
      snapshot := snapOf committed
      overpayment := refund }
    have returned : ops.repay.accounting env action = ok outcome := by
      simp [ops.repay.accounting, loaded, resolved', lift, subtracted, core.option.Option.unwrap_or_else,
        check, subPosition, burnDebt, credit, commit_eq, position_mutation_eq, outcome]
    exact ⟨outcome, returned, netValue,
      repay_accounting_summary_nofit env action cache synced invariant decimals outcome returned⟩
  · intro cashOverflow
    have cashBound := i128_bounds cache.cash
    have positive : 0 < booked := by omega
    exact repay_checked_cash_overflow env action cache afterBurn position burned refund net
      remaining loaded resolved' subtracted (by omega) (burnPositive positive) subPosition burnDebt
      (by change 2^127 ≤ cache.cash.val + net.val; omega)

end SourceBranches.PoolExitFollowup
