use common::types::{HubAssetKey, PoolKey, PoolStateRaw};
use soroban_sdk::testutils::{MockAuth, MockAuthInvoke};
use soroban_sdk::{vec, IntoVal, Vec};
use test_harness::BOB;
use vault_interface::MarketId;
use xoxno_vault::{Action, Allocation, VaultError};

use crate::helpers::{assert_vault_error, hub, two_hubs, vault, DAY, U};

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
fn auto_supply_moves_the_excess_and_never_blocks_a_deposit() {
    let mut v = vault();
    v.list(1, 150 * U);
    v.settings(|s| {
        s.auto_supply_enabled = true;
        s.min_idle_reserve = 10 * U;
        s.auto_supply_threshold = 20 * U;
    });
    let user = v.user(1000 * U);
    v.deposit(&user, 15 * U);
    assert_eq!(v.balance(&v.id), 15 * U);
    v.deposit(&user, 85 * U);
    assert_eq!(v.balance(&v.id), 10 * U);
    // The market takes only what its cap allows.
    v.deposit(&user, 100 * U);
    assert!(v.balance(&v.id) >= 50 * U);

    v.t.set_spoke_asset_flags("USDC", false, true, false);
    let c = v.c();
    c.withdraw(&(20 * U), &user, &user, &user);
    v.deposit(&user, 100 * U);
    assert!(c.total_assets() >= 280 * U - 3);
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
        let user = v.user(4000 * U);
        v.deposit(&user, 4000 * U);
        v.t.supply(BOB, "ETH", 1000.0);
        let account = v.t.account_id(BOB);
        for (i, id) in hubs.into_iter().enumerate() {
            v.list(id, 1_000_000 * U);
            v.allocate(id, 1000 * U);
            let amount = 500.0 + 60.0 * i as f64;
            v.t.borrow_on_hub(id, BOB, account, "USDC", amount);
        }
        v.t.advance_time(step * 3_607);
        assert!(v.redeem_all(&user) > 4000 * U);
        assert_eq!(v.c().total_supply(), 0);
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
fn a_new_account_opens_after_the_last_position_closes() {
    let (v, holder, second) = two_hubs();
    v.redeem_all(&holder);
    assert!(v.c().get_state().accounts.is_empty());
    let user = v.user(100 * U);
    v.deposit(&user, 100 * U);
    v.allocate(second, 100 * U);
    assert_eq!(v.c().get_state().accounts.len(), 1);
    v.redeem_all(&user);
}

#[test]
fn an_allocator_stays_within_caps_and_the_idle_reserve() {
    let mut v = vault();
    v.list(1, 500 * U);
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    v.settings(|s| s.min_idle_reserve = 600 * U);
    let c = v.c();

    let above = c.try_reallocate(&v.allocator, &v.leg(1, 501 * U));
    assert_vault_error(above, VaultError::SupplyCapExceeded);
    let reserve = c.try_reallocate(&v.allocator, &v.leg(1, 401 * U));
    assert_vault_error(reserve, VaultError::MinIdleReserveBreached);
    let unlisted = c.try_reallocate(&v.allocator, &v.leg(9, U));
    assert_vault_error(unlisted, VaultError::MarketNotFound);
    v.allocate(1, 400 * U);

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
    let user = v.user(100 * U);
    v.deposit(&user, 100 * U);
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
    v.t.set_spoke_asset_paused("USDC", true);
    let result = v.c().try_reallocate(&v.allocator, &v.leg(1, -U));
    assert_vault_error(result, VaultError::MarketRejected);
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

#[test]
fn spokes_of_one_hub_share_its_liquidity() {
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
    let user = v.user(2000 * U);
    v.deposit(&user, 2000 * U);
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
fn an_exit_accrues_the_market_when_the_estimate_finds_no_room() {
    let mut v = vault();
    v.list(1, 1_000_000 * U);
    let user = v.user(1000 * U);
    v.deposit(&user, 1000 * U);
    v.allocate(1, 1000 * U);
    // Pending protocol revenue is all that keeps the market below its ceiling.
    v.borrow_usdc(1874.0);
    v.t.advance_time(30 * DAY);
    assert_eq!(v.c().max_withdraw(&user), 0);
    v.c().withdraw(&1000, &user, &user, &user);
}
