use common::types::{AccountPositionRaw, ControllerKey, DebtPositionRaw, HubAssetKey};
use soroban_sdk::{token, Map};
use test_harness::helpers::{hub_asset, HARNESS_HUB};
use test_harness::wasm::read_wasm_artifact;
use test_harness::{LendingTest, ALICE};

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

#[test]
fn wasm_supply_borrow_repay_withdraw_reconcile_each_commit() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    let usdc = t.resolve_market("USDC");
    let usdc_key = hub_asset(usdc.asset.clone());
    let usdc_token = token::Client::new(&t.env, &usdc.asset);
    let usdc_pool = usdc.pool.clone();
    let eth = t.resolve_market("ETH");
    let eth_key = hub_asset(eth.asset.clone());
    let eth_token = token::Client::new(&t.env, &eth.asset);
    let eth_pool = eth.pool.clone();

    let usdc_before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let usdc_balance_before = usdc_token.balance(&usdc_pool);
    t.supply(ALICE, "USDC", 10_000.0);
    let account = t.resolve_account_id(ALICE);
    let usdc_after_supply = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let supplied = supply_shares(&t, account, &usdc_key);
    assert!(supplied > 0);
    assert_eq!(usdc_after_supply.supplied - usdc_before.supplied, supplied);
    assert_eq!(
        usdc_after_supply.cash - usdc_before.cash,
        usdc_token.balance(&usdc_pool) - usdc_balance_before
    );

    let eth_before = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let eth_balance_before = eth_token.balance(&eth_pool);
    t.borrow(ALICE, "ETH", 1.0);
    let eth_after_borrow = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let borrowed = debt_shares(&t, account, &eth_key);
    assert!(borrowed > 0);
    assert_eq!(eth_after_borrow.borrowed - eth_before.borrowed, borrowed);
    assert_eq!(
        eth_before.cash - eth_after_borrow.cash,
        eth_balance_before - eth_token.balance(&eth_pool)
    );
    assert_eq!(supply_shares(&t, account, &usdc_key), supplied);

    let eth_balance_before_repay = eth_token.balance(&eth_pool);
    t.repay(ALICE, "ETH", 0.4);
    let eth_after_repay = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let debt_after_repay = debt_shares(&t, account, &eth_key);
    assert!(debt_after_repay < borrowed);
    assert_eq!(
        eth_after_borrow.borrowed - eth_after_repay.borrowed,
        borrowed - debt_after_repay
    );
    assert_eq!(
        eth_after_repay.cash - eth_after_borrow.cash,
        eth_token.balance(&eth_pool) - eth_balance_before_repay
    );
    assert_eq!(supply_shares(&t, account, &usdc_key), supplied);

    let usdc_balance_before_withdraw = usdc_token.balance(&usdc_pool);
    t.withdraw(ALICE, "USDC", 1_000.0);
    let usdc_after_withdraw = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    let supply_after_withdraw = supply_shares(&t, account, &usdc_key);
    assert!(supply_after_withdraw < supplied);
    assert_eq!(
        usdc_after_supply.supplied - usdc_after_withdraw.supplied,
        supplied - supply_after_withdraw
    );
    assert_eq!(
        usdc_after_supply.cash - usdc_after_withdraw.cash,
        usdc_balance_before_withdraw - usdc_token.balance(&usdc_pool)
    );
    assert_eq!(debt_shares(&t, account, &eth_key), debt_after_repay);
}
