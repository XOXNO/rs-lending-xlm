use super::*;
use crate::constants::{
    BAD_DEBT_USD_THRESHOLD, DEFAULT_HF_FOR_MAX_BONUS_WAD, DEFAULT_LIQUIDATION_BONUS_FACTOR_BPS,
    DEFAULT_LIQUIDATION_TARGET_HF_WAD, DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD,
    MAX_REASONABLE_PRICE_WAD, POSITION_LIMIT_MAX, WAD,
};
use crate::positions::liquidation::curve::{
    calculate_linear_bonus_with_target, max_hf_preserving_bonus_bps, HfPreservingBonusCap,
};
use crate::Controller;
use common::constants::{BPS, RAY};
use common::types::SpokeConfig;
use common::types::{
    AccountPositionRaw, DebtPositionRaw, MarketIndexRaw, PositionLimits, PositionMode, PriceFeedRaw,
};
use soroban_sdk::testutils::Address as _;
use soroban_sdk::{vec, Address};

fn default_spoke_config() -> SpokeConfig {
    SpokeConfig {
        is_deprecated: false,
        liquidation_target_hf_wad: DEFAULT_LIQUIDATION_TARGET_HF_WAD,
        hf_for_max_bonus_wad: DEFAULT_HF_FOR_MAX_BONUS_WAD,
        liquidation_bonus_factor_bps: DEFAULT_LIQUIDATION_BONUS_FACTOR_BPS,
    }
}

fn clamped_hf_preserving_bonus_bps(env: &Env, snap: &LiquidationSnapshot) -> Option<Bps> {
    max_hf_preserving_bonus_bps(env, snap).map(HfPreservingBonusCap::clamped)
}

fn feed_raw() -> PriceFeedRaw {
    PriceFeedRaw {
        price_wad: WAD,
        asset_decimals: 7,
        timestamp: 0,
    }
}

fn single_price(env: &Env, asset: &Address) -> Map<Address, PriceFeedRaw> {
    let mut prices = Map::new(env);
    prices.set(asset.clone(), feed_raw());
    prices
}

fn index_raw() -> MarketIndexRaw {
    MarketIndexRaw {
        borrow_index: RAY,
        supply_index: RAY,
    }
}

fn hub_key(env: &Env) -> HubAssetKey {
    HubAssetKey {
        hub_id: 0,
        asset: Address::generate(env),
    }
}

fn repay_entry(env: &Env, amount: i128, usd_wad: i128) -> RepayEntry {
    RepayEntry {
        hub_asset: hub_key(env),
        amount,
        usd_wad,
        feed: feed_raw(),
        market_index: index_raw(),
    }
}

fn seize_entry(env: &Env, amount: i128, protocol_fee: i128) -> SeizeEntry {
    SeizeEntry {
        hub_asset: hub_key(env),
        amount,
        protocol_fee,
        // Credit-mode fields. These fixtures exercise the asset-unit pair.
        scaled_amount: amount,
        bonus_scaled: 0,
        liquidation_fees: 0,
        feed: feed_raw(),
        market_index: index_raw(),
    }
}

fn plan_with(env: &Env, repay_usd: i128, seized: Vec<SeizeEntry>) -> LiquidationPlan {
    let mut repaid = Vec::new(env);
    repaid.push_back(repay_entry(env, 3, 3 * WAD));
    repaid.push_back(repay_entry(env, 2, 2 * WAD));
    LiquidationPlan {
        repayment: NormalizedRepaymentPlan {
            repaid,
            refunds: Vec::new(env),
            repay_usd: Wad::from(repay_usd),
            bonus: Bps::from(0i128),
            full_close: false,
            repays_all_debt: false,
            seize_all: false,
        },
        seized,
    }
}

fn empty_account(env: &Env) -> Account {
    Account {
        owner: Address::generate(env),
        spoke_id: 1,
        mode: PositionMode::Normal,
        supply_positions: Map::new(env),
        borrow_positions: Map::new(env),
    }
}

#[test]
fn zero_share_credit_does_not_consume_a_receiver_position_slot() {
    use crate::positions::liquidation::apply::require_credit_position_limit;
    use crate::storage;

    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let mut receiver = empty_account(&env);
    receiver.supply_positions.set(
        hub_key(&env),
        AccountPositionRaw {
            scaled_amount: 1,
            liquidation_threshold: 0,
            liquidation_bonus: 0,
            loan_to_value: 0,
            liquidation_fees: 0,
        },
    );

    let mut zero_credit = seize_entry(&env, 1, 1);
    zero_credit.bonus_scaled = 1;
    zero_credit.liquidation_fees = 9_999;
    let plan = plan_with(&env, 5 * WAD, vec![&env, zero_credit.clone()]);
    assert_eq!(plan.seized.get_unchecked(0).protocol_fee, 1);
    plan.validate(&env);
    assert_eq!(
        split_seized_shares(
            &env,
            Ray::from(zero_credit.scaled_amount),
            Ray::from(zero_credit.bonus_scaled),
            zero_credit.liquidation_fees,
        )
        .1,
        Ray::ZERO,
    );

    env.as_contract(&contract, || {
        storage::set_position_limits(
            &env,
            &PositionLimits {
                max_supply_positions: 1,
                max_borrow_positions: 1,
            },
        );

        require_credit_position_limit(
            &env,
            &receiver,
            &vec![&env, zero_credit],
            false,
            &mut Context::new_view(&env),
        );
    });
}

fn repayment_fixture(env: &Env) -> (Address, HubAssetKey, Account) {
    let contract = env.register(Controller, (Address::generate(env),));
    let asset = Address::generate(env);

    let hub_asset = HubAssetKey {
        hub_id: 0,
        asset: asset.clone(),
    };
    let mut borrow_positions = Map::new(env);
    borrow_positions.set(
        hub_asset.clone(),
        DebtPositionRaw {
            scaled_amount: Ray::from_asset(env, 500_0000000, 7).raw(),
        },
    );
    let account = Account {
        owner: Address::generate(env),
        spoke_id: 1,
        mode: PositionMode::Normal,
        supply_positions: Map::new(env),
        borrow_positions,
    };

    (contract, hub_asset, account)
}

fn seize_fixture(env: &Env, fees_bps: u32) -> (Address, HubAssetKey, Account) {
    let contract = env.register(Controller, (Address::generate(env),));
    let asset = Address::generate(env);

    let hub_asset = HubAssetKey {
        hub_id: 0,
        asset: asset.clone(),
    };
    let mut supply_positions = Map::new(env);
    supply_positions.set(
        hub_asset.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(env, 10_000_000_000, 7).raw(),
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: fees_bps,
        },
    );
    let account = Account {
        owner: Address::generate(env),
        spoke_id: 1,
        mode: PositionMode::Normal,
        supply_positions,
        borrow_positions: Map::new(env),
    };

    (contract, hub_asset, account)
}

fn plan_for_seizure(env: &Env, repay_usd_raw: i128, bonus_bps: i128) -> NormalizedRepaymentPlan {
    NormalizedRepaymentPlan {
        repaid: Vec::new(env),
        refunds: Vec::new(env),
        repay_usd: Wad::from(repay_usd_raw),
        bonus: Bps::from(bonus_bps),
        full_close: false,
        repays_all_debt: false,
        seize_all: false,
    }
}

fn run_seizure(env: &Env, fees_bps: u32, repay_usd_raw: i128, bonus_bps: i128) -> Vec<SeizeEntry> {
    let (contract, hub_asset, account) = seize_fixture(env, fees_bps);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(env);
        cache.set_prices(single_price(env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());
        let plan = plan_for_seizure(env, repay_usd_raw, bonus_bps);
        calculate_seized_collateral(env, &account, Wad::from(1_000 * WAD), &plan, &mut cache).0
    })
}

#[test]
fn a_positive_dust_collateral_balance_with_zero_usd_value_seizes_nothing() {
    let env = Env::default();
    let (contract, key, mut account) = seize_fixture(&env, 0);
    account.supply_positions.set(
        key.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(&env, 1, 18).raw(),
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 0,
        },
    );

    let (seized, unseized) = env.as_contract(&contract, || {
        let mut prices = Map::new(&env);
        prices.set(
            key.asset.clone(),
            PriceFeedRaw {
                price_wad: 1,
                asset_decimals: 18,
                timestamp: 0,
            },
        );
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&key, &index_raw());
        calculate_seized_collateral(
            &env,
            &account,
            Wad::ZERO,
            &plan_for_seizure(&env, WAD, 500),
            &mut cache,
        )
    });

    assert!(seized.is_empty());
    assert_eq!(unseized, Wad::ZERO);
}

#[test]
fn a_dust_repayment_without_a_seizure_is_fully_refunded() {
    use crate::positions::liquidation::plan::build_liquidation_plan;
    use crate::storage;

    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let collateral = hub_key(&env);
    let debt = hub_key(&env);
    let zero_usd_debt = hub_key(&env);
    let mut account = empty_account(&env);
    account.supply_positions.set(
        collateral.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(&env, 1, 18).raw(),
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 0,
        },
    );
    account.borrow_positions.set(
        debt.clone(),
        DebtPositionRaw {
            scaled_amount: Ray::from_asset(&env, 6, 18).raw(),
        },
    );
    account.borrow_positions.set(
        zero_usd_debt.clone(),
        DebtPositionRaw {
            scaled_amount: Ray::from_asset(&env, 1, 18).raw(),
        },
    );

    let (zero_only, mixed) = env.as_contract(&contract, || {
        storage::set_spoke(&env, account.spoke_id, &default_spoke_config());
        let mut prices = Map::new(&env);
        prices.set(
            collateral.asset.clone(),
            PriceFeedRaw {
                price_wad: 3 * WAD,
                asset_decimals: 18,
                timestamp: 0,
            },
        );
        prices.set(
            debt.asset.clone(),
            PriceFeedRaw {
                price_wad: WAD,
                asset_decimals: 18,
                timestamp: 0,
            },
        );
        prices.set(
            zero_usd_debt.asset.clone(),
            PriceFeedRaw {
                price_wad: 1,
                asset_decimals: 18,
                timestamp: 0,
            },
        );
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&collateral, &index_raw());
        cache.put_market_index(&debt, &index_raw());
        cache.put_market_index(&zero_usd_debt, &index_raw());
        let zero_only = build_liquidation_plan(
            &env,
            &account,
            &vec![&env, (zero_usd_debt.clone(), 1)],
            &mut cache,
        );
        let mixed = build_liquidation_plan(
            &env,
            &account,
            &vec![&env, (debt.clone(), 1), (zero_usd_debt.clone(), 1)],
            &mut cache,
        );
        (zero_only, mixed)
    });

    for (plan, expected_refunds) in [(zero_only, 1), (mixed, 2)] {
        assert!(plan.seized.is_empty());
        assert_eq!(plan.repayment.repay_usd, Wad::ZERO);
        assert!(plan.repayment.repaid.is_empty());
        assert!(!plan.repayment.full_close);
        assert!(!plan.repayment.repays_all_debt);
        assert!(!plan.repayment.seize_all);
        assert_eq!(plan.repayment.refunds.len(), expected_refunds);
        assert!(plan
            .repayment
            .refunds
            .iter()
            .any(|refund| refund.asset == zero_usd_debt.asset && refund.amount == 1));
        if expected_refunds == 2 {
            assert!(plan
                .repayment
                .refunds
                .iter()
                .any(|refund| refund.asset == debt.asset && refund.amount == 1));
        }
    }
}

fn low_decimal_whole_unit_quote_with_debt(
    env: &Env,
    collateral_scaled: i128,
    debt_usd: i128,
) -> Wad {
    let contract = env.register(Controller, (Address::generate(env),));
    let collateral = hub_key(env);
    let debt = hub_key(env);
    let collateral_usd = collateral_scaled / (RAY / WAD);
    let mut account = empty_account(env);
    account.supply_positions.set(
        collateral.clone(),
        AccountPositionRaw {
            scaled_amount: collateral_scaled,
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 0,
        },
    );
    account.borrow_positions.set(
        debt.clone(),
        DebtPositionRaw {
            scaled_amount: Ray::from_asset(env, debt_usd / (WAD / 10_000_000), 7).raw(),
        },
    );

    let quote = Wad::from(1);
    env.as_contract(&contract, || {
        let mut prices = Map::new(env);
        prices.set(
            collateral.asset.clone(),
            PriceFeedRaw {
                price_wad: WAD,
                asset_decimals: 2,
                timestamp: 0,
            },
        );
        prices.set(debt.asset.clone(), feed_raw());
        let mut cache = Context::new_view(env);
        cache.set_prices(prices);
        cache.put_market_index(&collateral, &index_raw());
        cache.put_market_index(&debt, &index_raw());
        whole_unit_repayment(
            env,
            &account,
            &snap(
                debt_usd,
                collateral_usd,
                collateral_usd * 8 / 10,
                8 * WAD / 10,
                collateral_usd * 8 / 10 * WAD / debt_usd,
            ),
            quote,
            Bps::from(500i128),
            &mut cache,
        )
    })
}

fn low_decimal_whole_unit_quote(env: &Env, collateral_scaled: i128) -> Wad {
    let collateral_usd = collateral_scaled / (RAY / WAD);
    low_decimal_whole_unit_quote_with_debt(env, collateral_scaled, collateral_usd * 9 / 10)
}

#[test]
fn whole_unit_repayment_keeps_the_quote_when_collateral_holds_less_than_one_unit() {
    let env = Env::default();
    let half_unit = Ray::from_asset(&env, 1, 2).raw() / 2;
    assert_eq!(Ray::from(half_unit).to_asset_floor(&env, 2), 0);

    assert_eq!(low_decimal_whole_unit_quote(&env, half_unit), Wad::from(1));
}

#[test]
fn whole_unit_repayment_raises_the_quote_at_exactly_one_native_unit() {
    let env = Env::default();
    let one_unit = Ray::from_asset(&env, 1, 2).raw();
    assert_eq!(Ray::from(one_unit).to_asset_floor(&env, 2), 1);

    assert_eq!(
        low_decimal_whole_unit_quote(&env, one_unit),
        Wad::from(9_000_000_000_000_000i128)
    );
}

#[test]
fn whole_unit_repayment_includes_the_margin_when_one_unit_is_only_a_partial_close() {
    let env = Env::default();
    let one_unit = Ray::from_asset(&env, 1, 2).raw();
    let debt_usd = WAD / 10;
    let unit_usd = WAD / 100;
    let margin = (unit_usd / 1_000_000).max(1);
    let expected = Wad::from(unit_usd + margin).div_ceil(&env, Wad::from(WAD * 10_500 / 10_000));

    assert_eq!(
        low_decimal_whole_unit_quote_with_debt(&env, one_unit, debt_usd),
        expected,
    );
}

#[test]
fn insolvent_low_decimal_collateral_uses_only_the_backed_quote() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let collateral = hub_key(&env);
    let debt = hub_key(&env);
    let collateral_usd = WAD / 100;
    let debt_usd = WAD / 50;
    let mut account = empty_account(&env);
    account.supply_positions.set(
        collateral.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(&env, 1, 2).raw(),
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 0,
        },
    );
    account.borrow_positions.set(
        debt.clone(),
        DebtPositionRaw {
            scaled_amount: Ray::from_asset(&env, debt_usd, 18).raw(),
        },
    );

    env.as_contract(&contract, || {
        let mut prices = Map::new(&env);
        prices.set(
            collateral.asset.clone(),
            PriceFeedRaw {
                price_wad: WAD,
                asset_decimals: 2,
                timestamp: 0,
            },
        );
        prices.set(
            debt.asset.clone(),
            PriceFeedRaw {
                price_wad: WAD,
                asset_decimals: 18,
                timestamp: 0,
            },
        );
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&collateral, &index_raw());
        cache.put_market_index(&debt, &index_raw());

        let s = snap(
            debt_usd,
            collateral_usd,
            collateral_usd * 8 / 10,
            8 * WAD / 10,
            4 * WAD / 10,
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());
        let (backed_quote, _) = estimate_liquidation_amount(&env, &s, bounds, &curve);
        let plan = normalize_repayment_plan(
            &env,
            &account,
            &vec![&env, (debt, debt_usd)],
            &s,
            bounds,
            &curve,
            &mut cache,
        );

        assert_eq!(
            backed_quote,
            Wad::from(collateral_usd).div_floor(&env, Wad::from(WAD * 10_500 / 10_000))
        );
        assert_eq!(plan.repay_usd, backed_quote);
        assert!(!plan.full_close);
    });
}

