use std::path::PathBuf;

use common::{
    errors::OracleError,
    types::{PriceKey, PriceStatus},
};
use soroban_sdk::{
    symbol_short, testutils::MockAuthInvoke, xdr, Address, Env, IntoVal, Map, TryIntoVal, Val, Vec,
};
use test_harness::{
    env_from_ledger_snapshot,
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, replace_executable,
    },
    LendingTest,
};

fn invoke(
    env: &Env,
    contract: &Address,
    source: &xdr::AccountId,
    fn_name: &str,
    args: Vec<Val>,
) -> Result<xdr::ScVal, soroban_sdk::Error> {
    let root = (&MockAuthInvoke {
        contract,
        fn_name,
        args,
        sub_invokes: &[],
    })
        .into();
    invoke_source_account(env, source, root)
}

fn scval(env: &Env, value: impl IntoVal<Env, Val>) -> xdr::ScVal {
    value.into_val(env).try_into_val(env).unwrap()
}

#[test]
#[ignore = "requires the release Wasm and standalone oracle replay runner"]
fn empty_registry_reads_and_owner_guard() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    for (contract, file) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
    ] {
        replace_executable(setup, contract, file);
    }

    let (owner, outsider) = (account(72), account(73));
    let bytes = deploy_wasm("price_aggregator.wasm");
    let aggregator = setup.register(bytes.as_slice(), (address(setup, &owner),));
    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    env.cost_estimate().disable_resource_limits();
    env.cost_estimate().budget().reset_unlimited();
    let aggregator = xdr::ScAddress::from(&aggregator)
        .try_into_val(&env)
        .unwrap();

    let directory = PathBuf::from(
        std::env::var_os("LENDING_PRICE_AGGREGATOR_SNAPSHOT_DIR").expect("replay output directory"),
    );
    env.to_ledger_snapshot()
        .write_file(directory.join("oracle-before.json"))
        .unwrap();
    let initial = ledger(&env);
    let key = PriceKey::Ref(symbol_short!("Unlisted"));
    let empty = Vec::<PriceKey>::new(&env);
    let duplicates = Vec::from_array(&env, [key.clone(), key.clone()]);

    let no_config =
        soroban_sdk::Error::from_contract_error(OracleError::OracleNotConfigured as u32);
    let unauthorized = soroban_sdk::Error::from_type_and_code(
        xdr::ScErrorType::Auth,
        xdr::ScErrorCode::InvalidAction,
    );
    let reserved = soroban_sdk::Error::from_type_and_code(
        xdr::ScErrorType::Context,
        xdr::ScErrorCode::InvalidAction,
    );

    let mut statuses = Map::new(&env);
    statuses.set(
        key.clone(),
        PriceStatus {
            error_code: Some(OracleError::OracleNotConfigured as u32),
            ..PriceStatus::unusable()
        },
    );
    let cases = [
        (
            "direct-constructor",
            &owner,
            "__constructor",
            (address(&env, &outsider),).into_val(&env),
            Err(reserved),
        ),
        (
            "read-owner",
            &outsider,
            "get_owner",
            ().into_val(&env),
            Ok(scval(&env, address(&env, &owner))),
        ),
        (
            "read-oracle",
            &outsider,
            "oracle",
            (key.clone(),).into_val(&env),
            Ok(xdr::ScVal::Void),
        ),
        (
            "empty-prices",
            &outsider,
            "prices",
            (empty.clone(),).into_val(&env),
            Ok(scval(&env, Map::<PriceKey, PriceStatus>::new(&env))),
        ),
        (
            "empty-quotes",
            &outsider,
            "quotes",
            (empty,).into_val(&env),
            Ok(scval(&env, Map::<PriceKey, PriceStatus>::new(&env))),
        ),
        (
            "unknown-quotes",
            &outsider,
            "quotes",
            (duplicates.clone(),).into_val(&env),
            Ok(scval(&env, statuses)),
        ),
        (
            "unknown-prices",
            &outsider,
            "prices",
            (duplicates,).into_val(&env),
            Err(no_config),
        ),
        (
            "unknown-spread",
            &outsider,
            "price_spread",
            (key.clone(),).into_val(&env),
            Err(no_config),
        ),
        (
            "unauthorized-band",
            &outsider,
            "set_sanity_band",
            (key.clone(), 2_i128, 1_i128).into_val(&env),
            Err(unauthorized),
        ),
        (
            "unknown-band",
            &owner,
            "set_sanity_band",
            (key, 2_i128, 1_i128).into_val(&env),
            Err(no_config),
        ),
    ];

    for (stage, source, name, args, expected) in cases {
        let cursor = event_cursor(&env);
        assert_eq!(
            invoke(&env, &aggregator, source, name, args),
            expected,
            "{stage}"
        );
        assert_eq!(ledger(&env), initial, "{stage}: ledger changed");
        assert!(
            committed_events(&env, cursor).0.is_empty(),
            "{stage}: committed event"
        );
        capture_outcome(&env, &directory, stage, cursor);
    }
}
