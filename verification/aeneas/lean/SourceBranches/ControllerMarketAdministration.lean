import ControllerAeneas.Funs

open Aeneas Aeneas.Std Result controller_aeneas

namespace SourceBranches.ControllerMarketAdministration

abbrev Env := controller_aeneas.aeneas_soroban_shim.Env
abbrev Address := _root_.aeneas_soroban_shim.Address

/-- The actual Stellar owner prelude decodes the current owner before checking
that address's authorization. A source panic represents OwnerNotSet. -/
theorem owner_prelude (env : Env) :
    ownable.enforce_owner_auth env = (do
      let owner ← ownable.get_owner env
      match owner with
      | none => fail .panic
      | some address =>
        aeneas_soroban_shim.Address.require_auth address
        ok address) := by
  rfl

private theorem pool_read (env : Env) :
    storage.get_pool env = (do
      let pool ← storage.try_get_pool env
      match pool with
      | none => fail .panic
      | some address => ok address) := by
  unfold storage.get_pool
  congr 1
  funext pool
  cases pool <;> rfl

/-- Every public create branch follows this sequence. In particular, owner
rejection precedes renewal, asset mismatch precedes the Pool lookup, and
creation precedes publication of the supplied market configuration. -/
def createMarketOutcome : Prop :=
  ∀ (env : Env) (hub : U32) (asset : Address) (params : types.MarketParamsRaw),
    market_admin_entry.create_liquidity_pool env hub asset params = (do
      let owner ← ownable.get_owner env
      match owner with
      | none => fail .panic
      | some address =>
        aeneas_soroban_shim.Address.require_auth address
        storage.renew_controller_instance env
        spoke_config.require_hub_active env hub
        if params.asset_id ≠ asset then fail .assertionFailure
        else
          let pool ← storage.try_get_pool env
          match pool with
          | none => fail .panic
          | some poolAddress =>
            external.pool.pool_create_market_call env poolAddress hub params
            let event ← events.CreateMarketEvent.from_params hub asset poolAddress params
            events.CreateMarketEvent.publish event env
            ok poolAddress)

theorem create_market_outcome : createMarketOutcome := by
  intro env hub asset params
  by_cases same : params.asset_id = asset
  · simp [market_admin_entry.create_liquidity_pool, owner_prelude, markets.create_liquidity_pool,
      pool_read, aeneas_soroban_shim.Address.Insts.CoreCmpPartialEqAddress.eq,
      aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, same]
    congr 1
    funext owner
    cases owner with
    | none => simp
    | some address =>
      simp
      congr 1
      funext _
      congr 1
      funext _
      congr 1
      funext _
      congr 1
      funext pool
      cases pool <;> simp
  · simp [market_admin_entry.create_liquidity_pool, owner_prelude, markets.create_liquidity_pool,
      pool_read, aeneas_soroban_shim.Address.Insts.CoreCmpPartialEqAddress.eq,
      aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, same]
    congr 1
    funext owner
    cases owner <;> simp

/-- Every public upgrade branch follows this sequence. The actual generated
operation accrues indexes for precisely the selected hub asset before
replacing the model and publishing the event. -/
def upgradeMarketOutcome : Prop :=
  ∀ (env : Env) (key : types.HubAssetKey) (params : types.InterestRateModel),
    market_admin_entry.upgrade_liquidity_pool_params env key params = (do
      let owner ← ownable.get_owner env
      match owner with
      | none => fail .panic
      | some address =>
        aeneas_soroban_shim.Address.require_auth address
        storage.renew_controller_instance env
        let _ ← context.Context.new env
        let pool ← storage.try_get_pool env
        match pool with
        | none => fail .panic
        | some poolAddress =>
          external.pool.pool_update_indexes_call env poolAddress [key]
          external.pool.pool_update_params_call env poolAddress key params
          let event ← events.UpdateMarketParamsEvent.from_rate_model key.hub_id key.asset params
          events.UpdateMarketParamsEvent.publish event env)

theorem upgrade_market_outcome : upgradeMarketOutcome := by
  intro env key params
  simp [market_admin_entry.upgrade_liquidity_pool_params, owner_prelude,
    markets.market_params_update.upgrade_liquidity_pool_params,
    markets.market_params_update.FreshPoolContext.new,
    markets.market_params_update.FreshPoolContext.cached_pool_address,
    context.Context.new, context.Context.new_view,
    aeneas_soroban_shim.Env.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Map.new, pool_read,
    types.HubAssetKey.Insts.CoreCloneClone.clone,
    aeneas_soroban_shim.Address.Insts.CoreCloneClone.clone, aeneas_soroban_shim.Vec.from_array, lift]
  congr 1
  funext owner
  cases owner with
  | none => simp
  | some address =>
    simp
    repeat (first | congr 1; funext _)
    split <;> simp_all

/-- After owner admission and both Controller renewals, a missing Pool stops
the generated upgrade before index accrual, replacement, or publication. -/
def upgradePoolUninitialized : Prop :=
  ∀ (env : Env) (owner : Address) (key : types.HubAssetKey) (params : types.InterestRateModel),
    ownable.get_owner env = ok (some owner) →
    aeneas_soroban_shim.Address.require_auth owner = ok () →
    storage.renew_controller_instance env = ok () →
    storage.try_get_pool env = ok none →
    market_admin_entry.upgrade_liquidity_pool_params env key params = fail .panic

theorem upgrade_pool_uninitialized : upgradePoolUninitialized := by
  intro env owner key params ownerRead authorized renewed poolRead
  rw [upgrade_market_outcome env key params]
  simp [ownerRead, authorized, renewed, poolRead, context.Context.new,
    context.Context.new_view, aeneas_soroban_shim.Env.Insts.CoreCloneClone.clone,
    aeneas_soroban_shim.Map.new]

end SourceBranches.ControllerMarketAdministration
