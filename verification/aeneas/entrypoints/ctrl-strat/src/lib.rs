//! Verbatim `contracts/controller/src/strategies/` + `payments.rs` + `constants.rs`
//! + `events/mod.rs` extraction crate.
#![no_std]
#![allow(dead_code, unused_imports, clippy::too_many_arguments)]

#[path = "../../../../../contracts/controller/src/constants.rs"]
pub mod constants;

#[path = "../../../../../contracts/controller/src/events/mod.rs"]
pub mod events;

#[path = "../../../../../contracts/controller/src/payments.rs"]
pub mod payments;

#[path = "../../../../../contracts/controller/src/strategies/mod.rs"]
pub mod strategies;

pub mod account;
pub mod config;
pub mod context;
pub mod external;
pub mod positions;
pub mod risk;
pub mod storage;

/// Thin `pub` forwarding wrappers exposing `pub(crate)` production controller
/// strategy functions to the root `entrypoints-aeneas` crate so Charon + Aeneas
/// emit their full Lean bodies unconditionally.
pub mod roots {
    use common::types::{
        Account, AccountPosition, DebtPosition, HubAssetKey, HubPayment, PoolAction,
        PositionMode, StrategySwap,
    };
    use soroban_sdk::{Address, Bytes, Env, Vec};

    use crate::payments;
    use crate::strategies;

    pub fn aggregate_positive_payments(env: &Env, p: &Vec<HubPayment>) -> Vec<HubPayment> {
        payments::aggregate_positive_payments(env, p)
    }
    pub fn make_supply_action(
        position: &AccountPosition,
        amount: i128,
        hub_asset: HubAssetKey,
    ) -> PoolAction {
        crate::positions::make_pool_action(position, amount, hub_asset)
    }
    pub fn make_debt_action(
        position: &DebtPosition,
        amount: i128,
        hub_asset: HubAssetKey,
    ) -> PoolAction {
        crate::positions::make_pool_action(position, amount, hub_asset)
    }
    pub fn process_flash_loan(
        env: &Env,
        caller: &Address,
        hub_asset: &HubAssetKey,
        amount: i128,
        receiver: &Address,
        data: &Bytes,
    ) {
        strategies::flash_loan::process_flash_loan(env, caller, hub_asset, amount, receiver, data)
    }
    pub fn process_repay_debt_with_collateral(
        env: &Env,
        caller: &Address,
        account_id: u64,
        collateral: &HubAssetKey,
        collateral_amount: i128,
        debt: &HubAssetKey,
        swap: &StrategySwap,
        close_position: bool,
    ) {
        strategies::repay_debt_with_collateral::process_repay_debt_with_collateral(
            env,
            caller,
            strategies::repay_debt_with_collateral::RepayWithCollateralParams {
                account_id,
                collateral,
                collateral_amount,
                debt,
                swap,
                close_position,
            },
        )
    }
    pub fn process_swap_collateral(
        env: &Env,
        caller: &Address,
        account_id: u64,
        current: &HubAssetKey,
        from_amount: i128,
        new: &HubAssetKey,
        swap: &StrategySwap,
    ) {
        strategies::swap_collateral::process_swap_collateral(
            env,
            caller,
            strategies::swap_collateral::SwapCollateralParams {
                account_id,
                current,
                from_amount,
                new,
                swap,
            },
        )
    }
    pub fn process_swap_debt(
        env: &Env,
        caller: &Address,
        account_id: u64,
        existing_debt: &HubAssetKey,
        new_debt_amount: i128,
        new_debt: &HubAssetKey,
        swap: &StrategySwap,
    ) {
        strategies::swap_debt::process_swap_debt(
            env,
            caller,
            strategies::swap_debt::SwapDebtParams {
                account_id,
                existing_debt,
                new_debt_amount,
                new_debt,
                swap,
            },
        )
    }
    pub fn require_flash_position_still_open(
        env: &Env,
        account: &Account,
        debt: &HubAssetKey,
    ) {
        strategies::flash_position::require_flash_position_still_open(env, account, debt)
    }
}
