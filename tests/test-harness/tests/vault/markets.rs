use common::types::{HubAssetKey, PoolKey, PoolStateRaw};
use soroban_sdk::testutils::{MockAuth, MockAuthInvoke};
use soroban_sdk::{vec, IntoVal, Vec};
use test_harness::{eth_preset, usdc_preset, LendingTest, BOB};
use vault_interface::MarketId;
use xoxno_vault::{Action, Allocation, VaultError};

use crate::helpers::{assert_vault_error, hub, two_hubs, vault, vault_on, Fixture, DAY, U};

mod nft;

#[test]
fn a_withdrawal_skips_a_market_at_its_utilization_ceiling() {
    let (mut v, holder, _) = two_hubs();
    v.borrow_usdc(1800.0);
    let before = v.balance(&holder);
    v.c().withdraw(&(1000 * U), &holder, &holder, &holder);
    assert_eq!(v.balance(&holder) - before, 1000 * U);
}

#[test]
fn a_withdrawal_that_no_market_can_pay_fails() {
    let (mut v, holder, _) = two_hubs();
    v.borrow_usdc(1800.0);
    let result = v.c().try_withdraw(&(1900 * U), &holder, &holder, &holder);
    assert_vault_error(result, VaultError::InsufficientLiquidity);
}

#[test]
fn a_withdrawal_skips_a_paused_listing() {
    let (v, holder, _) = two_hubs();
    v.t.set_spoke_asset_paused("USDC", true);
    v.c().withdraw(&(900 * U), &holder, &holder, &holder);
    assert_eq!(v.balance(&holder), 900 * U);
}

#[test]
fn a_sole_holder_can_always_exit_in_full() {
    // Interest makes every market value fractional.
    for step in 1..=12 {
        let mut v = vault();
        let hubs = [
            1,
            v.open_hub(1000.0),
            v.open_hub(1000.0),
            v.open_hub(1000.0),
        ];
        let user = v.depositor(4000 * U);
        v.t.supply(BOB, "ETH", 1000.0);
        let account = v.t.account_id(BOB);
        for (i, id) in hubs.into_iter().enumerate() {
            v.list(id, 1_000_000 * U);
            v.allocate(id, 1000 * U);
            let amount = 500.0 + 60.0 * i as f64;
            v.t.borrow_on_hub(id, BOB, account, "USDC", amount);
        }
        v.t.advance_time(step * 3_607);
        let account = v.c().get_state().accounts.get_unchecked(1);
        assert_eq!(v.nft_owner(account), Some(v.id.clone()));
        assert!(v.redeem_all(&user) > 4000 * U);
        assert_eq!(v.c().total_supply(), 0);
        // Every market but the last closes fully. The last can keep the few
        // units that belong to the virtual shares.
        let (left, _) = v.t.ctrl_client().get_account_positions(&account);
        assert!(left.len() <= 1, "step {step}: {}", left.len());
        for (key, _) in left.iter() {
            assert!(v.c().total_assets() < 10);
            v.allocate(key.hub_id, i128::MIN);
        }
        assert!(v.c().get_state().accounts.is_empty());
        assert_eq!(v.nft_owner(account), None);
    }
}

#[test]
fn a_funded_market_cannot_leave_the_books() {
    let (v, holder, _) = two_hubs();
    let c = v.c();
    let total = c.total_assets();
    let error = VaultError::MarketNotEmpty;
    assert_vault_error(c.try_remove_market(&v.curator, &hub(1)), error);
    c.decrease_cap(&v.guardian, &hub(1), &0);
    assert_vault_error(c.try_remove_market(&v.curator, &hub(1)), error);
    assert_eq!(c.total_assets(), total);

    // The controller closes the position when it withdraws the full amount.
    v.allocate(1, i128::MIN);
    c.remove_market(&v.curator, &hub(1));
    assert_eq!(c.get_state().markets.len(), 1);
    v.redeem_all(&holder);
    assert!(c.get_state().accounts.is_empty());
}

