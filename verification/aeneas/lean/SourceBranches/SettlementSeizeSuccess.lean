import PoolAeneas.Proofs.SupplyBatch

open Aeneas Aeneas.Std Result ControlFlow pool_aeneas PoolAeneas.Proofs
open FixedPoint.Spec FixedPoint.HalfUpSpec

namespace SourceBranches.SettlementSeizeSuccess

/-- A positive returned settlement burns the conservative overlap. Each
residual is bounded by its original position, and each exhausted side closes. -/
def netSettleBurn : Prop :=
  ∀ env (entry : types.pool.PoolNetSettleEntry) (market : market_cache.Cache) result floorSupply ceilDebt,
    ops.synced_market env entry.hub_asset = ok market → PoolInv market →
    market.params.asset_decimals.val ≤ 18 → ops.net_settle.apply env entry = ok result →
    0 < result.1.settled_amount.val →
    IsFloor (entry.supply_position.scaled_amount.val * market.supply_index.val)
      (10^27 * 10^(27 - market.params.asset_decimals.val)) floorSupply →
    IsCeil (entry.debt_position.scaled_amount.val * market.borrow_index.val)
      (10^27 * 10^(27 - market.params.asset_decimals.val)) ceilDebt →
    let settled := result.1.settled_amount.val
    let supply := result.1.supply_position.scaled_amount.val
    let debt := result.1.debt_position.scaled_amount.val
    let burnedSupply := entry.supply_position.scaled_amount.val - supply
    let burnedDebt := entry.debt_position.scaled_amount.val - debt
    settled = min (min entry.amount.val floorSupply) ceilDebt ∧
    0 ≤ supply ∧ 0 < burnedSupply ∧ 0 ≤ debt ∧ 0 < burnedDebt ∧
    (settled = floorSupply → supply = 0) ∧ (settled = ceilDebt → debt = 0) ∧
    (settled < floorSupply → IsCeil (settled * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.supply_index.val burnedSupply) ∧
    (settled < ceilDebt → IsFloor (settled * 10^(27 - market.params.asset_decimals.val) * 10^27)
      market.borrow_index.val burnedDebt) ∧
    result.1.market_index = indexOf market ∧
    ∃ after : market_cache.Cache, result.2 = snapOf after ∧ PoolInv after ∧
      ¬ (after.supplied.val = 0 ∧ after.borrowed.val ≠ 0) ∧
      after.supplied.val = market.supplied.val - burnedSupply ∧
      after.borrowed.val = market.borrowed.val - burnedDebt ∧
      after = { market with supplied := after.supplied, borrowed := after.borrowed }

theorem net_settle_burn : netSettleBurn := by
  intro env entry market result floorSupply ceilDebt synced invariant decimals returned positive floor ceil
  obtain ⟨_, _, _, _, _, supply, _, debt, _, burns, _, exactSettlement, index, after,
    snapshot, afterInvariant, noOrphanDebt, supplied, borrowed, frame⟩ :=
    net_settle_apply_spec env entry market synced invariant decimals result returned
  rcases exactSettlement floorSupply ceilDebt floor ceil with
    ⟨_, closeSupply, closeDebt, partialSupply, partialDebt, overlap⟩
  have exactOverlap : result.1.settled_amount.val = min (min entry.amount.val floorSupply) ceilDebt := by
    have nonnegative : 0 ≤ min (min entry.amount.val floorSupply) ceilDebt := by omega
    rw [max_eq_right nonnegative] at overlap
    exact overlap
  have ⟨supplyDrops, debtDrops⟩ := burns positive
  exact ⟨exactOverlap, supply, by omega, debt, by omega,
    closeSupply positive, closeDebt positive, partialSupply positive, partialDebt positive,
    index, after, snapshot, afterInvariant, noOrphanDebt, supplied, borrowed, frame⟩

/-- Each successful seizure of debt values the seized shares with ceiling
rounding, burns those shares and socializes the loss through the supply
index. The resulting market snapshot retains the same cash. -/
def seizeDebt : Prop :=
  ∀ env (entry : types.pool.PoolSeizeEntry) (market : market_cache.Cache) snapshot suppliedValue,
    entry.side = .Borrow → ops.synced_market env entry.hub_asset = ok market → PoolInv market →
    IsHalfUp (market.supplied.val * market.supply_index.val) (10^27) suppliedValue →
    suppliedValue < 2^127 → ops.seize.apply env entry = ok snapshot →
    ∃ seizedDebt : math.fp.Ray, ∃ socialized after : market_cache.Cache,
      IsCeil (entry.position.scaled_amount.val * market.borrow_index.val) (10^27) seizedDebt.val ∧
      socialized = { market with supply_index := socialized.supply_index } ∧
      (suppliedValue = 0 → socialized = market) ∧
      (suppliedValue ≠ 0 → ∃ factor rounded : Int,
        IsFloor ((suppliedValue - min seizedDebt.val suppliedValue) * 10^27) suppliedValue factor ∧
        IsFloor (market.supply_index.val * factor) (10^27) rounded ∧
        socialized.supply_index.val = max rounded (10^24)) ∧
      snapshot = snapOf after ∧ PoolInv after ∧ after.cash = market.cash ∧
      after.borrowed.val = market.borrowed.val - entry.position.scaled_amount.val ∧
      after = { socialized with borrowed := after.borrowed }

theorem seize_debt : seizeDebt := by
  intro env entry market snapshot suppliedValue side synced invariant value fits returned
  have success := returned
  simp only [ops.seize.apply, synced, ray_from_same, side, Std.bind_assoc] at success
  obtain ⟨_, validation, success⟩ := bind_eq_ok success
  have nonnegative := nonneg_of_ok _ _ _ validation
  simp only [bind_ok] at success
  obtain ⟨badDebt, valued, success⟩ := bind_eq_ok success
  obtain ⟨socialized, adjusted, success⟩ := bind_eq_ok success
  obtain ⟨after, burned, success⟩ := bind_eq_ok success
  have snapshotEq : snapshot = snapOf after := by simpa [commit_eq, eq_comm] using success
  unfold market_cache.scale.Cache.unscale_borrow_ceil_ray math.fp.Ray.mul_ceil at valued
  obtain ⟨q, division, exactDebt⟩ := bind_eq_ok valued
  simp only [ok.injEq] at exactDebt
  subst q
  have ceil := mul_div_ceil_eq_ok market.env _ _ _ _ (by rw [ray_val]; norm_num) division
  rw [ray_val] at ceil
  have debtNonnegative : 0 ≤ badDebt.val := by
    have product : 0 ≤ entry.position.scaled_amount.val * market.borrow_index.val :=
      mul_nonneg nonnegative invariant.bi_pos.le
    have bounds := ceil
    unfold IsCeil at bounds
    rw [ite_eq_left (by norm_num)] at bounds
    nlinarith
  obtain ⟨cacheUpdate, zero, nonzero⟩ := spec_ok_eq (apply_bad_debt_spec market badDebt suppliedValue
    (le_trans invariant.shares.1 invariant.shares.2.1) invariant.si_pos debtNonnegative value fits) adjusted
  have socializedShares : SharesInv socialized := by rw [cacheUpdate]; exact invariant.shares
  obtain ⟨afterShares, _, _, debt, shape⟩ :=
    burn_debt_preserves socialized after _ socializedShares burned
  have range : 10^24 ≤ socialized.supply_index.val ∧
      socialized.supply_index.val ≤ market.supply_index.val := by
    by_cases zeroValue : suppliedValue = 0
    · rw [zero zeroValue]
      exact ⟨invariant.si_lo, le_rfl⟩
    · obtain ⟨_, _, _, _, _, floorIndex, upperIndex, _⟩ := nonzero zeroValue
      rw [max_eq_left invariant.si_lo] at upperIndex
      exact ⟨floorIndex, upperIndex⟩
  have cash : after.cash = market.cash := by rw [shape, cacheUpdate]
  have nextInvariant : PoolInv after := by
    refine ⟨afterShares, cash ▸ invariant.cash, ?_, ?_, ?_, ?_⟩
    · rw [shape]; exact range.1
    · rw [shape]; exact range.2.trans invariant.si_hi
    · rw [shape, cacheUpdate]; exact invariant.bi_lo
    · rw [shape, cacheUpdate]; exact invariant.bi_hi
  refine ⟨badDebt, socialized, after, ceil, cacheUpdate, zero, ?_, snapshotEq,
    nextInvariant, cash, ?_, shape⟩
  · intro nonzeroValue
    obtain ⟨factor, rounded, factorFloor, roundedFloor, index, _⟩ := nonzero nonzeroValue
    exact ⟨factor, rounded, factorFloor, roundedFloor, index⟩
  · rw [show socialized.borrowed = market.borrowed by rw [cacheUpdate]] at debt
    exact debt

/-- The Deposit leg reclassifies all seized shares as protocol revenue and
commits the resulting snapshot. It preserves every other cache field. -/
def seizeDeposit : Prop :=
  ∀ env (entry : types.pool.PoolSeizeEntry) (market : market_cache.Cache) snapshot,
    entry.side = .Deposit → ops.synced_market env entry.hub_asset = ok market → PoolInv market →
    ops.seize.apply env entry = ok snapshot →
    ∃ after : market_cache.Cache, snapshot = snapOf after ∧ PoolInv after ∧
      after.revenue.val = market.revenue.val + entry.position.scaled_amount.val ∧
      after = { market with revenue := after.revenue }

theorem seize_deposit : seizeDeposit := by
  intro env entry market snapshot side synced invariant returned
  simp only [ops.seize.apply, synced, ray_from_same, side] at returned
  obtain ⟨_, checks, returned⟩ := bind_eq_ok returned
  have admitted := nonneg_of_ok _ _ _ checks
  simp only [bind_ok] at returned
  obtain ⟨after, absorbed, committed⟩ := bind_eq_ok returned
  obtain ⟨shares, revenue, shape⟩ := absorb_supply_as_revenue_preserves market after _ invariant.shares admitted absorbed
  refine ⟨after, by simpa [commit_eq, eq_comm] using committed, ?_, revenue, shape⟩
  exact invariant.of_eq shares (by rw [shape]; exact invariant.cash) (by rw [shape]) (by rw [shape])

private def cloneUnit : core.clone.Clone Unit where
  clone := fun value => ok value

/-- The body supplied by the Rust `seize_positions` closure, pairing its
real generated leg snapshot with unit. -/
def seizeLeg : ops.BatchLeg Unit types.pool.PoolSeizeEntry Unit where
  apply := fun state env entry => do
    let snapshot ← ops.seize.apply env entry
    ok (((), snapshot), state)

/-- The same generated batch loop used for Supply keeps Seize snapshots in
input order when called with its production `unique_markets = false`.
Every occurrence of a key is processed, including repeated markets. -/
theorem seize_batch_snapshot_order {env entries snapshots}
    (legs : List.Forall₂ (fun entry snapshot => ops.seize.apply env entry = ok snapshot)
      entries snapshots) (priorResults : List Unit)
    (priorSnapshots : List types.pool.MarketStateSnapshot) (marketKeys : List types.pool.HubAssetKey) :
    ops.run_batch_with_loop cloneUnit seizeLeg entries env false () priorResults
        priorSnapshots marketKeys =
      ok (priorResults ++ entries.map (fun _ => ()), priorSnapshots ++ snapshots) := by
  induction legs generalizing priorResults priorSnapshots with
  | nil =>
    unfold ops.run_batch_with_loop
    rw [loop]
    simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next]
  | @cons entry snapshot entries snapshots ran _ ih =>
    have step : ops.run_batch_with_loop.body cloneUnit seizeLeg env false (entry :: entries) ()
        priorResults priorSnapshots marketKeys =
        ok (cont (entries, (), priorResults ++ [()], priorSnapshots ++ [snapshot], marketKeys)) := by
      simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        seizeLeg, ran, aeneas_pool_shim.Vec.push_back]
    conv => lhs; unfold ops.run_batch_with_loop; rw [loop]
    simp only [step, bind_ok]
    change ops.run_batch_with_loop cloneUnit seizeLeg entries env false () (priorResults ++ [()])
      (priorSnapshots ++ [snapshot]) marketKeys = _
    simpa [List.append_assoc] using ih (priorResults ++ [()]) (priorSnapshots ++ [snapshot])

/-- The modeled Seize batch offers the ordered snapshots to the generated
event seam and returns one unit result per entry. -/
theorem seize_batch_emits_then_returns {env entries snapshots}
    (legs : List.Forall₂ (fun entry snapshot => ops.seize.apply env entry = ok snapshot)
      entries snapshots) (cloneEntry : core.clone.Clone types.pool.PoolSeizeEntry) :
    ops.run_batch_with (aeneas_pool_shim.IntoValTEnvVal.Blanket _) (aeneas_pool_shim.TryFromValTEnvVal.Blanket _)
        cloneEntry (aeneas_pool_shim.IntoValTEnvVal.Blanket _) (aeneas_pool_shim.TryFromValTEnvVal.Blanket _)
        cloneUnit seizeLeg env entries false () = (do
      events.emit_market_state_batch env snapshots
      ok (entries.map (fun _ => ()))) := by
  unfold ops.run_batch_with
  simp [renew_instance_eq, aeneas_pool_shim.Vec.new, aeneas_pool_shim.Vec.iter,
    seize_batch_snapshot_order legs [] [] []]

end SourceBranches.SettlementSeizeSuccess
