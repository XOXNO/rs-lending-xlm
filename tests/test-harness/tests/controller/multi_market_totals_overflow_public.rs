use common::constants::MAX_MARKET_VALUE_RAY;
use common::math::fp::{Ray, Wad};
use common::rates::position_value;
use common::types::SpokeAssetArgs;
use governance::op::AdminOperation;
use test_harness::presets::{
    AssetConfigPreset, MarketParamsPreset, MarketPreset, DEFAULT_ASSET_CONFIG,
    DEFAULT_MARKET_PARAMS,
};
use test_harness::{
    assert_contract_error, errors, hub_asset, map_try_ok_value, usd, LendingTest, ALICE,
    HARNESS_HUB, HARNESS_SPOKE, LIQUIDATOR,
};

const TOKEN: i128 = 1_000_000_000_000_000_000;
const YEAR_SECS: u64 = 31_556_926;

fn high_price_market(name: &'static str) -> MarketPreset {
    MarketPreset {
        name,
        decimals: 18,
        price_wad: usd(990_000_000),
        initial_liquidity: 0.0,
        config: AssetConfigPreset {
            loan_to_value: 9_000,
            liquidation_threshold: 9_500,
            liquidation_bonus: 500,
            ..DEFAULT_ASSET_CONFIG
        },
        params: MarketParamsPreset {
            max_borrow_rate: 2 * controller::constants::RAY,
            base_borrow_rate: 199 * controller::constants::RAY / 100,
            slope1: 0,
            slope2: 0,
            slope3: 0,
            ..DEFAULT_MARKET_PARAMS
        },
    }
}

#[test]
fn public_two_market_accrual_overflows_account_collateral_total() {
    let mut t = LendingTest::new()
        .with_market(high_price_market("HI1"))
        .with_market(high_price_market("HI2"))
        .build();

    let cap = common::validation::max_cap_for_decimals(18);
    for name in ["HI1", "HI2"] {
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
                ltv: 9_000,
                threshold: 9_500,
                bonus: 500,
                liquidation_fees: 1_200,
                supply_cap: cap,
                borrow_cap: cap,
            }),
        );
    }

    for name in ["HI1", "HI2"] {
        t.supply_raw(ALICE, name, 20_000_000_000 * TOKEN);
        t.borrow_raw(ALICE, name, 15_000_000_000 * TOKEN);
    }
    assert_eq!(
        t.total_collateral_raw(ALICE),
        usd(39_600_000_000_000_000_000)
    );
    assert_eq!(t.total_debt_raw(ALICE), usd(29_700_000_000_000_000_000));
    t.assert_healthy(ALICE);

    t.advance_and_sync_markets(YEAR_SECS, &["HI1", "HI2"]);

    let id = t.resolve_account_id(ALICE);
    let (supplies, borrows) = t.ctrl_client().get_account_positions(&id);
    let mut values = [0i128; 2];
    let mut debt_values = [0i128; 2];
    for (i, name) in ["HI1", "HI2"].iter().enumerate() {
        let key = hub_asset(t.resolve_asset(name));
        let shares = supplies.get(key.clone()).unwrap().scaled_amount;
        let state = t.pool_client(name).get_sync_data(&key).state;
        let market_value = Ray::from(state.supplied)
            .mul(&t.env, Ray::from(state.supply_index))
            .raw();
        assert!(market_value <= MAX_MARKET_VALUE_RAY);
        let borrowed_market_value = Ray::from(state.borrowed)
            .mul(&t.env, Ray::from(state.borrow_index))
            .raw();
        assert!(borrowed_market_value <= MAX_MARKET_VALUE_RAY);
        values[i] = position_value(
            &t.env,
            Ray::from(shares),
            Ray::from(state.supply_index),
            Wad::from(usd(990_000_000)),
        )
        .raw();
        assert!(values[i] > i128::MAX / 2 && values[i] < i128::MAX);
        let debt_shares = borrows.get(key).unwrap().scaled_amount;
        debt_values[i] = position_value(
            &t.env,
            Ray::from(debt_shares),
            Ray::from(state.borrow_index),
            Wad::from(usd(990_000_000)),
        )
        .raw();
        assert!(debt_values[i] > i128::MAX / 2 && debt_values[i] < i128::MAX);
    }
    assert!(values[0] > i128::MAX - values[1]);
    assert!(debt_values[0] > i128::MAX - debt_values[1]);

    assert_contract_error(
        map_try_ok_value(t.ctrl_client().try_get_total_collateral_usd(&id)),
        errors::MATH_OVERFLOW,
    );
    assert_contract_error(
        map_try_ok_value(t.ctrl_client().try_get_total_borrow_usd(&id)),
        errors::MATH_OVERFLOW,
    );
    assert_contract_error(
        t.try_liquidate(LIQUIDATOR, ALICE, "HI1", 1.0),
        errors::MATH_OVERFLOW,
    );
}