#[test]
fn delisting_waits_for_a_fractional_position_to_close() {
    let mut v = vault();
    v.list(1, 1000 * U);
    v.depositor(1000 * U);
    v.allocate(1, 1000 * U);
    v.borrow_usdc(500.0);
    let c = v.c();
    let account = c.get_state().accounts.get_unchecked(1);
    let key = HubAssetKey {
        hub_id: 1,
        asset: v.usdc.clone(),
    };
    // Wait until the controller's half-up value exceeds the vault's floor.
    // Withdrawing the floor then leaves a positive fraction of an asset unit.
    for _ in 0..32 {
        v.t.advance_time(3607);
        if v.t.ctrl_client().get_collateral_amount(&account, &key) > c.total_assets() {
            break;
        }
    }
    let ctrl = v.t.ctrl_client();
    let payout = c.total_assets();
    assert_eq!(ctrl.get_collateral_amount(&account, &key), payout + 1);
    c.decrease_cap(&v.guardian, &hub(1), &0);
    v.allocate(1, -payout);
    assert_eq!(v.balance(&v.id), c.total_assets());
    let (supplies, _) = ctrl.get_account_positions(&account);
    assert!(supplies.get_unchecked(key).scaled_amount > 0);
    assert_vault_error(
        c.try_remove_market(&v.curator, &hub(1)),
        VaultError::MarketNotEmpty,
    );
    assert_eq!(c.get_state().accounts.get(1), Some(account));
    assert_eq!(v.nft_owner(account), Some(v.id.clone()));

    v.allocate(1, i128::MIN);
    assert!(!ctrl.account_exists(&account));
    assert_eq!(v.nft_owner(account), None);
    assert!(c.get_state().accounts.is_empty());
    c.remove_market(&v.curator, &hub(1));
    assert_eq!(c.total_assets(), payout);
}

#[test]
fn the_account_nft_follows_the_positions() {
    let (v, holder, second) = two_hubs();
    let account = |v: &Fixture| v.c().get_state().accounts.get(1);
    let first = account(&v).unwrap();
    assert_eq!(v.nft_owner(first), Some(v.id.clone()));
    assert_eq!(v.nft_count(), 1);

    // Two hubs of one spoke share the account. Closing one keeps it.
    v.allocate(1, i128::MIN);
    v.c().decrease_cap(&v.guardian, &hub(1), &0);
    v.c().remove_market(&v.curator, &hub(1));
    assert!(v.t.ctrl_client().account_exists(&first));
    assert_eq!(account(&v), Some(first));
    assert_eq!(v.nft_owner(first), Some(v.id.clone()));

    v.redeem_all(&holder);
    assert_eq!(account(&v), None);
    assert_eq!(v.nft_owner(first), None);
    assert_eq!(v.nft_count(), 0);

    let user = v.depositor(100 * U);
    v.allocate(second, 100 * U);
    let next = account(&v).unwrap();
    assert_ne!(next, first);
    assert_eq!(v.nft_owner(next), Some(v.id.clone()));
    v.redeem_all(&user);
    assert_eq!(v.nft_count(), 0);
}

#[test]
fn an_allocator_stays_within_caps_and_the_idle_reserve() {
    let mut v = vault();
    v.list(1, 500 * U);
    v.depositor(1000 * U);
    v.settings(|s| s.min_idle_reserve = 600 * U);
    let c = v.c();

    let above = c.try_reallocate(&v.allocator, &v.leg(1, 501 * U));
    assert_vault_error(above, VaultError::SupplyCapExceeded);
    let reserve = c.try_reallocate(&v.allocator, &v.leg(1, 401 * U));
    assert_vault_error(reserve, VaultError::MinIdleReserveBreached);
    let unlisted = c.try_reallocate(&v.allocator, &v.leg(9, U));
    assert_vault_error(unlisted, VaultError::MarketNotFound);
    v.allocate(1, 400 * U);
    // The cap counts what the market already holds.
    let above = c.try_reallocate(&v.allocator, &v.leg(1, 101 * U));
    assert_vault_error(above, VaultError::SupplyCapExceeded);
    v.allocate(1, 0);

    // A withdrawal to idle works below the reserve.
    v.settings(|s| s.min_idle_reserve = 900 * U);
    v.allocate(1, -10 * U);
}

