import PoolAeneas.Proofs.RepayVertical

open Aeneas Aeneas.Std Result pool_aeneas PoolAeneas.Proofs

namespace SourceBranches.PoolRepayRefund

/-- Install token observations while keeping the accounting inputs. -/
def withTokenEffects (env : aeneas_pool_shim.Env)
    (current : Result aeneas_pool_shim.Address)
    (transfer : aeneas_pool_shim.Address → aeneas_pool_shim.Address →
      aeneas_pool_shim.Address → I128 → Result Unit) : aeneas_pool_shim.Env :=
  { env with currentContract := current, transferToken := transfer }

private theorem load_with_token_effects {env key cache} current transfer
    (ran : market_cache.Cache.load env key = ok cache) :
    market_cache.Cache.load (withTokenEffects env current transfer) key =
      ok { cache with env := withTokenEffects env current transfer } := by
  unfold market_cache.Cache.load at ran ⊢
  obtain ⟨params, readParams, ran⟩ := bind_eq_ok ran
  obtain ⟨state, readState, ran⟩ := bind_eq_ok ran
  have paramsAgain : storage.read_params (withTokenEffects env current transfer) key = ok params :=
    readParams
  have stateAgain : storage.read_state (withTokenEffects env current transfer) key = ok state :=
    readState
  simp only [storage.renew_market, bind_ok] at ran ⊢
  obtain ⟨_, decodedState, ran⟩ := bind_eq_ok ran
  obtain ⟨_, decodedParams, ran⟩ := bind_eq_ok ran
  obtain ⟨timestamp, clock, ran⟩ := bind_eq_ok ran
  have clockAgain : time.now_ms (withTokenEffects env current transfer) = ok timestamp := clock
  simp only [aeneas_pool_shim.Env.Insts.CoreCloneClone.clone, bind_ok] at ran ⊢
  obtain ⟨_, keyClone, returned⟩ := bind_eq_ok ran
  rw [← Result.ok_injective returned]
  simp only [paramsAgain, stateAgain, decodedState, decodedParams, clockAgain, keyClone, bind_ok]

private theorem accrue_with_env {env cache elapsed capped next}
    (effects : aeneas_pool_shim.Env)
    (ran : interest.accrue_chunk env cache elapsed = ok (capped, next)) :
    interest.accrue_chunk effects { cache with env := effects } elapsed =
      ok (capped, { next with env := effects }) := by
  unfold interest.accrue_chunk at ran ⊢
  simp only [market_cache.Cache.impl.params, market_cache.Cache.impl.borrowed,
    market_cache.Cache.impl.supplied, market_cache.Cache.impl.borrow_index,
    market_cache.Cache.impl.supply_index, market_cache.report.Cache.set_borrow_index,
    market_cache.report.Cache.set_supply_index, market_cache.shares.Cache.accrue_revenue, bind_ok] at ran ⊢
  obtain ⟨rate, rateRun, ran⟩ := bind_eq_ok ran
  obtain ⟨credited, amended, returned⟩ := bind_eq_ok ran
  obtain ⟨revenue, revenueRun, amended⟩ := bind_eq_ok amended
  obtain ⟨supplied, suppliedRun, amended⟩ := bind_eq_ok amended
  have rateAgain : rates.simulate.accrue_step effects cache.params cache.borrowed cache.supplied
      cache.borrow_index cache.supply_index elapsed = ok rate := rateRun
  have revenueAgain : math.fp.Ray.checked_add cache.revenue effects rate.revenue_shares = ok revenue :=
    revenueRun
  have suppliedAgain : math.fp.Ray.checked_add cache.supplied effects rate.revenue_shares = ok supplied :=
    suppliedRun
  obtain ⟨rfl, rfl⟩ := Prod.mk.inj (Result.ok_injective returned)
  rw [← Result.ok_injective amended]
  simp only [rateAgain, bind_ok, revenueAgain, suppliedAgain]