#[test]
fn minimum_borrowable_decimals_do_not_quantize_partial_seizure_shares() {
    let env = Env::default();
    let (contract, key, mut account) = seize_fixture(&env, 0);
    account.supply_positions.set(
        key.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(
                &env,
                10_i128.pow(MIN_BORROWABLE_ASSET_DECIMALS),
                MIN_BORROWABLE_ASSET_DECIMALS,
            )
            .raw(),
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 0,
        },
    );
    let seized = env.as_contract(&contract, || {
        let mut prices = Map::new(&env);
        prices.set(
            key.asset.clone(),
            PriceFeedRaw {
                price_wad: 3 * WAD,
                asset_decimals: MIN_BORROWABLE_ASSET_DECIMALS,
                timestamp: 0,
            },
        );
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&key, &index_raw());
        calculate_seized_collateral(
            &env,
            &account,
            Wad::from(3 * WAD),
            &plan_for_seizure(&env, WAD, 0),
            &mut cache,
        )
        .0
    });

    let entry = seized.get_unchecked(0);
    assert_eq!(entry.amount, 10_i128.pow(MIN_BORROWABLE_ASSET_DECIMALS) / 3);
    assert_eq!(
        entry.scaled_amount,
        Wad::from(WAD).div(&env, Wad::from(3 * WAD)).raw() * (RAY / WAD),
    );
}

#[test]
fn exactly_held_fractional_low_decimal_shares_are_a_full_close() {
    let env = Env::default();
    let (contract, key, mut account) = seize_fixture(&env, 0);
    let held_scaled = Ray::from_asset(&env, 5, 2).raw() / 2;
    account.supply_positions.set(
        key.clone(),
        AccountPositionRaw {
            scaled_amount: held_scaled,
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 0,
        },
    );
    let seized = env.as_contract(&contract, || {
        let mut prices = Map::new(&env);
        prices.set(
            key.asset.clone(),
            PriceFeedRaw {
                price_wad: WAD,
                asset_decimals: 2,
                timestamp: 0,
            },
        );
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&key, &index_raw());
        calculate_seized_collateral(
            &env,
            &account,
            Wad::from(WAD / 40),
            &plan_for_seizure(&env, WAD / 40, 0),
            &mut cache,
        )
        .0
    });

    let entry = seized.get_unchecked(0);
    assert_eq!(entry.scaled_amount, held_scaled);
    assert_eq!(entry.amount, 3);
}

/// With one raw unit at about 1e-11 USD per token and a $5 whole-debt quote, the requested
/// token amount upscales past i128. The seizure then saturates to the held balance with no
/// bonus and does not overflow.
#[test]
fn a_dust_priced_leg_saturates_the_seizure_to_the_held_balance() {
    let env = Env::default();
    let leg = LegSpec {
        amount: 1,
        price_wad: 10_000_000,
        ..LegSpec::mainnet_xlm(1)
    };
    let e = single_leg(&env, leg, 5 * WAD, 500).get_unchecked(0);
    assert_eq!(
        (e.amount, e.scaled_amount, e.bonus_scaled, e.protocol_fee),
        (1, Ray::from_asset(&env, 1, 7).raw(), 0, 0)
    );
}

/// A held balance just under i128::MAX RAY against a saturated request must not
/// read a bonus off the saturation ceiling.
#[test]
fn a_saturated_request_below_principal_pays_no_bonus_or_fee() {
    let env = Env::default();
    let leg = LegSpec {
        amount: 1_650_000_000_000_000_000,
        price_wad: 10_000_000,
        bonus_bps: 500,
        ..LegSpec::mainnet_xlm(1)
    };
    let e = single_leg(&env, leg, 5 * WAD, 500).get_unchecked(0);
    assert_eq!(e.amount, 1_650_000_000_000_000_000);
    assert_eq!((e.bonus_scaled, e.protocol_fee), (0, 0));
}

fn stroops(tokens: i128) -> i128 {
    tokens * 10_000_000
}

fn snap(
    debt: i128,
    collateral: i128,
    weighted: i128,
    proportion: i128,
    hf: i128,
) -> LiquidationSnapshot {
    LiquidationSnapshot {
        total_debt: Wad::from(debt),
        total_collateral: Wad::from(collateral),
        weighted_collateral: Wad::from(weighted),
        proportion_seized: Wad::from(proportion),
        hf: Wad::from(hf),
    }
}

#[test]
fn unscale_borrow_ceil_uses_pool_full_close_ceiling() {
    let env = Env::default();
    let position = DebtPosition {
        scaled_amount: Ray::from(RAY + RAY * 4 / 10),
    };

    assert_eq!(
        position.scaled_amount.mul(&env, Ray::ONE).to_asset(&env, 0),
        1
    );
    assert_eq!(
        unscale_borrow_ceil(&env, position.scaled_amount, Ray::ONE, 0),
        2
    );
}

#[test]
fn liquidation_plan_validate_accepts_consistent_plan() {
    let env = Env::default();
    let mut seized = Vec::new(&env);
    seized.push_back(seize_entry(&env, 10, 10));
    seized.push_back(seize_entry(&env, 1, 0));
    plan_with(&env, 5 * WAD, seized).validate(&env);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn liquidation_plan_validate_rejects_repay_sum_mismatch() {
    let env = Env::default();
    let mut seized = Vec::new(&env);
    seized.push_back(seize_entry(&env, 10, 0));
    plan_with(&env, 5 * WAD + 1, seized).validate(&env);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn liquidation_plan_validate_rejects_zero_seize_amount() {
    let env = Env::default();
    let mut entry = seize_entry(&env, 0, 0);
    entry.scaled_amount = 1;
    validate_single_seizure(&env, entry);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn liquidation_plan_validate_rejects_zero_seize_shares() {
    let env = Env::default();
    let mut entry = seize_entry(&env, 1, 0);
    entry.scaled_amount = 0;
    validate_single_seizure(&env, entry);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn liquidation_plan_validate_rejects_negative_protocol_fee() {
    let env = Env::default();
    validate_single_seizure(&env, seize_entry(&env, 5, -1));
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn liquidation_plan_validate_rejects_fee_above_amount() {
    let env = Env::default();
    validate_single_seizure(&env, seize_entry(&env, 5, 6));
}

fn validate_single_seizure(env: &Env, entry: SeizeEntry) {
    let mut seized = Vec::new(env);
    seized.push_back(entry);
    plan_with(env, 5 * WAD, seized).validate(env);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn liquidation_plan_validate_rejects_bonus_shares_above_seized_shares() {
    let env = Env::default();
    let mut entry = seize_entry(&env, 5, 0);
    entry.bonus_scaled = entry.scaled_amount + 1;
    validate_single_seizure(&env, entry);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn liquidation_plan_validate_rejects_negative_bonus_shares() {
    let env = Env::default();
    let mut entry = seize_entry(&env, 5, 0);
    entry.bonus_scaled = -1;
    validate_single_seizure(&env, entry);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn liquidation_plan_validate_rejects_a_full_seizure_fee_rate() {
    let env = Env::default();
    let mut entry = seize_entry(&env, 5, 0);
    entry.liquidation_fees = 10_000;
    validate_single_seizure(&env, entry);
}

#[test]
fn split_seized_shares_assigns_only_bonus_shares_to_protocol_fee() {
    let env = Env::default();
    let (fee, liquidator) = split_seized_shares(&env, Ray::from(100), Ray::from(10), 5_000);
    assert_eq!(fee.raw(), 5);
    assert_eq!(liquidator.raw(), 95);
}

#[test]
fn split_seized_shares_accepts_a_zero_share_input_without_a_fee() {
    let env = Env::default();
    let (fee, liquidator) = split_seized_shares(&env, Ray::ZERO, Ray::ZERO, 0);
    assert_eq!((fee.raw(), liquidator.raw()), (0, 0));
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn split_seized_shares_rejects_bonus_above_total_shares() {
    let env = Env::default();
    let _ = split_seized_shares(&env, Ray::from(10), Ray::from(11), 5_000);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn split_seized_shares_rejects_negative_bonus_shares() {
    let env = Env::default();
    let _ = split_seized_shares(&env, Ray::from(10), Ray::from(-1), 5_000);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn split_seized_shares_rejects_negative_total_shares() {
    let env = Env::default();
    let _ = split_seized_shares(&env, Ray::from(-1), Ray::ZERO, 5_000);
}

#[test]
#[should_panic(expected = "Error(Contract, #34)")]
fn split_seized_shares_rejects_a_full_fee_rate() {
    let env = Env::default();
    let _ = split_seized_shares(&env, Ray::from(10), Ray::from(1), 10_000);
}

#[test]
fn repays_every_debt_leg_requires_the_ceiling_amount_on_the_matching_asset() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let mut repaid = Vec::new(&env);
        assert!(!repays_every_debt_leg(&env, &account, &repaid, &mut cache));

        let mut entry = repay_entry(&env, 500_0000000, 500 * WAD);
        entry.hub_asset = hub_asset.clone();
        repaid.push_back(entry.clone());
        assert!(repays_every_debt_leg(&env, &account, &repaid, &mut cache));

        entry.amount -= 1;
        repaid.set(0, entry.clone());
        assert!(!repays_every_debt_leg(&env, &account, &repaid, &mut cache));

        entry.amount += 1;
        entry.hub_asset = hub_key(&env);
        repaid.set(0, entry);
        assert!(!repays_every_debt_leg(&env, &account, &repaid, &mut cache));
    });
}

#[test]
fn seizure_proportion_is_zero_for_zero_collateral() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    env.as_contract(&contract, || {
        let account = empty_account(&env);
        let mut cache = Context::new_view(&env);
        let (proportion, bounds) =
            calculate_seizure_proportions(&env, &account, Wad::ZERO, Wad::ZERO, &mut cache);
        assert_eq!(proportion.raw(), 0);
        assert_eq!(bounds.base.raw(), 0);
    });
}

#[test]
fn seizure_proportion_divides_weighted_by_total() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    env.as_contract(&contract, || {
        let account = empty_account(&env);
        let mut cache = Context::new_view(&env);
        let (proportion, _) = calculate_seizure_proportions(
            &env,
            &account,
            Wad::from(100 * WAD),
            Wad::from(50 * WAD),
            &mut cache,
        );
        assert_eq!(proportion.raw(), WAD / 2);
    });
}

#[test]
fn repayment_at_exact_debt_produces_no_refund() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let payments = vec![&env, (hub_asset.clone(), 500_0000000i128)];
        let mut refunds = Vec::new(&env);
        let (total, repaid) =
            calculate_repayment_amounts(&env, &payments, &account, &mut refunds, &mut cache);

        assert_eq!(refunds.len(), 0, "exact repayment must not create a refund");
        assert_eq!(repaid.len(), 1);
        assert_eq!(repaid.get_unchecked(0).amount, 500_0000000);
        assert_eq!(total.raw(), 500 * WAD);
    });
}

#[test]
fn repayment_above_debt_refunds_exact_excess() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let payments = vec![&env, (hub_asset.clone(), 500_0000005i128)];
        let mut refunds = Vec::new(&env);
        let (total, repaid) =
            calculate_repayment_amounts(&env, &payments, &account, &mut refunds, &mut cache);

        assert_eq!(refunds.len(), 1);
        let refund = refunds.get_unchecked(0);
        assert_eq!(refund.asset, hub_asset.asset);
        assert_eq!(refund.amount, 5, "refund must be payment minus debt");
        assert_eq!(repaid.get_unchecked(0).amount, 500_0000000);
        assert_eq!(total.raw(), 500 * WAD);
    });
}

#[test]
fn partial_seizure_floors_amount_and_zero_fee_stays_zero() {
    let env = Env::default();

    let seized = run_seizure(&env, 0, 100 * WAD + 50_000_000_000, 0);
    assert_eq!(seized.len(), 1);
    let entry = seized.get_unchecked(0);
    assert_eq!(entry.amount, 1_000_000_000);
    assert_eq!(entry.protocol_fee, 0);
}

/// Ten stroops repaid at a 50% bonus seize 15. Five stroops are realised above
/// the repayment. The 10% fee on them is half a stroop, and it rounds up to one stroop.
#[test]
fn dust_protocol_fee_rounds_up_to_one_unit() {
    let env = Env::default();

    let seized = run_seizure(&env, 1_000, WAD / 1_000_000, 5_000);
    assert_eq!(seized.len(), 1);
    let entry = seized.get_unchecked(0);
    assert_eq!(entry.amount, 15);
    assert_eq!(entry.protocol_fee, 1);
}

#[test]
fn whole_unit_protocol_fee_is_exact() {
    let env = Env::default();

    let seized = run_seizure(&env, 1_000, 100 * WAD, 5_000);
    assert_eq!(seized.len(), 1);
    let entry = seized.get_unchecked(0);
    assert_eq!(entry.amount, 1_500_000_000);
    assert_eq!(entry.protocol_fee, 50_000_000);
}

#[test]
fn process_excess_payment_zero_excess_is_noop() {
    let env = Env::default();
    let mut repaid = Vec::new(&env);
    repaid.push_back(repay_entry(&env, stroops(100), 100 * WAD));
    let mut refunds = Vec::new(&env);

    process_excess_payment(&env, &mut repaid, &mut refunds, Wad::ZERO, false);

    assert_eq!(refunds.len(), 0);
    assert_eq!(repaid.len(), 1);
    assert_eq!(repaid.get_unchecked(0).amount, stroops(100));
}

#[test]
fn process_excess_payment_boundary_leg_is_removed() {
    let env = Env::default();
    for keep_within_quote in [false, true] {
        let mut repaid = Vec::new(&env);
        repaid.push_back(repay_entry(&env, stroops(10), 10 * WAD));
        repaid.push_back(repay_entry(&env, stroops(5), 5 * WAD));
        let mut refunds = Vec::new(&env);

        process_excess_payment(
            &env,
            &mut repaid,
            &mut refunds,
            Wad::from(5 * WAD),
            keep_within_quote,
        );

        assert_eq!(repaid.len(), 1, "the exactly-consumed leg must be removed");
        assert_eq!(repaid.get_unchecked(0).amount, stroops(10));
        assert_eq!(refunds.len(), 1);
        assert_eq!(refunds.get_unchecked(0).amount, stroops(5));
    }
}

#[test]
fn zero_unbacked_repayment_preserves_a_full_close_plan() {
    let env = Env::default();
    let mut plan = plan_for_seizure(&env, 5 * WAD, 0);
    plan.repaid
        .push_back(repay_entry(&env, stroops(5), 5 * WAD));
    plan.full_close = true;
    plan.repays_all_debt = true;

    release_unbacked_repayment(&env, &mut plan, Wad::ZERO);

    assert_eq!(plan.repay_usd.raw(), 5 * WAD);
    assert_eq!(plan.repaid.len(), 1);
    assert_eq!(plan.refunds.len(), 0);
    assert!(plan.full_close);
    assert!(plan.repays_all_debt);
}

#[test]
fn process_excess_payment_survives_exhausting_all_legs() {
    let env = Env::default();
    let mut repaid = Vec::new(&env);
    repaid.push_back(repay_entry(&env, stroops(10), 5 * WAD));
    let mut refunds = Vec::new(&env);

    process_excess_payment(&env, &mut repaid, &mut refunds, Wad::from(8 * WAD), false);

    assert_eq!(repaid.len(), 0);
    assert_eq!(refunds.len(), 1);
    assert_eq!(refunds.get_unchecked(0).amount, stroops(10));
}

