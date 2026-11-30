use std::path::PathBuf;

use common::{
    constants::{TTL_BUMP_SHARED, TTL_THRESHOLD_SHARED},
    errors::GenericError,
    types::{HubAssetKey, PoolKey},
};
use soroban_sdk::{
    testutils::{Ledger, MockAuthInvoke},
    xdr, Address, Env, IntoVal, TryIntoVal, Val,
};
use test_harness::{
    env_from_ledger_snapshot, hub_asset,
    wasm::linked_wasm::{
        account, capture_outcome, committed_events, event_cursor, invoke_source_account, ledger,
        pool_state, replace_executable,
    },
    LendingTest,
};

fn query_market(
    env: &Env,
    pool: &Address,
    market: &HubAssetKey,
    name: &str,
) -> Result<xdr::ScVal, soroban_sdk::Error> {
    let invocation = (&MockAuthInvoke {
        contract: pool,
        fn_name: name,
        args: (market.clone(),).into_val(env),
        sub_invokes: &[],
    })
        .into();
    invoke_source_account(env, &account(72), invocation)
}

#[test]
#[ignore = "requires the hash-pinned lending deploy Wasm artifacts"]
fn reserves_compiled_pool_reads_cash_and_renews_market_ttl() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    let token = fixture.resolve_asset("USDC");
    let market = hub_asset(token.clone());
    let cash = pool_state(setup, &pool, &market).cash;
    assert!(cash > 0, "fixture must have nonzero reserves");
    for (contract, file) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, file);
    }

    let keys = [PoolKey::Params(market.clone()), PoolKey::State(market)];
    let keys = keys.map(|key| {
        let value: Val = key.into_val(setup);
        let key: xdr::ScVal = value.try_into_val(setup).unwrap();
        xdr::LedgerKey::ContractData(xdr::LedgerKeyContractData {
            contract: xdr::ScAddress::from(&pool),
            key,
            durability: xdr::ContractDataDurability::Persistent,
        })
    });
    let mut snapshot = setup.to_ledger_snapshot();
    let sequence = snapshot.sequence_number;
    let aged = sequence + TTL_THRESHOLD_SHARED;
    let renewed = sequence + TTL_BUMP_SHARED.min(snapshot.max_entry_ttl - 1);
    let mut aged_entries = 0;
    for (key, (_, expiry)) in &mut snapshot.ledger_entries {
        if keys.contains(key) {
            *expiry = Some(aged);
            aged_entries += 1;
        }
    }
    assert_eq!(aged_entries, 2);
    assert!(renewed > aged);

    let env = env_from_ledger_snapshot(snapshot);
    assert_eq!(env.ledger().get().protocol_version, 28);
    let rebind = |value: &Address| xdr::ScAddress::from(value).try_into_val(&env).unwrap();
    let pool = rebind(&pool);
    let market = hub_asset(rebind(&token));
    let snapshot_dir = std::env::var_os("LENDING_POOL_RESERVES_SNAPSHOT_DIR").map(PathBuf::from);
    if let Some(directory) = &snapshot_dir {
        env.to_ledger_snapshot()
            .write_file(directory.join("pool-reserves-initial.json"))
            .unwrap();
    }

    let mut expected = ledger(&env);
    for key in &keys {
        let (_, expiry) = expected.get_mut(key).unwrap();
        assert_eq!(*expiry, Some(aged));
        *expiry = Some(renewed);
    }
    let cash: Val = cash.into_val(&env);
    let cash: xdr::ScVal = cash.try_into_val(&env).unwrap();
    let cursor = event_cursor(&env);
    assert_eq!(
        query_market(&env, &pool, &market, "get_reserves"),
        Ok(cash.clone())
    );
    assert_eq!(ledger(&env), expected);
    assert!(committed_events(&env, cursor).0.is_empty());
    if let Some(directory) = &snapshot_dir {
        capture_outcome(&env, directory, "pool-reserves-renewed", cursor);
    }

    let cursor = event_cursor(&env);
    assert_eq!(
        query_market(&env, &pool, &market, "get_reserves"),
        Ok(cash.clone())
    );
    env.set_auths(&[]);
    let args = (market.clone(),).into_val(&env);
    let returned: Val =
        env.invoke_contract(&pool, &soroban_sdk::Symbol::new(&env, "get_reserves"), args);
    let returned: xdr::ScVal = returned.try_into_val(&env).unwrap();
    assert_eq!(returned, cash);
    assert_eq!(ledger(&env), expected, "fresh market TTLs must stay put");
    assert!(committed_events(&env, cursor).0.is_empty());

    check_elapsed_market_time(&env, &pool, &market);

    let missing = HubAssetKey {
        hub_id: u32::MAX,
        ..market
    };
    let cursor = event_cursor(&env);
    assert_eq!(
        query_market(&env, &pool, &missing, "get_reserves"),
        Err(soroban_sdk::Error::from_contract_error(
            GenericError::PoolNotInitialized as u32
        )),
    );
    assert_eq!(
        ledger(&env),
        expected,
        "missing market must leave the ledger intact"
    );
    assert!(committed_events(&env, cursor).0.is_empty());
    if let Some(directory) = &snapshot_dir {
        capture_outcome(&env, directory, "pool-reserves-missing", cursor);
    }
}

fn check_elapsed_market_time(env: &Env, pool: &Address, market: &HubAssetKey) {
    let last = pool_state(env, pool, market).last_timestamp;
    let base = last / 1_000;
    assert_eq!(base * 1_000, last);
    assert!(base > 0);
    let original_time = env.ledger().timestamp();
    let before = ledger(env);
    let inline_edge = (1u64 << 56) / 1_000;
    let maximum_seconds = u64::MAX / 1_000;
    for (timestamp, result) in [
        (base - 1, Ok(xdr::ScVal::U64(0))),
        (base, Ok(xdr::ScVal::U64(0))),
        (base + 42, Ok(xdr::ScVal::U64(42_000))),
        (base + inline_edge, Ok(xdr::ScVal::U64(inline_edge * 1_000))),
        (
            base + inline_edge + 1,
            Ok(xdr::ScVal::U64((inline_edge + 1) * 1_000)),
        ),
        (
            maximum_seconds,
            Ok(xdr::ScVal::U64(maximum_seconds * 1_000 - last)),
        ),
        (
            maximum_seconds + 1,
            Err(soroban_sdk::Error::from_contract_error(
                GenericError::MathOverflow as u32,
            )),
        ),
    ] {
        env.ledger().with_mut(|info| info.timestamp = timestamp);
        let cursor = event_cursor(env);
        assert_eq!(
            query_market(env, pool, market, "get_delta_time"),
            result,
            "timestamp {timestamp}"
        );
        assert_eq!(ledger(env), before, "ledger at timestamp {timestamp}");
        assert!(committed_events(env, cursor).0.is_empty());
    }
    env.ledger().with_mut(|info| info.timestamp = original_time);
}
