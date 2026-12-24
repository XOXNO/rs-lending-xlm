use super::*;

fn leg(reserve: i128, price_wad: i128) -> LpLeg {
    LpLeg {
        reserve,
        decimals: 7,
        price_wad,
    }
}

fn supply(total_shares: i128) -> LpSupply {
    LpSupply {
        total_shares,
        decimals: 7,
    }
}

#[test]
fn fair_price_matches_reference_snapshot() {
    let env = Env::default();
    let price = fair_lp_price_wad(
        &env,
        &leg(340_673_965, 110_000_000_000_000_000),
        &leg(58_315_575, 1_000_000_000_000_000_000),
        &supply(140_754_159),
    )
    .unwrap();
    assert!(
        price > 660_000_000_000_000_000 && price < 668_000_000_000_000_000,
        "fair price out of expected band: {price}"
    );
    assert!(price < 680_000_000_000_000_000);
}

#[test]
fn absurd_reserve_errors_not_panics() {
    let env = Env::default();
    let err = fair_lp_price_wad(
        &env,
        &leg(i128::MAX, WAD),
        &leg(1_000_000_000, WAD),
        &supply(1_000_000_000),
    )
    .unwrap_err();
    assert_eq!(err, OracleError::InvalidPrice);
}

#[test]
fn isqrt_matches_a_reference_root() {
    let env = Env::default();
    let check = |n: u128| {
        let got = isqrt_of_product(&env, n, 1);
        let exceeds = |v: u128| v.checked_mul(v).is_none_or(|square| square > n);
        let mut want = (n as f64).sqrt() as u128;
        while want > 0 && exceeds(want) {
            want -= 1;
        }
        while !exceeds(want + 1) {
            want += 1;
        }
        assert_eq!(
            got,
            U256::from_u128(&env, want),
            "isqrt({n}) should be {want}"
        );
    };
    for n in [
        0u128, 1, 2, 3, 4, 5, 8, 9, 15, 16, 17, 24, 25, 26, 99, 100, 101,
    ] {
        check(n);
    }
    for shift in [16u32, 32, 64, 96, 126] {
        let base = 1u128 << shift;
        check(base - 1);
        check(base);
        check(base + 1);
    }
    check(u128::MAX);
}

#[test]
fn rejects_zero_supply() {
    let env = Env::default();
    let err = fair_lp_price_wad(&env, &leg(1, WAD), &leg(1, WAD), &supply(0)).unwrap_err();
    assert_eq!(err, OracleError::InvalidPrice);
}

#[test]
fn rejects_positive_share_supply_that_normalizes_to_zero() {
    let env = Env::default();
    let supply = LpSupply {
        total_shares: 1,
        decimals: 19,
    };
    assert_eq!(
        fair_lp_price_wad(&env, &leg(10_000_000, WAD), &leg(10_000_000, WAD), &supply),
        Err(OracleError::InvalidPrice)
    );
}

#[test]
fn balanced_pool_prices_at_reserve_value() {
    let env = Env::default();
    let price = fair_lp_price_wad(
        &env,
        &leg(1_000_000_000, WAD),
        &leg(1_000_000_000, WAD),
        &supply(1_000_000_000),
    )
    .unwrap();
    assert_eq!(price, 2_000_000_000_000_000_000);
}
