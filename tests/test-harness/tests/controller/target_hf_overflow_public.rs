use common::types::{PriceKey, SpokeAssetArgs};
use governance::op::{AdminOperation, SpokeLiquidationCurveArgs};
use test_harness::presets::{
    AssetConfigPreset, MarketPreset, DEFAULT_ASSET_CONFIG, DEFAULT_MARKET_PARAMS,
};
use test_harness::{
    assert_contract_error, errors, usd, LendingTest, ALICE, BOB, HARNESS_HUB, HARNESS_SPOKE,
    LIQUIDATOR,
};

const TOKEN: i128 = 1_000_000_000_000_000_000;

fn huge_market(name: &'static str, collateral: bool) -> MarketPreset {
    let config = if collateral {
        AssetConfigPreset {
            loan_to_value: 8_700,
            liquidation_threshold: 9_000,
            liquidation_bonus: 500,
            ..DEFAULT_ASSET_CONFIG
        }
    } else {
        DEFAULT_ASSET_CONFIG
    };
    MarketPreset {
        name,
        decimals: 18,
        price_wad: usd(950_000_000),
        initial_liquidity: 0.0,
        config,
        params: DEFAULT_MARKET_PARAMS,
    }
}

#[test]
fn public_liquidation_reaches_target_hf_multiplication_overflow() {
    let mut t = LendingTest::new()
        .with_market(huge_market("HCA", true))
        .with_market(huge_market("HCB", true))
        .with_market(huge_market("HDEBT", false))
        .build();

    let cap = common::validation::max_cap_for_decimals(18);
    for (name, ltv, threshold) in [
        ("HCA", 8_700, 9_000),
        ("HCB", 8_700, 9_000),
        ("HDEBT", 7_500, 8_000),
    ] {
        t.gov_client().execute_immediate(
            &t.admin(),
            &AdminOperation::EditAssetInSpoke(SpokeAssetArgs {
                hub_id: HARNESS_HUB,
                asset: t.resolve_asset(name),
                spoke_id: HARNESS_SPOKE,
                can_collateral: true,
                can_borrow: true,
                paused: false,
                frozen: false,
                no_seize: false,
                ltv,
                threshold,
                bonus: 500,
                liquidation_fees: 1_200,
                supply_cap: cap,
                borrow_cap: cap,
            }),
        );
    }

    for name in ["HCA", "HCB"] {
        let asset = t.resolve_asset(name);
        let key = PriceKey::Token(asset.clone());
        let mut oracle = t.price_agg_client().oracle(&key).unwrap();
        oracle.min_sanity_price_wad = usd(810_000_000);
        oracle.max_sanity_price_wad = usd(990_000_000);
        t.configure_market_oracle(&asset, &oracle);
    }
    t.gov_client().execute_immediate(
        &t.admin(),
        &AdminOperation::SetSpokeLiquidationCurve(SpokeLiquidationCurveArgs {
            spoke_id: HARNESS_SPOKE,
            target_hf_wad: 10 * controller::constants::WAD,
            hf_for_max_bonus_wad: controller::constants::WAD * 9 / 10,
            liquidation_bonus_factor_bps: 10_000,
        }),
    );

    t.supply_raw(BOB, "HDEBT", 21_100_000_000 * TOKEN);
    t.supply_raw(ALICE, "HCA", 12_000_000_000 * TOKEN);
    t.supply_raw(ALICE, "HCB", 12_000_000_000 * TOKEN);
    t.borrow_raw(ALICE, "HDEBT", 20_000_000_000 * TOKEN);
    assert_eq!(t.total_debt_raw(ALICE), usd(19_000_000_000_000_000_000));
    t.assert_healthy(ALICE);

    t.set_price_keeping_sanity_band("HCA", usd(840_000_000));
    t.set_price_keeping_sanity_band("HCB", usd(840_000_000));
    t.assert_liquidatable(ALICE);
    assert!(t.total_collateral_raw(ALICE) > t.total_debt_raw(ALICE));
    assert!(t.total_debt_raw(ALICE) > i128::MAX / 10);

    assert_contract_error(
        t.try_liquidate(LIQUIDATOR, ALICE, "HDEBT", 1.0),
        errors::MATH_OVERFLOW,
    );
}
