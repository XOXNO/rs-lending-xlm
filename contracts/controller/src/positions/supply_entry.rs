use common::errors::GenericError;
use common::types::{Account, AggregatedPayments, HubPayment, PositionMode};
use soroban_sdk::{assert_with_error, Address, Env, Vec};
use stellar_macros::when_not_paused;

use super::supply_deposit::process_deposit;
use super::{finalize_position_flow, PositionSides};
use crate::account;
use crate::context::Context;
use crate::payments;
use crate::risk::validation;

/// Typed public Supply entry. The Soroban ABI wrapper decodes input before this guard.
#[when_not_paused]
pub(crate) fn supply(
    env: Env,
    caller: Address,
    account_id: u64,
    spoke_id: u32,
    assets: Vec<HubPayment>,
) -> u64 {
    process_supply(&env, &caller, account_id, spoke_id, &assets)
}

/// Supplies collateral, creating an account when `account_id` is zero.
/// Third parties may only add to existing supply positions. Returns the account id.
fn process_supply(
    env: &Env,
    caller: &Address,
    account_id: u64,
    spoke_id: u32,
    assets: &Vec<HubPayment>,
) -> u64 {
    validation::require_authorized_caller(env, caller);
    let aggregated = payments::aggregate_positive_payments(env, assets);
    let mut cache = Context::new(env);

    let (acct_id, mut account) = account::load_or_create_account(
        env,
        caller,
        account_id,
        spoke_id,
        PositionMode::Normal,
        account::AccountGuard::Supply,
        &mut cache,
    );

    require_third_party_existing_supply(env, account_id, acct_id, caller, &account, &aggregated);

    process_deposit(env, caller, &mut account, &aggregated, &mut cache);

    finalize_position_flow(
        env,
        acct_id,
        &account,
        &mut cache,
        PositionSides::Supply,
        false,
    );
    acct_id
}

/// Restricts third parties to existing supply positions. New accounts are
/// exempt because the caller becomes their owner.
fn require_third_party_existing_supply(
    env: &Env,
    account_id: u64,
    resolved_account_id: u64,
    caller: &Address,
    account: &Account,
    aggregated: &AggregatedPayments,
) {
    if account_id != 0
        && !account::is_owner_or_delegate(env, resolved_account_id, caller, &account.owner)
    {
        for (hub_asset, _) in aggregated.iter() {
            assert_with_error!(
                env,
                account.supply_positions.contains_key(hub_asset.clone()),
                GenericError::NotAuthorized
            );
        }
    }
}
