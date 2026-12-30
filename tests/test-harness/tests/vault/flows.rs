use soroban_sdk::testutils::Address as _;
use soroban_sdk::token::TokenClient;
use soroban_sdk::{vec, Address};
use vault_interface::{RateLimit, WithdrawLimit};
use xoxno_vault::VaultError;

use crate::helpers::{assert_vault_error, two_hubs, vault, vault_with, DAY, OFFSET, U};

#[test]
fn deposit_mint_withdraw_and_redeem_match_their_previews() {
    let v = vault_with(|p, _| p.fees.exit_fee_bps = 100);
    let user = v.user(10_000 * U);
    v.deposit(&user, 1000 * U + 7);
    v.donate(333);
    let c = v.c();

    let quoted = c.preview_deposit(&(77 * U));
    assert_eq!(v.deposit(&user, 77 * U), quoted);
    let quoted = c.preview_mint(&(U * 10i128.pow(OFFSET)));
    assert!((U..U + U / 100).contains(&quoted), "{quoted}");
    let quoted = c.preview_mint(&123_456_789);
    assert_eq!(c.mint(&123_456_789, &user, &user, &user), quoted);
    let quoted = c.preview_withdraw(&(50 * U));
    let before = v.balance(&user);
    assert_eq!(c.withdraw(&(50 * U), &user, &user, &user), quoted);
    assert_eq!(v.balance(&user) - before, 50 * U);
    let shares = c.balance(&user) / 3;
    let quoted = c.preview_redeem(&shares);
    assert_eq!(c.redeem(&shares, &user, &user, &user), quoted);
}

#[test]
fn share_token_reports_metadata_and_supply() {
    let v = vault();
    let (a, b) = (v.user(100 * U), v.user(0));
    let shares = v.deposit(&a, 100 * U);
    let c = v.c();
    assert_eq!(c.decimals(), 13);
    assert_eq!(c.query_asset(), v.usdc);
    assert_eq!(c.total_supply(), shares);

    c.transfer(&a, &b, &(shares / 4));
    c.burn(&a, &(shares / 4));
    assert_eq!(c.balance(&a) + c.balance(&b), c.total_supply());
    assert!(c.try_transfer_from(&b, &a, &b, &1).is_err());
    assert!(c.try_burn_from(&b, &a, &1).is_err());
    c.approve(&a, &b, &5, &(v.t.env.ledger().sequence() + 100));
    c.transfer_from(&b, &a, &b, &5);
    assert_eq!(c.allowance(&a, &b), 0);
}

#[test]
fn an_operator_spends_the_allowance_of_the_payer_and_the_owner() {
    let v = vault();
    let (user, operator) = (v.user(100 * U), v.user(0));
    let c = v.c();
    let expiry = v.t.env.ledger().sequence() + 100;
    let denied = c.try_deposit(&(100 * U), &operator, &user, &operator);
    assert!(denied.is_err());

    TokenClient::new(&v.t.env, &v.usdc).approve(&user, &v.id, &0, &expiry);
    TokenClient::new(&v.t.env, &v.usdc).approve(&user, &operator, &(100 * U), &expiry);
    let shares = c.deposit(&(100 * U), &user, &user, &operator);
    assert_eq!(c.balance(&user), shares);

    let denied = c.try_redeem(&shares, &operator, &user, &operator);
    assert!(denied.is_err());
    c.approve(&user, &operator, &shares, &expiry);
    c.redeem(&shares, &user, &user, &operator);
    assert_eq!(c.balance(&user), 0);
    assert_eq!(c.allowance(&user, &operator), 0);
}

#[test]
fn a_donation_cannot_steal_the_next_deposit() {
    let v = vault();
    let (attacker, victim) = (v.user(1), v.user(100 * U));
    v.deposit(&attacker, 1);
    v.donate(100 * U);
    v.deposit(&victim, 100 * U);
    assert!(v.redeem_all(&victim) >= 100 * U - U / 1000);
    assert!(v.redeem_all(&attacker) < 100 * U);
}

