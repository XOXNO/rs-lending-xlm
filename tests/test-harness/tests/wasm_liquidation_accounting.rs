use common::types::{AccountPositionRaw, ControllerKey, DebtPositionRaw, HubAssetKey, SeizeMode};
use soroban_sdk::testutils::Events;
use soroban_sdk::xdr::{ContractEventBody, ScAddress, ScVal};
use soroban_sdk::{token, Map};
use test_harness::helpers::{hub_asset, HARNESS_HUB};
use test_harness::wasm::read_wasm_artifact;
use test_harness::{usd, usd_cents, LendingTest, ALICE, BOB, LIQUIDATOR};

fn supply_shares(t: &LendingTest, account: u64, key: &HubAssetKey) -> i128 {
    t.env.as_contract(&t.controller, || {
        t.env
            .storage()
            .persistent()
            .get::<_, Map<HubAssetKey, AccountPositionRaw>>(&ControllerKey::SupplyPositions(
                account,
            ))
            .and_then(|positions| positions.get(key.clone()))
            .map_or(0, |position| position.scaled_amount)
    })
}

fn debt_shares(t: &LendingTest, account: u64, key: &HubAssetKey) -> i128 {
    t.env.as_contract(&t.controller, || {
        t.env
            .storage()
            .persistent()
            .get::<_, Map<HubAssetKey, DebtPositionRaw>>(&ControllerKey::BorrowPositions(account))
            .and_then(|positions| positions.get(key.clone()))
            .map_or(0, |position| position.scaled_amount)
    })
}

fn verify_liquidation(credit: bool) {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "ETH", 3.0);
    t.set_price("USDC", usd_cents(50));
    t.assert_liquidatable(ALICE);

    let alice = t.resolve_account_id(ALICE);
    let liquidator = t.get_or_create_user(LIQUIDATOR);
    let usdc = t.resolve_market("USDC");
    let usdc_key = hub_asset(usdc.asset.clone());
    let usdc_pool = usdc.pool.clone();
    let usdc_token = token::Client::new(&t.env, &usdc.asset);
    let eth = t.resolve_market("ETH");
    let eth_key = hub_asset(eth.asset.clone());
    let eth_pool = eth.pool.clone();
    let eth_token = token::Client::new(&t.env, &eth.asset);

    let before_usdc = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let before_eth = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let before_alice_supply = supply_shares(&t, alice, &usdc_key);
    let before_alice_debt = debt_shares(&t, alice, &eth_key);
    let before_usdc_pool_balance = usdc_token.balance(&usdc_pool);
    let before_eth_pool_balance = eth_token.balance(&eth_pool);
    let before_liquidator_usdc = usdc_token.balance(&liquidator);

    let receiver = t.liquidate_with_mode(
        LIQUIDATOR,
        ALICE,
        "ETH",
        1.0,
        if credit {
            SeizeMode::Credit(0)
        } else {
            SeizeMode::Transfer
        },
    );

    let after_usdc = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let after_eth = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let seized = before_alice_supply - supply_shares(&t, alice, &usdc_key);
    let debt_burned = before_alice_debt - debt_shares(&t, alice, &eth_key);
    let fee_shares = after_usdc.revenue - before_usdc.revenue;
    assert!(seized > 0);
    assert!(debt_burned > 0);
    assert_eq!(before_eth.borrowed - after_eth.borrowed, debt_burned);
    assert_eq!(
        after_eth.cash - before_eth.cash,
        eth_token.balance(&eth_pool) - before_eth_pool_balance
    );
    assert_eq!(after_eth.supplied, before_eth.supplied);

    if credit {
        assert!(receiver > 0);
        let credited = supply_shares(&t, receiver, &usdc_key);
        assert!(credited > 0);
        assert_eq!(seized, credited + fee_shares);
        assert_eq!(after_usdc.supplied, before_usdc.supplied);
        assert_eq!(after_usdc.cash, before_usdc.cash);
        assert_eq!(usdc_token.balance(&usdc_pool), before_usdc_pool_balance);
        assert_eq!(usdc_token.balance(&liquidator), before_liquidator_usdc);
    } else {
        assert_eq!(receiver, 0);
        assert_eq!(
            seized,
            before_usdc.supplied - after_usdc.supplied + fee_shares
        );
        let paid = usdc_token.balance(&liquidator) - before_liquidator_usdc;
        assert!(paid > 0);
        assert_eq!(before_usdc.cash - after_usdc.cash, paid);
        assert_eq!(
            before_usdc_pool_balance - usdc_token.balance(&usdc_pool),
            paid
        );
    }
}

