//! Checks on the gate configuration.

use soroban_sdk::{assert_with_error, Env};

use crate::constants::MAX_CHECKS;
use crate::errors::GateError;
use crate::types::GateConfig;

pub(crate) fn validate_config(e: &Env, config: &GateConfig) {
    let valid = (1..=MAX_CHECKS).contains(&config.checks.len())
        && config
            .checks
            .iter()
            .all(|check| check.account_index <= check.args.len());
    assert_with_error!(e, valid, GateError::InvalidConfig);
}
