/- Formal proofs against Aeneas-extracted `contracts/defindex-strategy/src/lib.rs`. -/
import EntrypointsAeneas.Proofs.HostBridge

open Aeneas Aeneas.Std Result
open entrypoints_aeneas EntrypointsAeneas.Proofs.HostBridge

namespace EntrypointsAeneas.Proofs.DeFindex

private theorem ttl_user_ok :
    common.constants.shared.TTL_THRESHOLD_USER = ok 518400#u32 ∧
    common.constants.shared.TTL_BUMP_USER = ok 2073600#u32 := by
  unfold common.constants.shared.TTL_THRESHOLD_USER common.constants.shared.TTL_THRESHOLD_USER_DAYS
    common.constants.shared.TTL_BUMP_USER common.constants.shared.TTL_BUMP_USER_DAYS
    common.constants.shared.ONE_DAY_LEDGERS
  exact ⟨u32_mul_ok _ _ _ (by decide), u32_mul_ok _ _ _ (by decide)⟩

open Lean.Parser.Tactic in
local macro "simp_defindex" "[" extra:simpLemma,* "]" : tactic =>
  `(tactic| simp [entrypoints_soroban_sdk_aeneas_shim.Env.storage, entrypoints_soroban_sdk_aeneas_shim.storage.Storage.instance,
    entrypoints_soroban_sdk_aeneas_shim.storage.Storage.persistent, entrypoints_soroban_sdk_aeneas_shim.Address.Insts.CoreCloneClone.clone,
    entrypoints_soroban_sdk_aeneas_shim.storage.Instance.get, entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.get,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.has, entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.set,
    entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.remove, entrypoints_soroban_sdk_aeneas_shim.storage.Persistent.extend_ttl,
    controller_interface.ControllerClient.try_account_exists,
    core.option.Option.ok_or, core.option.Option.unwrap_or,
    ttl_user_ok.1, ttl_user_ok.2, lift, $extra,*])

theorem config_missing_returns_not_initialized (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hNone : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config = ok none) :
    defindex_strategy.config env = ok (.Err defindex_strategy.DeFindexStrategyError.NotInitialized) := by
  unfold defindex_strategy.config; simp_defindex [hNone]

theorem config_present_returns_ok (env : entrypoints_soroban_sdk_aeneas_shim.Env) (cfg : defindex_strategy.Config)
    (hSome : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config = ok (some cfg)) :
    defindex_strategy.config env = ok (.Ok cfg) := by
  unfold defindex_strategy.config; simp_defindex [hSome]

theorem strategy_asset_uninitialized (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (hNone : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config = ok none) :
    defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset env =
      ok (.Err defindex_strategy.DeFindexStrategyError.NotInitialized) := by
  unfold defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset
  simp [renew_instance_ok, config_missing_returns_not_initialized env hNone,
    core.result.Result.Insts.CoreOpsTry.branch,
    core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual]

theorem strategy_asset_initialized (env : entrypoints_soroban_sdk_aeneas_shim.Env) (cfg : defindex_strategy.Config)
    (hSome : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config = ok (some cfg)) :
    defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset env =
      ok (.Ok cfg.asset) := by
  unfold defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset
  simp [renew_instance_ok, config_present_returns_ok env cfg hSome, core.result.Result.Insts.CoreOpsTry.branch]

theorem resolve_vault_account_missing_returns_zero (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : entrypoints_soroban_sdk_aeneas_shim.Address) (clear_if_gone : Bool)
    (hNone : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok none) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = ok 0#u64 := by
  unfold defindex_strategy.resolve_vault_account; simp_defindex [hNone]

theorem resolve_vault_account_exists_returns_id (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : entrypoints_soroban_sdk_aeneas_shim.Address) (clear_if_gone : Bool)
    (stored : Std.U64) (hNz : stored ≠ 0#u64)
    (hGet : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok (some stored))
    (hExists : hostControllerTryAccountExists controller stored = ok (.Ok (.Ok true)))
    (bHas : Bool) (hHas : hostPersistentHas (defindex_strategy.DataKey.VaultAccount vault) = ok bHas) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = ok stored := by
  unfold defindex_strategy.resolve_vault_account defindex_strategy.extend_vault_account_ttl
  cases bHas <;> simp_defindex [hGet, hExists, hHas, hNz]

theorem resolve_vault_account_gone_returns_zero (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : entrypoints_soroban_sdk_aeneas_shim.Address) (clear_if_gone : Bool)
    (stored : Std.U64) (hNz : stored ≠ 0#u64)
    (hGet : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok (some stored))
    (hGone : hostControllerTryAccountExists controller stored = ok (.Ok (.Ok false))) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = ok 0#u64 := by
  unfold defindex_strategy.resolve_vault_account defindex_strategy.clear_vault_account
  cases clear_if_gone <;> simp_defindex [hGet, hGone, hNz]

theorem resolve_vault_account_lookup_decode_error_fails_closed (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : entrypoints_soroban_sdk_aeneas_shim.Address) (clear_if_gone : Bool)
    (stored : Std.U64) (hNz : stored ≠ 0#u64) (err : entrypoints_soroban_sdk_aeneas_shim.ConversionError)
    (hGet : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok (some stored))
    (hErr : hostControllerTryAccountExists controller stored = ok (.Ok (.Err err))) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = fail .panic := by
  unfold defindex_strategy.resolve_vault_account; simp_defindex [hGet, hErr, hNz]

theorem resolve_vault_account_lookup_invoke_error_fails_closed (env : entrypoints_soroban_sdk_aeneas_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : entrypoints_soroban_sdk_aeneas_shim.Address) (clear_if_gone : Bool)
    (stored : Std.U64) (hNz : stored ≠ 0#u64)
    (err : core.result.Result entrypoints_soroban_sdk_aeneas_shim.Error entrypoints_soroban_sdk_aeneas_shim.InvokeError)
    (hGet : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok (some stored))
    (hErr : hostControllerTryAccountExists controller stored = ok (.Err err)) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = fail .panic := by
  unfold defindex_strategy.resolve_vault_account; simp_defindex [hGet, hErr, hNz]

theorem vault_account_storage_ops_nonvacuous :
    defindex_strategy.clear_vault_account () 99 = ok () ∧
    defindex_strategy.set_vault_account () 99 42#u64 = ok () := by
  unfold defindex_strategy.clear_vault_account defindex_strategy.set_vault_account
  constructor <;> simp_defindex []

theorem defindex_strategy_concrete_witness
    (hcfg : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config =
      ok (some { hub_id := 1#u32, spoke_id := 2#u32, asset := 10, controller := 20, pool := 30 }))
    (hacc : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount 99) = ok (some 42#u64))
    (hex : hostControllerTryAccountExists 20 42#u64 = ok (.Ok (.Ok true)))
    (hhas : hostPersistentHas (defindex_strategy.DataKey.VaultAccount 99) = ok true) :
    defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset () = ok (.Ok 10) ∧
    defindex_strategy.resolve_vault_account () 20 99 true = ok 42#u64 :=
  ⟨strategy_asset_initialized () _ hcfg,
   resolve_vault_account_exists_returns_id () 20 99 true 42#u64 (by decide) hacc hex true hhas⟩

end EntrypointsAeneas.Proofs.DeFindex