#[test]
fn wasm_transfer_liquidation_reconciles_accounts_pool_and_tokens() {
    verify_liquidation(false);
}

#[test]
fn wasm_credit_liquidation_reconciles_accounts_pool_and_tokens() {
    verify_liquidation(true);
}

#[test]
fn wasm_credit_liquidation_preserves_receiver_other_market_position() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "ETH", 3.0);
    t.supply(LIQUIDATOR, "ETH", 1.0);
    t.set_price("USDC", usd_cents(50));
    t.assert_liquidatable(ALICE);

    let debtor = t.resolve_account_id(ALICE);
    let receiver = t.resolve_account_id(LIQUIDATOR);
    let usdc = t.resolve_market("USDC");
    let usdc_key = hub_asset(usdc.asset.clone());
    let eth = t.resolve_market("ETH");
    let eth_key = hub_asset(eth.asset.clone());
    let before_receiver_eth = supply_shares(&t, receiver, &eth_key);
    let before_debtor_eth = supply_shares(&t, debtor, &eth_key);
    let before_receiver_usdc = supply_shares(&t, receiver, &usdc_key);
    let before_debtor_usdc = supply_shares(&t, debtor, &usdc_key);
    let before_usdc_pool = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    assert!(before_receiver_eth > 0);

    let credited_to =
        t.liquidate_with_mode(LIQUIDATOR, ALICE, "ETH", 1.0, SeizeMode::Credit(receiver));

    let after_usdc_pool = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let seized = before_debtor_usdc - supply_shares(&t, debtor, &usdc_key);
    let credited = supply_shares(&t, receiver, &usdc_key) - before_receiver_usdc;
    let fee = after_usdc_pool.revenue - before_usdc_pool.revenue;
    assert_eq!(credited_to, receiver);
    assert!(seized > 0);
    assert_eq!(seized, credited + fee);
    assert_eq!(after_usdc_pool.supplied, before_usdc_pool.supplied);
    assert_eq!(supply_shares(&t, debtor, &eth_key), before_debtor_eth);
    assert_eq!(supply_shares(&t, receiver, &eth_key), before_receiver_eth);
}

fn verify_same_market_credit_liquidation(fee_bps: u32) {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .with_market_config("USDC", |config| config.liquidation_fees = fee_bps)
        .build_with_controller_wasm(&wasm);
    t.supply(BOB, "USDC", 100_000.0);
    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "USDC", 3_000.0);
    t.borrow(ALICE, "ETH", 0.1);
    t.set_price("ETH", usd(100_000));
    t.assert_liquidatable(ALICE);

    let debtor = t.resolve_account_id(ALICE);
    let usdc = t.resolve_market("USDC");
    let key = hub_asset(usdc.asset.clone());
    let usdc_pool = usdc.pool.clone();
    let token = token::Client::new(&t.env, &usdc.asset);
    let before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let before_pool_tokens = token.balance(&usdc_pool);
    let before_supply = supply_shares(&t, debtor, &key);
    let before_debt = debt_shares(&t, debtor, &key);

    let receiver = t.liquidate_with_mode(LIQUIDATOR, ALICE, "USDC", 1_000.0, SeizeMode::Credit(0));

    let after = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let seized = before_supply - supply_shares(&t, debtor, &key);
    let retired = before_debt - debt_shares(&t, debtor, &key);
    let credited = supply_shares(&t, receiver, &key);
    let fee = after.revenue - before.revenue;
    assert!(seized > 0);
    assert!(retired > 0);
    if fee_bps == 0 {
        assert_eq!(fee, 0, "zero-fee credit must skip revenue reclassification");
    } else {
        assert!(fee > 0, "exercise the pool's fee-seizure write");
    }
    assert_eq!(seized, credited + fee);
    assert_eq!(before.borrowed - after.borrowed, retired);
    assert_eq!(after.supplied, before.supplied);
    assert_eq!(
        after.cash - before.cash,
        token.balance(&usdc_pool) - before_pool_tokens
    );
    assert!(after.cash > before.cash);

    let (debtor_supply_read, debtor_debt_read) = t.ctrl_client().get_account_positions(&debtor);
    let (receiver_supply_read, _) = t.ctrl_client().get_account_positions(&receiver);
    assert_eq!(
        debtor_supply_read
            .get(key.clone())
            .map_or(0, |p| p.scaled_amount),
        supply_shares(&t, debtor, &key)
    );
    assert_eq!(
        debtor_debt_read
            .get(key.clone())
            .map_or(0, |p| p.scaled_amount),
        debt_shares(&t, debtor, &key)
    );
    assert_eq!(
        receiver_supply_read
            .get(key.clone())
            .map_or(0, |p| p.scaled_amount),
        supply_shares(&t, receiver, &key)
    );
    let read_pool = t.pool_client("USDC").get_sync_data(&key).state;
    assert_eq!(read_pool.supplied, after.supplied);
    assert_eq!(read_pool.borrowed, after.borrowed);
    assert_eq!(read_pool.revenue, after.revenue);
    assert_eq!(read_pool.cash, after.cash);
    assert_eq!(read_pool.supply_index, after.supply_index);
    assert_eq!(read_pool.borrow_index, after.borrow_index);
}

