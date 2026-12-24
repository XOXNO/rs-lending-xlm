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
    renew_instance(e);
    e.storage().instance().set(&Key::Config, &config);
    ConfigUpdated { config }.publish(e);
}
