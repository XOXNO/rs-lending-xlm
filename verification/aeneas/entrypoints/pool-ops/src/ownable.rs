//! Opaque stand-in for `stellar_access::ownable`.
use soroban_sdk::{Address, Env};

pub fn get_owner(_env: &Env) -> Option<Address> {
    unimplemented!("ownable storage")
}