#[test]
fn deposit_and_withdraw_loops_never_profit() {
    let v = vault();
    let (holder, user) = (v.user(1000 * U), v.user(1000 * U));
    v.deposit(&holder, 999 * U + 1);
    v.donate(12_345);
    for amount in 1..60 {
        v.deposit(&user, amount * 7 + 1);
        v.redeem_all(&user);
    }
    assert!(v.balance(&user) <= 1000 * U);
    assert!(v.value(&holder) > 999 * U);
}

#[test]
fn zero_and_negative_amounts_are_rejected() {
    let v = vault();
    let user = v.user(100 * U);
    v.deposit(&user, 10 * U);
    let c = v.c();
    for amount in [0, -1] {
        let error = VaultError::InvalidAmount;
        assert_vault_error(c.try_deposit(&amount, &user, &user, &user), error);
        assert_vault_error(c.try_mint(&amount, &user, &user, &user), error);
        assert!(c.try_withdraw(&amount, &user, &user, &user).is_err());
        assert!(c.try_redeem(&amount, &user, &user, &user).is_err());
    }
    // One share is worth less than one asset unit.
    let dust = c.try_redeem(&1, &user, &user, &user);
    assert_vault_error(dust, VaultError::InvalidAmount);
}

#[test]
fn max_amounts_execute_and_one_more_unit_fails() {
    let v = vault_with(|p, _| p.fees.exit_fee_bps = 100);
    let user = v.user(3000 * U);
    v.deposit(&user, 1000 * U);
    v.settings(|s| s.tvl_cap = 1500 * U);
    let c = v.c();

    let max = c.max_deposit(&user);
    assert_eq!(max, 500 * U);
    let above = c.try_deposit(&(max + 1), &user, &user, &user);
    assert_vault_error(above, VaultError::TvlCapExceeded);
    v.deposit(&user, max);
    assert_eq!(c.max_deposit(&user), 0);

    let max = c.max_withdraw(&user);
    assert!(c.try_withdraw(&(max + 1), &user, &user, &user).is_err());
    c.withdraw(&max, &user, &user, &user);
}

#[test]
fn max_redeem_respects_market_liquidity() {
    let (mut v, holder, _) = two_hubs();
    v.borrow_usdc(1800.0);
    let c = v.c();
    let shares = c.max_redeem(&holder);
    assert!(shares < c.balance(&holder));
    assert!(c.max_withdraw(&holder) > 1000 * U);
    c.redeem(&shares, &holder, &holder, &holder);
}

#[test]
fn max_redeem_requires_a_positive_payout_after_the_rounded_fee() {
    let mut v = vault_with(|p, _| {
        p.fees.exit_fee_bps = 100;
        p.withdraw_limit = WithdrawLimit { bps: 500, floor: 1 };
    });
    let holder = v.depositor(10);
    let dust = v.user(0);
    let c = v.c();
    let unit = 10i128.pow(OFFSET);
    c.transfer(&holder, &dust, &1);
    assert_eq!(c.max_redeem(&dust), 0);
    c.transfer(&holder, &dust, &(unit - 1));
    assert_eq!(c.convert_to_assets(&c.balance(&dust)), 1);
    assert_eq!(c.max_redeem(&dust), 0);

    // The limit allows one net unit. Two gross units cover it and the fee.
    v.t.advance_time(DAY);
    assert_eq!(c.max_withdraw(&holder), 1);
    let shares = c.max_redeem(&holder);
    assert_eq!(shares, 2 * unit);
    assert_eq!(c.preview_redeem(&(shares - 1)), 0);
    assert_eq!(c.redeem(&shares, &holder, &holder, &holder), 1);
    assert_eq!(c.max_redeem(&holder), 0);
}

