//! Vault state. One instance entry holds everything except whitelist flags and
//! the OpenZeppelin share-token entries.

use common::constants::{TTL_BUMP_USER, TTL_THRESHOLD_USER};
use common::types::HubAssetKey;
use soroban_sdk::{assert_with_error, contracttype, panic_with_error, Address, Env, Map, Vec};
use vault_interface::{
    FeeConfig, GateClient, MarketId, ProtocolFee, RateLimit, Settings, WithdrawLimit,
};

use crate::errors::VaultError;

pub const MAX_MARKETS: u32 = 8;
pub const MAX_ALLOCATORS: u32 = 4;
pub const MAX_PENDING_ACTIONS: u32 = 16;
pub const MIN_TIMELOCK_SECS: u64 = 86_400;
pub const MAX_TIMELOCK_SECS: u64 = 30 * 86_400;
/// Withdrawal pauses share 14 days, which refill over 90 days of open
/// withdrawals. A pause ends when the budget does, so no role can chain pauses.
pub const PAUSE_BUDGET: RateLimit = RateLimit {
    cap: 14 * 86_400,
    window_secs: 90 * 86_400,
};
/// Budget needed to start a pause. After the budget runs out, it takes more
/// than six days of open withdrawals to refill this much.
pub const MIN_PAUSE_BUDGET_SECS: i128 = 86_400;
/// Range of a withdrawal limit, as a part of the vault's assets per day.
pub const MIN_WITHDRAW_LIMIT_BPS: u32 = 500;
pub const MAX_WITHDRAW_LIMIT_BPS: u32 = 2_500;
pub const WITHDRAW_WINDOW_SECS: u64 = 86_400;
/// The virtual shares are `10^offset`. A small offset weakens the defence
/// against share-price inflation by donation.
pub const MIN_DECIMALS_OFFSET: u32 = 3;
pub const MAX_DECIMALS_OFFSET: u32 = 10;

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Market {
    pub id: MarketId,
    /// Maximum supplied assets. Zero stops new supply.
    pub cap: i128,
}

/// Rate-limit level at `updated_ts`. See `limits`.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Bucket {
    pub available: i128,
    pub updated_ts: u64,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct State {
    pub asset: Address,
    pub controller: Address,
    pub pool: Address,
    /// `10^decimals_offset`.
    pub virtual_shares: i128,

    pub owner: Address,
    pub pending_owner: Option<Address>,
    pub curator: Address,
    pub guardian: Address,
    pub protocol_admin: Address,
    pub allocators: Vec<Address>,

    pub settings: Settings,
    pub withdraw_limit: WithdrawLimit,
    pub gate: Option<Address>,
    pub fees: FeeConfig,
    pub protocol_fee: ProtocolFee,
    pub timelock_delay: u64,
    pub deposits_paused: bool,
    /// Time since which withdrawals are open. During a pause this is the time
    /// at which they reopen on their own.
    pub exits_open_since: u64,
    /// Seconds of withdrawal pause left to use. See `PAUSE_BUDGET`.
    pub pause_budget: Bucket,

    /// Listed markets in withdrawal order.
    pub markets: Vec<Market>,
    /// Controller account id per spoke.
    pub accounts: Map<u32, u64>,

    pub last_accrual_ts: u64,
    /// Share price, in `fees` mark units, above which gains pay the performance fee.
    pub high_water_mark: i128,
    pub deposit_bucket: Bucket,
    pub withdraw_bucket: Bucket,
}

/// Change that adds risk for holders and so waits for the timelock.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
#[allow(clippy::large_enum_variant)]
pub enum Action {
    /// Lists the market, or raises its cap.
    RaiseCap(MarketId, i128),
    SetFees(FeeConfig),
    SetWithdrawLimit(WithdrawLimit),
    SetGate(Option<Address>),
    LowerTimelock(u64),
    SetGuardian(Address),
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct PendingAction {
    pub unlock_ts: u64,
    pub action: Action,
}

#[contracttype]
enum Key {
    State,
    Pending,
    NextActionId,
    Whitelist(Address),
}

impl State {
    pub(crate) fn load(e: &Env) -> Self {
        // The constructor writes this key.
        e.storage()
            .instance()
            .get(&Key::State)
            .unwrap_or_else(|| panic_with_error!(e, VaultError::InvalidConfig))
    }

