use soroban_sdk::testutils::Events as _;
use soroban_sdk::Address;
use test_harness::days;
use vault_interface::ProtocolFee;
use xoxno_vault::Action;

use crate::helpers::{vault, vault_with, Fixture, U};

#[test]
fn assets_present_before_the_first_deposit_pay_no_performance_fee() {
    for dust in [0, 1, 9, 5 * U] {
        let mut v = vault_with(|p, _| p.fees.perf_fee_bps = 2000);
        v.donate(dust);
        let user = v.depositor(1000 * U);
        v.t.advance_time(5);
        v.c().harvest_fees();
        let back = v.redeem_all(&user);
        assert!(back >= 1000 * U - 2 - dust / 1000, "dust {dust}: {back}");
    }
}

#[test]
fn a_same_ledger_donation_after_a_full_exit_charges_no_principal() {
    let mut v = vault_with(|p, _| p.fees.perf_fee_bps = 2000);
    let first = v.depositor(1000 * U);
    v.t.advance_time(5);
    v.redeem_all(&first);
    assert_eq!(v.c().total_supply(), 0);
    // Assets that belong to no holder.
    v.donate(U);

    let next = v.depositor(1000 * U);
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
    let user = v.depositor(1000 * U);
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
    v.depositor(1000 * U);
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
    v.depositor(1000 * U);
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
        v.depositor(1000 * U);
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
    v.depositor(1000 * U);
    v.donate(100 * U);
    v.c().harvest_fees();
    let state = v.c().get_state();
    let fee = v.value(&state.protocol_fee.recipient);
    assert!((fee - 5 * U).abs() < U / 100, "{fee}");
    assert_eq!(v.c().balance(&state.fees.curator_recipient), 0);
}

/// Fee of 20% above a hurdle of 10%, with a protocol minimum of 5%, after a year.
fn hurdle_and_floor(gain: i128) -> Fixture {
    let mut v = vault_with(|p, proto| {
        p.fees.perf_fee_bps = 2000;
        p.fees.hurdle_rate_bps = 1000;
        proto.fee.perf_floor_bps = 500;
    });
    v.depositor(1000 * U);
    v.t.advance_time(days(365));
    v.donate(gain);
    v.c().harvest_fees();
    v
}

fn assert_fees(v: &Fixture, protocol: i128, curator: i128) {
    let state = v.c().get_state();
    assert!(state.protocol_mark <= state.high_water_mark);
    let paid = v.value(&state.protocol_fee.recipient);
    assert!((paid - protocol).abs() < U / 10, "protocol {paid}");
    let paid = v.value(&state.fees.curator_recipient);
    assert!((paid - curator).abs() < U / 10, "curator {paid}");
}

#[test]
fn a_hurdle_does_not_reduce_the_protocol_minimum() {
    // Below the hurdle, only the minimum: 5% of 90.
    assert_fees(&hurdle_and_floor(90 * U), 45 * U / 10, 0);
    // 20% of the 20 above the hurdle is less than 5% of 120.
    assert_fees(&hurdle_and_floor(120 * U), 6 * U, 0);
    // 20% of 100 is 20. The minimum of 10 comes out of it.
    assert_fees(&hurdle_and_floor(200 * U), 10 * U, 10 * U);
}

#[test]
fn each_gain_pays_the_protocol_minimum_once() {
    let v = hurdle_and_floor(90 * U);
    v.c().harvest_fees();
    assert_fees(&v, 45 * U / 10, 0);

    // A loss and its recovery are not a new gain.
    let token = soroban_sdk::token::TokenClient::new(&v.t.env, &v.usdc);
    token.transfer(&v.id, &v.owner, &(50 * U));
    v.c().harvest_fees();
    v.donate(50 * U);
    v.c().harvest_fees();
    assert_fees(&v, 45 * U / 10, 0);

    // The price is now 1085.5 and rises by 110. The curator fee is 20% of the
    // 95.5 above the hurdle. The minimum is 5% of the new 110 only. The fee
    // shares from before take part in the gain.
    v.donate(110 * U);
    v.c().harvest_fees();
    let state = v.c().get_state();
    let protocol = v.value(&state.protocol_fee.recipient);
    assert!((protocol - 104 * U / 10).abs() < U / 2, "{protocol}");
    let curator = v.value(&state.fees.curator_recipient);
    assert!((curator - 136 * U / 10).abs() < U / 2, "{curator}");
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
        // A classic account with no trustline.
        p.fees.partner_recipient = Address::from_str(
            p.asset.env(),
            "GAAZI4TCR3TY5OJHCTJC2A4QSY6CJWJH5IAJTGKIN2ER7LBNVKOCCWN7",
        );
    });
    let user = v.depositor(1000 * U);
    assert_eq!(v.redeem_all(&user), 990 * U);
    let fee = v.value(&v.c().get_fees().partner_recipient);
    assert!((fee - 10 * U).abs() <= 2, "{fee}");
}

