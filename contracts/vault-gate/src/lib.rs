#![no_std]
//! Access gate for vaults. It answers `verify_identity(account)` by calling the
//! checks in its storage. Each check names a contract, a function, and the
//! fixed arguments, so any identity system can decide without new code.
//!
//! A vault holds assets, so it must not call a function that an operator
//! chose. This contract makes those calls instead. It holds no assets and no
//! role, so a wrong check can only refuse or admit an account.

use common::ttl::renew_instance;
use soroban_sdk::{
    assert_with_error, contract, contracterror, contractevent, contractimpl, contractmeta,
    contracttype, panic_with_error, Address, BytesN, Env, Executable, IntoVal, Symbol, Val, Vec,
};
use vault_interface::Gate;

contractmeta!(key = "name", val = "XOXNO Vault Gate");
contractmeta!(key = "binver", val = env!("CARGO_PKG_VERSION"));

pub const MAX_CHECKS: u32 = 4;

/// One call that decides on an account.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Check {
    pub contract: Address,
    /// Refuses every account when the code of `contract` has another hash.
    pub wasm_hash: Option<BytesN<32>>,
    pub function: Symbol,
    /// Fixed arguments, without the account.
    pub args: Vec<Val>,
    /// Position of the account among the arguments.
    pub account_index: u32,
    /// Result that admits the account. `None` is a function that returns
    /// nothing and fails for a refused account.
    pub returns: Option<bool>,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct GateConfig {
    /// `None` fixes the checks forever.
    pub admin: Option<Address>,
    /// An account must pass all of them.
    pub checks: Vec<Check>,
}

#[contracttype]
enum Key {
    Config,
}

#[contracterror]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum GateError {
    /// No checks, too many checks, or an account position past the arguments.
    InvalidConfig = 961,
    /// The gate has no admin.
    Fixed = 962,
    /// The code of a checked contract is not the pinned code.
    CodeChanged = 963,
    /// A check did not return the admitting result.
    Refused = 964,
}

#[contractevent(topics = ["gate", "config"])]
pub struct GateUpdated {
    pub config: GateConfig,
}

#[contract]
pub struct XoxnoVaultGate;

#[contractimpl]
impl XoxnoVaultGate {
    pub fn __constructor(e: Env, config: GateConfig) {
        save(&e, config);
    }

    /// Replaces the checks and the admin. Admin only.
    pub fn set_config(e: Env, config: GateConfig) {
        load(&e)
            .admin
            .unwrap_or_else(|| panic_with_error!(&e, GateError::Fixed))
            .require_auth();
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

fn load(e: &Env) -> GateConfig {
    e.storage()
        .instance()
        .get(&Key::Config)
        .unwrap_or_else(|| panic_with_error!(e, GateError::InvalidConfig))
}

fn save(e: &Env, config: GateConfig) {
    let valid = (1..=MAX_CHECKS).contains(&config.checks.len())
        && config
            .checks
            .iter()
            .all(|check| check.account_index <= check.args.len());
    assert_with_error!(e, valid, GateError::InvalidConfig);
    renew_instance(e);
    e.storage().instance().set(&Key::Config, &config);
    GateUpdated { config }.publish(e);
}
