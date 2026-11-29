use std::path::PathBuf;

use common::types::HubAssetKey;
use controller::ControllerClient;
use position_nft::PositionNftClient;
use soroban_sdk::{testutils::MockAuthInvoke, token, xdr, Address, Env, IntoVal, TryIntoVal, Vec};
use test_harness::{
    assert_contract_error, env_from_ledger_snapshot, errors, hub_asset,
    wasm::linked_wasm::{
        self, account, address, committed_events, deploy_wasm, event_cursor, invoke_source_account,
        ledger, pool_state, replace_executable, seed_trustline,
    },
    LendingTest, HARNESS_SPOKE,
};

fn capture_outcome(env: &Env, stage: &str, cursor: usize) {
    if let Some(directory) = std::env::var_os("LENDING_SUPPLY_AFTER_DIR") {
        linked_wasm::capture_outcome(env, &PathBuf::from(directory), stage, cursor);
    }
}

fn supply(
    env: &Env,
    controller: &Address,
    pool: &Address,
    source: &xdr::AccountId,
    (account_id, spoke_id): (u64, u32),
    payments: &[(HubAssetKey, i128)],
    transfers: &[(&Address, i128)],
) -> Result<u64, soroban_sdk::Error> {
    let payer = address(env, source);
    let payments = Vec::from_iter(env, payments.iter().cloned());
    let transfers: std::vec::Vec<_> = transfers
        .iter()
        .map(|(asset, amount)| MockAuthInvoke {
            contract: asset,
            fn_name: "transfer",
            args: (payer.clone(), pool.clone(), *amount).into_val(env),
            sub_invokes: &[],
        })
        .collect();
    let root: xdr::SorobanAuthorizedInvocation = (&MockAuthInvoke {
        contract: controller,
        fn_name: "supply",
        args: (payer, account_id, spoke_id, payments).into_val(env),
        sub_invokes: &transfers,
    })
        .into();
    match invoke_source_account(env, source, root)? {
        xdr::ScVal::U64(id) => Ok(id),
        value => panic!("unexpected supply result: {value:?}"),
    }
}

