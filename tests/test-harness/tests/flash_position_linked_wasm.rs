use std::path::PathBuf;

use common::{
    oracle::providers::reflector::ReflectorAsset,
    types::{OracleReadMode, PositionMode},
};
use position_nft::PositionNftClient;
use soroban_sdk::{
    testutils::MockAuthInvoke, token, xdr, Address, Bytes, IntoVal, Symbol, TryIntoVal, Vec,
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
const COLLATERAL: i128 = 30_000_000_000;
const RAY: i128 = 10i128.pow(27);

fn callback_returned_before_rollback(
    env: &soroban_sdk::Env,
    receiver: &Address,
    cursor: usize,
) -> bool {
    let xdr::ScAddress::Contract(receiver) = xdr::ScAddress::from(receiver) else {
        panic!("expected a Wasm callback receiver");
    };
    let symbol = |name: &str| xdr::ScVal::Symbol(xdr::ScSymbol(name.try_into().unwrap()));
    env.host().get_events().unwrap().0[cursor..]
        .iter()
        .any(|entry| {
            let xdr::ContractEventBody::V0(body) = &entry.event.body;
            entry.failed_call
                && entry.event.type_ == xdr::ContractEventType::Diagnostic
                && entry.event.contract_id.as_ref() == Some(&receiver)
                && body.topics.as_slice() == [symbol("fn_return"), symbol("execute_flash_position")]
                && body.data == xdr::ScVal::Void
        })
}

#[test]
#[ignore = "requires pinned lending and compiled callback Wasm"]
fn flash_position_compiled_books_fee_free_debt_and_rolls_back_short_collateral() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let usdc = fixture.resolve_asset("USDC");
    let eth = fixture.resolve_asset("ETH");
    let pool = fixture.ctrl_client().get_pool_address();
    let receiver = setup.register(deploy_wasm("flash_position_receiver.wasm").as_slice(), ());
    fixture
        .resolve_market("USDC")
        .token_admin
        .mint(&receiver, &COLLATERAL);
    setup.invoke_contract::<()>(
        &receiver,
        &Symbol::new(setup, "set_plan"),
        (
            0u32,
            usdc.clone(),
            COLLATERAL,
            eth.clone(),
            0i128,
            HARNESS_SPOKE,
        )
            .into_val(setup),
    );

    let oracle = setup.register(deploy_wasm("mock_oracle.wasm").as_slice(), ());
    let timestamp = setup.ledger().timestamp();
    for (asset, name) in [(&usdc, "USDC"), (&eth, "ETH")] {
        let price = fixture.resolve_market(name).price_wad;
        setup.invoke_contract::<()>(
            &oracle,
            &Symbol::new(setup, "set_price_at"),
            (ReflectorAsset::Stellar(asset.clone()), price, timestamp).into_val(setup),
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
    let source = account(72);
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
        std::env::var_os("LENDING_FLASH_POSITION_SNAPSHOT_DIR")
            .expect("flash position replay output"),
    );
    initial
        .write_file(output.join("flash-position-initial.json"))
        .unwrap();

    for (stage, minimum, rejected) in [
        ("flash-position-open", COLLATERAL, false),
        ("flash-position-collateral-shortfall", COLLATERAL + 1, true),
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
        let receiver = rebind(&receiver);
        let owner = address(&env, &source);
        let args = (
            owner.clone(),
            0u64,
            HARNESS_SPOKE,
            PositionMode::Multiply,
            hub_asset(eth.clone()),
            DEBT,
            receiver.clone(),
            Bytes::new(&env),
            Vec::from_array(&env, [(hub_asset(usdc.clone()), minimum)]),
            Vec::<Address>::new(&env),
        );
        let root = MockAuthInvoke {
            contract: &controller,
            fn_name: "flash_position",
            args: args.into_val(&env),
            sub_invokes: &[],
        }
        .into();

        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let outcome = invoke_source_account(&env, &source, root);
        capture_outcome(&env, &output, stage, cursor);
        if rejected {
            assert_eq!(
                outcome,
                Err(soroban_sdk::Error::from_contract_error(
                    errors::COLLATERAL_MINIMUM_NOT_MET
                ))
            );
            assert!(callback_returned_before_rollback(&env, &receiver, cursor));
            assert_eq!(ledger(&env), before);
            assert!(committed_events(&env, cursor).0.is_empty());
            continue;
        }

        assert_eq!(outcome, Ok(xdr::ScVal::U64(1)));
        let after_debt = pool_state(&env, &pool, &hub_asset(eth.clone()));
        assert_eq!(after_debt.cash, eth_before.cash - DEBT);
        assert_eq!(after_debt.borrowed, eth_before.borrowed + RAY);
        assert_eq!(after_debt.revenue, eth_before.revenue);
        let after_collateral = pool_state(&env, &pool, &hub_asset(usdc.clone()));
        assert_eq!(after_collateral.cash, usdc_before.cash + COLLATERAL);
        assert_eq!(
            after_collateral.supplied,
            usdc_before.supplied + 3_000 * RAY
        );
        assert_eq!(token::Client::new(&env, &eth).balance(&receiver), DEBT);
        assert_eq!(token::Client::new(&env, &usdc).balance(&receiver), 0);
        let nft = rebind(&fixture.position_nft);
        assert_eq!(PositionNftClient::new(&env, &nft).owner_of(&1), owner);
    }
}