#[test]
fn wasm_credit_liquidation_repay_and_seize_same_market() {
    verify_same_market_credit_liquidation(1200);
}

#[test]
fn wasm_credit_liquidation_same_market_zero_fee() {
    verify_same_market_credit_liquidation(0);
}

#[test]
fn wasm_two_same_market_credit_liquidations_read_prior_commit() {
    verify_two_same_market_credit_liquidations_read_prior_commit(1200);
}

#[test]
fn wasm_two_same_market_zero_fee_credit_liquidations_read_prior_commit() {
    verify_two_same_market_credit_liquidations_read_prior_commit(0);
}

fn verify_two_same_market_credit_liquidations_read_prior_commit(fee_bps: u32) {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .with_market_config("USDC", |config| config.liquidation_fees = fee_bps)
        .build_with_controller_wasm(&wasm);
    t.supply(BOB, "USDC", 100_000.0);
    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "USDC", 3_000.0);
    t.borrow(ALICE, "ETH", 0.1);
    t.set_price("ETH", usd(100_000));

    let debtor = t.resolve_account_id(ALICE);
    let usdc = t.resolve_market("USDC");
    let key = hub_asset(usdc.asset.clone());
    let token = token::Client::new(&t.env, &usdc.asset);
    let pool = usdc.pool.clone();
    let bob_supply = supply_shares(&t, t.resolve_account_id(BOB), &key);
    let mut receiver = 0;

    for _ in 0..2 {
        t.assert_liquidatable(ALICE);
        let before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
        let before_pool_tokens = token.balance(&pool);
        let before_debtor_supply = supply_shares(&t, debtor, &key);
        let before_debtor_debt = debt_shares(&t, debtor, &key);
        let before_receiver_supply = if receiver == 0 {
            0
        } else {
            supply_shares(&t, receiver, &key)
        };

        let next_receiver = t.liquidate_with_mode(
            LIQUIDATOR,
            ALICE,
            "USDC",
            500.0,
            SeizeMode::Credit(receiver),
        );
        assert!(next_receiver > 0);
        if receiver != 0 {
            assert_eq!(next_receiver, receiver);
        }
        receiver = next_receiver;

        let after = t.pool_state_on_hub(HARNESS_HUB, "USDC");
        let seized = before_debtor_supply - supply_shares(&t, debtor, &key);
        let retired = before_debtor_debt - debt_shares(&t, debtor, &key);
        let credited = supply_shares(&t, receiver, &key) - before_receiver_supply;
        let fee = after.revenue - before.revenue;
        assert!(seized > 0);
        assert!(retired > 0);
        assert!(credited > 0);
        if fee_bps == 0 {
            assert_eq!(fee, 0, "zero-fee credit must not mint revenue shares");
        } else {
            assert!(fee > 0, "exercise the pool's fee-seizure write");
        }
        assert_eq!(seized, credited + fee);
        assert_eq!(retired, before.borrowed - after.borrowed);
        assert_eq!(after.supplied, before.supplied);
        assert_eq!(
            after.cash - before.cash,
            token.balance(&pool) - before_pool_tokens
        );

        let (debtor_supply_read, debtor_debt_read) = t.ctrl_client().get_account_positions(&debtor);
        let (receiver_supply_read, receiver_debt_read) =
            t.ctrl_client().get_account_positions(&receiver);
        assert_eq!(
            debtor_supply_read
                .get(key.clone())
                .map_or(0, |p| p.scaled_amount),
            supply_shares(&t, debtor, &key)
        );
        assert_eq!(
            debtor_debt_read
                .get(key.clone())
                .map_or(0, |p| p.scaled_amount),
            debt_shares(&t, debtor, &key)
        );
        assert_eq!(
            receiver_supply_read
                .get(key.clone())
                .map_or(0, |p| p.scaled_amount),
            supply_shares(&t, receiver, &key)
        );
        assert_eq!(receiver_debt_read.get(key.clone()), None);
        assert_eq!(
            supply_shares(&t, t.resolve_account_id(BOB), &key),
            bob_supply
        );
        let read_pool = t.pool_client("USDC").get_sync_data(&key).state;
        assert_eq!(read_pool.supplied, after.supplied);
        assert_eq!(read_pool.borrowed, after.borrowed);
        assert_eq!(read_pool.revenue, after.revenue);
        assert_eq!(read_pool.cash, after.cash);
        assert_eq!(read_pool.supply_index, after.supply_index);
        assert_eq!(read_pool.borrow_index, after.borrow_index);
    }
}

