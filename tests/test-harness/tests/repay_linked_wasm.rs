use std::path::PathBuf;

use common::{constants::RAY, types::HubAssetKey};
use controller::ControllerClient;
use position_nft::PositionNftClient;
use soroban_sdk::{
    testutils::{Ledger, MockAuthInvoke},
    token, xdr, Address, Env, IntoVal, TryIntoVal, Vec,
};
use test_harness::{
    env_from_ledger_snapshot, errors, hub_asset,
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, event_cursor, invoke_source_account,
        ledger, pool_state, replace_executable, seed_trustline,
    },
    LendingTest, HARNESS_SPOKE,
};

const UNIT: i128 = 10_000_000;
const ETH_BORROW: i128 = UNIT;
const WBTC_BORROW: i128 = UNIT / 100;
const PARTIAL_ETH: i128 = UNIT / 4;
const FULL_ETH_OFFER: i128 = 2 * UNIT;

fn repay(
    env: &Env,
    controller: &Address,
    pool: &Address,
    payer: &xdr::AccountId,
    account_id: u64,
    payments: &[(HubAssetKey, i128)],
    authorized_transfers: &[(&Address, i128)],
) -> Result<xdr::ScVal, soroban_sdk::Error> {
    let payer_address = address(env, payer);
    let payments = Vec::from_iter(env, payments.iter().cloned());
    let transfers: std::vec::Vec<_> = authorized_transfers
        .iter()
        .map(|(token, amount)| MockAuthInvoke {
            contract: token,
            fn_name: "transfer",
            args: (payer_address.clone(), pool.clone(), *amount).into_val(env),
            sub_invokes: &[],
        })
        .collect();
    let root = (&MockAuthInvoke {
        contract: controller,
        fn_name: "repay",
        args: (payer_address, account_id, payments).into_val(env),
        sub_invokes: &transfers,
    })
        .into();
    invoke_source_account(env, payer, root)
}

