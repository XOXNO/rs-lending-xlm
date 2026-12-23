//! Lazy, dirty-tracked in-memory working set for vault instance state.
//!
//! [`VaultCache`] loads instance entries on first access, tracks mutations via
//! dirty flags, and flushes only modified entries in [`VaultCache::commit`].
//! Ephemeral CPI results (`pool_address`, `idle_assets`) are also memoized per
//! transaction and invalidated on token/controller state changes.

mod assets;
mod fees;
mod limits;
mod shares;

use soroban_sdk::{Address, Env, IntoVal, Map, TryFromVal, Val, Vec};

use crate::storage::{
    bump_instance, read_instance, read_instance_or, write_instance, FeeConfig, FeeState,
    InstanceKey, MarketSlot, RateLimits, Roles, TokenMeta, VaultConfig,
};

struct Cached<T> {
    val: Option<T>,
    dirty: bool,
}

impl<T> Cached<T> {
    const fn empty() -> Self {
        Self {
            val: None,
            dirty: false,
        }
    }

    fn get_or_load(&mut self, load: impl FnOnce() -> T) -> &T {
        if self.val.is_none() {
            self.val = Some(load());
        }
        self.val.as_ref().unwrap()
    }

    fn mut_or_load(&mut self, load: impl FnOnce() -> T) -> &mut T {
        if self.val.is_none() {
            self.val = Some(load());
        }
        self.dirty = true;
        self.val.as_mut().unwrap()
    }

    fn flush(&mut self, env: &Env, key: &InstanceKey)
    where
        T: IntoVal<Env, Val>,
    {
        if self.dirty {
            if let Some(ref v) = self.val {
                write_instance(env, key, v);
            }
            self.dirty = false;
        }
    }
}

pub(crate) struct VaultCache {
    env: Env,
    now: u64,
    config: Cached<VaultConfig>,
    roles: Cached<Roles>,
    markets: Cached<Vec<MarketSlot>>,
    spoke_accounts: Cached<Map<u32, u64>>,
    fee_config: Cached<FeeConfig>,
    fee_state: Cached<FeeState>,
    rate_limits: Cached<RateLimits>,
    token_meta: Cached<TokenMeta>,
    pool_address: Option<Address>,
    idle_assets: Option<i128>,
}

impl VaultCache {
    /// Creates a mutable working set and extends instance TTL.
    pub(crate) fn new(env: &Env) -> Self {
        bump_instance(env);
        Self::new_view(env)
    }

    /// Creates a read-only working set without extending instance TTL.
    pub(crate) fn new_view(env: &Env) -> Self {
        Self {
            env: env.clone(),
            now: env.ledger().timestamp(),
            config: Cached::empty(),
            roles: Cached::empty(),
            markets: Cached::empty(),
            spoke_accounts: Cached::empty(),
            fee_config: Cached::empty(),
            fee_state: Cached::empty(),
            rate_limits: Cached::empty(),
            token_meta: Cached::empty(),
            pool_address: None,
            idle_assets: None,
        }
    }

    pub(crate) fn env(&self) -> &Env {
        &self.env
    }

    pub(crate) fn now(&self) -> u64 {
        self.now
    }

    fn load_req<T: TryFromVal<Env, Val>>(env: &Env, key: &InstanceKey) -> T {
        read_instance(env, key)
    }

    pub(crate) fn config(&mut self) -> &VaultConfig {
        let env = &self.env;
        self.config
            .get_or_load(|| Self::load_req(env, &InstanceKey::Config))
    }

    pub(crate) fn config_mut(&mut self) -> &mut VaultConfig {
        let env = &self.env;
        self.config
            .mut_or_load(|| Self::load_req(env, &InstanceKey::Config))
    }

    pub(crate) fn roles(&mut self) -> &Roles {
        let env = &self.env;
        self.roles
            .get_or_load(|| Self::load_req(env, &InstanceKey::Roles))
    }

