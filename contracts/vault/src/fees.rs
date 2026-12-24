//! Share price, management and performance fees, and the exit fee.
//!
//! The price is `(assets + 1) / (supply + virtual shares)` everywhere,
//! including the high-water mark. A mark on another basis would charge the
//! performance fee on deposited principal.

use common::constants::{BPS, RAY, WAD};
use common::math::fp::Bps;
use common::math::RatioRounding::{self, Ceil, Floor};
use soroban_sdk::{panic_with_error, Address, Env};
use stellar_tokens::fungible::total_supply::TotalSupply;
use vault_interface::FeeConfig;

use crate::constants::{YEAR_BPS, YEAR_SECS};
use crate::errors::VaultError;
use crate::events::FeesAccrued;
use crate::markets::earnings;
use crate::types::{Accrual, Apr, Earnings, Price, State};

pub(crate) fn scale(e: &Env, rounding: RatioRounding, amount: i128, num: i128, den: i128) -> i128 {
    rounding
        .checked_scale(e, amount, num, den)
        .unwrap_or_else(|| panic_with_error!(e, VaultError::MathOverflow))
}

/// Exit fee on `gross` assets, rounded up.
pub(crate) fn exit_fee(e: &Env, fees: &FeeConfig, gross: i128) -> i128 {
    Bps::from(fees.exit_fee_bps).apply_to_ceil(e, gross)
}

/// Smallest gross amount that pays `net` after the exit fee.
pub(crate) fn gross_up(e: &Env, fees: &FeeConfig, net: i128) -> i128 {
    scale(e, Ceil, net, BPS, BPS - i128::from(fees.exit_fee_bps))
}

impl Price {
    pub(crate) fn to_shares(&self, e: &Env, rounding: RatioRounding, assets: i128) -> i128 {
        scale(e, rounding, assets, self.shares, self.assets)
    }

    pub(crate) fn to_assets(&self, e: &Env, rounding: RatioRounding, shares: i128) -> i128 {
        scale(e, rounding, shares, self.assets, self.shares)
    }

    /// WAD price of `virtual_shares` shares, which is one WAD in a new vault. It
    /// saturates, so a donation to a nearly empty vault cannot overflow it and
    /// block the vault.
    fn mark(&self, e: &Env, s: &State) -> i128 {
        Floor
            .checked_scale(e, WAD * s.virtual_shares, self.assets, self.shares)
            .unwrap_or(i128::MAX)
    }
}

/// Computes the fee shares due now and the marks that follow, without writing.
pub(crate) fn due_fees(e: &Env, s: &State, total_assets: i128) -> Accrual {
    let elapsed = e.ledger().timestamp().saturating_sub(s.last_accrual_ts);
    accrue(e, s, TotalSupply::total_supply(e), total_assets, elapsed)
}

/// Annual rates at the current market rates. The rate after fees runs the fee
/// code over one year of that income, so it follows every fee, mark, and hurdle.
pub(crate) fn apr(e: &Env, mut s: State) -> Apr {
    let Earnings { assets, income } = earnings(e, &s);
    let Accrual { fees, price: now } = due_fees(e, &s, assets);
    s.high_water_mark = fees.high_water_mark;
    s.protocol_mark = fees.protocol_mark;
    let supply = now.shares - s.virtual_shares;
    let next = accrue(e, &s, supply, assets + income, YEAR_SECS).price;
    let grown = scale(e, Floor, RAY, next.assets, now.assets);
    Apr {
        before_fees: scale(e, Floor, income, RAY, now.assets),
        after_fees: scale(e, Floor, grown, now.shares, next.shares) - RAY,
    }
}

fn accrue(e: &Env, s: &State, supply: i128, total_assets: i128, elapsed: u64) -> Accrual {
    let mut price = Price {
        assets: total_assets + 1,
        shares: supply + s.virtual_shares,
    };
    let mut due = FeesAccrued {
        protocol_shares: 0,
        partner_shares: 0,
        curator_shares: 0,
        high_water_mark: s.high_water_mark,
        protocol_mark: s.protocol_mark,
    };
    // Nobody holds shares. Assets already here are not a gain of the next
    // depositor, so both marks restart at the price that depositor pays.
    if supply == 0 {
        due.high_water_mark = price.mark(e, s);
        due.protocol_mark = due.high_water_mark;
        return Accrual { fees: due, price };
    }

    // One accrual charges at most one year.
    let elapsed = i128::from(elapsed.min(YEAR_SECS));

    let mgmt_rate = i128::from(s.fees.mgmt_fee_bps) * elapsed;
    let mgmt = scale(e, Floor, supply, mgmt_rate, YEAR_BPS - mgmt_rate);
    let protocol = Bps::from(s.protocol_fee.share_bps).apply_to_floor(e, mgmt);
    due.split(e, mgmt, protocol, s.fees.mgmt_partner_bps);
    price.shares += mgmt;

    let hurdle_rate = i128::from(s.fees.hurdle_rate_bps) * elapsed;
    let hurdle = scale(e, Floor, due.high_water_mark, hurdle_rate, YEAR_BPS);
    due.high_water_mark = due.high_water_mark.saturating_add(hurdle);
    let current = price.mark(e, s);
    // This runs even when no time has passed. Otherwise a donation could
    // raise the price above the mark just before another deposit.
    // `protocol_mark` never exceeds `high_water_mark`, so it covers both.
    if current > due.protocol_mark {
        let one = WAD * s.virtual_shares;
        let gain = |mark: i128| scale(e, Floor, (current - mark).max(0), supply + mgmt, one);
        let floor =
            Bps::from(s.protocol_fee.perf_floor_bps).apply_to_floor(e, gain(due.protocol_mark));
        let fee = Bps::from(s.fees.perf_fee_bps)
            .apply_to_floor(e, gain(due.high_water_mark))
            .max(floor);
        let perf = scale(e, Floor, fee, price.shares, price.assets - fee);
        let minimum = scale(e, Floor, perf, floor, fee.max(1));
        let protocol = Bps::from(s.protocol_fee.share_bps)
            .apply_to_floor(e, perf)
            .max(minimum);
        due.split(e, perf, protocol, s.fees.perf_partner_bps);
        price.shares += perf;
        let after = price.mark(e, s);
        due.protocol_mark = after.max(due.protocol_mark);
        due.high_water_mark = after.max(due.high_water_mark);
    }
    Accrual { fees: due, price }
}

impl FeesAccrued {
    fn split(&mut self, e: &Env, shares: i128, protocol: i128, partner_bps: u32) {
        let partner = Bps::from(partner_bps).apply_to_floor(e, shares - protocol);
        self.protocol_shares += protocol;
        self.partner_shares += partner;
        self.curator_shares += shares - protocol - partner;
    }

    /// Mints the fee shares and moves the marks.
    pub(crate) fn apply(self, e: &Env, s: &mut State) {
        s.last_accrual_ts = e.ledger().timestamp();
        s.high_water_mark = self.high_water_mark;
        s.protocol_mark = self.protocol_mark;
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
