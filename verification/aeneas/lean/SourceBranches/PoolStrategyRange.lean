import SourceBranches.PoolBorrowRange
import SourceBranches.StrategySeize
import PoolAeneas.Proofs.SupplyBatch

open Aeneas Aeneas.Std Result
open pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolStrategyRange

set_option maxRecDepth 20000
set_option maxHeartbeats 1000000

private theorem panic_through_bind {α β : Type} (step : Result α) (rest : α → Result β)
    (safe : ∀ value, step = ok value → rest value ≠ fail .panic) :
    (step >>= rest) = fail .panic ↔ step = fail .panic := by
  cases step
  case ret value => simpa using safe value rfl
  case div => simp
  case vis effect continuation =>
    constructor
    · intro failed
      simp only [bind_tc_vis, Result.fail_eq_vis] at failed
      have same := Result.vis.injEq failed
      subst effect
      rw [Result.fail_eq_vis]
      congr
      funext empty
      exact empty.elim
    · intro failed
      rw [failed]
      simp

private theorem fee_result (env : Env) (market : market_cache.Cache) (amount : I128)
    (charge : Bool) (nonnegative : 0 ≤ amount.val) (rate : market.params.flashloan_fee.val ≤ 10000) :
    (∃ fee, ops.strategy.compute_fee env market amount charge = ok fee) ∨
      ops.strategy.compute_fee env market amount charge = fail .assertionFailure := by
  cases charge
  · exact Or.inl ⟨0#i128, rfl⟩
  · let bps := market.params.flashloan_fee
    change bps.val ≤ 10000 at rate
    have cast : ∃ k, I128.Insts.CoreConvertFromU32.from bps = ok k ∧ k.val = bps.val := by
      unfold I128.Insts.CoreConvertFromU32.from IScalar.tryMk
      generalize valueEq : (bps.val : Int) = value
      have lower : (0 : Int) ≤ value := by rw [← valueEq]; positivity
      have upper : value ≤ 10000 := by rw [← valueEq]; omega
      have castSpec := IScalar.tryMkOpt_eq .I128 value
      cases chosen : IScalar.tryMkOpt .I128 value with
      | none =>
        rw [chosen] at castSpec
        simp only [IScalar.inBounds, IScalarTy.numBits] at castSpec
        exfalso
        exact castSpec ⟨by omega, by omega⟩
      | some k =>
        rw [chosen] at castSpec
        exact ⟨k, rfl, castSpec.1⟩
    obtain ⟨k, converted, value⟩ := cast
    change I128.Insts.CoreConvertFromU32.from market.params.flashloan_fee = ok k at converted
    obtain ⟨fee, computed, _⟩ := spec_imp_eq_ok
      (flash_loan_fee_on_spec env k amount (by rw [value]; omega) (by rw [value]; omega) nonnegative)
    by_cases within : fee.val ≤ amount.val
    · exact Or.inl ⟨fee, by simp [ops.strategy.compute_fee, market_cache.Cache.impl.params,
        converted, bps_from_same, computed, massert, within]⟩
    · exact Or.inr (by simp [ops.strategy.compute_fee, market_cache.Cache.impl.params,
        converted, bps_from_same, computed, massert, within])

private theorem net_after_fee (amount fee : I128) (nonnegative : 0 ≤ fee.val)
    (within : fee.val ≤ amount.val) :
    ∃ net, I128.checked_sub amount fee = some net ∧ net.val = amount.val - fee.val := by
  have fits := I128.checked_sub_bv_spec amount fee
  have amountBounds := i128_bounds amount
  change ∃ net, core.num.checked_sub_IScalar amount fee = some net ∧ _
  cases chosen : core.num.checked_sub_IScalar amount fee with
  | none =>
    rw [chosen] at fits
    simp only [I128.min_eq, I128.max_eq] at fits
    exact (fits ⟨by omega, by omega⟩).elim
  | some net =>
    rw [chosen] at fits
    exact ⟨net, rfl, fits.2.2.1⟩

private theorem mint_preserves_market {env} {action : types.pool.PoolAction} {cache debt position}
    (valid : PoolInv cache) (decimals : cache.params.asset_decimals.val ≤ 18)
    (minted : ops.borrow.mint_debt env cache action.position.scaled_amount action.amount =
      ok (debt, position)) :
    action.amount.val ≤ cache.cash.val ∧
      action.amount.val * 10^(27 - cache.params.asset_decimals.val) < 2^127 ∧
      SharesInv debt ∧ debt = { cache with borrowed := debt.borrowed } := by
  have fits := mint_debt_success_amount_fits env cache action.position.scaled_amount action.amount
    (by omega) debt position minted
  obtain ⟨_, reserves, _, _, _, _, _, _, shares, _, frame, _⟩ :=
    mint_debt_ok env cache action.position.scaled_amount action.amount valid decimals fits debt position minted
  exact ⟨reserves, fits, shares, frame⟩