#[test]
fn a_withdrawal_can_pay_a_limit_between_whole_share_values() {
    let mut v = vault_with(|p, _| p.withdraw_limit = WithdrawLimit { bps: 500, floor: 1 });
    v.t.advance_time(DAY);
    let holder = v.depositor(2);
    // The bucket holds its floor plus the deposit. Raise the price to two
    // asset units per share without advancing the refill clock.
    v.donate(3 * (2 * 10i128.pow(OFFSET) - 1));
    let c = v.c();
    assert_eq!(c.preview_redeem(&1), 2);
    assert_eq!(c.max_withdraw(&holder), 3);
    assert_eq!(c.max_redeem(&holder), 1);
    assert_eq!(c.redeem(&1, &holder, &holder, &holder), 2);
    assert_eq!(c.max_withdraw(&holder), 1);
    assert_eq!(c.max_redeem(&holder), 0);
    assert_eq!(c.withdraw(&1, &holder, &holder, &holder), 1);
}

#[test]
fn a_pause_stops_each_direction_separately() {
    let v = vault();
    let user = v.user(100 * U);
    v.deposit(&user, 50 * U);
    let c = v.c();

    c.set_paused(&v.guardian, &true, &false);
    assert_eq!(c.max_deposit(&user), 0);
    let blocked = c.try_deposit(&U, &user, &user, &user);
    assert_vault_error(blocked, VaultError::DepositsPaused);
    c.withdraw(&U, &user, &user, &user);

    c.set_paused(&v.guardian, &false, &true);
    assert_eq!(c.max_redeem(&user), 0);
    let blocked = c.try_withdraw(&U, &user, &user, &user);
    assert_vault_error(blocked, VaultError::WithdrawalsPaused);
    v.deposit(&user, U);
}

#[test]
fn a_deposit_and_withdrawal_cannot_use_up_the_limit_of_others() {
    let mut v = vault_with(|p, _| {
        p.withdraw_limit = WithdrawLimit {
            bps: 2500,
            floor: 1000 * U,
        }
    });
    let (holder, griefer) = (v.user(2500 * U), v.user(1000 * U));
    v.deposit(&holder, 2500 * U);
    // The level falls back to the cap and stops there.
    v.t.advance_time(3 * DAY);

    v.deposit(&griefer, 1000 * U);
    v.redeem_all(&griefer);
    let c = v.c();
    c.withdraw(&(999 * U), &holder, &holder, &holder);
    let above = c.try_withdraw(&(2 * U), &holder, &holder, &holder);
    assert_vault_error(above, VaultError::RateLimitExceeded);

    v.t.advance_time(DAY / 2);
    c.withdraw(&(500 * U), &holder, &holder, &holder);
    assert!(c.max_withdraw(&holder) < 2 * U);
}

#[test]
fn the_withdrawal_limit_follows_the_vault_size() {
    let mut v = vault_with(|p, _| p.withdraw_limit = WithdrawLimit { bps: 500, floor: U });
    let holder = v.user(3000 * U);
    let c = v.c();
    v.deposit(&holder, 1000 * U);
    v.t.advance_time(DAY);
    assert_eq!(c.max_withdraw(&holder), 50 * U);

    // Growth raises the limit once the credit of the deposit is gone.
    v.deposit(&holder, 1000 * U);
    v.t.advance_time(DAY);
    assert_eq!(c.max_withdraw(&holder), 100 * U);
    let above = c.try_withdraw(&(100 * U + 1), &holder, &holder, &holder);
    assert_vault_error(above, VaultError::RateLimitExceeded);
    c.withdraw(&(100 * U), &holder, &holder, &holder);
    assert_eq!(c.max_withdraw(&holder), 0);

    // An exit lowers it. 5% of 1900.
    v.t.advance_time(DAY);
    assert_eq!(c.max_withdraw(&holder), 95 * U);
}

