use std::{collections::BTreeMap, path::PathBuf, rc::Rc};

use common::types::{HubAssetKey, PoolKey, PoolStateRaw};
use controller::ControllerClient;
use position_nft::PositionNftClient;
use soroban_sdk::{
    testutils::MockAuthInvoke, token, xdr, Address, Bytes, ContractExecutable, Env, IntoVal,
    TryIntoVal, Vec,
};
use test_harness::{
    assert_contract_error, env_from_ledger_snapshot, errors, hub_asset, map_try_ok_value,
    LendingTest, HARNESS_SPOKE,
};

fn deploy_wasm(name: &str) -> std::vec::Vec<u8> {
    let directory = std::env::var_os("LENDING_PROOF_WASM_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| {
            PathBuf::from(env!("CARGO_MANIFEST_DIR")).join("../../artifacts/wasm/deploy")
        });
    let path = directory.join(name);
    std::fs::read(&path).unwrap_or_else(|error| panic!("{}: {error}", path.display()))
}

fn replace_executable(env: &Env, address: &Address, name: &str) {
    let bytes = deploy_wasm(name);
    let hash = env
        .deployer()
        .upload_contract_wasm(Bytes::from_slice(env, &bytes));
    env.as_contract(address, || {
        env.deployer()
            .update_current_contract(ContractExecutable::Wasm(hash));
    });
}

fn account(id: u8) -> xdr::AccountId {
    xdr::AccountId(xdr::PublicKey::PublicKeyTypeEd25519(xdr::Uint256([id; 32])))
}

fn address(env: &Env, id: &xdr::AccountId) -> Address {
    xdr::ScAddress::Account(id.clone())
        .try_into_val(env)
        .unwrap()
}

fn seed_trustline(env: &Env, token: &Address, account: &xdr::AccountId, balance: i64) {
    let name = token::Client::new(env, token).name().to_string();
    let (code, issuer) = name.split_once(':').unwrap();
    let xdr::ScAddress::Account(issuer) = xdr::ScAddress::from(&Address::from_str(env, issuer))
    else {
        panic!("expected a classic asset issuer");
    };
    let mut asset_code = [0; 4];
    asset_code[..code.len()].copy_from_slice(code.as_bytes());
    let asset = xdr::TrustLineAsset::CreditAlphanum4(xdr::AlphaNum4 {
        asset_code: xdr::AssetCode4(asset_code),
        issuer,
    });
    let key = xdr::LedgerKey::Trustline(xdr::LedgerKeyTrustLine {
        account_id: account.clone(),
        asset: asset.clone(),
    });
    let entry = xdr::LedgerEntry {
        last_modified_ledger_seq: 0,
        data: xdr::LedgerEntryData::Trustline(xdr::TrustLineEntry {
            account_id: account.clone(),
            asset,
            balance,
            limit: i64::MAX,
            flags: 1,
            ext: xdr::TrustLineEntryExt::V0,
        }),
        ext: xdr::LedgerEntryExt::V0,
    };
    env.host()
        .add_ledger_entry(&Rc::new(key), &Rc::new(entry), None)
        .unwrap();
}

fn pool_state(env: &Env, pool: &Address, market: &HubAssetKey) -> PoolStateRaw {
    env.as_contract(pool, || {
        env.storage()
            .persistent()
            .get(&PoolKey::State(market.clone()))
            .unwrap()
    })
}

fn ledger(env: &Env) -> BTreeMap<xdr::LedgerKey, (xdr::LedgerEntry, Option<u32>)> {
    env.to_ledger_snapshot()
        .ledger_entries
        .into_iter()
        .map(|(key, (value, expiry))| (*key, (*value, expiry)))
        .collect()
}

fn supply(
    env: &Env,
    controller: &Address,
    pool: &Address,
    source: &xdr::AccountId,
    account_id: u64,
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
    env.host().set_source_account(source.clone()).unwrap();
    env.set_auths(&[xdr::SorobanAuthorizationEntry {
        credentials: xdr::SorobanCredentials::SourceAccount,
        root_invocation: (&MockAuthInvoke {
            contract: controller,
            fn_name: "supply",
            args: (payer, account_id, HARNESS_SPOKE, payments.clone()).into_val(env),
            sub_invokes: &transfers,
        })
            .into(),
    }]);
    map_try_ok_value(ControllerClient::new(env, controller).try_supply(
        &address(env, source),
        &account_id,
        &HARNESS_SPOKE,
        &payments,
    ))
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

    let snapshot = setup.to_ledger_snapshot();
    if let Some(path) = std::env::var_os("LENDING_SUPPLY_SNAPSHOT") {
        snapshot.write_file(path).unwrap();
    }
    let env = env_from_ledger_snapshot(snapshot);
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

    let id = supply(
        &env,
        &controller,
        &pool,
        &owner,
        0,
        &[(market.clone(), 20), (market.clone(), 30)],
        &[(&cash, 50)],
    )
    .unwrap();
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
        supply(
            &env,
            &controller,
            &pool,
            &donor,
            id,
            &[(market.clone(), 7)],
            &[(&cash, 7)]
        ),
        Ok(id),
    );
    assert_eq!(token.balance(&address(&env, &donor)), 93);
    assert_eq!(token.balance(&pool), pool_before + 57);

    for (payments, expected) in [
        (
            vec![(hub_asset(alternate.clone()), 1)],
            errors::NOT_AUTHORIZED,
        ),
        (
            vec![(market.clone(), i128::MAX), (market.clone(), 1)],
            errors::MATH_OVERFLOW,
        ),
    ] {
        let before = ledger(&env);
        assert_contract_error(
            supply(&env, &controller, &pool, &donor, id, &payments, &[]),
            expected,
        );
        assert_eq!(ledger(&env), before);
    }

    // New account creation and the first transfer happen before this unfunded second leg.
    let before = ledger(&env);
    let bad_batch = [(market, 1), (hub_asset(alternate.clone()), 1)];
    const SAC_TRUSTLINE_MISSING: u32 = 13;
    assert_contract_error(
        supply(
            &env,
            &controller,
            &pool,
            &donor,
            0,
            &bad_batch,
            &[(&cash, 1), (&alternate, 1)],
        ),
        SAC_TRUSTLINE_MISSING,
    );
    assert_eq!(ledger(&env), before);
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
    assert_contract_error(
        supply(&env, &controller, &pool, &source, id, &payments, &grants),
        errors::PRICE_FEED_STALE,
    );
    assert_eq!(ledger(&env), before);

    set_price(&env, &feed, &fresh_leg, now);
    let before = pool_state(&env, &pool, &payments[0].0);
    assert_eq!(
        supply(&env, &controller, &pool, &source, id, &payments, &grants),
        Ok(id),
    );
    let (positions, debts) = ControllerClient::new(&env, &controller).get_account_positions(&id);
    assert!(positions.get(payments[0].0.clone()).unwrap().scaled_amount > 0);
    assert_eq!(debts.len(), 1);
    assert_eq!(
        pool_state(&env, &pool, &payments[0].0).cash - before.cash,
        10_000
    );
}
