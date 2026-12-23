#![no_std]
//! # Vault Factory contract
//!
//! Soroban factory contract that deploys [`xoxno-vault`] instances using a
//! configured WASM hash and an immutable protocol controller address.
//!
//! ## Architecture
//!
//! | Layer | Role |
//! |-------|------|
//! | [`XoxnoVaultFactory`] | Thin public entrypoints delegating to `ops` and `views` |
//! | `ops` | State-machine mutations (`init`, `deploy_vault`, `set_wasm_hash`) |
//! | `types` | Typed deployment bundle (`DeployVaultParams`, `Roles`, `FeeConfig`, `RateLimits`) |
//! | `guards` | Initialization, admin auth, and deployment parameter validation |
//! | `storage` | Generic `read_instance`/`write_instance` access and TTL renewal |
//! | `events` | `VaultDeployedEvent` and `WasmHashUpdatedEvent` emitters |
//! | `views` | Read-only config and vault registry queries |
//! | `errors` | Typed [`FactoryError`] codes |

mod errors;
mod events;
mod guards;
mod ops;
mod storage;
mod types;
mod views;

#[cfg(test)]
mod test;

pub use errors::FactoryError;
pub use storage::{DataKey, FactoryConfig};
pub use types::{BucketLimit, DeployVaultParams, FeeConfig, RateLimits, Roles};

use soroban_sdk::{contract, contractimpl, contractmeta, Address, BytesN, Env, Vec};

contractmeta!(key = "name", val = "Vault Factory");
contractmeta!(key = "binver", val = env!("CARGO_PKG_VERSION"));
contractmeta!(
    key = "repo",
    val = "https://github.com/xoxno/rs-lending-xlm"
);

/// Deployed vault factory instance.
#[contract]
pub struct XoxnoVaultFactory;

#[contractimpl]
impl XoxnoVaultFactory {
    /// Initializes the factory with its admin, protocol admin, immutable
    /// controller address, and vault WASM hash. Panics with
    /// [`FactoryError::AlreadyInitialized`] if called more than once.
    pub fn __constructor(
        env: Env,
        admin: Address,
        protocol_admin: Address,
        controller: Address,
        vault_wasm_hash: BytesN<32>,
    ) {
        ops::init(&env, admin, protocol_admin, controller, vault_wasm_hash);
    }

    /// Deploys a new vault contract using the stored `vault_wasm_hash` and
    /// `controller`, records its address in the factory registry, and emits
    /// [`events::VaultDeployedEvent`].
    pub fn deploy_vault(env: Env, deployer: Address, params: DeployVaultParams) -> Address {
        ops::deploy_vault(&env, deployer, params)
    }

    /// Updates the vault WASM hash used for future deployments. Admin-only.
    pub fn set_wasm_hash(env: Env, new_hash: BytesN<32>) {
        ops::set_wasm_hash(&env, new_hash);
    }

    /// Returns the current [`FactoryConfig`].
    pub fn get_config(env: Env) -> FactoryConfig {
        views::get_config(&env)
    }

    /// Returns all deployed vault addresses in deployment order.
    pub fn get_vaults(env: Env) -> Vec<Address> {
        views::get_vaults(&env)
    }

    /// Returns the total number of vaults deployed by this factory.
    pub fn get_vault_count(env: Env) -> u32 {
        views::get_vault_count(&env)
    }
}
