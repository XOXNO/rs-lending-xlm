//! Hostile amounts and addresses in every entrypoint a stranger can call.
use soroban_sdk::testutils::Address as _;
use soroban_sdk::{vec, Address, IntoVal, Val, Vec};
use vault_interface::{RateLimit, WithdrawLimit};
use xoxno_vault::Action;

use crate::helpers::*;

const BAD: [i128; 9] = [
    i128::MIN,
    i128::MIN + 1,
    -(1 << 100),
    -U,
    -1,
    0,
    i128::MAX,
    i128::MAX - 1,
    1 << 125,
];

/// Total supply, assets, victim shares, bot shares, bot cash.
fn books(v: &Fixture, victim: &Address, bot: &Address) -> [i128; 5] {
    let c = v.c();
    [
        c.total_supply(),
        c.total_assets(),
        c.balance(victim),
        c.balance(bot),
        v.balance(bot),
    ]
}

fn config(exit_fee: u32, limits: bool) -> Fixture {
    vault_with(|p, _| {
        p.fees.exit_fee_bps = exit_fee;
        p.fees.perf_fee_bps = 3000;
        if limits {
            p.withdraw_limit = WithdrawLimit { bps: 500, floor: U };
            p.settings.deposit_limit = RateLimit {
                cap: 5000 * U,
                window_secs: DAY,
            };
            p.settings.tvl_cap = 10_000 * U;
        }
    })
}

#[test]
fn hostile_amounts_never_move_the_books() {
    for (fee, limits) in [(0, false), (100, false), (100, true)] {
        let v = config(fee, limits);
        let victim = v.user(1000 * U);
        v.deposit(&victim, 1000 * U);
        let bot = v.bot(1000 * U);
        assert_eq!(v.chain(&bot, &[(0, 100 * U)]), 1);
        v.donate(12_345_678);
        v.c().harvest_fees();
        let before = books(&v, &victim, &bot);
        for x in BAD {
            for op in 0..=4 {
                let done = v.chain(&bot, &[(op, x)]);
                // SEP-41 accepts a burn of zero. It changes nothing.
                assert_eq!(done, (op == 4 && x == 0) as u32, "op {op} amount {x}");
                assert_eq!(books(&v, &victim, &bot), before, "op {op} amount {x}");
            }
        }
    }
}

#[test]
fn hostile_amounts_in_the_share_token_move_nothing() {
    let v = config(0, false);
    let e = &v.t.env;
    let victim = v.user(1000 * U);
    v.deposit(&victim, 1000 * U);
    let bot = v.bot(1000 * U);
    v.chain(&bot, &[(0, 100 * U)]);
    let before = books(&v, &victim, &bot);
    let live = e.ledger().sequence() + 100;
    for x in BAD {
        for to in [&victim, &bot, &v.id] {
            let ok = v.as_bot(&bot, &v.id, "transfer", (&bot, to, x).into_val(e));
            assert_eq!(ok, x == 0, "transfer {x}");
            // The bot is the spender, the victim gave no allowance.
            let ok = v.as_bot(
                &bot,
                &v.id,
                "transfer_from",
                (&bot, &victim, to, x).into_val(e),
            );
            assert_eq!(ok, x == 0, "transfer_from {x}");
        }
        let ok = v.as_bot(&bot, &v.id, "burn_from", (&bot, &victim, x).into_val(e));
        assert_eq!(ok, x == 0, "burn_from {x}");
        let ok = v.as_bot(&bot, &v.id, "approve", (&bot, &victim, x, live).into_val(e));
        assert_eq!(ok, x >= 0, "approve {x}");
        assert_eq!(books(&v, &victim, &bot), before);
    }
    // An allowance for the whole i128 range still cannot pass the balance.
    v.c().approve(&victim, &bot, &i128::MAX, &live);
    let too_much = v.c().balance(&victim) + 1;
    let calls: [(&str, Vec<Val>); 3] = [
        ("transfer_from", (&bot, &victim, &bot, too_much).into_val(e)),
        ("burn_from", (&bot, &victim, too_much).into_val(e)),
        ("redeem", (too_much, &bot, &victim, &bot).into_val(e)),
    ];
    for (f, args) in calls {
        assert!(!v.as_bot(&bot, &v.id, f, args));
    }
    assert_eq!(books(&v, &victim, &bot), before);
}

