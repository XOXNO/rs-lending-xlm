//! Vault events. Share transfers, approvals, mints, and burns use the SEP-41
//! events. Deposits and withdrawals use the SEP-56 events.

use soroban_sdk::{contractevent, Address, Symbol, Vec};
use vault_interface::{FeeConfig, MarketId, ProtocolFee, Settings, WithdrawLimit};

use crate::types::{Action, Allocation};

#[contractevent(topics = ["vault", "fees_accrued"])]
pub struct FeesAccrued {
    pub protocol_shares: i128,
    pub partner_shares: i128,
    pub curator_shares: i128,
    pub high_water_mark: soroban_sdk::I256,
    pub protocol_mark: soroban_sdk::I256,
}

#[contractevent(topics = ["vault", "exit_fee"])]
pub struct ExitFee {
    #[topic]
    pub owner: Address,
    pub assets: i128,
}

#[contractevent(topics = ["vault", "reallocated"])]
pub struct Reallocated {
    #[topic]
    pub caller: Address,
    pub allocations: Vec<Allocation>,
}

#[contractevent(topics = ["vault", "queue_updated"])]
pub struct QueueUpdated {
    pub order: Vec<MarketId>,
}

/// `cap = None` means the market was delisted.
#[contractevent(topics = ["vault", "market_cap"])]
pub struct MarketCap {
    #[topic]
    pub market: MarketId,
    pub cap: Option<i128>,
}

#[contractevent(topics = ["vault", "action_queued"])]
pub struct ActionQueued {
    #[topic]
    pub id: u64,
    pub unlock_ts: u64,
    pub action: Action,
}

/// `executed = false` means a veto, a cap decrease, or a newer action cancelled it.
#[contractevent(topics = ["vault", "action_closed"])]
pub struct ActionClosed {
    #[topic]
    pub id: u64,
    pub executed: bool,
}

#[contractevent(topics = ["vault", "paused"])]
pub struct Paused {
    pub deposits: bool,
    /// A later time than the ledger time means withdrawals are paused until then.
    pub exits_open_since: u64,
}

#[contractevent(topics = ["vault", "settings"])]
pub struct SettingsUpdated {
    pub settings: Settings,
}

#[contractevent(topics = ["vault", "gate"])]
pub struct GateUpdated {
    pub gate: Option<Address>,
}

#[contractevent(topics = ["vault", "withdraw_limit"])]
pub struct WithdrawLimitUpdated {
    pub limit: WithdrawLimit,
}

#[contractevent(topics = ["vault", "fees"])]
pub struct FeesUpdated {
    pub fees: FeeConfig,
}

#[contractevent(topics = ["vault", "protocol_fee"])]
pub struct ProtocolFeeUpdated {
    pub fee: ProtocolFee,
}

#[contractevent(topics = ["vault", "timelock"])]
pub struct TimelockUpdated {
    pub delay: u64,
}

#[contractevent(topics = ["vault", "role"])]
pub struct RoleUpdated {
    #[topic]
    pub role: Symbol,
    pub account: Address,
    pub active: bool,
}

#[contractevent(topics = ["vault", "whitelist"])]
pub struct WhitelistUpdated {
    pub users: Vec<Address>,
    pub allowed: bool,
}

#[contractevent(topics = ["vault", "reward_swept"])]
pub struct RewardSwept {
    #[topic]
    pub token: Address,
    pub to: Address,
    pub amount: i128,
}

#[contractevent(topics = ["vault","relative_cap"])]
pub struct RelativeCap {
    #[topic]
    pub market: MarketId,
    pub bps: u32,
}
