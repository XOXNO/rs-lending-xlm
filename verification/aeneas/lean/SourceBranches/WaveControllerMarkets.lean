import ControllerAeneas.Proofs.SupplyRefresh
import PoolAeneas.Proofs.Legs2

open Aeneas Aeneas.Std Result controller_aeneas
open ControllerAeneas.Proofs.SupplyRefresh (returned_from_bind)

namespace SourceBranches.WaveControllerMarkets

/-- After the public pause guard, accrual forwards the entire typed vector
to the configured Pool only after checking caller authorization and the
flash lock. The exact Pool result is returned. -/
def updateIndexesDispatch : Prop :=
  ∀ env caller assets,
    (markets.update_indexes env caller assets = ok () ↔
      risk.validation.entry_auth.require_authorized_caller env caller = ok () ∧
      ∃ cache pool next,
        context.Context.new env = ok cache ∧
        context.Context.cached_pool_address cache = ok (pool, next) ∧
        external.pool.pool_update_indexes_call env pool assets = ok ()) ∧
    ∀ error, risk.validation.entry_auth.require_authorized_caller env caller = fail error →
      markets.update_indexes env caller assets = fail error

theorem update_indexes_dispatch : updateIndexesDispatch := by
  intro env caller assets
  constructor
  · constructor
    · intro ran
      unfold markets.update_indexes at ran
      obtain ⟨⟨⟩, authorized, ran⟩ := returned_from_bind ran
      obtain ⟨cache, ready, ran⟩ := returned_from_bind ran
      obtain ⟨⟨pool, next⟩, configured, ran⟩ := returned_from_bind ran
      exact ⟨authorized, cache, pool, next, ready, configured, ran⟩
    · rintro ⟨authorized, cache, pool, next, ready, configured, accrued⟩
      simp [markets.update_indexes, authorized, ready, configured, accrued]
  · intro error unauthorized
    simp [markets.update_indexes, unauthorized]

/-- Successful recapitalization uses the actual measured receipt and the
original payer in the child call. When that reply agrees with the Pool
accounting result, the amount applied is capped by the backing shortfall,
and the unapplied receipt is the refund owed by the Pool. -/
def recapitalizeReceipts : Prop :=
  ∀ env payer market requested returned,
    markets.recapitalize env payer market requested = ok returned →
    risk.validation.entry_auth.require_authorized_caller env payer = ok () ∧
    ∃ (cache next : context.Context) (pool : aeneas_soroban_shim.Address)
      (received : I128) (reply : types.PoolAmountMutation),
      context.Context.new env = ok cache ∧
      context.Context.cached_pool_address cache = ok (pool, next) ∧
      payment_legs.transfer_amount_measured env market.asset payer pool requested
        .AmountMustBePositive = ok received ∧
      external.pool.pool_recapitalize_call env pool market payer received = ok reply ∧
      returned = reply.actual_amount ∧
      ∀ (poolEnv : aeneas_pool_shim.Env)
        (poolMarket : pool_aeneas.types.pool.HubAssetKey) (poolCache : pool_aeneas.market_cache.Cache)
        (booked : pool_aeneas.ops.recapitalize.RecapitalizationOutcome),
        poolMarket.hub_id = market.hub_id →
        poolMarket.asset = market.asset →
        pool_aeneas.ops.synced_market poolEnv poolMarket = ok poolCache →
        PoolAeneas.Proofs.PoolInv poolCache →
        pool_aeneas.ops.recapitalize.accounting poolEnv poolMarket received = ok booked →
        reply.actual_amount = booked.mutation.actual_amount →
        ∃ shortfall,
          pool_aeneas.guards.backing_shortfall poolCache = ok shortfall ∧
          returned.val = min received.val shortfall.val ∧
          booked.refund.val = received.val - returned.val ∧
          booked.cache.cash.val = poolCache.cash.val + returned.val ∧
          PoolAeneas.Proofs.PoolInv booked.cache

theorem recapitalize_receipts : recapitalizeReceipts := by
  intro env payer market requested returned ran
  unfold markets.recapitalize at ran
  obtain ⟨⟨⟩, authorized, ran⟩ := returned_from_bind ran
  obtain ⟨⟨⟩, _, ran⟩ := returned_from_bind ran
  obtain ⟨cache, ready, ran⟩ := returned_from_bind ran
  obtain ⟨⟨pool, next⟩, configured, ran⟩ := returned_from_bind ran
  obtain ⟨received, receivedAtPool, ran⟩ := returned_from_bind ran
  obtain ⟨reply, child, ran⟩ := returned_from_bind ran
  have result := (Result.ok_injective ran).symm
  refine ⟨authorized, cache, next, pool, received, reply, ready, configured,
    receivedAtPool, child, result, ?_⟩
  intro poolEnv poolMarket poolCache booked _ _ synced inv ran agreed
  obtain ⟨_, ⟨shortfall, backing, _, applied⟩, _, _, refund, cash, _, preserved⟩ :=
    PoolAeneas.Proofs.recapitalize_accounting_spec poolEnv poolMarket received poolCache
      synced inv booked ran
  rw [result, agreed]
  exact ⟨shortfall, backing, applied, refund, cash, preserved⟩

end SourceBranches.WaveControllerMarkets
