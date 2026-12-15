use common::types::{HubAssetKey, PoolKey, PoolStateRaw};
use controller::types::{AccountPositionRaw, ControllerKey, DebtPositionRaw};
use soroban_sdk::testutils::Address as _;
use soroban_sdk::xdr::ScVal;
use soroban_sdk::{token, Address, Bytes, Env, IntoVal, Map, TryFromVal, Val};
use test_harness::helpers::{hub_asset, HARNESS_HUB};
use test_harness::wasm::read_wasm_artifact;
use test_harness::LendingTest;

#[test]
fn production_storage_wire_shape_matches_lean_codecs() {
    let env = Env::default();
    let asset = Address::generate(&env);
    let hub_asset = HubAssetKey {
        hub_id: 3,
        asset: asset.clone(),
    };
    let scval = |value: Val| ScVal::try_from_val(&env, &value).unwrap();
    let vec_items = |value: ScVal| match value {
        ScVal::Vec(Some(items)) => items.0.to_vec(),
        other => panic!("expected vector, got {other:?}"),
    };
    let map_fields = |value: ScVal| match value {
        ScVal::Map(Some(entries)) => entries
            .0
            .iter()
            .map(|entry| match &entry.key {
                ScVal::Symbol(name) => name.0.to_string(),
                other => panic!("expected symbol field, got {other:?}"),
            })
            .collect::<Vec<_>>(),
        other => panic!("expected map, got {other:?}"),
    };

    let supply_key: Val = ControllerKey::SupplyPositions(7).into_val(&env);
    let supply_key = vec_items(scval(supply_key));
    assert!(
        matches!(&supply_key[0], ScVal::Symbol(name) if name.0.to_string() == "SupplyPositions")
    );
    assert_eq!(supply_key[1], ScVal::U64(7));

    let debt_key: Val = ControllerKey::BorrowPositions(7).into_val(&env);
    let debt_key = vec_items(scval(debt_key));
    assert!(matches!(&debt_key[0], ScVal::Symbol(name) if name.0.to_string() == "BorrowPositions"));
    assert_eq!(debt_key[1], ScVal::U64(7));

    let state_key: Val = PoolKey::State(hub_asset.clone()).into_val(&env);
    let state_key = vec_items(scval(state_key));
    assert!(matches!(&state_key[0], ScVal::Symbol(name) if name.0.to_string() == "State"));
    assert_eq!(map_fields(state_key[1].clone()), ["asset", "hub_id"]);

    let position_key: Val = hub_asset.into_val(&env);
    let position_key = scval(position_key);
    assert_eq!(map_fields(position_key.clone()), ["asset", "hub_id"]);
    let ScVal::Map(Some(position_fields)) = position_key else {
        unreachable!()
    };
    assert_eq!(position_fields.0[0].val, ScVal::from(&asset));
    assert_eq!(position_fields.0[1].val, ScVal::U32(3));

    let supply_position = AccountPositionRaw {
        scaled_amount: 11,
        liquidation_threshold: 12,
        liquidation_bonus: 13,
        loan_to_value: 14,
        liquidation_fees: 15,
    };
    let value: Val = supply_position.into_val(&env);
    assert_eq!(
        map_fields(scval(value)),
        [
            "liquidation_bonus",
            "liquidation_fees",
            "liquidation_threshold",
            "loan_to_value",
            "scaled_amount",
        ]
    );

    let debt_position = DebtPositionRaw { scaled_amount: 17 };
    let value: Val = debt_position.into_val(&env);
    assert_eq!(map_fields(scval(value)), ["scaled_amount"]);

    let pool_state = PoolStateRaw {
        supplied: 21,
        borrowed: 22,
        revenue: 23,
        borrow_index: 24,
        supply_index: 25,
        last_timestamp: 26,
        cash: 27,
    };
    let value: Val = pool_state.into_val(&env);
    assert_eq!(
        map_fields(scval(value)),
        [
            "borrow_index",
            "borrowed",
            "cash",
            "last_timestamp",
            "revenue",
            "supplied",
            "supply_index",
        ]
    );
}