private theorem sync_loop_with_env {env remaining cache flag next capped}
    (effects : aeneas_pool_shim.Env)
    (ran : interest.global_sync_loop remaining env cache flag = ok (next, capped)) :
    interest.global_sync_loop remaining effects { cache with env := effects } flag =
      ok ({ next with env := effects }, capped) := by
  induction exactSize : remaining.val using Nat.strong_induction_on generalizing remaining cache flag with
  | h size ih =>
    conv at ran => lhs; unfold interest.global_sync_loop; rw [loop]
    conv => lhs; unfold interest.global_sync_loop; rw [loop]
    obtain ⟨step, ran, continued⟩ := bind_eq_ok ran
    simp only [interest.global_sync_loop.body, core.num.nonzero.NonZero.new,
      core.num.nonzero.NonZero.get, bind_ok] at ran
    by_cases zero : remaining.val = 0
    · simp [zero] at ran
      subst step
      obtain ⟨rfl, rfl⟩ := Prod.mk.inj (Result.ok_injective continued)
      simp [interest.global_sync_loop.body, core.num.nonzero.NonZero.new, zero]
    · simp only [zero, ↓reduceIte, lift, bind_ok, max_compound_delta_val] at ran
      obtain ⟨⟨held, accrued⟩, chunkRan, ran⟩ := bind_eq_ok ran
      let chunk := core.cmp.impls.OrdU64.min remaining 31556926000#u64
      have decreased : (core.num.U64.saturating_sub remaining chunk).val < size := by
        rw [sat_sub_u64_val, ← exactSize]
        change remaining.val - (core.cmp.impls.OrdU64.min remaining 31556926000#u64).val < remaining.val
        rw [min_u64_val]
        have positive : 0 < (31556926000#u64 : U64).val := by decide
        omega
      have transition : step = .cont (core.num.U64.saturating_sub remaining chunk, accrued, flag || held) := by
        cases held <;> simpa [chunk, bind_ok] using ran.symm
      rw [transition] at continued
      have tail := ih _ decreased continued rfl
      have replayed : interest.global_sync_loop.body effects remaining { cache with env := effects } flag =
          ok (.cont (core.num.U64.saturating_sub remaining chunk, { accrued with env := effects }, flag || held)) := by
        simp only [interest.global_sync_loop.body, core.num.nonzero.NonZero.new, core.num.nonzero.NonZero.get,
          bind_ok, zero, ↓reduceIte, lift, max_compound_delta_val, accrue_with_env effects chunkRan]
        cases held <;> simp [chunk, bind_ok]
      conv =>
        lhs
        arg 1
        change interest.global_sync_loop.body effects remaining { cache with env := effects } flag
        rw [replayed]
      rw [bind_ok]
      exact tail

private theorem sync_with_env {env cache next} (effects : aeneas_pool_shim.Env)
    (ran : interest.global_sync env cache = ok next) :
    interest.global_sync effects { cache with env := effects } = ok { next with env := effects } := by
  unfold interest.global_sync at ran ⊢
  obtain ⟨needed, needs, ran⟩ := bind_eq_ok ran
  have needsAgain : market_cache.Cache.needs_accrual {cache with env := effects} = ok needed := needs
  rw [needsAgain, bind_ok]
  cases needed with
  | false =>
    rw [← Result.ok_injective ran]
    rfl
  | true =>
    obtain ⟨elapsed, elapsedRun, ran⟩ := bind_eq_ok ran
    have elapsedAgain : market_cache.Cache.elapsed_ms {cache with env := effects} = ok elapsed :=
      elapsedRun
    obtain ⟨⟨accrued, capped⟩, accruedRun, ran⟩ := bind_eq_ok ran
    rw [elapsedAgain, bind_ok, sync_loop_with_env effects accruedRun, bind_ok]
    have returned : { accrued with last_timestamp := accrued.current_timestamp } = next := by
      apply Result.ok_injective
      cases capped <;> simpa [market_cache.Cache.mark_accrued, market_cache.Cache.impl.hub_asset,
        events.emit_market_value_ceiling] using ran
    rw [← returned]
    cases capped <;> simp [market_cache.Cache.mark_accrued, market_cache.Cache.impl.hub_asset,
      events.emit_market_value_ceiling]

private theorem synced_with_token_effects {env key synced} current transfer
    (ran : ops.synced_market env key = ok synced) :
    ops.synced_market (withTokenEffects env current transfer) key =
      ok { synced with env := withTokenEffects env current transfer } := by
  unfold ops.synced_market at ran ⊢
  obtain ⟨cache, loaded, syncedRun⟩ := bind_eq_ok ran
  rw [load_with_token_effects current transfer loaded, bind_ok]
  exact sync_with_env _ syncedRun

private theorem load_leg_with_token_effects {env action synced position} current transfer
    (ran : ops.load_leg env action = ok (synced, position)) :
    ops.load_leg (withTokenEffects env current transfer) action =
      ok ({ synced with env := withTokenEffects env current transfer }, position) := by
  unfold ops.load_leg at ran ⊢
  obtain ⟨checkedAmount, amount, ran⟩ := bind_eq_ok ran
  cases checkedAmount
  obtain ⟨checkedSize, size, ran⟩ := bind_eq_ok ran
  cases checkedSize
  obtain ⟨cache, syncedRun, ran⟩ := bind_eq_ok ran
  have amountAgain : validation.require_nonneg_amount (withTokenEffects env current transfer)
      action.amount = ok () := amount
  have sizeAgain : validation.require_nonneg_amount (withTokenEffects env current transfer)
      action.position.scaled_amount = ok () := size
  obtain ⟨_, scaled, returned⟩ := bind_eq_ok ran
  obtain ⟨rfl, rfl⟩ := Prod.mk.inj (Result.ok_injective returned)
  simp only [amountAgain, sizeAgain, synced_with_token_effects current transfer syncedRun, scaled, bind_ok]

private theorem burn_with_env {cache burned next} (effects : aeneas_pool_shim.Env)
    (ran : market_cache.shares.Cache.burn_debt cache burned = ok next) :
    market_cache.shares.Cache.burn_debt { cache with env := effects } burned =
      ok { next with env := effects } := by
  unfold market_cache.shares.Cache.burn_debt at ran ⊢
  obtain ⟨balance, subtracted, returned⟩ := bind_eq_ok ran
  have subtractedAgain : math.fp.Ray.checked_sub cache.borrowed effects burned = ok balance :=
    subtracted
  rw [← Result.ok_injective returned]
  simp only [subtractedAgain, bind_ok]

private theorem credit_with_env {cache amount next} (effects : aeneas_pool_shim.Env)
    (ran : market_cache.cash.Cache.credit_cash cache amount = ok next) :
    market_cache.cash.Cache.credit_cash { cache with env := effects } amount =
      ok { next with env := effects } := by
  unfold market_cache.cash.Cache.credit_cash at ran ⊢
  obtain ⟨admitted, checked, ran⟩ := bind_eq_ok ran
  cases admitted
  obtain ⟨added, addedRun, ran⟩ := bind_eq_ok ran
  obtain ⟨balance, unwrapped, returned⟩ := bind_eq_ok ran
  have checkedAgain : validation.require_nonneg_amount effects amount = ok () := checked
  have unwrappedAgain : core.option.Option.unwrap_or_else
      market_cache.cash.Cache.credit_cash.closure.Insts.CoreOpsFunctionFnOnceTupleI128
      added effects = ok balance := unwrapped
  rw [← Result.ok_injective returned]
  simp only [checkedAgain, addedRun, unwrappedAgain, bind_ok]

/-- Accounting reads and arithmetic replay under any token callback. Only
the environment retained by the returned cache carries the replacement. -/
theorem accounting_with_token_effects {env action outcome} current transfer
    (ran : ops.repay.accounting env action = ok outcome) :
    let effects := withTokenEffects env current transfer
    ops.repay.accounting effects action = ok { outcome with cache := { outcome.cache with env := effects } } := by
  let effects := withTokenEffects env current transfer
  change ops.repay.accounting effects action =
    ok { outcome with cache := { outcome.cache with env := effects } }
  unfold ops.repay.accounting at ran ⊢
  obtain ⟨⟨cache, position⟩, loaded, ran⟩ := bind_eq_ok ran
  obtain ⟨⟨burned, excess⟩, resolved, ran⟩ := bind_eq_ok ran
  obtain ⟨computed, subtraction, ran⟩ := bind_eq_ok ran
  obtain ⟨net, unwrapped, ran⟩ := bind_eq_ok ran
  obtain ⟨positiveBurn, progress, ran⟩ := bind_eq_ok ran
  cases positiveBurn
  obtain ⟨remaining, positionRun, ran⟩ := bind_eq_ok ran
  obtain ⟨debt, debtRun, ran⟩ := bind_eq_ok ran
  obtain ⟨credited, creditRun, ran⟩ := bind_eq_ok ran
  have resolvedAgain : market_cache.scale.Cache.resolve_repay { cache with env := effects }
      action.amount position = ok (burned, excess) := resolved
  have unwrappedAgain : core.option.Option.unwrap_or_else
      ops.repay.accounting.closure.Insts.CoreOpsFunctionFnOnceTupleI128 computed effects = ok net := unwrapped
  have positionAgain : math.fp.Ray.checked_sub position effects burned = ok remaining := positionRun
  simp only [commit_eq, position_mutation_eq, bind_ok] at ran
  rw [← Result.ok_injective ran]
  have loadedAgain : ops.load_leg effects action = ok ({ cache with env := effects }, position) :=
    load_leg_with_token_effects current transfer loaded
  rw [loadedAgain, bind_ok]
  have progressNormalized : (if net = 0#i128 then ok () else do
      let raw ← math.fp.Ray.raw burned
      massert (0 < raw.val)) = ok () := by
    simpa using progress
  simp [resolvedAgain, subtraction, unwrappedAgain, positionAgain, burn_with_env effects debtRun,
    credit_with_env effects creditRun, commit_eq, position_mutation_eq]
  rw [progressNormalized, bind_ok]
  rfl

/-- The actual translated Pool Repay leg sends excess receipt to the payer
after accounting. The no-refund branch skips the token client and the
nonzero branch supplies the exact market token, Pool, payer, and amount. -/
theorem repay_apply_refunds_payer {env payer} {action : types.pool.PoolAction}
    {market : market_cache.Cache} {outcome}
    (synced : ops.synced_market env action.hub_asset = ok market)
    (valid : PoolInv market) (decimals : market.params.asset_decimals.val ≤ 18)
    (accounted : ops.repay.accounting env action = ok outcome) :
    RepayAccountingSummary action market outcome ∧
    ops.repay.apply env payer action = (do
      if outcome.overpayment = 0#i128 then ok ()
      else
        let pool ← outcome.cache.env.currentContract
        outcome.cache.env.transferToken outcome.cache.params.asset_id pool payer outcome.overpayment
      ok (outcome.mutation, outcome.snapshot)) := by
  have summary := repay_accounting_summary_nofit env action market synced valid decimals outcome accounted
  refine ⟨summary, ?_⟩
  have nonnegative := summary.overpaymentNonnegative
  simp [ops.repay.apply, accounted, market_cache.cash.Cache.transfer_out, validation.require_nonneg_amount,
    nonnegative, massert, aeneas_pool_shim.token.Client.new, aeneas_pool_shim.Env.current_contract_address,
    aeneas_pool_shim.token.Client.transfer]

/-- Accounting rejection prevents the refund. A reached nonzero refund
failure prevents a successful return of the mutation. -/
theorem repay_refund_errors {env payer action market outcome pool error} :
    (ops.repay.accounting env action = fail error → ops.repay.apply env payer action = fail error) ∧
    (ops.synced_market env action.hub_asset = ok market → PoolInv market →
      market.params.asset_decimals.val ≤ 18 → ops.repay.accounting env action = ok outcome →
      outcome.overpayment ≠ 0#i128 → outcome.cache.env.currentContract = ok pool →
      outcome.cache.env.transferToken outcome.cache.params.asset_id pool payer outcome.overpayment =
        fail error → ops.repay.apply env payer action = fail error) := by
  refine ⟨fun rejected => by simp [ops.repay.apply, rejected], ?_⟩
  intro synced valid decimals accounted nonzero senderRead denied
  simp [(repay_apply_refunds_payer synced valid decimals accounted).2, nonzero, senderRead, denied]

end SourceBranches.PoolRepayRefund
