#![no_std]
//! Deploys vaults with the controller, protocol admin, and protocol fee
//! pinned. Deployment is permissionless, so `VaultDeployed` proves only the
//! code and these pinned values. It does not endorse the vault's operators.

mod events;
mod storage;
mod types;

pub use events::{ConfigUpdated, VaultDeployed};
pub use types::FactoryConfig;

use common::ttl::renew_instance;
use soroban_sdk::{
    contract, contractimpl, contractmeta, xdr::ToXdr, Address, BytesN, ContractExecutable, Env,
};
use vault_interface::VaultParams;

use crate::storage::{load, save};

contractmeta!(key = "name", val = "XOXNO Vault Factory");
contractmeta!(key = "binver", val = env!("CARGO_PKG_VERSION"));

#[contract]
pub struct XoxnoVaultFactory;

#[contractimpl]
impl XoxnoVaultFactory {
    pub fn __constructor(e: Env, config: FactoryConfig) {
        save(&e, config);
    }

    /// Deploys a vault. The address depends on `deployer` and `salt`, so no
    /// other deployer can take it first.
    pub fn deploy_vault(
        e: Env,
        deployer: Address,
        salt: BytesN<32>,
        params: VaultParams,
    ) -> Address {
        deployer.require_auth();
        renew_instance(&e);
        let config = load(&e);
        let salt = e.crypto().sha256(&(deployer.clone(), salt).to_xdr(&e));
        let asset = params.asset.clone();
        let vault = e.deployer().with_current_contract(salt).deploy_contract(
            ContractExecutable::Wasm(config.vault_wasm_hash),
            (params, config.protocol),
        );
        VaultDeployed {
            deployer,
            asset,
            vault: vault.clone(),
        }
        .publish(&e);
        vault
    }

    /// Replaces the configuration of later vaults, including the admin.
    /// Admin only. Deployed vaults do not change.
    pub fn set_config(e: Env, config: FactoryConfig) {
        let current = load(&e).admin;
        current.require_auth();
        if current != config.admin {
            config.admin.require_auth();
        }
        save(&e, config);
    }

    pub fn get_config(e: Env) -> FactoryConfig {
        load(&e)
    }
}