#[test]
fn consecutive_same_market_settlements_use_committed_positions_and_totals() {
    const ALICE: &str = "alice";
    const UNIT: i128 = 10_000_000;
    const SHARES_PER_UNIT: i128 = 100_000_000_000_000_000_000;

    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(ALICE, "USDC", 100_000.0);
    t.supply(ALICE, "ETH", 20.0);
    t.borrow(ALICE, "USDC", 30_000.0);

    let account = t.resolve_account_id(ALICE);
    let market = t.resolve_market("USDC");
    let key = hub_asset(market.asset.clone());
    let owner = t.get_account_owner(account);
    let token = token::Client::new(&t.env, &market.asset);
    let positions = || t.ctrl_client().get_account_positions(&account);
    let stored_positions = || {
        t.env.as_contract(&t.controller, || {
            let storage = t.env.storage().persistent();
            (
                storage
                    .get::<_, Map<HubAssetKey, AccountPositionRaw>>(
                        &ControllerKey::SupplyPositions(account),
                    )
                    .unwrap(),
                storage.get::<_, Map<HubAssetKey, DebtPositionRaw>>(
                    &ControllerKey::BorrowPositions(account),
                ),
            )
        })
    };
    let pool_state = || t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let balances = || {
        (
            token.balance(&owner),
            token.balance(&market.pool),
            token.balance(&t.controller),
        )
    };
    let (initial_supply, initial_debt) = positions();
    let initial_supply = initial_supply.get(key.clone()).unwrap().scaled_amount;
    let initial_debt = initial_debt.get(key.clone()).unwrap().scaled_amount;
    let initial_pool = pool_state();
    let initial_balances = balances();
    let swap = Bytes::new(&t.env);

    t.ctrl_client().repay_debt_with_collateral(
        &owner,
        &account,
        &key,
        &(10_000 * UNIT),
        &key,
        &swap,
        &false,
    );

    let (supply, debt) = positions();
    let supply = supply.get(key.clone()).unwrap().scaled_amount;
    let debt = debt.get(key.clone()).unwrap().scaled_amount;
    let pool = pool_state();
    let (stored_supply, stored_debt) = stored_positions();
    assert_eq!(
        stored_supply.get(key.clone()).unwrap().scaled_amount,
        supply
    );
    assert_eq!(
        stored_debt.unwrap().get(key.clone()).unwrap().scaled_amount,
        debt
    );
    let first_burn = 10_000 * UNIT * SHARES_PER_UNIT;
    assert_eq!(initial_supply - supply, first_burn);
    assert_eq!(initial_debt - debt, first_burn);
    assert_eq!(initial_pool.supplied - pool.supplied, first_burn);
    assert_eq!(initial_pool.borrowed - pool.borrowed, first_burn);
    assert_eq!(balances(), initial_balances);

    // This exceeds the committed residual debt but is smaller than the original debt.
    t.ctrl_client().repay_debt_with_collateral(
        &owner,
        &account,
        &key,
        &(25_000 * UNIT),
        &key,
        &swap,
        &false,
    );

    let (final_supply, final_debt) = positions();
    assert!(final_debt.is_empty());
    let final_supply = final_supply.get(key.clone()).unwrap().scaled_amount;
    let final_pool = pool_state();
    let (stored_supply, stored_debt) = stored_positions();
    assert_eq!(stored_supply.get(key).unwrap().scaled_amount, final_supply);
    assert!(stored_debt.is_none());
    assert_eq!(supply - final_supply, debt);
    assert_eq!(pool.supplied - final_pool.supplied, debt);
    assert_eq!(pool.borrowed - final_pool.borrowed, debt);
    assert_eq!(initial_pool.supplied - final_pool.supplied, initial_debt);
    assert_eq!(initial_pool.borrowed - final_pool.borrowed, initial_debt);
    assert_eq!(final_pool.cash, initial_pool.cash);
    assert_eq!(final_pool.revenue, initial_pool.revenue);
    assert_eq!(balances(), initial_balances);
}

