//! Rate limits, market caps, fees, and pause budget. The flows run in
//! `tests/test-harness/tests/vault` against the real controller and pool.

use common::constants::{BPS, RAY};
use soroban_sdk::testutils::{Address as _, Ledger as _};
use soroban_sdk::{Address, Env};
use vault_interface::{FeeConfig, RateLimit, WithdrawLimit};

use crate::accounting::limits::exit_limit;
use crate::accounting::pricing::{exit_fee, gross_up};
use crate::constants::{MIN_PAUSE_BUDGET_SECS, MIN_TIMELOCK_SECS, PAUSE_BUDGET};
use crate::governance::validation::{valid_listing_caps, validate_cap_decrease, validate_fees};
use crate::types::{Bucket, Price};

const LIMIT: RateLimit = RateLimit {
    cap: 1000,
    window_secs: 100,
};

fn bucket(available: i128) -> Bucket {
    Bucket {
        available,
        updated_ts: 0,
    }
}

fn level_at(e: &Env, now: u64, available: i128) -> i128 {
    e.ledger().set_timestamp(now);
    bucket(available).level(e, &LIMIT)
}

/// Only the end-to-end build, with `short-timelock`, lowers the floor.
#[test]
fn the_timelock_floor_is_one_day_unless_the_build_is_for_end_to_end_runs() {
    let expected = if cfg!(feature = "short-timelock") {
        60
    } else {
        86_400
    };
    assert_eq!(MIN_TIMELOCK_SECS, expected);
}

#[test]
fn a_bucket_moves_to_its_cap_in_one_window() {
    let e = Env::default();
    assert_eq!(level_at(&e, 0, 0), 0);
    assert_eq!(level_at(&e, 25, 0), 250);
    assert_eq!(level_at(&e, 25, 900), 1000);
    assert_eq!(level_at(&e, 25, 3000), 2500);
    for available in [0, 1000, 3000] {
        assert_eq!(level_at(&e, 100, available), 1000);
        assert_eq!(level_at(&e, 500, available), 1000);
    }
}

#[test]
fn only_a_cap_cut_can_set_the_absolute_market_cap_to_zero() {
    assert!(!valid_listing_caps(-1, 10_000));
    assert!(!valid_listing_caps(0, 10_000));
    assert!(valid_listing_caps(1, 0));
    assert!(valid_listing_caps(1, 10_000));
    assert!(!valid_listing_caps(1, 10_001));
    validate_cap_decrease(&Env::default(), 1, 0);
}

#[test]
fn a_zero_cap_means_no_limit() {
    let e = Env::default();
    let open = RateLimit {
        cap: 0,
        window_secs: 0,
    };
    let mut b = bucket(0);
    b.take(&e, &open, RAY);
    b.give(&e, &open, RAY);
    assert_eq!(b, bucket(0));
    assert_eq!(b.level(&e, &open), i128::MAX);
}

#[test]
fn taking_and_giving_start_from_the_current_level() {
    let e = Env::default();
    e.ledger().set_timestamp(10);
    let mut b = bucket(500);
    b.take(&e, &LIMIT, 600);
    assert_eq!((b.available, b.updated_ts), (0, 10));
    b.give(&e, &LIMIT, 70);
    assert_eq!(b.available, 70);
}

#[test]
fn a_withdrawal_limit_is_a_part_of_the_assets_with_a_floor() {
    let e = Env::default();
    let cap = |bps, total| exit_limit(&e, &WithdrawLimit { bps, floor: 7 }, total).cap;
    assert_eq!(cap(500, 1000), 50);
    assert_eq!(cap(2500, 1000), 250);
    assert_eq!(cap(500, 100), 7);
    assert_eq!(cap(500, 0), 7);
    assert_eq!(cap(0, 1000), 0);

    e.ledger().set_timestamp(1_700_000_000);
    assert_eq!(Bucket::FULL.level(&e, &LIMIT), LIMIT.cap);
}