#[test]
fn wasm_transfer_liquidation_repay_and_seize_same_market() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(BOB, "USDC", 100_000.0);
    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "USDC", 3_000.0);
    t.borrow(ALICE, "ETH", 0.1);
    t.set_price("ETH", usd(100_000));
    t.assert_liquidatable(ALICE);

    let debtor = t.resolve_account_id(ALICE);
    let liquidator = t.get_or_create_user(LIQUIDATOR);
    let usdc = t.resolve_market("USDC");
    let key = hub_asset(usdc.asset.clone());
    let usdc_pool = usdc.pool.clone();
    let usdc_decimals = usdc.decimals;
    let token = token::Client::new(&t.env, &usdc.asset);
    let before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let before_pool_tokens = token.balance(&usdc_pool);
    let before_liquidator_tokens = token.balance(&liquidator);
    let before_supply = supply_shares(&t, debtor, &key);
    let before_debt = debt_shares(&t, debtor, &key);

    let receiver = t.liquidate_with_mode(LIQUIDATOR, ALICE, "USDC", 1_000.0, SeizeMode::Transfer);

    let after = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let seized = before_supply - supply_shares(&t, debtor, &key);
    let retired = before_debt - debt_shares(&t, debtor, &key);
    let fee = after.revenue - before.revenue;
    let pool_token_delta = token.balance(&usdc_pool) - before_pool_tokens;
    let liquidator_token_delta = token.balance(&liquidator) - before_liquidator_tokens;
    assert_eq!(receiver, 0);
    assert!(seized > 0);
    assert!(retired > 0);
    assert!(fee > 0, "exercise the pool's fee-seizure write");
    assert_eq!(seized, before.supplied - after.supplied + fee);
    assert_eq!(retired, before.borrowed - after.borrowed);
    assert_eq!(after.cash - before.cash, pool_token_delta);
    // The test harness pre-mints the 1,000 USDC offered by the liquidator.
    assert_eq!(
        pool_token_delta + liquidator_token_delta,
        1_000_i128 * 10_i128.pow(usdc_decimals)
    );

    // Separate controller and pool calls must read the committed same-market result.
    let (read_supply, read_debt) = t.ctrl_client().get_account_positions(&debtor);
    assert_eq!(
        read_supply.get(key.clone()).map_or(0, |p| p.scaled_amount),
        supply_shares(&t, debtor, &key)
    );
    assert_eq!(
        read_debt.get(key.clone()).map_or(0, |p| p.scaled_amount),
        debt_shares(&t, debtor, &key)
    );
    let read_pool = t.pool_client("USDC").get_sync_data(&key).state;
    assert_eq!(read_pool.supplied, after.supplied);
    assert_eq!(read_pool.borrowed, after.borrowed);
    assert_eq!(read_pool.revenue, after.revenue);
    assert_eq!(read_pool.cash, after.cash);
    assert_eq!(read_pool.supply_index, after.supply_index);
    assert_eq!(read_pool.borrow_index, after.borrow_index);
}

