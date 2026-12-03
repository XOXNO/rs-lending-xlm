import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerRevenue

/-- Successful typed calls up to and including the Pool claim. The claim's
reported amount is deliberately unused by the controller. -/
structure ClaimedMarket (env : aeneas_soroban_shim.Env) (market : types.HubAssetKey)
    (start reached : context.Context) (accumulator controller : aeneas_soroban_shim.Address)
    (before : I128) : Prop where
  configured : storage.try_get_accumulator env = ok (some accumulator)
  poolCalled : ∃ pool mutation,
    context.Context.cached_pool_address start = ok (pool, reached) ∧
    external.pool.pool_claim_revenue_call env pool market = ok mutation
  controllerRead : aeneas_soroban_shim.Env.current_contract_address env = ok controller
  beforeRead : aeneas_soroban_shim.token.Client.balance (env, market.asset) controller = ok before

/-- The measured receipt, after the Pool transfer. A successful signed
subtraction excludes the Controller's overflow rejection. -/
structure MeasuredRevenue (env : aeneas_soroban_shim.Env) (market : types.HubAssetKey)
    (controller : aeneas_soroban_shim.Address) (before after received : I128) : Prop where
  afterRead : revenue_balance_after_claim env market.asset controller = ok after
  difference : I128.checked_sub after before = some received

private theorem measured_exact {env market controller before after received}
    (measurement : MeasuredRevenue env market controller before after received) :
    payment_legs.balance_delta_since env market.asset controller before = ok received ∧
    received.val = after.val - before.val := by
  refine ⟨?_, ?_⟩
  · simp [payment_legs.balance_delta_since, measurement.afterRead, measurement.difference]
  · have spec := core.num.checked_sub_IScalar_bv_spec after before
    have checked : core.num.checked_sub_IScalar after before = some received := measurement.difference
    rw [checked] at spec
    exact spec.2.2.1

def claimEvent (caller accumulator : aeneas_soroban_shim.Address) (market : types.HubAssetKey)
    (received : I128) : events.ClaimRevenueEvent :=
  { hub_id := market.hub_id
    asset := market.asset
    caller
    accumulator
    amount := received }

/-- A reached market with no accumulator stops before any Pool or token call. -/
def missingAccumulator : Prop :=
  ∀ env caller market cache, storage.try_get_accumulator env = ok none →
    markets.claim_revenue_for_asset env caller market cache = fail .panic

theorem missing_accumulator : missingAccumulator := by
  intro env caller market cache missing
  simp [markets.claim_revenue_for_asset, missing, core.option.Option.unwrap_or_else,
    markets.claim_revenue_for_asset.closure.Insts.CoreOpsFunctionFnOnceTupleAddress.call_once]

/-- A positive, successfully measured Controller receipt determines both the
onward transfer amount and the event payload. Publication follows a successful
transfer, and the result is the Controller receipt. -/
def positiveReceipt : Prop :=
  ∀ env caller market start reached accumulator controller before after received,
    ClaimedMarket env market start reached accumulator controller before →
    MeasuredRevenue env market controller before after received →
    0 < received.val →
    markets.claim_revenue_for_asset env caller market start = (do
      let _ ← payment_legs.transfer_amount_measured env market.asset controller accumulator received
        .AmountMustBePositive
      events.ClaimRevenueEvent.publish (claimEvent caller accumulator market received) env
      ok (received, reached)) ∧ received.val = after.val - before.val

theorem forward_positive_receipt : positiveReceipt := by
  intro env caller market start reached accumulator controller before after received
    claim measurement positive
  obtain ⟨pool, mutation, poolRead, claimed⟩ := claim.poolCalled
  obtain ⟨delta, value⟩ := measured_exact measurement
  refine ⟨?_, value⟩
  simp [markets.claim_revenue_for_asset, claim.configured, core.option.Option.unwrap_or_else,
    poolRead, claim.controllerRead, aeneas_soroban_shim.token.Client.new, claim.beforeRead,
    claimed, delta, IScalar.lt_equiv, positive,
    aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, claimEvent]

/-- Zero and negative receipts both skip the transfer and event calls. -/
def nonpositiveReceipt : Prop :=
  ∀ env caller market start reached accumulator controller before after received,
    ClaimedMarket env market start reached accumulator controller before →
    MeasuredRevenue env market controller before after received →
    received.val ≤ 0 →
    markets.claim_revenue_for_asset env caller market start = ok (received, reached) ∧
      received.val = after.val - before.val

theorem no_receipt_to_forward : nonpositiveReceipt := by
  intro env caller market start reached accumulator controller before after received
    claim measurement nonpositive
  obtain ⟨pool, mutation, poolRead, claimed⟩ := claim.poolCalled
  obtain ⟨delta, value⟩ := measured_exact measurement
  refine ⟨?_, value⟩
  simp [markets.claim_revenue_for_asset, claim.configured, core.option.Option.unwrap_or_else,
    poolRead, claim.controllerRead, aeneas_soroban_shim.token.Client.new, claim.beforeRead,
    claimed, delta, IScalar.lt_equiv, not_lt.mpr nonpositive]

end SourceBranches.ControllerRevenue
