use super::*;
use crate::constants::{MAX_LIQUIDATION_TARGET_HF_WAD, WAD};
use crate::math::reference::mul_div_half_up;
use soroban_sdk::testutils::Address as _;
use soroban_sdk::{contract, contractimpl, Address, Env};

#[test]
fn risk_bounds_accepts_valid_triple() {
    let env = Env::default();

    validate_risk_bounds(&env, 7_500, 8_000, 500);
}

#[test]
fn risk_bounds_accepts_threshold_at_bps_with_zero_bonus() {
    let env = Env::default();

    validate_risk_bounds(&env, 9_999, 10_000, 0);
}

#[test]
fn risk_bounds_accepts_exact_seizure_headroom() {
    let env = Env::default();

    validate_risk_bounds(&env, 5_000, 8_000, 2_500);
}

#[test]
fn risk_bounds_accepts_bonus_over_bps_at_low_threshold() {
    let env = Env::default();

    validate_risk_bounds(&env, 999, 1_000, 90_000);
}

#[test]
#[should_panic(expected = "#113")]
fn risk_bounds_rejects_one_bp_past_seizure_headroom() {
    let env = Env::default();

    validate_risk_bounds(&env, 5_000, 8_000, 2_501);
}

#[test]
#[should_panic(expected = "#113")]
fn risk_bounds_rejects_ltv_at_or_above_threshold() {
    let env = Env::default();
    validate_risk_bounds(&env, 8_000, 8_000, 500);
}

#[test]
#[should_panic(expected = "#113")]
fn risk_bounds_rejects_threshold_above_bps() {
    let env = Env::default();
    validate_risk_bounds(&env, 5_000, 10_001, 0);
}

#[test]
#[should_panic(expected = "#113")]
fn risk_bounds_rejects_bonus_breaching_seizure_ceiling() {
    let env = Env::default();

    validate_risk_bounds(&env, 5_000, 9_500, 600);
}

#[test]
fn sanity_bounds_accepts_valid_band() {
    let env = Env::default();
    validate_sanity_bounds(&env, 1, MAX_REASONABLE_PRICE_WAD);
}

#[test]
#[should_panic(expected = "#224")]
fn sanity_bounds_rejects_unset_max() {
    let env = Env::default();
    validate_sanity_bounds(&env, 1, 0);
}

#[test]
#[should_panic(expected = "#224")]
fn sanity_bounds_rejects_min_ge_max() {
    let env = Env::default();
    validate_sanity_bounds(&env, 100, 100);
}

#[test]
#[should_panic(expected = "#224")]
fn sanity_bounds_rejects_max_above_cap() {
    let env = Env::default();
    validate_sanity_bounds(&env, 1, MAX_REASONABLE_PRICE_WAD + 1);
}

#[test]
#[should_panic(expected = "#224")]
fn sanity_bounds_rejects_pinched_band() {
    let env = Env::default();

    validate_sanity_bounds(&env, 999_900_000_000_000_000, 1_000_100_000_000_000_000);
}

#[test]
#[should_panic(expected = "#224")]
fn sanity_bounds_rejects_band_under_min_width_with_floor() {
    let env = Env::default();

    validate_sanity_bounds(&env, 10_000, 10_099);
}

#[test]
fn sanity_bounds_accepts_band_at_min_width() {
    let env = Env::default();

    validate_sanity_bounds(&env, 994_000_000_000_000_000, 1_006_000_000_000_000_000);
}

#[test]
fn single_source_band_accepts_within_threshold() {
    let env = Env::default();

    validate_single_source_sanity_band(&env, false, 9_200, 10_800);
}

#[test]
fn single_source_band_accepts_at_exact_threshold() {
    let env = Env::default();

    validate_single_source_sanity_band(&env, false, 9_000, 11_000);
}

#[test]
#[should_panic(expected = "#226")]
fn single_source_band_rejects_above_threshold() {
    let env = Env::default();

    validate_single_source_sanity_band(&env, false, 8_900, 11_100);
}