#[test]
fn a_short_large_deposit_does_not_loosen_the_withdrawal_limit() {
    let mut v = vault_with(|p, _| p.withdraw_limit = WithdrawLimit { bps: 500, floor: U });
    let (holder, whale) = (v.user(1000 * U), v.user(1_000_000 * U));
    let c = v.c();
    v.deposit(&holder, 1000 * U);
    v.t.advance_time(DAY);
    c.withdraw(&(50 * U), &holder, &holder, &holder);
    v.t.advance_time(DAY / 2);

    let before = c.max_withdraw(&holder);
    v.deposit(&whale, 1_000_000 * U);
    v.redeem_all(&whale);
    let after = c.max_withdraw(&holder);
    // The whale can lose one unit to rounding.
    assert!((0..=1).contains(&(after - before)), "{before} {after}");
}

#[test]
fn the_floor_lets_the_last_holder_exit_in_full() {
    let mut v = vault_with(|p, _| {
        p.withdraw_limit = WithdrawLimit {
            bps: 500,
            floor: 40 * U,
        }
    });
    let holder = v.depositor(100 * U);
    let c = v.c();
    for left in [60, 20, 0] {
        v.t.advance_time(DAY);
        c.redeem(&c.max_redeem(&holder), &holder, &holder, &holder);
        assert_eq!(v.value(&holder), left * U);
    }
    assert_eq!(c.balance(&holder), 0);
}

#[test]
fn the_largest_rate_limit_does_not_overflow() {
    let mut v = vault_with(|p, _| {
        p.withdraw_limit = WithdrawLimit {
            bps: 500,
            floor: i128::MAX,
        }
    });
    let user = v.depositor(100 * U);
    v.t.advance_time(10);
    v.redeem_all(&user);
}

#[test]
fn the_whitelist_covers_deposits_and_share_transfers() {
    let v = vault_with(|p, _| p.settings.whitelist_enabled = true);
    let (listed, other) = (v.user(100 * U), v.user(100 * U));
    let c = v.c();
    c.set_whitelist(&v.curator, &vec![&v.t.env, listed.clone()], &true);
    assert!(c.is_whitelisted(&listed));
    assert_eq!(c.max_deposit(&other), 0);

    let error = VaultError::NotWhitelisted;
    let shares = v.deposit(&listed, 100 * U);
    assert_vault_error(c.try_deposit(&U, &other, &other, &other), error);
    assert_vault_error(c.try_deposit(&U, &other, &listed, &listed), error);
    assert_vault_error(c.try_transfer(&listed, &other, &shares), error);
    let expiry = v.t.env.ledger().sequence() + 100;
    c.approve(&listed, &other, &shares, &expiry);
    let moved = c.try_transfer_from(&other, &listed, &other, &shares);
    assert_vault_error(moved, error);

    // A holder who leaves the whitelist can still exit.
    c.set_whitelist(&v.curator, &vec![&v.t.env, listed.clone()], &false);
    v.redeem_all(&listed);
}

#[test]
fn shares_can_be_minted_and_redeemed_to_a_third_party() {
    let v = vault();
    let user = v.user(100 * U);
    let receiver = Address::generate(&v.t.env);
    v.c().deposit(&(100 * U), &receiver, &user, &user);
    v.c().withdraw(&(40 * U), &user, &receiver, &receiver);
    assert_eq!(v.balance(&user), 40 * U);
}

#[test]
fn a_new_deposit_limit_starts_full_and_an_exit_adds_to_it() {
    let v = vault();
    let user = v.user(1000 * U);
    v.deposit(&user, 100 * U);
    v.settings(|s| {
        s.deposit_limit = RateLimit {
            cap: 50 * U,
            window_secs: DAY,
        }
    });
    assert_eq!(v.c().max_deposit(&user), 50 * U);
    v.deposit(&user, 50 * U);
    let above = v.c().try_deposit(&U, &user, &user, &user);
    assert_vault_error(above, VaultError::RateLimitExceeded);
    v.c().withdraw(&(30 * U), &user, &user, &user);
    v.deposit(&user, 30 * U);
}