/// Replays from an initialized book with real Wasm execution and explicit source-account auth.
#[test]
#[ignore = "requires the deploy Wasm fixtures and the supply replay runner"]
fn supply_compiled_contracts_with_atomic_rejections() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    let cash = fixture.resolve_asset("USDC");
    let alternate = fixture.resolve_asset("ETH");
    let listed = fixture
        .ctrl_client()
        .get_spoke_asset(&HARNESS_SPOKE, &hub_asset(cash.clone()));
    fixture.edit_asset_in_spoke_caps(
        "USDC",
        HARNESS_SPOKE,
        listed.is_collateralizable,
        listed.is_borrowable,
        listed.loan_to_value,
        listed.liquidation_threshold,
        listed.liquidation_bonus,
        58,
        listed.borrow_cap,
    );
    let unlisted_spoke = fixture.ctrl_client().add_spoke();
    assert_eq!(unlisted_spoke, HARNESS_SPOKE + 1);
    let (owner, donor) = (account(72), account(73));
    for payer in [&owner, &donor] {
        seed_trustline(setup, &cash, payer, 100);
    }
    for (contract, filename) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, filename);
    }

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    env.cost_estimate().disable_resource_limits();
    env.cost_estimate().budget().reset_unlimited();
    let rebind = |a: &Address| xdr::ScAddress::from(a).try_into_val(&env).unwrap();
    let (controller, pool, nft, cash, alternate): (Address, Address, Address, Address, Address) = (
        rebind(&fixture.controller),
        rebind(&pool),
        rebind(&fixture.position_nft),
        rebind(&cash),
        rebind(&alternate),
    );
    let market = hub_asset(cash.clone());
    let initial = pool_state(&env, &pool, &market);
    let token = token::Client::new(&env, &cash);
    let pool_before = token.balance(&pool);
    if let Some(path) = std::env::var_os("LENDING_SUPPLY_SNAPSHOT") {
        env.to_ledger_snapshot().write_file(path).unwrap();
    }

    let cursor = event_cursor(&env);
    let id = supply(
        &env,
        &controller,
        &pool,
        &owner,
        (0, HARNESS_SPOKE),
        &[(market.clone(), 20), (market.clone(), 30)],
        &[(&cash, 50)],
    )
    .unwrap();
    capture_outcome(&env, "basic-created", cursor);
    let before_observers = ledger(&env);
    assert_eq!(
        PositionNftClient::new(&env, &nft).owner_of(&u32::try_from(id).unwrap()),
        address(&env, &owner)
    );
    assert_eq!(token.balance(&address(&env, &owner)), 50);
    assert_eq!(token.balance(&pool), pool_before + 50);
    let (positions, _) = ControllerClient::new(&env, &controller).get_account_positions(&id);
    assert_eq!(positions.len(), 1);
    let first_shares = positions.get(market.clone()).unwrap().scaled_amount;
    let booked = pool_state(&env, &pool, &market);
    assert!(first_shares > 0);
    assert_eq!(booked.cash - initial.cash, 50);
    assert_eq!(
        (booked.supplied - booked.revenue) - (initial.supplied - initial.revenue),
        first_shares
    );
    assert_eq!(
        ledger(&env),
        before_observers,
        "setup for top-up changed the ledger"
    );

    let cursor = event_cursor(&env);
    assert_eq!(
        supply(
            &env,
            &controller,
            &pool,
            &donor,
            (id, HARNESS_SPOKE),
            &[(market.clone(), 7)],
            &[(&cash, 7)]
        ),
        Ok(id),
    );
    capture_outcome(&env, "basic-topped-up", cursor);
    let before_observers = ledger(&env);
    assert_eq!(token.balance(&address(&env, &donor)), 93);
    assert_eq!(token.balance(&pool), pool_before + 57);
    assert_eq!(
        ledger(&env),
        before_observers,
        "setup for rejections changed the ledger"
    );

    for (account_id, payments, expected) in [
        (id, vec![], errors::INVALID_PAYMENTS),
        (
            id,
            vec![(market.clone(), 0)],
            errors::AMOUNT_MUST_BE_POSITIVE,
        ),
        (
            id,
            vec![(market.clone(), 3), (market.clone(), -1)],
            errors::AMOUNT_MUST_BE_POSITIVE,
        ),
        (
            id + 100,
            vec![(market.clone(), 1)],
            errors::ACCOUNT_NOT_FOUND,
        ),
        (
            (1 << 56) + 123,
            vec![(market.clone(), 1)],
            errors::ACCOUNT_NOT_FOUND,
        ),
        (
            id,
            vec![(hub_asset(alternate.clone()), 1)],
            errors::NOT_AUTHORIZED,
        ),
        (
            id,
            vec![(market.clone(), i128::MAX), (market.clone(), 1)],
            errors::MATH_OVERFLOW,
        ),
    ] {
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        assert_contract_error(
            supply(
                &env,
                &controller,
                &pool,
                &donor,
                (account_id, HARNESS_SPOKE),
                &payments,
                &[],
            ),
            expected,
        );
        assert_eq!(ledger(&env), before);
        assert!(committed_events(&env, cursor).0.is_empty());
    }

    let before = ledger(&env);
    let cursor = event_cursor(&env);
    assert_eq!(
        supply(
            &env,
            &controller,
            &pool,
            &donor,
            (id, HARNESS_SPOKE),
            &[(market.clone(), 1)],
            &[]
        ),
        Err(soroban_sdk::Error::from_type_and_code(
            xdr::ScErrorType::Auth,
            xdr::ScErrorCode::InvalidAction,
        )),
    );
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());

    let xdr::ScAddress::Contract(pool_id) = xdr::ScAddress::from(&pool) else {
        panic!("expected a Pool contract");
    };
    let admission_baseline = env.to_ledger_snapshot();
    for (position, amount, expected) in [
        ((id, HARNESS_SPOKE), 2, errors::SPOKE_SUPPLY_CAP_REACHED),
        ((0, unlisted_spoke), 1, errors::ASSET_NOT_IN_SPOKE),
    ] {
        let rejection = env_from_ledger_snapshot(admission_baseline.clone());
        rejection.cost_estimate().disable_resource_limits();
        rejection.cost_estimate().budget().reset_unlimited();
        let rebind = |a: &Address| xdr::ScAddress::from(a).try_into_val(&rejection).unwrap();
        let (controller, pool, cash): (Address, Address, Address) =
            (rebind(&controller), rebind(&pool), rebind(&cash));
        let before = ledger(&rejection);
        let cursor = event_cursor(&rejection);
        assert_contract_error(
            supply(
                &rejection,
                &controller,
                &pool,
                &donor,
                position,
                &[(hub_asset(cash.clone()), amount)],
                &[(&cash, amount)],
            ),
            expected,
        );
        let emitted_pool_update = rejection
            .host()
            .get_events()
            .unwrap()
            .0
            .iter()
            .skip(cursor)
            .any(|entry| {
                let xdr::ContractEventBody::V0(body) = &entry.event.body;
                entry.failed_call
                    && entry.event.type_ == xdr::ContractEventType::Contract
                    && entry.event.contract_id.as_ref() == Some(&pool_id)
                    && matches!(
                        body.topics.as_slice(),
                        [xdr::ScVal::Symbol(category), xdr::ScVal::Symbol(event)]
                            if category.0.to_string() == "market"
                                && event.0.to_string() == "batch_state_update"
                    )
            });
        assert_eq!(
            emitted_pool_update,
            expected == errors::SPOKE_SUPPLY_CAP_REACHED,
            "unexpected reverted Pool market update for error {expected}"
        );
        assert_eq!(ledger(&rejection), before);
        assert!(committed_events(&rejection, cursor).0.is_empty());
    }

    let payments = Vec::<(HubAssetKey, i128)>::new(&env);
    let donor_address = address(&env, &donor);
    for (label, args) in [
        (
            "caller tag",
            (0u32, id, HARNESS_SPOKE, payments.clone()).into_val(&env),
        ),
        (
            "spoke tag with inline ID",
            (donor_address.clone(), id, 0u64, payments.clone()).into_val(&env),
        ),
        (
            "spoke tag with object ID",
            (donor_address, (1u64 << 56) + 123, 0u64, payments).into_val(&env),
        ),
    ] {
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let invocation: xdr::SorobanAuthorizedInvocation = (&MockAuthInvoke {
            contract: &controller,
            fn_name: "supply",
            args,
            sub_invokes: &[],
        })
            .into();
        assert_eq!(
            invoke_source_account(&env, &donor, invocation),
            Err(soroban_sdk::Error::from_type_and_code(
                xdr::ScErrorType::WasmVm,
                xdr::ScErrorCode::InvalidAction,
            )),
            "{label}"
        );
        assert_eq!(ledger(&env), before, "{label} changed the ledger");
        assert!(
            committed_events(&env, cursor).0.is_empty(),
            "{label} committed events"
        );
    }

    // New account creation and the first transfer happen before this unfunded second leg.
    let before = ledger(&env);
    let cursor = event_cursor(&env);
    let bad_batch = [(market, 1), (hub_asset(alternate.clone()), 1)];
    const SAC_TRUSTLINE_MISSING: u32 = 13;
    assert_contract_error(
        supply(
            &env,
            &controller,
            &pool,
            &donor,
            (0, HARNESS_SPOKE),
            &bad_batch,
            &[(&cash, 1), (&alternate, 1)],
        ),
        SAC_TRUSTLINE_MISSING,
    );
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());
}

