use common::errors::{GenericError, StrategyError};
use common::types::HubAssetKey;
use soroban_sdk::{assert_with_error, panic_with_error, Address, Env, Map, Vec};

use crate::payments::balance_delta_since;

pub(super) fn collect_collateral_deposits(
    env: &Env,
    controller: &Address,
    collaterals: &Vec<(HubAssetKey, i128)>,
    before: &Map<Address, i128>,
) -> Vec<(HubAssetKey, i128)> {
    let mut deposits: Vec<(HubAssetKey, i128)> = Vec::new(env);
    for (hub_asset, min_amount) in collaterals.iter() {
        let baseline = before
            .get(hub_asset.asset.clone())
            .unwrap_or_else(|| panic_with_error!(env, GenericError::InternalError));
        let delta = balance_delta_since(env, &hub_asset.asset, controller, baseline);
        assert_with_error!(
            env,
            delta >= min_amount,
            StrategyError::CollateralMinimumNotMet
        );
        if delta > 0 {
            deposits.push_back((hub_asset, delta));
        }
    }
    assert_with_error!(
        env,
        !deposits.is_empty(),
        StrategyError::CollateralMinimumNotMet
    );
    deposits
}

pub(super) fn require_mint_receipt(env: &Env, reported: i128, measured: i128) {
    assert_with_error!(env, measured == reported, GenericError::InternalError);
    assert_with_error!(env, measured > 0, GenericError::AmountMustBePositive);
}

pub(super) fn require_forwarded_receipt(env: &Env, forwarded: i128) {
    assert_with_error!(env, forwarded > 0, GenericError::AmountMustBePositive);
}