#[test]
fn process_excess_payment_spans_legs_with_pro_rata_split() {
    let env = Env::default();
    let mut repaid = Vec::new(&env);
    repaid.push_back(repay_entry(&env, stroops(100), 100 * WAD));
    repaid.push_back(repay_entry(&env, stroops(40), 40 * WAD));
    let mut refunds = Vec::new(&env);

    process_excess_payment(&env, &mut repaid, &mut refunds, Wad::from(60 * WAD), false);

    assert_eq!(refunds.len(), 2);
    assert_eq!(refunds.get_unchecked(0).amount, stroops(40));
    assert_eq!(refunds.get_unchecked(1).amount, stroops(20));
    assert_eq!(repaid.len(), 1);
    let kept = repaid.get_unchecked(0);
    assert_eq!(kept.amount, stroops(80));
    assert_eq!(kept.usd_wad, 80 * WAD);
}

#[test]
fn process_excess_payment_skips_a_zero_usd_dust_leg_and_trims_the_next_leg() {
    let env = Env::default();
    let priced = repay_entry(&env, stroops(5), 5 * WAD);
    let mut dust = repay_entry(&env, 1, 0);
    dust.feed.asset_decimals = 18;
    dust.feed.price_wad = 1;
    let dust_key = dust.hub_asset.clone();
    let mut repaid = vec![&env, priced, dust];
    let mut refunds = Vec::new(&env);

    process_excess_payment(&env, &mut repaid, &mut refunds, Wad::from(WAD), true);

    assert_eq!(repaid.len(), 2);
    assert_eq!(
        (
            repaid.get_unchecked(0).amount,
            repaid.get_unchecked(0).usd_wad
        ),
        (stroops(4), 4 * WAD)
    );
    assert_eq!(repaid.get_unchecked(1).hub_asset, dust_key);
    assert_eq!(repaid.get_unchecked(1).amount, 1);
    assert_eq!(repaid.get_unchecked(1).usd_wad, 0);
    assert_eq!(refunds.len(), 1);
    assert_eq!(refunds.get_unchecked(0).amount, stroops(1));
}

/// A ceiling-capped leg credited at floor value keeps ceil(backed value), not
/// a floor-ratio share of the ceiling count.
#[test]
fn process_excess_payment_keeps_the_ceiling_of_the_backed_value() {
    let env = Env::default();
    let mut entry = repay_entry(&env, 3, 24 * WAD / 10);
    entry.feed.asset_decimals = 0;
    let mut repaid = Vec::new(&env);
    repaid.push_back(entry);
    let mut refunds = Vec::new(&env);

    process_excess_payment(
        &env,
        &mut repaid,
        &mut refunds,
        Wad::from(15 * WAD / 10),
        false,
    );

    let kept = repaid.get_unchecked(0);
    assert_eq!((kept.amount, kept.usd_wad), (1, WAD));
    assert_eq!(refunds.get_unchecked(0).amount, 2);
}

/// Once the last leg absorbs the whole excess, the walk stops. An earlier
/// floor-credited leg on the insolvent path would otherwise be re-floored to
/// 2 of its 3 tokens and refund the third.
#[test]
fn process_excess_payment_stops_once_the_excess_is_absorbed() {
    let env = Env::default();
    let mut floor_credited = repay_entry(&env, 3, 24 * WAD / 10);
    floor_credited.feed.asset_decimals = 0;
    let mut repaid = Vec::new(&env);
    repaid.push_back(floor_credited);
    repaid.push_back(repay_entry(&env, stroops(40), 40 * WAD));
    let mut refunds = Vec::new(&env);

    process_excess_payment(&env, &mut repaid, &mut refunds, Wad::from(10 * WAD), true);

    assert_eq!(refunds.len(), 1);
    assert_eq!(refunds.get_unchecked(0).amount, stroops(10));
    assert_eq!(repaid.len(), 2);
    let earlier = repaid.get_unchecked(0);
    assert_eq!((earlier.amount, earlier.usd_wad), (3, 24 * WAD / 10));
    let last = repaid.get_unchecked(1);
    assert_eq!((last.amount, last.usd_wad), (stroops(30), 30 * WAD));
}

#[test]
fn an_insolvent_over_offer_at_zero_base_bonus_repays_at_most_the_collateral() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let s = snap(500 * WAD, 100 * WAD, 40 * WAD, WAD, 400_000_000_000_000_000);
        let bounds = BonusBounds {
            base: Bps::from(0i128),
            max: Bps::from(0i128),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (hub_asset.clone(), 500_0000000i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);

        assert_eq!(plan.repay_usd.raw(), 100 * WAD);
        assert_eq!(plan.bonus.raw(), 0);
        assert!(!plan.full_close);
        assert_eq!(plan.repaid.get_unchecked(0).amount, 100_0000000);
        assert_eq!(plan.refunds.get_unchecked(0).amount, 400_0000000);
    });
}

#[test]
fn a_band_partial_is_accepted_at_the_hf_preserving_cap() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let s = snap(
            500 * WAD,
            520 * WAD,
            468 * WAD,
            9 * WAD / 10,
            936 * WAD / 1000,
        );
        assert_eq!(
            clamped_hf_preserving_bonus_bps(&env, &s),
            Some(Bps::from(400))
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (hub_asset.clone(), 100_0000000i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);
        assert_eq!(
            plan.repay_usd.raw(),
            100 * WAD,
            "the partial is taken whole"
        );
        assert_eq!(plan.bonus.raw(), 400, "the band pays the cap, not the base");
        assert_eq!(plan.refunds.len(), 0);
        assert!(plan.full_close, "the band quote is the full debt");
    });
}

#[test]
fn normalize_accepts_full_close_on_solvent_toxic_account() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let s = snap(
            500 * WAD,
            520 * WAD,
            468 * WAD,
            9 * WAD / 10,
            936 * WAD / 1000,
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (hub_asset.clone(), 500_0000000i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);
        assert_eq!(plan.repay_usd.raw(), 500 * WAD);
        assert_eq!(
            plan.bonus.raw(),
            400,
            "full close pays the HF-preserving cap"
        );
        assert!(plan.full_close);
    });
}

#[test]
fn normalize_accepts_partial_when_cap_equals_base() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let s = snap(
            500 * WAD,
            525 * WAD,
            420 * WAD,
            8 * WAD / 10,
            84 * WAD / 100,
        );
        assert_eq!(
            clamped_hf_preserving_bonus_bps(&env, &s),
            Some(Bps::from(500)),
            "cap must equal the base bonus for this boundary"
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (hub_asset.clone(), 100_0000000i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);
        assert_eq!(plan.repay_usd.raw(), 100 * WAD, "boundary partial accepted");
        assert_eq!(plan.bonus.raw(), 500);
    });
}

fn insolvent_snap() -> LiquidationSnapshot {
    snap(
        120 * WAD,
        100 * WAD,
        80 * WAD,
        800_000_000_000_000_000,
        666_666_666_666_666_666,
    )
}

#[test]
fn partial_liquidation_of_insolvent_account_is_permitted() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let s = insolvent_snap();
        assert!(
            s.total_collateral < s.total_debt,
            "fixture must be insolvent"
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (hub_asset.clone(), 50_0000000i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);
        assert_eq!(plan.repay_usd.raw(), 50 * WAD, "partial accepted");
        assert_eq!(
            plan.bonus.raw(),
            500,
            "insolvent partial pays the base bonus"
        );
        assert!(!plan.full_close);
    });
}

/// Three liquidators each offer $40,000 against the same $100,000 collateral and
/// $120,000 debt book. Each one is capped at what the remaining collateral backs,
/// so the last one is cut to `floor(16_000 / 1.05)` instead of paying $40,000
/// for $16,000.
#[test]
fn racing_insolvent_liquidations_never_repay_more_than_the_collateral_backs() {
    let env = Env::default();
    let book = split_book(&env);
    let offer = stroops(40_000);
    let (mut coll, mut debt) = (stroops(100_000), stroops(120_000));

    for step in 0..3 {
        let out = liquidate_slice(&env, &book, coll, debt, offer);
        assert_eq!(out.bonus_bps, i128::from(SPLIT_BONUS_BPS), "step {step}");
        assert!(
            out.seized >= out.repaid,
            "step {step}: repaid {} for {} of collateral",
            out.repaid,
            out.seized
        );
        let backed = coll * 10_000 / (10_000 + i128::from(SPLIT_BONUS_BPS));
        assert!(
            out.repaid <= backed,
            "step {step}: repaid {} above the backed {backed}",
            out.repaid
        );
        assert!(
            out.seized
                <= (out.repaid * (10_000 + i128::from(SPLIT_BONUS_BPS)) + 9_999) / 10_000 + 1,
            "step {step}: seizure exceeds repayment plus bonus"
        );
        coll -= out.seized;
        debt -= out.repaid;
        if step < 2 {
            assert_eq!(out.repaid, offer, "step {step} is fully backed");
        } else {
            assert_eq!(backed, 152_380_952_380, "floor(16 000 / 1.05) in stroops");
            assert_eq!(
                out.repaid, backed,
                "the last offer is cut to the backed quote"
            );
            assert!(coll <= 1, "at most one base unit remains after the floor quote");
        }
    }
    assert!(
        debt > 0,
        "the unbacked residue is left for bad-debt cleanup"
    );
}

/// Two 3-decimal legs at $1 per unit, each owing 100 400.4 units. The ceilings
/// (100 401 each) exceed the debt by 1.2 units. The full-close plan keeps both
/// legs at their ceilings and refunds only the offer above them, but credits
/// only the debt the legs clear.
#[test]
fn a_full_close_plan_keeps_every_legs_ceiling_without_a_trim_refund() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let (d1, d2) = (hub_key(&env), hub_key(&env));
    let feed = PriceFeedRaw {
        price_wad: 1_000 * WAD,
        asset_decimals: 3,
        timestamp: 0,
    };
    let scaled = Ray::from_asset(&env, 100_400, 3).raw() + 4 * 10i128.pow(23);
    let mut borrow_positions = Map::new(&env);
    for key in [&d1, &d2] {
        borrow_positions.set(
            key.clone(),
            DebtPositionRaw {
                scaled_amount: scaled,
            },
        );
    }
    let account = Account {
        borrow_positions,
        ..empty_account(&env)
    };

    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        let mut prices = Map::new(&env);
        prices.set(d1.asset.clone(), feed.clone());
        prices.set(d2.asset.clone(), feed);
        cache.set_prices(prices);
        cache.put_market_index(&d1, &index_raw());
        cache.put_market_index(&d2, &index_raw());

        let debt = 2 * 1_004_004 * 10i128.pow(17);
        let collateral = debt * 10_205 / 10_000;
        let s = snap(
            debt,
            collateral,
            collateral * 8 / 10,
            8 * WAD / 10,
            8_164 * WAD / 10_000,
        );
        assert_eq!(
            clamped_hf_preserving_bonus_bps(&env, &s),
            Some(Bps::from(205))
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (d1.clone(), 100_451i128), (d2.clone(), 100_451i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);

        assert!(plan.full_close);
        assert_eq!(plan.bonus.raw(), 205);
        assert_eq!(plan.refunds.len(), 2, "no trim refund");
        for refund in plan.refunds.iter() {
            assert_eq!(refund.amount, 50, "only the offer above each ceiling");
        }
        for entry in plan.repaid.iter() {
            assert_eq!(entry.amount, 100_401, "each leg stays at its ceiling");
        }
        assert_eq!(plan.repay_usd.raw(), debt, "the credit is the debt cleared");
    });
}

/// Normalizes `(price_wad, decimals, debt_units, offer_units)` legs against an
/// insolvent snapshot with collateral `collateral` and debt `debt` (WAD USD).
fn plan_on_insolvent_book(
    env: &Env,
    legs: &[(i128, u32, i128, i128)],
    collateral: i128,
    debt: i128,
) -> (Vec<HubAssetKey>, NormalizedRepaymentPlan) {
    let contract = env.register(Controller, (Address::generate(env),));
    let mut keys = Vec::new(env);
    let mut prices = Map::new(env);
    let mut borrow_positions = Map::new(env);
    let mut payments = Vec::new(env);
    for &(price_wad, asset_decimals, debt_units, offer_units) in legs {
        let key = hub_key(env);
        prices.set(
            key.asset.clone(),
            PriceFeedRaw {
                price_wad,
                asset_decimals,
                timestamp: 0,
            },
        );
        borrow_positions.set(
            key.clone(),
            DebtPositionRaw {
                scaled_amount: Ray::from_asset(env, debt_units, asset_decimals).raw(),
            },
        );
        payments.push_back((key.clone(), offer_units));
        keys.push_back(key);
    }
    let account = Account {
        borrow_positions,
        ..empty_account(env)
    };
    let weighted = collateral * 8 / 10;
    let s = snap(
        debt,
        collateral,
        weighted,
        8 * WAD / 10,
        weighted * WAD / debt,
    );
    assert!(
        s.total_collateral < s.total_debt,
        "the book must be insolvent"
    );
    let plan = env.as_contract(&contract, || {
        let mut cache = Context::new_view(env);
        cache.set_prices(prices);
        for key in keys.iter() {
            cache.put_market_index(&key, &index_raw());
        }
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());
        normalize_repayment_plan(env, &account, &payments, &s, bounds, &curve, &mut cache)
    });
    (keys, plan)
}

#[test]
fn a_seize_all_plan_scales_held_shares_to_the_amount_received() {
    let env = Env::default();
    let collateral = 100;
    let (_, plan) = plan_on_insolvent_book(
        &env,
        &[(WAD, 7, stroops(110), stroops(110))],
        collateral * WAD,
        110 * WAD,
    );
    assert!(plan.seize_all);
    assert!(plan.repay_usd > Wad::ZERO);

    let (contract, key, account) = seize_fixture_with_collateral(&env, 0, collateral);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        let mut prices = Map::new(&env);
        prices.set(key.asset.clone(), feed_raw());
        cache.set_prices(prices);
        cache.put_market_index(&key, &index_raw());
        let (seized, _) = calculate_seized_collateral(
            &env,
            &account,
            Wad::from(collateral * WAD),
            &plan,
            &mut cache,
        );
        assert_eq!(seized.len(), 1);
        let held = account.supply_positions.get_unchecked(key).scaled_amount;
        assert_eq!(seized.get_unchecked(0).scaled_amount, held);

        let full = scale_seizures_to_received(&env, &seized, plan.repay_usd, plan.repay_usd);
        assert_eq!(full.get_unchecked(0).scaled_amount, held);
        assert_eq!(full.get_unchecked(0).amount, stroops(collateral));
        assert_eq!(plan.repay_usd.raw() % 2, 0);
        let half_paid = Wad::from(plan.repay_usd.raw() / 2);
        let short = scale_seizures_to_received(&env, &seized, half_paid, plan.repay_usd);
        assert_eq!(short.get_unchecked(0).scaled_amount, held / 2);
        assert_eq!(short.get_unchecked(0).amount, stroops(collateral / 2));
        let unpaid = scale_seizures_to_received(&env, &seized, Wad::ZERO, plan.repay_usd);
        assert_eq!(unpaid.get_unchecked(0).scaled_amount, 0);
        assert_eq!(unpaid.get_unchecked(0).amount, 0);
    });
}

#[test]
fn zero_usd_dust_repayment_cannot_mark_an_insolvent_plan_as_seize_all() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let ordinary = hub_key(&env);
    let dust = hub_key(&env);
    let mut account = empty_account(&env);
    account.borrow_positions.set(
        ordinary.clone(),
        DebtPositionRaw {
            scaled_amount: Ray::from_asset(&env, 10_000_000, 7).raw(),
        },
    );
    account.borrow_positions.set(
        dust.clone(),
        DebtPositionRaw {
            scaled_amount: Ray::from_asset(&env, 1, 18).raw(),
        },
    );

    let plan = env.as_contract(&contract, || {
        let mut prices = Map::new(&env);
        prices.set(ordinary.asset.clone(), feed_raw());
        prices.set(
            dust.asset.clone(),
            PriceFeedRaw {
                price_wad: 1,
                asset_decimals: 18,
                timestamp: 0,
            },
        );
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&ordinary, &index_raw());
        cache.put_market_index(&dust, &index_raw());

        let snapshot = snap(WAD, 0, 0, 8 * WAD / 10, 0);
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, snapshot.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());
        normalize_repayment_plan(
            &env,
            &account,
            &vec![&env, (dust.clone(), 1i128)],
            &snapshot,
            bounds,
            &curve,
            &mut cache,
        )
    });

    assert_eq!(plan.repaid.len(), 1);
    assert_eq!(plan.repaid.get_unchecked(0).amount, 1);
    assert_eq!(plan.repay_usd, Wad::ZERO);
    assert!(
        !plan.seize_all,
        "zero USD repayment cannot seize collateral"
    );
}

