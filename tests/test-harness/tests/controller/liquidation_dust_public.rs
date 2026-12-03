//! Public-path liquidation dust reproductions across repayment and seizure.

use common::constants::{RAY, WAD};
use common::math::fp::{Ray, Wad};
use common::rates::position_value_floor;
use common::types::SeizeMode;
use soroban_sdk::vec;
use test_harness::{
    assert_contract_error, errors, eth_preset, hub_asset, map_try_ok_value, usd_cents, usdc_preset,
    wbtc_preset, xlm_preset, LendingTest, ALICE, BOB, LIQUIDATOR,
};

/// A positive pro-rata WBTC seizure below one base unit is dropped, while the
/// liquidator repays ETH and receives the material USDC collateral leg.
#[test]
fn subunit_collateral_leg_is_omitted_from_public_partial_liquidation() {
    let mut t = LendingTest::new().three_asset_usdc_eth_wbtc().build();
    t.supply(ALICE, "USDC", 10_000.0);
    t.supply_raw(ALICE, "WBTC", 1);
    t.borrow(ALICE, "ETH", 3.0);
    t.set_price("USDC", usd_cents(50));
    t.assert_liquidatable(ALICE);

    let account_id = t.resolve_account_id(ALICE);
    let eth = t.resolve_asset("ETH");
    let usdc = t.resolve_asset("USDC");
    let wbtc = t.resolve_asset("WBTC");
    let payment = 10_000_000i128; // One ETH at seven decimals.
    let payments = vec![&t.env, (hub_asset(eth.clone()), payment)];
    let estimate =
        t.ctrl_client()
            .get_liquidation_estimate(&account_id, &payments, &SeizeMode::Transfer);

    assert_eq!(estimate.seized_collaterals.len(), 1);
    assert_eq!(estimate.seized_collaterals.get_unchecked(0).asset, usdc);
    assert!(estimate.seized_collaterals.get_unchecked(0).amount > 0);
    assert!(estimate
        .seized_collaterals
        .iter()
        .all(|entry| entry.asset != wbtc));
    assert!(
        estimate.refunds.is_empty(),
        "the omitted WBTC share gets no refund"
    );
    assert_eq!(t.supply_balance_raw(ALICE, "WBTC"), 1);

    let liquidator = t.get_or_create_user(LIQUIDATOR);
    t.resolve_market("ETH")
        .token_admin
        .mint(&liquidator, &payment);
    let eth_before = t.token_balance_raw(LIQUIDATOR, "ETH");
    let usdc_before = t.token_balance_raw(LIQUIDATOR, "USDC");
    let wbtc_before = t.token_balance_raw(LIQUIDATOR, "WBTC");

    t.ctrl_client()
        .liquidate(&liquidator, &account_id, &payments, &SeizeMode::Transfer);

    assert_eq!(eth_before - t.token_balance_raw(LIQUIDATOR, "ETH"), payment);
    assert!(t.token_balance_raw(LIQUIDATOR, "USDC") > usdc_before);
    assert_eq!(t.token_balance_raw(LIQUIDATOR, "WBTC"), wbtc_before);
    assert_eq!(t.supply_balance_raw(ALICE, "WBTC"), 1);
}

/// A one-unit XLM debt accrues a tiny fractional residual after the borrower
/// repays one unit. Its full-close USD value floors to zero, yet liquidation
/// still pulls the liquidator's next one-unit XLM payment.
#[test]
fn zero_usd_debt_leg_still_pulls_one_unit_in_public_liquidation() {
    let mut t = LendingTest::new()
        .with_market(usdc_preset())
        .with_market(eth_preset())
        .with_market(xlm_preset())
        .with_market_params("XLM", |params| params.base_borrow_rate = RAY / 1_000)
        .build();
    t.supply(ALICE, "USDC", 10_000.0);
    t.borrow(ALICE, "ETH", 3.0);
    t.borrow_raw(ALICE, "XLM", 1);
    t.advance_time(1);
    t.repay_raw(ALICE, "XLM", 1);
    let account_id = t.resolve_account_id(ALICE);
    let xlm = t.resolve_asset("XLM");
    let xlm_debt = t
        .ctrl_client()
        .get_account_positions(&account_id)
        .1
        .get(hub_asset(xlm.clone()))
        .expect("subunit XLM debt remains")
        .scaled_amount;
    assert!(xlm_debt > 0);
    let xlm_index = t
        .pool_client("XLM")
        .get_sync_data(&hub_asset(xlm.clone()))
        .state
        .borrow_index;
    assert_eq!(
        position_value_floor(
            &t.env,
            Ray::from(xlm_debt),
            Ray::from(xlm_index),
            Wad::from(WAD / 10),
        )
        .raw(),
        0,
        "the residual debt has zero floor USD credit"
    );

    t.set_price("USDC", usd_cents(50));
    t.assert_liquidatable(ALICE);

    let eth = t.resolve_asset("ETH");
    let eth_payment = 10_000_000i128;
    let payments = vec![
        &t.env,
        (hub_asset(eth.clone()), eth_payment),
        (hub_asset(xlm.clone()), 1i128),
    ];
    let estimate =
        t.ctrl_client()
            .get_liquidation_estimate(&account_id, &payments, &SeizeMode::Transfer);
    assert_eq!(estimate.max_payment_wad, 2_000 * WAD);
    assert!(estimate.refunds.is_empty());

    let liquidator = t.get_or_create_user(LIQUIDATOR);
    t.resolve_market("ETH")
        .token_admin
        .mint(&liquidator, &eth_payment);
    t.resolve_market("XLM").token_admin.mint(&liquidator, &1);
    let xlm_before = t.token_balance_raw(LIQUIDATOR, "XLM");
    let usdc_before = t.token_balance_raw(LIQUIDATOR, "USDC");

    let dust_only = vec![&t.env, (hub_asset(xlm.clone()), 1i128)];
    let nft = position_nft::PositionNftClient::new(&t.env, &t.position_nft);
    let positions_before = nft.total_supply();
    let pool_cash_before = t
        .pool_client("XLM")
        .get_sync_data(&hub_asset(xlm.clone()))
        .state
        .cash;
    for mode in [SeizeMode::Transfer, SeizeMode::Credit(0)] {
        let estimate = t
            .ctrl_client()
            .get_liquidation_estimate(&account_id, &dust_only, &mode);
        assert!(estimate.seized_collaterals.is_empty());
        assert_eq!(estimate.max_payment_wad, 0);
        assert_eq!(estimate.refunds.len(), 1);
        let refund = estimate.refunds.get_unchecked(0);
        assert_eq!(refund.asset, xlm);
        assert_eq!(refund.amount, 1);
        assert_contract_error(
            map_try_ok_value(t.ctrl_client().try_liquidate(
                &liquidator,
                &account_id,
                &dust_only,
                &mode,
            )),
            errors::INVALID_PAYMENTS,
        );
        assert_eq!(t.token_balance_raw(LIQUIDATOR, "XLM"), xlm_before);
        assert_eq!(nft.total_supply(), positions_before);
        assert_eq!(
            t.pool_client("XLM")
                .get_sync_data(&hub_asset(xlm.clone()))
                .state
                .cash,
            pool_cash_before
        );
        assert_eq!(
            t.ctrl_client()
                .get_account_positions(&account_id)
                .1
                .get_unchecked(hub_asset(xlm.clone()))
                .scaled_amount,
            xlm_debt
        );
    }

    t.ctrl_client()
        .liquidate(&liquidator, &account_id, &payments, &SeizeMode::Transfer);

    assert_eq!(xlm_before - t.token_balance_raw(LIQUIDATOR, "XLM"), 1);
    assert!(
        !t.ctrl_client()
            .get_account_positions(&account_id)
            .1
            .contains_key(hub_asset(xlm)),
        "the paid dust debt is fully retired"
    );
    assert!(t.token_balance_raw(LIQUIDATOR, "USDC") > usdc_before);
}

