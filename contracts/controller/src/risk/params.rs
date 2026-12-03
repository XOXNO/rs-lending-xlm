use common::errors::CollateralError;

use super::supply_refresh::{health_factor, refresh_supply_risk_params, RiskRefreshScope};

#[cfg(test)]
use super::position_params::ltv_under_stored_threshold;
use super::position_params::{
    clears_refresh_health_gate, favors_liquidator, refresh_listed_supply_params,
};
use common::types::{Account, AccountPosition, AssetConfig};
use common::validation::expect_invariant;
use soroban_sdk::{assert_with_error, Address, Env, Map, Vec};

use crate::account::update_or_remove_supply_position;
use crate::context::Context;
use crate::risk::totals::portfolio_hub_keys;
use crate::risk::validation;
use crate::{events, storage};

/// Refreshes stored LTV snapshots in memory for listed supply assets. Skips unlisted assets.
/// Buffers a `ParamUpd` delta for each changed leg. A liquidation tuple that does not favor
/// liquidators refreshes with the LTV. Otherwise the LTV is clamped under the stored threshold.
/// Returns whether any position changed.
pub(crate) fn restamp_listed_supply_ltv(cache: &mut Context, account: &mut Account) -> bool {
    let mut changed = false;
    let keys = account.supply_positions.keys();
    for hub_asset in keys.iter() {
        let Some(listed) = cache.cached_spoke_asset(account.spoke_id, &hub_asset) else {
            continue;
        };
        let config: AssetConfig = (&listed).into();
        let Some(raw) = account.supply_positions.get(hub_asset.clone()) else {
            continue;
        };
        let stored = AccountPosition::from(&raw);
        let position = refresh_listed_supply_params(
            cache.env(),
            stored,
            &config,
            !favors_liquidator(&stored, &config),
        );
        if position == stored {
            continue;
        }
        update_or_remove_supply_position(account, &hub_asset, &position);
        if !changed {
            cache.fetch_market_indexes(&portfolio_hub_keys(
                keys.clone(),
                &account.borrow_positions.keys(),
            ));
        }
        let market_index = cache.cached_market_index(&hub_asset);
        cache.record_supply_position_update(
            events::PositionAction::ParamUpd,
            &hub_asset,
            market_index.supply_index.raw(),
            0,
            &position,
        );
        changed = true;
    }
    changed
}

/// Allows any authenticated caller to refresh listed supply LTV snapshots.
/// `has_risks` also refreshes gated liquidation tuples. Final health must be at least 1.05 or
/// at least its prior value. Rejects execution during a flash loan.
pub(crate) fn update_account_threshold(
    env: &Env,
    caller: Address,
    has_risks: bool,
    account_ids: Vec<u64>,
) {
    validation::require_authorized_caller(env, &caller);

    let scope = if has_risks {
        RiskRefreshScope::FullTuple
    } else {
        RiskRefreshScope::LtvOnly
    };

    let mut cache = Context::new(env);

    for account_id in account_ids {
        cache.reset_spoke_context();
        sync_account_thresholds(env, account_id, scope, &mut cache);
    }
}

/// Refreshes listed supply parameters to `scope`. Skips missing metadata, empty supply, or
/// unresolved NFT ownership. Only `FullTuple` loads debt and rejects a refresh that leaves health
/// factor below both 1.05 and its prior value. It writes only supply positions.
fn sync_account_thresholds(
    env: &Env,
    account_id: u64,
    scope: RiskRefreshScope,
    cache: &mut Context,
) {
    let Some(meta) = storage::try_get_account_meta(env, account_id) else {
        return;
    };

    let supply_positions = storage::get_supply_positions(env, account_id);
    if supply_positions.is_empty() {
        return;
    }

    // Fail closed. Never update an account whose NFT owner cannot be resolved.
    let Some(owner) = storage::try_account_owner(env, account_id) else {
        return;
    };

    let full_tuple = scope == RiskRefreshScope::FullTuple;
    let borrow_positions = if full_tuple {
        storage::get_debt_positions(env, account_id)
    } else {
        Map::new(env)
    };

    storage::renew_user_account(env, account_id);

    let prior_supply = supply_positions.clone();
    let mut account = storage::account_from_parts(owner, meta, supply_positions, borrow_positions);
    let assets = account.supply_positions.keys();

    let mut any_changed = false;
    for hub_asset in assets.iter() {
        let Some(spoke_config) = cache.cached_spoke_asset(account.spoke_id, &hub_asset) else {
            continue;
        };
        let asset_config = AssetConfig::from(&spoke_config);

        let raw = expect_invariant(env, account.supply_positions.get(hub_asset.clone()));
        let mut updated = AccountPosition::from(&raw);

        let changed = refresh_supply_risk_params(
            env,
            cache,
            &account,
            &hub_asset,
            &mut updated,
            &asset_config,
            scope,
        );
        if !changed {
            continue;
        }

        any_changed = true;
        update_or_remove_supply_position(&mut account, &hub_asset, &updated);

        let market_index = cache.cached_market_index(&hub_asset);
        cache.record_supply_position_update(
            events::PositionAction::ParamUpd,
            &hub_asset,
            market_index.supply_index.raw(),
            0,
            &updated,
        );
    }

    if any_changed {
        storage::set_supply_positions(env, account_id, &account.supply_positions);
    }

    if full_tuple {
        let hf = health_factor(
            env,
            cache,
            &account.supply_positions,
            &account.borrow_positions,
        );
        assert_with_error!(
            env,
            clears_refresh_health_gate(hf)
                || hf >= health_factor(env, cache, &prior_supply, &account.borrow_positions),
            CollateralError::HealthFactorTooLow
        );
    }

    cache.emit_position_batch(account_id, &account);
}

#[cfg(test)]
#[path = "../../tests/risk/params.rs"]
mod tests;