#[test]
#[ignore = "requires the deploy Wasm fixtures and the supply replay runner"]
fn supply_new_indebted_leg_checks_compiled_price_aggregator() {
    use common::{oracle::providers::reflector::ReflectorAsset, types::OracleReadMode};
    use soroban_sdk::{testutils::Ledger, Symbol};
    use test_harness::{
        oracle::{reflector_single_spot_config, set_reflector_read_mode},
        DEFAULT_TOLERANCE,
    };

    const UNIT: i128 = 10_000_000;
    let fixture = LendingTest::new()
        .three_asset_usdc_eth_wbtc()
        .with_dust_disabled_all_markets()
        .build();
    let setup = &fixture.env;
    let source = account(72);
    let payer = address(setup, &source);
    let pool = fixture.ctrl_client().get_pool_address();
    let (cash, debt, fresh_leg) = (
        fixture.resolve_asset("USDC"),
        fixture.resolve_asset("ETH"),
        fixture.resolve_asset("WBTC"),
    );
    seed_trustline(setup, &cash, &source, (10_000 * UNIT).try_into().unwrap());
    seed_trustline(setup, &debt, &source, 0);
    seed_trustline(setup, &fresh_leg, &source, UNIT.try_into().unwrap());

    let mock_oracle_wasm = deploy_wasm("mock_oracle.wasm");
    let feed = setup.register(mock_oracle_wasm.as_slice(), ());
    let price = fixture.resolve_market("WBTC").price_wad;
    let set_price = |env: &Env, feed: &Address, asset: &Address, timestamp: u64| {
        env.invoke_contract::<()>(
            feed,
            &Symbol::new(env, "set_price_at"),
            (ReflectorAsset::Stellar(asset.clone()), price, timestamp).into_val(env),
        );
    };
    let observed_at = setup.ledger().timestamp();
    set_price(setup, &feed, &fresh_leg, observed_at);
    let mut oracle = reflector_single_spot_config(
        setup,
        &feed,
        &fresh_leg,
        price,
        DEFAULT_TOLERANCE.tolerance_bps,
    );
    set_reflector_read_mode(&mut oracle, 0, OracleReadMode::Twap(3));
    fixture.configure_market_oracle(&fresh_leg, &oracle);

    // Initialize an already indebted account. The calls under test below run in a fresh host.
    let ctrl = fixture.ctrl_client();
    let id = ctrl.supply(
        &payer,
        &0,
        &HARNESS_SPOKE,
        &Vec::from_array(setup, [(hub_asset(cash), 10_000 * UNIT)]),
    );
    ctrl.borrow(
        &payer,
        &id,
        &Vec::from_array(setup, [(hub_asset(debt), UNIT)]),
        &None,
    );

    for (contract, filename) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, filename);
    }

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    env.cost_estimate().disable_resource_limits();
    env.cost_estimate().budget().reset_unlimited();
    let rebind = |a: &Address| xdr::ScAddress::from(a).try_into_val(&env).unwrap();
    let (controller, pool, fresh_leg, feed): (Address, Address, Address, Address) = (
        rebind(&fixture.controller),
        rebind(&pool),
        rebind(&fresh_leg),
        rebind(&feed),
    );
    let payments = [(hub_asset(fresh_leg.clone()), 10_000)];
    let grants = [(&fresh_leg, 10_000)];
    let now = observed_at + 5_000;
    env.ledger().set_timestamp(now);
    if let Some(path) = std::env::var_os("LENDING_PRICE_SUPPLY_SNAPSHOT") {
        // The Lean replay uses the first account in this deterministic fixture.
        assert_eq!(id, 1);
        env.to_ledger_snapshot().write_file(path).unwrap();
    }

    let before = ledger(&env);
    let cursor = event_cursor(&env);
    assert_contract_error(
        supply(
            &env,
            &controller,
            &pool,
            &source,
            (id, HARNESS_SPOKE),
            &payments,
            &grants,
        ),
        errors::PRICE_FEED_STALE,
    );
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());

    let cursor = event_cursor(&env);
    set_price(&env, &feed, &fresh_leg, now);
    capture_outcome(&env, "price-refreshed", cursor);
    let before_observers = ledger(&env);
    let before = pool_state(&env, &pool, &payments[0].0);
    assert_eq!(
        ledger(&env),
        before_observers,
        "setup for fresh supply changed the ledger"
    );
    let cursor = event_cursor(&env);
    assert_eq!(
        supply(
            &env,
            &controller,
            &pool,
            &source,
            (id, HARNESS_SPOKE),
            &payments,
            &grants
        ),
        Ok(id),
    );
    capture_outcome(&env, "price-supplied", cursor);
    let (positions, debts) = ControllerClient::new(&env, &controller).get_account_positions(&id);
    assert!(positions.get(payments[0].0.clone()).unwrap().scaled_amount > 0);
    assert_eq!(debts.len(), 1);
    assert_eq!(
        pool_state(&env, &pool, &payments[0].0).cash - before.cash,
        10_000
    );
}

/// The pause guard is reached before caller authorization and payment validation.
#[test]
#[ignore = "requires the deploy Wasm fixtures and the supply replay runner"]
fn supply_compiled_pause_precedes_authorization_and_payment_validation() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    fixture.pause();
    for (contract, filename) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, filename);
    }

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    let controller = xdr::ScAddress::from(&fixture.controller)
        .try_into_val(&env)
        .unwrap();
    let requester = account(72);
    let caller = address(&env, &account(73));
    let payments = Vec::<(HubAssetKey, i128)>::new(&env);
    let root: xdr::SorobanAuthorizedInvocation = (&MockAuthInvoke {
        contract: &controller,
        fn_name: "supply",
        args: (caller, 0u64, HARNESS_SPOKE, payments).into_val(&env),
        sub_invokes: &[],
    })
        .into();

    let before = ledger(&env);
    let cursor = event_cursor(&env);
    capture_outcome(&env, "supply-paused-initial", cursor);
    let outcome = invoke_source_account(&env, &requester, root);
    assert_contract_error(outcome, errors::CONTRACT_PAUSED);
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());
    capture_outcome(&env, "supply-paused-rejected", cursor);
}