#[test]
fn a_rebalance_withdraws_before_it_supplies() {
    let (v, _, second) = two_hubs();
    let legs = vec![
        &v.t.env,
        Allocation {
            market: hub(second),
            delta: 300 * U,
        },
        Allocation {
            market: hub(1),
            delta: -300 * U,
        },
    ];
    v.c().reallocate(&v.allocator, &legs);
    let total = v.c().total_assets();
    assert!((total - 2000 * U).abs() <= 4, "{total}");
}

#[test]
fn the_vault_authorizes_the_pool_transfer_itself() {
    let mut v = vault();
    v.list(1, 1000 * U);
    v.depositor(100 * U);
    let legs = v.leg(1, 100 * U);
    // Only the allocator signs. Mocked authorization would hide a missing
    // `authorize_as_current_contract`.
    v.c()
        .mock_auths(&[MockAuth {
            address: &v.allocator,
            invoke: &MockAuthInvoke {
                contract: &v.id,
                fn_name: "reallocate",
                args: (v.allocator.clone(), legs.clone()).into_val(&v.t.env),
                sub_invokes: &[],
            },
        }])
        .reallocate(&v.allocator, &legs);
    assert_eq!(v.balance(&v.id), 0);
}

#[test]
fn a_controller_rejection_has_its_own_error() {
    let (v, _, _) = two_hubs();
    let accounts = v.c().get_state().accounts;
    v.t.set_spoke_asset_paused("USDC", true);
    let result = v.c().try_reallocate(&v.allocator, &v.leg(1, -U));
    assert_vault_error(result, VaultError::MarketRejected);
    assert_eq!(v.c().get_state().accounts, accounts);
    assert_eq!(v.nft_owner(accounts.get_unchecked(1)), Some(v.id.clone()));
}

#[test]
fn a_full_exit_from_five_markets_fits_one_transaction() {
    let mut v = vault();
    v.t.set_position_limits(5, 4);
    let user = v.user(5000 * U);
    v.deposit(&user, 1000 * U);
    for i in 0..5 {
        let id = if i == 0 { 1 } else { v.open_hub(1000.0) };
        v.list(id, 1000 * U);
        v.allocate(id, 100 * U);
    }
    let shares = v.c().balance(&user);
    v.c().redeem(&shares, &user, &user, &user);
    // The vault and controller run natively here, so the instruction count is
    // a lower bound. The entry and event counts are exact.
    let used = v.t.env.cost_estimate().resources();
    assert!(used.instructions < 50_000_000, "{used:?}");
    assert!(used.write_entries <= 40, "{used:?}");
    assert!(used.contract_events_size_bytes < 8_192, "{used:?}");
}

#[test]
fn the_withdraw_queue_must_hold_every_market_once() {
    let (v, _, second) = two_hubs();
    let e = &v.t.env;
    let c = v.c();
    c.set_withdraw_queue(&v.allocator, &vec![e, hub(second), hub(1)]);
    assert_eq!(c.get_state().markets.get_unchecked(0).id, hub(second));
    let duplicate = vec![e, hub(1), hub(1)];
    assert!(c.try_set_withdraw_queue(&v.allocator, &duplicate).is_err());
    let short = c.try_set_withdraw_queue(&v.allocator, &Vec::new(e));
    assert_vault_error(short, VaultError::InvalidQueue);
}

#[test]
fn a_backing_shortfall_blocks_entry_but_not_exit() {
    let (v, holder, _) = two_hubs();
    let key = PoolKey::State(HubAssetKey {
        hub_id: 1,
        asset: v.usdc.clone(),
    });
    let pool = v.c().get_state().pool;
    v.t.env.as_contract(&pool, || {
        let store = v.t.env.storage().persistent();
        let mut state: PoolStateRaw = store.get(&key).unwrap();
        state.cash -= U;
        store.set(&key, &state);
    });
    let user = v.user(U);
    let blocked = v.c().try_deposit(&U, &user, &user, &user);
    assert_vault_error(blocked, VaultError::MarketNotBacked);
    assert_eq!(v.c().max_deposit(&user), 0);
    v.c().withdraw(&(100 * U), &holder, &holder, &holder);
}

