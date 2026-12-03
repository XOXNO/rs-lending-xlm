//! The production liquidation modules (see `liquidation/mod.rs`) and
//! stand-ins for the helpers `liquidation/apply.rs` imports from
//! `contracts/controller/src/positions/{mod,debt,supply}.rs`:
//!
//! * `make_pool_action`, `get_supply_position_or_panic`, `FreezePolicy` and
//!   `WithdrawKind`: copied verbatim.
//! * `enforce_spoke_asset_flags`: copied verbatim; its cached listing read is opaque.
//! * `apply_withdraw_batch`: opaque Pool call modeled in `FunsExternal.lean`.

pub mod liquidation;
mod recipient;
pub(crate) use recipient::require_external_recipient;
mod withdraw_entry;
mod repay_entry;
mod repay_prefunded;
pub(crate) use repay_prefunded::{repay_prefunded_position, RepaymentRequest};
#[path = "../../../../../contracts/controller/src/positions/supply_entry.rs"]
mod supply_entry;
#[path = "../../../../../contracts/controller/src/positions/finalize.rs"]
mod finalize;
pub(crate) use finalize::{finalize_position_flow, PositionSides};

#[path = "../../../../../contracts/controller/src/positions/supply_deposit.rs"]
mod supply_deposit;
pub mod supply {
    pub(crate) use super::supply_deposit::process_deposit;
}

/// Requires an active hub, an active spoke listing, and neither pause nor
/// freeze. Returns the config for the supply or borrow permission check.
fn require_listed_unhalted_config(
    env: &Env,
    cache: &mut Context,
    spoke_id: u32,
    hub_asset: &HubAssetKey,
) -> AssetConfig {
    cache.require_hub_active(hub_asset.hub_id);
    let asset_config = cache.require_listed_active_config(spoke_id, hub_asset);
    enforce_spoke_asset_flags(env, cache, spoke_id, hub_asset, FreezePolicy::BlockOnEntry);
    asset_config
}

/// Requires an active, unhalted listing that permits borrowing.
pub(crate) fn require_can_borrow(
    env: &Env,
    cache: &mut Context,
    spoke_id: u32,
    hub_asset: &HubAssetKey,
) {
    let asset_config = require_listed_unhalted_config(env, cache, spoke_id, hub_asset);
    assert_with_error!(
        env,
        asset_config.is_borrowable,
        CollateralError::AssetNotBorrowable
    );
}

/// Requires an active, unhalted listing that permits collateral supply.
pub(crate) fn require_can_supply(
    env: &Env,
    cache: &mut Context,
    spoke_id: u32,
    hub_asset: &HubAssetKey,
) {
    let asset_config = require_listed_unhalted_config(env, cache, spoke_id, hub_asset);
    assert_with_error!(
        env,
        asset_config.is_collateralizable,
        CollateralError::NotCollateral
    );
}

/// Checks position-count limits and entry permissions for all aggregated assets.
pub(crate) fn validate_position_entry_gates(
    env: &Env,
    account: &Account,
    aggregated: &AggregatedPayments,
    cache: &mut Context,
    position_type: AccountPositionType,
) {
    validation::validate_bulk_position_limits(env, account, position_type, aggregated);
    if matches!(position_type, AccountPositionType::Deposit) {
        validation::require_whole_unit_isolation(env, cache, account, aggregated);
    }

    for (hub_asset, _) in aggregated {
        match position_type {
            AccountPositionType::Deposit => {
                require_can_supply(env, cache, account.spoke_id, &hub_asset);
            }
            AccountPositionType::Borrow => {
                require_can_borrow(env, cache, account.spoke_id, &hub_asset);
            }
        }
    }
}

#[path = "../../../../../contracts/controller/src/positions/debt_settlement.rs"]
mod debt_settlement;
#[path = "../../../../../contracts/controller/src/positions/withdraw_settlement.rs"]
mod withdraw_settlement;
pub(crate) use debt_settlement::{apply_repay_batch, merge_debt_leg};

use crate::context::Context;
use crate::errors::{CollateralError, SpokeError};
use crate::events;
use crate::risk::{self, validation};
use crate::math::fp::Ray;
use crate::spoke_usage::UsageSide;
use crate::types::{
    Account, AccountPosition, AccountPositionType, AggregatedPayments, AssetConfig, DebtPosition,
    HubAssetKey, MarketIndexRaw, PoolAction,
    PoolPositionMutation, PoolWithdrawEntry, ScaledPositionRaw,
};
use soroban_sdk::{assert_with_error, panic_with_error, Address, Env, Vec};

/// Spoke-asset flag policy (`positions/mod.rs`).
#[derive(Clone, Copy, PartialEq)]
pub(crate) enum FreezePolicy {
    /// New exposure: rejects `paused` and `frozen`.
    BlockOnEntry,
    /// User-initiated exit: rejects `paused`, tolerates `frozen`.
    AllowOnExit,
    /// Liquidation seizure: rejects `no_seize` only, tolerates `paused` and `frozen`.
    SeizureLeg,
}