#[test]
fn the_pause_budget_refills_only_from_its_end() {
    let e = Env::default();
    let end = 1_000_000;
    let used = Bucket {
        available: 0,
        updated_ts: end,
    };
    let level = |now| {
        e.ledger().set_timestamp(now);
        used.level(&e, &PAUSE_BUDGET)
    };
    assert_eq!(level(end - 1), 0);
    assert!(level(end + 6 * 86_400) < MIN_PAUSE_BUDGET_SECS);
    assert!(level(end + 7 * 86_400) >= MIN_PAUSE_BUDGET_SECS);
    assert_eq!(level(end + PAUSE_BUDGET.window_secs), PAUSE_BUDGET.cap);
}

fn fees(e: &Env) -> FeeConfig {
    FeeConfig {
        mgmt_fee_bps: 500,
        perf_fee_bps: 3000,
        hurdle_rate_bps: 5000,
        mgmt_partner_bps: 10_000,
        perf_partner_bps: 10_000,
        exit_fee_bps: 100,
        curator_recipient: Address::generate(e),
        partner_recipient: Address::generate(e),
    }
}

#[test]
fn the_exit_fee_never_takes_less_than_its_rate() {
    let e = Env::default();
    let fees = fees(&e);
    for net in [1, 99, 100, 101, 12_345, 10_000_000] {
        let gross = gross_up(&e, &fees, net);
        assert!(gross - exit_fee(&e, &fees, gross) <= net);
        assert!(exit_fee(&e, &fees, gross) * 100 >= gross);
        assert!((gross - net - 1) * 99 <= net);
    }
}

#[test]
fn exit_quotes_match_an_exhaustive_search_of_small_balances() {
    let e = Env::default();
    let mut fees = fees(&e);
    for bps in [0, 1, 100] {
        fees.exit_fee_bps = bps;
        for assets in 1..=12 {
            for shares in 1..=12 {
                let price = Price { assets, shares };
                let payout = |n: i128| (n * assets / shares) * (BPS - i128::from(bps)) / BPS;
                for balance in 0..=shares {
                    let full = payout(balance);
                    for limit in 0..=assets {
                        // Keep the first share count that pays the best amount,
                        // unless the entire balance can be redeemed.
                        let mut burn = 0;
                        for n in 1..=balance {
                            if payout(n) <= limit && payout(n) > payout(burn) {
                                burn = n;
                            }
                        }
                        if full > 0 && full <= limit {
                            burn = balance;
                        }
                        let got = price.max_exit(&e, &fees, balance, limit);
                        assert_eq!(
                            (got.assets, got.shares),
                            (full.min(limit), burn),
                            "{assets}/{shares}, fee {bps}, balance {balance}, limit {limit}"
                        );
                    }
                }
            }
        }
    }
}

#[test]
fn a_limited_redemption_burns_no_extra_shares_for_the_same_payout() {
    let e = Env::default();
    let fees = fees(&e);
    let price = Price {
        assets: 109,
        shares: 61,
    };
    // At 1%, both 56 and 57 shares pay 99 units. The next share pays 101.
    let limited = price.max_exit(&e, &fees, 60, 100);
    assert_eq!((limited.assets, limited.shares), (100, 56));
    assert_eq!(price.max_exit(&e, &fees, 57, 99).shares, 57);
}

#[test]
fn exit_quotes_handle_wide_products_and_an_unlimited_payout() {
    let e = Env::default();
    let fees = fees(&e);
    let price = Price {
        assets: i128::MAX,
        shares: i128::MAX,
    };
    let balance = i128::MAX - 1_000_000;
    let full = balance - exit_fee(&e, &fees, balance);
    let all = price.max_exit(&e, &fees, balance, i128::MAX);
    assert_eq!((all.assets, all.shares), (full, balance));
    let limited = price.max_exit(&e, &fees, balance, full - 1);
    let paid = |shares| price.redeem_amounts(&e, &fees, shares).net;
    assert_eq!(paid(limited.shares), full - 1);
    assert!(paid(limited.shares - 1) < full - 1);
}

