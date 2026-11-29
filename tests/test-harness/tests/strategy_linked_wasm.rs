use std::path::PathBuf;

use common::{
    oracle::providers::reflector::ReflectorAsset,
    types::{OracleReadMode, PoolPositionMutation},
};
use controller::ControllerClient;
use soroban_sdk::{
    testutils::MockAuthInvoke, token, xdr, xdr::ToXdr, Address, Env, IntoVal, Symbol, TryIntoVal,
    Vec,
};
use test_harness::{
    apply_flash_fee, env_from_ledger_snapshot, errors, hub_asset,
    oracle::{reflector_single_spot_config, set_reflector_read_mode},
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, pool_state, replace_executable, seed_trustline,
    },
    LendingTest, DEFAULT_TOLERANCE, HARNESS_SPOKE,
};

const UNIT: i128 = 10_000_000;
const OLD_DEBT: i128 = UNIT;
const NEW_DEBT: i128 = 500_000;
const INPUT_REFUND: i128 = 12_345;
const CONTROLLER_RESERVE: i128 = 77;

fn discarded_pool_repay(env: &Env, cursor: usize, pool: &Address) -> bool {
    let xdr::ScAddress::Contract(pool_id) = xdr::ScAddress::from(pool) else {
        panic!("expected a Pool contract");
    };
    let symbol = |name: &str| xdr::ScVal::Symbol(xdr::ScSymbol(name.try_into().unwrap()));
    let repay_return = [symbol("fn_return"), symbol("repay")];
    env.host().get_events().unwrap().0[cursor..]
        .iter()
        .any(|entry| {
            let xdr::ContractEventBody::V0(body) = &entry.event.body;
            if !entry.failed_call
                || entry.event.type_ != xdr::ContractEventType::Diagnostic
                || entry.event.contract_id.as_ref() != Some(&pool_id)
                || body.topics.as_slice() != repay_return
            {
                return false;
            }
            let mutations: Result<Vec<PoolPositionMutation>, _> = body.data.try_into_val(env);
            mutations.is_ok_and(|mutations| {
                mutations.len() == 1
                    && mutations.get(0).is_some_and(|mutation| {
                        mutation.actual_amount == OLD_DEBT && mutation.position.scaled_amount == 0
                    })
            })
        })
}