#[test]
fn insolvent_seizure_is_backed_by_the_actual_repayment() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let debt_key = hub_key(&env);
    let collateral_key = hub_key(&env);
    let mut account = empty_account(&env);
    account.borrow_positions.set(
        debt_key.clone(),
        DebtPositionRaw {
            scaled_amount: Ray::from_asset(&env, 2_000, 3).raw(),
        },
    );
    account.supply_positions.set(
        collateral_key.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(&env, 1_990_000 * 10_000_000, 7).raw(),
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_000,
            liquidation_fees: 0,
        },
    );

    env.as_contract(&contract, || {
        let mut prices = Map::new(&env);
        prices.set(
            debt_key.asset.clone(),
            PriceFeedRaw {
                price_wad: MAX_REASONABLE_PRICE_WAD,
                asset_decimals: 3,
                timestamp: 0,
            },
        );
        prices.set(collateral_key.asset.clone(), feed_raw());
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&debt_key, &index_raw());
        cache.put_market_index(&collateral_key, &index_raw());

        let collateral = 1_990_000 * WAD;
        let debt = 2_000_000 * WAD;
        let weighted = collateral * 8 / 10;
        let proportion = Wad::from(weighted).div(&env, Wad::from(collateral)).raw();
        let hf = Wad::from(weighted).div(&env, Wad::from(debt)).raw();
        let snapshot = snap(debt, collateral, weighted, proportion, hf);
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, snapshot.proportion_seized),
        };
        let repayment = normalize_repayment_plan(
            &env,
            &account,
            &vec![&env, (debt_key.clone(), 1i128)],
            &snapshot,
            bounds,
            &LiquidationCurve::from_config(&default_spoke_config()),
            &mut cache,
        );
        assert_eq!(repayment.repay_usd, Wad::from(1_000_000 * WAD));
        assert_eq!(repayment.bonus, Bps::from(500i128));
        assert!(
            !repayment.seize_all,
            "a high-value native unit cannot cover the remaining quote shortfall"
        );
        let (seized, _) = calculate_seized_collateral(
            &env,
            &account,
            Wad::from(collateral),
            &repayment,
            &mut cache,
        );
        assert_eq!(seized.len(), 1);
        let seized_value = Wad::from_token(&env, seized.get_unchecked(0).amount, 7);
        assert_eq!(seized_value, Wad::from(1_050_000 * WAD));
        let allowed = repayment.repay_usd.mul(
            &env,
            Wad::ONE.checked_add(&env, repayment.bonus.to_wad(&env)),
        );
        assert!(
            seized_value <= allowed.checked_add(&env, Wad::from_token(&env, 1, 7)),
            "seizure exceeds the value backed by the paid debt and configured bonus"
        );
    });
}

#[test]
fn an_insolvent_trim_drops_the_last_leg_whole_and_floors_the_one_before() {
    let env = Env::default();
    let (keys, plan) = plan_on_insolvent_book(
        &env,
        &[
            (WAD, 7, 100_0000000, 50_0000000),
            (WAD, 7, 100_0000000, 40_0000000),
        ],
        30 * WAD,
        300 * WAD,
    );

    assert_eq!(plan.repaid.len(), 1, "the second leg is dropped whole");
    let kept = plan.repaid.get_unchecked(0);
    assert_eq!(kept.hub_asset, keys.get_unchecked(0));
    assert_eq!(kept.amount, 28_5714285, "floor($30 / 1.05) in whole units");
    assert_eq!(plan.repay_usd.raw(), 28_571_428_500_000_000_000);
    assert!(
        plan.repay_usd.raw() <= 28_571_428_571_428_571_428,
        "the kept value stays within the backed quote"
    );
    assert_eq!(plan.refunds.len(), 2);
    let dropped = plan.refunds.get_unchecked(0);
    assert_eq!(
        (dropped.asset, dropped.amount),
        (keys.get_unchecked(1).asset, 40_0000000)
    );
    let trimmed = plan.refunds.get_unchecked(1);
    assert_eq!(
        (trimmed.asset, trimmed.amount),
        (keys.get_unchecked(0).asset, 50_0000000 - 28_5714285)
    );
}

/// $100 of collateral backs `floor(100 / 1.05)` = $95.238 at the base bonus.
/// A $3 unit offered 50 times is trimmed to 31 units ($93), not rounded up to
/// 32 units ($96) above the backed quote.
#[test]
fn an_insolvent_trim_keeps_no_more_than_the_backed_quote_after_unit_rounding() {
    let env = Env::default();
    let (_, plan) =
        plan_on_insolvent_book(&env, &[(3_000 * WAD, 3, 100, 50)], 100 * WAD, 300 * WAD);

    assert!(!plan.full_close);
    assert_eq!(plan.bonus.raw(), 500);
    assert_eq!(plan.repaid.get_unchecked(0).amount, 31);
    assert_eq!(plan.repay_usd.raw(), 93 * WAD);
    assert!(plan.repay_usd.raw() <= 95_238_095_238_095_238_095);
    assert_eq!(plan.refunds.get_unchecked(0).amount, 19);
}

/// $10 of collateral backs $9.52, which is less than one $10 unit. The leg keeps
/// nothing, its whole offer is refunded, and no repayment leg remains.
#[test]
fn an_insolvent_trim_drops_a_leg_whose_smallest_unit_exceeds_the_backed_quote() {
    let env = Env::default();
    let (keys, plan) = plan_on_insolvent_book(&env, &[(10_000 * WAD, 3, 5, 2)], 10 * WAD, 50 * WAD);

    assert!(plan.repaid.is_empty(), "no leg fits the backed quote");
    assert_eq!(plan.repay_usd, Wad::ZERO);
    assert_eq!(plan.refunds.len(), 1);
    let refund = plan.refunds.get_unchecked(0);
    assert_eq!(refund.asset, keys.get_unchecked(0).asset);
    assert_eq!(refund.amount, 2, "the whole offer is refunded");
}

/// With a $1-per-token leg offering $5, a $10-per-unit leg offering $20, and a $9.52
/// backed quote, the trim starts from the last leg. It drops the $10-per-unit leg
/// whole and keeps the $5 leg.
#[test]
fn an_insolvent_trim_keeps_only_the_legs_that_fit_the_backed_quote() {
    let env = Env::default();
    let (keys, plan) = plan_on_insolvent_book(
        &env,
        &[(WAD, 7, 100_0000000, 5_0000000), (10_000 * WAD, 3, 5, 2)],
        10 * WAD,
        150 * WAD,
    );

    assert_eq!(plan.repaid.len(), 1);
    let kept = plan.repaid.get_unchecked(0);
    assert_eq!(kept.hub_asset, keys.get_unchecked(0));
    assert_eq!(kept.amount, 5_0000000);
    assert_eq!(plan.repay_usd.raw(), 5 * WAD);
    assert_eq!(plan.refunds.len(), 1);
    let refund = plan.refunds.get_unchecked(0);
    assert_eq!(refund.asset, keys.get_unchecked(1).asset);
    assert_eq!(refund.amount, 2);
}

#[test]
fn a_band_plan_is_a_full_close_plan_even_for_a_partial_payment() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let s = snap(
            500 * WAD,
            510 * WAD,
            408 * WAD,
            8 * WAD / 10,
            816 * WAD / 1000,
        );
        let cap = clamped_hf_preserving_bonus_bps(&env, &s)
            .expect("cap exists")
            .raw();
        assert!(
            (0..500).contains(&cap),
            "fixture must sit in the solvent 0 <= cap < base band, got {cap}"
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (hub_asset.clone(), 100_0000000i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);
        assert_eq!(plan.repay_usd.raw(), 100 * WAD);
        assert_eq!(plan.bonus.raw(), cap);
        assert!(plan.full_close, "execution pulls the offered amount");

        let insolvent = normalize_repayment_plan(
            &env,
            &account,
            &payments,
            &insolvent_snap(),
            bounds,
            &curve,
            &mut cache,
        );
        assert!(!insolvent.full_close, "execution pulls the planned amount");
    });
}

/// Three equal legs at 500, 500, and 501 bps average to 500.33 bps. Rounding
/// each leg's weighted share first would give 167 + 167 + 167 = 501.
#[test]
fn account_bonus_params_weights_bonus_by_collateral_share() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let mut prices = Map::new(&env);
    let mut supply_positions = Map::new(&env);
    for liquidation_bonus in [500, 500, 501] {
        let key = hub_key(&env);
        prices.set(key.asset.clone(), feed_raw());
        supply_positions.set(
            key,
            AccountPositionRaw {
                scaled_amount: Ray::from_asset(&env, stroops(100), 7).raw(),
                liquidation_threshold: 8_000,
                liquidation_bonus,
                loan_to_value: 7_500,
                liquidation_fees: 0,
            },
        );
    }
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        for key in supply_positions.keys() {
            cache.put_market_index(&key, &index_raw());
        }

        let bounds = get_account_bonus_params(
            &env,
            &mut cache,
            &supply_positions,
            Wad::from(300 * WAD),
            Wad::from(WAD / 2),
        );

        assert_eq!(bounds.max.raw(), 10_000);
        assert_eq!(bounds.base.raw(), 500);
    });
}

/// The collateral value and bonus are individually valid, but their raw
/// product exceeds i128. Liquidation must use the representable weighted
/// average instead of trapping on the intermediate multiplication.
#[test]
fn account_bonus_params_handles_wide_intermediate_product() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let key = hub_key(&env);
    let price_wad = 100_000_000 * WAD;
    let total_collateral = 2_000_000_000 * price_wad;

    let mut prices = Map::new(&env);
    prices.set(
        key.asset.clone(),
        PriceFeedRaw {
            price_wad,
            asset_decimals: 7,
            timestamp: 0,
        },
    );
    let mut supply_positions = Map::new(&env);
    supply_positions.set(
        key.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(&env, stroops(2_000_000_000), 7).raw(),
            liquidation_threshold: 8_000,
            liquidation_bonus: 1_000,
            loan_to_value: 7_500,
            liquidation_fees: 0,
        },
    );

    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&key, &index_raw());

        let bounds = get_account_bonus_params(
            &env,
            &mut cache,
            &supply_positions,
            Wad::from(total_collateral),
            Wad::from(WAD / 2),
        );

        assert_eq!(bounds.base.raw(), 1_000);
    });
}

/// A low liquidation threshold permits a bonus above 10,000 BPS. The
/// weighted bonus still fits even when applying that rate to the collateral
/// value as a WAD would overflow.
#[test]
fn account_bonus_params_handles_bonus_above_one_hundred_percent() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let key = hub_key(&env);
    let price_wad = 100_000_000 * WAD;
    let total_collateral = 2_000_000_000 * price_wad;

    let mut prices = Map::new(&env);
    prices.set(
        key.asset.clone(),
        PriceFeedRaw {
            price_wad,
            asset_decimals: 7,
            timestamp: 0,
        },
    );
    let mut supply_positions = Map::new(&env);
    supply_positions.set(
        key.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(&env, stroops(2_000_000_000), 7).raw(),
            liquidation_threshold: 1_000,
            liquidation_bonus: 90_000,
            loan_to_value: 999,
            liquidation_fees: 0,
        },
    );

    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&key, &index_raw());

        let bounds = get_account_bonus_params(
            &env,
            &mut cache,
            &supply_positions,
            Wad::from(total_collateral),
            Wad::from(WAD / 10),
        );

        assert_eq!(bounds.base.raw(), 90_000);
    });
}

#[test]
fn account_bonus_params_zero_collateral_yields_zero_base() {
    let env = Env::default();
    let (contract, hub_asset, account) = seize_fixture(&env, 0);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let bounds = get_account_bonus_params(
            &env,
            &mut cache,
            &account.supply_positions,
            Wad::ZERO,
            Wad::from(WAD / 2),
        );

        assert_eq!(bounds.max.raw(), 10_000);
        assert_eq!(bounds.base.raw(), 0);
    });
}

#[test]
fn seizure_never_exceeds_collateral() {
    let env = Env::default();
    let curve = LiquidationCurve::from_config(&default_spoke_config());
    let collateral = 100 * WAD;
    let weighted = 80 * WAD;
    let proportion = 80 * WAD / 100;
    let bounds = BonusBounds {
        base: Bps::from(500i128),
        max: max_bonus_for_threshold(&env, Wad::from(proportion)),
    };

    let mut ceilings_checked = 0;

    for hf_pct in (10..100).step_by(5) {
        let debt = weighted * 100 / hf_pct as i128;
        let s = snap(
            debt,
            collateral,
            weighted,
            proportion,
            WAD * hf_pct as i128 / 100,
        );
        let (ideal, bonus) = estimate_liquidation_amount(&env, &s, bounds, &curve);

        if ideal.raw() == s.total_debt.raw() {
            continue;
        }
        let seizure = ideal.mul(&env, Wad::ONE.checked_add(&env, bonus.to_wad(&env)));
        ceilings_checked += 1;
        assert!(
            seizure.raw() <= collateral + WAD / 1_000,
            "seizure {} exceeds collateral {} at hf={hf_pct}%",
            seizure.raw(),
            collateral
        );
    }

    assert!(
        ceilings_checked > 0,
        "swept the HF range without reaching a single non-escalated estimate"
    );
}

#[test]
fn escalated_full_close_over_asks_and_is_clamped_to_collateral() {
    let env = Env::default();
    let seized = run_seizure(&env, 0, 1_200 * WAD, 500);

    assert_eq!(seized.len(), 1, "single collateral leg expected");
    let entry = seized.get_unchecked(0);
    assert_eq!(
        entry.amount,
        stroops(1_000),
        "seizure must clamp to the whole position, never above it"
    );
}

#[test]
fn seizure_is_clamped_to_position_across_requests() {
    let env = Env::default();

    for repay_usd in [100i128, 500, 900, 1_000, 1_500, 5_000] {
        for bonus_bps in [0i128, 250, 500, 1_500] {
            let seized = run_seizure(&env, 0, repay_usd * WAD, bonus_bps);
            let got = seized.get_unchecked(0).amount;

            let want_unclamped = stroops(repay_usd) * (10_000 + bonus_bps) / 10_000;
            let want = want_unclamped.min(stroops(1_000));
            assert!(
                got <= stroops(1_000),
                "seized {got} exceeds the 1000-token position (repay=${repay_usd}, bonus={bonus_bps})"
            );
            assert!(
                (got - want).abs() <= 1,
                "seized {got} != expected {want} (repay=${repay_usd}, bonus={bonus_bps})"
            );
        }
    }
}

#[test]
fn over_payment_is_split_between_repaid_and_refunds_without_loss() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let offered = stroops(700);
        let mut refunds = Vec::new(&env);
        let payments = vec![&env, (hub_asset.clone(), offered)];
        let (repaid_usd, repaid) =
            calculate_repayment_amounts(&env, &payments, &account, &mut refunds, &mut cache);

        let repaid_amount: i128 = repaid.iter().map(|e| e.amount).sum();
        let refunded: i128 = refunds.iter().map(|r| r.amount).sum();

        assert_eq!(repaid_amount, stroops(500), "clamped to outstanding debt");
        assert_eq!(refunded, stroops(200), "excess returned");
        assert_eq!(
            repaid_amount + refunded,
            offered,
            "repaid + refunded must equal what was offered"
        );
        assert_eq!(repaid_usd.raw(), 500 * WAD, "USD total tracks the clamp");
    });
}

