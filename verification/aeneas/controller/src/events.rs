//! `PositionAction` from `contracts/controller/src/events/mod.rs`, limited to
//! the variants the included liquidation code emits (codes match production).

use crate::types::SpokeConfig;
use soroban_sdk::{Address, Env};

/// Payload from `contracts/controller/src/events/config.rs`.
pub struct EventSpoke {
    pub spoke_id: u32,
    pub is_deprecated: bool,
    pub liquidation_target_hf_wad: i128,
    pub hf_for_max_bonus_wad: i128,
    pub liquidation_bonus_factor_bps: u32,
}

impl EventSpoke {
    pub fn new(spoke_id: u32, spoke: &SpokeConfig) -> Self {
        Self {
            spoke_id,
            is_deprecated: spoke.is_deprecated,
            liquidation_target_hf_wad: spoke.liquidation_target_hf_wad,
            hf_for_max_bonus_wad: spoke.hf_for_max_bonus_wad,
            liquidation_bonus_factor_bps: spoke.liquidation_bonus_factor_bps,
        }
    }
}

pub struct UpdateSpokeEvent {
    pub spoke: EventSpoke,
}

impl UpdateSpokeEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("spoke config event publication")
    }
}

pub struct CreateHubEvent {
    pub hub_id: u32,
}

impl CreateHubEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("hub config event publication")
    }
}

#[derive(Clone, Copy, Debug, PartialEq, Eq)]
#[repr(u32)]
pub enum PositionAction {
    Borrow = 1,
    Supply = 0,
    Withdraw = 2,
    Repay = 3,
    LiqRepay = 4,
    LiqSeize = 5,
    SwDebtR = 8,
    SwColWd = 9,
    RpColWd = 10,
    RpColR = 11,
    LiqCredit = 15,
    Migrate = 13,
    FlashPos = 16,
    Multiply = 6,
    ParamUpd = 7,
    RpColNet = 14,
}

pub struct ClaimRevenueEvent {
    pub hub_id: u32,
    pub asset: Address,
    pub caller: Address,
    pub accumulator: Address,
    pub amount: i128,
}

impl ClaimRevenueEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("opaque: ClaimRevenue event publication")
    }
}

use common::types::{InterestRateModel, MarketParamsRaw};

/// Emitted when a market is created for `(hub_id, base_asset)` at `market_address`. The event
/// flattens the curve fields and reserve factor. It omits the flash-loan settings and asset
/// decimals.
pub struct CreateMarketEvent {
    pub hub_id: u32,
    pub base_asset: Address,
    pub max_borrow_rate: i128,
    pub base_borrow_rate: i128,
    pub slope1: i128,
    pub slope2: i128,
    pub slope3: i128,
    pub mid_utilization: i128,
    pub optimal_utilization: i128,
    pub max_utilization: i128,
    pub reserve_factor: u32,
    pub market_address: Address,
}

impl CreateMarketEvent {
    /// Copies curve fields and reserve factor and uses the supplied market identity.
    pub fn from_params(
        hub_id: u32,
        base_asset: Address,
        market_address: Address,
        params: &MarketParamsRaw,
    ) -> Self {
        Self {
            hub_id,
            base_asset,
            max_borrow_rate: params.max_borrow_rate,
            base_borrow_rate: params.base_borrow_rate,
            slope1: params.slope1,
            slope2: params.slope2,
            slope3: params.slope3,
            mid_utilization: params.mid_utilization,
            optimal_utilization: params.optimal_utilization,
            max_utilization: params.max_utilization,
            reserve_factor: params.reserve_factor,
            market_address,
        }
    }

    pub fn publish(&self, _env: &Env) {
        unimplemented!("opaque: CreateMarket event publication")
    }
}

/// Emitted when the rate model is replaced for `(hub_id, asset)`. The event flattens the curve
/// fields and reserve factor. It omits the flash-loan settings.
pub struct UpdateMarketParamsEvent {
    pub hub_id: u32,
    pub asset: Address,
    pub max_borrow_rate: i128,
    pub base_borrow_rate: i128,
    pub slope1: i128,
    pub slope2: i128,
    pub slope3: i128,
    pub mid_utilization: i128,
    pub optimal_utilization: i128,
    pub max_utilization: i128,
    pub reserve_factor: u32,
}

impl UpdateMarketParamsEvent {
    /// Copies the model's curve fields and reserve factor.
    pub fn from_rate_model(hub_id: u32, asset: Address, model: &InterestRateModel) -> Self {
        Self {
            hub_id,
            asset,
            max_borrow_rate: model.max_borrow_rate,
            base_borrow_rate: model.base_borrow_rate,
            slope1: model.slope1,
            slope2: model.slope2,
            slope3: model.slope3,
            mid_utilization: model.mid_utilization,
            optimal_utilization: model.optimal_utilization,
            max_utilization: model.max_utilization,
            reserve_factor: model.reserve_factor,
        }
    }

    pub fn publish(&self, _env: &Env) {
        unimplemented!("opaque: UpdateMarketParams event publication")
    }
}

pub struct FlashLoanEvent {
    pub hub_id: u32,
    pub asset: Address,
    pub receiver: Address,
    pub caller: Address,
    pub amount: i128,
    pub fee: i128,
}

impl FlashLoanEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("opaque: FlashLoan event publication")
    }
}

pub struct CleanBadDebtEvent {
    pub account_id: u64,
    pub total_borrow_usd_wad: i128,
    pub total_collateral_usd_wad: i128,
}

impl CleanBadDebtEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("opaque: CleanBadDebtEvent publication")
    }
}

pub struct LiquidationEvent {
    pub liquidator: Address,
    pub account_id: u64,
    pub repaid_usd_wad: i128,
    pub bonus_bps: i128,
}

impl LiquidationEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("opaque: LiquidationEvent publication")
    }
}

pub struct FlashPositionEvent {
    pub account_id: u64,
    pub hub_id: u32,
    pub asset: Address,
    pub receiver: Address,
    pub caller: Address,
    pub amount: i128,
    pub amount_received: i128,
    pub fee: i128,
}

impl FlashPositionEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("typed Flash Position event")
    }
}

pub struct InitialMultiplyPaymentEvent {
    pub token: Address,
    pub amount: i128,
    pub account_id: u64,
}

impl InitialMultiplyPaymentEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("typed initial Multiply payment event")
    }
}

pub struct BlendMigrationEvent {
    pub account_id: u64,
    pub blend_pool: Address,
    pub collateral_count: u32,
    pub supply_count: u32,
    pub debt_count: u32,
}

impl BlendMigrationEvent {
    pub fn publish(&self, _env: &Env) {
        unimplemented!("opaque: migration event publication")
    }
}
