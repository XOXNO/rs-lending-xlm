//! Test each identity used by the listing check independently of live pool data.
use crate::{KlendReserve, KvaultRoute, Provider};
use soroban_sdk::{testutils::Address as _, Address, BytesN, Env};

#[test]
fn direct_and_nested_routes_compare_each_reserve_identifier() {
    let e = Env::default();
    let hash = BytesN::from_array(&e, &[0; 32]);
    let reserve = KlendReserve {
        pool: Address::generate(&e),
        pool_hash: hash.clone(),
        market: 3,
        reserve: 1,
        ctoken: Address::generate(&e),
        ctoken_hash: hash.clone(),
    };
    let direct = Provider::Klend(reserve.clone());
    let mut route = KvaultRoute {
        address: Address::generate(&e),
        wasm_hash: hash.clone(),
        vault: 0,
        shares: Address::generate(&e),
        shares_hash: hash,
        underlying: reserve.clone(),
    };
    let check = |route: &KvaultRoute, expected| {
        let nested = Provider::Kvault(route.clone());
        assert_eq!(direct.overlaps(&nested), expected);
        assert_eq!(nested.overlaps(&direct), expected);
    };
    check(&route, true);

    // Same pool, market and reserve, even when both receipt addresses differ.
    route.underlying.ctoken = Address::generate(&e);
    check(&route, true);
    route.underlying.market += 1;
    check(&route, false);
    route.underlying.market = reserve.market;
    route.underlying.reserve += 1;
    check(&route, false);
    route.underlying.reserve = reserve.reserve;
    route.underlying.pool = Address::generate(&e);
    check(&route, false);

    // A shared receipt or a shared underlying cToken suffices on its own.
    route.shares = reserve.ctoken.clone();
    check(&route, true);
    route.shares = Address::generate(&e);
    route.underlying.ctoken = reserve.ctoken;
    check(&route, true);
}

#[test]
fn blend_routes_are_distinguished_by_pool_address() {
    let e = Env::default();
    let pool = crate::BlendPool {
        address: Address::generate(&e),
        wasm_hash: BytesN::from_array(&e, &[0; 32]),
    };
    let first = Provider::Blend(pool.clone());
    let mut second = pool;
    second.wasm_hash = BytesN::from_array(&e, &[1; 32]);
    assert!(first.overlaps(&Provider::Blend(second.clone())));
    second.address = Address::generate(&e);
    assert!(!first.overlaps(&Provider::Blend(second)));
}
