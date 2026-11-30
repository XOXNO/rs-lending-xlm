use std::path::PathBuf;

use common::{oracle::providers::reflector::ReflectorAsset, types::OracleReadMode};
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
const WITHDRAWN_FOR_SWAP: i128 = 3_000 * UNIT;
const REPAY_WITH_EXCESS: i128 = 12 * UNIT / 10;
const PARTIAL_REPAY: i128 = 4 * UNIT / 10;
const TOKEN_TO_RAY: i128 = 10i128.pow(20);

#[test]
#[ignore = "requires pinned lending artifacts and compiled router"]
fn collateral_repayment_compiled_closes_and_rolls_back_with_debt() {
    let fixture = LendingTest::new()
        .standard_two_asset()
        .with_dust_disabled_all_markets()
        .build();
    let setup = &fixture.env;
    let usdc = fixture.resolve_asset("USDC");
    let eth = fixture.resolve_asset("ETH");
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
        .resolve_market("ETH")
        .token_admin
        .mint(&router, &REPAY_WITH_EXCESS);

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
    let input_before = pool_state(setup, &pool, &hub_asset(usdc.clone()));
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
        std::env::var_os("LENDING_COLLATERAL_REPAYMENT_SNAPSHOTS")
            .expect("collateral repayment replay output"),
    );
    initial
        .write_file(output.join("collateral-repayment-initial.json"))
        .unwrap();

    for (stage, paid, rejected) in [
        ("collateral-repayment-close", REPAY_WITH_EXCESS, false),
        ("collateral-repayment-debt-remains", PARTIAL_REPAY, true),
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
        let input = hub_asset(usdc.clone());
        let debt = hub_asset(eth.clone());
        let route = (usdc.clone(), eth.clone(), REFUND, paid, paid + 1).to_xdr(&env);
        let root = MockAuthInvoke {
            contract: &controller,
            fn_name: "repay_debt_with_collateral",
            args: (
                owner.clone(),
                position,
                input.clone(),
                WITHDRAWN_FOR_SWAP,
                debt.clone(),
                route,
                true,
            )
                .into_val(&env),
            sub_invokes: &[],
        }
        .into();
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let eth_token = token::Client::new(&env, &eth);
        let owner_eth_before = eth_token.balance(&owner);
        let outcome = invoke_source_account(&env, &source, root);
        capture_outcome(&env, &output, stage, cursor);
        if rejected {
            let xdr::ScAddress::Contract(pool_id) = xdr::ScAddress::from(&pool) else {
                panic!("expected a Pool contract");
            };
            let symbol = |name: &str| xdr::ScVal::Symbol(xdr::ScSymbol(name.try_into().unwrap()));
            let repay_returned = env.host().get_events().unwrap().0[cursor..]
                .iter()
                .any(|entry| {
                    let xdr::ContractEventBody::V0(body) = &entry.event.body;
                    let matches_repay = entry.failed_call
                        && entry.event.type_ == xdr::ContractEventType::Diagnostic
                        && entry.event.contract_id.as_ref() == Some(&pool_id)
                        && body.topics.as_slice() == [symbol("fn_return"), symbol("repay")];
                    if !matches_repay {
                        return false;
                    }
                    let mutations: Result<Vec<common::types::PoolPositionMutation>, _> =
                        body.data.try_into_val(&env);
                    mutations.is_ok_and(|rows| {
                        rows.len() == 1
                            && rows.get(0).is_some_and(|row| {
                                row.actual_amount == PARTIAL_REPAY && row.position.scaled_amount > 0
                            })
                    })
                });
            assert_eq!(
                outcome,
                Err(soroban_sdk::Error::from_contract_error(
                    errors::CANNOT_CLOSE_WITH_REMAINING_DEBT
                ))
            );
            assert!(
                repay_returned,
                "expected completed partial repay before the close rejection"
            );
            assert_eq!(ledger(&env), before);
            assert!(committed_events(&env, cursor).0.is_empty());
            continue;
        }

        assert_eq!(outcome, Ok(xdr::ScVal::Void));
        let input_after = pool_state(&env, &pool, &input);
        assert_eq!(input_after.cash, input_before.cash - OLD_COLLATERAL);
        assert_eq!(
            input_after.supplied,
            input_before.supplied - OLD_COLLATERAL * TOKEN_TO_RAY
        );
        let debt_after = pool_state(&env, &pool, &debt);
        assert_eq!(debt_after.cash, native_debt_before.cash + DEBT);
        assert_eq!(
            debt_after.borrowed,
            native_debt_before.borrowed - DEBT * TOKEN_TO_RAY
        );
        let input_token = token::Client::new(&env, &usdc);
        assert_eq!(input_token.balance(&router), WITHDRAWN_FOR_SWAP - REFUND);
        assert_eq!(
            input_token.balance(&owner),
            OLD_COLLATERAL - WITHDRAWN_FOR_SWAP + REFUND
        );
        assert_eq!(
            eth_token.balance(&owner) - owner_eth_before,
            REPAY_WITH_EXCESS - DEBT
        );
        assert_eq!(eth_token.balance(&router), 0);
        assert_eq!(
            PositionNftClient::new(&env, &rebind(&fixture.position_nft)).total_supply(),
            0
        );
    }
}
