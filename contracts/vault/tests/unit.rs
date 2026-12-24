//! Arithmetic of the rate limits, fees, and pause budget. The flows run in
//! `tests/test-harness/tests/vault` against the real controller and pool.

use common::constants::RAY;
use soroban_sdk::testutils::{Address as _, Ledger as _};
use soroban_sdk::{Address, Env};
use vault_interface::{FeeConfig, RateLimit, WithdrawLimit};

use crate::constants::{MIN_PAUSE_BUDGET_SECS, MIN_TIMELOCK_SECS, PAUSE_BUDGET};
use crate::fees::{exit_fee, gross_up};
use crate::limits::exit_limit;
use crate::types::Bucket;
use crate::validation::validate_fees;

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
        exit_fee_to_vault: true,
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