/// `positions/supply.rs`.
#[derive(Clone, Copy, PartialEq)]
pub(crate) enum WithdrawKind {
    Normal,
    Liquidation,
}

/// Production halt policy, with the typed listing read left opaque.
pub(crate) fn enforce_spoke_asset_flags(
    env: &Env,
    cache: &mut Context,
    spoke_id: u32,
    hub_asset: &HubAssetKey,
    freeze: FreezePolicy,
) {
    if let Some(sa) = cache.cached_spoke_asset(spoke_id, hub_asset) {
        match freeze {
            FreezePolicy::BlockOnEntry => {
                assert_with_error!(env, !sa.paused, SpokeError::SpokeAssetPaused);
                assert_with_error!(env, !sa.frozen, SpokeError::SpokeAssetFrozen);
            }
            FreezePolicy::AllowOnExit => {
                assert_with_error!(env, !sa.paused, SpokeError::SpokeAssetPaused);
            }
            FreezePolicy::SeizureLeg => {
                assert_with_error!(env, !sa.no_seize, SpokeError::SpokeAssetSeizureHalted);
            }
        }
    }
}

/// Withdraws the entries through the pool and applies the results to `account`. Opaque.
pub(crate) fn apply_withdraw_batch(
    _env: &Env,
    _account: &mut Account,
    _recipient: &Address,
    _kind: WithdrawKind,
    _action: events::PositionAction,
    _entries: &Vec<PoolWithdrawEntry>,
    _cache: &mut Context,
) -> Vec<PoolPositionMutation> {
    unimplemented!("opaque: modelled in FunsExternal.lean")
}

/// Copied verbatim from `positions/mod.rs`.
pub(crate) fn make_pool_action(
    position: impl Into<ScaledPositionRaw>,
    amount: i128,
    hub_asset: HubAssetKey,
) -> PoolAction {
    PoolAction {
        position: position.into(),
        amount,
        hub_asset,
    }
}

/// Copied verbatim from `positions/mod.rs`.
pub(crate) fn get_supply_position_or_panic(
    env: &Env,
    account: &Account,
    hub_asset: &HubAssetKey,
) -> AccountPosition {
    (&account
        .supply_positions
        .get(hub_asset.clone())
        .unwrap_or_else(|| panic_with_error!(env, CollateralError::CollateralPositionNotFound)))
        .into()
}

pub(crate) struct LegOutcome {
    pub new_scaled: Ray,
    pub market_index: MarketIndexRaw,
    pub amount: i128,
}

impl From<&PoolPositionMutation> for LegOutcome {
    fn from(mutation: &PoolPositionMutation) -> Self {
        Self {
            new_scaled: Ray::from(mutation.position.scaled_amount),
            market_index: mutation.market_index.clone(),
            amount: mutation.actual_amount,
        }
    }
}

#[derive(Clone, Copy)]
pub(crate) enum LegDirection {
    Entry { asset_decimals: u32 },
    Exit,
}

/// Applies the scaled position delta to spoke usage. Entries enforce caps using the leg's market
/// index and asset decimals.
pub(crate) fn apply_leg_usage(
    env: &Env,
    cache: &mut Context,
    spoke_id: u32,
    side: UsageSide,
    hub_asset: &HubAssetKey,
    direction: LegDirection,
    old_scaled: Ray,
    outcome: &LegOutcome,
) {
    match direction {
        LegDirection::Entry { asset_decimals } => cache.apply_spoke_entry(
            spoke_id,
            side,
            hub_asset,
            outcome.new_scaled.checked_sub(env, old_scaled),
            &outcome.market_index,
            asset_decimals,
        ),
        LegDirection::Exit => cache.apply_spoke_exit(
            spoke_id,
            side,
            hub_asset,
            old_scaled.checked_sub(env, outcome.new_scaled),
        ),
    }
}

pub(crate) fn get_debt_position_or_panic(
    env: &Env,
    account: &Account,
    hub_asset: &HubAssetKey,
) -> DebtPosition {
    (&account
        .borrow_positions
        .get(hub_asset.clone())
        .unwrap_or_else(|| panic_with_error!(env, CollateralError::DebtPositionNotFound)))
        .into()
}

/// Restamps listed supply LTVs, then checks collateral coverage, health factor,
/// and minimum borrow collateral. Returns whether any supply position changed.
pub(crate) fn enforce_post_pool_solvency(
    env: &Env,
    cache: &mut Context,
    account: &mut Account,
) -> bool {
    let restamped = risk::restamp_listed_supply_ltv(cache, account);
    validation::require_post_pool_risk_gates(env, cache, account);
    restamped
}
