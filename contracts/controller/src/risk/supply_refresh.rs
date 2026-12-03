use super::position_params::{
    clears_refresh_health_gate, favors_liquidator, refresh_listed_supply_params,
};
use super::totals::calculate_account_risk_totals;
use common::math::fp::{Bps, Wad};
use common::types::{
    Account, AccountPosition, AccountPositionRaw, AssetConfig, DebtPositionRaw, HubAssetKey,
};
use soroban_sdk::{Env, Map};

use crate::context::Context;

/// Which stored supply risk parameters to refresh.
#[derive(Clone, Copy, PartialEq)]
pub(crate) enum RiskRefreshScope {
    /// Refresh LTV without loading debt or changing liquidation terms.
    LtvOnly,

    /// Also refresh the liquidation tuple subject to its health-factor gate.
    FullTuple,
}

/// Refreshes LTV. `FullTuple` first applies gated liquidation parameters. The LTV is clamped under
/// the threshold the position ends with. Returns whether the in-memory position changed.
pub(crate) fn refresh_supply_risk_params(
    env: &Env,
    cache: &mut Context,
    account: &Account,
    hub_asset: &HubAssetKey,
    position: &mut AccountPosition,
    effective_config: &AssetConfig,
    scope: RiskRefreshScope,
) -> bool {
    let before = *position;
    let refresh_liquidation = scope == RiskRefreshScope::FullTuple
        && (!favors_liquidator(position, effective_config)
            || account.debt_free()
            || clears_min_hf(
                env,
                cache,
                account,
                hub_asset,
                position,
                effective_config.liquidation_threshold,
            ));
    *position = refresh_listed_supply_params(env, before, effective_config, refresh_liquidation);
    *position != before
}

/// Checks that the health factor is at least 1.05 when `new_lt` replaces the threshold of this
/// position.
fn clears_min_hf(
    env: &Env,
    cache: &mut Context,
    account: &Account,
    hub_asset: &HubAssetKey,
    position: &AccountPosition,
    new_lt: Bps,
) -> bool {
    let mut hypothetical = *position;
    hypothetical.liquidation_threshold = new_lt;
    let mut supply_positions = account.supply_positions.clone();
    supply_positions.set(hub_asset.clone(), (&hypothetical).into());
    clears_refresh_health_gate(health_factor(
        env,
        cache,
        &supply_positions,
        &account.borrow_positions,
    ))
}

/// Health factor of `supply_positions` against `borrow_positions`.
pub(super) fn health_factor(
    env: &Env,
    cache: &mut Context,
    supply_positions: &Map<HubAssetKey, AccountPositionRaw>,
    borrow_positions: &Map<HubAssetKey, DebtPositionRaw>,
) -> Wad {
    calculate_account_risk_totals(env, cache, supply_positions, borrow_positions).health_factor
}