#[test]
fn wasm_two_same_market_transfer_liquidations_read_prior_commit() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(BOB, "USDC", 100_000.0);
    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "USDC", 3_000.0);
    t.borrow(ALICE, "ETH", 0.1);
    t.set_price("ETH", usd(100_000));

    let debtor = t.resolve_account_id(ALICE);
    let bob = t.resolve_account_id(BOB);
    let liquidator = t.get_or_create_user(LIQUIDATOR);
    let usdc = t.resolve_market("USDC");
    let key = hub_asset(usdc.asset.clone());
    let token = token::Client::new(&t.env, &usdc.asset);
    let pool = usdc.pool.clone();
    let offered = 500_i128 * 10_i128.pow(usdc.decimals);
    let bob_supply = supply_shares(&t, bob, &key);

    for _ in 0..2 {
        t.assert_liquidatable(ALICE);
        let before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
        let before_pool_tokens = token.balance(&pool);
        let before_liquidator_tokens = token.balance(&liquidator);
        let before_supply = supply_shares(&t, debtor, &key);
        let before_debt = debt_shares(&t, debtor, &key);

        let receiver = t.liquidate_with_mode(LIQUIDATOR, ALICE, "USDC", 500.0, SeizeMode::Transfer);
        assert_eq!(receiver, 0);

        let after = t.pool_state_on_hub(HARNESS_HUB, "USDC");
        let seized = before_supply - supply_shares(&t, debtor, &key);
        let retired = before_debt - debt_shares(&t, debtor, &key);
        let fee = after.revenue - before.revenue;
        let paid = token.balance(&liquidator) - before_liquidator_tokens;
        let pool_delta = token.balance(&pool) - before_pool_tokens;
        assert!(seized > 0);
        assert!(retired > 0);
        assert!(fee > 0);
        assert!(paid > 0);
        assert_eq!(seized, before.supplied - after.supplied + fee);
        assert_eq!(retired, before.borrowed - after.borrowed);
        assert_eq!(after.cash - before.cash, pool_delta);
        // The harness mints the offered amount to the liquidator before each call.
        assert_eq!(pool_delta + paid, offered);
        assert_eq!(supply_shares(&t, bob, &key), bob_supply);

        let (read_supply, read_debt) = t.ctrl_client().get_account_positions(&debtor);
        assert_eq!(
            read_supply.get(key.clone()).map_or(0, |p| p.scaled_amount),
            supply_shares(&t, debtor, &key)
        );
        assert_eq!(
            read_debt.get(key.clone()).map_or(0, |p| p.scaled_amount),
            debt_shares(&t, debtor, &key)
        );
        let read_pool = t.pool_client("USDC").get_sync_data(&key).state;
        assert_eq!(read_pool.supplied, after.supplied);
        assert_eq!(read_pool.borrowed, after.borrowed);
        assert_eq!(read_pool.revenue, after.revenue);
        assert_eq!(read_pool.cash, after.cash);
        assert_eq!(read_pool.supply_index, after.supply_index);
        assert_eq!(read_pool.borrow_index, after.borrow_index);
    }
}

