use common::constants::RAY;
use soroban_sdk::token;
use test_harness::helpers::HARNESS_HUB;
use test_harness::wasm::read_wasm_artifact;
use test_harness::{LendingTest, ALICE, BOB};

/// A failed callback must roll back the preceding payout. The next successful
/// flash loan must start from the first loan's committed fee and cash totals.
#[test]
fn wasm_repeated_flash_loans_commit_fees_and_failed_callback_rolls_back() {
    const PRINCIPAL: i128 = 100 * 10_000_000;
    const FEE: i128 = 10_000_000; // 100 bps of 100 USDC

    let wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    let mut t = LendingTest::new()
        .standard_two_asset()
        .with_market_liquidity("USDC", 0.0)
        .with_market_config("USDC", |config| config.flashloan_fee = 100)
        .build_with_controller_wasm(&wasm);
    t.supply(ALICE, "USDC", 1_000.0);

    let account = t.resolve_account_id(ALICE);
    let positions = t.ctrl_client().get_account_positions(&account);
    let market = t.resolve_market("USDC");
    let asset = market.asset.clone();
    let pool = market.pool.clone();
    let token = token::Client::new(&t.env, &asset);
    let good = t.deploy_flash_loan_receiver();
    let bad = t.deploy_bad_flash_loan_receiver();

    for iteration in 0..2 {
        let before = t.pool_state_on_hub(HARNESS_HUB, "USDC");
        let pool_tokens_before = token.balance(&pool);
        let controller_tokens_before = token.balance(&t.controller);
        assert_eq!(pool_tokens_before, before.cash);
        assert_eq!(token.balance(&good), 0);

        if iteration == 1 {
            assert!(t.try_flash_loan(BOB, "USDC", 100.0, &bad).is_err());
            let rolled_back = t.pool_state_on_hub(HARNESS_HUB, "USDC");
            assert_eq!(rolled_back.supplied, before.supplied);
            assert_eq!(rolled_back.borrowed, before.borrowed);
            assert_eq!(rolled_back.revenue, before.revenue);
            assert_eq!(rolled_back.cash, before.cash);
            assert_eq!(rolled_back.supply_index, before.supply_index);
            assert_eq!(rolled_back.borrow_index, before.borrow_index);
            assert_eq!(token.balance(&pool), pool_tokens_before);
            assert_eq!(token.balance(&bad), 0);
        }

        t.try_flash_loan(BOB, "USDC", 100.0, &good)
            .expect("a funded and approved flash loan must complete");
        let after = t.pool_state_on_hub(HARNESS_HUB, "USDC");
        assert_eq!(after.cash - before.cash, FEE);
        assert_eq!(token.balance(&pool) - pool_tokens_before, FEE);
        assert_eq!(after.revenue - before.revenue, RAY);
        assert_eq!(after.supplied - before.supplied, RAY);
        assert_eq!(after.borrowed, before.borrowed);
        assert_eq!(after.supply_index, before.supply_index);
        assert_eq!(after.borrow_index, before.borrow_index);
        assert_eq!(token.balance(&good), 0);
        assert_eq!(token.balance(&t.controller), controller_tokens_before);
        assert_eq!(t.ctrl_client().get_account_positions(&account), positions);
        assert!(after.cash >= PRINCIPAL);
        assert_eq!(after.supplied, 1_000 * RAY + (iteration + 1) * RAY);
    }
}
