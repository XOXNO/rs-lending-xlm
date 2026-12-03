//! Ordered admission checks for Flash Position collateral and refund inputs.

use common::errors::{GenericError, StrategyError};
use common::types::{Account, AccountPositionType, HubAssetKey};
use common::validation::{require_non_empty_payments, require_nonneg_amount};
use soroban_sdk::{assert_with_error, Address, Env, Map, Vec};

use crate::context::Context;
use crate::positions::{require_can_supply, validate_position_entry_gates};
use crate::storage;

/// Validates collateral limits, supply eligibility, and non-negative minimums, with at least one
/// positive minimum. Uniqueness is by token, because different hubs share the same controller token
/// balance.
pub(super) fn validate_collaterals(
    env: &Env,
    cache: &mut Context,
    account: &Account,
    collaterals: &Vec<(HubAssetKey, i128)>,
) {
    require_non_empty_payments(env, collaterals);

    let limits = storage::get_position_limits(env);
    assert_with_error!(
        env,
        collaterals.len() <= limits.max_supply_positions,
        GenericError::InvalidPayments
    );

    let mut seen_assets: Map<Address, bool> = Map::new(env);
    let mut has_positive_min = false;

    for (hub_asset, min_amount) in collaterals.iter() {
        require_nonneg_amount(env, min_amount);
        assert_with_error!(
            env,
            !seen_assets.contains_key(hub_asset.asset.clone()),
            GenericError::InvalidPayments
        );
        if min_amount > 0 {
            has_positive_min = true;
        }
        require_can_supply(env, cache, account.spoke_id, &hub_asset);
        seen_assets.set(hub_asset.asset.clone(), true);
    }

    assert_with_error!(env, has_positive_min, StrategyError::CollateralRequired);

    validate_position_entry_gates(
        env,
        account,
        collaterals,
        cache,
        AccountPositionType::Deposit,
    );
}

pub(super) fn validate_refund_assets(
    env: &Env,
    cache: &mut Context,
    spoke_id: u32,
    hub_id: u32,
    collaterals: &Vec<(HubAssetKey, i128)>,
    refund_assets: &Vec<Address>,
) {
    let limits = storage::get_position_limits(env);
    assert_with_error!(
        env,
        refund_assets.len() <= limits.max_supply_positions,
        GenericError::InvalidPayments
    );

    let mut seen: Map<Address, bool> = Map::new(env);
    for asset in refund_assets.iter() {
        assert_with_error!(
            env,
            !seen.contains_key(asset.clone()),
            GenericError::InvalidPayments
        );
        seen.set(asset.clone(), true);
        // Refund transfers run after the guard. Restrict tokens to listed assets.
        cache.require_listed_active_config(
            spoke_id,
            &HubAssetKey {
                hub_id,
                asset: asset.clone(),
            },
        );
        for (collateral, _) in collaterals.iter() {
            assert_with_error!(
                env,
                asset != collateral.asset,
                GenericError::InvalidPayments
            );
        }
    }
}
