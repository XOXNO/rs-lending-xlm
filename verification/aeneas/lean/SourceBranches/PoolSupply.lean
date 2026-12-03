import PoolAeneas.Proofs.SupplyBatch
import PoolAeneas.Proofs.ValueCeiling

open Aeneas Aeneas.Std Result FixedPoint.Spec

namespace SourceBranches.PoolSupply

open pool_aeneas PoolAeneas.Proofs

def overflow (sum : Int) : Prop := ¬ (-2^127 ≤ sum ∧ sum < 2^127)

private theorem checked_add_none (a b : I128) (outOfRange : overflow (a.val + b.val)) :
    I128.checked_add a b = none := by
  have spec := I128.checked_add_bv_spec a b
  cases result : I128.checked_add a b with
  | none => rfl
  | some value =>
    change core.num.checked_add_IScalar a b = some value at result
    rw [result] at spec
    obtain ⟨lower, upper, _, _⟩ := spec
    simp only [I128.min_eq, I128.max_eq] at lower upper
    exact (outOfRange ⟨lower, by omega⟩).elim

private theorem checked_ray_add_overflow (env : Env) (a b : math.fp.Ray)
    (outOfRange : overflow (a.val + b.val)) :
    math.fp.Ray.checked_add a env b = fail .panic := by
  unfold math.fp.Ray.checked_add math.fp.checked_add_raw
  simp [checked_add_none a b outOfRange, lift, core.option.Option.unwrap_or_else,
    math.fp.checked_add_raw.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-- Accounting after the actual load, solvency check, share conversion,
and nonzero mint guard. Later checked operations are investigated in their
Rust order. -/
structure MintPrefix (env : Env) (entry : types.pool.PoolSupplyEntry)
    (cache : market_cache.Cache) (position minted : math.fp.Ray) : Prop where
  loaded : ops.load_leg env entry.action = ok (cache, position)
  backed : guards.require_backed_market env cache = ok ()
  scaled : market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount = ok minted
  mintAllowed : entry.action.amount = 0#i128 ∨ minted > 0#i128

private theorem prepare_after_mint_guard {env entry cache position minted}
    (prior : MintPrefix env entry cache position minted) :
    ops.supply.prepare env entry = (do
      let updated ← math.fp.Ray.checked_add position env minted
      let raised ← market_cache.shares.Cache.mint_supply cache minted
      guards.require_within_entry_ceiling env raised
      let credited ← market_cache.cash.Cache.credit_cash raised entry.action.amount
      ok (credited, updated)) := by
  obtain ⟨loaded, backed, scaled, mintAllowed⟩ := prior
  by_cases zero : entry.action.amount = 0#i128
  · rw [zero] at scaled
    simp [ops.supply.prepare, loaded, backed, scaled, zero]
  · have positive := mintAllowed.resolve_left zero
    have positiveValue : 0 < minted.val := by simpa [IScalar.lt_equiv] using positive
    simp [ops.supply.prepare, loaded, backed, scaled, zero, math.fp.Ray.raw,
      massert, positiveValue]

/-- First arithmetic failure after the market has synchronized and passed
the backing check. In addition to the two conversion cases, the position,
market share total, and cash credits can fail in sequence. -/
inductive ReachedSupplyMathOverflow (env : Env) (entry : types.pool.PoolSupplyEntry) : Prop
  | rescale (reached : ReachedSupplyScalingFailure env entry .rescaleOverflow)
  | quotient (reached : ReachedSupplyScalingFailure env entry .quotientOverflow)
  | position {cache position minted}
      (prior : MintPrefix env entry cache position minted)
      (outside : overflow (position.val + minted.val))
  | total {cache position minted updated}
      (prior : MintPrefix env entry cache position minted)
      (added : math.fp.Ray.checked_add position env minted = ok updated)
      (outside : overflow (cache.supplied.val + minted.val))
  | cash {cache position minted updated raised}
      (prior : MintPrefix env entry cache position minted)
      (added : math.fp.Ray.checked_add position env minted = ok updated)
      (total : market_cache.shares.Cache.mint_supply cache minted = ok raised)
      (ceiling : guards.require_within_entry_ceiling env raised = ok ())
      (amount : 0 ≤ entry.action.amount.val)
      (outside : overflow (raised.cash.val + entry.action.amount.val))

private theorem prepare_rejects_reached_overflow {env entry}
    (failure : ReachedSupplyMathOverflow env entry) :
    ops.supply.prepare env entry = fail .panic := by
  cases failure with
  | rescale reached => exact reached_supply_scaling_rejects reached
  | quotient reached => exact reached_supply_scaling_rejects reached
  | position prior outside =>
    simp [prepare_after_mint_guard prior, checked_ray_add_overflow _ _ _ outside]
  | total prior added outside =>
    simp [prepare_after_mint_guard prior, added, market_cache.shares.Cache.mint_supply,
      checked_ray_add_overflow _ _ _ outside]
  | cash prior added total ceiling amount outside =>
    have accepts : entry.action.amount >= 0#i128 := by simpa [IScalar.le_equiv] using amount
    simp [prepare_after_mint_guard prior, added, total, ceiling, market_cache.cash.Cache.credit_cash,
      validation.require_nonneg_amount, accepts, massert, checked_add_none _ _ outside, lift,
      core.option.Option.unwrap_or_else,
      market_cache.cash.Cache.credit_cash.closure.Insts.CoreOpsFunctionFnOnceTupleI128.call_once]

/-- The arithmetic preceding the mint is total when the loaded market
satisfies its accounting, rate model, and range invariants. -/
theorem sync_and_backing_arithmetic_total (env : Env) (key : types.pool.HubAssetKey)
    (initial : market_cache.Cache) (loaded : market_cache.Cache.load env key = ok initial)
    (invariant : PoolInv initial) (model : PoolAeneas.RatesProofs.ValidRateModel initial.params)
    (ceiling : ValueCeil initial) (decimals : initial.params.asset_decimals.val ≤ 27) :
    ∃ cache shortfall, ops.synced_market env key = ok cache ∧
      guards.backing_shortfall cache = ok shortfall ∧ 0 ≤ shortfall.val := by
  obtain ⟨cache, sync, cacheInvariant, _, params, _, _, _⟩ :=
    spec_imp_eq_ok (synced_market_spec env key initial loaded invariant model)
  have cacheCeiling := spec_ok_eq (synced_market_keeps_ceiling env key initial loaded
    invariant model ceiling) sync
  have cacheDecimals : cache.params.asset_decimals.val ≤ 27 := params ▸ decimals
  obtain ⟨shortfall, assessed, nonnegative⟩ := spec_imp_eq_ok
    (backing_shortfall_returns cache cacheInvariant cacheCeiling cacheDecimals)
  exact ⟨cache, shortfall, sync, assessed, nonnegative⟩

def poolSupplyPostSyncMathOverflow : Prop :=
  ∀ env (before : SupplyLedger) acceptedEntries legs entry rest,
    SupplyLegs env [] acceptedEntries legs → ReachedSupplyMathOverflow env entry →
    ops.supply.apply_batch env (acceptedEntries ++ entry :: rest) = fail .panic ∧
      ∀ writes snapshots,
        supplyBatchLedger before env (acceptedEntries ++ entry :: rest) writes snapshots = before

theorem pool_supply_post_sync_math_overflow : poolSupplyPostSyncMathOverflow := by
  intro env before acceptedEntries legs entry rest steps failure
  exact supply_batch_leg_failure before steps (by
    simp [ops.supply.apply, prepare_rejects_reached_overflow failure])

/-- Within a successfully loaded, bounded market, every arithmetic panic in
the generated leg is attributed to the first reached checked operation.
Negative inputs, lack of backing, zero mint and ceiling failures are
assertions. The load's timestamp overflow is covered by the separate
market-load theorem. -/
def poolSupplyLegMathOverflow : Prop :=
  ∀ env (entry : types.pool.PoolSupplyEntry) initial,
    market_cache.Cache.load env entry.action.hub_asset = ok initial →
    PoolInv initial → PoolAeneas.RatesProofs.ValidRateModel initial.params →
    ValueCeil initial → initial.params.asset_decimals.val ≤ 18 →
    (ops.supply.apply env entry = fail .panic ↔ ReachedSupplyMathOverflow env entry)

theorem pool_supply_leg_math_overflow : poolSupplyLegMathOverflow := by
  intro env entry initial loaded invariant model ceiling decimals
  refine ⟨?_, fun reached => ?_⟩
  · intro failed
    by_contra noOverflow
    obtain ⟨cache, sync, cacheInvariant, _, params, _, _, _⟩ :=
      spec_imp_eq_ok (synced_market_spec env _ initial loaded invariant model)
    have cacheCeiling := spec_ok_eq (synced_market_keeps_ceiling env _ initial loaded
      invariant model ceiling) sync
    have cacheDecimals : cache.params.asset_decimals.val < 27 := by rw [params]; omega
    have amount : 0 ≤ entry.action.amount.val := by
      by_contra negative
      simp [ops.supply.apply, ops.supply.prepare, ops.load_leg,
        validation.require_nonneg_amount, IScalar.le_equiv, negative, massert] at failed
    have priorShares : 0 ≤ entry.action.position.scaled_amount.val := by
      by_contra negative
      simp [ops.supply.apply, ops.supply.prepare, ops.load_leg,
        validation.require_nonneg_amount, IScalar.le_equiv, amount, negative, massert] at failed
    let position : math.fp.Ray := entry.action.position.scaled_amount
    have loadedLeg : ops.load_leg env entry.action = ok (cache, position) := by
      simp [ops.load_leg, validation.require_nonneg_amount, IScalar.le_equiv, amount,
        priorShares, massert, sync, ray_from_same, position]
    obtain ⟨shortfall, assessed, _⟩ := spec_imp_eq_ok
      (backing_shortfall_returns cache cacheInvariant cacheCeiling (by omega))
    have backed : guards.require_backed_market env cache = ok () := by
      by_cases zero : shortfall = 0#i128
      · simp [guards.require_backed_market, assessed, zero, massert]
      · simp [ops.supply.apply, ops.supply.prepare, loadedLeg, guards.require_backed_market,
          assessed, zero, massert] at failed
    let value : Int := entry.action.amount.val * 10^(27 - cache.params.asset_decimals.val)
    let quotient : Int := value * 10^27 / cache.supply_index.val
    have valueFits : -2^127 ≤ value ∧ value < 2^127 := by
      by_contra outside
      exact noOverflow (.rescale ⟨cache, position, loadedLeg, backed, cacheDecimals, outside⟩)
    have quotientFits : -2^127 ≤ quotient ∧ quotient < 2^127 := by
      by_contra outside
      exact noOverflow (.quotient ⟨cache, position, loadedLeg, backed, cacheDecimals,
        valueFits, cacheInvariant.si_pos, outside⟩)
    have floor : IsFloor (value * 10^27) cache.supply_index.val quotient :=
      isFloor_ediv _ _ cacheInvariant.si_pos
    obtain ⟨minted, calculated, mintedFloor⟩ := spec_imp_eq_ok
      (calculate_scaled_supply_spec cache.env entry.action.amount cache.params.asset_decimals
        cache.supply_index cacheDecimals cacheInvariant.si_pos valueFits
        ⟨quotient, floor, quotientFits⟩)
    have scaled : market_cache.scale.Cache.calculate_scaled_supply cache entry.action.amount =
        ok minted := calculated
    have mintAllowed : entry.action.amount = 0#i128 ∨ minted > 0#i128 := by
      by_cases zero : entry.action.amount = 0#i128
      · exact Or.inl zero
      by_cases positive : 0 < minted.val
      · exact Or.inr (by simpa [IScalar.lt_equiv] using positive)
      simp [ops.supply.apply, ops.supply.prepare, loadedLeg, backed, scaled, zero,
        math.fp.Ray.raw, positive, massert] at failed
    have prefixReached : MintPrefix env entry cache position minted :=
      ⟨loadedLeg, backed, scaled, mintAllowed⟩
    have positionFits : -2^127 ≤ position.val + minted.val ∧
        position.val + minted.val < 2^127 := by
      by_contra outside
      exact noOverflow (.position prefixReached outside)
    obtain ⟨updated, added, _⟩ := spec_imp_eq_ok
      (ray_checked_add_spec env position minted positionFits.1 positionFits.2)
    have totalFits : -2^127 ≤ cache.supplied.val + minted.val ∧
        cache.supplied.val + minted.val < 2^127 := by
      by_contra outside
      exact noOverflow (.total prefixReached added outside)
    obtain ⟨total, totalAdded, totalExact⟩ := spec_imp_eq_ok
      (ray_checked_add_spec cache.env cache.supplied minted totalFits.1 totalFits.2)
    let raised := { cache with supplied := total }
    have raisedShares : market_cache.shares.Cache.mint_supply cache minted = ok raised := by
      simp [market_cache.shares.Cache.mint_supply, totalAdded, raised]
    have nonnegativeMint : 0 ≤ minted.val :=
      IsFloor.nonneg cacheInvariant.si_pos
        (mul_nonneg (mul_nonneg amount (by positivity)) (by norm_num)) mintedFloor
    have nonnegativeTotal : 0 ≤ raised.supplied.val := by
      change 0 ≤ total.val
      rw [totalExact]
      exact add_nonneg (cacheInvariant.shares.1.trans cacheInvariant.shares.2.1) nonnegativeMint
    have passedCeiling : guards.require_within_entry_ceiling env raised = ok () := by
      have result := require_within_entry_ceiling_outcome env raised nonnegativeTotal
        cacheInvariant.si_pos.le cacheInvariant.shares.2.2 cacheInvariant.bi_pos.le
      by_cases fits : EntryFits raised.supplied.val raised.supply_index.val ∧
          EntryFits raised.borrowed.val raised.borrow_index.val
      · simp [result, fits, massert]
      · have rejected : guards.require_within_entry_ceiling env raised = fail .assertionFailure := by
          simp [result, fits, massert]
        simp [ops.supply.apply, prepare_after_mint_guard prefixReached, added, raisedShares,
          rejected] at failed
    have cashFits : -2^127 ≤ raised.cash.val + entry.action.amount.val ∧
        raised.cash.val + entry.action.amount.val < 2^127 := by
      by_contra outside
      exact noOverflow (.cash prefixReached added raisedShares passedCeiling amount outside)
    obtain ⟨credited, credit⟩ := (credit_cash_spec raised entry.action.amount).1.mpr
      ⟨amount, cashFits.2⟩
    simp [ops.supply.apply, prepare_after_mint_guard prefixReached, added, raisedShares,
      passedCeiling, credit, commit_eq, position_mutation_eq] at failed
  · simp [ops.supply.apply, prepare_rejects_reached_overflow reached]

private abbrev Leg :=
  ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation

private abbrev hasMarket :=
  aeneas_pool_shim.Vec.contains types.pool.HubAssetKey.Insts.CoreCloneClone
    types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey

private theorem vis_is_failure {α : Type} (effect : RustEffect.Input)
    (continuation : RustEffect.Output effect → Result α) :
    ∃ error, Result.vis effect continuation = Result.fail error := by
  cases effect with
  | fail error =>
    refine ⟨error, ?_⟩
    rw [Result.fail_eq_vis]
    congr
    funext impossible
    exact impossible.elim

private theorem has_market_total (seen : List types.pool.HubAssetKey)
    (key : types.pool.HubAssetKey) : ∃ repeated, hasMarket seen key = ok repeated := by
  induction seen with
  | nil => exact ⟨false, rfl⟩
  | cons head tail ih =>
    obtain ⟨repeated, found⟩ := ih
    by_cases hub : key.hub_id = head.hub_id
    · by_cases asset : (key.asset == head.asset) = true
      · exact ⟨true, by simp [aeneas_pool_shim.Vec.contains, aeneas_pool_shim.Vec.containsBy,
          types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq,
          aeneas_pool_shim.Address.Insts.CoreCmpPartialEqAddress.eq, hub, asset]⟩
      · exact ⟨repeated, by simpa [aeneas_pool_shim.Vec.contains, aeneas_pool_shim.Vec.containsBy,
          types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq,
          aeneas_pool_shim.Address.Insts.CoreCmpPartialEqAddress.eq, hub, asset] using found⟩
    · exact ⟨repeated, by simpa [aeneas_pool_shim.Vec.contains, aeneas_pool_shim.Vec.containsBy,
        types.pool.HubAssetKey.Insts.CoreCmpPartialEqHubAssetKey.eq, hub] using found⟩

private theorem failing_supply_loop_leg {env entries seen results snapshots}
    (rejected : ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
      entries env true () results snapshots seen = fail .panic) :
    ∃ accepted legs entry rest, entries = accepted ++ entry :: rest ∧
      SupplyLegs env seen accepted legs ∧ ops.supply.apply env entry = fail .panic := by
  induction entries generalizing seen results snapshots with
  | nil =>
    rw [supply_batch_loop (SupplyLegs.nil (env := env) seen) results snapshots] at rejected
    simp at rejected
  | cons entry rest ih =>
    conv at rejected => lhs; unfold ops.run_batch_with_loop; rw [loop]
    cases applies : ops.supply.apply env entry using Result.cases with
    | vis effect continuation =>
      obtain ⟨error, asFailure⟩ := vis_is_failure effect continuation
      rw [asFailure] at applies
      have exactError : error = .panic := by
        simpa [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
          ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation.apply,
          applies] using rejected
      exact ⟨[], [], entry, rest, rfl, .nil seen, exactError ▸ applies⟩
    | div =>
      simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
        ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation.apply,
        applies] at rejected
    | ret result =>
      obtain ⟨repeated, checked⟩ := has_market_total seen result.2.hub_asset
      rcases result with ⟨mutation, snapshot⟩
      cases repeated with
      | true =>
        simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
          ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation.apply,
          applies, checked, massert] at rejected
      | false =>
        have cloned : types.pool.HubAssetKey.Insts.CoreCloneClone.clone snapshot.hub_asset =
            ok snapshot.hub_asset := by
          cases snapshot.hub_asset
          simp [types.pool.HubAssetKey.Insts.CoreCloneClone.clone,
            aeneas_pool_shim.Address.Insts.CoreCloneClone.clone, lift]
        have step :
            ops.run_batch_with_loop.body types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
              env true (entry :: rest) () results snapshots seen =
              ok (ControlFlow.cont (rest, (), results ++ [mutation], snapshots ++ [snapshot],
                seen ++ [snapshot.hub_asset])) := by
          simp [ops.run_batch_with_loop.body, aeneas_pool_shim.VecIter.Insts.CoreIterTraitsIteratorIterator.next,
            ops.supply.SupplyLeg.Insts.Pool_aeneasOpsBatchLegPoolSupplyEntryPoolPositionMutation.apply,
            applies, checked, cloned, massert, aeneas_pool_shim.Vec.push_back]
        simp only [step, bind_ok] at rejected
        obtain ⟨accepted, legs, failedEntry, suffix, restExact, steps, fails⟩ := ih rejected
        exact ⟨entry :: accepted, (mutation, snapshot) :: legs, failedEntry, suffix,
          congrArg (entry :: ·) restExact, .cons applies checked steps, fails⟩