/// The bot names every system address as payer, owner, spender, and operator.
#[test]
fn nobody_else_can_be_named_as_the_payer_or_owner() {
    let v = config(0, false);
    let e = &v.t.env;
    let victim = v.user(2000 * U);
    v.deposit(&victim, 1000 * U);
    // Idle assets, and shares that sit in the vault itself.
    v.c().transfer(&victim, &v.id, &(100 * U * 1_000_000));
    let bot = v.bot(10 * U);
    let controller = v.t.controller_address();
    let pool = v.c().get_state().pool;
    let before = books(&v, &victim, &bot);
    let x = U;
    for named in [&victim, &v.id, &controller, &pool, &v.curator] {
        for operator in [named, &bot] {
            for (f, amount) in [
                ("deposit", x),
                ("mint", x * 1_000_000),
                ("withdraw", x),
                ("redeem", x * 1_000_000),
            ] {
                let args = (amount, &bot, named, operator).into_val(e);
                assert!(!v.as_bot(&bot, &v.id, f, args), "{f}");
            }
            let ok = v.as_bot(
                &bot,
                &v.id,
                "transfer_from",
                (operator, named, &bot, x).into_val(e),
            );
            assert!(!ok);
            let ok = v.as_bot(&bot, &v.id, "burn_from", (operator, named, x).into_val(e));
            assert!(!ok);
        }
        assert!(!v.as_bot(&bot, &v.id, "transfer", (named, &bot, x).into_val(e)));
        assert!(!v.as_bot(&bot, &v.id, "burn", (named, x).into_val(e)));
        let live = e.ledger().sequence() + 100;
        let ok = v.as_bot(&bot, &v.id, "approve", (named, &bot, x, live).into_val(e));
        assert!(!ok);
    }
    assert_eq!(books(&v, &victim, &bot), before);
}

/// Paying out to the vault, the pool, or the controller is a gift.
#[test]
fn a_system_address_as_receiver_only_hurts_the_caller() {
    let (v, victim, _) = two_hubs();
    let e = &v.t.env;
    let pool = v.c().get_state().pool;
    for receiver in [v.id.clone(), pool, v.t.controller_address()] {
        let bot = v.bot(100 * U);
        assert_eq!(v.chain(&bot, &[(0, 100 * U)]), 1);
        let value = v.value(&victim);
        let args = (50 * U, &receiver, &bot, &bot).into_val(e);
        v.as_bot(&bot, &v.id, "withdraw", args);
        let all = v.c().balance(&bot);
        v.chain(&bot, &[(3, all)]);
        assert!(v.balance(&bot) <= 100 * U);
        assert!(v.value(&victim) >= value - 2);
    }
}

#[test]
fn a_self_transfer_and_a_dust_approval_create_no_shares() {
    let v = vault();
    let bot = v.bot(100 * U);
    v.chain(&bot, &[(0, 100 * U)]);
    let shares = v.c().balance(&bot);
    assert_eq!(v.chain(&bot, &[(7, shares), (7, 1), (7, shares)]), 3);
    assert_eq!(v.c().balance(&bot), shares);
    assert_eq!(v.c().total_supply(), shares);
}

