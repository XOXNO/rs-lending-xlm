//! Allocator state machines: two-phase market reallocation and withdraw-queue ordering.

use soroban_sdk::{contracttype, panic_with_error, Address, Env, Vec};

use crate::cache::VaultCache;
use crate::errors::VaultError;
use crate::events;
use crate::guards::require_allocator;
use crate::storage::{find_market, MarketId, MarketSlot};

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AllocationOp {
    pub hub_id: u32,
    pub spoke_id: u32,
    /// Positive = supply from vault idle to controller; Negative = withdraw from controller to vault idle.
    pub delta: i128,
}

pub(crate) fn reallocate(env: &Env, caller: Address, ops: Vec<AllocationOp>) {
    // 1. Load & Validate
    let mut cache = VaultCache::new(env);
    require_allocator(env, cache.roles(), &caller);

    // 2. Process (accrue fees before allocation changes)
    let ta = cache.total_assets();
    cache.accrue_fees(ta);

    // 3. Execute Phase 1: Withdrawals (delta < 0) first to free idle assets.
    for op in ops.iter() {
        if op.delta >= 0 {
            continue;
        }
        let account_id = cache
            .spoke_accounts()
            .get(op.spoke_id)
            .unwrap_or_else(|| panic_with_error!(env, VaultError::MarketNotFound));
        cache.withdraw_from_market(op.hub_id, op.spoke_id, account_id, -op.delta);
    }

    // 4. Execute Phase 2: Supplies (delta > 0), enforcing enabled + supply_cap.
    let markets = cache.markets().clone();
    for op in ops.iter() {
        if op.delta <= 0 {
            continue;
        }
        let slot = find_market(&markets, op.hub_id, op.spoke_id)
            .unwrap_or_else(|| panic_with_error!(env, VaultError::MarketNotFound));
        if !slot.enabled {
            panic_with_error!(env, VaultError::MarketDisabled);
        }
        let current = cache.market_collateral(op.spoke_id, op.hub_id);
        if current + op.delta > slot.supply_cap {
            panic_with_error!(env, VaultError::SupplyCapExceeded);
        }
        cache.supply_to_market(op.hub_id, op.spoke_id, op.delta);
    }

    let min_idle = cache.config().min_idle_reserve;
    if cache.idle_assets() < min_idle {
        panic_with_error!(env, VaultError::MinIdleReserveBreached);
    }

    // 5-6. Commit -> Emit
    cache.commit();
    events::emit_reallocate(env, &caller, ops.len());
}

pub(crate) fn set_withdraw_queue(env: &Env, caller: Address, order: Vec<MarketId>) {
    // 1. Load & Validate
    let mut cache = VaultCache::new(env);
    require_allocator(env, cache.roles(), &caller);

    let markets = cache.markets().clone();
    if order.len() != markets.len() {
        panic_with_error!(env, VaultError::InvalidQueue);
    }

    // 2. Process
    let mut reordered: Vec<MarketSlot> = Vec::new(env);
    for pair in order.iter() {
        let found = find_market(&markets, pair.hub_id, pair.spoke_id)
            .unwrap_or_else(|| panic_with_error!(env, VaultError::InvalidQueue));
        if find_market(&reordered, found.hub_id, found.spoke_id).is_some() {
            panic_with_error!(env, VaultError::InvalidQueue);
        }
        reordered.push_back(found);
    }

    // 3-4. Execute -> Commit -> Emit
    *cache.markets_mut() = reordered;
    let len = cache.markets().len();
    cache.commit();
    events::emit_queue_updated(env, &caller, len);
}
