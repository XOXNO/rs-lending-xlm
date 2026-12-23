//! Authorization and configuration guards for the vault factory.

use soroban_sdk::{assert_with_error, panic_with_error, Env};

use crate::errors::FactoryError;
use crate::storage::{self, DataKey, FactoryConfig};
use crate::types::DeployVaultParams;

/// Panics with [`FactoryError::AlreadyInitialized`] if the factory is already initialized.
pub(crate) fn require_not_initialized(env: &Env) {
    if storage::has_instance(env, &DataKey::Config) {
        panic_with_error!(env, FactoryError::AlreadyInitialized);
    }
}

/// Loads [`FactoryConfig`] and enforces `cfg.admin.require_auth()`.
pub(crate) fn require_admin(env: &Env) -> FactoryConfig {
    let cfg = storage::get_config(env);
    cfg.admin.require_auth();
    cfg
}

/// Validates basic deployment bounds before invoking the deployer.
pub(crate) fn validate_deploy_params(env: &Env, params: &DeployVaultParams) {
    assert_with_error!(
        env,
        params.tvl_cap >= 0 && params.min_idle_reserve >= 0,
        FactoryError::InvalidConfig
    );
}
