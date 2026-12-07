use common::math::fp::Ray;
use common::types::{Account, AccountPosition, HubAssetKey};
use soroban_sdk::Env;

use crate::account::update_or_remove_supply_position;
use crate::context::Context;
use crate::events::PositionAction;
use crate::positions::{get_supply_position_or_panic, LegOutcome};

/// Read the held position and reconcile it against the Pool's returned shares
/// and index. The checked debit is the exact supply usage exit.
pub(crate) fn prepare_withdraw_merge(
    env: &Env,
    account: &Account,
    hub_asset: &HubAssetKey,
    outcome: &LegOutcome,
    cache: &mut Context,
) -> (AccountPosition, Ray) {
    let mut position = get_supply_position_or_panic(env, account, hub_asset);
    let old_scaled = position.scaled_amount;
    position.scaled_amount = outcome.new_scaled;
    cache.put_market_index(hub_asset, &outcome.market_index);
    let debit = old_scaled.checked_sub(env, outcome.new_scaled);
    (position, debit)
}

/// Apply the final position and buffer the gross Pool amount in the event.
pub(crate) fn finish_withdraw_merge(
    account: &mut Account,
    action: PositionAction,
    hub_asset: &HubAssetKey,
    outcome: &LegOutcome,
    position: &AccountPosition,
    cache: &mut Context,
) {
    update_or_remove_supply_position(account, hub_asset, position);
    cache.record_supply_position_update(
        action,
        hub_asset,
        outcome.market_index.supply_index,
        outcome.amount,
        position,
    );
}