/// Role entrypoints with the bot, and with the role holder's address, as caller.
#[test]
fn a_stranger_gets_nothing_from_the_role_entrypoints() {
    let mut v = vault();
    v.list(1, 1000 * U);
    let e = v.t.env.clone();
    let bot = v.bot(U);
    let id = v
        .c()
        .submit_action(&v.curator, &Action::RaiseCap(hub(1), 2000 * U));
    let state = v.c().get_state();
    let none: Vec<Address> = Vec::new(&e);
    for who in [&bot, &v.curator, &v.owner, &v.guardian, &v.allocator] {
        let calls: std::vec::Vec<(&str, Vec<Val>)> = std::vec![
            ("reallocate", (who, v.leg(1, i128::MIN)).into_val(&e)),
            ("set_withdraw_queue", (who, vec![&e, hub(1)]).into_val(&e)),
            ("decrease_cap", (who, hub(1), 0i128).into_val(&e)),
            ("remove_market", (who, hub(1)).into_val(&e)),
            ("set_paused", (who, true, true).into_val(&e)),
            ("set_settings", (who, open_settings()).into_val(&e)),
            ("set_allocator", (who, &bot, true).into_val(&e)),
            ("set_whitelist", (who, &none, true).into_val(&e)),
            ("sweep_reward", (who, &v.usdc, &bot).into_val(&e)),
            ("submit_action", (who, Action::SetGate(None)).into_val(&e)),
            ("veto_action", (who, id).into_val(&e)),
            (
                "set_protocol_fee",
                (state.protocol_fee.clone(),).into_val(&e)
            ),
            ("set_protocol_admin", (&bot,).into_val(&e)),
            ("increase_timelock", (2 * DAY,).into_val(&e)),
            ("set_curator", (&bot,).into_val(&e)),
            ("propose_owner", (&bot,).into_val(&e)),
            ("accept_owner", ().into_val(&e)),
            ("execute_action", (id,).into_val(&e)),
            ("execute_action", (0u64,).into_val(&e)),
            ("execute_action", (u64::MAX,).into_val(&e)),
        ];
        for (f, args) in calls {
            assert!(!v.as_bot(&bot, &v.id, f, args), "{f}");
        }
    }
    assert_eq!(v.c().get_state(), state);
}

/// Curator arguments: the vault's own assets, shares, and account NFT.
#[test]
fn a_curator_cannot_sweep_the_assets_the_shares_or_the_account_nft() {
    let (v, _, _) = two_hubs();
    v.donate(5 * U);
    let to = Address::generate(&v.t.env);
    assert_eq!(v.nft_count(), 1);
    for token in [
        v.usdc.clone(),
        v.id.clone(),
        v.t.position_nft.clone(),
        v.c().get_state().pool,
        v.t.controller_address(),
    ] {
        assert!(v.c().try_sweep_reward(&v.curator, &token, &to).is_err());
    }
    assert_eq!(v.nft_count(), 1);
}

#[test]
fn hostile_allocations_and_caps_are_refused() {
    let (v, _, second) = two_hubs();
    v.donate(100 * U);
    let c = v.c();
    let total = c.total_assets();
    let a = |hub_id, delta| v.leg(hub_id, delta).get_unchecked(0);
    let e = &v.t.env;
    for legs in [
        vec![e, a(1, i128::MAX)],
        vec![e, a(1, 1 << 125)],
        vec![e, a(99, 1)],
        vec![e, a(99, i128::MIN)],
        // Each leg fits the idle balance, both together do not.
        vec![e, a(1, 60 * U), a(1, 60 * U)],
        // The second full withdrawal finds no position.
        vec![e, a(1, i128::MIN), a(1, i128::MIN)],
    ] {
        assert!(c.try_reallocate(&v.allocator, &legs).is_err());
        assert_eq!(c.total_assets(), total);
    }
    c.reallocate(&v.allocator, &vec![e, a(1, 0), a(99, 0)]);
    for order in [
        vec![e],
        vec![e, hub(1), hub(1)],
        vec![e, hub(1), hub(99)],
        vec![e, hub(1), hub(second), hub(1)],
    ] {
        assert!(c.try_set_withdraw_queue(&v.allocator, &order).is_err());
    }
    for cap in [i128::MIN, -1, 1_000_000 * U + 1, i128::MAX] {
        assert!(c.try_decrease_cap(&v.guardian, &hub(1), &cap).is_err());
    }
    for cap in [i128::MIN, -1, 0, 1_000_000 * U] {
        let action = Action::RaiseCap(hub(1), cap);
        assert!(c.try_submit_action(&v.curator, &action).is_err());
    }
    assert_eq!(c.total_assets(), total);
}
