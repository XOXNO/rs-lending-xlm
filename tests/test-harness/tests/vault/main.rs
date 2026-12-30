//! Vault suite. Runs the vault and its factory against the real controller,
//! pool, and position NFT.

extern crate std;

mod access;
mod apr;
mod attacks;
mod bot;
mod factory;
mod fees;
mod flows;
mod gate;
mod helpers;
mod hostile_inputs;
mod markets;
mod providers;
mod timelock;

#[path = "../fuzz/config.rs"]
mod vault_cases;
