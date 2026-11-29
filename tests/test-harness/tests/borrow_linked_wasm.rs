use std::path::PathBuf;

use common::types::{ControllerKey, HubAssetKey, OracleReadMode, SpokeUsageRaw};
use controller::ControllerClient;
use soroban_sdk::{testutils::Ledger, token, xdr, Address, Env, IntoVal, Symbol, TryIntoVal, Vec};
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

fn borrow(
    env: &Env,
    controller: &Address,
    source: &xdr::AccountId,
    caller: &Address,
    account_id: u64,
    entries: Vec<(HubAssetKey, i128)>,
) -> Result<xdr::ScVal, soroban_sdk::Error> {
    let root = (&soroban_sdk::testutils::MockAuthInvoke {
        contract: controller,
        fn_name: "borrow",
        args: (caller.clone(), account_id, entries, None::<Address>).into_val(env),
        sub_invokes: &[],
    })
        .into();
    invoke_source_account(env, source, root)
}

fn discarded_transfer_return(env: &Env, cursor: usize, asset: &Address) -> bool {
    let xdr::ScAddress::Contract(id) = xdr::ScAddress::from(asset) else {
        panic!("expected a token contract");
    };
    let symbol = |name: &str| xdr::ScVal::Symbol(xdr::ScSymbol(name.try_into().unwrap()));
    let return_topics = [symbol("fn_return"), symbol("transfer")];
    env.host().get_events().unwrap().0[cursor..]
        .iter()
        .any(|entry| {
            let xdr::ContractEventBody::V0(body) = &entry.event.body;
            entry.failed_call
                && entry.event.type_ == xdr::ContractEventType::Diagnostic
                && entry.event.contract_id.as_ref() == Some(&id)
                && body.topics.as_slice() == return_topics
                && body.data == xdr::ScVal::Void
        })
}

