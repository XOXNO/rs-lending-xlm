use common::{
    math::fp::Ray,
    types::{Account, AccountPosition, AccountPositionRaw, DebtPosition, HubAssetKey},
};
use soroban_sdk::{Env, IntoVal, Map, TryFromVal, Val};

/// Produces the storage row for a supply position, or removes a zero position.
pub(crate) fn supply_position_row(position: &AccountPosition) -> Option<AccountPositionRaw> {
    if position.scaled_amount == Ray::ZERO {
        None
    } else {
        Some(position.into())
    }
}

fn upsert_or_remove_position<V>(
    map: &mut Map<HubAssetKey, V>,
    hub_asset: &HubAssetKey,
    value: Option<V>,
) where
    V: IntoVal<Env, Val> + TryFromVal<Env, Val>,
{
    match value {
        None => {
            map.remove(hub_asset.clone());
        }
        Some(value) => {
            map.set(hub_asset.clone(), value);
        }
    }
}

/// Updates the in-memory supply position, removing it when scaled supply is zero.
pub(crate) fn update_or_remove_supply_position(
    account: &mut Account,
    hub_asset: &HubAssetKey,
    position: &AccountPosition,
) {
    upsert_or_remove_position(
        &mut account.supply_positions,
        hub_asset,
        supply_position_row(position),
    );
}

/// Updates the in-memory debt position, removing it when scaled debt is zero.
pub(crate) fn update_or_remove_debt_position(
    account: &mut Account,
    hub_asset: &HubAssetKey,
    position: &DebtPosition,
) {
    upsert_or_remove_position(
        &mut account.borrow_positions,
        hub_asset,
        (position.scaled_amount != Ray::ZERO).then(|| position.into()),
    );
}
