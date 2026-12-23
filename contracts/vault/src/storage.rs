//! Generic instance/persistent storage primitives, TTL renewal, and market-slot helpers.

use common::constants::{
    TTL_BUMP_INSTANCE, TTL_BUMP_USER, TTL_THRESHOLD_INSTANCE, TTL_THRESHOLD_USER,
};
use soroban_sdk::{
    contracttype, panic_with_error, Address, Env, IntoVal, Map, String, TryFromVal, Val, Vec,
};

use crate::errors::VaultError;

pub const MAX_MARKETS: u32 = 16;
pub const MAX_ALLOCATORS: u32 = 4;
pub const MAX_MGMT_FEE_BPS: u32 = 500; // 5%
pub const MAX_PERF_FEE_BPS: u32 = 3_000; // 30%
pub const MAX_EXIT_FEE_BPS: u32 = 100; // 1%
pub const MAX_SHARE_BPS: u32 = 10_000; // 100%

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct MarketId {
    pub hub_id: u32,
    pub spoke_id: u32,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct VaultConfig {
    pub asset: Address,
    pub controller: Address,
    pub decimals_offset: u32,
    pub tvl_cap: i128,
    pub min_idle_reserve: i128,
    pub timelock_delay: u64,
    pub paused_deposits: bool,
    pub paused_withdrawals: bool,
    pub whitelist_enabled: bool,
    pub auto_supply_enabled: bool,
    pub auto_supply_hub_id: u32,
    pub auto_supply_spoke_id: u32,
    pub max_idle_before_deploy: i128,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Roles {
    pub owner: Address,
    pub pending_owner: Option<Address>,
    pub curator: Address,
    pub guardian: Address,
    pub protocol_admin: Address,
    pub allocators: Vec<Address>,
}

/// Stored as `Vec<MarketSlot>` in Withdraw-Queue order (no redundant controller Address).
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct MarketSlot {
    pub hub_id: u32,
    pub spoke_id: u32,
    pub supply_cap: i128,
    pub enabled: bool,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FeeConfig {
    pub mgmt_fee_bps: u32,
    pub perf_fee_bps: u32,
    pub hurdle_rate_bps: u32,
    pub protocol_share_bps: u32,
    pub protocol_perf_fee_bps: u32,
    pub mgmt_partner_bps: u32,
    pub perf_partner_bps: u32,
    pub exit_fee_bps: u32,
    pub exit_fee_to_vault: bool,
    pub protocol_recipient: Address,
    pub curator_recipient: Address,
    pub partner_recipient: Address,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FeeState {
    pub last_accrual_ts: u64,
    pub hwm_pps_ray: i128,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BucketLimit {
    pub cap: i128,
    pub window_secs: u64,
    pub available: i128,
    pub last_update_ts: u64,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RateLimits {
    pub deposit: BucketLimit,
    pub withdraw: BucketLimit,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct TokenMeta {
    pub name: String,
    pub symbol: String,
    pub decimals: u32,
    pub total_supply: i128,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AllowanceValue {
    pub amount: i128,
    pub expiration_ledger: u32,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
#[allow(clippy::large_enum_variant)]
pub enum PendingPayload {
    AddMarket(u32, u32, i128),
    IncreaseCap(u32, u32, i128),
    SetFeeConfig(FeeConfig),
    DecreaseTimelock(u64),
    ForceRemoveMarket(u32, u32),
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct TimelockEntry {
    pub unlock_ts: u64,
    pub payload: PendingPayload,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum InstanceKey {
    Config,
    Roles,
    Markets,
    SpokeAccounts,
    FeeConfig,
    FeeState,
    RateLimits,
    TokenMeta,
    PendingActions,
    NextActionId,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub enum PersistentKey {
    Balance(Address),
    Allowance(Address, Address),
    Whitelist(Address),
}

// ==================== Generic Storage Primitives ====================

pub(crate) fn bump_instance(env: &Env) {
    env.storage()
        .instance()
        .extend_ttl(TTL_THRESHOLD_INSTANCE, TTL_BUMP_INSTANCE);
}

pub(crate) fn has_instance(env: &Env, key: &InstanceKey) -> bool {
    env.storage().instance().has(key)
}

pub(crate) fn read_instance<T: TryFromVal<Env, Val>>(env: &Env, key: &InstanceKey) -> T {
    env.storage()
        .instance()
        .get(key)
        .unwrap_or_else(|| panic_with_error!(env, VaultError::Unauthorized))
}

pub(crate) fn read_instance_or<T: TryFromVal<Env, Val>>(
    env: &Env,
    key: &InstanceKey,
    default: impl FnOnce() -> T,
) -> T {
    env.storage().instance().get(key).unwrap_or_else(default)
}

pub(crate) fn write_instance<T: IntoVal<Env, Val>>(env: &Env, key: &InstanceKey, val: &T) {
    env.storage().instance().set(key, val);
}

pub(crate) fn read_persistent<T: TryFromVal<Env, Val>>(
    env: &Env,
    key: &PersistentKey,
) -> Option<T> {
    env.storage().persistent().get(key)
}

pub(crate) fn write_persistent<T: IntoVal<Env, Val>>(
    env: &Env,
    key: &PersistentKey,
    val: &T,
) {
    env.storage().persistent().set(key, val);
    env.storage()
        .persistent()
        .extend_ttl(key, TTL_THRESHOLD_USER, TTL_BUMP_USER);
}

pub(crate) fn remove_persistent(env: &Env, key: &PersistentKey) {
    env.storage().persistent().remove(key);
}

// ==================== Domain Storage Helpers ====================

pub(crate) fn next_action_id(env: &Env) -> u64 {
    let id: u64 = read_instance_or(env, &InstanceKey::NextActionId, || 1);
    write_instance(env, &InstanceKey::NextActionId, &(id + 1));
    id
}

pub(crate) fn get_pending_actions(env: &Env) -> Map<u64, TimelockEntry> {
    read_instance_or(env, &InstanceKey::PendingActions, || Map::new(env))
}

pub(crate) fn set_pending_actions(env: &Env, actions: &Map<u64, TimelockEntry>) {
    write_instance(env, &InstanceKey::PendingActions, actions);
}

pub(crate) fn get_balance(env: &Env, addr: &Address) -> i128 {
    read_persistent(env, &PersistentKey::Balance(addr.clone())).unwrap_or(0)
}

pub(crate) fn set_balance(env: &Env, addr: &Address, amount: i128) {
    write_persistent(env, &PersistentKey::Balance(addr.clone()), &amount);
}

pub(crate) fn get_allowance(env: &Env, owner: &Address, spender: &Address) -> AllowanceValue {
    let key = PersistentKey::Allowance(owner.clone(), spender.clone());
    let val = read_persistent(env, &key).unwrap_or(AllowanceValue {
        amount: 0,
        expiration_ledger: 0,
    });
    if val.expiration_ledger < env.ledger().sequence() {
        AllowanceValue {
            amount: 0,
            expiration_ledger: 0,
        }
    } else {
        val
    }
}

pub(crate) fn set_allowance(
    env: &Env,
    owner: &Address,
    spender: &Address,
    amount: i128,
    expiration_ledger: u32,
) {
    let key = PersistentKey::Allowance(owner.clone(), spender.clone());
    write_persistent(
        env,
        &key,
        &AllowanceValue {
            amount,
            expiration_ledger,
        },
    );
}

pub(crate) fn is_whitelisted(env: &Env, addr: &Address) -> bool {
    read_persistent(env, &PersistentKey::Whitelist(addr.clone())).unwrap_or(false)
}

pub(crate) fn set_whitelisted(env: &Env, addr: &Address, allowed: bool) {
    let key = PersistentKey::Whitelist(addr.clone());
    if allowed {
        write_persistent(env, &key, &true);
    } else {
        remove_persistent(env, &key);
    }
}

// ==================== Market-Slot Helpers ====================

pub(crate) fn find_market(
    markets: &Vec<MarketSlot>,
    hub_id: u32,
    spoke_id: u32,
) -> Option<MarketSlot> {
    markets
        .iter()
        .find(|m| m.hub_id == hub_id && m.spoke_id == spoke_id)
}

pub(crate) fn market_exists(markets: &Vec<MarketSlot>, hub_id: u32, spoke_id: u32) -> bool {
    markets
        .iter()
        .any(|m| m.hub_id == hub_id && m.spoke_id == spoke_id)
}

/// Applies `mutate` to the matching `(hub_id, spoke_id)` slot inside `markets`.
/// Returns `Some(updated_slot)` if found, or `None` otherwise.
pub(crate) fn mutate_market_slot(
    env: &Env,
    markets: &mut Vec<MarketSlot>,
    hub_id: u32,
    spoke_id: u32,
    mut mutate: impl FnMut(&mut MarketSlot),
) -> Option<MarketSlot> {
    let mut updated = None;
    let mut next = Vec::new(env);
    for mut m in markets.iter() {
        if m.hub_id == hub_id && m.spoke_id == spoke_id {
            mutate(&mut m);
            updated = Some(m.clone());
        }
        next.push_back(m);
    }
    if updated.is_some() {
        *markets = next;
    }
    updated
}

/// Removes the matching `(hub_id, spoke_id)` slot from `markets` after running `guard` on it.
/// Returns `true` if the slot existed and was removed.
pub(crate) fn remove_market_slot_from(
    env: &Env,
    markets: &mut Vec<MarketSlot>,
    hub_id: u32,
    spoke_id: u32,
    mut guard: impl FnMut(&MarketSlot),
) -> bool {
    let mut found = false;
    let mut next = Vec::new(env);
    for m in markets.iter() {
        if m.hub_id == hub_id && m.spoke_id == spoke_id {
            guard(&m);
            found = true;
        } else {
            next.push_back(m);
        }
    }
    if found {
        *markets = next;
    }
    found
}