#[test]
#[ignore = "requires the v2.1.0 deploy Wasm and mock oracle fixtures"]
fn borrow_compiled_contracts_enforce_spoke_and_solvency() {
    use common::oracle::providers::reflector::ReflectorAsset;

    let fixture = LendingTest::new()
        .three_asset_usdc_eth_wbtc()
        .with_dust_disabled_all_markets()
        .build();
    let setup = &fixture.env;
    let owner = account(72);
    let owner_address = address(setup, &owner);
    let pool = fixture.ctrl_client().get_pool_address();
    let (collateral, debt, unlisted) = (
        fixture.resolve_asset("USDC"),
        fixture.resolve_asset("ETH"),
        fixture.resolve_asset("WBTC"),
    );
    fixture.remove_asset_from_spoke("WBTC", HARNESS_SPOKE);
    let cfg = fixture
        .ctrl_client()
        .get_spoke_asset(&HARNESS_SPOKE, &hub_asset(debt.clone()));
    fixture.edit_asset_in_spoke_caps(
        "ETH",
        HARNESS_SPOKE,
        cfg.is_collateralizable,
        cfg.is_borrowable,
        cfg.loan_to_value,
        cfg.liquidation_threshold,
        cfg.liquidation_bonus,
        cfg.supply_cap,
        UNIT,
    );

    seed_trustline(
        setup,
        &collateral,
        &owner,
        (10_000 * UNIT).try_into().unwrap(),
    );
    seed_trustline(setup, &debt, &owner, 0);
    let id = fixture.ctrl_client().supply(
        &owner_address,
        &0,
        &HARNESS_SPOKE,
        &Vec::from_array(setup, [(hub_asset(collateral.clone()), 10_000 * UNIT)]),
    );

    let feed_wasm = deploy_wasm("mock_oracle.wasm");
    let feed = setup.register(feed_wasm.as_slice(), ());
    let timestamp = setup.ledger().timestamp();
    for (asset, name) in [(&collateral, "USDC"), (&debt, "ETH")] {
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
    assert_eq!(env.ledger().get().protocol_version, 28);
    let rebind = |addr: &Address| xdr::ScAddress::from(addr).try_into_val(&env).unwrap();
    let (controller, pool, collateral, debt, unlisted): (
        Address,
        Address,
        Address,
        Address,
        Address,
    ) = (
        rebind(&fixture.controller),
        rebind(&pool),
        rebind(&collateral),
        rebind(&debt),
        rebind(&unlisted),
    );
    let caller = address(&env, &owner);
    let debt_market = hub_asset(debt.clone());
    let debt_token = token::Client::new(&env, &debt);
    let pool_token_before = debt_token.balance(&pool);
    let wallet_before = debt_token.balance(&caller);
    let state_before = pool_state(&env, &pool, &debt_market);
    let capture = std::env::var_os("LENDING_BORROW_SNAPSHOTS").map(PathBuf::from);
    if let Some(directory) = &capture {
        env.to_ledger_snapshot()
            .write_file(directory.join("borrow-before.json"))
            .unwrap();
    }

    let cursor = event_cursor(&env);
    let result = borrow(
        &env,
        &controller,
        &owner,
        &caller,
        id,
        Vec::from_array(
            &env,
            [
                (debt_market.clone(), UNIT / 2),
                (debt_market.clone(), UNIT / 2),
            ],
        ),
    );
    assert_eq!(result, Ok(xdr::ScVal::Void));
    assert!(!committed_events(&env, cursor).0.is_empty());
    if let Some(directory) = &capture {
        capture_outcome(&env, directory, "borrow-at-cap", cursor);
    }
    let after_success = env.to_ledger_snapshot();
    assert_eq!(debt_token.balance(&pool), pool_token_before - UNIT);
    assert_eq!(debt_token.balance(&caller), wallet_before + UNIT);
    let after = pool_state(&env, &pool, &debt_market);
    let (_, debt_positions) = ControllerClient::new(&env, &controller).get_account_positions(&id);
    let scaled = debt_positions
        .get(debt_market.clone())
        .unwrap()
        .scaled_amount;
    assert_eq!(debt_positions.len(), 1);
    assert_eq!(after.cash, state_before.cash - UNIT);
    assert_eq!(after.borrowed - state_before.borrowed, scaled);
    let usage = env.as_contract(&controller, || {
        env.storage()
            .persistent()
            .get::<_, SpokeUsageRaw>(&ControllerKey::SpokeUsage(
                HARNESS_SPOKE,
                debt_market.clone(),
            ))
            .unwrap()
    });
    assert_eq!(usage.borrowed_scaled_ray, scaled);

    let other = account(73);
    let contract_error = soroban_sdk::Error::from_contract_error;
    let auth_error = soroban_sdk::Error::from_type_and_code(
        xdr::ScErrorType::Auth,
        xdr::ScErrorCode::InvalidAction,
    );
    for (asset, amount, source, claimed_caller, expected, transferred) in [
        (
            &unlisted,
            1,
            &owner,
            &owner,
            contract_error(errors::ASSET_NOT_IN_SPOKE),
            false,
        ),
        (
            &debt,
            1,
            &owner,
            &owner,
            contract_error(errors::SPOKE_BORROW_CAP_REACHED),
            true,
        ),
        (
            &collateral,
            9_000 * UNIT,
            &owner,
            &owner,
            contract_error(errors::INSUFFICIENT_COLLATERAL),
            true,
        ),
        (&debt, 1, &other, &owner, auth_error, false),
        (
            &debt,
            1,
            &other,
            &other,
            contract_error(errors::NOT_AUTHORIZED),
            false,
        ),
    ] {
        let rejection = env_from_ledger_snapshot(after_success.clone());
        rejection.cost_estimate().disable_resource_limits();
        rejection.cost_estimate().budget().reset_unlimited();
        let controller = xdr::ScAddress::from(&controller)
            .try_into_val(&rejection)
            .unwrap();
        let asset: Address = xdr::ScAddress::from(asset)
            .try_into_val(&rejection)
            .unwrap();
        let caller = address(&rejection, claimed_caller);
        let before = ledger(&rejection);
        let cursor = event_cursor(&rejection);
        assert_eq!(
            borrow(
                &rejection,
                &controller,
                source,
                &caller,
                id,
                Vec::from_array(&rejection, [(hub_asset(asset.clone()), amount)]),
            ),
            Err(expected),
        );
        assert_eq!(
            discarded_transfer_return(&rejection, cursor, &asset),
            transferred,
            "unexpected transfer result for {expected:?}",
        );
        assert_eq!(ledger(&rejection), before);
        assert!(committed_events(&rejection, cursor).0.is_empty());
    }
}
