//! Generic instance storage access, factory configuration, and TTL renewal.

use soroban_sdk::{
    contracttype, panic_with_error, Address, BytesN, Env, IntoVal, TryFromVal, Val, Vec,
};

use crate::errors::FactoryError;

const TTL_THRESHOLD_INSTANCE: u32 = 518_400;
const TTL_BUMP_INSTANCE: u32 = 2_073_600;

/// Global factory configuration stored in instance storage.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FactoryConfig {
    pub admin: Address,
    pub protocol_admin: Address,
    pub controller: Address,
    pub vault_wasm_hash: BytesN<32>,
}

/// Instance storage keys for the vault factory.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum DataKey {
    Config,
    Vaults,
}

/// Extends the factory contract's instance storage TTL.
pub(crate) fn bump_instance(env: &Env) {
    env.storage()
        .instance()
        .extend_ttl(TTL_THRESHOLD_INSTANCE, TTL_BUMP_INSTANCE);
}

/// Returns `true` if `key` is present in instance storage.
pub(crate) fn has_instance(env: &Env, key: &DataKey) -> bool {
    env.storage().instance().has(key)
}

/// Reads an optional value of type `T` from instance storage.
pub(crate) fn read_instance<T: TryFromVal<Env, Val>>(env: &Env, key: &DataKey) -> Option<T> {
    env.storage().instance().get(key)
}

/// Reads a value of type `T` from instance storage, or returns `default`.
pub(crate) fn read_instance_or<T: TryFromVal<Env, Val>>(
    env: &Env,
    key: &DataKey,
    default: T,
) -> T {
    read_instance(env, key).unwrap_or(default)
}

/// Writes a value of type `T` to instance storage and renews instance TTL.
pub(crate) fn write_instance<T: IntoVal<Env, Val>>(env: &Env, key: &DataKey, val: &T) {
    env.storage().instance().set(key, val);
    bump_instance(env);
}

/// Loads [`FactoryConfig`], or panics with [`FactoryError::NotInitialized`].
pub(crate) fn get_config(env: &Env) -> FactoryConfig {
    read_instance(env, &DataKey::Config)
        .unwrap_or_else(|| panic_with_error!(env, FactoryError::NotInitialized))
}

/// Returns all deployed vault addresses in deployment order.
pub(crate) fn get_vaults(env: &Env) -> Vec<Address> {
    read_instance_or(env, &DataKey::Vaults, Vec::new(env))
}
