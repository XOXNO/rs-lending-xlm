//! Stand-in for `contracts/controller/src/positions/`.
//! Types (`LegOutcome`, `LegDirection`, `FreezePolicy`, `PositionSides`,
//! `WithdrawKind`, `WithdrawalRequest`, `RepaymentRequest`) and position
//! lookup helpers (`get_supply_position_or_panic`, `get_debt_position_or_panic`)
//! are verbatim copies checked by `check_standins.py`; pool-mutating functions
//! are opaque to Charon.
use common::errors::CollateralError;
use common::math::fp::Ray;
use common::types::{
    Account, AccountPosition, AccountPositionType, AggregatedPayments, DebtPosition, HubAssetKey,
    MarketIndexRaw, PoolAction, PoolPositionMutation, ScaledPositionRaw,
};
use soroban_sdk::{panic_with_error, Address, Env};

use crate::context::Context;
use crate::events;
use crate::{account, storage};

pub(crate) struct LegOutcome {
    pub new_scaled: Ray,
    pub market_index: MarketIndexRaw,
    pub amount: i128,
}

#[derive(Clone, Copy)]
pub(crate) enum LegDirection {
    Entry { asset_decimals: u32 },
    Exit,
}

#[derive(Clone, Copy)]
pub(crate) enum FreezePolicy {
    BlockOnEntry,
    AllowOnExit,
    SeizureLeg,
}

#[derive(Copy, Clone, PartialEq)]
pub(crate) enum PositionSides {
    Supply,
    Debt,
    Both,
}

#[derive(Clone, Copy, PartialEq, Eq)]
pub(crate) enum WithdrawKind {
    Normal,
    Liquidation,
}

pub(crate) struct WithdrawalRequest<'a> {
    pub hub_asset: &'a HubAssetKey,
    pub amount: i128,
    pub position: &'a AccountPosition,
}

pub(crate) struct RepaymentRequest<'a> {
    pub hub_asset: &'a HubAssetKey,
    pub position: &'a DebtPosition,
    pub amount: i128,
}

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

pub(crate) fn enforce_post_pool_solvency(
    _env: &Env,
    _cache: &mut Context,
    _account: &mut Account,
) -> bool {
    unimplemented!("post-pool solvency")
}

pub(crate) fn persist_account_positions(
    env: &Env,
    account_id: u64,
    account: &Account,
    sides: PositionSides,
    remove_if_empty: bool,
) {
    if sides != PositionSides::Debt {
        storage::set_supply_positions(env, account_id, &account.supply_positions);
    }
    if sides != PositionSides::Supply {
        storage::set_debt_positions(env, account_id, &account.borrow_positions);
    }
    storage::renew_user_account(env, account_id);
    if remove_if_empty {
        account::cleanup_account_if_empty(env, account, account_id);
    }
}

pub(crate) fn finalize_position_flow(
    env: &Env,
    account_id: u64,
    account: &Account,
    cache: &mut Context,
    sides: PositionSides,
    remove_if_empty: bool,
) {
    cache.persist_spoke_usage();
    persist_account_positions(env, account_id, account, sides, remove_if_empty);
    cache.emit_position_batch(account_id, account);
}

pub(crate) fn enforce_spoke_asset_flags(
    _env: &Env,
    _cache: &mut Context,
    _spoke_id: u32,
    _hub_asset: &HubAssetKey,
    _policy: FreezePolicy,
) {
    unimplemented!("spoke asset flags")
}

pub(crate) fn require_can_supply(
    _env: &Env,
    _cache: &mut Context,
    _spoke_id: u32,
    _hub_asset: &HubAssetKey,
) {
    unimplemented!("can supply")
}

pub(crate) fn validate_position_entry_gates(
    _env: &Env,
    _account: &Account,
    _aggregated: &AggregatedPayments,
    _cache: &mut Context,
    _position_type: AccountPositionType,
) {
    unimplemented!("entry gates")
}

pub(crate) fn borrow_into_controller(
    _env: &Env,
    _account: &mut Account,
    _hub_debt: &HubAssetKey,
    _amount: i128,
    _charge_fee: bool,
    _action: events::PositionAction,
    _cache: &mut Context,
) -> i128 {
    unimplemented!("borrow into controller")
}

pub(crate) fn execute_withdrawal(
    _env: &Env,
    _account: &mut Account,
    _recipient: &Address,
    _action: events::PositionAction,
    _req: WithdrawalRequest<'_>,
    _cache: &mut Context,
) -> PoolPositionMutation {
    unimplemented!("execute withdrawal")
}

pub(crate) fn repay_prefunded_position(
    _env: &Env,
    _account: &mut Account,
    _refund_to: &Address,
    _action: events::PositionAction,
    _req: RepaymentRequest<'_>,
    _cache: &mut Context,
) -> PoolPositionMutation {
    unimplemented!("repay prefunded")
}

pub(crate) fn merge_withdraw_leg(
    _env: &Env,
    _account: &mut Account,
    _action: events::PositionAction,
    _hub_asset: &HubAssetKey,
    _kind: WithdrawKind,
    _outcome: &LegOutcome,
    _cache: &mut Context,
) {
    unimplemented!("merge withdraw leg")
}

pub(crate) fn merge_debt_leg(
    _env: &Env,
    _account: &mut Account,
    _action: events::PositionAction,
    _hub_asset: &HubAssetKey,
    _direction: LegDirection,
    _outcome: &LegOutcome,
    _cache: &mut Context,
) {
    unimplemented!("merge debt leg")
}

pub(crate) mod supply {
    use common::types::{Account, AggregatedPayments};
    use soroban_sdk::{Address, Env};

    use crate::context::Context;

    pub(crate) fn process_deposit(
        _env: &Env,
        _caller: &Address,
        _account: &mut Account,
        _aggregated: &AggregatedPayments,
        _cache: &mut Context,
    ) {
        unimplemented!("process deposit")
    }
}