#[test]
fn ordinary_repay_between_same_market_settlements_uses_both_committed_debt_burns() {
    const UNIT: i128 = 10_000_000;
    const SHARES_PER_UNIT: i128 = 100_000_000_000_000_000_000;

    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply("alice", "USDC", 100_000.0);
    t.supply("alice", "ETH", 20.0);
    t.borrow("alice", "USDC", 30_000.0);

    let account = t.resolve_account_id("alice");
    let owner = t.get_account_owner(account);
    let market = t.resolve_market("USDC");
    let pool = market.pool.clone();
    let asset = market.asset.clone();
    let key = hub_asset(asset.clone());
    let token = token::Client::new(&t.env, &asset);
    let state = |t: &LendingTest| t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let shares = |t: &LendingTest| {
        let (supply, debt) = t.ctrl_client().get_account_positions(&account);
        (
            supply.get(key.clone()).unwrap().scaled_amount,
            debt.get(key.clone()).map_or(0, |p| p.scaled_amount),
        )
    };
    let stored_shares = |t: &LendingTest| {
        t.env.as_contract(&t.controller, || {
            let storage = t.env.storage().persistent();
            let supply = storage
                .get::<_, Map<HubAssetKey, AccountPositionRaw>>(&ControllerKey::SupplyPositions(
                    account,
                ))
                .unwrap()
                .get(key.clone())
                .unwrap()
                .scaled_amount;
            let debt = storage
                .get::<_, Map<HubAssetKey, DebtPositionRaw>>(&ControllerKey::BorrowPositions(
                    account,
                ))
                .and_then(|positions| positions.get(key.clone()))
                .map_or(0, |p| p.scaled_amount);
            (supply, debt)
        })
    };
    let before = state(&t);
    let before_shares = shares(&t);
    let before_balance = token.balance(&pool);
    let swap = Bytes::new(&t.env);

    t.ctrl_client().repay_debt_with_collateral(
        &owner,
        &account,
        &key,
        &(10_000 * UNIT),
        &key,
        &swap,
        &false,
    );
    let after_settle = state(&t);
    let after_settle_shares = shares(&t);
    let first_burn = 10_000 * UNIT * SHARES_PER_UNIT;
    assert_eq!(before_shares.0 - after_settle_shares.0, first_burn);
    assert_eq!(before_shares.1 - after_settle_shares.1, first_burn);
    assert_eq!(before.supplied - after_settle.supplied, first_burn);
    assert_eq!(before.borrowed - after_settle.borrowed, first_burn);
    assert_eq!(after_settle.cash, before.cash);
    assert_eq!(token.balance(&pool), before_balance);
    assert_eq!(stored_shares(&t), after_settle_shares);

    t.repay("alice", "USDC", 5_000.0);
    let after_repay = state(&t);
    let after_repay_shares = shares(&t);
    let repay_burn = 5_000 * UNIT * SHARES_PER_UNIT;
    assert_eq!(after_repay_shares.0, after_settle_shares.0);
    assert_eq!(after_settle_shares.1 - after_repay_shares.1, repay_burn);
    assert_eq!(after_repay.supplied, after_settle.supplied);
    assert_eq!(after_settle.borrowed - after_repay.borrowed, repay_burn);
    assert_eq!(after_repay.cash - after_settle.cash, 5_000 * UNIT);
    assert_eq!(token.balance(&pool) - before_balance, 5_000 * UNIT);
    assert_eq!(stored_shares(&t), after_repay_shares);

    // The offer exceeds the debt left by both preceding calls. The controller
    // must use the committed residual and close exactly that amount.
    t.ctrl_client().repay_debt_with_collateral(
        &owner,
        &account,
        &key,
        &(18_000 * UNIT),
        &key,
        &swap,
        &false,
    );
    let after_final = state(&t);
    let after_final_shares = shares(&t);
    assert_eq!(after_final_shares.1, 0);
    assert_eq!(
        after_repay_shares.0 - after_final_shares.0,
        after_repay_shares.1
    );
    assert_eq!(
        after_repay.borrowed - after_final.borrowed,
        after_repay_shares.1
    );
    assert_eq!(
        after_repay.supplied - after_final.supplied,
        after_repay_shares.1
    );
    assert_eq!(after_final.cash, after_repay.cash);
    assert_eq!(token.balance(&pool) - before_balance, 5_000 * UNIT);
    assert_eq!(stored_shares(&t), after_final_shares);
    assert_eq!(before.borrowed - after_final.borrowed, before_shares.1);
    assert_eq!(
        before.supplied - after_final.supplied,
        before_shares.1 - repay_burn
    );
}