#[test]
fn a_donation_cannot_overflow_the_price_of_an_empty_vault() {
    let v = vault_with(|p, _| {
        p.decimals_offset = 6;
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
    v.depositor(1000 * U);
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
    let user = v.depositor(U);
    v.redeem_all(&user);
    // The share burn and the withdrawal.
    let events = v.t.env.events().all().filter_by_contract(&v.id);
    assert_eq!(events.events().len(), 2);
}

#[test]
fn three_years_of_dilution_preserve_assets_and_reconcile_every_holder() {
    let mut v = vault_with(|p, protocol| {
        p.fees.mgmt_fee_bps = 200;
        p.fees.perf_fee_bps = 2000;
        p.fees.hurdle_rate_bps = 500;
        p.fees.mgmt_partner_bps = 2500;
        p.fees.perf_partner_bps = 3000;
        protocol.fee.share_bps = 2000;
        protocol.fee.perf_floor_bps = 500;
    });
    let first = v.depositor(1000 * U);
    let second = v.depositor(500 * U);
    let s = v.c().get_state();
    let holders = [
        first,
        second,
        s.fees.partner_recipient,
        s.fees.curator_recipient,
        s.protocol_fee.recipient,
    ];
    for month in 1..=36 {
        v.t.advance_time(days(if month % 12 == 0 { 35 } else { 30 }));
        if month % 3 == 0 {
            v.donate(50 * U);
        }
        let expected = 1500 * U + (month / 3) * 50 * U;
        let quote = v.c().preview_redeem(&v.c().balance(&holders[0]));
        v.c().harvest_fees();
        assert_eq!(quote, v.c().preview_redeem(&v.c().balance(&holders[0])));
        let supply = v.c().total_supply();
        v.c().harvest_fees();
        assert_eq!(v.c().total_supply(), supply);
        assert_eq!(v.c().total_assets(), expected);
        assert_eq!(
            holders.iter().map(|h| v.c().balance(h)).sum::<i128>(),
            supply
        );
        let claims = holders.iter().map(|h| v.value(h)).sum::<i128>();
        assert!((0..=6).contains(&(expected - claims)));
    }
}

#[test]
fn same_ledger_harvest_reserves_the_next_ledgers_writes_without_mint_events() {
    let mut v = vault_with(|p, protocol| {
        p.fees.mgmt_fee_bps = 500;
        p.fees.mgmt_partner_bps = 2500;
        protocol.fee.share_bps = 2000;
    });
    v.depositor(100 * U);
    let initial = v.c().total_supply();
    v.c().harvest_fees();
    let simulated = v.t.env.cost_estimate().resources();
    assert!(v
        .t
        .env
        .events()
        .all()
        .filter_by_contract(&v.id)
        .events()
        .is_empty());
    assert_eq!(v.c().total_supply(), initial);
    v.t.advance_time(5);
    v.c().harvest_fees();
    let included = v.t.env.cost_estimate().resources();
    assert_eq!(simulated.write_entries, included.write_entries);
    assert!(v.c().total_supply() > initial);
}

proptest::proptest! {
    #![proptest_config(crate::vault_cases::config(24))]
    #[test]
    fn fee_splits_and_net_quotes_match_integer_accounting(
        principal in 1_i128..=1000 * U,
        gain in 0_i128..=500 * U,
        rate in 0_u32..=3000,
        floor in 0_u32..=3000,
        protocol in 0_u32..=10000,
        partner in 0_u32..=10000,
        exit in 0_u32..=100,
    ) {
        let v = vault_with(|p, cfg| {
            p.fees.perf_fee_bps = rate;
            p.fees.perf_partner_bps = partner;
            p.fees.exit_fee_bps = exit;
            cfg.fee.share_bps = protocol;
            cfg.fee.perf_floor_bps = floor;
        });
        let holder = v.depositor(principal);
        if gain > 0 { v.donate(gain); }
        let c = v.c();
        let shares = c.balance(&holder);
        let assets = principal + gain;
        // The first holder starts at a unit mark. Derive the realized gain
        // independently from the excess asset balance per virtual asset.
        let gain_per_unit = gain * 10_i128.pow(18) / (principal + 1);
        let taxable = gain_per_unit * principal / 10_i128.pow(18);
        let minimum = taxable * i128::from(floor) / 10000;
        let fee = minimum.max(taxable * i128::from(rate) / 10000);
        let minted = fee * (shares + 1_000_000) / (assets + 1 - fee);
        let protocol_due = (minted * minimum / fee.max(1)).max(minted * i128::from(protocol) / 10000);
        let partner_due = (minted - protocol_due) * i128::from(partner) / 10000;
        let gross = shares * (assets + 1) / (shares + minted + 1_000_000);
        let net = gross * (10000 - i128::from(exit)) / 10000;
        assert_eq!(c.preview_redeem(&shares), net);
        c.harvest_fees();
        let state = c.get_state();
        assert_eq!(c.balance(&state.protocol_fee.recipient), protocol_due);
        assert_eq!(c.balance(&state.fees.partner_recipient), partner_due);
        assert_eq!(c.balance(&state.fees.curator_recipient), minted - protocol_due - partner_due);
        assert_eq!(c.total_supply(), shares + minted);
        assert_eq!(c.total_assets(), assets);
        assert_eq!(c.preview_redeem(&shares), net);
    }
}

#[test]
fn wide_marks_follow_gains_above_the_old_limit() {
    let v = vault_with(|p, _| {
        p.decimals_offset = 10;
        p.fees.perf_fee_bps = 2000;
    });
    let large = 200 * 10i128.pow(18);
    v.donate(large);
    let user = v.depositor(large);
    let c = v.c();
    let before = c.get_state();
    assert!(before.protocol_mark > soroban_sdk::I256::from_i128(&v.t.env, i128::MAX));
    assert_eq!(c.balance(&before.fees.curator_recipient), 0);
    v.donate(large);
    c.harvest_fees();
    assert!(c.get_state().protocol_mark > before.protocol_mark);
    assert!(c.balance(&before.fees.curator_recipient) > 0);
    assert!(v.value(&user) > large);
}

#[test]
fn burns_settle_pending_management_fees_on_the_original_supply() {
    for delegated in [false, true] {
        let mut v = vault_with(|p, _| p.fees.mgmt_fee_bps = 500);
        let user = v.depositor(100 * U);
        let c = v.c();
        let shares = c.balance(&user);
        v.t.advance_time(days(365));
        if delegated {
            c.approve(
                &user,
                &v.owner,
                &shares,
                &(v.t.env.ledger().sequence() + 100),
            );
            c.burn_from(&v.owner, &user, &shares);
            assert_eq!(c.allowance(&user, &v.owner), 0);
        } else {
            c.burn(&user, &shares);
        }
        let fee = c.balance(&c.get_fees().curator_recipient);
        assert!(fee > 0);
        assert_eq!(c.total_supply(), fee);
        assert_eq!(c.total_assets(), 100 * U);
    }
}

#[test]
fn a_zero_burn_leaves_unsettled_fees_and_marks_unchanged() {
    let mut v = vault_with(|p, _| p.fees.mgmt_fee_bps = 500);
    let user = v.depositor(100 * U);
    let c = v.c();
    let before = c.get_state();
    v.t.advance_time(days(365));
    c.burn(&user, &0);
    assert_eq!(before, c.get_state());
    assert_eq!(c.balance(&before.fees.curator_recipient), 0);
}
