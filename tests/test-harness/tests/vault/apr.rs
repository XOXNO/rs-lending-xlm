//! The annual rates before and after the vault fees.

use common::constants::RAY;
use soroban_sdk::token::TokenClient;
use soroban_sdk::Address;
use test_harness::days;
use vault_interface::{ProtocolConfig, VaultParams};
use xoxno_vault::Apr;

use crate::helpers::{vault_with, Fixture, DAY, U};

/// One user with 1000 USDC in the vault, all in a market with 1500 borrowed.
fn earning(edit: impl FnOnce(&mut VaultParams, &mut ProtocolConfig)) -> (Fixture, Address) {
    let mut v = vault_with(edit);
    v.list(1, 1_000_000 * U);
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    v.allocate(1, 1000 * U);
    v.borrow_usdc(1500.0);
    (v, user)
}

/// Equal to one part in 100,000 of a full year's growth of one.
fn close(got: i128, expected: i128) {
    assert!((got - expected).abs() < RAY / 100_000, "{got} {expected}");
}

fn bps(rate: i128, bps: i128) -> i128 {
    rate / 10_000 * bps
}

#[test]
fn a_vault_without_fees_shows_one_rate_that_matches_the_growth() {
    let (mut v, _) = earning(|_, _| {});
    let Apr {
        before_fees,
        after_fees,
    } = v.c().get_apr();
    assert!(before_fees > RAY / 100);
    assert!((before_fees - after_fees).abs() <= 1_000);

    let start = v.c().total_assets();
    v.t.advance_time(DAY);
    let yearly = (v.c().total_assets() - start) * 365;
    let quoted = before_fees / 1_000_000_000 * start / 1_000_000_000_000_000_000;
    assert!((yearly - quoted).abs() * 1000 < quoted, "{yearly} {quoted}");
}

#[test]
fn idle_assets_lower_both_rates() {
    let (v, _) = earning(|_, _| {});
    let full = v.c().get_apr();
    let other = v.user(3000 * U);
    v.deposit(&other, v.c().total_assets());
    let half = v.c().get_apr();
    close(half.before_fees * 2, full.before_fees);
    close(half.after_fees * 2, full.after_fees);
}

#[test]
fn an_empty_vault_shows_no_rate() {
    let none = Apr {
        before_fees: 0,
        after_fees: 0,
    };
    let v = vault_with(|p, _| p.fees.mgmt_fee_bps = 500);
    assert_eq!(v.c().get_apr(), none);
}

#[test]
fn a_management_fee_on_idle_assets_gives_a_negative_rate() {
    let v = vault_with(|p, _| p.fees.mgmt_fee_bps = 200);
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    let apr = v.c().get_apr();
    assert_eq!(apr.before_fees, 0);
    close(apr.after_fees, -bps(RAY, 200));
}

#[test]
fn the_rate_after_fees_counts_every_management_and_performance_fee() {
    // The split between protocol, partner, and curator does not change the cost.
    let (v, _) = earning(|p, proto| {
        p.fees.mgmt_fee_bps = 100;
        p.fees.perf_fee_bps = 2000;
        p.fees.mgmt_partner_bps = 3000;
        p.fees.perf_partner_bps = 5000;
        proto.fee.share_bps = 1000;
    });
    let apr = v.c().get_apr();
    let gross = apr.before_fees;
    let managed = gross - bps(RAY + gross, 100);
    assert!(managed > 0);
    close(apr.after_fees, bps(managed, 8000));
}

#[test]
fn the_rate_after_fees_follows_the_hurdle_and_the_protocol_minimum() {
    // 20% of the income above a 1% hurdle.
    let (v, _) = earning(|p, _| {
        p.fees.perf_fee_bps = 2000;
        p.fees.hurdle_rate_bps = 100;
    });
    let apr = v.c().get_apr();
    let above = apr.before_fees - bps(RAY, 100);
    assert!(above > 0);
    close(apr.after_fees, apr.before_fees - bps(above, 2000));

    // The hurdle is not reached, so only the minimum of 5% applies.
    let (v, _) = earning(|p, proto| {
        p.fees.perf_fee_bps = 2000;
        p.fees.hurdle_rate_bps = 5000;
        proto.fee.perf_floor_bps = 500;
    });
    let apr = v.c().get_apr();
    close(apr.after_fees, bps(apr.before_fees, 9500));
}

#[test]
fn a_loss_recovers_before_the_rate_carries_a_performance_fee() {
    let (v, _) = earning(|p, _| p.fees.perf_fee_bps = 2000);
    let charged = v.c().get_apr();
    close(charged.after_fees, bps(charged.before_fees, 8000));

    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    v.c().harvest_fees();
    // Moves idle assets out to simulate a loss that a year cannot recover.
    TokenClient::new(&v.t.env, &v.usdc).transfer(&v.id, &v.owner, &(500 * U));
    let apr = v.c().get_apr();
    assert!(apr.before_fees > 0);
    assert!((apr.before_fees - apr.after_fees).abs() <= 1_000);
}

#[test]
fn pending_fees_do_not_change_the_rates() {
    let (mut v, _) = earning(|p, _| {
        p.fees.mgmt_fee_bps = 500;
        p.fees.perf_fee_bps = 3000;
        p.fees.hurdle_rate_bps = 100;
    });
    v.t.advance_time(days(180));
    v.donate(200 * U);
    let state = v.c().get_state();
    let supply = v.c().total_supply();
    let pending = v.c().get_apr();
    // A read writes nothing.
    assert_eq!(v.c().get_state(), state);
    assert_eq!(v.c().total_supply(), supply);
    v.c().harvest_fees();
    let harvested = v.c().get_apr();
    assert!((pending.after_fees - harvested.after_fees).abs() < RAY / 1_000_000_000);
    assert_eq!(pending.before_fees, harvested.before_fees);
}

#[test]
fn a_holder_earns_the_rate_after_fees() {
    let (mut v, user) = earning(|p, proto| {
        p.fees.mgmt_fee_bps = 50;
        p.fees.perf_fee_bps = 2000;
        p.fees.hurdle_rate_bps = 100;
        proto.fee.share_bps = 1000;
        proto.fee.perf_floor_bps = 500;
    });
    v.c().harvest_fees();
    let rate = v.c().get_apr().after_fees;
    let start = v.value(&user);
    v.t.advance_time(DAY);
    let yearly = (v.value(&user) - start) * 365;
    let quoted = rate / 1_000_000_000 * start / 1_000_000_000_000_000_000;
    assert!(quoted > 0);
    // The yearly rate takes the management fee on the grown assets.
    assert!((yearly - quoted).abs() * 50 < quoted, "{yearly} {quoted}");
}