#[test]
fn interleaved_accounts_same_market_settlements_read_each_committed_book() {
    const UNIT: i128 = 10_000_000;
    const SHARES_PER_UNIT: i128 = 100_000_000_000_000_000_000;

    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    for user in ["alice", "bob"] {
        t.supply(user, "USDC", 100_000.0);
        t.supply(user, "ETH", 20.0);
        t.borrow(user, "USDC", 30_000.0);
    }

    let alice = t.resolve_account_id("alice");
    let bob = t.resolve_account_id("bob");
    let alice_owner = t.get_account_owner(alice);
    let bob_owner = t.get_account_owner(bob);
    let market = t.resolve_market("USDC");
    let key = hub_asset(market.asset.clone());
    let token = token::Client::new(&t.env, &market.asset);
    let eth_asset = t.resolve_asset("ETH");
    let eth_pool = t.resolve_market("ETH").pool.clone();
    let eth_balance = || token::Client::new(&t.env, &eth_asset).balance(&eth_pool);
    let eth_state = || {
        let state = t.pool_state_on_hub(HARNESS_HUB, "ETH");
        (
            state.supplied,
            state.borrowed,
            state.revenue,
            state.supply_index,
            state.borrow_index,
            state.last_timestamp,
            state.cash,
        )
    };
    let swap = Bytes::new(&t.env);
    let positions = |id: u64| {
        let (supply, debt) = t.ctrl_client().get_account_positions(&id);
        (
            supply.get(key.clone()).unwrap().scaled_amount,
            debt.get(key.clone()).unwrap().scaled_amount,
        )
    };
    let stored_positions = |id: u64| {
        t.env.as_contract(&t.controller, || {
            let storage = t.env.storage().persistent();
            let supply = storage
                .get::<_, Map<HubAssetKey, AccountPositionRaw>>(&ControllerKey::SupplyPositions(id))
                .unwrap();
            let debt = storage
                .get::<_, Map<HubAssetKey, DebtPositionRaw>>(&ControllerKey::BorrowPositions(id))
                .unwrap();
            (
                supply.get(key.clone()).unwrap().scaled_amount,
                debt.get(key.clone()).unwrap().scaled_amount,
            )
        })
    };
    let pool_state = || t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let balances = || {
        (
            token.balance(&alice_owner),
            token.balance(&bob_owner),
            token.balance(&market.pool),
            token.balance(&t.controller),
        )
    };
    let a0 = positions(alice);
    let b0 = positions(bob);
    let p0 = pool_state();
    let initial_balances = balances();
    let initial_eth_balance = eth_balance();
    let initial_eth_state = eth_state();
    assert_eq!(stored_positions(alice), a0);
    assert_eq!(stored_positions(bob), b0);

    t.ctrl_client().repay_debt_with_collateral(
        &alice_owner,
        &alice,
        &key,
        &(10_000 * UNIT),
        &key,
        &swap,
        &false,
    );
    let a1 = positions(alice);
    let b1 = positions(bob);
    let p1 = pool_state();
    let first_burn = 10_000 * UNIT * SHARES_PER_UNIT;
    assert_eq!(a0.0 - a1.0, first_burn);
    assert_eq!(a0.1 - a1.1, first_burn);
    assert_eq!(b1, b0);
    assert_eq!(p0.supplied - p1.supplied, first_burn);
    assert_eq!(p0.borrowed - p1.borrowed, first_burn);
    assert_eq!(stored_positions(alice), a1);
    assert_eq!(stored_positions(bob), b1);
    assert_eq!(balances(), initial_balances);

    t.ctrl_client().repay_debt_with_collateral(
        &bob_owner,
        &bob,
        &key,
        &(15_000 * UNIT),
        &key,
        &swap,
        &false,
    );
    let a2 = positions(alice);
    let b2 = positions(bob);
    let p2 = pool_state();
    let second_burn = 15_000 * UNIT * SHARES_PER_UNIT;
    assert_eq!(a2, a1);
    assert_eq!(b1.0 - b2.0, second_burn);
    assert_eq!(b1.1 - b2.1, second_burn);
    assert_eq!(p1.supplied - p2.supplied, second_burn);
    assert_eq!(p1.borrowed - p2.borrowed, second_burn);
    assert_eq!(stored_positions(alice), a2);
    assert_eq!(stored_positions(bob), b2);
    assert_eq!(balances(), initial_balances);

    // Return to Alice after Bob's writes; both accounts must still load their
    // own committed maps, while the pool totals include both prior burns.
    t.ctrl_client().repay_debt_with_collateral(
        &alice_owner,
        &alice,
        &key,
        &(5_000 * UNIT),
        &key,
        &swap,
        &false,
    );
    let a3 = positions(alice);
    let b3 = positions(bob);
    let p3 = pool_state();
    let third_burn = 5_000 * UNIT * SHARES_PER_UNIT;
    assert_eq!(a2.0 - a3.0, third_burn);
    assert_eq!(a2.1 - a3.1, third_burn);
    assert_eq!(b3, b2);
    assert_eq!(p2.supplied - p3.supplied, third_burn);
    assert_eq!(p2.borrowed - p3.borrowed, third_burn);
    assert_eq!(stored_positions(alice), a3);
    assert_eq!(stored_positions(bob), b3);
    assert_eq!(
        p0.supplied - p3.supplied,
        first_burn + second_burn + third_burn
    );
    assert_eq!(
        p0.borrowed - p3.borrowed,
        first_burn + second_burn + third_burn
    );
    assert_eq!(p3.cash, p0.cash);
    assert_eq!(p3.revenue, p0.revenue);
    assert_eq!(p3.supply_index, p0.supply_index);
    assert_eq!(p3.borrow_index, p0.borrow_index);
    assert_eq!(balances(), initial_balances);

    t.advance_time_no_refresh(15 * 24 * 60 * 60);
    t.refresh_oracle_prices();
    let later_ms = t.env.ledger().timestamp() * 1_000;
    t.update_indexes_for(&["USDC", "ETH", "USDC"]);
    let indexed = pool_state();
    let indexed_eth_state = eth_state();
    let revenue_mint = indexed.revenue - p3.revenue;
    assert!(revenue_mint > 0);
    assert_eq!(indexed.last_timestamp, later_ms);
    assert_eq!(indexed.supplied - p3.supplied, revenue_mint);
    assert_eq!(indexed.borrowed, p3.borrowed);
    assert_eq!(indexed.cash, p3.cash);
    assert_eq!(positions(alice), a3);
    assert_eq!(positions(bob), b3);
    assert_eq!(stored_positions(alice), a3);
    assert_eq!(stored_positions(bob), b3);
    assert_eq!(balances(), initial_balances);
    assert_eq!(indexed_eth_state.0, initial_eth_state.0);
    assert_eq!(indexed_eth_state.1, initial_eth_state.1);
    assert_eq!(indexed_eth_state.2, initial_eth_state.2);
    assert_eq!(indexed_eth_state.6, initial_eth_state.6);
    assert_eq!(eth_balance(), initial_eth_balance);

    t.ctrl_client().repay_debt_with_collateral(
        &bob_owner,
        &bob,
        &key,
        &(3_000 * UNIT),
        &key,
        &swap,
        &false,
    );
    let a4 = positions(alice);
    let b4 = positions(bob);
    let p4 = pool_state();
    assert_eq!(p4.last_timestamp, later_ms);
    assert_eq!(p4.revenue, indexed.revenue);
    assert_eq!(a4, a3);
    assert_eq!(indexed.supplied - p4.supplied, b3.0 - b4.0);
    assert_eq!(indexed.borrowed - p4.borrowed, b3.1 - b4.1);
    assert_eq!(p4.cash, p0.cash);
    assert_eq!(stored_positions(alice), a4);
    assert_eq!(stored_positions(bob), b4);
    assert_eq!(balances(), initial_balances);
    assert_eq!(eth_state(), indexed_eth_state);
    assert_eq!(eth_balance(), initial_eth_balance);
}

