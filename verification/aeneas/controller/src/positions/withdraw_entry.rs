//! Extracted typed Withdraw entry and payout collection. Their Rust
//! bodies are checked against production by check_standins.py.

use common::errors::GenericError;
use common::types::{Account, AggregatedPayments, HubPayment, PoolWithdrawEntry};
use soroban_sdk::{assert_with_error, Address, Env, Vec};

use crate::account_store::require_owner_or_delegate;
use crate::context::Context;
use crate::events;
use crate::payments;
use crate::positions::recipient::require_external_recipient;
use crate::positions::{
    apply_withdraw_batch, enforce_post_pool_solvency, enforce_spoke_asset_flags,
    finalize_position_flow, get_supply_position_or_panic, make_pool_action, FreezePolicy,
    PositionSides, WithdrawKind,
};
use crate::risk::validation;
use crate::storage;

/// Withdraws for an authorized owner or delegate and checks post-pool solvency. An amount at
/// or above the position withdraws all. Returns the actual payouts of the pool per asset.
pub(crate) fn process_withdraw(
    env: &Env,
    caller: &Address,
    account_id: u64,
    withdrawals: &Vec<HubPayment>,
    to: Option<Address>,
) -> Vec<HubPayment> {
    validation::require_authorized_caller(env, caller);

    let mut account = storage::get_account(env, account_id);
    require_owner_or_delegate(env, account_id, caller, &account.owner);

    let recipient = to.unwrap_or_else(|| caller.clone());
    let mut cache = Context::new(env);
    require_external_recipient(env, &mut cache, &recipient);
    let aggregated = payments::aggregate_positive_payments(env, withdrawals);

    let paid = settle_withdraw(env, &mut account, &recipient, &aggregated, &mut cache);
    let _ = enforce_post_pool_solvency(env, &mut cache, &mut account);

    finalize_position_flow(
        env,
        account_id,
        &account,
        &mut cache,
        PositionSides::Supply,
        true,
    );
    paid
}

/// Enforces exit flags and withdraws the batch. Returns the actual payout of the pool per asset.
fn settle_withdraw(
    env: &Env,
    account: &mut Account,
    recipient: &Address,
    aggregated: &AggregatedPayments,
    cache: &mut Context,
) -> Vec<HubPayment> {
    let mut entries: Vec<PoolWithdrawEntry> = Vec::new(env);
    for (hub_asset, amount) in aggregated.iter() {
        enforce_spoke_asset_flags(
            env,
            cache,
            account.spoke_id,
            &hub_asset,
            FreezePolicy::AllowOnExit,
        );
        let position = get_supply_position_or_panic(env, account, &hub_asset);
        entries.push_back(PoolWithdrawEntry {
            action: make_pool_action(&position, amount, hub_asset.clone()),
            protocol_fee: 0,
        });
    }

    let results = apply_withdraw_batch(
        env,
        account,
        recipient,
        WithdrawKind::Normal,
        events::PositionAction::Withdraw,
        &entries,
        cache,
    );
    let mut paid: Vec<HubPayment> = Vec::new(env);
    assert_with_error!(
        env,
        results.len() == entries.len(),
        GenericError::InternalError
    );
    for (entry, result) in entries.iter().zip(results.iter()) {
        paid.push_back((entry.action.hub_asset, result.actual_amount));
    }
    paid
}
