//! Unified Aeneas extraction root for outer lending protocol orchestration:
//! - `swap_agg_aeneas`: verbatim `contracts/swap-aggregator/src/`
//! - `pool_ops_aeneas`: verbatim `contracts/pool/src/` (`ops::flash`, `ops::market`, ...)
//! - `ctrl_strat_aeneas`: verbatim `contracts/controller/src/strategies/` + `payments.rs`
//! - `defindex_strategy`: verbatim `contracts/defindex-strategy/src/lib.rs`
//! - `common`: verbatim `common/src/`
#![no_std]
#![allow(dead_code, unused_imports, clippy::too_many_arguments)]

pub use common;
pub use ctrl_strat_aeneas;
pub use defindex_strategy;
pub use pool_ops_aeneas;
pub use swap_agg_aeneas;

/// Local crate entrypoints referencing every extracted production function so
/// Charon + Aeneas emit their full Lean definitions into `EntrypointsAeneas/Funs.lean`.
pub mod roots {
    use common::math::RatioRounding;
    use common::types::{
        Account, HubAssetKey, HubPayment, InterestRateModel, MarketParamsRaw, PositionMode,
        StrategySwap,
    };
    use defindex_strategy::{DeFindexStrategyError, DeFindexStrategyTrait, Strategy};
    use soroban_sdk::{Address, Bytes, Env, Vec};

    pub fn swap_residual_allowance(credited: i128) -> i128 {
        swap_agg_aeneas::roots::residual_allowance(credited)
    }
    pub fn swap_scale_amount(
        env: &Env,
        amount: i128,
        numerator: i128,
        denominator: i128,
        rounding: RatioRounding,
    ) -> i128 {
        swap_agg_aeneas::roots::scale_amount(env, amount, numerator, denominator, rounding)
    }
    pub fn swap_set_static_fee(env: &Env, fee_bps: u32) {
        swap_agg_aeneas::roots::set_static_fee(env, fee_bps)
    }
    pub fn swap_checked_protocol_fee_bps(
        env: &Env,
        referral_bps: u32,
        protocol_bps: Option<u32>,
    ) -> u32 {
        swap_agg_aeneas::roots::checked_protocol_fee_bps(env, referral_bps, protocol_bps)
    }
    pub fn swap_fee_amounts(env: &Env, amount: i128, referral_id: u64) -> (i128, i128) {
        swap_agg_aeneas::roots::fee_amounts(env, amount, referral_id)
    }
    pub fn swap_claim_referral_fees(env: &Env, router: &Address, id: u64, tokens: Vec<Address>) {
        swap_agg_aeneas::roots::claim_referral_fees(env, router, id, tokens)
    }
    pub fn swap_take_fee_bucket(env: &Env, key: &swap_agg_aeneas::types::DataKey) -> i128 {
        swap_agg_aeneas::roots::take_fee_bucket(env, key)
    }
    pub fn swap_apply_fees_on_token(
        env: &Env,
        token: &Address,
        deposit_amt: i128,
        referral_id: u64,
    ) -> (i128, i128) {
        swap_agg_aeneas::roots::apply_fees_on_token(env, token, deposit_amt, referral_id)
    }
    pub fn swap_accrue_fixed_output_fees(
        env: &Env,
        token: &Address,
        deposit_amt: i128,
        referral_id: u64,
        payout: i128,
        configured: (i128, i128),
    ) -> (i128, i128) {
        swap_agg_aeneas::roots::accrue_fixed_output_fees(
            env,
            token,
            deposit_amt,
            referral_id,
            payout,
            configured,
        )
    }
    pub fn swap_reserve(env: &Env, token: &Address, amount: i128) {
        swap_agg_aeneas::roots::reserve(env, token, amount)
    }

    pub fn pool_flash_apply(
        env: &Env,
        hub_asset: HubAssetKey,
        initiator: Address,
        receiver: Address,
        amount: i128,
        data: Bytes,
    ) -> i128 {
        pool_ops_aeneas::roots::flash_apply(env, hub_asset, initiator, receiver, amount, data)
    }
    pub fn pool_market_create(env: &Env, hub_id: u32, params: MarketParamsRaw) {
        pool_ops_aeneas::roots::market_create(env, hub_id, params)
    }
    pub fn pool_market_replace_rate_model(
        env: &Env,
        hub_asset: HubAssetKey,
        model: InterestRateModel,
    ) {
        pool_ops_aeneas::roots::market_replace_rate_model(env, hub_asset, model)
    }
    pub fn pool_market_accrue(env: &Env, hub_assets: Vec<HubAssetKey>) {
        pool_ops_aeneas::roots::market_accrue(env, hub_assets)
    }

    pub fn ctrl_aggregate_positive_payments(env: &Env, p: &Vec<HubPayment>) -> Vec<HubPayment> {
        ctrl_strat_aeneas::roots::aggregate_positive_payments(env, p)
    }
    pub fn ctrl_process_flash_loan(
        env: &Env,
        caller: &Address,
        hub_asset: &HubAssetKey,
        amount: i128,
        receiver: &Address,
        data: &Bytes,
    ) {
        ctrl_strat_aeneas::roots::process_flash_loan(env, caller, hub_asset, amount, receiver, data)
    }
    pub fn ctrl_process_repay_debt_with_collateral(
        env: &Env,
        caller: &Address,
        account_id: u64,
        collateral: &HubAssetKey,
        collateral_amount: i128,
        debt: &HubAssetKey,
        swap: &StrategySwap,
        close_position: bool,
    ) {
        ctrl_strat_aeneas::roots::process_repay_debt_with_collateral(
            env,
            caller,
            account_id,
            collateral,
            collateral_amount,
            debt,
            swap,
            close_position,
        )
    }
    pub fn ctrl_process_swap_collateral(
        env: &Env,
        caller: &Address,
        account_id: u64,
        current: &HubAssetKey,
        from_amount: i128,
        new: &HubAssetKey,
        swap: &StrategySwap,
    ) {
        ctrl_strat_aeneas::roots::process_swap_collateral(
            env,
            caller,
            account_id,
            current,
            from_amount,
            new,
            swap,
        )
    }
    pub fn ctrl_process_swap_debt(
        env: &Env,
        caller: &Address,
        account_id: u64,
        existing_debt: &HubAssetKey,
        new_debt_amount: i128,
        new_debt: &HubAssetKey,
        swap: &StrategySwap,
    ) {
        ctrl_strat_aeneas::roots::process_swap_debt(
            env,
            caller,
            account_id,
            existing_debt,
            new_debt_amount,
            new_debt,
            swap,
        )
    }
    pub fn ctrl_require_flash_position_still_open(
        env: &Env,
        account: &Account,
        debt: &HubAssetKey,
    ) {
        ctrl_strat_aeneas::roots::require_flash_position_still_open(env, account, debt)
    }

    pub fn defindex_asset(env: Env) -> Result<Address, DeFindexStrategyError> {
        <Strategy as DeFindexStrategyTrait>::asset(env)
    }
}