#[test]
fn normalize_conserves_value_when_offer_exceeds_ideal() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let s = snap(
            500 * WAD,
            525 * WAD,
            420 * WAD,
            8 * WAD / 10,
            84 * WAD / 100,
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let offered = stroops(500);
        let payments = vec![&env, (hub_asset.clone(), offered)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);

        let repaid_amount: i128 = plan.repaid.iter().map(|e| e.amount).sum();
        let refunded: i128 = plan.refunds.iter().map(|r| r.amount).sum();
        assert_eq!(
            repaid_amount + refunded,
            offered,
            "normalize must not absorb value: repaid {repaid_amount} + refunded {refunded} != offered {offered}"
        );
        assert!(
            plan.repay_usd.raw() <= 500 * WAD,
            "repayment never exceeds outstanding debt"
        );
        assert_eq!(
            plan.repay_usd.raw(),
            repaid_amount * WAD / stroops(1),
            "repay_usd must equal the USD value of the repaid legs at $1"
        );
    });
}

// --- scale_seizures_to_received ------------------------------------------
//
// The plan sizes collateral from the repayment value it intends to collect.
// When a debt token delivers less than was sent, the seizure shrinks by the
// same ratio. The liquidator therefore gets no collateral that it did not pay for.

fn seize(asset: &Address, amount: i128, protocol_fee: i128) -> SeizeEntry {
    SeizeEntry {
        hub_asset: HubAssetKey {
            hub_id: 1,
            asset: asset.clone(),
        },
        amount,
        protocol_fee,
        // Shares that back exactly `amount` at 7 decimals and a unit index.
        scaled_amount: amount * 10i128.pow(20),
        bonus_scaled: 0,
        liquidation_fees: 0,
        feed: feed_raw(),
        market_index: index_raw(),
    }
}

#[test]
fn scaling_is_exact_identity_when_every_token_delivered_in_full() {
    let env = Env::default();
    let asset = Address::generate(&env);
    let seized = vec![&env, seize(&asset, 1_000, 70)];

    let out = scale_seizures_to_received(&env, &seized, Wad::from(500), Wad::from(500));

    assert_eq!(out.get_unchecked(0).amount, 1_000);
    assert_eq!(out.get_unchecked(0).protocol_fee, 70);
}

#[test]
fn seizure_shrinks_in_proportion_to_value_actually_received() {
    let env = Env::default();
    let asset = Address::generate(&env);
    let seized = vec![&env, seize(&asset, 1_000, 70)];

    // Only 60% of the intended repayment value arrived.
    let out = scale_seizures_to_received(&env, &seized, Wad::from(300), Wad::from(500));

    assert_eq!(out.get_unchecked(0).amount, 600);
    assert_eq!(out.get_unchecked(0).protocol_fee, 42);
}

#[test]
fn scaling_rounds_down_so_the_residue_stays_with_the_liquidated_account() {
    let env = Env::default();
    let asset = Address::generate(&env);
    // 7 * 1 / 3 is 2.333.., so the liquidator must get 2, not 3.
    let seized = vec![&env, seize(&asset, 7, 7)];

    let out = scale_seizures_to_received(&env, &seized, Wad::from(1), Wad::from(3));

    assert_eq!(out.get_unchecked(0).amount, 2);
    assert_eq!(out.get_unchecked(0).protocol_fee, 2);
}

/// A full close requests the half-up amount, 19 units for 18.549999 held. At a
/// 95% receipt the ratio alone gives 18. The scaled shares back only
/// 17.62..., so the liquidator gets 17, and the residue stays with the account.
#[test]
fn scaling_caps_a_full_close_amount_at_the_scaled_shares() {
    let env = Env::default();
    let asset = Address::generate(&env);
    let mut entry = seize(&asset, 19, 19);
    entry.scaled_amount = 18_549_999 * 10i128.pow(14);
    let seized = vec![&env, entry];

    let out = scale_seizures_to_received(&env, &seized, Wad::from(95), Wad::from(100));

    assert_eq!(out.get_unchecked(0).amount, 17);
    assert_eq!(
        out.get_unchecked(0).protocol_fee,
        17,
        "the fee stays within the amount"
    );
}

#[test]
#[should_panic(expected = "Error(Contract, #16)")]
fn a_short_receipt_cannot_seize_a_whole_unit_leg() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let mut entry = seize(&Address::generate(&env), 2, 0);
    entry.feed.asset_decimals = MIN_BORROWABLE_ASSET_DECIMALS - 1;

    env.as_contract(&contract, || {
        let _ = scale_seizures_to_received(&env, &vec![&env, entry], Wad::from(9), Wad::from(10));
    });
}

#[test]
fn nothing_received_seizes_nothing() {
    let env = Env::default();
    let asset = Address::generate(&env);
    let seized = vec![&env, seize(&asset, 1_000, 70)];

    let out = scale_seizures_to_received(&env, &seized, Wad::ZERO, Wad::from(500));

    assert_eq!(out.get_unchecked(0).amount, 0);
    assert_eq!(out.get_unchecked(0).protocol_fee, 0);
}

#[test]
fn a_token_delivering_more_than_planned_cannot_inflate_the_seizure() {
    let env = Env::default();
    let asset = Address::generate(&env);
    let seized = vec![&env, seize(&asset, 1_000, 70)];

    let out = scale_seizures_to_received(&env, &seized, Wad::from(900), Wad::from(500));

    assert_eq!(out.get_unchecked(0).amount, 1_000);
    assert_eq!(out.get_unchecked(0).protocol_fee, 70);
}

/// Spoke-1 XLM bonus and fee from `configs/mainnet/spokes.json`.
const MAINNET_XLM_BONUS_BPS: i128 = 900;
const MAINNET_XLM_FEES_BPS: u32 = 1_200;

fn seize_fixture_with_collateral(
    env: &Env,
    fees_bps: u32,
    collateral_tokens: i128,
) -> (Address, HubAssetKey, Account) {
    let contract = env.register(Controller, (Address::generate(env),));
    let asset = Address::generate(env);
    let hub_asset = HubAssetKey {
        hub_id: 0,
        asset: asset.clone(),
    };
    let mut supply_positions = Map::new(env);
    supply_positions.set(
        hub_asset.clone(),
        AccountPositionRaw {
            scaled_amount: Ray::from_asset(env, stroops(collateral_tokens), 7).raw(),
            liquidation_threshold: 7_800,
            liquidation_bonus: MAINNET_XLM_BONUS_BPS as u32,
            loan_to_value: 7_500,
            liquidation_fees: fees_bps,
        },
    );
    let account = Account {
        owner: Address::generate(env),
        spoke_id: 1,
        mode: PositionMode::Normal,
        supply_positions,
        borrow_positions: Map::new(env),
    };
    (contract, hub_asset, account)
}

/// A full close in the solvent-toxic band pays the liquidator a positive net.
///
/// The seizure clamps to the collateral that exists, so the bonus is not fully
/// realised. The fee follows the realised excess and so stays below it.
#[test]
fn full_close_in_the_solvent_toxic_band_pays_the_liquidator_a_positive_net() {
    let env = Env::default();

    // Collateral of $1005 against debt of $1000 is solvent but short of the $1090
    // that a full 9% bonus would need.
    let collateral_tokens = 1_005i128;
    let repaid_usd = 1_000 * WAD;

    let (contract, hub_asset, account) =
        seize_fixture_with_collateral(&env, MAINNET_XLM_FEES_BPS, collateral_tokens);
    let seized = env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());
        let plan = plan_for_seizure(&env, repaid_usd, MAINNET_XLM_BONUS_BPS);
        calculate_seized_collateral(
            &env,
            &account,
            Wad::from(collateral_tokens * WAD),
            &plan,
            &mut cache,
        )
        .0
    });

    let entry = seized.get_unchecked(0);
    assert_eq!(
        entry.amount,
        stroops(collateral_tokens),
        "the seizure must clamp to the collateral that actually exists"
    );

    // Everything in stroops at $1/token.
    let repaid = stroops(1_000);
    let net = entry.amount - repaid - entry.protocol_fee;
    assert!(
        net >= 0,
        "liquidator net must not be negative: seized={} repaid={} fee={} net={}",
        entry.amount,
        repaid,
        entry.protocol_fee,
        net
    );
}

