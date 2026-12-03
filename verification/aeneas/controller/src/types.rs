//! Stand-in for the slice of `common::types` that the included controller
//! files use. Every struct below has exactly the fields of its production
//! counterpart (`common/src/types/{controller,oracle,pool,shared}.rs`), and the
//! `From` conversions are copied verbatim. The production types are
//! `#[contracttype]` (an XDR serialisation derive), which changes nothing about
//! their in-memory fields. `Account::mode` is omitted (no included function
//! reads it).

use crate::math::fp::{Bps, Ray, Wad};
pub(crate) use crate::routed_strategy::StrategySwap;
use soroban_sdk::{Address, Env, Map, Vec};

/// `common/src/types/controller.rs`.
#[derive(Clone, Debug)]
pub struct SpokeConfig {
    pub is_deprecated: bool,
    pub liquidation_target_hf_wad: i128,
    pub hf_for_max_bonus_wad: i128,
    pub liquidation_bonus_factor_bps: u32,
}

/// `common/src/types/controller.rs`.
pub struct HubConfig {
    pub is_active: bool,
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct HubAssetKey {
    pub hub_id: u32,
    pub asset: Address,
}

/// `common/src/types/shared.rs`.
pub type HubPayment = (HubAssetKey, i128);

/// `common/src/types/shared.rs`.
pub type AggregatedPayments = Vec<HubPayment>;

/// `common/src/types/shared.rs`.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum AccountPositionType {
    Deposit = 1,
    Borrow = 2,
}

/// `common/src/types/oracle.rs`.
#[derive(Clone, Debug)]
pub struct PriceFeedRaw {
    pub price_wad: i128,
    pub asset_decimals: u32,
    pub timestamp: u64,
}

/// `common/src/types/oracle.rs`.
#[derive(Clone, Copy, Debug)]
pub struct PriceFeed {
    pub price: Wad,
    pub asset_decimals: u32,
    pub timestamp: u64,
}

impl PriceFeed {
    /// Converts a raw token amount (scaled by `asset_decimals`) to its WAD-scaled USD value
    /// at this feed's price, rounding half up.
    pub fn usd_value_wad(self, env: &Env, token_amount: i128) -> Wad {
        Wad::from_token(env, token_amount, self.asset_decimals).mul(env, self.price)
    }
}

impl From<&PriceFeedRaw> for PriceFeed {
    fn from(r: &PriceFeedRaw) -> Self {
        Self {
            price: Wad::from(r.price_wad),
            asset_decimals: r.asset_decimals,
            timestamp: r.timestamp,
        }
    }
}

impl From<&PriceFeed> for PriceFeedRaw {
    fn from(t: &PriceFeed) -> Self {
        Self {
            price_wad: t.price.raw(),
            asset_decimals: t.asset_decimals,
            timestamp: t.timestamp,
        }
    }
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct MarketIndexRaw {
    pub borrow_index: i128,
    pub supply_index: i128,
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct MarketIndex {
    pub borrow_index: Ray,
    pub supply_index: Ray,
}

impl From<&MarketIndexRaw> for MarketIndex {
    fn from(r: &MarketIndexRaw) -> Self {
        Self {
            borrow_index: Ray::from(r.borrow_index),
            supply_index: Ray::from(r.supply_index),
        }
    }
}

impl From<&MarketIndex> for MarketIndexRaw {
    fn from(t: &MarketIndex) -> Self {
        Self {
            borrow_index: t.borrow_index.raw(),
            supply_index: t.supply_index.raw(),
        }
    }
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct AccountPositionRaw {
    pub scaled_amount: i128,
    pub liquidation_threshold: u32,
    pub liquidation_bonus: u32,
    pub loan_to_value: u32,
    pub liquidation_fees: u32,
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct AccountPosition {
    pub scaled_amount: Ray,
    pub liquidation_threshold: Bps,
    pub liquidation_bonus: Bps,
    pub loan_to_value: Bps,
    pub liquidation_fees: Bps,
}

impl From<&AccountPositionRaw> for AccountPosition {
    fn from(r: &AccountPositionRaw) -> Self {
        Self {
            scaled_amount: Ray::from(r.scaled_amount),
            liquidation_threshold: Bps::from(i128::from(r.liquidation_threshold)),
            liquidation_bonus: Bps::from(i128::from(r.liquidation_bonus)),
            loan_to_value: Bps::from(i128::from(r.loan_to_value)),
            liquidation_fees: Bps::from(i128::from(r.liquidation_fees)),
        }
    }
}

impl From<&AccountPosition> for AccountPositionRaw {
    fn from(t: &AccountPosition) -> Self {
        Self {
            scaled_amount: t.scaled_amount.raw(),
            liquidation_threshold: t.liquidation_threshold.raw() as u32,
            liquidation_bonus: t.liquidation_bonus.raw() as u32,
            loan_to_value: t.loan_to_value.raw() as u32,
            liquidation_fees: t.liquidation_fees.raw() as u32,
        }
    }
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ScaledPositionRaw {
    pub scaled_amount: i128,
}

impl From<&AccountPosition> for ScaledPositionRaw {
    fn from(t: &AccountPosition) -> Self {
        Self {
            scaled_amount: t.scaled_amount.raw(),
        }
    }
}

impl From<&DebtPosition> for ScaledPositionRaw {
    fn from(t: &DebtPosition) -> Self {
        Self {
            scaled_amount: t.scaled_amount.raw(),
        }
    }
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug)]
pub struct PoolAction {
    pub position: ScaledPositionRaw,

    pub amount: i128,
    pub hub_asset: HubAssetKey,
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug)]
pub struct PoolSupplyEntry {
    pub action: PoolAction,
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug)]
pub struct PoolWithdrawEntry {
    pub action: PoolAction,

    pub protocol_fee: i128,
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug)]
pub struct PoolSeizeEntry {
    pub hub_asset: HubAssetKey,
    pub side: AccountPositionType,
    pub position: ScaledPositionRaw,
}

/// `common/src/types/pool.rs` (the pool's per-leg mutation result). The
/// fields are read by the extracted Controller repayment merge.
#[derive(Clone, Debug)]
pub struct PoolPositionMutation {
    pub position: ScaledPositionRaw,
    pub market_index: MarketIndexRaw,

