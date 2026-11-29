use std::path::PathBuf;

use common::{
    oracle::providers::reflector::ReflectorAsset,
    types::{ControllerKey, HubAssetKey, OracleReadMode, SpokeUsageRaw},
};
use controller::ControllerClient;
use position_nft::PositionNftClient;
use soroban_sdk::{
    Address, Bytes, Env, IntoVal, Symbol, TryIntoVal, Vec, testutils::MockAuthInvoke, token, xdr,
};
use test_harness::{
    DEFAULT_TOLERANCE, HARNESS_SPOKE, LendingTest, env_from_ledger_snapshot, errors, hub_asset,
    oracle::{reflector_single_spot_config, set_reflector_read_mode},
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, pool_state, replace_executable, seed_trustline,
    },
};

const UNIT: i128 = 10_000_000;
const RAY: i128 = 10i128.pow(27);
const SUPPLY: i128 = 100_000 * UNIT;
const DEBT: i128 = 30_000 * UNIT;
const SETTLEMENT: i128 = 10_000 * UNIT;
const SHARES: i128 = 10_000 * RAY;

fn spoke_usage(env: &Env, controller: &Address, market: &HubAssetKey) -> SpokeUsageRaw {
    env.as_contract(controller, || {
        env.storage()
            .persistent()
            .get(&ControllerKey::SpokeUsage(HARNESS_SPOKE, market.clone()))
            .unwrap()
    })
}

fn reverted_pool_settlement(env: &Env, cursor: usize, pool: &Address) -> bool {
    let xdr::ScAddress::Contract(pool_id) = xdr::ScAddress::from(pool) else {
        panic!("expected Pool contract");
    };
    let symbol = |name: &str| xdr::ScVal::Symbol(xdr::ScSymbol(name.try_into().unwrap()));
    let returned = [symbol("fn_return"), symbol("net_settle")];
    env.host().get_events().unwrap().0[cursor..]
        .iter()
        .any(|entry| {
            let xdr::ContractEventBody::V0(body) = &entry.event.body;
            entry.failed_call
                && entry.event.type_ == xdr::ContractEventType::Diagnostic
                && entry.event.contract_id.as_ref() == Some(&pool_id)
                && body.topics.as_slice() == returned
        })
}

