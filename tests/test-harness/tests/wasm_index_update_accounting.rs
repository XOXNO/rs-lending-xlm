use controller::types::ControllerKey;
use soroban_sdk::{token, Address};
use test_harness::helpers::HARNESS_HUB;
use test_harness::wasm::read_wasm_artifact;
use test_harness::LendingTest;

#[test]
fn index_update_changes_no_account_shares_cash_or_token_balances() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply("bob", "ETH", 50.0);
    t.supply("alice", "USDC", 100_000.0);
    t.borrow("alice", "ETH", 10.0);

    let alice = t.resolve_account_id("alice");
    let bob = t.resolve_account_id("bob");
    let alice_positions = t.ctrl_client().get_account_positions(&alice);
    let bob_positions = t.ctrl_client().get_account_positions(&bob);
    let eth_asset = t.resolve_asset("ETH");
    let usdc_asset = t.resolve_asset("USDC");
    let eth_pool = t.resolve_market("ETH").pool.clone();
    let usdc_pool = t.resolve_market("USDC").pool.clone();
    let alice_owner = t.get_account_owner(alice);
    let bob_owner = t.get_account_owner(bob);
    let balances = |t: &LendingTest| {
        let eth_token = token::Client::new(&t.env, &eth_asset);
        let usdc_token = token::Client::new(&t.env, &usdc_asset);
        (
            eth_token.balance(&eth_pool),
            eth_token.balance(&t.controller),
            eth_token.balance(&alice_owner),
            eth_token.balance(&bob_owner),
            usdc_token.balance(&usdc_pool),
            usdc_token.balance(&t.controller),
            usdc_token.balance(&alice_owner),
            usdc_token.balance(&bob_owner),
        )
    };
    let before_balances = balances(&t);
    let eth_before = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let usdc_before = t.pool_state_on_hub(HARNESS_HUB, "USDC");

    t.advance_time(30 * 24 * 60 * 60);
    t.update_indexes_for(&["ETH", "USDC"]);

    assert_eq!(
        t.ctrl_client().get_account_positions(&alice),
        alice_positions
    );
    assert_eq!(t.ctrl_client().get_account_positions(&bob), bob_positions);
    let eth_after = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let usdc_after = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    for (before, after) in [(eth_before, eth_after), (usdc_before, usdc_after)] {
        assert_eq!(after.borrowed, before.borrowed);
        assert_eq!(
            after.supplied - before.supplied,
            after.revenue - before.revenue
        );
        assert_eq!(after.cash, before.cash);
        assert!(after.supply_index >= before.supply_index);
        assert!(after.borrow_index >= before.borrow_index);
    }
    assert_eq!(balances(&t), before_balances);
}

#[test]
fn interleaved_repeated_index_key_matches_one_accrual_per_market() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let run = |keys: &[&str]| {
        let mut t = LendingTest::new()
            .standard_two_asset()
            .build_with_controller_wasm(&wasm);
        t.supply("bob", "ETH", 50.0);
        t.supply("alice", "USDC", 100_000.0);
        t.borrow("alice", "ETH", 10.0);
        let eth_asset = t.resolve_asset("ETH");
        let eth_pool = t.resolve_market("ETH").pool.clone();
        let usdc_asset = t.resolve_asset("USDC");
        let usdc_pool = t.resolve_market("USDC").pool.clone();
        let eth_balance_before = token::Client::new(&t.env, &eth_asset).balance(&eth_pool);
        let usdc_balance_before = token::Client::new(&t.env, &usdc_asset).balance(&usdc_pool);
        t.advance_time(30 * 24 * 60 * 60);
        t.update_indexes_for(keys);
        let eth_balance_after = token::Client::new(&t.env, &eth_asset).balance(&eth_pool);
        let usdc_balance_after = token::Client::new(&t.env, &usdc_asset).balance(&usdc_pool);
        assert_eq!(eth_balance_after, eth_balance_before);
        assert_eq!(usdc_balance_after, usdc_balance_before);
        let state_fields = |name| {
            let state = t.pool_state_on_hub(HARNESS_HUB, name);
            (
                state.supplied,
                state.borrowed,
                state.revenue,
                state.borrow_index,
                state.supply_index,
                state.last_timestamp,
                state.cash,
            )
        };
        (
            state_fields("ETH"),
            state_fields("USDC"),
            eth_balance_after,
            usdc_balance_after,
        )
    };

    assert_eq!(run(&["ETH", "USDC", "ETH"]), run(&["ETH", "USDC"]));
}

