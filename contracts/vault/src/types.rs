//! Stored and public vault types. `interfaces/vault` holds the types that the
//! factory and other callers share.

use soroban_sdk::{contracttype, Address, BytesN, Map, Vec};
use vault_interface::{FeeConfig, MarketId, ProtocolFee, Settings, WithdrawLimit};

use crate::events::FeesAccrued;

// Persistent vault state and the routes embedded in it.

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BlendPool {
    pub address: Address,
    pub wasm_hash: BytesN<32>,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct KlendReserve {
    pub pool: Address,
    pub pool_hash: BytesN<32>,
    pub market: u32,
    pub reserve: u32,
    pub ctoken: Address,
    pub ctoken_hash: BytesN<32>,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct KvaultRoute {
    pub address: Address,
    pub wasm_hash: BytesN<32>,
    pub vault: u32,
    pub shares: Address,
    pub shares_hash: BytesN<32>,
    pub underlying: KlendReserve,
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
// Soroban contract types store their payload inline. Box is not an ABI type.
#[allow(clippy::large_enum_variant)]
pub enum Provider {
    Xoxno,
    Blend(BlendPool),
    Klend(KlendReserve),
    Kvault(KvaultRoute),
}

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Market {
    pub id: MarketId,
    /// Maximum supplied assets. Zero stops new supply.
    pub cap: i128,
    /// Maximum share of vault assets at allocation time, in basis points.
    pub cap_bps: u32,
    pub provider: Provider,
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
    pub high_water_mark: soroban_sdk::I256,
    /// The same mark without the hurdle, for the protocol's minimum fee.
    pub protocol_mark: soroban_sdk::I256,
    pub deposit_bucket: Bucket,
    pub withdraw_bucket: Bucket,
}

// Public requests and responses. Pending actions also live in instance storage.

/// Change that adds risk for holders and so waits for the timelock.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
#[allow(clippy::large_enum_variant)]
pub enum Action {
    /// Lists the market, or raises its cap.
    RaiseCap(MarketId, i128),
    /// List a route or change its limits. A listed route cannot change identity.
    Configure(Market),
    SetFees(FeeConfig),
    /// Protocol admin only. Increases require the full open exit window.
    SetProtocolFloor(u32),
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

/// Annual rates of the vault, in RAY, at the current market rates.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Apr {
    /// Income over all assets. Idle assets lower it.
    pub before_fees: i128,
    /// Growth of the share value after every management and performance fee.
    /// Negative when the fees exceed the income.
    pub after_fees: i128,
}

// Temporary calculations. These types never cross the contract boundary.

/// Share price as a ratio, with the virtual asset and shares included.
pub(crate) struct Price {
    pub(crate) assets: i128,
    pub(crate) shares: i128,
}

/// Vault position in one market, at indexes accrued to now.
pub(crate) struct Position {
    pub(crate) redemption: crate::providers::Redemption,
    /// Value rounded down, which is what the pool pays.
    pub(crate) assets: i128,
    /// Amount the pool can pay now, within its cash and max utilization. Every
    /// spoke of a hub shares it. It can be low until the pool accrues, because
    /// the simulation leaves out pending protocol revenue.
    pub(crate) withdrawable_assets: i128,
    /// `false` when the market has a backing shortfall (INV-ACCT-04).
    pub(crate) backed: bool,
}

/// Vault assets, idle and supplied.
pub(crate) struct Holdings {
    // The withdrawal queue cannot change inside a call. No quote is persisted.
    pub(crate) positions: [Option<Position>; crate::MAX_MARKETS as usize],
    pub(crate) assets: i128,
    /// `false` when a held market has a backing shortfall.
    pub(crate) backed: bool,
}

/// Vault assets, and their income in one year at the current rates.
pub(crate) struct Earnings {
    pub(crate) assets: i128,
    pub(crate) income: i128,
}

/// Fees due now, and the share price after their shares are minted.
pub(crate) struct Accrual {
    pub(crate) fees: FeesAccrued,
    pub(crate) price: Price,
}

/// Vault as the next flow sees it, with pending fees in the price.
pub(crate) struct Snapshot {
    pub(crate) state: State,
    pub(crate) price: Price,
    pub(crate) holdings: Holdings,
}

/// Assets and shares that one flow exchanges.
pub(crate) struct Amounts {
    pub(crate) assets: i128,
    pub(crate) shares: i128,
}

/// Amounts of a withdrawal.
pub(crate) struct ExitAmounts {
    /// Assets that leave the owner's position, with the exit fee.
    pub(crate) gross: i128,
    /// Assets that the receiver gets.
    pub(crate) net: i128,
    pub(crate) shares: i128,
}

/// Listed market with its position in the withdrawal order.
pub(crate) struct Listing {
    pub(crate) index: u32,
    pub(crate) market: Market,
}
