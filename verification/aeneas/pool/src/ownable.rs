//! Pool extraction of the production OpenZeppelin owner prelude.
use soroban_sdk::{contracttype, panic_with_error, Address, Env};

#[contracttype]
pub enum OwnableStorageKey {
    Owner,
    PendingOwner,
}

#[derive(Copy, Clone)]
#[repr(u32)]
pub enum OwnableError {
    OwnerNotSet = 2100,
}

pub fn get_owner(e: &Env) -> Option<Address> {
    e.storage().instance().get::<_, Address>(&OwnableStorageKey::Owner)
}

pub fn enforce_owner_auth(e: &Env) -> Address {
    let Some(owner) = get_owner(e) else {
        panic_with_error!(e, OwnableError::OwnerNotSet);
    };
    owner.require_auth();
    owner
}