    pub(crate) fn roles_mut(&mut self) -> &mut Roles {
        let env = &self.env;
        self.roles
            .mut_or_load(|| Self::load_req(env, &InstanceKey::Roles))
    }

    pub(crate) fn markets(&mut self) -> &Vec<MarketSlot> {
        let env = &self.env;
        self.markets
            .get_or_load(|| read_instance_or(env, &InstanceKey::Markets, || Vec::new(env)))
    }

    pub(crate) fn markets_mut(&mut self) -> &mut Vec<MarketSlot> {
        let env = &self.env;
        self.markets
            .mut_or_load(|| read_instance_or(env, &InstanceKey::Markets, || Vec::new(env)))
    }

    pub(crate) fn spoke_accounts(&mut self) -> &Map<u32, u64> {
        let env = &self.env;
        self.spoke_accounts
            .get_or_load(|| read_instance_or(env, &InstanceKey::SpokeAccounts, || Map::new(env)))
    }

    pub(crate) fn spoke_accounts_mut(&mut self) -> &mut Map<u32, u64> {
        let env = &self.env;
        self.spoke_accounts
            .mut_or_load(|| read_instance_or(env, &InstanceKey::SpokeAccounts, || Map::new(env)))
    }

    pub(crate) fn fee_config(&mut self) -> &FeeConfig {
        let env = &self.env;
        self.fee_config
            .get_or_load(|| Self::load_req(env, &InstanceKey::FeeConfig))
    }

    pub(crate) fn fee_config_mut(&mut self) -> &mut FeeConfig {
        let env = &self.env;
        self.fee_config
            .mut_or_load(|| Self::load_req(env, &InstanceKey::FeeConfig))
    }

    pub(crate) fn fee_state(&mut self) -> &FeeState {
        let env = &self.env;
        self.fee_state
            .get_or_load(|| Self::load_req(env, &InstanceKey::FeeState))
    }

    pub(crate) fn fee_state_mut(&mut self) -> &mut FeeState {
        let env = &self.env;
        self.fee_state
            .mut_or_load(|| Self::load_req(env, &InstanceKey::FeeState))
    }

    pub(crate) fn rate_limits(&mut self) -> &RateLimits {
        let env = &self.env;
        self.rate_limits
            .get_or_load(|| Self::load_req(env, &InstanceKey::RateLimits))
    }

    pub(crate) fn rate_limits_mut(&mut self) -> &mut RateLimits {
        let env = &self.env;
        self.rate_limits
            .mut_or_load(|| Self::load_req(env, &InstanceKey::RateLimits))
    }

    pub(crate) fn token_meta(&mut self) -> &TokenMeta {
        let env = &self.env;
        self.token_meta
            .get_or_load(|| Self::load_req(env, &InstanceKey::TokenMeta))
    }

    pub(crate) fn token_meta_mut(&mut self) -> &mut TokenMeta {
        let env = &self.env;
        self.token_meta
            .mut_or_load(|| Self::load_req(env, &InstanceKey::TokenMeta))
    }

    pub(crate) fn invalidate_idle(&mut self) {
        self.idle_assets = None;
    }

    /// Flushes only dirty instance entries back to Soroban storage.
    pub(crate) fn commit(&mut self) {
        self.config.flush(&self.env, &InstanceKey::Config);
        self.roles.flush(&self.env, &InstanceKey::Roles);
        self.markets.flush(&self.env, &InstanceKey::Markets);
        self.spoke_accounts
            .flush(&self.env, &InstanceKey::SpokeAccounts);
        self.fee_config.flush(&self.env, &InstanceKey::FeeConfig);
        self.fee_state.flush(&self.env, &InstanceKey::FeeState);
        self.rate_limits.flush(&self.env, &InstanceKey::RateLimits);
        self.token_meta.flush(&self.env, &InstanceKey::TokenMeta);
    }
}
