/-
Formal proofs directly against the Aeneas-extracted `contracts/defindex-strategy/src/lib.rs`:
- `defindex_strategy.config`
- `defindex_strategy.Strategy.asset` (`<Strategy as DeFindexStrategyTrait>::asset`)
- `defindex_strategy.resolve_vault_account`
- `defindex_strategy.set_vault_account` / `clear_vault_account` / `extend_vault_account_ttl`
-/
import EntrypointsAeneas.Proofs.HostBridge

open Aeneas Aeneas.Std Result
open entrypoints_aeneas
open EntrypointsAeneas.Proofs.HostBridge

namespace EntrypointsAeneas.Proofs.DeFindex

private theorem ttl_threshold_user_ok :
    common.constants.shared.TTL_THRESHOLD_USER = ok 518400#u32 := by
  unfold common.constants.shared.TTL_THRESHOLD_USER common.constants.shared.TTL_THRESHOLD_USER_DAYS
    common.constants.shared.ONE_DAY_LEDGERS
  exact u32_mul_ok _ _ _ (by decide)

private theorem ttl_bump_user_ok :
    common.constants.shared.TTL_BUMP_USER = ok 2073600#u32 := by
  unfold common.constants.shared.TTL_BUMP_USER common.constants.shared.TTL_BUMP_USER_DAYS
    common.constants.shared.ONE_DAY_LEDGERS
  exact u32_mul_ok _ _ _ (by decide)