#[test]
fn share_views_follow_the_price_and_the_deposit_room() {
    let v = vault();
    let user = v.user(300 * U);
    let c = v.c();
    let unit = 10i128.pow(OFFSET);
    assert_eq!(c.max_mint(&user), i128::MAX);
    assert_eq!(c.convert_to_shares(&U), U * unit);
    v.deposit(&user, 100 * U);
    v.donate(100 * U);
    // The price doubles, less the part of the virtual shares.
    let shares = c.convert_to_shares(&(2 * U));
    assert!((U * unit..=U * unit + unit).contains(&shares), "{shares}");

    v.settings(|s| s.tvl_cap = 250 * U);
    let room = c.max_mint(&user);
    assert_eq!(room, c.convert_to_shares(&(50 * U)));
    c.mint(&room, &user, &user, &user);
    assert_eq!(c.max_mint(&user), 0);
}

#[test]
fn the_whitelist_view_names_only_listed_users() {
    let v = vault();
    let (listed, other) = (v.user(0), v.user(0));
    let users = soroban_sdk::vec![&v.t.env, listed.clone()];
    v.c().set_whitelist(&v.curator, &users, &true);
    assert!(v.c().is_whitelisted(&listed));
    assert!(!v.c().is_whitelisted(&other));
    v.c().set_whitelist(&v.curator, &users, &false);
    assert!(!v.c().is_whitelisted(&listed));
}

#[test]
fn previews_accept_zero_and_reject_negative_inputs() {
    let v = vault();
    let c = v.c();
    for amount in [-1, i128::MIN] {
        for result in [
            c.try_preview_deposit(&amount),
            c.try_preview_mint(&amount),
            c.try_preview_withdraw(&amount),
            c.try_preview_redeem(&amount),
            c.try_convert_to_assets(&amount),
            c.try_convert_to_shares(&amount),
        ] {
            assert_vault_error(result, VaultError::InvalidAmount);
        }
    }
    assert_eq!(
        [
            c.preview_deposit(&0),
            c.preview_mint(&0),
            c.preview_withdraw(&0),
            c.preview_redeem(&0)
        ],
        [0; 4]
    );
}

#[test]
fn a_finite_tvl_cap_reserves_virtual_and_issued_share_room() {
    let v = vault_with(|p, _| p.settings.tvl_cap = i128::MAX - 1);
    let user = v.depositor(U);
    let c = v.c();
    assert_eq!(
        c.max_mint(&user),
        i128::MAX - c.total_supply() - c.get_state().virtual_shares
    );
}

#[test]
fn guarded_entry_renews_a_listed_receiver_and_rejects_zero_before_policy_checks() {
    use common::constants::{TTL_BUMP_USER, TTL_THRESHOLD_USER};
    use soroban_sdk::testutils::{storage::Persistent as _, Ledger as _};

    let v = vault_with(|p, _| p.settings.whitelist_enabled = true);
    let e = &v.t.env;
    let user = v.user(U);
    let c = v.c();
    assert_vault_error(
        c.try_deposit(&0, &user, &user, &user),
        VaultError::InvalidAmount,
    );
    c.set_whitelist(&v.curator, &vec![e, user.clone()], &true);
    let key = (soroban_sdk::Symbol::new(e, "Whitelist"), user.clone());
    let ttl = || e.as_contract(&v.id, || e.storage().persistent().get_ttl(&key));
    e.ledger()
        .set_sequence_number(e.ledger().sequence() + ttl() - TTL_THRESHOLD_USER + 1);
    assert_eq!(ttl(), TTL_THRESHOLD_USER - 1);
    v.deposit(&user, U);
    assert_eq!(ttl(), TTL_BUMP_USER);
}
