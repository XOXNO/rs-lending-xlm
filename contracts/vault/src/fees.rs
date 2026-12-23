//! Share price, management and performance fees, and the exit fee.
//!
//! The price is `(assets + 1) / (supply + virtual shares)` everywhere,
//! including the high-water mark. A mark on another basis would charge the
//! performance fee on deposited principal.

use common::constants::{BPS, MILLISECONDS_PER_YEAR, MS_PER_SECOND};
use common::math::RatioRounding::{self, Ceil, Floor};
use soroban_sdk::{assert_with_error, panic_with_error, Address, Env};
use stellar_tokens::fungible::total_supply::TotalSupply;
use vault_interface::{FeeConfig, ProtocolFee};

use crate::errors::VaultError;
use crate::events::FeesAccrued;
use crate::state::State;

const MAX_MGMT_FEE_BPS: u32 = 500;
const MAX_PERF_FEE_BPS: u32 = 3_000;
const MAX_EXIT_FEE_BPS: u32 = 100;
const MAX_HURDLE_BPS: u32 = 5_000;
/// Mark of a new vault, where `virtual_shares` shares are worth one asset unit.
const MARK_ONE: i128 = 1_000_000_000_000_000;
const YEAR_SECS: u64 = MILLISECONDS_PER_YEAR / MS_PER_SECOND;
const YEAR_BPS: i128 = BPS * YEAR_SECS as i128;

pub(crate) fn scale(e: &Env, rounding: RatioRounding, amount: i128, num: i128, den: i128) -> i128 {
    rounding
        .checked_scale(e, amount, num, den)
        .unwrap_or_else(|| panic_with_error!(e, VaultError::MathOverflow))
}

fn bps(e: &Env, amount: i128, bps: u32) -> i128 {
    scale(e, Floor, amount, bps.into(), BPS)
}

