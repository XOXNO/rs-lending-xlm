#![no_std]
//! Access gate for vaults. It answers `verify_identity(account)` by calling the
//! checks in its storage. Each check names a contract, a function, and the
//! fixed arguments, so any identity system can decide without new code.
//!
//! A vault holds assets, so it must not call a function that an operator
//! chose. This contract makes those calls instead. It holds no assets and no
//! role, so a wrong check can only refuse or admit an account.

mod constants;
mod errors;
mod events;
mod storage;
mod types;
mod validation;

pub use constants::MAX_CHECKS;
pub use errors::GateError;
pub use events::GateUpdated;
pub use types::{Check, GateConfig};

use common::ttl::renew_instance;
use soroban_sdk::{
    assert_with_error, contract, contractimpl, contractmeta, panic_with_error, Address, Env,
    Executable, IntoVal, Val,
};
use vault_interface::Gate;

use crate::storage::{load, save};
use crate::validation::validate_config;

contractmeta!(key = "name", val = "XOXNO Vault Gate");
contractmeta!(key = "binver", val = env!("CARGO_PKG_VERSION"));

#[contract]
pub struct XoxnoVaultGate;

#[contractimpl]
impl XoxnoVaultGate {
    pub fn __constructor(e: Env, config: GateConfig) {
        validate_config(&e, &config);
        save(&e, config);
    }

    /// Replaces the checks and the admin. Admin only.
    pub fn set_config(e: Env, config: GateConfig) {
        let current = load(&e)
            .admin
            .unwrap_or_else(|| panic_with_error!(&e, GateError::Fixed));
        current.require_auth();
        if let Some(next) = &config.admin {
            if *next != current {
                next.require_auth();
            }
        }
        validate_config(&e, &config);
        save(&e, config);
    }

    pub fn get_config(e: Env) -> GateConfig {
        load(&e)
    }
}

#[contractimpl]
impl Gate for XoxnoVaultGate {
    /// Fails unless every check admits `account`.
    fn verify_identity(e: Env, account: Address) {
        renew_instance(&e);
        for check in load(&e).checks.iter() {
            run(&e, check, &account);
        }
    }
}

fn run(e: &Env, check: Check, account: &Address) {
    if let Some(pinned) = check.wasm_hash {
        let same = check.contract.executable() == Some(Executable::Wasm(pinned));
        assert_with_error!(e, same, GateError::CodeChanged);
    }
    let mut args = check.args;
    args.insert(check.account_index, account.to_val());
    let result: Val = e.invoke_contract(&check.contract, &check.function, args);
    let admitting: Val = match check.returns {
        Some(value) => value.into_val(e),
        None => ().into_val(e),
    };
    let admitted = result.get_payload() == admitting.get_payload();
    assert_with_error!(e, admitted, GateError::Refused);
}