    pub(crate) fn save(&self, e: &Env) {
        e.storage().instance().set(&Key::State, self);
    }

    pub(crate) fn hub_asset(&self, market: &MarketId) -> HubAssetKey {
        HubAssetKey {
            hub_id: market.hub_id,
            asset: self.asset.clone(),
        }
    }

    pub(crate) fn market_index(&self, id: &MarketId) -> Option<u32> {
        self.markets
            .iter()
            .position(|m| m.id == *id)
            .map(|i| i as u32)
    }

    pub(crate) fn require_market(&self, e: &Env, id: &MarketId) -> (u32, Market) {
        self.market_index(id)
            .and_then(|i| self.markets.get(i).map(|m| (i, m)))
            .unwrap_or_else(|| panic_with_error!(e, VaultError::MarketNotFound))
    }

    pub(crate) fn withdrawals_paused(&self, e: &Env) -> bool {
        e.ledger().timestamp() < self.exits_open_since
    }

    /// Curator or owner.
    pub(crate) fn require_curator(&self, e: &Env, caller: &Address) {
        caller.require_auth();
        let allowed = *caller == self.curator || *caller == self.owner;
        assert_with_error!(e, allowed, VaultError::Unauthorized);
    }

    /// Guardian, curator, or owner.
    pub(crate) fn require_guardian(&self, e: &Env, caller: &Address) {
        caller.require_auth();
        let allowed = *caller == self.guardian || *caller == self.curator || *caller == self.owner;
        assert_with_error!(e, allowed, VaultError::Unauthorized);
    }

    /// Allocator, curator, or owner.
    pub(crate) fn require_allocator(&self, e: &Env, caller: &Address) {
        caller.require_auth();
        let allowed =
            self.allocators.contains(caller) || *caller == self.curator || *caller == self.owner;
        assert_with_error!(e, allowed, VaultError::Unauthorized);
    }

    pub(crate) fn may_hold(&self, e: &Env, user: &Address) -> bool {
        let listed = !self.settings.whitelist_enabled || is_whitelisted(e, user);
        // Any failure of the gate refuses the user. The function name is fixed,
        // because the vault would authorize a transfer of its own assets.
        listed
            && self.gate.as_ref().is_none_or(|gate| {
                let result = GateClient::new(e, gate).try_verify_identity(user);
                matches!(result, Ok(Ok(())))
            })
    }

    pub(crate) fn require_whitelisted(&self, e: &Env, user: &Address) {
        assert_with_error!(e, self.may_hold(e, user), VaultError::NotWhitelisted);
    }
}

pub(crate) fn pending_actions(e: &Env) -> Map<u64, PendingAction> {
    e.storage()
        .instance()
        .get(&Key::Pending)
        .unwrap_or_else(|| Map::new(e))
}

pub(crate) fn save_pending_actions(e: &Env, actions: &Map<u64, PendingAction>) {
    e.storage().instance().set(&Key::Pending, actions);
}

pub(crate) fn next_action_id(e: &Env) -> u64 {
    let id: u64 = e.storage().instance().get(&Key::NextActionId).unwrap_or(1);
    e.storage().instance().set(&Key::NextActionId, &(id + 1));
    id
}

pub(crate) fn is_whitelisted(e: &Env, user: &Address) -> bool {
    e.storage().persistent().has(&Key::Whitelist(user.clone()))
}

pub(crate) fn set_whitelisted(e: &Env, user: &Address, allowed: bool) {
    let key = Key::Whitelist(user.clone());
    let store = e.storage().persistent();
    if allowed {
        store.set(&key, &());
        store.extend_ttl(&key, TTL_THRESHOLD_USER, TTL_BUMP_USER);
    } else {
        store.remove(&key);
    }
}
