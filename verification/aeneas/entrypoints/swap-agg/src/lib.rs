//! Verbatim `contracts/swap-aggregator/src/` extraction crate.
//! All financial logic modules (`constants`, `errors`, `events`, `math`,
//! `vault`, `fees`, `storage`, `types`, `program`, `execute`) are included
//! verbatim via `#[path]`. Only `venues` (external DEX pool adapters) is an
//! opaque stand-in.
#![no_std]
#![allow(dead_code, unused_imports)]

#[path = "../../../../../contracts/swap-aggregator/src/constants.rs"]
pub mod constants;
#[path = "../../../../../contracts/swap-aggregator/src/errors.rs"]
pub mod errors;
#[path = "../../../../../contracts/swap-aggregator/src/events.rs"]
pub mod events;
#[path = "../../../../../contracts/swap-aggregator/src/math.rs"]
pub mod math;
#[path = "../../../../../contracts/swap-aggregator/src/types.rs"]
pub mod types;
#[path = "../../../../../contracts/swap-aggregator/src/vault.rs"]
pub mod vault;
#[path = "../../../../../contracts/swap-aggregator/src/storage.rs"]
pub mod storage;
#[path = "../../../../../contracts/swap-aggregator/src/fees.rs"]
pub mod fees;
#[path = "../../../../../contracts/swap-aggregator/src/program.rs"]
pub mod program;
#[path = "../../../../../contracts/swap-aggregator/src/execute/mod.rs"]
pub mod execute;

pub mod venues;

/// Thin `pub` forwarding wrappers exposing `pub(crate)` production functions
/// to the root `entrypoints-aeneas` crate so Charon + Aeneas emit their full
/// Lean bodies unconditionally.
pub mod roots {
    use common::math::RatioRounding;
    use soroban_sdk::{Address, Env, Vec};

    use crate::constants;
    use crate::execute;
    use crate::fees;
    use crate::math;
    use crate::storage;
    use crate::types::{DataKey, StrategyPayload};

    pub fn residual_allowance(credited: i128) -> i128 {
        constants::residual_allowance(credited)
    }
    pub fn scale_amount(
        env: &Env,
        amount: i128,
        numerator: i128,
        denominator: i128,
        rounding: RatioRounding,
    ) -> i128 {
        math::scale_amount(env, amount, numerator, denominator, rounding)
    }
    pub fn set_static_fee(env: &Env, fee_bps: u32) {
        fees::set_static_fee(env, fee_bps)
    }
    pub fn checked_protocol_fee_bps(
        env: &Env,
        referral_bps: u32,
        protocol_bps: Option<u32>,
    ) -> u32 {
        fees::checked_protocol_fee_bps(env, referral_bps, protocol_bps)
    }
    pub fn fee_amounts(env: &Env, amount: i128, referral_id: u64) -> (i128, i128) {
        fees::fee_amounts(env, amount, referral_id)
    }
    pub fn claim_referral_fees(env: &Env, router: &Address, id: u64, tokens: Vec<Address>) {
        fees::claim_referral_fees(env, router, id, tokens)
    }
    pub fn take_fee_bucket(env: &Env, key: &DataKey) -> i128 {
        storage::take_fee_bucket(env, key)
    }
    pub fn apply_fees_on_token(
        env: &Env,
        token: &Address,
        deposit_amt: i128,
        referral_id: u64,
    ) -> (i128, i128) {
        let mut vault = crate::vault::Vault::new(env);
        vault.deposit(token, deposit_amt);
        fees::apply_fees_on_token(env, &mut vault, token, referral_id)
    }
    pub fn accrue_fixed_output_fees(
        env: &Env,
        token: &Address,
        deposit_amt: i128,
        referral_id: u64,
        payout: i128,
        configured: (i128, i128),
    ) -> (i128, i128) {
        let mut vault = crate::vault::Vault::new(env);
        vault.deposit(token, deposit_amt);
        fees::accrue_fixed_output_fees(env, &mut vault, token, referral_id, payout, configured)
    }
    pub fn reserve(env: &Env, token: &Address, amount: i128) {
        storage::accumulate_fee(env, DataKey::AdminFee(token.clone()), amount);
    }
}