#[test]
fn single_source_band_exempts_dual_source() {
    let env = Env::default();

    validate_single_source_sanity_band(&env, true, 1_000, 100_000);
}

#[test]
fn oracle_tolerance_accepts_reciprocal_band() {
    let env = Env::default();

    validate_oracle_tolerance(
        &env,
        &OracleTolerance {
            upper_ratio_bps: 10_500,
            lower_ratio_bps: 9_524,
        },
    );
}

#[test]
#[should_panic(expected = "#208")]
fn oracle_tolerance_rejects_non_reciprocal_lower() {
    let env = Env::default();

    validate_oracle_tolerance(
        &env,
        &OracleTolerance {
            upper_ratio_bps: 10_500,
            lower_ratio_bps: 9_500,
        },
    );
}

#[test]
fn oracle_tolerance_accepts_max_envelope_reciprocal() {
    let env = Env::default();

    validate_oracle_tolerance(
        &env,
        &OracleTolerance {
            upper_ratio_bps: 10_000 + MAX_TOLERANCE,
            lower_ratio_bps: 8_000,
        },
    );
}

#[test]
fn oracle_tolerance_accepts_min_envelope_reciprocal() {
    let env = Env::default();

    let upper = 10_000 + MIN_TOLERANCE;
    let lower = mul_div_half_up(&env, BPS, BPS, i128::from(upper)) as u32;
    validate_oracle_tolerance(
        &env,
        &OracleTolerance {
            upper_ratio_bps: upper,
            lower_ratio_bps: lower,
        },
    );
}

#[test]
fn liquidation_curve_accepts_defaults() {
    let env = Env::default();

    validate_liquidation_curve(
        &env,
        1_020_000_000_000_000_000,
        510_000_000_000_000_000,
        10_000,
    );
}

#[test]
#[should_panic(expected = "#134")]
fn liquidation_curve_rejects_target_hf_at_one() {
    let env = Env::default();
    validate_liquidation_curve(&env, WAD, WAD / 2, 10_000);
}

#[test]
#[should_panic(expected = "#134")]
fn liquidation_curve_rejects_target_hf_below_one() {
    let env = Env::default();
    validate_liquidation_curve(&env, WAD - 1, WAD / 2, 10_000);
}

#[test]
fn liquidation_curve_accepts_target_hf_at_ceiling() {
    let env = Env::default();

    validate_liquidation_curve(&env, MAX_LIQUIDATION_TARGET_HF_WAD, WAD / 2, 10_000);
}

#[test]
#[should_panic(expected = "#134")]
fn liquidation_curve_rejects_target_hf_above_ceiling() {
    let env = Env::default();

    validate_liquidation_curve(&env, MAX_LIQUIDATION_TARGET_HF_WAD + 1, WAD / 2, 10_000);
}

#[test]
#[should_panic(expected = "#134")]
fn liquidation_curve_rejects_hf_for_max_bonus_at_or_above_target() {
    let env = Env::default();
    validate_liquidation_curve(&env, WAD + 100, WAD + 100, 10_000);
}

#[test]
#[should_panic(expected = "#134")]
fn liquidation_curve_rejects_hf_for_max_bonus_zero() {
    let env = Env::default();
    validate_liquidation_curve(&env, WAD + 100, 0, 10_000);
}

#[test]
#[should_panic(expected = "#134")]
fn liquidation_curve_rejects_hf_for_max_bonus_negative() {
    let env = Env::default();
    validate_liquidation_curve(&env, WAD + 100, -1, 10_000);
}

#[test]
fn liquidation_curve_accepts_bonus_factor_at_bps_ceiling() {
    let env = Env::default();
    validate_liquidation_curve(&env, WAD + 100, WAD / 2, BPS as u32);
}

