//! Stored and public vault types. `interfaces/vault` holds the types that the
//! factory and other callers share.

use soroban_sdk::{contracttype, Address, Map, Vec};
use vault_interface::{FeeConfig, MarketId, ProtocolFee, Settings, WithdrawLimit};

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
    /// WAD price of `virtual_shares` shares above which gains pay the performance fee.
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
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Allocation {
    pub market: MarketId,
    /// Positive supplies idle assets. Negative withdraws to idle.
    pub delta: i128,
}