fn two_spokes() -> (Fixture, MarketId) {
    let mut v = vault();
    let second = v.t.ctrl_client().add_spoke();
    v.t.add_asset_to_spoke("USDC", second, true, true, 7500, 8000, 500);
    let market = MarketId {
        hub_id: 1,
        spoke_id: second,
    };
    v.list(1, 1_000_000 * U);
    let curator = v.curator.clone();
    v.run(&curator, Action::RaiseCap(market.clone(), 1_000_000 * U));
    (v, market)
}

#[test]
fn an_empty_spoke_cannot_hide_a_funded_spoke_on_the_same_hub() {
    let (v, market) = two_spokes();
    let user = v.depositor(1000 * U);
    let e = &v.t.env;
    let leg = Allocation {
        market: market.clone(),
        delta: 1000 * U,
    };
    let c = v.c();
    c.reallocate(&v.allocator, &vec![e, leg]);
    let shares = c.balance(&user);
    let payout = c.preview_redeem(&shares);
    assert!(payout > 0);
    for order in [vec![e, hub(1), market.clone()], vec![e, market, hub(1)]] {
        c.set_withdraw_queue(&v.allocator, &order);
        assert_eq!(c.max_withdraw(&user), payout);
        assert_eq!(c.max_redeem(&user), shares);
    }
    assert_eq!(v.redeem_all(&user), payout);
}

#[test]
fn spokes_of_one_hub_share_its_liquidity() {
    let (mut v, market) = two_spokes();
    let user = v.depositor(2000 * U);
    v.allocate(1, 1000 * U);
    let leg = Allocation {
        market,
        delta: 1000 * U,
    };
    v.c().reallocate(&v.allocator, &vec![&v.t.env, leg]);
    v.borrow_usdc(2200.0);
    let max = v.c().max_withdraw(&user);
    assert!(max > 0 && max <= 800 * U, "{max}");
    v.c().withdraw(&max, &user, &user, &user);
}

#[test]
fn max_withdraw_leaves_out_a_paused_listing() {
    let (v, holder, _) = two_hubs();
    v.t.set_spoke_asset_paused("USDC", true);
    let max = v.c().max_withdraw(&holder);
    assert!(max <= 1000 * U);
    v.c().withdraw(&max, &holder, &holder, &holder);
}

#[test]
fn an_exit_takes_a_part_from_every_constrained_market() {
    let (mut v, holder, second) = two_hubs();
    v.borrow_usdc(1800.0);
    let account = v.t.account_id(BOB);
    v.t.borrow_on_hub(second, BOB, account, "USDC", 1800.0);
    let max = v.c().max_withdraw(&holder);
    assert!(max > 200 * U && max < 220 * U, "{max}");
    v.c().withdraw(&max, &holder, &holder, &holder);
}

#[test]
fn missing_hubs_are_rejected_and_empty_listings_do_not_change_apr() {
    let mut v = vault();
    v.list(1, 1_000_000 * U);
    let user = v.depositor(1000 * U);
    v.allocate(1, 1000 * U);
    let missing = v.t.create_hub();
    let missing_action = Action::RaiseCap(hub(missing), U);
    assert_vault_error(
        v.c().try_submit_action(&v.curator, &missing_action),
        VaultError::MarketRejected,
    );
    let action = Action::RaiseCap(hub(v.open_hub(0.0)), U);
    let id = v.c().submit_action(&v.curator, &action);
    v.t.advance_time(DAY);
    v.borrow_usdc(1874.0);
    let c = v.c();
    let before = c.get_apr();
    assert!(before.before_fees > 0);
    c.execute_action(&id);
    assert_eq!(c.get_apr(), before);
    v.t.advance_time(30 * DAY);
    assert_eq!(v.c().max_withdraw(&user), 0);
    v.c().withdraw(&1000, &user, &user, &user);
    assert_eq!(v.balance(&user), 1000);
}

#[test]
fn an_exit_accrues_the_market_when_the_estimate_finds_no_room() {
    let mut v = vault();
    v.list(1, 1_000_000 * U);
    let user = v.depositor(1000 * U);
    v.allocate(1, 1000 * U);
    // Pending protocol revenue is all that keeps the market below its ceiling.
    v.borrow_usdc(1874.0);
    v.t.advance_time(30 * DAY);
    assert_eq!(v.c().max_withdraw(&user), 0);
    v.c().withdraw(&1000, &user, &user, &user);
}