#[test]
#[should_panic(expected = "#134")]
fn liquidation_curve_rejects_bonus_factor_above_bps() {
    let env = Env::default();
    validate_liquidation_curve(&env, WAD + 100, WAD / 2, BPS as u32 + 1);
}

#[test]
#[should_panic(expected = "#134")]
fn liquidation_curve_rejects_bonus_factor_zero() {
    let env = Env::default();

    // Factor 0 pins the bonus at base, making the dynamic curve inert.
    validate_liquidation_curve(&env, WAD + 100, WAD / 2, 0);
}

#[test]
fn cap_domain_accepts_zero_and_reasonable() {
    let env = Env::default();

    require_cap_within_asset_domain(&env, 0, 7);
    require_cap_within_asset_domain(&env, 250_000_000_000_000, 7);
}

#[test]
fn cap_domain_accepts_ceiling_across_listable_decimals() {
    let env = Env::default();

    assert_eq!(max_cap_for_decimals(3), 21_267_647_932_433);
    assert_eq!(max_cap_for_decimals(7), 212_676_479_324_336_539);
    assert_eq!(
        max_cap_for_decimals(18),
        21_267_647_932_433_653_966_460_912_964
    );

    require_cap_within_asset_domain(&env, max_cap_for_decimals(3), 3);
    require_cap_within_asset_domain(&env, max_cap_for_decimals(7), 7);
    require_cap_within_asset_domain(&env, max_cap_for_decimals(18), 18);
}

#[test]
#[should_panic(expected = "#116")]
fn cap_domain_rejects_overflowing_cap() {
    let env = Env::default();

    require_cap_within_asset_domain(&env, i128::MAX - 1, 7);
}

#[test]
#[should_panic(expected = "#116")]
fn cap_domain_rejects_above_ceiling_at_min_listable_decimals() {
    let env = Env::default();

    require_cap_within_asset_domain(&env, max_cap_for_decimals(3) + 1, 3);
}

#[test]
#[should_panic(expected = "#116")]
fn cap_domain_rejects_above_ceiling_at_max_listable_decimals() {
    let env = Env::default();

    require_cap_within_asset_domain(&env, max_cap_for_decimals(18) + 1, 18);
}

#[test]
#[should_panic(expected = "#116")]
fn cap_domain_rejects_i128_max() {
    let env = Env::default();

    require_cap_within_asset_domain(&env, i128::MAX, 7);
}

#[test]
#[should_panic(expected = "#116")]
fn cap_domain_rejects_i128_max_at_min_listable_decimals() {
    let env = Env::default();

    require_cap_within_asset_domain(&env, i128::MAX, 3);
}

#[test]
#[should_panic(expected = "#116")]
fn cap_domain_rejects_i128_max_at_max_listable_decimals() {
    let env = Env::default();

    require_cap_within_asset_domain(&env, i128::MAX, 18);
}

/// The cap ceiling is the pool's entry ceiling in asset units. It is the largest
/// amount whose RAY form is at most `MAX_MARKET_ENTRY_RAY`, so a market
/// supplied at the admitted cap keeps `MARKET_ENTRY_HEADROOM` of room for
/// interest below `MAX_MARKET_VALUE_RAY`.
/// See `docs/reference/formulas.md#numeric-limits`.
#[test]
fn cap_ceiling_is_exactly_the_market_entry_ceiling() {
    let env = Env::default();
    use crate::constants::{MARKET_ENTRY_HEADROOM, MAX_MARKET_ENTRY_RAY, MAX_MARKET_VALUE_RAY};
    use crate::math::fp::Ray;

    assert_eq!(MAX_MARKET_VALUE_RAY, i128::MAX - crate::constants::RAY);
    assert_eq!(
        MAX_MARKET_ENTRY_RAY,
        MAX_MARKET_VALUE_RAY / MARKET_ENTRY_HEADROOM
    );
    assert_eq!(MARKET_ENTRY_HEADROOM, 8);

    for decimals in crate::constants::MIN_ASSET_DECIMALS..=crate::constants::MAX_ASSET_DECIMALS {
        let ceiling = max_cap_for_decimals(decimals);

        assert_eq!(
            Ray::from_asset(&env, ceiling, decimals).to_asset(&env, decimals),
            ceiling
        );

        let unit_in_ray = 10i128.pow(RAY_DECIMALS - decimals);
        assert!(
            ceiling * unit_in_ray <= MAX_MARKET_ENTRY_RAY,
            "ceiling must fit the entry ceiling at {decimals} decimals",
        );
        assert!(
            (ceiling + 1) * unit_in_ray > MAX_MARKET_ENTRY_RAY,
            "ceiling is not tight at {decimals} decimals",
        );
    }
}

