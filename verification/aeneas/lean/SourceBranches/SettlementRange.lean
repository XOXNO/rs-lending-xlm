import PoolAeneas.Proofs.ValueCeiling
import SourceBranches.NetSettlement
import SourceBranches.MarketLoad

open Aeneas Aeneas.Std Result pool_aeneas PoolAeneas.Proofs
open FixedPoint.Spec FixedPoint.HalfUpSpec

namespace SourceBranches.SettlementRange

/-- For admitted storage adapter reads, loading either returns the typed
cache, stops at a missing row, or rejects the checked timestamp conversion.
The loader has no fixed-point division. -/
theorem settlement_market_load_outcome
    {env key}
    (params : (∃ row, storage.read_params env key = ok row) ∨
      storage.read_params env key = fail .panic)
    (state : (∃ row, storage.read_state env key = ok row) ∨
      storage.read_state env key = fail .panic) :
    (∃ cache, market_cache.Cache.load env key = ok cache) ∨
      market_cache.Cache.load env key = fail .panic ∨
      (2^64 ≤ env.timestampSeconds.val * 1000 ∧ market_cache.Cache.load env key = fail .integerOverflow) := by
  rcases params with ⟨rawParams, paramsRead⟩ | missing
  swap
  · exact Or.inr (Or.inl (MarketLoad.params_failure env key .panic missing))
  rcases state with ⟨rawState, stateRead⟩ | missing
  swap
  · exact Or.inr (Or.inl (MarketLoad.state_failure env key rawParams .panic paramsRead missing))
  have loadedState : ∃ state, types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from rawState = ok state := by
    simp [types.pool.PoolState.Insts.CoreConvertFromShared0PoolStateRaw.from, ray_from_same]
  have reserveDecoded : ∃ reserve, I128.Insts.CoreConvertFromU32.from rawParams.reserve_factor = ok reserve := by
    simp only [I128.Insts.CoreConvertFromU32.from, IScalar.tryMk]
    have bounded := U32.lt_succ_max rawParams.reserve_factor
    generalize castValue : (rawParams.reserve_factor.val : Int) = value
    have accepted := IScalar.tryMkOpt_eq .I128 value
    cases selected : IScalar.tryMkOpt .I128 value with
    | none =>
      rw [selected] at accepted
      exfalso
      apply accepted
      simp only [IScalar.inBounds, IScalarTy.numBits]
      omega
    | some reserve => exact ⟨reserve, rfl⟩
  obtain ⟨reserve, reserveDecoded⟩ := reserveDecoded
  have loadedParams : ∃ params, types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from rawParams =
      ok params := by
    simp [types.pool.MarketParams.Insts.CoreConvertFromShared0MarketParamsRaw.from, ray_from_same,
      reserveDecoded, bps_from_same, aeneas_pool_shim.Address.Insts.CoreCloneClone.clone]
  obtain ⟨state, decodedState⟩ := loadedState
  obtain ⟨params, decodedParams⟩ := loadedParams
  by_cases overflow : 2^64 ≤ env.timestampSeconds.val * 1000
  · exact Or.inr (Or.inr ⟨overflow, MarketLoad.timestamp_overflow env key rawParams rawState state params
      paramsRead stateRead decodedState decodedParams overflow⟩)
  · change ¬ 18446744073709551616 ≤ env.timestampSeconds.val * 1000 at overflow
    have readTime : ∃ observed, time.now_ms env = ok observed := by
      change ∃ time, UScalar.mul env.timestampSeconds (1000#u64) = ok time
      simp [UScalar.mul, UScalar.tryMk, UScalar.tryMkOpt, lt_of_not_ge overflow, Result.ofOption]
    obtain ⟨time, readTime⟩ := readTime
    left
    simp [market_cache.Cache.load, paramsRead, stateRead, storage.renew_market, decodedState,
      decodedParams, readTime, aeneas_pool_shim.Env.Insts.CoreCloneClone.clone,
      types.pool.HubAssetKey.Insts.CoreCloneClone.clone, aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, lift]

/-- After a successful load, the same generated market sync establishes the
invariants and representable market values used by both settlement legs.
Accrued revenue increases total supply and its revenue portion equally. -/
private theorem synced_exit_range {env key initial}
    (loaded : market_cache.Cache.load env key = ok initial)
    (invariant : PoolInv initial) (parameters : PoolAeneas.RatesProofs.ValidRateModel initial.params)
    (ceiling : ValueCeil initial) :
    ∃ cache, ops.synced_market env key = ok cache ∧ PoolInv cache ∧ ValueCeil cache ∧
      cache.params = initial.params ∧ cache.borrowed = initial.borrowed ∧
      cache.supplied.val - cache.revenue.val = initial.supplied.val - initial.revenue.val := by
  obtain ⟨cache, synced, preserved⟩ :=
    spec_imp_eq_ok (synced_market_spec env key initial loaded invariant parameters)
  have bound := spec_ok_eq (synced_market_keeps_ceiling env key initial loaded invariant parameters ceiling) synced
  refine ⟨cache, synced, preserved.1, bound, preserved.2.2.1, ?_⟩
  have ran : interest.global_sync env initial = ok cache := by
    simpa [ops.synced_market, loaded] using synced
  have accrued := spec_ok_eq (global_sync_spec env initial (AccrualDomain.of_poolInv invariant parameters)) ran
  rcases accrued with ⟨_, rfl⟩ | ⟨_, _, after, chunk, _, rfl⟩
  · exact ⟨rfl, rfl⟩
  · obtain ⟨_, _, _, _, _, added, _, revenue, supply, frame⟩ := chunk
    constructor
    · change after.borrowed = initial.borrowed
      rw [frame]
    · change after.supplied.val - after.revenue.val = _
      omega

private theorem coversRevenue {cache : market_cache.Cache}
    (covered : cache.revenue.val ≤ cache.supplied.val) :
    market_cache.shares.Cache.require_revenue_backed cache = ok () := by
  simp [market_cache.shares.Cache.require_revenue_backed, ray_le_eq, covered, massert]

private theorem ceil_nonnegative {numerator denominator rounded : Int}
    (value : 0 ≤ numerator) (divisor : 0 < denominator)
    (roundedUp : IsCeil numerator denominator rounded) : 0 ≤ rounded := by
  unfold IsCeil at roundedUp
  rw [ite_eq_left divisor] at roundedUp
  by_contra negative
  have product := mul_neg_of_neg_of_pos (lt_of_not_ge negative) divisor
  omega

/-- Every arithmetic operation in a reconciled seize returns. On the debt
branch the zero supplied value exits before the pro-rata division, and the
value ceiling bounds both preceding valuations. On the deposit branch the
seized shares fit below the supply total after adding the existing revenue. -/
def seizeArithmeticInRange : Prop :=
  ∀ env (entry : types.pool.PoolSeizeEntry) initial,
    market_cache.Cache.load env entry.hub_asset = ok initial →
    PoolInv initial → PoolAeneas.RatesProofs.ValidRateModel initial.params → ValueCeil initial →
    0 ≤ entry.position.scaled_amount.val →
    (entry.side = .Borrow → entry.position.scaled_amount.val ≤ initial.borrowed.val) →
    (entry.side = .Deposit → initial.revenue.val + entry.position.scaled_amount.val ≤ initial.supplied.val) →
    ∃ snapshot, ops.seize.apply env entry = ok snapshot

theorem seize_arithmetic_in_range : seizeArithmeticInRange := by
  intro env entry initial loaded initialInvariant parameters initialCeiling position initialDebt initialSupply
  obtain ⟨cache, synced, invariant, ceiling, _, debtSame, netSupplySame⟩ :=
    synced_exit_range loaded initialInvariant parameters initialCeiling
  have debtBound : entry.side = .Borrow → entry.position.scaled_amount.val ≤ cache.borrowed.val := by
    simpa [debtSame] using initialDebt
  have supplyBound : entry.side = .Deposit →
      cache.revenue.val + entry.position.scaled_amount.val ≤ cache.supplied.val := by
    intro side
    have := initialSupply side
    omega
  unfold ops.seize.apply
  have admitted : validation.require_nonneg_amount env entry.position.scaled_amount = ok () := by
    simp [validation.require_nonneg_amount, IScalar.le_equiv, position, massert]
  simp only [admitted, synced, bind_ok, ray_from_same]
  cases side : entry.side with
  | Deposit =>
    have below := supplyBound side
    have nonnegativeRevenue := invariant.shares.1
    have supplyBounds := i128_bounds cache.supplied
    obtain ⟨revenue, added, value⟩ := spec_imp_eq_ok (ray_checked_add_spec cache.env cache.revenue
      entry.position.scaled_amount (by omega) (by omega))
    have backed : revenue.val ≤ cache.supplied.val := by omega
    unfold market_cache.shares.Cache.absorb_supply_as_revenue
    simp [added, coversRevenue (cache := { cache with revenue := revenue }) backed, commit_eq]
  | Borrow =>
    have below := debtBound side
    obtain ⟨q, ceil, fits⟩ := ceiling.2.fits_ceil invariant.bi_pos.le below
    have nonnegativeCeil := ceil_nonnegative (mul_nonneg position invariant.bi_pos.le) (by norm_num) ceil
    obtain ⟨badDebt, unscaled, exactDebt⟩ := spec_imp_eq_ok (ray_mul_ceil_spec cache.env
      entry.position.scaled_amount cache.borrow_index ⟨q, ceil, by omega, fits⟩)
    have nonnegativeDebt := ceil_nonnegative (mul_nonneg position invariant.bi_pos.le) (by norm_num) exactDebt
    obtain ⟨V, halfUp, valueFits⟩ := ceiling.1.fits_half_up invariant.si_pos.le (le_refl _)
    obtain ⟨socialized, changed, frame, _, _⟩ := spec_imp_eq_ok
      (apply_bad_debt_spec cache badDebt V (invariant.shares.1.trans invariant.shares.2.1)
        invariant.si_pos nonnegativeDebt halfUp valueFits)
    have debtUnchanged : socialized.borrowed = cache.borrowed := by rw [frame]
    obtain ⟨_, subtracted, _⟩ := spec_imp_eq_ok
      (ray_checked_sub_spec socialized.env socialized.borrowed entry.position.scaled_amount
        position (by simpa only [debtUnchanged] using below))
    simp [market_cache.scale.Cache.unscale_borrow_ceil_ray, unscaled, changed,
      market_cache.shares.Cache.burn_debt, subtracted, commit_eq]

/-- For balances reconciled with the synced market, valuation, directed
rounding, both burns and residual calculations have no arithmetic error.
Zero-share burns and insolvency are the remaining accounting rejections. -/
def netSettleArithmeticInRange : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry) (initial : market_cache.Cache),
    market_cache.Cache.load env entry.hub_asset = ok initial →
    PoolInv initial → PoolAeneas.RatesProofs.ValidRateModel initial.params → ValueCeil initial →
    initial.params.asset_decimals.val ≤ 18 →
    0 ≤ entry.amount.val → 0 ≤ entry.supply_position.scaled_amount.val →
    0 ≤ entry.debt_position.scaled_amount.val →
    initial.revenue.val + entry.supply_position.scaled_amount.val ≤ initial.supplied.val →
    entry.debt_position.scaled_amount.val ≤ initial.borrowed.val →
    ∃ (cache : market_cache.Cache) (supplyBurn debtBurn : math.fp.Ray) (gross : I128),
      ops.synced_market env entry.hub_asset = ok cache ∧
      market_cache.scale.Cache.resolve_net_settle cache entry.amount
        entry.supply_position.scaled_amount entry.debt_position.scaled_amount =
          ok (supplyBurn, debtBurn, gross) ∧
      (if gross.val ≠ 0 ∧ (supplyBurn.val = 0 ∨ debtBurn.val = 0) then
        ops.net_settle.apply env entry = fail .assertionFailure
      else if cache.supplied.val - supplyBurn.val = 0 ∧ cache.borrowed.val - debtBurn.val ≠ 0 then
        ops.net_settle.apply env entry = fail .assertionFailure
      else ∃ returned, ops.net_settle.apply env entry = ok returned)

