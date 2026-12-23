//! Instant risk controls, role/whitelist management, protocol fees, and reward sweeping.

use soroban_sdk::{panic_with_error, token::TokenClient, Address, Env, Vec};

use crate::cache::VaultCache;
use crate::errors::VaultError;
use crate::events;
use crate::guards::{
    require_curator_or_owner, require_guardian_or_curator_or_owner, require_nonneg, require_owner,
    require_protocol_admin, validate_fee_config, validate_rate_limits,
};
use crate::storage::{
    mutate_market_slot, remove_market_slot_from, set_whitelisted, RateLimits, MAX_ALLOCATORS,
};

pub(crate) fn decrease_cap(
    env: &Env,
    caller: Address,
    hub_id: u32,
    spoke_id: u32,
    new_cap: i128,
) {
    let mut cache = VaultCache::new(env);
    require_guardian_or_curator_or_owner(env, cache.roles(), &caller);
    require_nonneg(env, new_cap, VaultError::InvalidConfig);

    let slot = mutate_market_slot(env, cache.markets_mut(), hub_id, spoke_id, |m| {
        if new_cap > m.supply_cap {
            panic_with_error!(env, VaultError::InvalidConfig);
        }
        m.supply_cap = new_cap;
        if new_cap == 0 {
            m.enabled = false;
        }
    })
    .unwrap_or_else(|| panic_with_error!(env, VaultError::MarketNotFound));

    cache.commit();
    events::emit_market_updated(env, hub_id, spoke_id, slot.supply_cap, slot.enabled);
}

pub(crate) fn remove_market(env: &Env, caller: Address, hub_id: u32, spoke_id: u32) {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);

    if cache.market_collateral(spoke_id, hub_id) > 0 {
        panic_with_error!(env, VaultError::MarketNotEmpty);
    }
    let removed = remove_market_slot_from(env, cache.markets_mut(), hub_id, spoke_id, |m| {
        if m.supply_cap != 0 {
            panic_with_error!(env, VaultError::MarketNotEmpty);
        }
    });
    if !removed {
        panic_with_error!(env, VaultError::MarketNotFound);
    }

    cache.commit();
    events::emit_market_updated(env, hub_id, spoke_id, 0, false);
}

pub(crate) fn set_paused_deposits(env: &Env, caller: Address, paused: bool) {
    let mut cache = VaultCache::new(env);
    require_guardian_or_curator_or_owner(env, cache.roles(), &caller);
    cache.config_mut().paused_deposits = paused;
    cache.commit();
    events::emit_config_updated(env, "paused_deposits");
}

pub(crate) fn set_paused_withdrawals(env: &Env, caller: Address, paused: bool) {
    let mut cache = VaultCache::new(env);
    require_guardian_or_curator_or_owner(env, cache.roles(), &caller);
    cache.config_mut().paused_withdrawals = paused;
    cache.commit();
    events::emit_config_updated(env, "paused_withdrawals");
}

pub(crate) fn set_rate_limits(env: &Env, caller: Address, limits: RateLimits) {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);
    validate_rate_limits(env, &limits);
    *cache.rate_limits_mut() = limits;
    cache.commit();
    events::emit_config_updated(env, "rate_limits");
}

pub(crate) fn set_min_idle_reserve(env: &Env, caller: Address, min_idle: i128) {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);
    require_nonneg(env, min_idle, VaultError::InvalidConfig);
    cache.config_mut().min_idle_reserve = min_idle;
    cache.commit();
    events::emit_config_updated(env, "min_idle_reserve");
}

pub(crate) fn set_tvl_cap(env: &Env, caller: Address, tvl_cap: i128) {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);
    require_nonneg(env, tvl_cap, VaultError::InvalidConfig);
    cache.config_mut().tvl_cap = tvl_cap;
    cache.commit();
    events::emit_config_updated(env, "tvl_cap");
}

