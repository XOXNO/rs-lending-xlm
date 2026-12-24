//! Factory configuration.

use soroban_sdk::{contracttype, Address, BytesN};
use vault_interface::ProtocolConfig;

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FactoryConfig {
    pub admin: Address,
    pub vault_wasm_hash: BytesN<32>,
    pub protocol: ProtocolConfig,
}