theorem net_settle_arithmetic_in_range : netSettleArithmeticInRange := by
  intro env entry initial loaded initialInvariant parameters initialCeiling initialDecimals
    amount supply debt initialSupply initialDebt
  obtain ⟨cache, synced, invariant, ceiling, sameParams, debtSame, netSupplySame⟩ :=
    synced_exit_range loaded initialInvariant parameters initialCeiling
  have decimals : cache.params.asset_decimals.val ≤ 18 := by simpa [sameParams] using initialDecimals
  have supplyBound : cache.revenue.val + entry.supply_position.scaled_amount.val ≤ cache.supplied.val := by
    omega
  have debtBound : entry.debt_position.scaled_amount.val ≤ cache.borrowed.val := by
    simpa [debtSame] using initialDebt
  have supplyIndex := invariant.si_pos
  have borrowIndex := invariant.bi_pos
  have nonnegativeRevenue := invariant.shares.1
  obtain ⟨floorRaw, floorRay, floorFits⟩ :=
    ceiling.1.fits_floor supplyIndex.le (show entry.supply_position.scaled_amount.val ≤ _ by omega)
  obtain ⟨ceilRaw, ceilRay, ceilFits⟩ := ceiling.2.fits_ceil borrowIndex.le debtBound
  have floorNonnegative := IsFloor.nonneg (by norm_num) (mul_nonneg supply supplyIndex.le) floorRay
  have ceilNonnegative := ceil_nonnegative (mul_nonneg debt borrowIndex.le) (by norm_num) ceilRay
  obtain ⟨⟨supplyBurn, debtBurn, gross⟩, resolver, result⟩ := spec_imp_eq_ok
    (resolve_net_settle_spec cache.env entry.amount entry.supply_position.scaled_amount
      entry.debt_position.scaled_amount cache.supply_index cache.borrow_index cache.params.asset_decimals
      (by omega) supplyIndex borrowIndex supply debt
      ⟨floorRaw, floorRay, by omega, floorFits⟩ ⟨ceilRaw, ceilRay, by omega, ceilFits⟩)
  have resolved : market_cache.scale.Cache.resolve_net_settle cache entry.amount
      entry.supply_position.scaled_amount entry.debt_position.scaled_amount = ok (supplyBurn, debtBurn, gross) :=
    resolver
  refine ⟨cache, supplyBurn, debtBurn, gross, synced, resolved, ?_⟩
  have positiveDenominator : (0 : Int) < 10^27 * 10^(27 - cache.params.asset_decimals.val) := by
    positivity
  obtain ⟨floorAssets, floor⟩ := exists_isFloor
    (entry.supply_position.scaled_amount.val * cache.supply_index.val) _ (ne_of_gt positiveDenominator)
  obtain ⟨ceilAssets, ceil⟩ := exists_isCeil
    (entry.debt_position.scaled_amount.val * cache.borrow_index.val) _ (ne_of_gt positiveDenominator)
  obtain ⟨⟨nonnegativeSupplyBurn, withinSupply⟩, ⟨nonnegativeDebtBurn, withinDebt⟩,
      nonnegativeGross, _⟩ := result floorAssets ceilAssets floor ceil
  change 0 ≤ supplyBurn.val at nonnegativeSupplyBurn
  change supplyBurn.val ≤ entry.supply_position.scaled_amount.val at withinSupply
  change 0 ≤ debtBurn.val at nonnegativeDebtBurn
  change debtBurn.val ≤ entry.debt_position.scaled_amount.val at withinDebt
  change 0 ≤ gross.val at nonnegativeGross
  split
  · rename_i roundsToZero
    exact NetSettlement.burn_rounds_to_zero env entry cache supplyBurn debtBurn gross
      amount supply debt synced resolved (by have := roundsToZero.1; omega) roundsToZero.2
  · rename_i supportedBurn
    have allowed : gross = 0#i128 ∨ (0 < supplyBurn.val ∧ 0 < debtBurn.val) := by
      by_cases zero : gross.val = 0
      · exact Or.inl (IScalar.eq_of_val_eq (by simpa using zero))
      · refine Or.inr ⟨?_, ?_⟩
        · by_contra neg
          exact supportedBurn ⟨zero, Or.inl (by omega)⟩
        · by_contra neg
          exact supportedBurn ⟨zero, Or.inr (by omega)⟩
    obtain ⟨supplyLeft, supplySub, supplyValue⟩ := spec_imp_eq_ok
      (ray_checked_sub_spec cache.env cache.supplied supplyBurn nonnegativeSupplyBurn (by omega))
    let afterSupply := { cache with supplied := supplyLeft }
    have backing : afterSupply.revenue.val ≤ afterSupply.supplied.val := by
      change cache.revenue.val ≤ supplyLeft.val
      omega
    have supplyWritten : market_cache.shares.Cache.burn_supply cache supplyBurn = ok afterSupply := by
      unfold market_cache.shares.Cache.burn_supply
      rw [supplySub, bind_ok, coversRevenue backing, bind_ok]
    obtain ⟨debtLeft, debtSub, debtValue⟩ := spec_imp_eq_ok
      (ray_checked_sub_spec afterSupply.env afterSupply.borrowed debtBurn nonnegativeDebtBurn
        (show debtBurn.val ≤ cache.borrowed.val by omega))
    let afterDebt := { afterSupply with borrowed := debtLeft }
    have debtWritten : market_cache.shares.Cache.burn_debt afterSupply debtBurn = ok afterDebt := by
      unfold market_cache.shares.Cache.burn_debt
      rw [debtSub, bind_ok]
    change debtLeft.val = cache.borrowed.val - debtBurn.val at debtValue
    have supplyLeftValue : afterDebt.supplied.val = cache.supplied.val - supplyBurn.val := supplyValue
    have debtLeftValue : afterDebt.borrowed.val = cache.borrowed.val - debtBurn.val := debtValue
    split
    · rename_i insolvent
      exact NetSettlement.debt_without_supply env entry cache supplyBurn debtBurn gross
        afterSupply afterDebt amount supply debt synced resolved allowed supplyWritten debtWritten
        (supplyLeftValue.trans insolvent.1) (by simpa only [debtLeftValue] using insolvent.2)
    · rename_i solvent
      obtain ⟨passed, guard⟩ := (require_supply_for_debt_spec env afterDebt).mpr
        (by simpa [supplyLeftValue, debtLeftValue] using solvent)
      cases passed
      obtain ⟨_, supplyPosition, _⟩ := spec_imp_eq_ok (ray_checked_sub_spec env
        entry.supply_position.scaled_amount supplyBurn nonnegativeSupplyBurn withinSupply)
      obtain ⟨_, debtPosition, _⟩ := spec_imp_eq_ok (ray_checked_sub_spec env
        entry.debt_position.scaled_amount debtBurn nonnegativeDebtBurn withinDebt)
      rcases allowed with zero | ⟨positiveSupply, positiveDebt⟩
      · simp [ops.net_settle.apply, validation.require_nonneg_amount, IScalar.le_equiv, amount,
          supply, debt, synced, ray_from_same, resolved, zero, supplyWritten, debtWritten, guard,
          commit_eq, supplyPosition, debtPosition, market_index_eq, math.fp.Ray.raw, massert]
      · simp [ops.net_settle.apply, validation.require_nonneg_amount, IScalar.le_equiv, amount,
          supply, debt, synced, ray_from_same, resolved, math.fp.Ray.raw, IScalar.lt_equiv,
          positiveSupply, positiveDebt, supplyWritten, debtWritten, guard, commit_eq, supplyPosition,
          debtPosition, market_index_eq, massert]

end SourceBranches.SettlementRange