#[test]
fn an_exit_pulls_only_what_it_pays() {
    let (v, holder, _) = two_hubs();
    v.donate(30 * U);
    v.c().withdraw(&(100 * U), &holder, &holder, &holder);
    assert_eq!(v.balance(&v.id), 0);
}

#[test]
fn the_only_supplier_of_an_idle_market_can_leave_it() {
    let mut v = vault();
    let empty = v.open_hub(0.0);
    v.list(empty, 1000 * U);
    let user = v.depositor(100 * U);
    v.allocate(empty, 100 * U);
    assert_eq!(v.c().max_withdraw(&user), v.value(&user));
    assert!(v.redeem_all(&user) >= 100 * U - 1);
}

#[test]
fn a_market_without_a_utilization_limit_pays_all_its_cash() {
    let t = LendingTest::new()
        .with_market(usdc_preset())
        .with_market(eth_preset())
        .with_market_liquidity("USDC", 1000.0)
        .with_max_utilization_disabled_all_markets()
        .build();
    let mut v = vault_on(t, |_, _| {});
    v.list(1, 10_000 * U);
    let user = v.depositor(1000 * U);
    v.allocate(1, 1000 * U);
    v.borrow_usdc(1900.0);
    let pool = v.c().get_state().pool;
    let cash = v.balance(&pool);
    assert_eq!(cash, 100 * U);
    assert_eq!(v.c().max_withdraw(&user), cash);
    v.c().withdraw(&cash, &user, &user, &user);
}

#[test]
fn the_reported_maximum_always_executes_under_a_utilization_limit() {
    let mut v = vault();
    v.list(1, 1_000_000 * U);
    let user = v.depositor(1000 * U);
    v.allocate(1, 1000 * U);
    v.borrow_usdc(1300.0);
    for step in 0..40u64 {
        v.t.advance_time(3_601 + step * 977);
        v.t.borrow(BOB, "USDC", 1.0 + step as f64 / 7.0);
        let max = v.c().max_withdraw(&user);
        assert!(max > 0, "step {step}");
        v.c().withdraw(&max, &user, &user, &user);
        // Opens room again for the next step.
        let back = v.balance(&user);
        v.deposit(&user, back);
        v.allocate(1, back);
    }
}

proptest::proptest! {
    #![proptest_config(crate::vault_cases::config(24))]
    #[test]
    fn split_allocations_respect_the_tighter_cap_and_idle_floor(
        assets in U..=1000 * U,
        absolute in 1_i128..=1000 * U,
        bps in 0_u32..=10_000,
        idle_bps in 0_i128..=10_000,
    ) {
        let mut v = vault();
        v.list(1, absolute);
        let c = v.c();
        if bps < 10_000 {
            c.decrease_cap_bps(&v.guardian, &hub(1), &bps);
        }
        let idle = assets * idle_bps / 10_000;
        v.settings(|s| s.min_idle_reserve = idle);
        let holder = v.depositor(assets);
        let cap = absolute.min(assets * i128::from(bps) / 10_000);
        let allowed = cap.min(assets - idle);
        let split = |total: i128| {
            let mut legs = v.leg(1, total / 2);
            legs.push_back(Allocation { market: hub(1), delta: total - total / 2 });
            legs
        };
        // If the second leg exceeds the budget, the first must roll back too.
        if allowed < assets {
            let error = if cap == allowed {
                VaultError::SupplyCapExceeded
            } else {
                VaultError::MinIdleReserveBreached
            };
            assert_vault_error(c.try_reallocate(&v.allocator, &split(allowed + 1)), error);
            assert_eq!(v.balance(&v.id), assets);
            assert_eq!(v.nft_count(), 0);
        }
        c.reallocate(&v.allocator, &split(allowed));
        assert_eq!(v.balance(&v.id), assets - allowed);
        assert_eq!(c.total_assets(), assets);
        assert_eq!(v.redeem_all(&holder), assets);
        assert_eq!(v.nft_count(), 0);
    }
}
