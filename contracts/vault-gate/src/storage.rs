//! Gate storage.

use common::ttl::renew_instance;
use common::validation::expect_invariant;
use soroban_sdk::{contracttype, Env};

use crate::events::GateUpdated;
use crate::types::GateConfig;

#[contracttype]
enum Key {
    Config,
}

pub(crate) fn load(e: &Env) -> GateConfig {
    expect_invariant(e, e.storage().instance().get(&Key::Config))
}

pub(crate) fn save(e: &Env, config: GateConfig) {
    renew_instance(e);
    e.storage().instance().set(&Key::Config, &config);
    GateUpdated { config }.publish(e);
}
