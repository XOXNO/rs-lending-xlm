//! Source-checked Blend migration admission.
use crate::errors::GenericError;
use soroban_sdk::{assert_with_error, Address, Env, Map, Vec};

mod storage {
    use soroban_sdk::{Address, Env};

    pub(crate) fn is_blend_pool_approved(_env: &Env, _pool: &Address) -> bool {
        unimplemented!("opaque: shared persistent approval storage read")
    }
}

/// Requires a non-empty migration from an approved Blend pool.
fn validate_migration_request(
    env: &Env,
    blend_pool: &Address,
    collateral_assets: &Vec<Address>,
    supply_assets: &Vec<Address>,
    debt_caps: &Vec<(Address, i128)>,
) {
    assert_with_error!(
        env,
        !collateral_assets.is_empty() || !supply_assets.is_empty() || !debt_caps.is_empty(),
        GenericError::InvalidPayments
    );

    assert_with_error!(
        env,
        storage::is_blend_pool_approved(env, blend_pool),
        GenericError::BlendPoolNotApproved
    );
}

/// Rejects repeated debt assets.
fn require_unique_debt_assets(env: &Env, debt_caps: &Vec<(Address, i128)>) {
    let mut seen: Map<Address, bool> = Map::new(env);
    for (asset, _) in debt_caps.iter() {
        assert_with_error!(
            env,
            !seen.contains_key(asset.clone()),
            GenericError::AssetsAreTheSame
        );
        seen.set(asset, true);
    }
}