pub(crate) fn validate(e: &Env, fees: &FeeConfig) {
    let valid = fees.mgmt_fee_bps <= MAX_MGMT_FEE_BPS
        && fees.perf_fee_bps <= MAX_PERF_FEE_BPS
        && fees.exit_fee_bps <= MAX_EXIT_FEE_BPS
        && fees.hurdle_rate_bps <= MAX_HURDLE_BPS
        && i128::from(fees.mgmt_partner_bps) <= BPS
        && i128::from(fees.perf_partner_bps) <= BPS;
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

pub(crate) fn validate_protocol(e: &Env, fee: &ProtocolFee) {
    let valid = i128::from(fee.share_bps) <= BPS && fee.perf_floor_bps <= MAX_PERF_FEE_BPS;
    assert_with_error!(e, valid, VaultError::InvalidConfig);
}

/// Exit fee on `gross` assets, rounded up.
pub(crate) fn exit_fee(e: &Env, fees: &FeeConfig, gross: i128) -> i128 {
    scale(e, Ceil, gross, fees.exit_fee_bps.into(), BPS)
}

/// Smallest gross amount that pays `net` after the exit fee.
pub(crate) fn gross_up(e: &Env, fees: &FeeConfig, net: i128) -> i128 {
    scale(e, Ceil, net, BPS, BPS - i128::from(fees.exit_fee_bps))
}

/// Share price as a ratio, with the virtual asset and shares included.
pub(crate) struct Price {
    assets: i128,
    shares: i128,
}

impl Price {
    pub(crate) fn to_shares(&self, e: &Env, rounding: RatioRounding, assets: i128) -> i128 {
        scale(e, rounding, assets, self.shares, self.assets)
    }

    pub(crate) fn to_assets(&self, e: &Env, rounding: RatioRounding, shares: i128) -> i128 {
        scale(e, rounding, shares, self.assets, self.shares)
    }

    /// Price of `virtual_shares` shares in `MARK_ONE` units. It saturates, so a
    /// donation to a nearly empty vault cannot overflow it and block the vault.
    fn mark(&self, e: &Env, s: &State) -> i128 {
        Floor
            .checked_scale(e, MARK_ONE * s.virtual_shares, self.assets, self.shares)
            .unwrap_or(i128::MAX)
    }
}

/// Computes the fee shares due now and the mark that follows, without writing.
/// Returns them with the price after the shares are minted.
pub(crate) fn due_fees(e: &Env, s: &State, total_assets: i128) -> (FeesAccrued, Price) {
    let supply = TotalSupply::total_supply(e);
    let mut price = Price {
        assets: total_assets + 1,
        shares: supply + s.virtual_shares,
    };
    let mut due = FeesAccrued {
        protocol_shares: 0,
        partner_shares: 0,
        curator_shares: 0,
        high_water_mark: s.high_water_mark,
    };
    // Nobody holds shares. Assets already here are not a gain of the next
    // depositor, so the mark restarts at the price that depositor pays.
    if supply == 0 {
        due.high_water_mark = price.mark(e, s);
        return (due, price);
    }

    // One accrual charges at most one year.
    let elapsed = e.ledger().timestamp().saturating_sub(s.last_accrual_ts);
    let elapsed = i128::from(elapsed.min(YEAR_SECS));

    let mgmt_rate = i128::from(s.fees.mgmt_fee_bps) * elapsed;
    let mgmt = scale(e, Floor, supply, mgmt_rate, YEAR_BPS - mgmt_rate);
    due.split(e, mgmt, s.protocol_fee.share_bps, s.fees.mgmt_partner_bps);
    price.shares += mgmt;

    let hurdle_rate = i128::from(s.fees.hurdle_rate_bps) * elapsed;
    let hurdle = scale(e, Floor, due.high_water_mark, hurdle_rate, YEAR_BPS);
    due.high_water_mark = due.high_water_mark.saturating_add(hurdle);
    let current = price.mark(e, s);
    // This runs even when no time has passed. Otherwise a donation could
    // raise the price above the mark just before another deposit.
    if current > due.high_water_mark {
        let one = MARK_ONE * s.virtual_shares;
        let gain = scale(e, Floor, current - due.high_water_mark, supply + mgmt, one);
        let floor_bps = s.protocol_fee.perf_floor_bps;
        let rate = s.fees.perf_fee_bps.max(floor_bps);
        let fee = bps(e, gain, rate);
        let perf = scale(e, Floor, fee, price.shares, price.assets - fee);
        let floor_share = floor_bps * BPS as u32 / rate.max(1);
        let protocol_bps = s.protocol_fee.share_bps.max(floor_share);
        due.split(e, perf, protocol_bps, s.fees.perf_partner_bps);
        price.shares += perf;
        due.high_water_mark = price.mark(e, s).max(due.high_water_mark);
    }
    (due, price)
}

impl FeesAccrued {
    fn split(&mut self, e: &Env, shares: i128, protocol_bps: u32, partner_bps: u32) {
        let protocol = bps(e, shares, protocol_bps);
        let partner = bps(e, shares - protocol, partner_bps);
        self.protocol_shares += protocol;
        self.partner_shares += partner;
        self.curator_shares += shares - protocol - partner;
    }

    /// Mints the fee shares and moves the mark.
    pub(crate) fn apply(self, e: &Env, s: &mut State) {
        s.last_accrual_ts = e.ledger().timestamp();
        s.high_water_mark = self.high_water_mark;
        if self
            .protocol_shares
            .max(self.partner_shares)
            .max(self.curator_shares)
            == 0
        {
            return;
        }
        mint_fee(e, &s.protocol_fee.recipient, self.protocol_shares);
        mint_fee(e, &s.fees.partner_recipient, self.partner_shares);
        mint_fee(e, &s.fees.curator_recipient, self.curator_shares);
        self.publish(e);
    }
}

pub(crate) fn mint_fee(e: &Env, to: &Address, shares: i128) {
    if shares > 0 {
        TotalSupply::mint(e, to, shares);
    }
}