    pub actual_amount: i128,

    pub asset_decimals: u32,
}

/// `common/src/types/controller.rs`.
#[derive(Clone, Debug)]
pub struct AssetConfig {
    pub loan_to_value: Bps,

    pub liquidation_threshold: Bps,

    pub liquidation_bonus: Bps,

    pub liquidation_fees: Bps,
    pub is_collateralizable: bool,
    pub is_borrowable: bool,
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DebtPositionRaw {
    pub scaled_amount: i128,
}

/// `common/src/types/pool.rs`.
#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub struct DebtPosition {
    pub scaled_amount: Ray,
}

impl From<&DebtPositionRaw> for DebtPosition {
    fn from(r: &DebtPositionRaw) -> Self {
        Self {
            scaled_amount: Ray::from(r.scaled_amount),
        }
    }
}

impl From<&DebtPosition> for DebtPositionRaw {
    fn from(t: &DebtPosition) -> Self {
        Self {
            scaled_amount: t.scaled_amount.raw(),
        }
    }
}

/// `common/src/types/controller.rs`.
#[derive(Clone, Debug)]
pub struct PaymentTuple {
    pub asset: Address,
    pub amount: i128,
}

/// `common/src/types/controller.rs`.
#[derive(Clone, Debug)]
pub struct SeizeEntry {
    pub hub_asset: HubAssetKey,
    pub amount: i128,
    pub protocol_fee: i128,
    pub scaled_amount: i128,
    pub bonus_scaled: i128,
    pub liquidation_fees: u32,
    pub feed: PriceFeedRaw,
    pub market_index: MarketIndexRaw,
}

/// `common/src/types/controller.rs`.
#[derive(Clone, Debug)]
pub struct RepayEntry {
    pub hub_asset: HubAssetKey,
    pub amount: i128,
    pub usd_wad: i128,
    pub feed: PriceFeedRaw,
    pub market_index: MarketIndexRaw,
}

/// `common/src/types/controller.rs`.
#[derive(Clone, Debug)]
pub struct LiquidationResult {
    pub seized: Vec<SeizeEntry>,
    pub repaid: Vec<RepayEntry>,
    pub refunds: Vec<PaymentTuple>,
    pub max_debt_usd: i128,
    pub bonus_bps: i128,
}

/// `common/src/types/controller.rs` (without `mode`).
#[derive(Clone, Debug)]
pub struct Account {
    pub owner: Address,
    pub spoke_id: u32,
    pub supply_positions: Map<HubAssetKey, AccountPositionRaw>,
    pub borrow_positions: Map<HubAssetKey, DebtPositionRaw>,
}

impl Account {
    pub fn is_empty(&self) -> bool {
        self.supply_positions.is_empty() && self.borrow_positions.is_empty()
    }