#[test]
fn wasm_credit_then_transfer_same_market_reads_prior_commit() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(BOB, "USDC", 100_000.0);
    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "USDC", 3_000.0);
    t.borrow(ALICE, "ETH", 0.1);
    t.set_price("ETH", usd(100_000));

    let debtor = t.resolve_account_id(ALICE);
    let usdc = t.resolve_market("USDC");
    let key = hub_asset(usdc.asset.clone());
    let token = token::Client::new(&t.env, &usdc.asset);
    let pool = usdc.pool.clone();
    let liquidator = t.get_or_create_user(LIQUIDATOR);
    let bob_supply = supply_shares(&t, t.resolve_account_id(BOB), &key);

    t.assert_liquidatable(ALICE);
    let before_credit = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let before_credit_tokens = token.balance(&pool);
    let before_supply = supply_shares(&t, debtor, &key);
    let before_debt = debt_shares(&t, debtor, &key);
    let receiver = t.liquidate_with_mode(LIQUIDATOR, ALICE, "USDC", 500.0, SeizeMode::Credit(0));
    let after_credit = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    assert!(receiver > 0);
    assert!(supply_shares(&t, receiver, &key) > 0);
    assert!(supply_shares(&t, debtor, &key) < before_supply);
    assert!(debt_shares(&t, debtor, &key) < before_debt);
    assert_eq!(after_credit.supplied, before_credit.supplied);
    assert_eq!(
        after_credit.cash - before_credit.cash,
        token.balance(&pool) - before_credit_tokens
    );

    t.assert_liquidatable(ALICE);
    let before_transfer_tokens = token.balance(&pool);
    let before_liquidator_tokens = token.balance(&liquidator);
    let before_receiver_supply = supply_shares(&t, receiver, &key);
    let before_transfer_supply = supply_shares(&t, debtor, &key);
    let before_transfer_debt = debt_shares(&t, debtor, &key);
    let result = t.liquidate_with_mode(LIQUIDATOR, ALICE, "USDC", 500.0, SeizeMode::Transfer);
    let after_transfer = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    assert_eq!(result, 0);
    assert!(supply_shares(&t, debtor, &key) < before_transfer_supply);
    assert!(debt_shares(&t, debtor, &key) < before_transfer_debt);
    assert_eq!(supply_shares(&t, receiver, &key), before_receiver_supply);
    assert!(token.balance(&liquidator) > before_liquidator_tokens);
    assert_eq!(
        after_transfer.cash - after_credit.cash,
        token.balance(&pool) - before_transfer_tokens
    );
    assert_eq!(
        supply_shares(&t, t.resolve_account_id(BOB), &key),
        bob_supply
    );

    let (stored_supply, stored_debt) = t.ctrl_client().get_account_positions(&debtor);
    assert_eq!(
        stored_supply
            .get(key.clone())
            .map_or(0, |p| p.scaled_amount),
        supply_shares(&t, debtor, &key)
    );
    assert_eq!(
        stored_debt.get(key.clone()).map_or(0, |p| p.scaled_amount),
        debt_shares(&t, debtor, &key)
    );
    let reloaded = t.pool_client("USDC").get_sync_data(&key).state;
    assert_eq!(reloaded.supplied, after_transfer.supplied);
    assert_eq!(reloaded.borrowed, after_transfer.borrowed);
    assert_eq!(reloaded.revenue, after_transfer.revenue);
    assert_eq!(reloaded.cash, after_transfer.cash);
}