#[test]
fn overdue_same_market_settlements_reconcile_accrual_then_burns() {
    const UNIT: i128 = 10_000_000;
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply("bob", "USDC", 20_000.0);
    t.supply("alice", "USDC", 100_000.0);
    t.supply("alice", "ETH", 20.0);
    t.borrow("alice", "USDC", 30_000.0);

    let account = t.resolve_account_id("alice");
    let bob = t.resolve_account_id("bob");
    let asset = t.resolve_asset("USDC");
    let pool = t.resolve_market("USDC").pool.clone();
    let key = hub_asset(asset.clone());
    let owner = t.get_account_owner(account);
    let balances = |t: &LendingTest| {
        let token = token::Client::new(&t.env, &asset);
        (
            token.balance(&owner),
            token.balance(&pool),
            token.balance(&t.controller),
        )
    };
    let initial_balances = balances(&t);
    let bob_positions = t.ctrl_client().get_account_positions(&bob);
    let before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let (before_supply, before_debt) = t.ctrl_client().get_account_positions(&account);
    let before_supply = before_supply.get(key.clone()).unwrap().scaled_amount;
    let before_debt = before_debt.get(key.clone()).unwrap().scaled_amount;

    t.advance_time(30 * 24 * 60 * 60);
    let now_ms = t.env.ledger().timestamp() * 1_000;
    assert!(before.last_timestamp < now_ms);
    let swap = Bytes::new(&t.env);
    t.ctrl_client().repay_debt_with_collateral(
        &owner,
        &account,
        &key,
        &(10_000 * UNIT),
        &key,
        &swap,
        &false,
    );

    let after_first = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let (first_supply, first_debt) = t.ctrl_client().get_account_positions(&account);
    let first_supply = first_supply.get(key.clone()).unwrap().scaled_amount;
    let first_debt = first_debt.get(key.clone()).unwrap().scaled_amount;
    let revenue_minted = after_first.revenue - before.revenue;
    assert!(revenue_minted > 0);
    assert_eq!(after_first.last_timestamp, now_ms);
    assert_eq!(
        before.supplied + revenue_minted - after_first.supplied,
        before_supply - first_supply
    );
    assert_eq!(
        before.borrowed - after_first.borrowed,
        before_debt - first_debt
    );
    assert_eq!(after_first.cash, before.cash);
    assert_eq!(balances(&t), initial_balances);
    assert_eq!(t.ctrl_client().get_account_positions(&bob), bob_positions);

    t.ctrl_client().repay_debt_with_collateral(
        &owner,
        &account,
        &key,
        &(5_000 * UNIT),
        &key,
        &swap,
        &false,
    );

    let after_second = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let (second_supply, second_debt) = t.ctrl_client().get_account_positions(&account);
    let second_supply = second_supply.get(key.clone()).unwrap().scaled_amount;
    let second_debt = second_debt.get(key.clone()).unwrap().scaled_amount;
    assert_eq!(after_second.last_timestamp, now_ms);
    assert_eq!(after_second.revenue, after_first.revenue);
    assert_eq!(
        after_first.supplied - after_second.supplied,
        first_supply - second_supply
    );
    assert_eq!(
        after_first.borrowed - after_second.borrowed,
        first_debt - second_debt
    );
    assert_eq!(after_second.cash, before.cash);
    assert_eq!(balances(&t), initial_balances);
    assert_eq!(t.ctrl_client().get_account_positions(&bob), bob_positions);

    t.advance_time(15 * 24 * 60 * 60);
    let later_ms = t.env.ledger().timestamp() * 1_000;
    t.ctrl_client().repay_debt_with_collateral(
        &owner,
        &account,
        &key,
        &(3_000 * UNIT),
        &key,
        &swap,
        &false,
    );

    let after_third = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let (third_supply, third_debt) = t.ctrl_client().get_account_positions(&account);
    let third_supply = third_supply.get(key.clone()).unwrap().scaled_amount;
    let third_debt = third_debt.get(key).unwrap().scaled_amount;
    let second_revenue_mint = after_third.revenue - after_second.revenue;
    assert!(second_revenue_mint > 0);
    assert_eq!(after_third.last_timestamp, later_ms);
    assert_eq!(
        after_second.supplied + second_revenue_mint - after_third.supplied,
        second_supply - third_supply
    );
    assert_eq!(
        after_second.borrowed - after_third.borrowed,
        second_debt - third_debt
    );
    assert_eq!(after_third.cash, before.cash);
    assert_eq!(balances(&t), initial_balances);
    assert_eq!(t.ctrl_client().get_account_positions(&bob), bob_positions);
}