fn seize_at(env: &Env, collateral_tokens: i128, repaid_usd: i128) -> SeizeEntry {
    let (contract, hub_asset, account) =
        seize_fixture_with_collateral(env, MAINNET_XLM_FEES_BPS, collateral_tokens);
    let seized = env.as_contract(&contract, || {
        let mut cache = Context::new_view(env);
        cache.set_prices(single_price(env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());
        let plan = plan_for_seizure(env, repaid_usd, MAINNET_XLM_BONUS_BPS);
        calculate_seized_collateral(
            env,
            &account,
            Wad::from(collateral_tokens * WAD),
            &plan,
            &mut cache,
        )
        .0
    });
    seized.get_unchecked(0)
}

/// Collateral falls short of the debt itself. There is no excess to take a cut of, and
/// a bonus derived from the clamped seizure would invent one.
#[test]
fn bad_debt_seizure_charges_no_fee_and_does_not_trap() {
    let env = Env::default();

    let entry = seize_at(&env, 900, 1_000 * WAD);

    assert_eq!(
        entry.amount,
        stroops(900),
        "seizure clamps to the collateral"
    );
    assert_eq!(
        entry.protocol_fee, 0,
        "no realised excess means no fee, got {}",
        entry.protocol_fee
    );
}

/// When nothing clamps, the realised excess is the full bonus, so the fee is
/// the fee rate applied to the whole bonus.
#[test]
fn unclamped_seizure_still_charges_the_full_bonus_fee() {
    let env = Env::default();

    // $2000 collateral against $1000 repaid. The 9% bonus fits with room to spare.
    let entry = seize_at(&env, 2_000, 1_000 * WAD);

    assert_eq!(
        entry.amount,
        stroops(1_090),
        "seizure is repayment plus bonus"
    );
    // 12% of the realised 90-token bonus.
    assert_eq!(
        entry.protocol_fee,
        (stroops(1_090) - stroops(1_000)) * i128::from(MAINNET_XLM_FEES_BPS) / 10_000,
        "the whole bonus is realised"
    );
}

// --- the protocol fee follows the realised excess -------------------------
//
// The seizure is sized as `repayment * (1 + bonus)` and then clamped to the
// collateral that exists. The fee is a cut of the excess the liquidator
// receives: `seized - repayment_share`, never a notional bonus reconstructed
// from the clamped seizure.

#[derive(Clone, Copy)]
struct LegSpec {
    /// Amount in the asset's own units, not whole tokens.
    amount: i128,
    decimals: u32,
    price_wad: i128,
    bonus_bps: u32,
    fees_bps: u32,
    threshold_bps: u32,
}

impl LegSpec {
    const fn mainnet_xlm(amount: i128) -> Self {
        LegSpec {
            amount,
            decimals: 7,
            price_wad: WAD,
            bonus_bps: MAINNET_XLM_BONUS_BPS as u32,
            fees_bps: MAINNET_XLM_FEES_BPS,
            threshold_bps: 7_800,
        }
    }

    const fn with_fees(mut self, fees_bps: u32) -> Self {
        self.fees_bps = fees_bps;
        self
    }
}

/// Builds a multi-leg account and derives `total_collateral` the way
/// `calculate_account_risk_totals_body` does, so the seizure computes the same
/// shares as production.
fn seize_legs(
    env: &Env,
    legs: &[LegSpec],
    repay_usd_raw: i128,
    plan_bonus_bps: i128,
) -> (Vec<Address>, Vec<SeizeEntry>) {
    let contract = env.register(Controller, (Address::generate(env),));
    let mut prices = Map::new(env);
    let mut supply_positions = Map::new(env);
    let mut assets: Vec<Address> = Vec::new(env);
    let mut keys: Vec<HubAssetKey> = Vec::new(env);

    for leg in legs {
        let asset = Address::generate(env);
        prices.set(
            asset.clone(),
            PriceFeedRaw {
                price_wad: leg.price_wad,
                asset_decimals: leg.decimals,
                timestamp: 0,
            },
        );
        let key = HubAssetKey {
            hub_id: 0,
            asset: asset.clone(),
        };
        supply_positions.set(
            key.clone(),
            AccountPositionRaw {
                scaled_amount: Ray::from_asset(env, leg.amount, leg.decimals).raw(),
                liquidation_threshold: leg.threshold_bps,
                liquidation_bonus: leg.bonus_bps,
                loan_to_value: leg.threshold_bps - 500,
                liquidation_fees: leg.fees_bps,
            },
        );
        assets.push_back(asset);
        keys.push_back(key);
    }

    let account = Account {
        owner: Address::generate(env),
        spoke_id: 1,
        mode: PositionMode::Normal,
        supply_positions,
        borrow_positions: Map::new(env),
    };

    let seized = env.as_contract(&contract, || {
        let mut cache = Context::new_view(env);
        cache.set_prices(prices.clone());
        for key in keys.iter() {
            cache.put_market_index(&key, &index_raw());
        }
        let mut total_collateral = Wad::ZERO;
        for (hub_asset, position) in iter_typed_positions(&account.supply_positions) {
            let feed = cache.cached_price(&hub_asset.asset);
            total_collateral = total_collateral.checked_add(
                env,
                risk::position_value(env, position.scaled_amount, Ray::ONE, feed.price),
            );
        }
        let plan = plan_for_seizure(env, repay_usd_raw, plan_bonus_bps);
        calculate_seized_collateral(env, &account, total_collateral, &plan, &mut cache).0
    });

    (assets, seized)
}

fn leg_entry(seized: &Vec<SeizeEntry>, asset: &Address) -> SeizeEntry {
    seized
        .iter()
        .find(|e| e.hub_asset.asset == *asset)
        .expect("leg missing from the seizure")
}

fn single_leg(env: &Env, leg: LegSpec, repay_usd_raw: i128, bonus_bps: i128) -> Vec<SeizeEntry> {
    let (_, seized) = seize_legs(env, &[leg], repay_usd_raw, bonus_bps);
    seized
}

/// When the collateral is worth exactly the debt, the liquidator gets every stroop back and
/// not one more. The protocol then has no excess to take a cut of.
#[test]
fn seizure_at_exactly_the_debt_value_charges_no_protocol_fee() {
    let env = Env::default();

    let seized = single_leg(
        &env,
        LegSpec::mainnet_xlm(stroops(1_000)),
        1_000 * WAD,
        MAINNET_XLM_BONUS_BPS,
    );

    let entry = seized.get_unchecked(0);
    assert_eq!(entry.amount, stroops(1_000), "the whole position is seized");
    assert_eq!(entry.protocol_fee, 0, "zero excess means zero fee");
}

/// One stroop of collateral above the debt is one stroop of realised excess.
/// The fee is bumped off zero to a whole stroop, so it consumes the entire
/// excess. It must never exceed the excess. Otherwise the net of the liquidator goes
/// negative.
#[test]
fn a_one_stroop_excess_is_charged_at_most_one_stroop_of_fee() {
    let env = Env::default();

    let seized = single_leg(
        &env,
        LegSpec::mainnet_xlm(stroops(1_000) + 1),
        1_000 * WAD,
        MAINNET_XLM_BONUS_BPS,
    );

    let entry = seized.get_unchecked(0);
    assert_eq!(entry.amount, stroops(1_000) + 1, "the position clamps");

    let realised_excess = entry.amount - stroops(1_000);
    assert_eq!(realised_excess, 1);
    assert_eq!(
        entry.protocol_fee, 1,
        "the fee bump takes the whole one-stroop excess"
    );
    assert!(
        entry.protocol_fee <= realised_excess,
        "fee {} exceeds the realised excess {}",
        entry.protocol_fee,
        realised_excess
    );
}

/// Collateral exactly equal to `repayment * (1 + bonus)` is the point where the
/// clamp stops binding. The fee here must equal the unclamped fee, because the
/// whole bonus is realised at that boundary and not one stroop more.
#[test]
fn seizure_exactly_at_the_bonus_boundary_charges_the_full_bonus_fee() {
    let env = Env::default();

    let seized = single_leg(
        &env,
        LegSpec::mainnet_xlm(stroops(1_090)),
        1_000 * WAD,
        MAINNET_XLM_BONUS_BPS,
    );

    let entry = seized.get_unchecked(0);
    assert_eq!(entry.amount, stroops(1_090), "the seizure just fits");
    assert_eq!(
        entry.protocol_fee,
        (stroops(1_090) - stroops(1_000)) * i128::from(MAINNET_XLM_FEES_BPS) / 10_000,
        "the boundary fee equals the unclamped fee"
    );
}

/// Fee rates are per collateral leg. With room to spare on both legs, each one
/// charges its own rate against its own realised bonus, never a blended rate.
#[test]
fn each_leg_charges_its_own_fee_rate_on_its_own_realised_bonus() {
    let env = Env::default();

    let (assets, seized) = seize_legs(
        &env,
        &[
            LegSpec::mainnet_xlm(stroops(1_000)).with_fees(1_200),
            LegSpec::mainnet_xlm(stroops(3_000)).with_fees(100),
        ],
        1_000 * WAD,
        MAINNET_XLM_BONUS_BPS,
    );

    // $4000 of collateral against a $1090 seizure. Neither leg clamps, and the
    // seizure splits 1:3 by value.
    let cheap = leg_entry(&seized, &assets.get_unchecked(0));
    assert_eq!(cheap.amount, stroops(272) + 5_000_000);
    assert_eq!(
        cheap.protocol_fee,
        (cheap.amount - stroops(250)) * 1_200 / 10_000,
        "12% of its own 22.5-token bonus"
    );

    let dear = leg_entry(&seized, &assets.get_unchecked(1));
    assert_eq!(dear.amount, stroops(817) + 5_000_000);
    assert_eq!(
        dear.protocol_fee,
        (dear.amount - stroops(750)) * 100 / 10_000,
        "1% of its own 67.5-token bonus"
    );
}

/// Every leg's seizure is `repayment * (1 + bonus) * leg_value / total_value`,
/// so the clamp condition `seizure > position` reduces to
/// `repayment * (1 + bonus) > total_value`, identical for every leg. A bad
/// debt close therefore clamps all legs at once and charges no fee anywhere,
/// whatever each leg's fee rate is.
#[test]
fn a_bad_debt_close_clamps_every_leg_and_charges_no_fee_on_any_of_them() {
    let env = Env::default();

    let (assets, seized) = seize_legs(
        &env,
        &[
            LegSpec::mainnet_xlm(stroops(200)).with_fees(1_200),
            LegSpec::mainnet_xlm(stroops(800)).with_fees(100),
        ],
        1_000 * WAD,
        MAINNET_XLM_BONUS_BPS,
    );

    let first = leg_entry(&seized, &assets.get_unchecked(0));
    let second = leg_entry(&seized, &assets.get_unchecked(1));
    assert_eq!(first.amount, stroops(200), "leg clamps to its position");
    assert_eq!(second.amount, stroops(800), "leg clamps to its position");
    assert_eq!(first.protocol_fee, 0, "no realised excess on a bad debt");
    assert_eq!(second.protocol_fee, 0, "no realised excess on a bad debt");
}

/// Because the clamp condition is leg-independent, a mixed clamp exists only
/// inside the rounding noise at the exact boundary. At that boundary, two legs land
/// on their whole position and the third lands one stroop short of it. Each leg
/// still charges its own rate on its own excess.
#[test]
fn at_the_clamp_boundary_legs_split_by_rounding_yet_keep_their_own_fee_rates() {
    let env = Env::default();

    // $1090 of collateral against a $1000 repayment at a 9% bonus. The seizure
    // is worth exactly the collateral, and the shares do not divide evenly.
    let (assets, seized) = seize_legs(
        &env,
        &[
            LegSpec::mainnet_xlm(3_333_333_333).with_fees(1_200),
            LegSpec::mainnet_xlm(3_636_363_636).with_fees(100),
            LegSpec::mainnet_xlm(3_930_303_031).with_fees(0),
        ],
        1_000 * WAD,
        MAINNET_XLM_BONUS_BPS,
    );

    let clamped_dear = leg_entry(&seized, &assets.get_unchecked(0));
    let clamped_cheap = leg_entry(&seized, &assets.get_unchecked(1));
    let unclamped = leg_entry(&seized, &assets.get_unchecked(2));

    assert_eq!(
        clamped_dear.amount, 3_333_333_333,
        "leg reaches its position"
    );
    assert_eq!(
        clamped_cheap.amount, 3_636_363_636,
        "leg reaches its position"
    );
    assert_eq!(
        unclamped.amount, 3_930_303_030,
        "the floored leg stays one stroop below its position"
    );

    assert_eq!(clamped_dear.protocol_fee, 33_027_522, "12% leg");
    assert_eq!(clamped_cheap.protocol_fee, 3_002_502, "1% leg");
    assert_eq!(unclamped.protocol_fee, 0, "0% leg pays nothing");

    // Each fee is bounded by the excess its own leg realised over its own share
    // of the repayment.
    for (entry, base) in [
        (&clamped_dear, 3_058_104_893i128),
        (&clamped_cheap, 3_336_113_427),
        (&unclamped, 3_605_782_596),
    ] {
        assert!(
            entry.protocol_fee <= entry.amount - base,
            "fee {} exceeds the leg's realised excess {}",
            entry.protocol_fee,
            entry.amount - base
        );
    }
}

/// With no bonus the repayment share is the seizure, so there is never an excess
/// and never a fee, whether or not the seizure clamps.
#[test]
fn a_zero_bonus_never_charges_a_protocol_fee() {
    let env = Env::default();

    let mut fits = LegSpec::mainnet_xlm(stroops(2_000));
    fits.bonus_bps = 0;
    let unclamped = single_leg(&env, fits, 1_000 * WAD, 0).get_unchecked(0);
    assert_eq!(unclamped.amount, stroops(1_000), "seizure is the repayment");
    assert_eq!(unclamped.protocol_fee, 0);

    let mut clamps = LegSpec::mainnet_xlm(stroops(500));
    clamps.bonus_bps = 0;
    let clamped = single_leg(&env, clamps, 1_000 * WAD, 0).get_unchecked(0);
    assert_eq!(clamped.amount, stroops(500), "seizure clamps");
    assert_eq!(clamped.protocol_fee, 0);
}

/// The per-account bonus ceiling is derived from the threshold:
/// `threshold * (1 + bonus) <= 100%`. At that ceiling a clamped seizure must
/// still charge only on the excess it realised, not on the 28.2% it asked for.
#[test]
fn at_the_derived_max_bonus_the_fee_follows_the_realised_excess() {
    let env = Env::default();

    let max = max_bonus_for_threshold(&env, Wad::from(7_800 * WAD / 10_000));
    assert_eq!(max.raw(), 2_820, "ceiling derived from the 78% threshold");

    // With $1200 of collateral, the 28.2% bonus asks for $1282 and clamps.
    let mut leg = LegSpec::mainnet_xlm(stroops(1_200));
    leg.bonus_bps = max.raw() as u32;
    let entry = single_leg(&env, leg, 1_000 * WAD, max.raw()).get_unchecked(0);

    assert_eq!(entry.amount, stroops(1_200), "seizure clamps to collateral");
    let realised_excess = entry.amount - stroops(1_000);
    assert_eq!(
        entry.protocol_fee,
        realised_excess * i128::from(MAINNET_XLM_FEES_BPS) / 10_000,
        "12% of the 200 tokens actually realised, not of the 282 requested"
    );
    assert!(
        entry.amount - stroops(1_000) - entry.protocol_fee > 0,
        "liquidator keeps a positive net"
    );
}

/// When the whole bonus is worth less than one unit of the asset,
/// `protocol_fee_ray > 0 && fee_asset == 0` bumps the fee to a whole unit, but
/// never above the whole units realised above the repayment share. At one stroop
/// of repayment the seizure floors back to the repayment itself, so nothing is
/// realised and nothing is charged.
#[test]
fn the_dust_fee_bump_never_exceeds_the_realised_excess() {
    let env = Env::default();

    // With one stroop of repayment against ample collateral, the seizure is 1.09 stroops.
    let repay_stroops = 1i128;
    let entry = single_leg(
        &env,
        LegSpec::mainnet_xlm(stroops(1_000)),
        WAD / 10_000_000,
        MAINNET_XLM_BONUS_BPS,
    )
    .get_unchecked(0);

    assert_eq!(entry.amount, 1, "1.09 stroops floors back to 1");
    let realised_excess = entry.amount - repay_stroops;
    assert_eq!(realised_excess, 0, "nothing above the repayment was seized");
    assert_eq!(entry.protocol_fee, 0, "no realised excess, no fee");
    assert_eq!(entry.amount - repay_stroops - entry.protocol_fee, 0);
}

/// A fee rate just below 100% floors to a whole unit on its own, without the
/// bump. An 11.9-stroop repayment share seizes 12.971 stroops, which floors to
/// 12. Less than one whole stroop is realised above the share, so the cap takes
/// the fee to zero.
#[test]
fn a_fee_rate_near_one_is_capped_at_the_realised_excess() {
    let env = Env::default();

    let entry = single_leg(
        &env,
        LegSpec::mainnet_xlm(stroops(1_000)).with_fees(9_999),
        119 * WAD / 100_000_000,
        MAINNET_XLM_BONUS_BPS,
    )
    .get_unchecked(0);

    assert_eq!(entry.amount, 12, "12.971 stroops floors to 12");
    assert_eq!(entry.protocol_fee, 0, "0.1 stroop realised floors to zero");
}

/// A two-decimal asset at $0.13: the leg's units are coarse enough that both the
/// seizure and the fee floor visibly, and the fee must still land inside the
/// floored excess.
#[test]
fn a_two_decimal_asset_at_a_non_unit_price_charges_within_the_floored_excess() {
    let env = Env::default();

    // 1000 tokens at two decimals.
    let mut leg = LegSpec::mainnet_xlm(100_000);
    leg.decimals = 2;
    leg.price_wad = 130_000_000_000_000_000;
    let entry = single_leg(&env, leg, 100 * WAD, MAINNET_XLM_BONUS_BPS).get_unchecked(0);

    // $109 of seizure at $0.13 is 838.4615.. tokens, floored to 838.46.
    assert_eq!(entry.amount, 83_846);
    assert_eq!(entry.protocol_fee, 830);
    // $100 of repayment at $0.13 is 769.2307.. tokens.
    let realised_excess = entry.amount - 76_923;
    assert!(
        entry.protocol_fee <= realised_excess,
        "fee {} exceeds the realised excess {realised_excess}",
        entry.protocol_fee
    );
}

/// The same trade on an eighteen-decimal asset, the maximum the protocol allows.
/// Ray headroom above eighteen decimals is only nine digits, so this is where a
/// rescale would break first.
#[test]
fn an_eighteen_decimal_asset_at_a_non_unit_price_charges_within_the_realised_excess() {
    let env = Env::default();

    let mut leg = LegSpec::mainnet_xlm(1_000 * WAD);
    leg.decimals = 18;
    leg.price_wad = 130_000_000_000_000_000;
    let entry = single_leg(&env, leg, 100 * WAD, MAINNET_XLM_BONUS_BPS).get_unchecked(0);

    assert_eq!(entry.amount, 838_461538461538461538);
    assert_eq!(entry.protocol_fee, 8_307692307692307692);
    let realised_excess = entry.amount - 769_230769230769230769;
    assert!(
        entry.protocol_fee <= realised_excess,
        "fee {} exceeds the realised excess {realised_excess}",
        entry.protocol_fee
    );
}

/// A repayment can be so small against so expensive an asset that the seizure rounds to
/// zero. The plan skips the leg outright and does not emit it with a zero amount,
/// because `LiquidationPlan::validate` would reject a zero amount.
#[test]
fn a_leg_whose_seizure_rounds_to_zero_is_skipped_entirely() {
    let env = Env::default();

    let mut leg = LegSpec::mainnet_xlm(1);
    leg.decimals = 0;
    leg.price_wad = WAD * 1_000_000;
    let seized = single_leg(&env, leg, 100_000, MAINNET_XLM_BONUS_BPS);

    assert_eq!(seized.len(), 0, "no entry is emitted for a zero seizure");
}

/// The sibling of the above on the floor path: a leg so small that its share of
/// the seizure lands just under one stroop is dropped, while the legs beside it
/// are seized normally.
#[test]
fn a_sub_unit_leg_is_dropped_while_its_siblings_are_still_seized() {
    let env = Env::default();

    let (assets, seized) = seize_legs(
        &env,
        &[
            LegSpec::mainnet_xlm(1),
            LegSpec::mainnet_xlm(5_449_999_999),
            LegSpec::mainnet_xlm(5_450_000_000),
        ],
        1_000 * WAD,
        MAINNET_XLM_BONUS_BPS,
    );

    assert_eq!(seized.len(), 2, "the dust leg is dropped");
    assert!(
        !seized
            .iter()
            .any(|e| e.hub_asset.asset == assets.get_unchecked(0)),
        "the dust leg must not appear"
    );
    assert_eq!(
        leg_entry(&seized, &assets.get_unchecked(1)).amount,
        5_449_999_999
    );
    assert_eq!(
        leg_entry(&seized, &assets.get_unchecked(2)).amount,
        5_450_000_000
    );
}

// --- the band and insolvent arm boundary ----------------------------------

/// A cap of exactly zero is the solvent edge of the band. A partial is taken
/// whole at a zero bonus, and the collateral coverage stays unchanged.
#[test]
fn a_zero_hf_preserving_cap_admits_a_partial_at_zero_bonus() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let s = snap(500 * WAD, 500 * WAD, 400 * WAD, 8 * WAD / 10, 8 * WAD / 10);
        assert_eq!(
            max_hf_preserving_bonus_bps(&env, &s),
            Some(HfPreservingBonusCap::NonNegative(Bps::ZERO)),
            "fixture must sit exactly on the cap == 0 boundary"
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (hub_asset.clone(), 100_0000000i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);

        assert_eq!(plan.repay_usd.raw(), 100 * WAD, "partial accepted");
        assert_eq!(plan.bonus.raw(), 0);
        assert!(plan.full_close);
    });
}

/// One basis point below cover, the account is insolvent. The base bonus is
/// paid, and the quote is the collateral backing.
#[test]
fn a_one_bp_negative_cap_takes_the_insolvent_arm_at_the_base_bonus() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());

        let hf = 799_920_000_000_000_000i128;
        let debt = Wad::from(400 * WAD).div(&env, Wad::from(hf)).raw();
        let s = snap(debt, 500 * WAD, 400 * WAD, 8 * WAD / 10, hf);
        assert_eq!(
            max_hf_preserving_bonus_bps(&env, &s),
            Some(HfPreservingBonusCap::BelowZero),
            "fixture must sit one bp below the cap == 0 boundary"
        );
        let bounds = BonusBounds {
            base: Bps::from(500i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        let payments = vec![&env, (hub_asset.clone(), 100_0000000i128)];
        let plan =
            normalize_repayment_plan(&env, &account, &payments, &s, bounds, &curve, &mut cache);

        assert_eq!(plan.repay_usd.raw(), 100 * WAD, "partial accepted");
        assert_eq!(plan.bonus.raw(), 500, "the base bonus is paid");
        assert!(!plan.full_close);
    });
}

