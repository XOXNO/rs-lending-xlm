use std::path::PathBuf;

use common::{
    oracle::providers::reflector::ReflectorAsset,
    types::{HubAssetKey, OracleReadMode, PositionMode},
};
use position_nft::PositionNftClient;
use soroban_sdk::{
    testutils::MockAuthInvoke, token, xdr, xdr::ToXdr, Address, Bytes, IntoVal, Symbol, TryIntoVal,
};
use test_harness::{
    env_from_ledger_snapshot, errors, hub_asset,
    oracle::{reflector_single_spot_config, set_reflector_read_mode},
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, pool_state, replace_executable,
    },
    LendingTest, DEFAULT_TOLERANCE, HARNESS_SPOKE,
};

const DEBT: i128 = 10_000_000;
const FEE: i128 = 9_000;
const RAY: i128 = 10i128.pow(27);
const TOKEN_TO_RAY: i128 = 10i128.pow(20);
const COLLATERAL: i128 = 30_000_000_000;
const INSUFFICIENT_COLLATERAL: i128 = 10_000_000_000;

#[test]
#[ignore = "requires pinned lending artifacts and compiled router"]
fn multiply_compiled_books_origination_fee_and_rolls_back_after_deposit() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let usdc = fixture.resolve_asset("USDC");
    let eth = fixture.resolve_asset("ETH");
    let ctrl = fixture.ctrl_client();
    let pool = ctrl.get_pool_address();
    let router = setup.register(deploy_wasm("strategy_replay_router.wasm").as_slice(), ());
    ctrl.set_swap_aggregator(&router);
    fixture
        .resolve_market("USDC")
        .token_admin
        .mint(&router, &COLLATERAL);

    let oracle = setup.register(deploy_wasm("mock_oracle.wasm").as_slice(), ());
    for (asset, name) in [(&usdc, "USDC"), (&eth, "ETH")] {
        let price = fixture.resolve_market(name).price_wad;
        setup.invoke_contract::<()>(
            &oracle,
            &Symbol::new(setup, "set_price_at"),
            (
                ReflectorAsset::Stellar(asset.clone()),
                price,
                setup.ledger().timestamp(),
            )
                .into_val(setup),
        );
        let mut config = reflector_single_spot_config(
            setup,
            &oracle,
            asset,
            price,
            DEFAULT_TOLERANCE.tolerance_bps,
        );
        set_reflector_read_mode(&mut config, 0, OracleReadMode::Twap(3));
        fixture.configure_market_oracle(asset, &config);
    }
    let usdc_before = pool_state(setup, &pool, &hub_asset(usdc.clone()));
    let eth_before = pool_state(setup, &pool, &hub_asset(eth.clone()));
    assert_eq!(usdc_before.supply_index, RAY);
    assert_eq!(eth_before.borrow_index, RAY);
    assert_eq!(eth_before.supply_index, RAY);
    for (contract, file) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, file);
    }
    let initial = setup.to_ledger_snapshot();
    assert_eq!(initial.protocol_version, 28);
    let output = PathBuf::from(
        std::env::var_os("LENDING_MULTIPLY_SNAPSHOT_DIR").expect("multiply replay output"),
    );
    initial
        .write_file(output.join("multiply-initial.json"))
        .unwrap();

    let source = account(72);
    for (stage, paid, error) in [
        ("multiply-opened", COLLATERAL, None),
        (
            "multiply-insolvent",
            INSUFFICIENT_COLLATERAL,
            Some(errors::INSUFFICIENT_COLLATERAL),
        ),
    ] {
        let env = env_from_ledger_snapshot(initial.clone());
        env.cost_estimate().disable_resource_limits();
        env.cost_estimate().budget().reset_unlimited();
        let rebind = |value: &Address| -> Address {
            xdr::ScAddress::from(value).try_into_val(&env).unwrap()
        };
        let controller = rebind(&fixture.controller);
        let usdc = rebind(&usdc);
        let eth = rebind(&eth);
        let pool = rebind(&pool);
        let router = rebind(&router);
        let owner = address(&env, &source);
        let route = (eth.clone(), usdc.clone(), 0i128, paid, paid + 1).to_xdr(&env);
        let root = MockAuthInvoke {
            contract: &controller,
            fn_name: "multiply",
            args: (
                owner.clone(),
                0u64,
                HARNESS_SPOKE,
                hub_asset(usdc.clone()),
                DEBT,
                hub_asset(eth.clone()),
                PositionMode::Multiply,
                route,
                None::<(HubAssetKey, i128)>,
                None::<Bytes>,
            )
                .into_val(&env),
            sub_invokes: &[],
        }
        .into();
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let outcome = invoke_source_account(&env, &source, root);
        capture_outcome(&env, &output, stage, cursor);
        if let Some(code) = error {
            let xdr::ScAddress::Contract(pool_id) = xdr::ScAddress::from(&pool) else {
                panic!("expected a Pool contract");
            };
            let symbol = |name: &str| xdr::ScVal::Symbol(xdr::ScSymbol(name.try_into().unwrap()));
            let supply_returned =
                env.host().get_events().unwrap().0[cursor..]
                    .iter()
                    .any(|entry| {
                        let xdr::ContractEventBody::V0(body) = &entry.event.body;
                        entry.failed_call
                            && entry.event.type_ == xdr::ContractEventType::Diagnostic
                            && entry.event.contract_id.as_ref() == Some(&pool_id)
                            && body.topics.as_slice() == [symbol("fn_return"), symbol("supply")]
                    });
            assert_eq!(outcome, Err(soroban_sdk::Error::from_contract_error(code)));
            assert!(
                supply_returned,
                "Pool supply must return before solvency rejection"
            );
            assert_eq!(ledger(&env), before);
            assert!(committed_events(&env, cursor).0.is_empty());
            continue;
        }
        assert_eq!(outcome, Ok(xdr::ScVal::U64(1)));
        let debt_market = pool_state(&env, &pool, &hub_asset(eth.clone()));
        assert_eq!(debt_market.cash, eth_before.cash - (DEBT - FEE));
        assert_eq!(debt_market.borrowed, eth_before.borrowed + RAY);
        assert_eq!(debt_market.revenue, eth_before.revenue + FEE * TOKEN_TO_RAY);
        let collateral_market = pool_state(&env, &pool, &hub_asset(usdc.clone()));
        assert_eq!(collateral_market.cash, usdc_before.cash + paid);
        assert_eq!(
            collateral_market.supplied,
            usdc_before.supplied + paid * TOKEN_TO_RAY
        );
        assert_eq!(token::Client::new(&env, &eth).balance(&router), DEBT - FEE);
        assert_eq!(token::Client::new(&env, &usdc).balance(&router), 0);
        assert_eq!(
            PositionNftClient::new(&env, &rebind(&fixture.position_nft)).owner_of(&1),
            owner
        );
    }
}
