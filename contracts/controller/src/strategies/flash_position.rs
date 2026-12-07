use common::errors::GenericError;
use common::types::{Account, HubAssetKey, PositionMode};
use common::validation::{require_positive_amount, require_wasm_receiver};
use soroban_sdk::{panic_with_error, token, vec, Address, Bytes, Env, IntoVal, Map, Symbol, Vec};

use crate::account;
use crate::config;
use crate::context::Context;
use crate::events::{FlashPositionEvent, PositionAction};
use crate::payments::{
    balance_delta_since, refund_controller_balance_delta, snapshot_balances,
    transfer_amount_measured,
};
use crate::positions::supply::process_deposit;
use crate::risk::validation::require_authorized_caller;
use crate::storage;
use crate::strategies::{borrow_into_controller, prefetch_strategy_prices, strategy_finalize};

use super::flash_admission::{require_flash_position_mode, require_flash_position_receiver};
use super::flash_inputs::{validate_collaterals, validate_refund_assets};
use super::flash_receipts::{
    collect_collateral_deposits, require_forwarded_receipt, require_mint_receipt,
};
pub(crate) use super::flash_still_open::require_flash_position_still_open;

pub(crate) struct FlashPositionParams<'a> {
    pub account_id: u64,
    pub spoke_id: u32,
    pub mode: PositionMode,
    pub debt: &'a HubAssetKey,
    pub amount: i128,
    pub receiver: &'a Address,
    pub data: &'a Bytes,
    pub collaterals: &'a Vec<(HubAssetKey, i128)>,
    pub refund_assets: &'a Vec<Address>,
}

/// Opens or extends a leveraged position with fee-free debt and a receiver
/// callback. Deposits measured collateral receipts and requires the debt and
/// collateral to remain open through risk checks and finalization.
pub(crate) fn process_flash_position(
    env: &Env,
    caller: &Address,
    params: FlashPositionParams<'_>,
) -> u64 {
    require_authorized_caller(env, caller);

    let FlashPositionParams {
        account_id,
        spoke_id,
        mode,
        debt,
        amount,
        receiver,
        data,
        collaterals,
        refund_assets,
    } = params;

    require_positive_amount(env, amount);
    config::require_hub_active(env, debt.hub_id);
    require_flash_position_mode(env, mode);
    require_wasm_receiver(env, receiver);

    let (controller, mut cache) = require_flash_position_receiver(env, receiver, debt);

    let (account_id, account) = account::load_or_create_account(
        env,
        caller,
        account_id,
        spoke_id,
        mode,
        account::AccountGuard::Multiply,
        &mut cache,
    );

    validate_collaterals(env, &mut cache, &account, collaterals);
    validate_refund_assets(
        env,
        &mut cache,
        account.spoke_id,
        debt.hub_id,
        collaterals,
        refund_assets,
    );

    let mut extra_assets = vec![env, debt.asset.clone()];
    for (hub_asset, _) in collaterals.iter() {
        extra_assets.push_back(hub_asset.asset.clone());
    }
    prefetch_strategy_prices(&mut cache, &account, &extra_assets);

    // Guard both forwarding and the callback, because token hooks can reenter first.
    let callback_controller = &controller;
    let (amount_received, collateral_before, refund_before, mut account, mut cache) =
        storage::with_flash_guard(env, move || {
            let mut account = account;
            let mut cache = cache;
            let amount_received =
                mint_and_forward(env, &mut account, debt, amount, receiver, &mut cache);
            // Baselines exclude funding and forwarding. Count callback receipts only.
            let collateral_before = snapshot_balances(
                env,
                callback_controller,
                collaterals.iter().map(|(hub_asset, _)| hub_asset.asset),
            );
            let refund_before = snapshot_balances(env, callback_controller, refund_assets.iter());
            invoke_receiver(
                env,
                receiver,
                caller,
                account_id,
                &debt.asset,
                amount,
                amount_received,
                callback_controller,
                data,
            );
            (
                amount_received,
                collateral_before,
                refund_before,
                account,
                cache,
            )
        });

    let deposits = collect_collateral_deposits(env, &controller, collaterals, &collateral_before);
    process_deposit(env, &controller, &mut account, &deposits, &mut cache);

    refund_listed_assets(env, caller, refund_assets, &refund_before);

    // Check before and after finalization, because its LTV refresh can prune zero-scaled supply and
    // persistence removes empty accounts.
    require_flash_position_still_open(env, &account, debt);
    strategy_finalize(env, account_id, &mut account, &mut cache);
    require_flash_position_still_open(env, &account, debt);

    FlashPositionEvent {
        account_id,
        hub_id: debt.hub_id,
        asset: debt.asset.clone(),
        receiver: receiver.clone(),
        caller: caller.clone(),
        amount,
        amount_received,
        fee: 0,
    }
    .publish(env);

    account_id
}

/// Mints fee-free debt, verifies the controller receipt against the pool result,
/// then forwards it and returns the receiver's measured receipt.
fn mint_and_forward(
    env: &Env,
    account: &mut Account,
    debt: &HubAssetKey,
    amount: i128,
    receiver: &Address,
    cache: &mut Context,
) -> i128 {
    let controller = env.current_contract_address();
    let before = token::Client::new(env, &debt.asset).balance(&controller);

    let reported = borrow_into_controller(
        env,
        account,
        debt,
        amount,
        false,
        PositionAction::FlashPos,
        cache,
    );

    let measured = balance_delta_since(env, &debt.asset, &controller, before);
    require_mint_receipt(env, reported, measured);

    let forwarded = transfer_amount_measured(
        env,
        &debt.asset,
        &controller,
        receiver,
        measured,
        GenericError::AmountMustBePositive,
    );
    require_forwarded_receipt(env, forwarded);
    forwarded
}

fn invoke_receiver(
    env: &Env,
    receiver: &Address,
    initiator: &Address,
    account_id: u64,
    asset: &Address,
    amount: i128,
    amount_received: i128,
    controller: &Address,
    data: &Bytes,
) {
    env.invoke_contract::<()>(
        receiver,
        &Symbol::new(env, "execute_flash_position"),
        (
            initiator.clone(),
            account_id,
            asset.clone(),
            amount,
            0i128,
            amount_received,
            controller.clone(),
            data.clone(),
        )
            .into_val(env),
    );
}

fn refund_listed_assets(
    env: &Env,
    caller: &Address,
    refund_assets: &Vec<Address>,
    before: &Map<Address, i128>,
) {
    for asset in refund_assets.iter() {
        let baseline = before
            .get(asset.clone())
            .unwrap_or_else(|| panic_with_error!(env, GenericError::InternalError));
        refund_controller_balance_delta(env, &asset, baseline, caller);
    }
}

#[cfg(test)]
#[path = "../../tests/strategies/flash_position.rs"]
mod flash_position_tests;