#[test]
#[ignore = "requires the v2.1.0 deploy Wasm and strategy replay router"]
fn swap_debt_compiled_accounts_for_measured_output_and_refunds() {
    let fixture = LendingTest::new()
        .three_asset_usdc_eth_wbtc()
        .with_dust_disabled_all_markets()
        .build();
    let setup = &fixture.env;
    let source = account(72);
    let owner = address(setup, &source);
    let usdc = fixture.resolve_asset("USDC");
    let eth = fixture.resolve_asset("ETH");
    let wbtc = fixture.resolve_asset("WBTC");
    let collateral = 10_000 * UNIT;
    seed_trustline(setup, &usdc, &source, collateral.try_into().unwrap());
    seed_trustline(setup, &eth, &source, 0);
    seed_trustline(setup, &wbtc, &source, 0);
    let ctrl = fixture.ctrl_client();
    let pool = ctrl.get_pool_address();
    let position = ctrl.supply(
        &owner,
        &0,
        &HARNESS_SPOKE,
        &Vec::from_array(setup, [(hub_asset(usdc.clone()), collateral)]),
    );
    assert_eq!(position, 1);
    ctrl.borrow(
        &owner,
        &position,
        &Vec::from_array(setup, [(hub_asset(eth.clone()), OLD_DEBT)]),
        &None,
    );

    let router_wasm = deploy_wasm("strategy_replay_router.wasm");
    let router = setup.register(router_wasm.as_slice(), ());
    ctrl.set_swap_aggregator(&router);
    fixture
        .resolve_market("ETH")
        .token_admin
        .mint(&router, &(2 * UNIT));
    for token in ["ETH", "WBTC"] {
        fixture
            .resolve_market(token)
            .token_admin
            .mint(&fixture.controller, &CONTROLLER_RESERVE);
    }

    let oracle_wasm = deploy_wasm("mock_oracle.wasm");
    let feed = setup.register(oracle_wasm.as_slice(), ());
    let timestamp = setup.ledger().timestamp();
    for (asset, name) in [(&usdc, "USDC"), (&eth, "ETH"), (&wbtc, "WBTC")] {
        let price = fixture.resolve_market(name).price_wad;
        setup.invoke_contract::<()>(
            &feed,
            &Symbol::new(setup, "set_price_at"),
            (ReflectorAsset::Stellar(asset.clone()), price, timestamp).into_val(setup),
        );
        let mut oracle = reflector_single_spot_config(
            setup,
            &feed,
            asset,
            price,
            DEFAULT_TOLERANCE.tolerance_bps,
        );
        set_reflector_read_mode(&mut oracle, 0, OracleReadMode::Twap(3));
        fixture.configure_market_oracle(asset, &oracle);
    }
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
    let capture = std::env::var_os("LENDING_STRATEGY_SNAPSHOT_DIR").map(PathBuf::from);
    if let Some(dir) = &capture {
        initial
            .write_file(dir.join("strategy-initial.json"))
            .unwrap();
    }

    for (name, new_debt, paid_output, error) in [
        ("strategy-refinance-full", NEW_DEBT, 12 * UNIT / 10, None),
        ("strategy-refinance-partial", NEW_DEBT, 4 * UNIT / 10, None),
        (
            "strategy-refinance-no-output",
            NEW_DEBT,
            0,
            Some(errors::NO_SWAP_OUTPUT),
        ),
        (
            "strategy-refinance-insolvent",
            2_000_000,
            12 * UNIT / 10,
            Some(errors::INSUFFICIENT_COLLATERAL),
        ),
    ] {
        let env = env_from_ledger_snapshot(initial.clone());
        env.cost_estimate().disable_resource_limits();
        env.cost_estimate().budget().reset_unlimited();
        let rebind =
            |addr: &Address| -> Address { xdr::ScAddress::from(addr).try_into_val(&env).unwrap() };
        let (controller, pool, router, eth, wbtc) = (
            rebind(&fixture.controller),
            rebind(&pool),
            rebind(&router),
            rebind(&eth),
            rebind(&wbtc),
        );
        let owner = address(&env, &source);
        let old_market = hub_asset(eth.clone());
        let new_market = hub_asset(wbtc.clone());
        let (old_token, new_token) = (
            token::Client::new(&env, &eth),
            token::Client::new(&env, &wbtc),
        );
        let old_pool = pool_state(&env, &pool, &old_market);
        let new_pool = pool_state(&env, &pool, &new_market);
        let old_wallet = old_token.balance(&owner);
        let old_router = old_token.balance(&router);
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let route = (
            wbtc.clone(),
            eth.clone(),
            INPUT_REFUND,
            paid_output,
            3 * UNIT,
        )
            .to_xdr(&env);
        let root = (&MockAuthInvoke {
            contract: &controller,
            fn_name: "swap_debt",
            args: (
                owner.clone(),
                position,
                old_market.clone(),
                new_debt,
                new_market.clone(),
                route,
            )
                .into_val(&env),
            sub_invokes: &[],
        })
            .into();
        let result = invoke_source_account(&env, &source, root);
        if let Some(dir) = &capture {
            capture_outcome(&env, dir, name, cursor);
        }
        if let Some(code) = error {
            assert_eq!(
                result,
                Err(soroban_sdk::Error::from_contract_error(code)),
                "{name}"
            );
            if code == errors::INSUFFICIENT_COLLATERAL {
                assert!(
                    discarded_pool_repay(&env, cursor, &pool),
                    "Pool repayment did not return before rejection"
                );
            }
            assert_eq!(ledger(&env), before);
            assert!(committed_events(&env, cursor).0.is_empty());
            continue;
        }

        assert_eq!(result, Ok(xdr::ScVal::Void));
        let funded = apply_flash_fee(new_debt);
        let kept = paid_output.min(OLD_DEBT);
        let controller_client = ControllerClient::new(&env, &controller);
        assert_eq!(
            controller_client.get_borrow_amount(&position, &old_market),
            OLD_DEBT - kept
        );
        assert_eq!(
            controller_client.get_borrow_amount(&position, &new_market),
            new_debt
        );
        assert_eq!(old_token.balance(&owner) - old_wallet, paid_output - kept);
        assert_eq!(new_token.balance(&owner), INPUT_REFUND);
        assert_eq!(old_router - old_token.balance(&router), paid_output);
        assert_eq!(new_token.balance(&router), funded - INPUT_REFUND);
        assert_eq!(old_token.balance(&controller), CONTROLLER_RESERVE);
        assert_eq!(new_token.balance(&controller), CONTROLLER_RESERVE);
        assert_eq!(
            pool_state(&env, &pool, &old_market).cash,
            old_pool.cash + kept
        );
        assert_eq!(
            pool_state(&env, &pool, &new_market).cash,
            new_pool.cash - funded
        );
    }
}
