//! Gate configuration types.

use soroban_sdk::{contracttype, Address, BytesN, Symbol, Val, Vec};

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
