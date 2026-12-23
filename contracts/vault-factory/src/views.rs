//! Read-only queries for factory configuration and deployed vaults.

use soroban_sdk::{Address, Env, Vec};

use crate::storage::{self, FactoryConfig};

/// Returns the current [`FactoryConfig`].
pub(crate) fn get_config(env: &Env) -> FactoryConfig {
    storage::get_config(env)
}

/// Returns all deployed vault addresses in deployment order.
pub(crate) fn get_vaults(env: &Env) -> Vec<Address> {
    storage::get_vaults(env)
}

/// Returns the total number of vaults deployed by this factory.
pub(crate) fn get_vault_count(env: &Env) -> u32 {
    storage::get_vaults(env).len()
}