    pub fn debt_free(&self) -> bool {
        self.borrow_positions.is_empty()
    }

    pub fn get_or_create_debt_position(&self, hub_asset: &HubAssetKey) -> DebtPosition {
        self.borrow_positions
            .get(hub_asset.clone())
            .map(|raw| DebtPosition::from(&raw))
            .unwrap_or(DebtPosition {
                scaled_amount: Ray::ZERO,
            })
    }

    /// Copied verbatim from `common/src/types/controller.rs`.
    pub fn get_or_create_supply_position(
        &self,
        hub_asset: &HubAssetKey,
        config: &AssetConfig,
    ) -> AccountPosition {
        self.supply_positions
            .get(hub_asset.clone())
            .map(|raw| AccountPosition::from(&raw))
            .unwrap_or(AccountPosition {
                scaled_amount: Ray::ZERO,
                liquidation_threshold: config.liquidation_threshold,
                liquidation_bonus: config.liquidation_bonus,
                loan_to_value: config.loan_to_value,
                liquidation_fees: config.liquidation_fees,
            })
    }
}

/// `common/src/types/controller.rs`.
#[derive(Clone, Debug)]
pub struct SpokeAssetConfig {
    pub is_collateralizable: bool,
    pub is_borrowable: bool,
    pub paused: bool,
    pub frozen: bool,

    pub no_seize: bool,
    pub loan_to_value: u32,
    pub liquidation_threshold: u32,
    pub liquidation_bonus: u32,
    pub liquidation_fees: u32,
    pub supply_cap: i128,
    pub borrow_cap: i128,
}

/// `common/src/types/controller.rs`.
#[derive(Clone, Debug, Default)]
pub struct SpokeUsageRaw {
    pub supplied_scaled_ray: i128,

    pub borrowed_scaled_ray: i128,
}

#[derive(Clone, Copy)]
pub struct AccountMeta {
    pub spoke_id: u32,
    pub mode: PositionMode,
}

#[derive(Copy, Clone, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum PositionMode {
    Normal = 0,
    Multiply = 1,
    Long = 2,
    Short = 3,
}

/// Per-account caps on the number of distinct supply and borrow positions held at once.
#[derive(Clone, Debug)]
pub struct PositionLimits {
    pub max_borrow_positions: u32,
    pub max_supply_positions: u32,
}

/// Projection of the Pool sync response used by entry isolation.
pub struct PoolSyncData {
    pub params: MarketParamsRaw,
}

pub struct MarketParamsRaw {
    pub max_borrow_rate: i128,

    pub base_borrow_rate: i128,

    pub slope1: i128,

    pub slope2: i128,

    pub slope3: i128,

    pub mid_utilization: i128,

    pub optimal_utilization: i128,

    pub max_utilization: i128,

    pub reserve_factor: u32,

    pub is_flashloanable: bool,

    pub flashloan_fee: u32,
    pub asset_id: Address,

    pub asset_decimals: u32,
}

pub struct InterestRateModel {
    pub max_borrow_rate: i128,

    pub base_borrow_rate: i128,
    pub slope1: i128,
    pub slope2: i128,
    pub slope3: i128,

    pub mid_utilization: i128,

    pub optimal_utilization: i128,

    pub max_utilization: i128,

    pub reserve_factor: u32,

    pub is_flashloanable: bool,

    pub flashloan_fee: u32,
}

#[derive(Clone, Debug)]
pub struct PoolAmountMutation {
    pub actual_amount: i128,
}

/// Stored configuration for a registered position manager: whether it is currently active.
#[derive(Clone, Debug)]
pub struct PositionManagerConfig {
    pub is_active: bool,
}

#[derive(Clone, Copy, Debug, Eq, PartialEq)]
pub enum SeizeMode {
    Transfer,
    Credit(u64),
}

#[derive(Clone, Debug)]
pub struct PoolBorrowEntry {
    pub action: PoolAction,
}

impl From<&SpokeAssetConfig> for AssetConfig {
    fn from(c: &SpokeAssetConfig) -> Self {
        Self {
            loan_to_value: Bps::from(i128::from(c.loan_to_value)),
            liquidation_threshold: Bps::from(i128::from(c.liquidation_threshold)),
            liquidation_bonus: Bps::from(i128::from(c.liquidation_bonus)),
            liquidation_fees: Bps::from(i128::from(c.liquidation_fees)),
            is_collateralizable: c.is_collateralizable,
            is_borrowable: c.is_borrowable,
        }
    }
}