#[test]
fn wasm_bad_debt_cleanup_seizes_both_sides_of_same_market_without_tokens() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(BOB, "USDC", 100_000.0);
    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 1_000.0);
    t.borrow(ALICE, "USDC", 500.0);
    t.borrow(ALICE, "ETH", 0.1);
    t.set_price("ETH", usd(20_000));

    let debtor = t.resolve_account_id(ALICE);
    let usdc = t.resolve_market("USDC");
    let key = hub_asset(usdc.asset.clone());
    let pool = usdc.pool.clone();
    let token = token::Client::new(&t.env, &usdc.asset);
    let eth = t.resolve_market("ETH");
    let eth_key = hub_asset(eth.asset.clone());
    let eth_token = token::Client::new(&t.env, &eth.asset);
    let before_eth = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let before_eth_token_balance = eth_token.balance(&eth.pool);
    let before_eth_debt = debt_shares(&t, debtor, &eth_key);
    let supplier = t.resolve_account_id(BOB);
    let before_supplier_usdc = supply_shares(&t, supplier, &key);
    let before_supplier_eth = supply_shares(&t, supplier, &eth_key);
    let before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let before_token_balance = token.balance(&pool);
    let before_supply = supply_shares(&t, debtor, &key);
    let before_debt = debt_shares(&t, debtor, &key);
    let (supply_positions, debt_positions) = t.ctrl_client().get_account_positions(&debtor);
    let expected_batch_assets: std::vec::Vec<ScVal> = supply_positions
        .iter()
        .map(|(market, _)| ScVal::Address(ScAddress::from(&market.asset)))
        .chain(
            debt_positions
                .iter()
                .map(|(market, _)| ScVal::Address(ScAddress::from(&market.asset))),
        )
        .collect();
    assert!(before_supply > 0 && before_debt > 0 && before_eth_debt > 0);
    assert!(before_supplier_usdc > 0 && before_supplier_eth > 0);

    t.force_socialize_bad_debt_by_id(debtor);

    let events = t.env.events().all();
    let batches: std::vec::Vec<_> = events
        .events()
        .iter()
        .filter_map(|event| {
            let ContractEventBody::V0(body) = &event.body;
            match (body.topics.first(), body.topics.get(1)) {
                (Some(ScVal::Symbol(a)), Some(ScVal::Symbol(b)))
                    if a.0.to_string() == "market" && b.0.to_string() == "batch_state_update" =>
                {
                    Some(&body.data)
                }
                _ => None,
            }
        })
        .collect();
    assert_eq!(batches.len(), 1, "one pool seizure batch");
    let ScVal::Vec(Some(updates)) = batches[0] else {
        panic!("expected a market state batch");
    };
    assert_eq!(updates.0.len(), expected_batch_assets.len());
    assert_eq!(updates.0.len(), 3, "deposit followed by two debt entries");
    for (snapshot, expected_asset) in updates.0.iter().zip(expected_batch_assets.iter()) {
        let ScVal::Vec(Some(fields)) = snapshot else {
            panic!("expected a market snapshot");
        };
        assert_eq!(&fields.0[1], expected_asset, "seizure batch market order");
    }
    let ScVal::Vec(Some(first)) = &updates.0[0] else {
        panic!("expected the first market snapshot");
    };
    assert_eq!(first.0[1], ScVal::Address(ScAddress::from(&usdc.asset)));
    assert_eq!(
        i128::from(match &first.0[7] {
            ScVal::I128(v) => v,
            _ => panic!("borrowed"),
        }),
        before.borrowed
    );
    assert_eq!(
        i128::from(match &first.0[8] {
            ScVal::I128(v) => v,
            _ => panic!("revenue"),
        }),
        before.revenue + before_supply
    );

    let after = t.pool_client("USDC").get_sync_data(&key).state;
    let (read_supply, read_debt) = t.ctrl_client().get_account_positions(&debtor);
    assert!(read_supply.is_empty());
    assert!(read_debt.is_empty());
    assert_eq!(supply_shares(&t, supplier, &key), before_supplier_usdc);
    assert_eq!(supply_shares(&t, supplier, &eth_key), before_supplier_eth);
    assert_eq!(after.supplied, before.supplied);
    assert_eq!(after.revenue - before.revenue, before_supply);
    assert_eq!(before.borrowed - after.borrowed, before_debt);
    assert_eq!(after.cash, before.cash);
    assert_eq!(token.balance(&pool), before_token_balance);
    assert!(after.supply_index <= before.supply_index);
    let after_eth = t.pool_client("ETH").get_sync_data(&eth_key).state;
    assert_eq!(before_eth.borrowed - after_eth.borrowed, before_eth_debt);
    assert_eq!(after_eth.supplied, before_eth.supplied);
    assert_eq!(after_eth.revenue, before_eth.revenue);
    assert_eq!(after_eth.cash, before_eth.cash);
    assert_eq!(eth_token.balance(&eth.pool), before_eth_token_balance);
    assert!(after_eth.supply_index <= before_eth.supply_index);
}