private def strategyAfterMint (env : Env) (debt : market_cache.Cache) (position : math.fp.Ray)
    (amount fee : I128) : Result ops.strategy.StrategyOutcome := do
  let feeRay ← math.fp.Ray.from_asset env fee debt.params.asset_decimals
  let booked ← interest.add_protocol_revenue debt feeRay
  guards.require_within_entry_ceiling env booked
  let net ← core.option.Option.unwrap_or_else
    ops.strategy.accounting.closure.Insts.CoreOpsFunctionFnOnceTupleI128 (I128.checked_sub amount fee) env
  let after ← market_cache.cash.Cache.debit_cash booked net
  let _ ← market_cache.Cache.commit after
  let mutation ← market_cache.report.Cache.strategy_mutation after position amount net
  ok ⟨after, mutation, fee⟩

private theorem strategy_after_mint_cannot_panic {env} {action : types.pool.PoolAction}
    {cache debt position fee}
    (valid : PoolInv cache) (decimals : cache.params.asset_decimals.val ≤ 18)
    (minted : ops.borrow.mint_debt env cache action.position.scaled_amount action.amount =
      ok (debt, position)) (feeNonnegative : 0 ≤ fee.val) (feeWithin : fee.val ≤ action.amount.val) :
    strategyAfterMint env debt position action.amount fee ≠ fail .panic := by
  obtain ⟨reserves, amountFits, shares, debtFrame⟩ := mint_preserves_market valid decimals minted
  have sameDecimals : debt.params.asset_decimals = cache.params.asset_decimals := by rw [debtFrame]
  have factor : 0 ≤ (10 : Int)^(27 - cache.params.asset_decimals.val) := by positivity
  have scaledWithin : fee.val * 10^(27 - cache.params.asset_decimals.val) ≤
      action.amount.val * 10^(27 - cache.params.asset_decimals.val) :=
    mul_le_mul_of_nonneg_right feeWithin factor
  have scaledNonnegative := mul_nonneg feeNonnegative factor
  obtain ⟨feeRay, rescaled, feeValue⟩ := spec_imp_eq_ok
    (from_asset_spec env fee cache.params.asset_decimals (by omega) ⟨by omega, by omega⟩)
  have supplyIndex : 0 < debt.supply_index.val := by rw [debtFrame]; exact valid.si_pos
  have feeRayNonnegative : 0 ≤ feeRay.val := by rwa [feeValue]
  obtain ⟨booked, mintedFee, bookedShares, zeroFee, positiveFee⟩ :=
    spec_imp_eq_ok (add_protocol_revenue_spec debt feeRay shares supplyIndex feeRayNonnegative)
  have bookedFrame : booked = { debt with revenue := booked.revenue, supplied := booked.supplied } := by
    by_cases zero : feeRay.val = 0
    · rw [zeroFee zero]
    · exact (positiveFee zero).choose_spec.2.2.2.2
  have bookedSupply : 0 ≤ booked.supplied.val := bookedShares.1.trans bookedShares.2.1
  have bookedSupplyIndex : 0 ≤ booked.supply_index.val := by rw [bookedFrame]; exact supplyIndex.le
  have bookedBorrowIndex : 0 ≤ booked.borrow_index.val := by rw [bookedFrame, debtFrame]; exact valid.bi_pos.le
  have ceiling := require_within_entry_ceiling_outcome env booked bookedSupply bookedSupplyIndex
    bookedShares.2.2 bookedBorrowIndex
  by_cases withinCeiling : EntryFits booked.supplied.val booked.supply_index.val ∧
      EntryFits booked.borrowed.val booked.borrow_index.val
  · obtain ⟨net, subtracted, netValue⟩ := net_after_fee action.amount fee feeNonnegative feeWithin
    have netReserves : net.val ≤ booked.cash.val := by
      rw [netValue, bookedFrame, debtFrame]
      change action.amount.val - fee.val ≤ cache.cash.val
      omega
    obtain ⟨after, debited⟩ := (debit_cash_spec booked net).1.mpr ⟨by omega, netReserves⟩
    simp [strategyAfterMint, sameDecimals, rescaled, mintedFee, ceiling, withinCeiling, massert,
      subtracted, core.option.Option.unwrap_or_else, debited, commit_eq, strategy_mutation_eq]
  · simp [strategyAfterMint, sameDecimals, rescaled, mintedFee, ceiling, withinCeiling, massert]

private theorem borrow_panic_iff_mint_panic {env} {action : types.pool.PoolAction} {cache}
    (synced : ops.synced_market env action.hub_asset = ok cache)
    (valid : PoolInv cache) (decimals : cache.params.asset_decimals.val ≤ 18)
    (amount : 0 ≤ action.amount.val) (held : 0 ≤ action.position.scaled_amount.val) :
    ops.borrow.accounting env ⟨action⟩ = fail .panic ↔
      ops.borrow.mint_debt env cache action.position.scaled_amount action.amount = fail .panic := by
  have loaded : ops.load_leg env action = ok (cache, action.position.scaled_amount) := by
    simp [ops.load_leg, validation.require_nonneg_amount, IScalar.le_equiv, amount, held,
      massert, synced, ray_from_same]
  simp only [ops.borrow.accounting, loaded, bind_ok]
  apply panic_through_bind
  rintro ⟨debt, position⟩ minted
  obtain ⟨reserves, _, _, frame⟩ := mint_preserves_market valid decimals minted
  have available : action.amount.val ≤ debt.cash.val := by rw [frame]; exact reserves
  obtain ⟨after, debited⟩ := (debit_cash_spec debt action.amount).1.mpr ⟨amount, available⟩
  simp [debited, commit_eq, position_mutation_eq]

