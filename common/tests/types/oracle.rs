use super::*;
use crate::constants::{MAX_REASONABLE_PRICE_WAD, WAD};

#[test]
fn test_price_feed_raw_typed_roundtrip() {
    let raw = PriceFeedRaw {
        price_wad: 12_345 * WAD,
        asset_decimals: 7,
        timestamp: 1_700_000_000,
    };
    let typed = PriceFeed::from(&raw);
    let back = PriceFeedRaw::from(&typed);
    assert_eq!(back.price_wad, raw.price_wad);
    assert_eq!(back.asset_decimals, raw.asset_decimals);
    assert_eq!(back.timestamp, raw.timestamp);
}

#[test]
fn test_price_feed_usd_value_wad_scales_by_decimals() {
    let env = Env::default();
    let feed = PriceFeed {
        price: Wad::from(2 * WAD),
        asset_decimals: 7,
        timestamp: 0,
    };

    let usd = feed.usd_value_wad(&env, 100_000_000);
    assert_eq!(usd.raw(), 20 * WAD);
}

#[test]
fn usd_value_wad_of_zero_tokens_is_zero() {
    let env = Env::default();
    let feed = PriceFeed {
        price: Wad::from(WAD),
        asset_decimals: 7,
        timestamp: 0,
    };
    assert_eq!(feed.usd_value_wad(&env, 0).raw(), 0);
}

#[test]
fn usd_value_wad_of_one_base_unit_is_price_over_ten_pow_decimals() {
    let env = Env::default();
    let feed = PriceFeed {
        price: Wad::from(3 * WAD),
        asset_decimals: 7,
        timestamp: 0,
    };
    assert_eq!(feed.usd_value_wad(&env, 1).raw(), 3 * WAD / 10_000_000);
}

#[test]
fn usd_value_wad_at_the_max_sanity_price_and_max_decimals_fits() {
    let env = Env::default();
    let feed = PriceFeed {
        price: Wad::from(MAX_REASONABLE_PRICE_WAD),
        asset_decimals: 18,
        timestamp: 0,
    };
    // 1e9 whole tokens at $1e9 each is $1e18, that is 1e36 wad. The value fits in i128.
    let one_billion_tokens = 1_000_000_000i128 * WAD;
    assert_eq!(
        feed.usd_value_wad(&env, one_billion_tokens).raw(),
        1_000_000_000i128 * MAX_REASONABLE_PRICE_WAD
    );
}

#[test]
#[should_panic(expected = "#33")]
fn usd_value_wad_panics_instead_of_wrapping_past_i128() {
    let env = Env::default();
    let feed = PriceFeed {
        price: Wad::from(MAX_REASONABLE_PRICE_WAD),
        asset_decimals: 3,
        timestamp: 0,
    };
    let _ = feed.usd_value_wad(&env, i128::MAX / 1_000);
}
