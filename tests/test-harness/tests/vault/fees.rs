use soroban_sdk::testutils::Events as _;
use soroban_sdk::Address;
use test_harness::days;
use vault_interface::ProtocolFee;
use xoxno_vault::Action;

use crate::helpers::{vault, vault_with, U};

#[test]
fn assets_present_before_the_first_deposit_pay_no_performance_fee() {
    for dust in [0, 1, 9, 5 * U] {
        let mut v = vault_with(|p, _| p.fees.perf_fee_bps = 2000);
        v.donate(dust);
        let user = v.user(1000 * U);
        v.deposit(&user, 1000 * U);
        v.t.advance_time(5);
        v.c().harvest_fees();
        let back = v.redeem_all(&user);
        assert!(back >= 1000 * U - 2 - dust / 1000, "dust {dust}: {back}");
    }
}

#[test]
fn a_same_ledger_donation_after_a_full_exit_charges_no_principal() {
    let mut v = vault_with(|p, _| {
        p.fees.perf_fee_bps = 2000;
        p.fees.exit_fee_bps = 10;
    });
    let first = v.user(1000 * U);
    v.deposit(&first, 1000 * U);
    v.t.advance_time(5);
    // The exit fee stays behind with no holders.
    v.redeem_all(&first);
    assert_eq!(v.c().total_supply(), 0);
    v.donate(U);

    let next = v.user(1000 * U);
    v.deposit(&next, 1000 * U);
    v.t.advance_time(5);
    v.c().harvest_fees();
    let back = v.redeem_all(&next);
    assert!(back >= 998 * U, "{back}");
}

#[test]
fn a_gain_pays_the_performance_fee_once() {
    let mut v = vault_with(|p, proto| {
        p.fees.perf_fee_bps = 2000;
        p.fees.perf_partner_bps = 5000;
        proto.fee.share_bps = 1000;
    });
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    v.donate(100 * U);
    v.c().harvest_fees();
    v.t.advance_time(5);
    v.c().harvest_fees();

    let state = v.c().get_state();
    let close = |who: &Address, expected: i128| {
        let got = v.value(who);
        assert!((got - expected).abs() < U / 100, "{got} != {expected}");
    };
    close(&state.protocol_fee.recipient, 2 * U);
    close(&state.fees.partner_recipient, 9 * U);
    close(&state.fees.curator_recipient, 9 * U);
    close(&user, 1080 * U);
}

#[test]
fn a_loss_must_recover_before_a_performance_fee() {
    let mut v = vault_with(|p, _| p.fees.perf_fee_bps = 2000);
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    // Moves assets out to simulate a market loss.
    let token = soroban_sdk::token::TokenClient::new(&v.t.env, &v.usdc);
    token.transfer(&v.id, &v.owner, &(100 * U));
    v.c().harvest_fees();
    v.donate(100 * U);
    v.t.advance_time(5);
    v.c().harvest_fees();
    assert!(v.c().balance(&v.c().get_fees().curator_recipient) == 0);
}

#[test]
fn the_hurdle_exempts_gains_below_it() {
    let mut v = vault_with(|p, _| {
        p.fees.perf_fee_bps = 2000;
        p.fees.hurdle_rate_bps = 1000;
    });
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    v.t.advance_time(days(365));
    v.donate(90 * U);
    v.c().harvest_fees();
    let curator = v.c().get_fees().curator_recipient;
    assert_eq!(v.c().balance(&curator), 0);
    v.donate(20 * U);
    v.c().harvest_fees();
    let fee = v.value(&curator);
    assert!((fee - 2 * U).abs() < U / 10, "{fee}");
}

#[test]
fn the_management_fee_does_not_depend_on_harvest_cadence() {
    for harvests in [1, 12, 365] {
        let mut v = vault_with(|p, _| p.fees.mgmt_fee_bps = 200);
        let user = v.user(1000 * U);
        v.deposit(&user, 1000 * U);
        for _ in 0..harvests {
            v.t.advance_time(days(365) / harvests);
            v.c().harvest_fees();
        }
        let fee = v.value(&v.c().get_fees().curator_recipient);
        assert!((fee - 20 * U).abs() < U / 4, "{harvests} harvests: {fee}");
    }
}

#[test]
fn pending_fees_are_part_of_every_quote() {
    let mut v = vault_with(|p, _| p.fees.mgmt_fee_bps = 500);
    let user = v.user(2000 * U);
    let shares = v.deposit(&user, 1000 * U);
    v.t.advance_time(days(180));
    let quoted = v.c().preview_redeem(&shares);
    assert!(quoted < 980 * U);
    assert_eq!(v.redeem_all(&user), quoted);
}

