use controller::constants::{RAY, SUPPLY_INDEX_FLOOR_RAW};
use test_harness::presets::{usdc_preset, xlm_preset};
use test_harness::{usd, LendingTest, ALICE, BOB, CAROL, DAVE, EVE, HARNESS_HUB};

/// Documents ADR-0012's positive-cash index-floor exception through public Controller calls.
/// The fixed XLM oracle band matches checked-in mainnet; price moves stay inside that band.
#[test]
fn three_mainnet_cap_defaults_leave_cash_first_come_at_index_floor() {
    let mut t = LendingTest::new()
        .with_market(usdc_preset())
        .with_market(xlm_preset())
        .with_market_liquidity("USDC", 0.0)
        .with_market_liquidity("XLM", 0.0)
        .build();
    t.seed_sanity_band("XLM", usd(1) / 20, usd(1));

    t.supply(BOB, "USDC", 50_000.0);
    t.supply(CAROL, "USDC", 50_000.0);

    // Each draw uses 95% of the then-current USDC claims. Each owner-gated
    // cleanup moves XLM deposit shares to revenue and socializes USDC debt.
    for (borrower, amount, collateral, expected_cash, expected_index) in [
        (ALICE, 95_000.0, 1_300_000.0, 50_000_000_000, RAY / 20),
        (DAVE, 4_750.0, 65_000.0, 2_500_000_000, RAY / 400),
        (EVE, 237.5, 3_300.0, 125_000_000, SUPPLY_INDEX_FLOOR_RAW),
    ] {
        t.set_price_keeping_sanity_band("XLM", usd(1) / 10);
        t.supply(borrower, "XLM", collateral);
        t.borrow(borrower, "USDC", amount);
        t.set_price_keeping_sanity_band("XLM", usd(1) / 20);
        t.force_socialize_bad_debt_by_id(t.resolve_account_id(borrower));

        let state = t.pool_state_on_hub(HARNESS_HUB, "USDC");
        assert_eq!(state.cash, expected_cash);
        assert_eq!(state.borrowed, 0);
        assert_eq!(state.supply_index, expected_index);
    }

    let state = t.pool_state_on_hub(HARNESS_HUB, "USDC");
    assert_eq!(state.supplied, 100_000 * RAY);
    assert_eq!(state.cash, 125_000_000); // 12.5 USDC
    assert_eq!(state.supply_index, SUPPLY_INDEX_FLOOR_RAW);
    assert_eq!(t.supply_balance_raw(BOB, "USDC"), 500_000_000); // 50 USDC
    assert_eq!(t.supply_balance_raw(CAROL, "USDC"), 500_000_000);

    // With no debt, exit utilization passes. Cash goes to the first supplier.
    let bob_before = t.token_balance_raw(BOB, "USDC");
    t.withdraw_raw(BOB, "USDC", 125_000_000);
    assert_eq!(t.token_balance_raw(BOB, "USDC") - bob_before, 125_000_000);
    assert_eq!(t.pool_state_on_hub(HARNESS_HUB, "USDC").cash, 0);
    assert!(t.try_withdraw_raw(CAROL, "USDC", 1).is_err());
}
