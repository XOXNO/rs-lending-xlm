//! Checks on configuration values, at deployment and on every later change.

use common::constants::BPS;
use soroban_sdk::{assert_with_error, Env};
use vault_interface::{
    FeeConfig, ProtocolConfig, ProtocolFee, Settings, VaultParams, WithdrawLimit,
};

use crate::constants::{
    MAX_ALLOCATORS, MAX_DECIMALS_OFFSET, MAX_EXIT_FEE_BPS, MAX_HURDLE_BPS, MAX_MARKETS,
    MAX_MGMT_FEE_BPS, MAX_PERF_FEE_BPS, MAX_TIMELOCK_SECS, MAX_WITHDRAW_LIMIT_BPS,
    MIN_DECIMALS_OFFSET, MIN_TIMELOCK_SECS, MIN_WITHDRAW_LIMIT_BPS,
};
use crate::errors::VaultError;
use crate::guards::require_free_slot;
use crate::types::{Action, State};

pub(crate) fn validate_params(e: &Env, params: &VaultParams, protocol: &ProtocolConfig) {
    validate_fees(e, &params.fees);
    validate_protocol_fee(e, &protocol.fee);
    validate_settings(e, &params.settings);
    validate_withdraw_limit(e, &params.withdraw_limit);
    let valid = (MIN_DECIMALS_OFFSET..=MAX_DECIMALS_OFFSET).contains(&params.decimals_offset)
        && (MIN_TIMELOCK_SECS..=MAX_TIMELOCK_SECS).contains(&params.timelock_delay);
    assert_with_error!(e, valid, VaultError::InvalidConfig);
    let few = params.allocators.len() <= MAX_ALLOCATORS;
    assert_with_error!(e, few, VaultError::LimitReached);
    // A revocation removes one entry, so a duplicate would keep the role.
    let mut listed = params.allocators.iter().enumerate();
    let distinct = listed.all(|(i, a)| params.allocators.first_index_of(&a) == Some(i as u32));
    assert_with_error!(e, distinct, VaultError::InvalidConfig);
}

pub(crate) fn validate_fees(e: &Env, fees: &FeeConfig) {
    let valid = fees.mgmt_fee_bps <= MAX_MGMT_FEE_BPS
        && fees.perf_fee_bps <= MAX_PERF_FEE_BPS
        && fees.exit_fee_bps <= MAX_EXIT_FEE_BPS
        && fees.hurdle_rate_bps <= MAX_HURDLE_BPS
        && i128::from(fees.mgmt_partner_bps) <= BPS
        && i128::from(fees.perf_partner_bps) <= BPS;
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

pub(crate) fn validate_protocol_fee(e: &Env, fee: &ProtocolFee) {
    let valid = i128::from(fee.share_bps) <= BPS && fee.perf_floor_bps <= MAX_PERF_FEE_BPS;
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

pub(crate) fn validate_settings(e: &Env, s: &Settings) {
    let limit = &s.deposit_limit;
    let valid = s.tvl_cap >= 0
        && s.min_idle_reserve >= 0
        && limit.cap >= 0
        && (limit.cap == 0 || limit.window_secs > 0);
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

fn validate_withdraw_limit(e: &Env, limit: &WithdrawLimit) {
    let range = MIN_WITHDRAW_LIMIT_BPS..=MAX_WITHDRAW_LIMIT_BPS;
    let valid = limit.bps == 0 || (range.contains(&limit.bps) && limit.floor > 0);
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

pub(crate) fn validate_cap_decrease(e: &Env, current: i128, cap: i128) {
    let lower = (0..=current).contains(&cap);
    assert_with_error!(e, lower, VaultError::InvalidConfig);
}

pub(crate) fn validate_timelock_increase(e: &Env, current: u64, delay: u64) {
    let valid = delay > current && delay <= MAX_TIMELOCK_SECS;
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

/// Only a cap cut can set the absolute cap to zero.
pub(crate) fn valid_listing_caps(cap: i128, bps: u32) -> bool {
    cap > 0 && bps <= 10_000
}

/// Runs at submission and again at execution, because the state can change
/// in between.
pub(crate) fn validate_action(e: &Env, s: &State, action: &Action) {
    match action {
        Action::Configure(m) => {
            let valid = valid_listing_caps(m.cap, m.cap_bps);
            assert_with_error!(e, valid, VaultError::InvalidConfig);
            if let Some(old) = s.listing(&m.id) {
                let same_provider = old.market.provider == m.provider;
                assert_with_error!(e, same_provider, VaultError::InvalidConfig);
            } else {
                require_free_slot(e, s.markets.len(), MAX_MARKETS);
                crate::providers::validate_new(e, s, m);
            }
        }
        Action::RaiseCap(id, cap) => {
            let current = match s.listing(id) {
                Some(listing) => listing.market.cap,
                None => {
                    assert_with_error!(e, id.spoke_id != 0, VaultError::InvalidConfig);
                    require_free_slot(e, s.markets.len(), MAX_MARKETS);
                    crate::providers::validate_native(e, s, id);
                    0
                }
            };
            assert_with_error!(e, *cap > current, VaultError::InvalidConfig);
        }
        Action::SetProtocolFloor(bps) => {
            assert_with_error!(
                e,
                *bps > s.protocol_fee.perf_floor_bps && *bps <= MAX_PERF_FEE_BPS,
                VaultError::InvalidConfig
            );
        }
        Action::SetFees(fees) => validate_fees(e, fees),
        Action::SetWithdrawLimit(limit) => validate_withdraw_limit(e, limit),
        Action::LowerTimelock(delay) => {
            let valid = (MIN_TIMELOCK_SECS..s.timelock_delay).contains(delay);
            assert_with_error!(e, valid, VaultError::InvalidConfig);
        }
        Action::SetGuardian(_) | Action::SetGate(_) => {}
    }
}