#[test]
#[ignore = "requires pinned v2.1.0 Wasm and the collateral net settlement replay runner"]
fn collateral_net_settle_compiled_reconciles_shares_and_rolls_back() {
    let output = PathBuf::from(
        std::env::var_os("LENDING_COLLATERAL_NET_SETTLE_SNAPSHOT_DIR")
            .expect("replay output directory"),
    );
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let source = account(72);
    let owner = address(setup, &source);
    let usdc = fixture.resolve_asset("USDC");
    let market = hub_asset(usdc.clone());
    let ctrl = fixture.ctrl_client();
    let pool = ctrl.get_pool_address();

    seed_trustline(setup, &usdc, &source, SUPPLY.try_into().unwrap());
    let id = ctrl.supply(
        &owner,
        &0,
        &HARNESS_SPOKE,
        &Vec::from_array(setup, [(market.clone(), SUPPLY)]),
    );
    assert_eq!(id, 1);
    ctrl.borrow(
        &owner,
        &id,
        &Vec::from_array(setup, [(market.clone(), DEBT)]),
        &None,
    );

    let oracle = setup.register(deploy_wasm("mock_oracle.wasm").as_slice(), ());
    let price = fixture.resolve_market("USDC").price_wad;
    setup.invoke_contract::<()>(
        &oracle,
        &Symbol::new(setup, "set_price_at"),
        (
            ReflectorAsset::Stellar(usdc.clone()),
            price,
            setup.ledger().timestamp(),
        )
            .into_val(setup),
    );
    let mut config = reflector_single_spot_config(
        setup,
        &oracle,
        &usdc,
        price,
        DEFAULT_TOLERANCE.tolerance_bps,
    );
    set_reflector_read_mode(&mut config, 0, OracleReadMode::Twap(3));
    fixture.configure_market_oracle(&usdc, &config);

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
    initial
        .write_file(output.join("collateral-net-initial.json"))
        .unwrap();

    for (name, swap, close, error) in [
        ("collateral-net-settled", false, false, None),
        (
            "collateral-net-route-rejected",
            true,
            false,
            Some(errors::INVALID_PAYMENTS),
        ),
        (
            "collateral-net-close-rejected",
            false,
            true,
            Some(errors::CANNOT_CLOSE_WITH_REMAINING_DEBT),
        ),
    ] {
        let env = env_from_ledger_snapshot(initial.clone());
        env.cost_estimate().disable_resource_limits();
        env.cost_estimate().budget().reset_unlimited();
        let rebind = |value: &Address| -> Address {
            xdr::ScAddress::from(value).try_into_val(&env).unwrap()
        };
        let (controller, pool, usdc, position_nft) = (
            rebind(&fixture.controller),
            rebind(&pool),
            rebind(&usdc),
            rebind(&fixture.position_nft),
        );
        let owner = address(&env, &source);
        let market = hub_asset(usdc.clone());
        let ctrl = ControllerClient::new(&env, &controller);
        let token = token::Client::new(&env, &usdc);
        let owners = [&owner, &pool, &controller];
        let balances = owners.map(|who| token.balance(who));
        let before_pool = pool_state(&env, &pool, &market);
        assert_eq!(
            (before_pool.supply_index, before_pool.borrow_index),
            (RAY, RAY)
        );
        let before_usage = spoke_usage(&env, &controller, &market);
        let (supply, debt) = ctrl.get_account_positions(&id);
        let before_supply = supply.get(market.clone()).unwrap().scaled_amount;
        let before_debt = debt.get(market.clone()).unwrap().scaled_amount;
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let route = if swap {
            Bytes::from_array(&env, &[1])
        } else {
            Bytes::new(&env)
        };
        let root = MockAuthInvoke {
            contract: &controller,
            fn_name: "repay_debt_with_collateral",
            args: (
                owner.clone(),
                id,
                market.clone(),
                SETTLEMENT,
                market.clone(),
                route,
                close,
            )
                .into_val(&env),
            sub_invokes: &[],
        }
        .into();
        let result = invoke_source_account(&env, &source, root);
        capture_outcome(&env, &output, name, cursor);

        if let Some(code) = error {
            assert_eq!(
                result,
                Err(soroban_sdk::Error::from_contract_error(code)),
                "{name}"
            );
            if close {
                assert!(reverted_pool_settlement(&env, cursor, &pool));
            }
            assert_eq!(ledger(&env), before, "{name} changed the ledger");
            assert!(
                committed_events(&env, cursor).0.is_empty(),
                "{name} committed events"
            );
            continue;
        }

        assert_eq!(result, Ok(xdr::ScVal::Void));
        let after_pool = pool_state(&env, &pool, &market);
        let after_usage = spoke_usage(&env, &controller, &market);
        let (supply, debt) = ctrl.get_account_positions(&id);
        assert_eq!(
            before_supply - supply.get(market.clone()).unwrap().scaled_amount,
            SHARES
        );
        assert_eq!(
            before_debt - debt.get(market).unwrap().scaled_amount,
            SHARES
        );
        assert_eq!(before_pool.supplied - after_pool.supplied, SHARES);
        assert_eq!(before_pool.borrowed - after_pool.borrowed, SHARES);
        assert_eq!(
            before_usage.supplied_scaled_ray - after_usage.supplied_scaled_ray,
            SHARES
        );
        assert_eq!(
            before_usage.borrowed_scaled_ray - after_usage.borrowed_scaled_ray,
            SHARES
        );
        assert_eq!(
            (after_pool.supply_index, after_pool.borrow_index),
            (RAY, RAY)
        );
        assert_eq!(
            (after_pool.cash, after_pool.revenue),
            (before_pool.cash, before_pool.revenue)
        );
        assert_eq!(owners.map(|who| token.balance(who)), balances);
        assert_eq!(
            PositionNftClient::new(&env, &position_nft).owner_of(&1),
            owner
        );
        let xdr::ScAddress::Contract(usdc_id) = xdr::ScAddress::from(&usdc) else {
            panic!("expected USDC contract");
        };
        assert!(
            committed_events(&env, cursor)
                .0
                .iter()
                .all(|event| event.event.contract_id.as_ref() != Some(&usdc_id))
        );
    }
}
