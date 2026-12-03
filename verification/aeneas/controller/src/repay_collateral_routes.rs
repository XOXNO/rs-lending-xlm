//! Source-checked branch dispatch for collateral repayment.
use crate::context::Context;
use crate::errors::{CollateralError, GenericError};
use crate::events;
use crate::positions::get_debt_position_or_panic;
use crate::routed_swap_effects::{
    repay_debt_from_controller, withdraw_and_swap_from_supply, StrategyRepay,
};
use crate::types::{Account, HubAssetKey};
use soroban_sdk::{assert_with_error, Address, Bytes, Env};

type StrategySwap = Bytes;

fn net_settle_collateral_against_debt(
    _env: &Env, _account: &mut Account, _cache: &mut Context, _asset: &HubAssetKey,
    _amount: i128, _action: events::PositionAction,
) -> i128 {
    unimplemented!("opaque: direct Pool net settlement and Controller merges")
}

fn repay_via_collateral_swap(
    env: &Env,
    caller: &Address,
    account: &mut Account,
    cache: &mut Context,
    collateral: &HubAssetKey,
    collateral_amount: i128,
    debt: &HubAssetKey,
    swap: &StrategySwap,
) {
    let debt_pos = get_debt_position_or_panic(env, account, debt);

    let debt_available = withdraw_and_swap_from_supply(
        env,
        account,
        cache,
        caller,
        collateral,
        collateral_amount,
        &debt.asset,
        swap,
        events::PositionAction::RpColWd,
    );

    repay_debt_from_controller(
        env,
        account,
        cache,
        caller,
        StrategyRepay {
            debt,
            debt_available,
            debt_pos: &debt_pos,
            action: events::PositionAction::RpColR,
        },
    );
}

fn execute_withdraw_all(
    _env: &Env, _account: &mut Account, _destination: &Address, _cache: &mut Context,
    _asset: &HubAssetKey,
) {
    unimplemented!("opaque: remaining Controller collateral withdrawal")
}

/// Dispatches an empty same-market route directly to net settlement.
pub(crate) fn settle_collateral_debt(
    env: &Env,
    caller: &Address,
    account: &mut Account,
    cache: &mut Context,
    collateral: &HubAssetKey,
    collateral_amount: i128,
    debt: &HubAssetKey,
    swap: &StrategySwap,
) {
    if collateral == debt {
        // Same-market netting moves no tokens, so a swap route is invalid.
        assert_with_error!(env, swap.is_empty(), GenericError::InvalidPayments);
        net_settle_collateral_against_debt(
            env,
            account,
            cache,
            collateral,
            collateral_amount,
            events::PositionAction::RpColNet,
        );
    } else {
        repay_via_collateral_swap(
            env,
            caller,
            account,
            cache,
            collateral,
            collateral_amount,
            debt,
            swap,
        );
    }
}

/// Returns remaining collateral to the caller only after all debt is gone.
pub(crate) fn close_repaid_position(
    env: &Env,
    caller: &Address,
    account: &mut Account,
    cache: &mut Context,
    collateral: &HubAssetKey,
) {
    assert_with_error!(
        env,
        account.borrow_positions.is_empty(),
        CollateralError::CannotCloseWithRemainingDebt
    );

    execute_withdraw_all(env, account, caller, cache, collateral);
}