#[test]
fn the_highest_fees_are_accepted() {
    let e = Env::default();
    validate_fees(&e, &fees(&e));
}

macro_rules! rejected {
    ($($name:ident: $field:ident = $value:expr;)*) => {$(
        #[test]
        #[should_panic(expected = "Error(Contract, #902)")]
        fn $name() {
            let e = Env::default();
            let mut fees = fees(&e);
            fees.$field = $value;
            validate_fees(&e, &fees);
        }
    )*};
}

rejected! {
    rejects_a_high_management_fee: mgmt_fee_bps = 501;
    rejects_a_high_performance_fee: perf_fee_bps = 3001;
    rejects_a_high_hurdle: hurdle_rate_bps = 5001;
    rejects_a_high_exit_fee: exit_fee_bps = 101;
    rejects_a_high_management_share: mgmt_partner_bps = 10_001;
    rejects_a_high_performance_share: perf_partner_bps = 10_001;
}

#[test]
fn vault_ratios_match_common_for_small_wide_and_signed_inputs() {
    use common::math::RatioRounding::{Ceil, Floor};
    let e = Env::default();
    let values = [
        i128::MIN,
        -RAY,
        -1,
        0,
        1,
        7,
        i128::from(u64::MAX),
        RAY,
        i128::MAX,
    ];
    for amount in values {
        for num in values {
            for den in [1, 3, BPS, RAY, i128::MAX] {
                for rounding in [Floor, Ceil] {
                    assert_eq!(
                        crate::accounting::math::checked_scale(&e, rounding, amount, num, den),
                        rounding.checked_scale(&e, amount, num, den),
                        "{amount} * {num} / {den}"
                    );
                }
            }
        }
    }
}

#[test]
fn rust_quotes_match_the_soroban_lean_model() {
    use common::math::RatioRounding::{Ceil, Floor};

    let e = Env::default();
    let mut config = fees(&e);
    for (assets, supply, offset, amount, shares, bps, deposit, mint, withdraw, redeem) in
        include!("lean/quotes.in")
    {
        let price = Price {
            assets: assets + 1_i128,
            shares: supply + 10_i128.pow(offset),
        };
        config.exit_fee_bps = bps;
        assert_eq!(price.to_shares(&e, Floor, amount), deposit);
        assert_eq!(price.to_assets(&e, Ceil, shares), mint);
        assert_eq!(price.withdraw_amounts(&e, &config, amount).shares, withdraw);
        assert_eq!(price.redeem_amounts(&e, &config, shares).net, redeem);
    }
}

#[test]
fn signed_ratios_round_on_both_sides_of_zero_and_reject_invalid_denominators() {
    use crate::accounting::math::checked_scale;
    use common::math::RatioRounding::{Ceil, Floor};
    let e = Env::default();
    for (x, y, d, floor, ceil) in [
        (5, 3, 4, 3, 4),
        (-5, 3, 4, -4, -3),
        (5, -3, 4, -4, -3),
        (-5, -3, 4, 3, 4),
        (-6, 2, 4, -3, -3),
        (0, -3, 4, 0, 0),
        (i128::MAX, 2, 2, i128::MAX, i128::MAX),
        (i128::MIN, 2, 2, i128::MIN, i128::MIN),
        (i128::MAX, 1, i128::MAX - 1, 1, 2),
    ] {
        assert_eq!(checked_scale(&e, Floor, x, y, d), Some(floor));
        assert_eq!(checked_scale(&e, Ceil, x, y, d), Some(ceil));
    }
    for dir in [Floor, Ceil] {
        assert_eq!(checked_scale(&e, dir, 7, 3, 0), None);
        assert_eq!(checked_scale(&e, dir, 7, 3, -1), None);
        assert_eq!(checked_scale(&e, dir, i128::MAX, 2, 1), None);
    }
}

#[path = "listing.rs"]
pub(crate) mod listing;
