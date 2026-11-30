use std::path::PathBuf;

use common::{oracle::providers::reflector::ReflectorAsset, types::OracleReadMode};
use controller::ControllerClient;
use position_nft::PositionNftClient;
use soroban_sdk::{
    testutils::MockAuthInvoke, token, xdr, xdr::ToXdr, Address, IntoVal, Symbol, TryIntoVal, Vec,
};
use test_harness::{
    env_from_ledger_snapshot, errors, hub_asset,
    oracle::{reflector_single_spot_config, set_reflector_read_mode},
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, pool_state, replace_executable, seed_trustline,
    },
    LendingTest, DEFAULT_TOLERANCE, HARNESS_SPOKE,
};

const UNIT: i128 = 10_000_000;
const OLD_COLLATERAL: i128 = 10_000 * UNIT;
const DEBT: i128 = UNIT;
const REFUND: i128 = 12_345;
const DESTINATION: i128 = 1_000_000;
const INSUFFICIENT_DESTINATION: i128 = 200_000;
const TOKEN_TO_RAY: i128 = 10i128.pow(20);

#[test]
#[ignore = "requires pinned lending artifacts and compiled router"]
fn swap_collateral_compiled_closes_source_and_rolls_back_insolvency() {
    let fixture = LendingTest::new()
        .three_asset_usdc_eth_wbtc()
        .with_dust_disabled_all_markets()
        .build();
    let setup = &fixture.env;
    let usdc = fixture.resolve_asset("USDC");
    let eth = fixture.resolve_asset("ETH");
    let wbtc = fixture.resolve_asset("WBTC");
    let ctrl = fixture.ctrl_client();
    let pool = ctrl.get_pool_address();
    let source = account(72);
    let owner = address(setup, &source);
    seed_trustline(setup, &usdc, &source, OLD_COLLATERAL.try_into().unwrap());
    seed_trustline(setup, &eth, &source, 0);
    let position = ctrl.supply(
        &owner,
        &0,
        &HARNESS_SPOKE,
        &Vec::from_array(setup, [(hub_asset(usdc.clone()), OLD_COLLATERAL)]),
    );
    assert_eq!(position, 1);
    ctrl.borrow(
        &owner,
        &position,
        &Vec::from_array(setup, [(hub_asset(eth.clone()), DEBT)]),
        &None,
    );

    let router = setup.register(deploy_wasm("strategy_replay_router.wasm").as_slice(), ());
    ctrl.set_swap_aggregator(&router);
    fixture
        .resolve_market("WBTC")
        .token_admin
        .mint(&router, &DESTINATION);

    let oracle = setup.register(deploy_wasm("mock_oracle.wasm").as_slice(), ());
    for (asset, name) in [(&usdc, "USDC"), (&eth, "ETH"), (&wbtc, "WBTC")] {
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
    let input_before = pool_state(setup, &pool, &hub_asset(usdc.clone()));
    let output_before = pool_state(setup, &pool, &hub_asset(wbtc.clone()));
    let native_debt_before = pool_state(setup, &pool, &hub_asset(eth.clone()));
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
        std::env::var_os("LENDING_SWAP_COLLATERAL_SNAPSHOTS")
            .expect("swap collateral replay output"),
    );
    initial
        .write_file(output.join("swap-collateral-initial.json"))
        .unwrap();

    for (stage, paid, rejected) in [
        ("swap-collateral-full-close", DESTINATION, false),
        ("swap-collateral-insolvent", INSUFFICIENT_DESTINATION, true),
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
        let wbtc = rebind(&wbtc);
        let pool = rebind(&pool);
        let router = rebind(&router);
        let owner = address(&env, &source);
        let input = hub_asset(usdc.clone());
        let output_market = hub_asset(wbtc.clone());
        let route = (usdc.clone(), wbtc.clone(), REFUND, paid, paid + 1).to_xdr(&env);
        let root = MockAuthInvoke {
            contract: &controller,
            fn_name: "swap_collateral",
            args: (
                owner.clone(),
                position,
                input.clone(),
                OLD_COLLATERAL,
                output_market.clone(),
                route,
            )
                .into_val(&env),
            sub_invokes: &[],
        }
        .into();
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let outcome = invoke_source_account(&env, &source, root);
        capture_outcome(&env, &output, stage, cursor);
        if rejected {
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
            assert_eq!(
                outcome,
                Err(soroban_sdk::Error::from_contract_error(
                    errors::INSUFFICIENT_COLLATERAL
                ))
            );
            assert!(
                supply_returned,
                "replacement collateral must reach the Pool before solvency rejection"
            );
            assert_eq!(ledger(&env), before);
            assert!(committed_events(&env, cursor).0.is_empty());
            continue;
        }
        assert_eq!(outcome, Ok(xdr::ScVal::Void));
        let ctrl = ControllerClient::new(&env, &controller);
        assert_eq!(ctrl.get_collateral_amount(&position, &input), 0);
        assert_eq!(ctrl.get_collateral_amount(&position, &output_market), paid);
        assert_eq!(
            ctrl.get_borrow_amount(&position, &hub_asset(eth.clone())),
            DEBT
        );
        let input_after = pool_state(&env, &pool, &input);
        assert_eq!(input_after.cash, input_before.cash - OLD_COLLATERAL);
        assert_eq!(
            input_after.supplied,
            input_before.supplied - OLD_COLLATERAL * TOKEN_TO_RAY
        );
        let output_after = pool_state(&env, &pool, &output_market);
        assert_eq!(output_after.cash, output_before.cash + paid);
        assert_eq!(
            output_after.supplied,
            output_before.supplied + paid * TOKEN_TO_RAY
        );
        assert_eq!(
            pool_state(&env, &pool, &hub_asset(eth)).cash,
            native_debt_before.cash
        );
        let input_token = token::Client::new(&env, &usdc);
        assert_eq!(input_token.balance(&router), OLD_COLLATERAL - REFUND);
        assert_eq!(input_token.balance(&owner), REFUND);
        assert_eq!(token::Client::new(&env, &wbtc).balance(&router), 0);
        assert_eq!(
            PositionNftClient::new(&env, &rebind(&fixture.position_nft)).owner_of(&1),
            owner
        );
    }
}
