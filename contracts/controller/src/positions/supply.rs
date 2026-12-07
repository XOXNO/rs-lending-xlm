pub(crate) use super::supply_deposit::process_deposit;
use common::errors::GenericError;
use common::math::fp::Ray;
use common::types::{
    Account, AccountPosition, AssetConfig, HubAssetKey, HubPayment,
    PoolPositionMutation, PoolWithdrawEntry,
};
use soroban_sdk::{assert_with_error, vec, Address, Env, Vec};

use crate::account::require_owner_or_delegate;
use crate::context::Context;
use crate::events;
use crate::external::pool::pool_withdraw_call;
use crate::payments;
use crate::positions::require_external_recipient;
use crate::positions::withdraw_settlement::{finish_withdraw_merge, prepare_withdraw_merge};
use crate::positions::{
    enforce_post_pool_solvency, enforce_spoke_asset_flags, finalize_position_flow,
    for_each_leg, get_supply_position_or_panic, make_pool_action,
    AggregatedPayments, FreezePolicy, LegOutcome, PositionSides,
};
use crate::risk::{refresh_supply_risk_params, validation, RiskRefreshScope};
use crate::spoke_usage::UsageSide;
use crate::storage;
use common::validation::expect_invariant;

#[derive(Clone, Copy, PartialEq)]
pub(crate) enum WithdrawKind {
    Normal,
    Liquidation,
}

pub(crate) struct WithdrawalRequest<'a> {
    pub hub_asset: &'a HubAssetKey,
    pub amount: i128,
    pub position: &'a AccountPosition,
}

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

/// Withdraws a resolved position under exit flags and returns the merged mutation.
pub(crate) fn execute_withdrawal(
    env: &Env,
    account: &mut Account,
    recipient: &Address,
    action: events::PositionAction,
    req: WithdrawalRequest<'_>,
    cache: &mut Context,
) -> PoolPositionMutation {
    enforce_spoke_asset_flags(
        env,
        cache,
        account.spoke_id,
        req.hub_asset,
        FreezePolicy::AllowOnExit,
    );
    let entries = vec![
        env,
        PoolWithdrawEntry {
            action: make_pool_action(req.position, req.amount, req.hub_asset.clone()),
            protocol_fee: 0,
        },
    ];
    let results = apply_withdraw_batch(
        env,
        account,
        recipient,
        WithdrawKind::Normal,
        action,
        &entries,
        cache,
    );
    expect_invariant(env, results.get(0))
}

/// Withdraws in normal or liquidation mode and merges the pool mutations.
pub(crate) fn apply_withdraw_batch(
    env: &Env,
    account: &mut Account,
    recipient: &Address,
    kind: WithdrawKind,
    action: events::PositionAction,
    entries: &Vec<PoolWithdrawEntry>,
    cache: &mut Context,
) -> Vec<PoolPositionMutation> {
    let is_liquidation = kind == WithdrawKind::Liquidation;
    let pool_addr = cache.cached_pool_address();
    let results = pool_withdraw_call(env, &pool_addr, recipient, is_liquidation, entries);
    for_each_leg(env, entries, &results, |entry, result| {
        let hub_asset = entry.action.hub_asset;
        let outcome = LegOutcome::from(&result);
        merge_withdraw_leg(env, account, action, &hub_asset, kind, &outcome, cache);
    });
    results
}

/// Merges a withdrawal result, usage, market index, and event state.
/// Risk parameters refresh only for listed, nonempty positions outside liquidation.
pub(crate) fn merge_withdraw_leg(
    env: &Env,
    account: &mut Account,
    action: events::PositionAction,
    hub_asset: &HubAssetKey,
    kind: WithdrawKind,
    outcome: &LegOutcome,
    cache: &mut Context,
) {
    // Decide refresh eligibility before mutating the position.
    let may_restamp =
        leg_may_restamp_risk_params(kind, cache, account, hub_asset, outcome.new_scaled);
    let (mut position, debit) = prepare_withdraw_merge(env, account, hub_asset, outcome, cache);
    cache.apply_spoke_exit(account.spoke_id, UsageSide::Supply, hub_asset, debit);

    if may_restamp && position.scaled_amount != Ray::ZERO {
        let config: AssetConfig = cache.require_spoke_asset(account.spoke_id, hub_asset);
        refresh_supply_risk_params(
            env,
            cache,
            account,
            hub_asset,
            &mut position,
            &config,
            RiskRefreshScope::FullTuple,
        );
    }

    finish_withdraw_merge(account, action, hub_asset, outcome, &position, cache);
}

fn leg_may_restamp_risk_params(
    kind: WithdrawKind,
    cache: &mut Context,
    account: &Account,
    hub_asset: &HubAssetKey,
    new_scaled: Ray,
) -> bool {
    kind != WithdrawKind::Liquidation
        && cache
            .cached_spoke_asset(account.spoke_id, hub_asset)
            .is_some()
        && new_scaled != Ray::ZERO
}
