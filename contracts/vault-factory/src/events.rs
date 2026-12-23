//! Factory events emitted on vault deployment and WASM hash updates.

use soroban_sdk::{contractevent, Address, BytesN, Env, String};

/// Emitted when a new vault contract is deployed by the factory.
#[contractevent(topics = ["factory", "vault_deployed"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct VaultDeployedEvent {
    pub deployer: Address,
    pub vault: Address,
    pub asset: Address,
    pub name: String,
    pub symbol: String,
}

/// Emitted when the factory admin updates the vault WASM hash.
#[contractevent(topics = ["factory", "wasm_hash_updated"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct WasmHashUpdatedEvent {
    pub admin: Address,
    pub old_hash: BytesN<32>,
    pub new_hash: BytesN<32>,
}

/// Emits [`VaultDeployedEvent`].
pub(crate) fn emit_vault_deployed(
    env: &Env,
    deployer: Address,
    vault: Address,
    asset: Address,
    name: String,
    symbol: String,
) {
    VaultDeployedEvent {
        deployer,
        vault,
        asset,
        name,
        symbol,
    }
    .publish(env);
}

/// Emits [`WasmHashUpdatedEvent`].
pub(crate) fn emit_wasm_hash_updated(
    env: &Env,
    admin: Address,
    old_hash: BytesN<32>,
    new_hash: BytesN<32>,
) {
    WasmHashUpdatedEvent {
        admin,
        old_hash,
        new_hash,
    }
    .publish(env);
}