/// Expressed in whole tokens the ceiling does not depend on decimals at all:
/// MAX_MARKET_ENTRY_RAY / RAY = 21_267_647_932.433…
#[test]
fn cap_ceiling_is_a_constant_whole_token_count() {
    for decimals in crate::constants::MIN_ASSET_DECIMALS..=crate::constants::MAX_ASSET_DECIMALS {
        assert_eq!(
            max_cap_for_decimals(decimals) / 10i128.pow(decimals),
            21_267_647_932,
        );
    }
}

/// `max_cap_for_decimals` returns 0 above `RAY_DECIMALS` instead of panicking, so only
/// the explicit decimals check in `require_cap_within_asset_domain` raises
/// `AssetDecimalsTooHigh`.
#[test]
fn cap_ceiling_collapses_to_zero_above_ray_decimals() {
    assert_eq!(
        max_cap_for_decimals(RAY_DECIMALS),
        crate::constants::MAX_MARKET_ENTRY_RAY
    );
    assert_eq!(max_cap_for_decimals(RAY_DECIMALS + 1), 0);
}

#[test]
fn cap_at_domain_ceiling_saturates_under_a_floored_supply_index() {
    use crate::constants::SUPPLY_INDEX_FLOOR_RAW;
    use crate::math::fp::Ray;
    use crate::math::reference::mul_div_floor_saturating;

    let env = Env::default();
    let ceiling = max_cap_for_decimals(7);

    require_cap_within_asset_domain(&env, ceiling, 7);

    let scaled = mul_div_floor_saturating(
        &env,
        Ray::from_asset(&env, ceiling, 7).raw(),
        crate::constants::RAY,
        SUPPLY_INDEX_FLOOR_RAW,
    );
    assert_eq!(
        scaled,
        i128::MAX,
        "a ceiling cap at the index floor must saturate, not overflow"
    );
}

#[test]
#[should_panic(expected = "#132")]
fn cap_domain_rejects_decimals_above_ray() {
    let env = Env::default();

    require_cap_within_asset_domain(&env, 100, RAY_DECIMALS + 1);
}

#[contract]
struct WasmReceiver;

#[contractimpl]
impl WasmReceiver {}

#[test]
fn require_positive_accepts_one() {
    let env = Env::default();
    require_positive_amount(&env, 1);
}

#[test]
#[should_panic(expected = "#14")]
fn require_positive_rejects_zero() {
    let env = Env::default();
    require_positive_amount(&env, 0);
}

#[test]
fn require_nonneg_accepts_zero() {
    let env = Env::default();
    require_nonneg_amount(&env, 0);
}

#[test]
#[should_panic(expected = "#14")]
fn require_nonneg_rejects_negative() {
    let env = Env::default();
    require_nonneg_amount(&env, -1);
}

#[test]
fn require_wasm_receiver_accepts_contract() {
    let env = Env::default();
    let receiver = env.register(WasmReceiver, ());
    require_wasm_receiver(&env, &receiver);
}

#[test]
#[should_panic(expected = "#412")]
fn require_wasm_receiver_rejects_account() {
    let env = Env::default();
    let account = Address::generate(&env);
    require_wasm_receiver(&env, &account);
}

