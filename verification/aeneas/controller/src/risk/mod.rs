//! `contracts/controller/src/risk/`: `totals.rs` (generated from production
//! by `../../gen_totals.py`: verbatim except the `fn` pointer of
//! `sum_debt_usd_loaded`), with the re-exports of the production
//! `risk/mod.rs` that the included files use. `validation.rs` is included
//! verbatim for the extracted checks and pinned by check_standins.py.

#[path = "../../../../../contracts/controller/src/risk/position_params.rs"]
pub(crate) mod position_params;
pub(crate) mod totals;
pub(crate) mod validation;

pub(crate) use totals::{calculate_account_risk_totals, position_value, AccountRiskTotals};

#[path = "../../../../../contracts/controller/src/risk/supply_refresh.rs"]
mod supply_refresh;
pub(crate) use supply_refresh::{refresh_supply_risk_params, RiskRefreshScope};

pub(crate) fn restamp_listed_supply_ltv(
    _cache: &mut crate::context::Context,
    _account: &mut crate::types::Account,
) -> bool {
    unimplemented!("opaque: listed LTV restamp and event buffering")
}

pub(crate) fn health_factor(
    env: &soroban_sdk::Env,
    cache: &mut crate::context::Context,
    supply: &soroban_sdk::Map<crate::types::HubAssetKey, crate::types::AccountPositionRaw>,
    debt: &soroban_sdk::Map<crate::types::HubAssetKey, crate::types::DebtPositionRaw>,
) -> crate::math::fp::Wad {
    supply_refresh::health_factor(env, cache, supply, debt)
}