#[test]
fn wasm_bad_debt_cleanup_after_accrual_reconciles_both_markets() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(BOB, "USDC", 100_000.0);
    t.supply(BOB, "ETH", 100.0);
    t.supply(ALICE, "USDC", 1_000.0);
    t.borrow(ALICE, "USDC", 500.0);
    t.borrow(ALICE, "ETH", 0.1);
    t.advance_time(30 * 24 * 60 * 60);
    t.set_price("ETH", usd(20_000));

    let debtor = t.resolve_account_id(ALICE);
    let usdc = t.resolve_market("USDC");
    let eth = t.resolve_market("ETH");
    let usdc_key = hub_asset(usdc.asset.clone());
    let eth_key = hub_asset(eth.asset.clone());
    let usdc_token = token::Client::new(&t.env, &usdc.asset);
    let eth_token = token::Client::new(&t.env, &eth.asset);
    let before_usdc = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let before_eth = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let before_usdc_tokens = usdc_token.balance(&usdc.pool);
    let before_eth_tokens = eth_token.balance(&eth.pool);
    let seized_usdc_supply = supply_shares(&t, debtor, &usdc_key);
    let seized_usdc_debt = debt_shares(&t, debtor, &usdc_key);
    let seized_eth_debt = debt_shares(&t, debtor, &eth_key);
    assert!(seized_usdc_supply > 0 && seized_usdc_debt > 0 && seized_eth_debt > 0);

    t.force_socialize_bad_debt_by_id(debtor);

    let after_usdc = t.pool_client("USDC").get_sync_data(&usdc_key).state;
    let after_eth = t.pool_client("ETH").get_sync_data(&eth_key).state;
    let (supply, debt) = t.ctrl_client().get_account_positions(&debtor);
    assert!(supply.is_empty() && debt.is_empty());
    assert_eq!(
        (after_usdc.revenue - before_usdc.revenue) - (after_usdc.supplied - before_usdc.supplied),
        seized_usdc_supply
    );
    assert_eq!(before_usdc.borrowed - after_usdc.borrowed, seized_usdc_debt);
    assert_eq!(before_eth.borrowed - after_eth.borrowed, seized_eth_debt);
    assert_eq!(after_usdc.cash, before_usdc.cash);
    assert_eq!(after_eth.cash, before_eth.cash);
    assert_eq!(usdc_token.balance(&usdc.pool), before_usdc_tokens);
    assert_eq!(eth_token.balance(&eth.pool), before_eth_tokens);
    assert!(after_usdc.borrow_index >= before_usdc.borrow_index);
    assert!(after_eth.borrow_index >= before_eth.borrow_index);
    assert!(after_usdc.last_timestamp > before_usdc.last_timestamp);
    assert!(after_eth.last_timestamp > before_eth.last_timestamp);
}

#[test]
fn wasm_gated_bad_debt_cleanup_reconciles_pool_without_tokens() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply(ALICE, "USDC", 10.0);
    t.borrow(ALICE, "ETH", 0.003);
    t.set_price("USDC", test_harness::usd_cents(1));

    let debtor = t.resolve_account_id(ALICE);
    let usdc = t.resolve_market("USDC");
    let key = hub_asset(usdc.asset.clone());
    let pool = usdc.pool.clone();
    let token = token::Client::new(&t.env, &usdc.asset);
    let eth = t.resolve_market("ETH");
    let eth_key = hub_asset(eth.asset.clone());
    let eth_token = token::Client::new(&t.env, &eth.asset);
    let before_eth = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let before_eth_token_balance = eth_token.balance(&eth.pool);
    let seized_eth_debt = debt_shares(&t, debtor, &eth_key);
    let before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let before_token_balance = token.balance(&pool);
    let seized_supply = supply_shares(&t, debtor, &key);
    assert!(seized_supply > 0);
    assert!(seized_eth_debt > 0);

    t.clean_bad_debt_for(ALICE);

    let after = t.pool_client("USDC").get_sync_data(&key).state;
    let (read_supply, read_debt) = t.ctrl_client().get_account_positions(&debtor);
    assert!(read_supply.is_empty());
    assert!(read_debt.is_empty());
    assert_eq!(after.revenue - before.revenue, seized_supply);
    assert_eq!(after.supplied, before.supplied);
    assert_eq!(after.cash, before.cash);
    assert_eq!(token.balance(&pool), before_token_balance);
    let after_eth = t.pool_client("ETH").get_sync_data(&eth_key).state;
    assert_eq!(before_eth.borrowed - after_eth.borrowed, seized_eth_debt);
    assert_eq!(after_eth.supplied, before_eth.supplied);
    assert_eq!(after_eth.revenue, before_eth.revenue);
    assert_eq!(after_eth.cash, before_eth.cash);
    assert_eq!(eth_token.balance(&eth.pool), before_eth_token_balance);
    assert!(after_eth.supply_index <= before_eth.supply_index);
}