#[test]
#[should_panic(expected = "#113")]
fn test_validate_liquidation_fees_rejects_full_bps() {
    let env = Env::default();

    // 100% of the bonus to the protocol leaves the liquidator nothing.
    validate_liquidation_fees(&env, BPS as u32);
}

#[test]
#[should_panic(expected = "#113")]
fn test_validate_liquidation_fees_rejects_above_bps() {
    let env = Env::default();
    validate_liquidation_fees(&env, crate::constants::BPS as u32 + 1);
}

#[test]
fn test_validate_twap_records_accepts_bounds() {
    let env = Env::default();
    validate_twap_records(&env, 1);
    validate_twap_records(&env, MAX_TWAP_RECORDS);
}

#[test]
#[should_panic(expected = "#219")]
fn test_validate_twap_records_rejects_zero() {
    let env = Env::default();
    validate_twap_records(&env, 0);
}

#[test]
#[should_panic(expected = "#228")]
fn test_validate_twap_records_rejects_above_max() {
    let env = Env::default();
    validate_twap_records(&env, MAX_TWAP_RECORDS + 1);
}

#[test]
fn require_non_empty_payments_accepts_a_populated_batch() {
    let env = Env::default();
    let payments = soroban_sdk::vec![&env, 1i128];
    require_non_empty_payments(&env, &payments);
}

#[test]
#[should_panic(expected = "#16")]
fn require_non_empty_payments_rejects_an_empty_batch() {
    let env = Env::default();
    let payments: soroban_sdk::Vec<i128> = soroban_sdk::Vec::new(&env);
    require_non_empty_payments(&env, &payments);
}

/// The widest deployed LP bands span a 10x range in LP fair value. The cap admits them.
#[test]
fn lp_sanity_band_admits_a_tenfold_fair_value_range() {
    let env = Env::default();

    validate_lp_sanity_band(&env, WAD, 10 * WAD);
}

#[test]
#[should_panic(expected = "#226")]
fn lp_sanity_band_rejects_a_twentyfold_fair_value_range() {
    let env = Env::default();

    validate_lp_sanity_band(&env, WAD, 20 * WAD);
}

/// Every Aquarius LP band in `configs/*/markets.json` passes the cap. A failing band
/// reverts its listing only after the full timelock.
#[test]
fn lp_sanity_band_admits_every_deployed_band() {
    let env = Env::default();

    // (min_sanity_price_wad, max_sanity_price_wad)
    let bands: [(i128, i128); 11] = [
        // mainnet XLMUSDC_LP
        (450_000_000_000_000_000, 2_500_000_000_000_000_000),
        // mainnet XLMSolvBTC_LP
        (25_000_000_000_000_000_000, 250_000_000_000_000_000_000),
        // mainnet xSolvBTCSolvBTC_LP
        (
            4_000_000_000_000_000_000_000,
            12_000_000_000_000_000_000_000,
        ),
        // mainnet CETESUSDC_LP
        (430_000_000_000_000_000, 610_000_000_000_000_000),
        // mainnet USTRYUSDC_LP
        (1_740_000_000_000_000_000, 2_440_000_000_000_000_000),
        // mainnet USDYUSDC_LP
        (1_790_000_000_000_000_000, 2_510_000_000_000_000_000),
        // mainnet XAUMUSDC_LP
        (6_000_000_000_000_000_000, 25_000_000_000_000_000_000),
        // mainnet PYUSDUSDC_LP
        (900_000_000_000_000_000, 1_200_000_000_000_000_000),
        // mainnet XLMAQUA_LP
        (5_356_670_329_052_813, 53_566_703_290_528_136),
        // mainnet AQUAUSDC_LP
        (12_851_039_215_266_326, 128_510_392_152_663_280),
        // testnet XLMUSDC_LP
        (400_000_000_000_000_000, 3_000_000_000_000_000_000),
    ];
    for (min_wad, max_wad) in bands {
        validate_lp_sanity_band(&env, min_wad, max_wad);
    }
}