#[test]
fn revenue_claim_burns_protocol_shares_and_forwards_exact_tokens() {
    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .build_with_controller_wasm(&wasm);
    t.supply("bob", "ETH", 50.0);
    t.supply("alice", "USDC", 100_000.0);
    t.borrow("alice", "ETH", 10.0);
    t.advance_time(30 * 24 * 60 * 60);
    t.update_indexes_for(&["ETH"]);

    let alice = t.resolve_account_id("alice");
    let bob = t.resolve_account_id("bob");
    let alice_positions = t.ctrl_client().get_account_positions(&alice);
    let bob_positions = t.ctrl_client().get_account_positions(&bob);
    let eth = t.resolve_market("ETH");
    let token = token::Client::new(&t.env, &eth.asset);
    let accumulator: Address = t.env.as_contract(&t.controller, || {
        t.env
            .storage()
            .instance()
            .get(&ControllerKey::Accumulator)
            .unwrap()
    });
    let pool_before = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let pool_tokens_before = token.balance(&eth.pool);
    let controller_tokens_before = token.balance(&t.controller);
    let accumulator_tokens_before = token.balance(&accumulator);
    assert!(pool_before.revenue > 0);

    let claimed = t.claim_revenue("ETH");

    let pool_after = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    assert!(claimed > 0);
    assert_eq!(
        t.ctrl_client().get_account_positions(&alice),
        alice_positions
    );
    assert_eq!(t.ctrl_client().get_account_positions(&bob), bob_positions);
    assert_eq!(pool_after.borrowed, pool_before.borrowed);
    assert_eq!(
        pool_before.supplied - pool_after.supplied,
        pool_before.revenue - pool_after.revenue
    );
    assert_eq!(pool_before.cash - pool_after.cash, claimed);
    assert_eq!(pool_tokens_before - token.balance(&eth.pool), claimed);
    assert_eq!(token.balance(&t.controller), controller_tokens_before);
    assert_eq!(
        token.balance(&accumulator) - accumulator_tokens_before,
        claimed
    );

    let second_pool_before = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    let second_pool_tokens_before = token.balance(&eth.pool);
    let second_controller_tokens_before = token.balance(&t.controller);
    let second_accumulator_tokens_before = token.balance(&accumulator);
    let second_claimed = t.claim_revenue("ETH");
    let second_pool_after = t.pool_state_on_hub(HARNESS_HUB, "ETH");
    assert_eq!(second_claimed, 0);
    assert_eq!(second_pool_after.supplied, second_pool_before.supplied);
    assert_eq!(second_pool_after.borrowed, second_pool_before.borrowed);
    assert_eq!(second_pool_after.revenue, second_pool_before.revenue);
    assert_eq!(second_pool_after.cash, second_pool_before.cash);
    assert_eq!(
        second_pool_after.supply_index,
        second_pool_before.supply_index
    );
    assert_eq!(
        second_pool_after.borrow_index,
        second_pool_before.borrow_index
    );
    assert_eq!(
        second_pool_after.last_timestamp,
        second_pool_before.last_timestamp
    );
    assert_eq!(token.balance(&eth.pool), second_pool_tokens_before);
    assert_eq!(
        token.balance(&t.controller),
        second_controller_tokens_before
    );
    assert_eq!(
        token.balance(&accumulator),
        second_accumulator_tokens_before
    );
}