#[test]
#[ignore = "requires the hash-pinned lending deploy Wasm artifacts"]
fn repay_compiled_contracts_refund_third_party_and_rollback_late_denial() {
    let fixture = LendingTest::new()
        .three_asset_usdc_eth_wbtc()
        .with_dust_disabled_all_markets()
        .build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    let usdc = fixture.resolve_asset("USDC");
    let eth = fixture.resolve_asset("ETH");
    let wbtc = fixture.resolve_asset("WBTC");
    let owner_id = account(81);
    let payer_id = account(82);
    seed_trustline(setup, &usdc, &owner_id, (10_000 * UNIT).try_into().unwrap());
    seed_trustline(setup, &eth, &owner_id, 0);
    seed_trustline(setup, &wbtc, &owner_id, 0);
    seed_trustline(setup, &eth, &payer_id, (3 * UNIT).try_into().unwrap());
    seed_trustline(setup, &wbtc, &payer_id, UNIT.try_into().unwrap());

    // Prepare two live debts with the native test registrations. The repay calls use a
    // fresh host with release Wasm and an explicit native source-account auth tree.
    let owner = address(setup, &owner_id);
    let controller = fixture.ctrl_client();
    let id = controller.supply(
        &owner,
        &0,
        &HARNESS_SPOKE,
        &Vec::from_array(setup, [(hub_asset(usdc.clone()), 10_000 * UNIT)]),
    );
    controller.borrow(
        &owner,
        &id,
        &Vec::from_array(
            setup,
            [
                (hub_asset(eth.clone()), ETH_BORROW),
                (hub_asset(wbtc.clone()), WBTC_BORROW),
            ],
        ),
        &None,
    );
    for (contract, file) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, file);
    }

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    assert_eq!(env.ledger().get().protocol_version, 28);
    env.cost_estimate().disable_resource_limits();
    env.cost_estimate().budget().reset_unlimited();

    let rebind =
        |value: &Address| -> Address { xdr::ScAddress::from(value).try_into_val(&env).unwrap() };
    let controller = rebind(&fixture.controller);
    let pool = rebind(&pool);
    let nft = rebind(&fixture.position_nft);
    let owner = address(&env, &owner_id);
    let payer = address(&env, &payer_id);
    let usdc_market = hub_asset(rebind(&usdc));
    let eth = rebind(&eth);
    let wbtc = rebind(&wbtc);
    let eth_market = hub_asset(eth.clone());
    let wbtc_market = hub_asset(wbtc.clone());
    let snapshot_dir = std::env::var_os("LENDING_REPAY_SNAPSHOT_DIR").map(PathBuf::from);
    if let Some(directory) = &snapshot_dir {
        env.to_ledger_snapshot()
            .write_file(directory.join("repay-initial.json"))
            .unwrap();
    }

    let initial_snapshot = env.to_ledger_snapshot();
    for (label, payments, expected) in [
        ("empty", vec![], errors::INVALID_PAYMENTS),
        (
            "zero",
            vec![(eth_market.clone(), 0)],
            errors::AMOUNT_MUST_BE_POSITIVE,
        ),
        (
            "negative",
            vec![(eth_market.clone(), -1)],
            errors::AMOUNT_MUST_BE_POSITIVE,
        ),
        (
            "overflow",
            vec![(eth_market.clone(), i128::MAX), (eth_market.clone(), 1)],
            errors::MATH_OVERFLOW,
        ),
        (
            "wrong market",
            vec![(usdc_market, 1)],
            errors::DEBT_POSITION_NOT_FOUND,
        ),
    ] {
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        assert_eq!(
            repay(&env, &controller, &pool, &payer_id, id, &payments, &[]),
            Err(soroban_sdk::Error::from_contract_error(expected)),
            "{label}"
        );
        assert_eq!(
            ledger(&env),
            before,
            "{label} changed ledger entries or TTLs"
        );
        assert!(
            committed_events(&env, cursor).0.is_empty(),
            "{label} committed events"
        );
    }

    // An authorized first leg precedes a second leg whose token invocation is absent
    // from the payer's authorization tree. The whole transaction must revert.
    let before = ledger(&env);
    let cursor = event_cursor(&env);
    assert_eq!(
        repay(
            &env,
            &controller,
            &pool,
            &payer_id,
            id,
            &[(eth_market.clone(), PARTIAL_ETH), (wbtc_market.clone(), 1)],
            &[(&eth, PARTIAL_ETH)],
        ),
        Err(soroban_sdk::Error::from_type_and_code(
            xdr::ScErrorType::Auth,
            xdr::ScErrorCode::InvalidAction,
        )),
    );
    let xdr::ScAddress::Contract(eth_id) = xdr::ScAddress::from(&eth) else {
        unreachable!("ETH is a token contract");
    };
    assert!(
        env.host()
            .get_events()
            .unwrap()
            .0
            .iter()
            .skip(cursor)
            .any(|event| {
                event.failed_call
                    && event.event.contract_id.as_ref() == Some(&eth_id)
                    && event.event.type_ == xdr::ContractEventType::Contract
            }),
        "the rejected invocation must have reached the first token transfer"
    );
    assert_eq!(
        ledger(&env),
        before,
        "rejection changed ledger entries or TTLs"
    );
    assert!(committed_events(&env, cursor).0.is_empty());

    let client = ControllerClient::new(&env, &controller);
    let nft = PositionNftClient::new(&env, &nft);
    let token = token::Client::new(&env, &eth);
    let wbtc_token = token::Client::new(&env, &wbtc);
    let payer_before = token.balance(&payer);
    let owner_before = token.balance(&owner);
    let pool_before = token.balance(&pool);
    let wbtc_payer_before = wbtc_token.balance(&payer);
    let wbtc_pool_before = wbtc_token.balance(&pool);
    let (collateral, debt) = client.get_account_positions(&id);
    let initial_eth = debt.get(eth_market.clone()).unwrap();
    let initial_wbtc = debt.get(wbtc_market.clone()).unwrap();
    let market_before = pool_state(&env, &pool, &eth_market);
    let usage_before = client.get_spoke_usage(&HARNESS_SPOKE, &eth_market);
    assert_eq!(market_before.borrow_index, RAY);
    assert_eq!(initial_eth.scaled_amount, ETH_BORROW * (RAY / UNIT));
    assert_eq!(ledger(&env), before, "observers changed the initial ledger");

    let assert_repaid = |repaid: i128| {
        let before_observers = ledger(&env);
        let (supply, debt) = client.get_account_positions(&id);
        let market = pool_state(&env, &pool, &eth_market);
        let usage = client.get_spoke_usage(&HARNESS_SPOKE, &eth_market);
        let burn = repaid * (RAY / UNIT);
        let remaining = initial_eth.scaled_amount - burn;
        if remaining > 0 {
            assert_eq!(
                debt.get(eth_market.clone()).unwrap().scaled_amount,
                remaining
            );
        } else {
            assert!(debt.get(eth_market.clone()).is_none());
        }
        assert_eq!(market.borrowed, market_before.borrowed - burn);
        assert_eq!(market.borrow_index, RAY);
        assert_eq!(market.cash, market_before.cash + repaid);
        assert_eq!(
            usage.borrowed_scaled_ray,
            usage_before.borrowed_scaled_ray - burn
        );
        assert_eq!(usage.supplied_scaled_ray, usage_before.supplied_scaled_ray);
        assert_eq!(token.balance(&payer), payer_before - repaid);
        assert_eq!(token.balance(&pool), pool_before + repaid);
        assert_eq!(token.balance(&owner), owner_before);
        assert_eq!(wbtc_token.balance(&payer), wbtc_payer_before);
        assert_eq!(wbtc_token.balance(&pool), wbtc_pool_before);
        assert_eq!(debt.get(wbtc_market.clone()).unwrap(), initial_wbtc);
        assert_eq!(supply, collateral);
        assert_eq!(nft.owner_of(&id.try_into().unwrap()), owner);
        assert_eq!(
            ledger(&env),
            before_observers,
            "observers changed the ledger"
        );
    };

    for (stage, offered, expected_net) in [
        ("repay-partial", PARTIAL_ETH, PARTIAL_ETH),
        ("repay-refunded", FULL_ETH_OFFER, ETH_BORROW),
    ] {
        let cursor = event_cursor(&env);
        assert_eq!(
            repay(
                &env,
                &controller,
                &pool,
                &payer_id,
                id,
                &[(eth_market.clone(), offered)],
                &[(&eth, offered)],
            ),
            Ok(xdr::ScVal::Void),
        );
        if let Some(directory) = &snapshot_dir {
            capture_outcome(&env, directory, stage, cursor);
        }
        assert_repaid(expected_net);
    }

    let cursor = event_cursor(&env);
    assert_eq!(
        repay(
            &env,
            &controller,
            &pool,
            &payer_id,
            id,
            &[(wbtc_market.clone(), WBTC_BORROW)],
            &[(&wbtc, WBTC_BORROW)]
        ),
        Ok(xdr::ScVal::Void)
    );
    if let Some(directory) = &snapshot_dir {
        capture_outcome(&env, directory, "repay-exact", cursor);
    }
    assert!(client.get_account_positions(&id).1.is_empty());
    assert_eq!(wbtc_token.balance(&payer), wbtc_payer_before - WBTC_BORROW);
    assert_eq!(wbtc_token.balance(&pool), wbtc_pool_before + WBTC_BORROW);
    assert_eq!(nft.owner_of(&id.try_into().unwrap()), owner);

    let bulk = env_from_ledger_snapshot(initial_snapshot);
    let rebind =
        |value: &Address| -> Address { xdr::ScAddress::from(value).try_into_val(&bulk).unwrap() };
    let (controller, pool, eth, wbtc) = (
        rebind(&controller),
        rebind(&pool),
        rebind(&eth),
        rebind(&wbtc),
    );
    let payer = address(&bulk, &payer_id);
    let client = ControllerClient::new(&bulk, &controller);
    let eth_market = hub_asset(eth.clone());
    let wbtc_market = hub_asset(wbtc.clone());
    let legs = [
        (&eth, &eth_market, PARTIAL_ETH),
        (&wbtc, &wbtc_market, WBTC_BORROW),
    ];
    let before = legs.map(|(asset, market, _)| {
        let token = token::Client::new(&bulk, asset);
        (
            pool_state(&bulk, &pool, market),
            client.get_spoke_usage(&HARNESS_SPOKE, market),
            token.balance(&payer),
            token.balance(&pool),
        )
    });
    let (collateral, original_debt) = client.get_account_positions(&id);
    let cursor = event_cursor(&bulk);
    assert_eq!(
        repay(
            &bulk,
            &controller,
            &pool,
            &payer_id,
            id,
            &[
                (eth_market.clone(), PARTIAL_ETH / 2),
                (wbtc_market.clone(), WBTC_BORROW),
                (eth_market.clone(), PARTIAL_ETH / 2)
            ],
            &[(&eth, PARTIAL_ETH), (&wbtc, WBTC_BORROW)]
        ),
        Ok(xdr::ScVal::Void)
    );
    if let Some(directory) = &snapshot_dir {
        capture_outcome(&bulk, directory, "repay-bulk", cursor);
    }
    let (supply, debt) = client.get_account_positions(&id);
    assert_eq!(supply, collateral);
    for ((asset, market, paid), (pool_before, usage_before, payer_before, token_before)) in
        legs.into_iter().zip(before)
    {
        let token = token::Client::new(&bulk, asset);
        let pool_after = pool_state(&bulk, &pool, market);
        let usage = client.get_spoke_usage(&HARNESS_SPOKE, market);
        let burn = paid * (RAY / UNIT);
        let expected_shares = original_debt.get(market.clone()).unwrap().scaled_amount - burn;
        assert_eq!(
            debt.get(market.clone())
                .map(|position| position.scaled_amount),
            (expected_shares > 0).then_some(expected_shares)
        );
        assert_eq!(pool_after.borrowed, pool_before.borrowed - burn);
        assert_eq!(pool_after.cash, pool_before.cash + paid);
        assert_eq!(
            usage.borrowed_scaled_ray,
            usage_before.borrowed_scaled_ray - burn
        );
        assert_eq!(token.balance(&payer), payer_before - paid);
        assert_eq!(token.balance(&pool), token_before + paid);
    }
}
