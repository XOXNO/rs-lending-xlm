#![no_std]
//! Deploys vaults with the controller, protocol admin, and protocol fee
//! pinned. Deployment is permissionless, so `VaultDeployed` proves only the
//! code and these pinned values. It does not endorse the vault's operators.

use common::ttl::renew_instance;
use soroban_sdk::{
    contract, contracterror, contractevent, contractimpl, contractmeta, contracttype,
    panic_with_error, xdr::ToXdr, Address, BytesN, ContractExecutable, Env,
};
use vault_interface::{ProtocolConfig, VaultParams};

contractmeta!(key = "name", val = "XOXNO Vault Factory");
contractmeta!(key = "binver", val = env!("CARGO_PKG_VERSION"));

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FactoryConfig {
    pub admin: Address,
    pub vault_wasm_hash: BytesN<32>,
    pub protocol: ProtocolConfig,
}

#[contracttype]
enum Key {
    Config,
}

#[contracterror]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum FactoryError {
    NotInitialized = 951,
}

#[contractevent(topics = ["factory", "vault_deployed"])]
pub struct VaultDeployed {
    #[topic]
    pub deployer: Address,
    #[topic]
    pub asset: Address,
    pub vault: Address,
}

#[contractevent(topics = ["factory", "config"])]
pub struct ConfigUpdated {
    pub config: FactoryConfig,
}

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
        load(&e).admin.require_auth();
        save(&e, config);
    }

    pub fn get_config(e: Env) -> FactoryConfig {
        load(&e)
    }
}

fn load(e: &Env) -> FactoryConfig {
    e.storage()
        .instance()
        .get(&Key::Config)
        .unwrap_or_else(|| panic_with_error!(e, FactoryError::NotInitialized))
}

fn save(e: &Env, config: FactoryConfig) {
    renew_instance(e);
    e.storage().instance().set(&Key::Config, &config);
    ConfigUpdated { config }.publish(e);
}
