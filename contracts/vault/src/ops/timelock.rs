//! Timelocked governance actions: queue, execute, and Guardian/Curator/Owner veto.

use soroban_sdk::{panic_with_error, Address, Env};

use crate::cache::VaultCache;
use crate::errors::VaultError;
use crate::events;
use crate::guards::{
    require_curator_or_owner, require_guardian_or_curator_or_owner, require_nonneg, require_owner,
    validate_fee_config,
};
use crate::storage::{
    find_market, get_pending_actions, market_exists, mutate_market_slot, next_action_id,
    remove_market_slot_from, set_pending_actions, FeeConfig, MarketSlot, PendingPayload,
    TimelockEntry, MAX_MARKETS,
};

fn queue_action(env: &Env, timelock_delay: u64, payload: PendingPayload) -> u64 {
    let id = next_action_id(env);
    let mut actions = get_pending_actions(env);
    actions.set(
        id,
        TimelockEntry {
            unlock_ts: env.ledger().timestamp() + timelock_delay,
            payload,
        },
    );
    set_pending_actions(env, &actions);
    events::emit_timelock(env, id, "queued");
    id
}

pub(crate) fn submit_add_market(
    env: &Env,
    caller: Address,
    hub_id: u32,
    spoke_id: u32,
    supply_cap: i128,
) -> u64 {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);
    require_nonneg(env, supply_cap, VaultError::InvalidConfig);

    let markets = cache.markets();
    if markets.len() >= MAX_MARKETS {
        panic_with_error!(env, VaultError::TooManyMarkets);
    }
    if market_exists(markets, hub_id, spoke_id) {
        panic_with_error!(env, VaultError::MarketAlreadyExists);
    }

    let delay = cache.config().timelock_delay;
    queue_action(env, delay, PendingPayload::AddMarket(hub_id, spoke_id, supply_cap))
}

pub(crate) fn submit_increase_cap(
    env: &Env,
    caller: Address,
    hub_id: u32,
    spoke_id: u32,
    new_cap: i128,
) -> u64 {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);

    let slot = find_market(cache.markets(), hub_id, spoke_id)
        .unwrap_or_else(|| panic_with_error!(env, VaultError::MarketNotFound));
    if new_cap <= slot.supply_cap {
        panic_with_error!(env, VaultError::InvalidConfig);
    }

    let delay = cache.config().timelock_delay;
    queue_action(env, delay, PendingPayload::IncreaseCap(hub_id, spoke_id, new_cap))
}

pub(crate) fn submit_fee_config(env: &Env, caller: Address, new_fees: FeeConfig) -> u64 {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);
    validate_fee_config(env, &new_fees);

    let cur = cache.fee_config();
    let mut sanitized = new_fees;
    sanitized.protocol_share_bps = cur.protocol_share_bps;
    sanitized.protocol_perf_fee_bps = cur.protocol_perf_fee_bps;
    sanitized.protocol_recipient = cur.protocol_recipient.clone();

    let delay = cache.config().timelock_delay;
    queue_action(env, delay, PendingPayload::SetFeeConfig(sanitized))
}

pub(crate) fn submit_timelock_decrease(env: &Env, new_delay: u64) -> u64 {
    let mut cache = VaultCache::new(env);
    require_owner(cache.roles());
    let cur_delay = cache.config().timelock_delay;
    if new_delay >= cur_delay {
        panic_with_error!(env, VaultError::InvalidConfig);
    }
    queue_action(env, cur_delay, PendingPayload::DecreaseTimelock(new_delay))
}

pub(crate) fn submit_force_remove_market(
    env: &Env,
    caller: Address,
    hub_id: u32,
    spoke_id: u32,
) -> u64 {
    let mut cache = VaultCache::new(env);
    require_curator_or_owner(env, cache.roles(), &caller);
    let delay = cache.config().timelock_delay;
    queue_action(env, delay, PendingPayload::ForceRemoveMarket(hub_id, spoke_id))
}

pub(crate) fn execute_action(env: &Env, action_id: u64) {
    // 1. Load & Validate
    let mut cache = VaultCache::new(env);
    let mut actions = get_pending_actions(env);
    let entry = actions
        .get(action_id)
        .unwrap_or_else(|| panic_with_error!(env, VaultError::ActionNotFound));
    if cache.now() < entry.unlock_ts {
        panic_with_error!(env, VaultError::TimelockNotElapsed);
    }
    actions.remove(action_id);
    set_pending_actions(env, &actions);

    // 2. Execute
    match entry.payload {
        PendingPayload::AddMarket(hub_id, spoke_id, supply_cap) => {
            if cache.markets().len() >= MAX_MARKETS {
                panic_with_error!(env, VaultError::TooManyMarkets);
            }
            if !market_exists(cache.markets(), hub_id, spoke_id) {
                cache.markets_mut().push_back(MarketSlot {
                    hub_id,
                    spoke_id,
                    supply_cap,
                    enabled: true,
                });
                events::emit_market_updated(env, hub_id, spoke_id, supply_cap, true);
            }
        }
        PendingPayload::IncreaseCap(hub_id, spoke_id, new_cap) => {
            if let Some(slot) =
                mutate_market_slot(env, cache.markets_mut(), hub_id, spoke_id, |m| {
                    m.supply_cap = new_cap;
                })
            {
                events::emit_market_updated(env, hub_id, spoke_id, slot.supply_cap, slot.enabled);
            }
        }
        PendingPayload::SetFeeConfig(new_fees) => {
            let ta = cache.total_assets();
            cache.accrue_fees(ta);
            *cache.fee_config_mut() = new_fees;
            events::emit_config_updated(env, "fee_config");
        }
        PendingPayload::DecreaseTimelock(new_delay) => {
            cache.config_mut().timelock_delay = new_delay;
            events::emit_config_updated(env, "timelock_delay");
        }
        PendingPayload::ForceRemoveMarket(hub_id, spoke_id) => {
            if remove_market_slot_from(env, cache.markets_mut(), hub_id, spoke_id, |_| {}) {
                events::emit_market_updated(env, hub_id, spoke_id, 0, false);
            }
        }
    }

    // 3-4. Commit -> Emit
    cache.commit();
    events::emit_timelock(env, action_id, "executed");
}

pub(crate) fn veto_action(env: &Env, caller: Address, action_id: u64) {
    let mut cache = VaultCache::new(env);
    require_guardian_or_curator_or_owner(env, cache.roles(), &caller);

    let mut actions = get_pending_actions(env);
    if !actions.contains_key(action_id) {
        panic_with_error!(env, VaultError::ActionNotFound);
    }
    actions.remove(action_id);
    set_pending_actions(env, &actions);
    events::emit_timelock(env, action_id, "vetoed");
}