/// Insolvency is `C < D`. At `C == D` the floored health factor sits one WAD
/// unit below the half-up seizure proportion, so the cap rounds to `-1`. The
/// covered account still takes the band quote with the cap clamped to zero, so
/// a full close seizes exactly the collateral and leaves no debt to socialize.
/// One raw WAD unit below cover the account takes the insolvent quote.
///
/// See `docs/reference/formulas.md#liquidation-sizing-and-fees`
#[test]
fn an_exactly_covered_account_quotes_the_full_debt_at_zero_bonus_not_the_insolvent_arm() {
    let env = Env::default();
    let (contract, hub_asset, account) = repayment_fixture(&env);
    env.as_contract(&contract, || {
        let mut cache = Context::new_view(&env);
        cache.set_prices(single_price(&env, &hub_asset.asset));
        cache.put_market_index(&hub_asset, &index_raw());
        let curve = LiquidationCurve::from_config(&default_spoke_config());

        for (collateral, weighted) in [(3 * WAD, 2 * WAD), (300 * WAD, 200 * WAD)] {
            let snap_at = |debt: i128| {
                snap(
                    debt,
                    collateral,
                    weighted,
                    Wad::from(weighted).div(&env, Wad::from(collateral)).raw(),
                    Wad::from(weighted)
                        .div_floor_saturating(&env, Wad::from(debt))
                        .raw(),
                )
            };
            let covered = snap_at(collateral);
            let below_cover = snap_at(collateral + 1);
            assert_eq!(covered.proportion_seized.raw(), covered.hf.raw() + 1);
            assert_eq!(
                max_hf_preserving_bonus_bps(&env, &covered),
                Some(HfPreservingBonusCap::BelowZero)
            );
            assert_eq!(
                max_hf_preserving_bonus_bps(&env, &below_cover),
                Some(HfPreservingBonusCap::BelowZero)
            );
            let bounds_for = |s: &LiquidationSnapshot| BonusBounds {
                base: Bps::from(500i128),
                max: max_bonus_for_threshold(&env, s.proportion_seized),
            };

            let debt_stroops = collateral / 100_000_000_000;
            let payments = vec![&env, (hub_asset.clone(), debt_stroops)];
            let plan = normalize_repayment_plan(
                &env,
                &account,
                &payments,
                &covered,
                bounds_for(&covered),
                &curve,
                &mut cache,
            );
            assert_eq!(plan.bonus.raw(), 0, "the negative cap is clamped to zero");
            assert!(plan.full_close);
            assert_eq!(plan.repay_usd.raw(), collateral, "the full debt is repaid");

            let (ideal, bonus) =
                estimate_liquidation_amount(&env, &below_cover, bounds_for(&below_cover), &curve);
            assert_eq!(bonus.raw(), 500, "below cover pays the base bonus");
            assert_eq!(ideal.raw(), collateral * 20 / 21, "floor(C / 1.05)");
        }
    });
}

#[test]
fn an_exact_cover_with_zero_stamped_bonus_still_quotes_the_full_debt() {
    let env = Env::default();
    let curve = LiquidationCurve::from_config(&default_spoke_config());
    for collateral in [3 * WAD, 300 * WAD] {
        let s = snap(
            collateral,
            collateral,
            collateral * 8 / 10,
            8 * WAD / 10,
            8 * WAD / 10,
        );
        let bounds = BonusBounds {
            base: Bps::from(0i128),
            max: max_bonus_for_threshold(&env, s.proportion_seized),
        };

        assert_eq!(
            max_hf_preserving_bonus_bps(&env, &s),
            Some(HfPreservingBonusCap::NonNegative(Bps::ZERO))
        );
        assert_eq!(
            estimate_liquidation_amount(&env, &s, bounds, &curve),
            (Wad::from(collateral), Bps::from(0i128)),
        );
    }
}

// --- small-position liquidation profitability -----------------------------
//
// A liquidation can lose money to rounding below the position value
// `V < L_round / (b * (1 - f))`, where `L_round` bounds the summed rounding loss,
// `b` the bonus and `f` the protocol's cut of the bonus.
//
// A debt leg paid at its asset-unit ceiling (`unscale_borrow_ceil` in
// `calculate_repayment_amounts`) is credited only the floor value of the debt
// it clears, so the liquidator absorbs under one debt unit per such leg. On the
// collateral leg, per seized position:
//
//   1. `capped_ray.to_asset_floor(&env, decimals)` on a partial seizure loses at most 1 unit
//   2. the dust fee bump, `protocol_fee_ray > 0 && fee_asset == 0` adds at most 1 unit
//
// So `L_round = 2 units of collateral` per leg, plus one debt unit per leg
// paid at its ceiling, is a worst-case bound and not a guaranteed loss. Seizure is
// pro-rata across every collateral the account holds, so `L_round` scales with the
// leg count.
//
// See `docs/reference/formulas.md#liquidation-sizing-and-fees`

/// The debt-leg half of that claim. A full close pays `ceil(debt)` asset units,
/// but `RepayEntry::usd_wad` is the floor value of the debt cleared, so the
/// rounded-up fraction buys no collateral. A later sub-unit trim keeps the
/// amount at the ceiling and the credit at that floor value.
#[test]
fn the_debt_legs_asset_unit_ceiling_is_not_credited() {
    let env = Env::default();
    let contract = env.register(Controller, (Address::generate(&env),));
    let asset = Address::generate(&env);
    let hub_asset = HubAssetKey {
        hub_id: 0,
        asset: asset.clone(),
    };

    // The debt has zero decimals and is worth exactly 1.5 tokens. The exact value is
    // 1.5 WAD, and the closeable amount is 2 units.
    let mut borrow_positions = Map::new(&env);
    borrow_positions.set(
        hub_asset.clone(),
        DebtPositionRaw {
            scaled_amount: RAY * 3 / 2,
        },
    );
    let account = Account {
        owner: Address::generate(&env),
        spoke_id: 1,
        mode: PositionMode::Normal,
        supply_positions: Map::new(&env),
        borrow_positions,
    };

    env.as_contract(&contract, || {
        let mut prices = Map::new(&env);
        prices.set(
            asset.clone(),
            PriceFeedRaw {
                price_wad: WAD,
                asset_decimals: 0,
                timestamp: 0,
            },
        );
        let mut cache = Context::new_view(&env);
        cache.set_prices(prices);
        cache.put_market_index(&hub_asset, &index_raw());

        let payments = vec![&env, (hub_asset.clone(), 2i128)];
        let mut refunds = Vec::new(&env);
        let (total, repaid) =
            calculate_repayment_amounts(&env, &payments, &account, &mut refunds, &mut cache);

        assert_eq!(refunds.len(), 0, "2 units is exactly the closeable amount");
        assert_eq!(repaid.get_unchecked(0).amount, 2);
        assert_eq!(
            total.raw(),
            3 * WAD / 2,
            "the credit is the 1.5-token debt, not the price of the ceiling",
        );

        let mut plan = NormalizedRepaymentPlan {
            repaid,
            refunds,
            full_close: true,
            repays_all_debt: true,
            ..plan_for_seizure(&env, total.raw(), 0)
        };
        // A quarter-token excess floors to no removed unit.
        release_unbacked_repayment(&env, &mut plan, Wad::from(WAD / 4));
        let kept = plan.repaid.get_unchecked(0);
        assert_eq!((kept.amount, kept.usd_wad), (2, 3 * WAD / 2));
        assert_eq!(plan.repay_usd.raw(), 3 * WAD / 2);
        assert!(
            plan.refunds.is_empty(),
            "an unchanged token amount has no refund"
        );
        assert!(!plan.full_close);
        assert!(!plan.repays_all_debt);
    });
}

/// A collateral fixture with the decimals, bonus, fee and `max_sanity_price_wad`
/// of one `configs/mainnet` listing, and a selected USD price. The fixtures are
/// a sample of the listings, not all of them. The selected price is not a live
/// quote.
#[derive(Clone, Copy)]
struct ListedCollateral {
    label: &'static str,
    decimals: u32,
    price_wad: i128,
    max_price_wad: i128,
    bonus_bps: i128,
    fees_bps: u32,
}

const LISTED_COLLATERALS: [ListedCollateral; 7] = [
    ListedCollateral {
        label: "SolvBTC (spoke 1)",
        decimals: 8,
        price_wad: 120_000 * WAD,
        max_price_wad: 300_000 * WAD,
        bonus_bps: 900,
        fees_bps: 1_200,
    },
    ListedCollateral {
        label: "xSolvBTCSolvBTC_LP (spoke 6)",
        decimals: 7,
        price_wad: 12_000 * WAD,
        max_price_wad: 12_000 * WAD,
        bonus_bps: 1_000,
        fees_bps: 1_000,
    },
    ListedCollateral {
        label: "SPIKOUKTBL (spoke 3)",
        decimals: 5,
        price_wad: 1_480_358_160_000_000_000,
        max_price_wad: 1_480_358_160_000_000_000,
        bonus_bps: 600,
        fees_bps: 1_200,
    },
    ListedCollateral {
        label: "XAUM (spoke 8)",
        decimals: 9,
        price_wad: 6_000 * WAD,
        max_price_wad: 12_000 * WAD,
        bonus_bps: 800,
        fees_bps: 1_000,
    },
    ListedCollateral {
        label: "XLM (spoke 1)",
        decimals: 7,
        price_wad: WAD,
        max_price_wad: WAD,
        bonus_bps: 900,
        fees_bps: 1_200,
    },
    ListedCollateral {
        label: "PYUSD (spoke 5, lowest bonus listed)",
        decimals: 7,
        price_wad: 1_050_000_000_000_000_000,
        max_price_wad: 1_050_000_000_000_000_000,
        bonus_bps: 300,
        fees_bps: 1_000,
    },
    ListedCollateral {
        label: "USST (spoke 5)",
        decimals: 18,
        price_wad: 1_089_700_000_000_000_000,
        max_price_wad: 1_089_700_000_000_000_000,
        bonus_bps: 500,
        fees_bps: 1_000,
    },
];

/// Basis-points denominator.
const BPS_DENOM: i128 = BPS;

/// One asset unit of this collateral, valued in WAD USD.
fn unit_value_usd_wad(c: &ListedCollateral) -> i128 {
    c.price_wad / 10i128.pow(c.decimals)
}

/// `L_round` for one seized leg. It is the seizure floor plus the dust fee bump.
fn rounding_loss_usd_wad(c: &ListedCollateral) -> i128 {
    2 * unit_value_usd_wad(c)
}

/// `V* = L_round / (b * (1 - f))` in WAD USD. It is the repayment below which the
/// bonus cannot cover the rounding, for `legs` seized collateral positions.
fn unprofitable_below_usd_wad(c: &ListedCollateral, legs: i128) -> i128 {
    let numerator = rounding_loss_usd_wad(c) * legs * BPS_DENOM * BPS_DENOM;
    let denominator = c.bonus_bps * (BPS_DENOM - i128::from(c.fees_bps));
    numerator / denominator + 1
}

/// The closed form, evaluated against the configured floor rather than a
/// liquidation, at each fixture's `max_sanity_price_wad`. The unit value, and so
/// the threshold, is largest there. `MinBorrowCollateralUsd` gates every borrow.
/// `BAD_DEBT_USD_THRESHOLD` promotes anything smaller to a full close or to
/// permissionless socialization. The floor is therefore the smallest position that a
/// liquidator is ever asked to clear at a profit.
#[test]
fn the_min_borrow_collateral_floor_clears_the_unprofitability_threshold_at_each_max_price() {
    let floor = DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD;

    assert_eq!(
        BAD_DEBT_USD_THRESHOLD, floor,
        "the dust-socialization gate and the borrow floor are the same number",
    );

    for listed in LISTED_COLLATERALS.iter() {
        let c = &ListedCollateral {
            price_wad: listed.max_price_wad,
            ..*listed
        };
        // Worst case: the account holds the maximum number of supply positions
        // and every one of them is this asset, so every leg pays L_round.
        let legs = i128::from(POSITION_LIMIT_MAX);
        let threshold = unprofitable_below_usd_wad(c, legs);

        assert!(
            threshold < floor,
            "{}: unprofitable below {} wad, floor is only {} wad",
            c.label,
            threshold,
            floor,
        );
        // At least a 10x margin. The tightest fixture, SolvBTC at 8 decimals
        // and $300k, leaves about 13x.
        assert!(
            threshold * 10 < floor,
            "{}: margin over the floor fell below 10x ({} wad vs {} wad)",
            c.label,
            threshold,
            floor,
        );
    }
}

/// The same claim, run through `calculate_seized_collateral` instead of the
/// closed form, at each fixture's selected price and at its
/// `max_sanity_price_wad`: at a floor-sized repayment the liquidator receives
/// more than it paid, and its shortfall against the ideal `repay * b * (1 - f)`
/// never exceeds `L_round`.
#[test]
fn a_floor_sized_liquidation_pays_the_liquidator_for_each_collateral_fixture() {
    let env = Env::default();
    let floor = DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD;

    let priced = LISTED_COLLATERALS.iter().flat_map(|listed| {
        [
            *listed,
            ListedCollateral {
                price_wad: listed.max_price_wad,
                ..*listed
            },
        ]
    });
    for c in priced {
        let c = &c;
        // Collateral is ample. The seizure must not clamp. Otherwise the floor site
        // and the fee bump never fire.
        let collateral_units = Wad::from(10_000 * WAD)
            .div(&env, Wad::from(c.price_wad))
            .to_token(&env, c.decimals);

        let leg = LegSpec {
            amount: collateral_units,
            decimals: c.decimals,
            price_wad: c.price_wad,
            bonus_bps: c.bonus_bps as u32,
            fees_bps: c.fees_bps,
            threshold_bps: 7_000,
        };

        let seized = single_leg(&env, leg, floor, c.bonus_bps);
        assert_eq!(seized.len(), 1, "{}: the leg must be seized", c.label);
        let entry = seized.get_unchecked(0);

        let net_units = entry.amount - entry.protocol_fee;
        let net_usd = Wad::from_token(&env, net_units, c.decimals)
            .mul_floor(&env, Wad::from(c.price_wad))
            .raw();

        let profit = net_usd - floor;
        assert!(
            profit > 0,
            "{}: liquidator net {} wad against a {} wad repayment",
            c.label,
            net_usd,
            floor,
        );

        // `repay * b * (1 - f)`, the profit with no rounding at all.
        let ideal =
            floor * c.bonus_bps / BPS_DENOM * (BPS_DENOM - i128::from(c.fees_bps)) / BPS_DENOM;
        assert!(
            ideal - profit <= rounding_loss_usd_wad(c),
            "{}: rounding cost {} wad exceeds the two-unit bound {} wad",
            c.label,
            ideal - profit,
            rounding_loss_usd_wad(c),
        );
    }
}

/// Pins the numbers in the `docs/reference/formulas.md#liquidation-fixture` table.
/// Same fixtures as the test above, in `LISTED_COLLATERALS` order.
#[test]
fn floor_sized_liquidation_profits_match_the_documented_table() {
    let env = Env::default();
    let floor = DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD;

    // (seized units, protocol fee units, liquidator profit in WAD USD)
    let expected: [(i128, i128, i128); 7] = [
        (4_541, 45, 395_200_000_000_000_000),
        (4_583, 41, 450_400_000_000_000_000),
        (358_021, 2_431, 264_005_581_144_000_000),
        (900_000, 6_666, 360_004_000_000_000_000),
        (54_500_000, 540_000, 396_000_000_000_000_000),
        (49_047_619, 142_857, 135_000_010_000_000_000),
        (
            4_817_839_772_414_425_989,
            22_942_094_154_354_409,
            225_000_000_000_000_000,
        ),
    ];

    for (c, want) in LISTED_COLLATERALS.iter().zip(expected.iter()) {
        let collateral_units = Wad::from(10_000 * WAD)
            .div(&env, Wad::from(c.price_wad))
            .to_token(&env, c.decimals);
        let leg = LegSpec {
            amount: collateral_units,
            decimals: c.decimals,
            price_wad: c.price_wad,
            bonus_bps: c.bonus_bps as u32,
            fees_bps: c.fees_bps,
            threshold_bps: 7_000,
        };
        let entry = single_leg(&env, leg, floor, c.bonus_bps).get_unchecked(0);
        let profit = Wad::from_token(&env, entry.amount - entry.protocol_fee, c.decimals)
            .mul_floor(&env, Wad::from(c.price_wad))
            .raw()
            - floor;

        assert_eq!(
            (entry.amount, entry.protocol_fee, profit),
            *want,
            "{}",
            c.label
        );
    }
}

