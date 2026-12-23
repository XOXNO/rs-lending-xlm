//! Read-only SEP-56, accounting, and config/state queries backed by [`VaultCache::new_view`].

use soroban_sdk::{Address, Env, Vec};

use crate::cache::VaultCache;
use crate::storage::{
    get_balance, is_whitelisted, read_instance, read_instance_or, FeeConfig, FeeState, InstanceKey,
    MarketSlot, RateLimits, Roles, TokenMeta, VaultConfig,
};

pub(crate) fn idle_assets(env: &Env) -> i128 {
    VaultCache::new_view(env).idle_assets()
}

pub(crate) fn deployed_assets(env: &Env) -> i128 {
    VaultCache::new_view(env).deployed_assets()
}

pub(crate) fn total_assets(env: &Env) -> i128 {
    VaultCache::new_view(env).total_assets()
}

pub(crate) fn convert_to_shares(env: &Env, assets: i128) -> i128 {
    let mut cache = VaultCache::new_view(env);
    let ta = cache.total_assets();
    cache.convert_to_shares(assets, ta)
}

pub(crate) fn convert_to_assets(env: &Env, shares: i128) -> i128 {
    let mut cache = VaultCache::new_view(env);
    let ta = cache.total_assets();
    cache.convert_to_assets(shares, ta)
}

pub(crate) fn preview_mint(env: &Env, shares: i128) -> i128 {
    let mut cache = VaultCache::new_view(env);
    let ta = cache.total_assets();
    cache.preview_mint(shares, ta)
}

pub(crate) fn preview_withdraw(env: &Env, assets: i128) -> i128 {
    let mut cache = VaultCache::new_view(env);
    let ta = cache.total_assets();
    cache.preview_withdraw(assets, ta)
}

pub(crate) fn max_deposit(env: &Env, receiver: &Address) -> i128 {
    let mut cache = VaultCache::new_view(env);
    let cfg = cache.config().clone();
    if cfg.paused_deposits || (cfg.whitelist_enabled && !is_whitelisted(env, receiver)) {
        return 0;
    }
    let avail = cache.deposit_available();
    if cfg.tvl_cap > 0 {
        let headroom = (cfg.tvl_cap - cache.total_assets()).max(0);
        headroom.min(avail)
    } else {
        avail
    }
}

pub(crate) fn max_mint(env: &Env, receiver: &Address) -> i128 {
    let max_assets = max_deposit(env, receiver);
    if max_assets == 0 || max_assets == i128::MAX {
        max_assets
    } else {
        convert_to_shares(env, max_assets)
    }
}

pub(crate) fn max_withdraw(env: &Env, owner: &Address) -> i128 {
    let mut cache = VaultCache::new_view(env);
    if cache.config().paused_withdrawals {
        return 0;
    }
    let ta = cache.total_assets();
    let owner_assets = cache.convert_to_assets(get_balance(env, owner), ta);
    let avail = cache.withdraw_available();
    owner_assets.min(avail)
}

pub(crate) fn max_redeem(env: &Env, owner: &Address) -> i128 {
    let mut cache = VaultCache::new_view(env);
    if cache.config().paused_withdrawals {
        return 0;
    }
    let bal = get_balance(env, owner);
    let avail = cache.withdraw_available();
    if avail == i128::MAX {
        bal
    } else {
        let ta = cache.total_assets();
        bal.min(cache.convert_to_shares(avail, ta))
    }
}

pub(crate) fn get_config(env: &Env) -> VaultConfig {
    read_instance(env, &InstanceKey::Config)
}

pub(crate) fn get_roles(env: &Env) -> Roles {
    read_instance(env, &InstanceKey::Roles)
}

pub(crate) fn get_markets(env: &Env) -> Vec<MarketSlot> {
    read_instance_or(env, &InstanceKey::Markets, || Vec::new(env))
}

pub(crate) fn get_spoke_account(env: &Env, spoke_id: u32) -> Option<u64> {
    read_instance_or::<soroban_sdk::Map<u32, u64>>(env, &InstanceKey::SpokeAccounts, || {
        soroban_sdk::Map::new(env)
    })
    .get(spoke_id)
}

pub(crate) fn get_fee_config(env: &Env) -> FeeConfig {
    read_instance(env, &InstanceKey::FeeConfig)
}

pub(crate) fn get_fee_state(env: &Env) -> FeeState {
    read_instance(env, &InstanceKey::FeeState)
}

pub(crate) fn get_rate_limits(env: &Env) -> RateLimits {
    read_instance(env, &InstanceKey::RateLimits)
}

pub(crate) fn get_token_meta(env: &Env) -> TokenMeta {
    read_instance(env, &InstanceKey::TokenMeta)
}