/-- Every market represented by the typed adapter loads successfully,
with bounded amounts, validated parameters and positive indexes. -/
def LoadedSupplyMarkets (env : Env) (entries : List types.pool.PoolSupplyEntry) : Prop :=
  ∀ entry ∈ entries, ∃ initial,
    market_cache.Cache.load env entry.action.hub_asset = ok initial ∧
    PoolInv initial ∧ PoolAeneas.RatesProofs.ValidRateModel initial.params ∧
    ValueCeil initial ∧ initial.params.asset_decimals.val ≤ 18

/-- The typed generated batch panics exactly when its first failing leg
reaches one of the checked-overflow sites. Each preceding leg succeeded and
passed the duplicate-market guard. Rollback uses the atomic source model. -/
def poolSupplyMathOverflow : Prop :=
  ∀ env (before : SupplyLedger) (entries : List types.pool.PoolSupplyEntry),
    LoadedSupplyMarkets env entries →
    (ops.supply.apply_batch env entries = fail .panic ↔
      ∃ accepted legs entry rest, entries = accepted ++ entry :: rest ∧
        SupplyLegs env [] accepted legs ∧ ReachedSupplyMathOverflow env entry) ∧
    (ops.supply.apply_batch env entries = fail .panic →
      ∀ writes snapshots, supplyBatchLedger before env entries writes snapshots = before)