pub(crate) fn set_auto_supply(
    env: &Env,
    caller: Address,
    enabled: bool,
    hub_id: u32,
    spoke_id: u32,
    max_idle_before_deploy: i128,
) {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);
    let cfg = cache.config_mut();
    cfg.auto_supply_enabled = enabled;
    cfg.auto_supply_hub_id = hub_id;
    cfg.auto_supply_spoke_id = spoke_id;
    cfg.max_idle_before_deploy = max_idle_before_deploy;
    cache.commit();
    events::emit_config_updated(env, "auto_supply");
}

pub(crate) fn set_allocator(env: &Env, caller: Address, allocator: Address, active: bool) {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);

    let mut next = Vec::new(env);
    for a in cache.roles().allocators.iter() {
        if a != allocator {
            next.push_back(a);
        }
    }
    if active {
        if next.len() >= MAX_ALLOCATORS {
            panic_with_error!(env, VaultError::TooManyAllocators);
        }
        next.push_back(allocator.clone());
    }
    cache.roles_mut().allocators = next;
    cache.commit();
    events::emit_role_updated(env, "allocator", &allocator, active);
}

pub(crate) fn set_whitelist(env: &Env, caller: Address, users: Vec<Address>, allowed: bool) {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);
    for u in users.iter() {
        set_whitelisted(env, &u, allowed);
    }
}

pub(crate) fn set_protocol_fee(
    env: &Env,
    protocol_share_bps: u32,
    protocol_perf_fee_bps: u32,
    protocol_recipient: Address,
) {
    let mut cache = VaultCache::new(env);
    require_protocol_admin(cache.roles());

    let ta = cache.total_assets();
    cache.accrue_fees(ta);

    let mut next_fee = cache.fee_config().clone();
    next_fee.protocol_share_bps = protocol_share_bps;
    next_fee.protocol_perf_fee_bps = protocol_perf_fee_bps;
    next_fee.protocol_recipient = protocol_recipient;
    validate_fee_config(env, &next_fee);

    *cache.fee_config_mut() = next_fee;
    cache.commit();
    events::emit_config_updated(env, "protocol_fee");
}

pub(crate) fn propose_owner(env: &Env, new_owner: Address) {
    let mut cache = VaultCache::new(env);
    require_owner(cache.roles());
    cache.roles_mut().pending_owner = Some(new_owner.clone());
    cache.commit();
    events::emit_role_updated(env, "pending_owner", &new_owner, true);
}

pub(crate) fn accept_owner(env: &Env) {
    let mut cache = VaultCache::new(env);
    let pending = cache
        .roles()
        .pending_owner
        .clone()
        .unwrap_or_else(|| panic_with_error!(env, VaultError::Unauthorized));
    pending.require_auth();

    let roles = cache.roles_mut();
    roles.owner = pending.clone();
    roles.pending_owner = None;
    cache.commit();
    events::emit_role_updated(env, "owner", &pending, true);
}

pub(crate) fn set_curator(env: &Env, curator: Address) {
    let mut cache = VaultCache::new(env);
    require_owner(cache.roles());
    cache.roles_mut().curator = curator.clone();
    cache.commit();
    events::emit_role_updated(env, "curator", &curator, true);
}

pub(crate) fn set_guardian(env: &Env, guardian: Address) {
    let mut cache = VaultCache::new(env);
    require_owner(cache.roles());
    cache.roles_mut().guardian = guardian.clone();
    cache.commit();
    events::emit_role_updated(env, "guardian", &guardian, true);
}

pub(crate) fn sweep_reward(env: &Env, caller: Address, token: Address, to: Address) {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);

    let asset = cache.config().asset.clone();
    let self_addr = env.current_contract_address();
    if token == asset || token == self_addr {
        panic_with_error!(env, VaultError::InvalidSweepToken);
    }
    let client = TokenClient::new(env, &token);
    let bal = client.balance(&self_addr);
    if bal > 0 {
        client.transfer(&self_addr, &to, &bal);
        events::emit_reward_swept(env, &token, &to, bal);
    }
}
