//! Factory storage.

use common::ttl::renew_instance;
use common::validation::expect_invariant;
use soroban_sdk::{contracttype, Env};

use crate::events::ConfigUpdated;
use crate::types::FactoryConfig;

#[contracttype]
enum Key {
    Config,
}

pub(crate) fn load(e: &Env) -> FactoryConfig {
    expect_invariant(e, e.storage().instance().get(&Key::Config))
}

pub(crate) fn save(e: &Env, config: FactoryConfig) {
    let fee = &config.protocol.fee;
    // Match the constructor limits before publishing defaults for future vaults.
    soroban_sdk::assert_with_error!(
        e,
        fee.share_bps <= 10_000 && fee.perf_floor_bps <= 3_000,
        soroban_sdk::Error::from_contract_error(902)
    );
    renew_instance(e);
    e.storage().instance().set(&Key::Config, &config);
    ConfigUpdated { config }.publish(e);
}