/// Interest gives Alice's three-unit WBTC deposit a fractional unit. After a
/// three-unit exit, the remaining position displays as one unit half-up but
/// floors to zero. A later full seizure quotes one unit and pays zero gross.
#[test]
fn fractional_full_close_quotes_one_unit_but_pays_zero_publicly() {
    let mut t = LendingTest::new()
        .with_market(usdc_preset())
        .with_market(eth_preset())
        .with_market(wbtc_preset())
        .with_market_liquidity("WBTC", 0.0)
        .with_market_params("WBTC", |params| {
            params.base_borrow_rate = 3 * RAY / 2;
            params.slope1 = RAY / 10;
            params.slope2 = 3 * RAY / 20;
            params.slope3 = RAY / 4;
        })
        .build();
    t.supply(ALICE, "USDC", 10_000.0);
    t.supply_raw(ALICE, "WBTC", 3);
    t.supply(BOB, "USDC", 10_000.0);
    t.borrow_raw(BOB, "WBTC", 2);
    t.advance_time(60 * 24 * 60 * 60);
    t.repay_raw(BOB, "WBTC", 10);
    t.withdraw_raw(ALICE, "WBTC", 3);

    let account_id = t.resolve_account_id(ALICE);
    let wbtc = t.resolve_asset("WBTC");
    let wbtc_key = hub_asset(wbtc.clone());
    let wbtc_scaled = t
        .ctrl_client()
        .get_account_positions(&account_id)
        .0
        .get(wbtc_key.clone())
        .expect("fractional WBTC shares remain")
        .scaled_amount;
    let supply_index = t
        .pool_client("WBTC")
        .get_sync_data(&wbtc_key)
        .state
        .supply_index;
    let actual = Ray::from(wbtc_scaled).mul(&t.env, Ray::from(supply_index));
    assert_eq!(actual.to_asset(&t.env, 7), 1);
    assert_eq!(actual.to_asset_floor(&t.env, 7), 0);

    t.borrow(ALICE, "ETH", 3.0);
    t.set_price("USDC", usd_cents(50));
    t.assert_liquidatable(ALICE);
    let eth = t.resolve_asset("ETH");
    let payment = 30_000_000i128;
    let payments = vec![&t.env, (hub_asset(eth.clone()), payment)];
    let estimate =
        t.ctrl_client()
            .get_liquidation_estimate(&account_id, &payments, &SeizeMode::Transfer);
    let wbtc_quote = estimate
        .seized_collaterals
        .iter()
        .find(|entry| entry.asset == wbtc)
        .expect("the full-close plan quotes WBTC")
        .amount;
    assert_eq!(wbtc_quote, 1);

    let liquidator = t.get_or_create_user(LIQUIDATOR);
    t.resolve_market("ETH")
        .token_admin
        .mint(&liquidator, &payment);
    let before = t.token_balance_raw(LIQUIDATOR, "WBTC");
    t.ctrl_client()
        .liquidate(&liquidator, &account_id, &payments, &SeizeMode::Transfer);
    assert_eq!(t.token_balance_raw(LIQUIDATOR, "WBTC"), before);
    assert!(
        !t.ctrl_client()
            .get_account_positions(&account_id)
            .0
            .contains_key(wbtc_key),
        "the fractional WBTC shares are burned"
    );
}