private theorem strategy_panic_iff_mint_panic {env action charge cache fee}
    (reached : StrategySeize.StrategyMintPrefix env action charge cache fee)
    (valid : PoolInv cache) (params : ParamsOk cache) :
    ops.strategy.accounting env action charge = fail .panic ↔
      ops.borrow.mint_debt env cache action.position.scaled_amount action.amount = fail .panic := by
  obtain ⟨amount, held, renewed, computed⟩ := reached
  have rate : cache.params.flashloan_fee.val ≤ 10000 := by have := params.2; omega
  obtain ⟨feeNonnegative, feeWithin, _⟩ := compute_fee_ok env cache action.amount charge
    amount rate fee computed
  have amountGuard : validation.require_nonneg_amount env action.amount = ok () := by
    simp [validation.require_nonneg_amount, amount, massert]
  have heldGuard : validation.require_nonneg_amount env action.position.scaled_amount = ok () := by
    simp [validation.require_nonneg_amount, held, massert]
  simp only [ops.strategy.accounting, amountGuard, heldGuard, bind_ok, renewed, computed, ray_from_same]
  apply panic_through_bind
  rintro ⟨debt, position⟩ minted
  simp only [market_cache.Cache.impl.params, bind_ok, lift]
  exact strategy_after_mint_cannot_panic valid params.1 minted feeNonnegative feeWithin

/-- Every checked strategy arithmetic panic is a reached shared debt-mint
overflow after fee admission. The fee conversion, booking and payout
accounting cannot add an arithmetic failure once the mint succeeds. -/
def strategyCheckedMath : Prop :=
  ∀ env (action : types.pool.PoolAction) charge initial,
    market_cache.Cache.load env action.hub_asset = ok initial →
    PoolInv initial →
    PoolAeneas.RatesProofs.ValidRateModel initial.params →
    ValueCeil initial → ParamsOk initial →
    (ops.strategy.accounting env action charge = fail .panic ↔
      ∃ cache fee, StrategySeize.StrategyMintPrefix env action charge cache fee ∧
        PoolBorrowRange.ReachedBorrowOverflow env ⟨action⟩)

theorem strategy_checked_math : strategyCheckedMath := by
  intro env action charge initial loaded inv model bounds params
  obtain ⟨cache, synced, valid, _, sameParams, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env action.hub_asset initial loaded inv model)
  have cachedParams : ParamsOk cache := by unfold ParamsOk at *; rwa [sameParams]
  have renewed : ops.renewed_market env action.hub_asset = ok cache := by
    simp [ops.renewed_market, renew_instance_eq, synced]
  have borrowPanic := PoolBorrowRange.borrow_checked_math env ⟨action⟩ initial loaded inv model bounds params.1
  constructor
  · intro failed
    have amount : 0 ≤ action.amount.val := by
      by_contra invalid
      simp [ops.strategy.accounting, validation.require_nonneg_amount, IScalar.le_equiv, invalid, massert] at failed
    have held : 0 ≤ action.position.scaled_amount.val := by
      by_contra invalid
      simp [ops.strategy.accounting, validation.require_nonneg_amount, IScalar.le_equiv, amount, invalid, massert] at failed
    have rate : cache.params.flashloan_fee.val ≤ 10000 := by have := cachedParams.2; omega
    rcases fee_result env cache action.amount charge amount rate with ⟨fee, computed⟩ | rejected
    · have reached : StrategySeize.StrategyMintPrefix env action charge cache fee :=
        ⟨amount, held, renewed, computed⟩
      exact ⟨cache, fee, reached, borrowPanic.mp
        ((borrow_panic_iff_mint_panic synced valid cachedParams.1 amount held).mpr
          ((strategy_panic_iff_mint_panic reached valid cachedParams).mp failed))⟩
    · simp [ops.strategy.accounting, validation.require_nonneg_amount, IScalar.le_equiv, amount, held,
        massert, renewed, rejected] at failed
  · rintro ⟨reachedCache, fee, reached, overflow⟩
    have same := ok.injEq.mp (reached.2.2.1.symm.trans renewed)
    subst reachedCache
    exact (strategy_panic_iff_mint_panic reached valid cachedParams).mpr
      ((borrow_panic_iff_mint_panic synced valid cachedParams.1 reached.1 reached.2.1).mp
        (borrowPanic.mpr overflow))

end SourceBranches.PoolStrategyRange
