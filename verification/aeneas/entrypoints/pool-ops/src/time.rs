//! Opaque stand-in for `contracts/pool/src/time.rs`.
use soroban_sdk::Env;

pub(crate) fn now_ms(_env: &Env) -> u64 {
    unimplemented!("ledger time")
}
