//! Management and performance fees, high-water marks and APR projection.
//!
//! The price is `(assets + 1) / (supply + virtual shares)` everywhere,
//! including the high-water mark. A mark on another basis would charge the
//! performance fee on deposited principal.

use common::constants::{RAY, WAD};
use common::math::RatioRounding::Floor;
use soroban_sdk::{Address, Env, I256};
use stellar_tokens::fungible::{
    total_supply::{increase_total_supply, TotalSupply},
    Base,
};

use crate::accounting::math::{bps_floor, scale};
use crate::constants::{YEAR_BPS, YEAR_SECS};
use crate::events::FeesAccrued;
use crate::types::{Accrual, Apr, Earnings, Price, State};

/// Computes the fee shares due now and the marks that follow, without writing.
pub(crate) fn preview_accrual(e: &Env, s: &State, total_assets: i128) -> Accrual {
    let elapsed = e.ledger().timestamp().saturating_sub(s.last_accrual_ts);
    accrue(e, s, TotalSupply::total_supply(e), total_assets, elapsed)
}

/// Annual rates at the current market rates. The rate after fees runs the fee
/// code over one year of that income, so it follows every fee, mark, and hurdle.
pub(crate) fn apr(e: &Env, s: &mut State, earnings: Earnings) -> Apr {
    let Earnings { assets, income } = earnings;
    let Accrual { fees, price: now } = preview_accrual(e, s, assets);
    s.high_water_mark = fees.high_water_mark;
    s.protocol_mark = fees.protocol_mark;
    let supply = now.shares - s.virtual_shares;
    let next = accrue(
        e,
        s,
        supply,
        assets
            .checked_add(income)
            .unwrap_or_else(|| soroban_sdk::panic_with_error!(e, crate::VaultError::MathOverflow)),
        YEAR_SECS,
    )
    .price;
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
        high_water_mark: s.high_water_mark.clone(),
        protocol_mark: s.protocol_mark.clone(),
    };
    // Nobody holds shares. Assets already here are not a gain of the next
    // depositor, so both marks restart at the price that depositor pays.
    if supply == 0 {
        due.high_water_mark = price.mark(e, s);
        due.protocol_mark = due.high_water_mark.clone();
        return Accrual { fees: due, price };
    }

    // One accrual charges at most one year.
    let elapsed = i128::from(elapsed.min(YEAR_SECS));

    let mgmt_rate = i128::from(s.fees.mgmt_fee_bps) * elapsed;
    let mgmt = scale(e, Floor, supply, mgmt_rate, YEAR_BPS - mgmt_rate);
    let protocol = bps_floor(e, mgmt, s.protocol_fee.share_bps);
    due.split(e, mgmt, protocol, s.fees.mgmt_partner_bps);
    price.shares += mgmt;

    let hurdle_rate = i128::from(s.fees.hurdle_rate_bps) * elapsed;
    let wide = |x| I256::from_i128(e, x);
    if hurdle_rate > 0 {
        // shares >= virtual_shares, so no realizable price exceeds WAD * MAX.
        // Bounding compounding here keeps even the next year's product in I256.
        let hurdle = due
            .high_water_mark
            .mul(&wide(hurdle_rate))
            .div(&wide(YEAR_BPS));
        due.high_water_mark = due
            .high_water_mark
            .add(&hurdle)
            .min(wide(WAD).mul(&wide(i128::MAX)));
    }
    let current = price.mark(e, s);
    // This runs even when no time has passed. Otherwise a donation could
    // raise the price above the mark just before another deposit.
    // `protocol_mark` never exceeds `high_water_mark`, so it covers both.
    if current > due.protocol_mark {
        let one = WAD * s.virtual_shares;
        // The positive product is bounded by the mark numerator. After
        // division the gain cannot exceed the underlying asset balance.
        let gain = |mark: &I256| {
            current
                .sub(mark)
                .max(wide(0))
                .mul(&wide(supply + mgmt))
                .div(&wide(one))
                .to_i128()
                .unwrap()
        };
        let floor = bps_floor(e, gain(&due.protocol_mark), s.protocol_fee.perf_floor_bps);
        let fee = bps_floor(e, gain(&due.high_water_mark), s.fees.perf_fee_bps).max(floor);
        let perf = scale(e, Floor, fee, price.shares, price.assets - fee);
        let minimum = scale(e, Floor, perf, floor, fee.max(1));
        let protocol = bps_floor(e, perf, s.protocol_fee.share_bps).max(minimum);
        due.split(e, perf, protocol, s.fees.perf_partner_bps);
        price.shares += perf;
        let after = price.mark(e, s);
        due.protocol_mark = after.clone().max(due.protocol_mark);
        due.high_water_mark = after.max(due.high_water_mark);
    }
    Accrual { fees: due, price }
}

impl FeesAccrued {
    fn split(&mut self, e: &Env, shares: i128, protocol: i128, partner_bps: u32) {
        let partner = bps_floor(e, shares - protocol, partner_bps);
        self.protocol_shares += protocol;
        self.partner_shares += partner;
        self.curator_shares += shares - protocol - partner;
    }

    /// Mints the fee shares and moves the marks.
    pub(crate) fn apply(self, e: &Env, s: &mut State) {
        s.last_accrual_ts = e.ledger().timestamp();
        s.high_water_mark = self.high_water_mark.clone();
        s.protocol_mark = self.protocol_mark.clone();
        let active = s.fees.mgmt_fee_bps != 0
            || s.fees.perf_fee_bps != 0
            || s.protocol_fee.perf_floor_bps != 0;
        if !active {
            return;
        }

        // A zero accrual at simulation can become positive by inclusion.
        // Reserve the same writable keys without emitting zero mint events.
        let empty =
            self.protocol_shares == 0 && self.partner_shares == 0 && self.curator_shares == 0;
        if empty {
            increase_total_supply(e, 0);
        }
        for (recipient, amount) in [
            (&s.protocol_fee.recipient, self.protocol_shares),
            (&s.fees.partner_recipient, self.partner_shares),
            (&s.fees.curator_recipient, self.curator_shares),
        ] {
            if amount == 0 {
                Base::update(e, None, Some(recipient), 0);
            } else {
                mint_fee(e, recipient, amount);
            }
        }
        if empty {
            return;
        }
        self.publish(e);
    }
}

pub(crate) fn mint_fee(e: &Env, to: &Address, shares: i128) {
    if shares > 0 {
        TotalSupply::mint(e, to, shares);
    }
}