/// Nothing bounds an asset's *unit* value. `MIN_BORROWABLE_ASSET_DECIMALS` is
/// 3 and `validate_sanity_bounds` accepts a price up to
/// `MAX_REASONABLE_PRICE_WAD` ($1e9 per whole token), so one base unit may be
/// worth $1,000,000. That is two hundred thousand times the entire borrow floor. At that
/// granularity a floor-sized liquidation seizes *nothing*. The whole seizure
/// floors to zero units and the leg is dropped, while the repayment still
/// settles and the debt is still burned.
///
/// This is a listing-admission constraint and not a code defect. No asset in
/// `configs/mainnet` is within four orders of magnitude of it. The condition
/// governance must check before listing a collateral is
/// `unit_value <= MinBorrowCollateralUsd * b * (1 - f) / (2 * legs)`.
#[test]
fn an_expensive_low_decimal_collateral_makes_a_floor_sized_liquidation_seize_nothing() {
    let env = Env::default();
    let floor = DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD;

    let hostile = ListedCollateral {
        label: "3-decimal asset at the maximum reasonable price",
        decimals: MIN_BORROWABLE_ASSET_DECIMALS,
        price_wad: MAX_REASONABLE_PRICE_WAD,
        max_price_wad: MAX_REASONABLE_PRICE_WAD,
        bonus_bps: 900,
        fees_bps: 1_200,
    };

    // Listing validation admits both values.
    assert_eq!(hostile.decimals, MIN_BORROWABLE_ASSET_DECIMALS);
    assert_eq!(hostile.price_wad, MAX_REASONABLE_PRICE_WAD);

    assert_eq!(
        unit_value_usd_wad(&hostile),
        MAX_REASONABLE_PRICE_WAD / 10i128.pow(MIN_BORROWABLE_ASSET_DECIMALS)
    );
    assert!(
        unprofitable_below_usd_wad(&hostile, 1) > floor,
        "the closed form must already flag this pair",
    );

    let leg = LegSpec {
        amount: 10,
        decimals: hostile.decimals,
        price_wad: hostile.price_wad,
        bonus_bps: hostile.bonus_bps as u32,
        fees_bps: hostile.fees_bps,
        threshold_bps: 7_000,
    };

    let seized = single_leg(&env, leg, floor, hostile.bonus_bps);
    assert_eq!(
        seized.len(),
        0,
        "a $5.45 seizure of a $1,000,000-per-unit asset rounds to zero units",
    );
}

/// The profitability boundary for a 900 bps bonus and 1,200 bps fee at three
/// decimals. The closed form puts it at a $198 token price; the realised net
/// turns negative at $496, the first price where the floored seizure falls
/// below the repayment share. The fee never exceeds the realised excess, so
/// only the floor loss can take the net below zero. Below the boundary a
/// floor-sized close still pays.
#[test]
fn the_profitability_boundary_at_three_decimals_sits_between_198_and_496_dollars() {
    let env = Env::default();
    let floor = DEFAULT_MIN_BORROW_COLLATERAL_USD_WAD;

    let at_price = |price_usd: i128| -> i128 {
        let c = ListedCollateral {
            label: "3-decimal probe",
            decimals: 3,
            price_wad: price_usd * WAD,
            max_price_wad: price_usd * WAD,
            bonus_bps: 900,
            fees_bps: 1_200,
        };
        let leg = LegSpec {
            amount: 1_000_000,
            decimals: c.decimals,
            price_wad: c.price_wad,
            bonus_bps: c.bonus_bps as u32,
            fees_bps: c.fees_bps,
            threshold_bps: 7_000,
        };
        let seized = single_leg(&env, leg, floor, c.bonus_bps);
        if seized.is_empty() {
            return -floor;
        }
        let entry = seized.get_unchecked(0);
        Wad::from_token(&env, entry.amount - entry.protocol_fee, c.decimals)
            .mul_floor(&env, Wad::from(c.price_wad))
            .raw()
            - floor
    };

    // The closed-form bound `2 * unit <= repay * b * (1 - f)` breaks at $198:
    // 2 * 0.198 = 0.396 = 5 * 0.09 * 0.88.
    assert!(at_price(198) > 0, "the bound must be conservative at $198");
    // The realised net survives past it, and turns negative at $496.
    assert!(at_price(495) > 0, "still profitable one dollar below");
    assert!(at_price(496) < 0, "the realised net turns negative at $496");
}

// --- V-6: splitting a close into N partials is never more profitable --------
//
// When `proportion_seized * (1 + bonus) > HF`, each partial liquidation
// *lowers* the health factor, the bonus curve pays more at the lower health
// factor, and N slices extract more collateral than one close of the summed
// repayment. `max_hf_preserving_bonus_bps` caps the bonus at
// `HF / proportion_seized - 1`, the rate that leaves the health factor
// unchanged, so the next slice is not paid more.
//
// The chain below runs the production plan path in `build_liquidation_plan`'s
// own order: risk totals, seizure proportions, `normalize_repayment_plan` and
// `calculate_seized_collateral`. It feeds each step's seizure and repayment
// back into the book before the next step.

/// Liquidation threshold of the single collateral leg. Because the account
/// holds exactly one collateral asset, this is also `proportion_seized`.
const SPLIT_LT_BPS: u32 = 8_000;
/// The leg's configured liquidation bonus, so `BonusBounds::base` is this.
const SPLIT_BONUS_BPS: u32 = 500;
/// The collateral in the splitting book is $1,125. Against $1,000 of debt, it puts the
/// health factor at 0.9 and keeps it there under a health-factor-preserving seizure.
const SPLIT_COLLATERAL_TOKENS: i128 = 1_125;
/// Debt in the splitting book.
const SPLIT_DEBT_TOKENS: i128 = 1_000;

struct SplitBook {
    contract: Address,
    owner: Address,
    coll: HubAssetKey,
    debt: HubAssetKey,
}

fn split_book(env: &Env) -> SplitBook {
    SplitBook {
        contract: env.register(Controller, (Address::generate(env),)),
        owner: Address::generate(env),
        coll: hub_key(env),
        debt: hub_key(env),
    }
}

impl SplitBook {
    fn prices(&self, env: &Env) -> Map<Address, PriceFeedRaw> {
        let mut prices = Map::new(env);
        prices.set(self.coll.asset.clone(), feed_raw());
        prices.set(self.debt.asset.clone(), feed_raw());
        prices
    }

    fn account(&self, env: &Env, coll_stroops: i128, debt_stroops: i128) -> Account {
        let mut supply_positions = Map::new(env);
        supply_positions.set(
            self.coll.clone(),
            AccountPositionRaw {
                scaled_amount: Ray::from_asset(env, coll_stroops, 7).raw(),
                liquidation_threshold: SPLIT_LT_BPS,
                liquidation_bonus: SPLIT_BONUS_BPS,
                loan_to_value: 7_500,
                liquidation_fees: 0,
            },
        );
        let mut borrow_positions = Map::new(env);
        borrow_positions.set(
            self.debt.clone(),
            DebtPositionRaw {
                scaled_amount: Ray::from_asset(env, debt_stroops, 7).raw(),
            },
        );
        Account {
            owner: self.owner.clone(),
            spoke_id: 1,
            mode: PositionMode::Normal,
            supply_positions,
            borrow_positions,
        }
    }
}

#[derive(Clone, Copy)]
struct SliceOutcome {
    /// Collateral units leaving the account.
    seized: i128,
    /// Debt units the plan actually accepted.
    repaid: i128,
    /// Bonus the plan paid, in basis points.
    bonus_bps: i128,
    /// Health factor the slice started from.
    hf_wad: i128,
}

/// Liquidates a book of `coll_stroops` collateral against `debt_stroops` debt
/// with an offer of `offer_stroops`, through the production plan path.
fn liquidate_slice(
    env: &Env,
    book: &SplitBook,
    coll_stroops: i128,
    debt_stroops: i128,
    offer_stroops: i128,
) -> SliceOutcome {
    let account = book.account(env, coll_stroops, debt_stroops);
    env.as_contract(&book.contract, || {
        let mut cache = Context::new_view(env);
        cache.set_prices(book.prices(env));
        cache.put_market_index(&book.coll, &index_raw());
        cache.put_market_index(&book.debt, &index_raw());

        let totals = risk::calculate_account_risk_totals(
            env,
            &mut cache,
            &account.supply_positions,
            &account.borrow_positions,
        );
        let (proportion_seized, bounds) = calculate_seizure_proportions(
            env,
            &account,
            totals.total_collateral,
            totals.weighted_collateral,
            &mut cache,
        );
        let s = LiquidationSnapshot {
            total_debt: totals.total_debt,
            total_collateral: totals.total_collateral,
            weighted_collateral: totals.weighted_collateral,
            proportion_seized,
            hf: totals.health_factor,
        };
        let curve = LiquidationCurve::from_config(&default_spoke_config());
        let payments = vec![env, (book.debt.clone(), offer_stroops)];
        let plan =
            normalize_repayment_plan(env, &account, &payments, &s, bounds, &curve, &mut cache);
        let seized =
            calculate_seized_collateral(env, &account, totals.total_collateral, &plan, &mut cache)
                .0;

        SliceOutcome {
            seized: seized.iter().map(|e| e.amount).sum(),
            repaid: plan.repaid.iter().map(|e| e.amount).sum(),
            bonus_bps: plan.bonus.raw(),
            hf_wad: totals.health_factor.raw(),
        }
    })
}

/// The splitting book meets the V-6 precondition: the bonus curve asks for more
/// than the health factor can support, so without the cap every partial would
/// lower the health factor and earn a larger bonus on the next slice. The cap
/// still sits above the base bonus, so the book is outside the below-base band.
#[test]
fn the_splitting_book_is_where_the_curve_out_asks_the_hf_preserving_cap() {
    let env = Env::default();
    let s = snap(
        SPLIT_DEBT_TOKENS * WAD,
        SPLIT_COLLATERAL_TOKENS * WAD,
        SPLIT_COLLATERAL_TOKENS * WAD * i128::from(SPLIT_LT_BPS) / 10_000,
        WAD * i128::from(SPLIT_LT_BPS) / 10_000,
        9 * WAD / 10,
    );
    let cap = clamped_hf_preserving_bonus_bps(&env, &s)
        .expect("cap exists below one WAD")
        .raw();
    let max = max_bonus_for_threshold(&env, s.proportion_seized);
    let curve = LiquidationCurve::from_config(&default_spoke_config());
    let curve_bonus = calculate_linear_bonus_with_target(
        &env,
        s.hf,
        Bps::from(i128::from(SPLIT_BONUS_BPS)),
        max,
        &curve,
        Wad::from(DEFAULT_LIQUIDATION_TARGET_HF_WAD),
    );

    assert_eq!(cap, 1_250, "HF 0.9 over a 0.8 seizure proportion");
    assert!(
        cap >= i128::from(SPLIT_BONUS_BPS),
        "partials must stay legal: cap {cap} is below the base bonus"
    );
    assert!(
        curve_bonus.raw() > cap,
        "the curve must out-ask the cap or the clamp is not exercised: \
         curve={} cap={cap}",
        curve_bonus.raw()
    );
}

/// Four sequential partial liquidations of the same account must not extract
/// more collateral than one liquidation repaying the same total.
#[test]
fn a_chain_of_partial_liquidations_never_out_extracts_one_summed_close() {
    let env = Env::default();
    let book = split_book(&env);
    const SLICES: i128 = 4;

    let coll_0 = stroops(SPLIT_COLLATERAL_TOKENS);
    let debt_0 = stroops(SPLIT_DEBT_TOKENS);
    let slice = stroops(100);

    let mut coll = coll_0;
    let mut debt = debt_0;
    let mut chain_seized = 0i128;
    let mut chain_repaid = 0i128;

    for step in 0..SLICES {
        let out = liquidate_slice(&env, &book, coll, debt, slice);
        assert!(
            out.hf_wad < WAD,
            "step {step} started from a healthy book, so this is not a liquidation chain"
        );
        assert_eq!(out.repaid, slice, "step {step} must take the whole slice");
        assert!(out.seized > 0, "step {step} seized nothing");
        chain_seized += out.seized;
        chain_repaid += out.repaid;
        coll -= out.seized;
        debt -= out.repaid;
    }
    assert_eq!(chain_repaid, slice * SLICES);

    let single = liquidate_slice(&env, &book, coll_0, debt_0, chain_repaid);
    assert_eq!(
        single.repaid, chain_repaid,
        "the single close must take the same repayment as the chain"
    );

    // Allow one unit of floor-rounding slack per step and no more.
    let tolerance = SLICES;
    assert!(
        chain_seized <= single.seized + tolerance,
        "splitting out-extracted a single close: chain={chain_seized} \
         single={} excess={}",
        single.seized,
        chain_seized - single.seized
    );
    assert!(
        chain_seized + tolerance >= single.seized,
        "the chain extracted materially less than one close, so the bound above \
         is slack rather than tight: chain={chain_seized} single={}",
        single.seized
    );
}

/// This test covers the never-recovering path. The account stays liquidatable for the
/// whole chain, and the clamp holds its health factor flat. Without the clamp, each
/// slice would lower the health factor. Eight slices give the decline room to compound.
#[test]
fn a_never_recovering_position_holds_its_health_factor_across_a_long_chain() {
    let env = Env::default();
    let book = split_book(&env);
    const SLICES: i128 = 8;

    let coll_0 = stroops(SPLIT_COLLATERAL_TOKENS);
    let debt_0 = stroops(SPLIT_DEBT_TOKENS);
    let slice = stroops(100);

    let mut coll = coll_0;
    let mut debt = debt_0;
    let mut chain_seized = 0i128;
    let mut chain_repaid = 0i128;
    let mut prev_hf = 0i128;
    let mut prev_bonus = i128::MAX;

    for step in 0..SLICES {
        let out = liquidate_slice(&env, &book, coll, debt, slice);
        assert!(
            out.hf_wad < WAD,
            "step {step}: the position must never recover, got hf={}",
            out.hf_wad
        );
        assert!(
            out.hf_wad >= prev_hf,
            "step {step}: the health factor ratcheted down, {prev_hf} -> {}",
            out.hf_wad
        );
        assert!(
            out.bonus_bps <= prev_bonus,
            "step {step}: the bonus ratcheted up, {prev_bonus} -> {}",
            out.bonus_bps
        );
        prev_hf = out.hf_wad;
        prev_bonus = out.bonus_bps;
        chain_seized += out.seized;
        chain_repaid += out.repaid;
        coll -= out.seized;
        debt -= out.repaid;
    }

    let single = liquidate_slice(&env, &book, coll_0, debt_0, chain_repaid);
    assert_eq!(single.repaid, chain_repaid);
    assert!(
        chain_seized <= single.seized + SLICES,
        "eight slices out-extracted a single close: chain={chain_seized} \
         single={} excess={}",
        single.seized,
        chain_seized - single.seized
    );
}

/// Partials inside the band `D <= C < D * (1 + base)` pay the health-factor-preserving
/// cap, so each slice seizes `repaid * C / D` rounded in the protocol's favour.
/// The collateral coverage never falls and drifts up by less than one bps.
#[test]
fn band_partials_never_lower_the_collateral_coverage() {
    let env = Env::default();
    let book = split_book(&env);
    let slice = stroops(100);
    let (coll_0, debt_0) = (10_333_333_333i128, stroops(SPLIT_DEBT_TOKENS));
    let (mut coll, mut debt) = (coll_0, debt_0);

    for step in 0..5 {
        let out = liquidate_slice(&env, &book, coll, debt, slice);
        assert!(out.hf_wad < WAD, "step {step} is not a liquidation");
        assert!(
            out.bonus_bps < i128::from(SPLIT_BONUS_BPS),
            "step {step} left the band: bonus {}",
            out.bonus_bps
        );
        assert_eq!(out.repaid, slice, "step {step} must take the whole slice");
        let (next_coll, next_debt) = (coll - out.seized, debt - out.repaid);
        assert!(
            next_coll * debt >= coll * next_debt,
            "step {step} lowered coverage: {coll}/{debt} -> {next_coll}/{next_debt}"
        );
        (coll, debt) = (next_coll, next_debt);
    }
    assert!(
        coll * debt_0 * 10_000 <= coll_0 * debt * 10_001,
        "coverage drifted more than one bps: {coll_0}/{debt_0} -> {coll}/{debt}"
    );
}
