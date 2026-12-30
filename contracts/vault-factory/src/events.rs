//! Factory events.

use soroban_sdk::{contractevent, Address};

use crate::types::FactoryConfig;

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