#[test]
fn the_protocol_floor_applies_when_the_curator_charges_nothing() {
    let v = vault_with(|_, proto| {
        proto.fee = ProtocolFee {
            perf_floor_bps: 500,
            ..proto.fee.clone()
        }
    });
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    v.donate(100 * U);
    v.c().harvest_fees();
    let state = v.c().get_state();
    let fee = v.value(&state.protocol_fee.recipient);
    assert!((fee - 5 * U).abs() < U / 100, "{fee}");
    assert_eq!(v.c().balance(&state.fees.curator_recipient), 0);
}

#[test]
fn a_queued_fee_change_keeps_the_live_protocol_fee() {
    let mut v = vault();
    let fees = v.c().get_fees();
    let id = v.c().submit_action(&v.curator, &Action::SetFees(fees));
    let mut fee = v.c().get_state().protocol_fee;
    fee.share_bps = 5000;
    v.c().set_protocol_fee(&fee);
    v.t.advance_time(v.c().get_state().timelock_delay);
    v.c().execute_action(&id);
    assert_eq!(v.c().get_state().protocol_fee, fee);
}

#[test]
fn an_exit_fee_recipient_that_cannot_hold_the_asset_blocks_nobody() {
    let v = vault_with(|p, _| {
        p.fees.exit_fee_bps = 100;
        p.fees.exit_fee_to_vault = false;
        // A classic account with no trustline.
        p.fees.partner_recipient = Address::from_str(
            p.asset.env(),
            "GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7",
        );
    });
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    assert_eq!(v.redeem_all(&user), 990 * U);
    let fee = v.value(&v.c().get_fees().partner_recipient);
    assert!((fee - 10 * U).abs() <= 2, "{fee}");
}

#[test]
fn an_exit_fee_left_in_the_vault_goes_to_the_other_holders() {
    let v = vault_with(|p, _| p.fees.exit_fee_bps = 100);
    let (stays, leaves) = (v.user(1000 * U), v.user(1000 * U));
    v.deposit(&stays, 1000 * U);
    v.deposit(&leaves, 1000 * U);
    v.redeem_all(&leaves);
    assert!((v.value(&stays) - 1010 * U).abs() < U / 1000);
}

#[test]
fn a_donation_cannot_overflow_the_price_of_an_empty_vault() {
    let v = vault_with(|p, _| {
        p.decimals_offset = 3;
        p.fees.perf_fee_bps = 2000;
        p.fees.hurdle_rate_bps = 5000;
    });
    // About 340,000 tokens of an 18-decimal asset.
    v.donate(1 << 78);
    let user = v.user(1 << 90);
    v.deposit(&user, 1 << 88);
    v.c().harvest_fees();
    assert!(v.redeem_all(&user) > (1 << 88) - (1 << 80));
}

#[test]
fn a_management_and_a_performance_fee_fall_due_together() {
    let mut v = vault_with(|p, _| {
        p.fees.mgmt_fee_bps = 500;
        p.fees.perf_fee_bps = 3000;
    });
    let user = v.user(1000 * U);
    let shares = v.deposit(&user, 1000 * U);
    v.t.advance_time(days(365));
    v.donate(500 * U);
    // The management fee leaves a price of 1.425 on 1000 / 0.95 shares. The
    // performance fee is 30% of the 0.425 gain on each: 134.21. The management
    // shares pay their part of it: 75 * (1 - 134.21 / 1500) = 68.29.
    let quoted = v.c().preview_redeem(&shares);
    let fee = 1500 * U - quoted;
    assert!((fee - 20_250 * U / 100).abs() < U / 10, "{fee}");
    v.c().harvest_fees();
    assert!((v.c().preview_redeem(&shares) - quoted).abs() <= 1);
    let curator = v.c().get_fees().curator_recipient;
    assert!((v.value(&curator) - fee).abs() <= 2);
}

#[test]
fn a_recipient_with_no_share_gets_no_mint_event() {
    let v = vault_with(|p, _| p.fees.perf_fee_bps = 2000);
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    v.donate(100 * U);
    v.c().harvest_fees();
    // The curator mint and `FeesAccrued`.
    let events = v.t.env.events().all().filter_by_contract(&v.id);
    assert_eq!(events.events().len(), 2);
}

#[test]
fn an_exit_pays_exactly_its_fee_to_the_partner() {
    let v = vault_with(|p, _| {
        p.fees.exit_fee_bps = 100;
        p.fees.exit_fee_to_vault = false;
    });
    let user = v.user(1000 * U);
    let shares = v.deposit(&user, 1000 * U);
    assert_eq!(v.c().redeem(&(shares / 2), &user, &user, &user), 495 * U);
    let partner = v.c().get_fees().partner_recipient;
    assert!((v.value(&partner) - 5 * U).abs() <= 1);
}

#[test]
fn an_exit_without_a_fee_publishes_no_fee() {
    let v = vault();
    let user = v.user(U);
    v.deposit(&user, U);
    v.redeem_all(&user);
    // The share burn and the withdrawal.
    let events = v.t.env.events().all().filter_by_contract(&v.id);
    assert_eq!(events.events().len(), 2);
}