open Lean.Parser.Tactic in
local macro "simp_defindex" "[" extra:simpLemma,* "]" : tactic =>
  `(tactic| simp [aeneas_entrypoints_shim.Env.storage, aeneas_entrypoints_shim.Storage.instance,
    aeneas_entrypoints_shim.Storage.persistent,
    aeneas_entrypoints_shim.Address.Insts.CoreCloneClone.clone,
    aeneas_entrypoints_shim.Instance.get, aeneas_entrypoints_shim.Persistent.get,
    aeneas_entrypoints_shim.Persistent.has, aeneas_entrypoints_shim.Persistent.set,
    aeneas_entrypoints_shim.Persistent.remove, aeneas_entrypoints_shim.Persistent.extend_ttl,
    controller_interface.ControllerClient.try_account_exists,
    core.option.Option.ok_or, core.option.Option.unwrap_or, lift, $extra,*])

/-- `config` returns `Err(NotInitialized)` whenever `DataKey::Config` is absent
from instance storage. -/
theorem config_missing_returns_not_initialized (env : aeneas_entrypoints_shim.Env)
    (hNone : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config = ok none) :
    defindex_strategy.config env =
      ok (.Err defindex_strategy.DeFindexStrategyError.NotInitialized) := by
  unfold defindex_strategy.config
  simp_defindex [hNone]

/-- `config` returns `Ok(cfg)` whenever `DataKey::Config` is present. -/
theorem config_present_returns_ok (env : aeneas_entrypoints_shim.Env)
    (cfg : defindex_strategy.Config)
    (hSome : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config = ok (some cfg)) :
    defindex_strategy.config env = ok (.Ok cfg) := by
  unfold defindex_strategy.config
  simp_defindex [hSome]

/-- `Strategy::asset` fails closed with `Err(NotInitialized)` if uninitialized. -/
theorem strategy_asset_uninitialized (env : aeneas_entrypoints_shim.Env)
    (hNone : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config = ok none) :
    defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset env =
      ok (.Err defindex_strategy.DeFindexStrategyError.NotInitialized) := by
  unfold defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset
  rw [renew_instance_ok env, bind_ok, config_missing_returns_not_initialized env hNone]
  simp [core.result.Result.Insts.CoreOpsTry.branch,
    core.result.Result.Insts.CoreOpsTry_traitFromResidualResult.from_residual]

/-- `Strategy::asset` returns `Ok(cfg.asset)` when initialized. -/
theorem strategy_asset_initialized (env : aeneas_entrypoints_shim.Env)
    (cfg : defindex_strategy.Config)
    (hSome : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config = ok (some cfg)) :
    defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset env =
      ok (.Ok cfg.asset) := by
  unfold defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset
  rw [renew_instance_ok env, bind_ok, config_present_returns_ok env cfg hSome]
  simp [core.result.Result.Insts.CoreOpsTry.branch]

/-- `resolve_vault_account` returns `0` immediately when no vault mapping is stored
(without invoking the controller). -/
theorem resolve_vault_account_missing_returns_zero
    (env : aeneas_entrypoints_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : aeneas_entrypoints_shim.Address) (clear_if_gone : Bool)
    (hNone : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok none) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = ok 0#u64 := by
  unfold defindex_strategy.resolve_vault_account
  simp_defindex [hNone]

/-- `resolve_vault_account` returns `stored` when the stored id is nonzero and the
controller confirms `Ok(Ok(true))` (while extending TTL when present). -/
theorem resolve_vault_account_exists_returns_id
    (env : aeneas_entrypoints_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : aeneas_entrypoints_shim.Address) (clear_if_gone : Bool)
    (stored : Std.U64) (hNz : stored ≠ 0#u64)
    (hGet : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok (some stored))
    (hExists : hostControllerTryAccountExists controller stored = ok (.Ok (.Ok true)))
    (bHas : Bool)
    (hHas : hostPersistentHas (defindex_strategy.DataKey.VaultAccount vault) = ok bHas) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = ok stored := by
  unfold defindex_strategy.resolve_vault_account defindex_strategy.extend_vault_account_ttl
  cases bHas <;>
    simp_defindex [ttl_threshold_user_ok, ttl_bump_user_ok, hGet, hExists, hHas, hNz]

/-- `resolve_vault_account` returns `0` ONLY when the controller explicitly confirms
`Ok(Ok(false))`. -/
theorem resolve_vault_account_gone_returns_zero
    (env : aeneas_entrypoints_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : aeneas_entrypoints_shim.Address) (clear_if_gone : Bool)
    (stored : Std.U64) (hNz : stored ≠ 0#u64)
    (hGet : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok (some stored))
    (hGone : hostControllerTryAccountExists controller stored = ok (.Ok (.Ok false))) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = ok 0#u64 := by
  unfold defindex_strategy.resolve_vault_account defindex_strategy.clear_vault_account
  cases clear_if_gone <;> simp_defindex [hGet, hGone, hNz]

/-- **Fail-closed vault mapping protection**: when a nonzero account id is stored and
the controller lookup returns a decode error `Ok(Err(_))` or invoke error `Err(_)`,
`resolve_vault_account` aborts (`fail .panic`) rather than clearing or zeroing the mapping. -/
theorem resolve_vault_account_lookup_decode_error_fails_closed
    (env : aeneas_entrypoints_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : aeneas_entrypoints_shim.Address) (clear_if_gone : Bool)
    (stored : Std.U64) (hNz : stored ≠ 0#u64)
    (err : aeneas_entrypoints_shim.Error)
    (hGet : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok (some stored))
    (hErr : hostControllerTryAccountExists controller stored = ok (.Ok (.Err err))) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = fail .panic := by
  unfold defindex_strategy.resolve_vault_account
  simp_defindex [hGet, hErr, hNz]

theorem resolve_vault_account_lookup_invoke_error_fails_closed
    (env : aeneas_entrypoints_shim.Env)
    (controller : controller_interface.ControllerClient)
    (vault : aeneas_entrypoints_shim.Address) (clear_if_gone : Bool)
    (stored : Std.U64) (hNz : stored ≠ 0#u64)
    (err : core.result.Result aeneas_entrypoints_shim.Error aeneas_entrypoints_shim.Error)
    (hGet : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount vault) = ok (some stored))
    (hErr : hostControllerTryAccountExists controller stored = ok (.Err err)) :
    defindex_strategy.resolve_vault_account env controller vault clear_if_gone = fail .panic := by
  unfold defindex_strategy.resolve_vault_account
  simp_defindex [hGet, hErr, hNz]

/-! ## Concrete Non-Vacuity Witnesses -/

/-- Unconditional non-vacuity witness for `clear_vault_account` and
`set_vault_account` on concrete vault address `99` and account id `42`. -/
theorem vault_account_storage_ops_nonvacuous :
    defindex_strategy.clear_vault_account () 99 = ok () ∧
    defindex_strategy.set_vault_account () 99 42#u64 = ok () := by
  constructor
  · unfold defindex_strategy.clear_vault_account
    simp_defindex []
  · unfold defindex_strategy.set_vault_account
    simp_defindex [ttl_threshold_user_ok, ttl_bump_user_ok]

/-- Concrete instantiation witness for `Strategy::asset` and
`resolve_vault_account` on concrete `Config` (hub 1, spoke 2, asset 10,
controller 20, pool 30) and vault 99 -> account 42. -/
theorem defindex_strategy_concrete_witness
    (hcfg : hostInstanceGet defindex_strategy.Config defindex_strategy.DataKey.Config =
      ok (some { hub_id := 1#u32, spoke_id := 2#u32, asset := 10, controller := 20, pool := 30 }))
    (hacc : hostPersistentGet Std.U64 (defindex_strategy.DataKey.VaultAccount 99) =
      ok (some 42#u64))
    (hex : hostControllerTryAccountExists 20 42#u64 = ok (.Ok (.Ok true)))
    (hhas : hostPersistentHas (defindex_strategy.DataKey.VaultAccount 99) = ok true) :
    defindex_strategy.Strategy.Insts.Defindex_strategyDeFindexStrategyTrait.asset () =
      ok (.Ok 10) ∧
    defindex_strategy.resolve_vault_account () 20 99 true = ok 42#u64 :=
  ⟨strategy_asset_initialized () _ hcfg,
   resolve_vault_account_exists_returns_id () 20 99 true 42#u64 (by decide) hacc hex true hhas⟩

end EntrypointsAeneas.Proofs.DeFindex
