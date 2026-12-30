//! Exercise nonzero debt and active windows independently of the cash-only
//! WASM fixtures. The reserve number selects its utilization in basis points.
use super::receipts::Q60;
use super::{apr, withdrawal_room, Exchange, Fields, KlendReserve, RAY};
use soroban_sdk::{
    contract, contractimpl, testutils::Ledger, vec, BytesN, Env, IntoVal, Symbol, Val,
};

fn put<T: IntoVal<Env, Val>>(e: &Env, fields: &mut Fields, name: &str, value: T) {
    fields.set(Symbol::new(e, name), value.into_val(e));
}

#[test]
fn withdrawal_room_resets_at_the_window_boundary_and_never_exceeds_cash() {
    let e = Env::default();
    for (window, now, used, cash, expected) in [
        (0, 100, 100, 120, 120),
        (60, 99, 40, 120, 60),
        (60, 159, 40, 120, 60),
        (60, 160, 40, 120, 100),
        (60, 161, 40, 20, 20),
        (60, 101, 100, 120, 0),
        (60, 101, 101, 120, 0),
        (60, 101, -10, 120, 110),
    ] {
        e.ledger().set_timestamp(now);
        let mut cap = Fields::new(&e);
        put(
            &e,
            &mut cap,
            "config_interval_length_seconds",
            window as u64,
        );
        put(&e, &mut cap, "last_interval_start_ts", 100_u64);
        put(&e, &mut cap, "current_total", i64::from(used));
        put(&e, &mut cap, "config_capacity", 100_i64);
        let mut config = Fields::new(&e);
        put(&e, &mut config, "deposit_withdrawal_cap", cap);
        assert_eq!(withdrawal_room(&e, &config, cash), expected);
    }
}

// One basis point of this pool is a million raw units. A single Q60
// fraction of debt is positive but its utilization rounds down to zero.
const PER_BPS: u128 = 1_000_000 * Q60 as u128;
const FRACTIONAL_DEBT: u32 = u32::MAX;

#[contract]
struct CurvePool;

#[contractimpl]
impl CurvePool {
    pub fn reserve(e: Env, market: u32, reserve: u32) -> Fields {
        let point = |util: u32, rate: u32| {
            let mut item = Fields::new(&e);
            put(&e, &mut item, "utilization_rate_bps", util);
            put(&e, &mut item, "borrow_rate_bps", rate);
            item
        };
        let curve = vec![&e, point(0, 100), point(5000, 600), point(10000, 4600)];
        let mut config = Fields::new(&e);
        put(&e, &mut config, "borrow_rate_curve", curve);
        put(&e, &mut config, "protocol_take_rate_pct", market);
        let mut data = Fields::new(&e);
        put(&e, &mut data, "config", config);
        put(
            &e,
            &mut data,
            "borrowed_sf",
            if reserve == FRACTIONAL_DEBT {
                1_u128
            } else {
                u128::from(reserve) * PER_BPS
            },
        );
        data
    }

    pub fn reserve_exchange(e: Env, _market: u32, _reserve: u32) -> Exchange {
        Exchange {
            total_liquidity_sf: 10_000 * PER_BPS,
            collateral_supply: 10_000_000_000,
            ctoken: e.current_contract_address(),
            liquidity_mint: e.current_contract_address(),
        }
    }
}

#[test]
fn lending_apr_uses_both_curve_segments_and_the_protocol_take() {
    let e = Env::default();
    let pool = e.register(CurvePool, ());
    let hash = BytesN::from_array(&e, &[0; 32]);
    // Hand-computed rates in tenths of a basis point, including the kink and saturated utilization.
    for (reserve, rate) in [
        (FRACTIONAL_DEBT, 0),
        (0, 1000),
        (1, 1001),
        (2500, 3500),
        (5000, 6000),
        (5001, 6008),
        (7500, 26000),
        (10000, 46000),
        (11000, 46000),
    ] {
        for market in [0, 17, 100] {
            let route = KlendReserve {
                pool: pool.clone(),
                pool_hash: hash.clone(),
                market,
                reserve,
                ctoken: pool.clone(),
                ctoken_hash: hash.clone(),
            };
            let gross = RAY / 100_000 * i128::from(rate) * i128::from(reserve.min(10000)) / 10000;
            assert_eq!(apr(&e, &route), gross * i128::from(100 - market) / 100);
        }
    }
}
