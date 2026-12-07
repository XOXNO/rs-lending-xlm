use common::errors::GenericError;
use common::types::{
    Account, AccountPositionType, AggregatedPayments, AssetConfig, HubAssetKey, PoolAction,
    PoolPositionMutation, PoolSupplyEntry,
};
use soroban_sdk::{assert_with_error, Address, Env, Vec};

use super::{
    apply_leg_usage, make_pool_action, validate_position_entry_gates, LegDirection, LegOutcome,
};
use crate::account::update_or_remove_supply_position;
use crate::context::Context;
use crate::events;
use crate::external::pool::pool_supply_call;
use crate::payments;
use crate::risk::{refresh_supply_risk_params, RiskRefreshScope};
use crate::spoke_usage::UsageSide;

/// Checks supply entry gates and credits measured pool receipts.
pub(crate) fn process_deposit(
    env: &Env,
    caller: &Address,
    account: &mut Account,
    aggregated: &AggregatedPayments,
    cache: &mut Context,
) {
    validate_position_entry_gates(
        env,
        account,
        aggregated,
        cache,
        AccountPositionType::Deposit,
    );
    // A new leg on an indebted account needs a live price. Otherwise a borrower could plant a dust
    // leg on a feed that is already down, to shield the account from liquidation.
    if !account.debt_free() {
        let mut new_legs: Vec<Address> = Vec::new(env);
        for (hub_asset, _) in aggregated.iter() {
            if !account.supply_positions.contains_key(hub_asset.clone()) {
                new_legs.push_back(hub_asset.asset);
            }
        }
        cache.fetch_prices(&new_legs);
    }
    let pool_addr = cache.cached_pool_address();
    let entries = prepare_supply_batch(env, caller, account, aggregated, cache, &pool_addr);
    let results = pool_supply_call(env, &pool_addr, &entries);
    merge_supply_batch(env, account, &entries, &results, cache);
}

fn prepare_supply_batch(
    env: &Env,
    caller: &Address,
    account: &Account,
    aggregated: &AggregatedPayments,
    cache: &mut Context,
    pool_addr: &Address,
) -> Vec<PoolSupplyEntry> {
    let mut entries: Vec<PoolSupplyEntry> = Vec::new(env);
    for (market, requested) in aggregated.iter() {
        entries.push_back(prepare_supply_entry(
            env, caller, account, cache, pool_addr, &market, requested,
        ));
    }
    entries
}

/// Builds the Pool action with the amount observed at the Pool and the
/// account's existing position, or zero shares for an absent position.
fn prepare_supply_entry(
    env: &Env,
    caller: &Address,
    account: &Account,
    cache: &mut Context,
    pool_addr: &Address,
    hub_asset: &HubAssetKey,
    amount_in: i128,
) -> PoolSupplyEntry {
    let asset_config = cache.require_spoke_asset(account.spoke_id, hub_asset);
    let received = payments::transfer_amount_measured(
        env,
        &hub_asset.asset,
        caller,
        pool_addr,
        amount_in,
        GenericError::AmountMustBePositive,
    );
    supply_entry_from_receipt(account, hub_asset, &asset_config, received)
}

fn supply_entry_from_receipt(
    account: &Account,
    hub_asset: &HubAssetKey,
    asset_config: &AssetConfig,
    received: i128,
) -> PoolSupplyEntry {
    let position = account.get_or_create_supply_position(hub_asset, asset_config);
    PoolSupplyEntry {
        action: make_pool_action(&position, received, hub_asset.clone()),
    }
}

fn merge_supply_batch(
    env: &Env,
    account: &mut Account,
    entries: &Vec<PoolSupplyEntry>,
    results: &Vec<PoolPositionMutation>,
    cache: &mut Context,
) {
    assert_with_error!(
        env,
        results.len() == entries.len(),
        GenericError::InternalError
    );
    for (entry, result) in entries.iter().zip(results.iter()) {
        merge_supply_leg(env, account, &entry.action, &result, cache);
    }
}

/// Merges a supply result. Refreshes risk parameters and updates usage, market index, and event
/// state.
fn merge_supply_leg(
    env: &Env,
    account: &mut Account,
    action: &PoolAction,
    result: &PoolPositionMutation,
    cache: &mut Context,
) {
    let hub_asset = &action.hub_asset;
    let asset_config: AssetConfig = cache.require_spoke_asset(account.spoke_id, hub_asset);

    let mut position = account.get_or_create_supply_position(hub_asset, &asset_config);
    let old_scaled = position.scaled_amount;
    let outcome = LegOutcome::from(result);
    position.scaled_amount = outcome.new_scaled;
    cache.put_market_index(hub_asset, &outcome.market_index);

    refresh_supply_risk_params(
        env,
        cache,
        account,
        hub_asset,
        &mut position,
        &asset_config,
        RiskRefreshScope::FullTuple,
    );

    apply_leg_usage(
        env,
        cache,
        account.spoke_id,
        UsageSide::Supply,
        hub_asset,
        LegDirection::Entry {
            asset_decimals: result.asset_decimals,
        },
        old_scaled,
        &outcome,
    );

    cache.record_supply_position_update(
        events::PositionAction::Supply,
        hub_asset,
        outcome.market_index.supply_index,
        action.amount,
        &position,
    );

    update_or_remove_supply_position(account, hub_asset, &position);
}