theorem pool_supply_math_overflow : poolSupplyMathOverflow := by
  intro env before entries loaded
  refine ⟨⟨?_, ?_⟩, supply_failure_rolls_back before⟩
  · intro rejected
    have actual := rejected
    unfold ops.supply.apply_batch ops.run_batch_with at actual
    simp only [renew_instance_eq, aeneas_pool_shim.Vec.new, aeneas_pool_shim.Vec.iter, bind_ok] at actual
    have loopFailed :
        ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
          entries env true () [] [] [] = fail .panic := by
      generalize ops.run_batch_with_loop types.pool.PoolPositionMutation.Insts.CoreCloneClone Leg
        entries env true () [] [] [] = result at actual ⊢
      cases result using Result.cases with
      | ret output =>
        rcases output with ⟨_, _⟩
        simp [events.emit_market_state_batch] at actual
      | vis effect continuation =>
        obtain ⟨error, asFailure⟩ := vis_is_failure effect continuation
        rw [asFailure] at actual ⊢
        simpa using actual
      | div => simp at actual
    obtain ⟨accepted, legs, entry, rest, entriesExact, steps, firstPanic⟩ :=
      failing_supply_loop_leg loopFailed
    have present : entry ∈ entries := by rw [entriesExact]; simp
    obtain ⟨initial, cache, invariant, model, bounded, decimals⟩ := loaded entry present
    exact ⟨accepted, legs, entry, rest, entriesExact, steps,
      (pool_supply_leg_math_overflow env entry initial cache invariant model bounded decimals).1 firstPanic⟩
  · rintro ⟨accepted, legs, entry, rest, rfl, steps, overflow⟩
    exact (pool_supply_post_sync_math_overflow env before accepted legs entry rest steps overflow).1

end SourceBranches.PoolSupply
