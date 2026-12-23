//! State-machine operations for factory initialization, vault deployment, and
//! admin configuration updates (`load -> validate -> process -> execute -> commit -> emit`).

use soroban_sdk::{Address, BytesN, ContractExecutable, Env, IntoVal, Val, Vec};

use crate::events;
use crate::guards;
use crate::storage::{self, DataKey, FactoryConfig};
use crate::types::DeployVaultParams;

/// Initializes factory configuration and empty vault registry.
pub(crate) fn init(
    env: &Env,
    admin: Address,
    protocol_admin: Address,
    controller: Address,
    vault_wasm_hash: BytesN<32>,
) {
    // 1. Validate
    guards::require_not_initialized(env);

    // 2. Commit
    storage::write_instance(
        env,
        &DataKey::Config,
        &FactoryConfig {
            admin,
            protocol_admin,
            controller,
            vault_wasm_hash,
        },
    );
    storage::write_instance(env, &DataKey::Vaults, &Vec::<Address>::new(env));
}

/// Deploys a new vault instance, registers it, and emits [`events::VaultDeployedEvent`].
pub(crate) fn deploy_vault(env: &Env, deployer: Address, params: DeployVaultParams) -> Address {
    // 1. Load & validate
    deployer.require_auth();
    let cfg = storage::get_config(env);
    guards::validate_deploy_params(env, &params);

    // 2. Process
    let args = build_constructor_args(env, &cfg.controller, &cfg.protocol_admin, &params);

    // 3. Execute
    let vault_addr = env
        .deployer()
        .with_current_contract(params.salt)
        .deploy_contract(ContractExecutable::Wasm(cfg.vault_wasm_hash), args);

    // 4. Commit
    let mut vaults = storage::get_vaults(env);
    vaults.push_back(vault_addr.clone());
    storage::write_instance(env, &DataKey::Vaults, &vaults);

    // 5. Emit
    events::emit_vault_deployed(
        env,
        deployer,
        vault_addr.clone(),
        params.asset,
        params.name,
        params.symbol,
    );

    vault_addr
}

/// Updates the vault WASM hash and emits [`events::WasmHashUpdatedEvent`].
pub(crate) fn set_wasm_hash(env: &Env, new_hash: BytesN<32>) {
    // 1. Load & validate
    let mut cfg = guards::require_admin(env);

    // 2. Process
    let old_hash = cfg.vault_wasm_hash.clone();
    cfg.vault_wasm_hash = new_hash.clone();

    // 3. Commit
    storage::write_instance(env, &DataKey::Config, &cfg);

    // 4. Emit
    events::emit_wasm_hash_updated(env, cfg.admin, old_hash, new_hash);
}

/// Encodes `XoxnoVault::__constructor` arguments in exact parameter order,
/// pinning both `controller` and `roles.protocol_admin` to factory config.
pub(crate) fn build_constructor_args(
    env: &Env,
    controller: &Address,
    protocol_admin: &Address,
    params: &DeployVaultParams,
) -> Vec<Val> {
    let mut pinned_roles = params.roles.clone();
    pinned_roles.protocol_admin = protocol_admin.clone();

    let mut args: Vec<Val> = Vec::new(env);
    args.push_back(params.name.clone().into_val(env));
    args.push_back(params.symbol.clone().into_val(env));
    args.push_back(params.asset.clone().into_val(env));
    args.push_back(controller.clone().into_val(env));
    args.push_back(params.decimals.into_val(env));
    args.push_back(params.decimals_offset.into_val(env));
    args.push_back(pinned_roles.into_val(env));
    args.push_back(params.fee_config.clone().into_val(env));
    args.push_back(params.rate_limits.clone().into_val(env));
    args.push_back(params.tvl_cap.into_val(env));
    args.push_back(params.min_idle_reserve.into_val(env));
    args.push_back(params.timelock_delay.into_val(env));
    args.push_back(params.whitelist_enabled.into_val(env));
    args
}
