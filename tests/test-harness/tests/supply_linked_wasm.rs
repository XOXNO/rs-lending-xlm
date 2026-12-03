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

#[test]
fn supply_books_only_the_measured_token_receipt() {
    use test_harness::{eth_preset, usdc_preset};

    let mut fixture = LendingTest::new()
        .with_fee_on_transfer_market(usdc_preset(), 100)
        .with_market(eth_preset())
        .build();
    let pool = fixture.ctrl_client().get_pool_address();
    let asset = fixture.resolve_asset("USDC");
    let market = hub_asset(asset.clone());
    let before = pool_state(&fixture.env, &pool, &market);
    let balance_before = token::Client::new(&fixture.env, &asset).balance(&pool);
    let requested = 10_000_000;

    fixture.supply_raw(test_harness::ALICE, "USDC", requested);

    let received = token::Client::new(&fixture.env, &asset).balance(&pool) - balance_before;
    assert_eq!(received, requested - requested / 100);
    let after = pool_state(&fixture.env, &pool, &market);
    assert_eq!(after.cash - before.cash, received);
    let id = fixture.resolve_account_id(test_harness::ALICE);
    let (positions, _) = fixture.ctrl_client().get_account_positions(&id);
    let shares = positions.get(market).unwrap().scaled_amount;
    assert_eq!(
        (after.supplied - after.revenue) - (before.supplied - before.revenue),
        shares
    );
    assert_eq!(fixture.supply_balance_raw_for(id, "USDC"), received);
}

#[test]
fn existing_supply_uses_current_nft_owner_for_delegate_grants() {
    use test_harness::{ALICE, BOB};

    let mut fixture = LendingTest::new().standard_two_asset().build();
    fixture.supply(ALICE, "USDC", 1_000.0);
    let account_id = fixture.account_id(ALICE);
    let attributes = fixture.get_account_attributes(ALICE);
    fixture.enable_delegate(ALICE, "MANAGER", account_id);
    fixture.nft_transfer(ALICE, BOB, account_id);
    fixture.adopt_account(BOB, account_id, attributes.spoke_id, attributes.mode);

    assert_contract_error(
        fixture.try_supply_to_account("MANAGER", BOB, "ETH", 1.0),
        errors::NOT_AUTHORIZED,
    );
    let (positions, _) = fixture.ctrl_client().get_account_positions(&account_id);
    assert!(!positions.contains_key(hub_asset(fixture.resolve_asset("ETH"))));

    // The stale grant leaves the manager with the same top-up rights as a third party.
    assert_eq!(
        fixture.try_supply_to_account("MANAGER", BOB, "USDC", 1.0),
        Ok(account_id)
    );
    fixture.enable_delegate(BOB, "MANAGER", account_id);
    assert_eq!(
        fixture.try_supply_to_account("MANAGER", BOB, "ETH", 1.0),
        Ok(account_id)
    );
}

#[test]
#[ignore = "requires Controller, Pool and Position NFT deploy Wasm fixtures"]
fn supply_compiled_manager_reads_gate_new_markets() {
    use common::types::{ControllerKey, DelegateGrant, PositionManagerConfig};

    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    let cash = fixture.resolve_asset("USDC");
    let alternate = fixture.resolve_asset("ETH");
    let owner = account(72);
    let manager = account(73);
    seed_trustline(setup, &cash, &owner, 100);
    seed_trustline(setup, &alternate, &manager, 100);
    for (contract, filename) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
    ] {
        replace_executable(setup, contract, filename);
    }

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    env.cost_estimate().disable_resource_limits();
    let rebind = |addr: &Address| xdr::ScAddress::from(addr).try_into_val(&env).unwrap();
    let (controller, pool, cash, alternate): (Address, Address, Address, Address) = (
        rebind(&fixture.controller),
        rebind(&pool),
        rebind(&cash),
        rebind(&alternate),
    );
    let account_id = supply(
        &env,
        &controller,
        &pool,
        &owner,
        (0, HARNESS_SPOKE),
        &[(hub_asset(cash.clone()), 13)],
        &[(&cash, 13)],
    )
    .unwrap();
    let manager_address = address(&env, &manager);
    let manager_key = ControllerKey::PositionManager(manager_address.clone());
    let grant_key = ControllerKey::Delegates(account_id);
    let activate = |active| {
        env.as_contract(&controller, || {
            env.storage()
                .persistent()
                .set(&manager_key, &PositionManagerConfig { is_active: active });
        });
    };
    let attempt = |spoke| {
        supply(
            &env,
            &controller,
            &pool,
            &manager,
            (account_id, spoke),
            &[(hub_asset(alternate.clone()), 17)],
            &[(&alternate, 17)],
        )
    };
    let check_rejection = |spoke, expected| {
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        assert_eq!(attempt(spoke), Err(expected));
        assert_eq!(ledger(&env), before);
        assert!(committed_events(&env, cursor).0.is_empty());
    };
    let not_authorized = soroban_sdk::Error::from_contract_error(errors::NOT_AUTHORIZED);
    env.as_contract(&controller, || {
        env.storage().persistent().set(&grant_key, &1u32);
    });
    activate(false);
    check_rejection(HARNESS_SPOKE, not_authorized);
    activate(true);
    check_rejection(
        HARNESS_SPOKE + 1,
        soroban_sdk::Error::from_contract_error(errors::SPOKE_MISMATCH),
    );
    check_rejection(
        HARNESS_SPOKE,
        soroban_sdk::Error::from_type_and_code(
            xdr::ScErrorType::WasmVm,
            xdr::ScErrorCode::InvalidAction,
        ),
    );

    let grant = |granted_by| {
        env.as_contract(&controller, || {
            env.storage().persistent().set(
                &grant_key,
                &DelegateGrant {
                    granted_by,
                    delegates: Vec::from_array(&env, [manager_address.clone()]),
                },
            );
        });
    };
    grant(address(&env, &account(74)));
    check_rejection(HARNESS_SPOKE, not_authorized);
    grant(address(&env, &owner));
    assert_eq!(attempt(HARNESS_SPOKE), Ok(account_id));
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
    let mint_events = committed_events(&env, cursor);
    let before_observers = ledger(&env);
    let token_id = u32::try_from(id).unwrap();
    let owner_address = address(&env, &owner);
    assert_eq!(token_id, 1);
    assert_eq!(
        PositionNftClient::new(&env, &nft).owner_of(&token_id),
        owner_address
    );

    #[soroban_sdk::contracttype]
    enum NftKey {
        Owner(u32),
        Balance(Address),
    }
    let get_persistent = |contract: &Address, key: soroban_sdk::Val| {
        let key = xdr::LedgerKey::ContractData(xdr::LedgerKeyContractData {
            contract: xdr::ScAddress::from(contract),
            key: key.try_into_val(&env).unwrap(),
            durability: xdr::ContractDataDurability::Persistent,
        });
        let (entry, ttl) = before_observers.get(&key).unwrap();
        let xdr::LedgerEntryData::ContractData(data) = &entry.data else {
            panic!("expected persistent contract data");
        };
        (data.val.clone(), ttl.expect("persistent entry TTL"))
    };
    let (stored_owner, owner_ttl) = get_persistent(&nft, NftKey::Owner(token_id).into_val(&env));
    let (balance, balance_ttl) =
        get_persistent(&nft, NftKey::Balance(owner_address.clone()).into_val(&env));
    let (metadata, metadata_ttl) = get_persistent(
        &controller,
        common::types::ControllerKey::AccountMeta(id).into_val(&env),
    );
    let expected_metadata: soroban_sdk::Val = common::types::AccountMeta {
        spoke_id: HARNESS_SPOKE,
        mode: common::types::PositionMode::Normal,
    }
    .into_val(&env);
    assert_eq!(
        stored_owner,
        xdr::ScVal::Address(xdr::ScAddress::from(&owner_address))
    );
    assert_eq!(balance, xdr::ScVal::U32(1));
    assert_eq!(metadata, expected_metadata.try_into_val(&env).unwrap());
    let user_horizon = env.ledger().sequence() + common::constants::TTL_BUMP_USER;
    assert_eq!(
        (owner_ttl, balance_ttl, metadata_ttl),
        (user_horizon, user_horizon, user_horizon)
    );
    let xdr::ScAddress::Contract(nft_id) = xdr::ScAddress::from(&nft) else {
        panic!("expected Position NFT contract");
    };
    let (mint_index, mint_body) = mint_events.0.iter().enumerate().find_map(|(index, entry)| {
        let xdr::ContractEventBody::V0(body) = &entry.event.body;
        (entry.event.contract_id.as_ref() == Some(&nft_id)
            && matches!(body.topics.as_slice(), [xdr::ScVal::Symbol(action), xdr::ScVal::Address(recipient)]
                if action.0.to_string() == "mint" && recipient == &xdr::ScAddress::from(&owner_address)))
            .then_some((index, body))
    }).expect("NFT mint event");
    let xdr::ScVal::Map(Some(mint_payload)) = &mint_body.data else {
        panic!("expected mint payload map");
    };
    assert!(matches!(mint_payload.0.as_slice(), [xdr::ScMapEntry {
        key: xdr::ScVal::Symbol(field), val: xdr::ScVal::U32(minted),
    }] if field.0.to_string() == "token_id" && *minted == token_id));
    let pool_address = xdr::ScAddress::from(&pool);
    assert!(mint_events.0[mint_index + 1..].iter().any(|entry| {
        let xdr::ContractEventBody::V0(body) = &entry.event.body;
        entry.event.contract_id.clone().map(xdr::ScAddress::Contract) == Some(pool_address.clone())
            && matches!(body.topics.as_slice(), [xdr::ScVal::Symbol(category), xdr::ScVal::Symbol(action)]
                if category.0.to_string() == "market" && action.0.to_string() == "batch_state_update")
    }));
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
    let events = committed_events(&env, cursor);
    let before_observers = ledger(&env);
    assert_eq!(token.balance(&address(&env, &donor)), 93);
    assert_eq!(token.balance(&pool), pool_before + 57);
    let controller_client = ControllerClient::new(&env, &controller);
    let usage = controller_client.get_spoke_usage(&HARNESS_SPOKE, &market);
    let (positions, _) = controller_client.get_account_positions(&id);
    let row = positions.get(market.clone()).unwrap();
    let topped_up = row.scaled_amount;
    let controller_address = xdr::ScAddress::from(&controller);
    let pool_address = xdr::ScAddress::from(&pool);
    let batches: std::vec::Vec<_> = events
        .0
        .iter()
        .enumerate()
        .filter_map(|(index, item)| {
            let xdr::ContractEventBody::V0(body) = &item.event.body;
            let [xdr::ScVal::Symbol(category), xdr::ScVal::Symbol(action)] = body.topics.as_slice()
            else {
                return None;
            };
            (category.0.to_string() == "position" && action.0.to_string() == "batch_update")
                .then_some((index, &item.event, body))
        })
        .collect();
    let [(batch_index, event, batch)] = batches.as_slice() else {
        panic!("expected exactly one Controller position batch");
    };
    assert_eq!(
        event.contract_id.clone().map(xdr::ScAddress::Contract),
        Some(controller_address.clone())
    );
    let market_after_top_up = pool_state(&env, &pool, &market);
    let deposit: soroban_sdk::Val = (
        0u32,
        market.hub_id,
        cash.clone(),
        topped_up,
        market_after_top_up.supply_index,
        7i128,
        row.liquidation_threshold,
        row.liquidation_bonus,
        row.loan_to_value,
        row.liquidation_fees,
    )
        .into_val(&env);
    let expected: soroban_sdk::Val = (
        id,
        (address(&env, &owner), HARNESS_SPOKE, 0u32),
        Vec::from_array(&env, [deposit]),
        Vec::<soroban_sdk::Val>::new(&env),
    )
        .into_val(&env);
    assert_eq!(batch.data, expected.try_into_val(&env).unwrap());
    assert!(events.0[..*batch_index].iter().any(|item| {
        let xdr::ContractEventBody::V0(body) = &item.event.body;
        item.event.contract_id.clone().map(xdr::ScAddress::Contract) == Some(pool_address.clone())
            && matches!(body.topics.as_slice(),
                [xdr::ScVal::Symbol(category), xdr::ScVal::Symbol(action)]
                    if category.0.to_string() == "market" && action.0.to_string() == "batch_state_update")
    }));
    let position_key: soroban_sdk::Val =
        common::types::ControllerKey::SupplyPositions(id).into_val(&env);
    let position_key = xdr::LedgerKey::ContractData(xdr::LedgerKeyContractData {
        contract: controller_address,
        key: position_key.try_into_val(&env).unwrap(),
        durability: xdr::ContractDataDurability::Persistent,
    });
    let (entry, ttl) = before_observers.get(&position_key).unwrap();
    let xdr::LedgerEntryData::ContractData(stored) = &entry.data else {
        panic!("expected persisted Controller position map");
    };
    let returned: soroban_sdk::Val = positions.into_val(&env);
    assert_eq!(stored.val, returned.try_into_val(&env).unwrap());
    assert!(ttl.is_some());
    assert_eq!(usage.supplied_scaled_ray, topped_up);
    assert_eq!(usage.borrowed_scaled_ray, 0);
    assert_eq!(
        market_after_top_up.supplied
            - market_after_top_up.revenue
            - (booked.supplied - booked.revenue),
        topped_up - first_shares
    );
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
        let reverted_mint = rejection.host().get_events().unwrap().0.iter().skip(cursor).any(|entry| {
            let xdr::ContractEventBody::V0(body) = &entry.event.body;
            entry.failed_call && entry.event.contract_id.as_ref() == Some(&nft_id)
                && matches!(body.topics.first(), Some(xdr::ScVal::Symbol(action)) if action.0.to_string() == "mint")
        });
        assert_eq!(reverted_mint, position.0 == 0);
        assert_eq!(ledger(&rejection), before);
        assert!(committed_events(&rejection, cursor).0.is_empty());
    }

    let at_cap = env_from_ledger_snapshot(admission_baseline);
    at_cap.cost_estimate().disable_resource_limits();
    at_cap.cost_estimate().budget().reset_unlimited();
    let rebind_cap =
        |address: &Address| xdr::ScAddress::from(address).try_into_val(&at_cap).unwrap();
    let (cap_controller, cap_pool, cap_cash): (Address, Address, Address) = (
        rebind_cap(&controller),
        rebind_cap(&pool),
        rebind_cap(&cash),
    );
    let cap_market = hub_asset(cap_cash.clone());
    let pool_before_cap = pool_state(&at_cap, &cap_pool, &cap_market);
    assert_eq!(
        supply(
            &at_cap,
            &cap_controller,
            &cap_pool,
            &donor,
            (id, HARNESS_SPOKE),
            &[(cap_market.clone(), 1)],
            &[(&cap_cash, 1)],
        ),
        Ok(id),
    );
    let pool_at_cap = pool_state(&at_cap, &cap_pool, &cap_market);
    let usage_at_cap = ControllerClient::new(&at_cap, &cap_controller)
        .get_spoke_usage(&HARNESS_SPOKE, &cap_market);
    assert_eq!(pool_at_cap.cash - pool_before_cap.cash, 1);
    assert_eq!(
        usage_at_cap.supplied_scaled_ray - usage.supplied_scaled_ray,
        (pool_at_cap.supplied - pool_at_cap.revenue)
            - (pool_before_cap.supplied - pool_before_cap.revenue)
    );
    assert_eq!(usage_at_cap.borrowed_scaled_ray, usage.borrowed_scaled_ray);
    let before = ledger(&at_cap);
    let cursor = event_cursor(&at_cap);
    assert_contract_error(
        supply(
            &at_cap,
            &cap_controller,
            &cap_pool,
            &donor,
            (id, HARNESS_SPOKE),
            &[(cap_market, 1)],
            &[(&cap_cash, 1)],
        ),
        errors::SPOKE_SUPPLY_CAP_REACHED,
    );
    assert_eq!(ledger(&at_cap), before);
    assert!(committed_events(&at_cap, cursor).0.is_empty());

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

    // Both endpoints resolve the NFT owner before decoding position rows.
    // Give each rejected ID metadata so the call reaches owner resolution.
    use common::types::{AccountMeta, ControllerKey, PositionMode};
    let unminted = id + 101;
    let unmintable = (1u64 << 32) + id;
    env.as_contract(&controller, || {
        let persistent = env.storage().persistent();
        for id in [unminted, unmintable] {
            persistent.set(
                &ControllerKey::AccountMeta(id),
                &AccountMeta {
                    spoke_id: HARNESS_SPOKE,
                    mode: PositionMode::Normal,
                },
            );
            persistent.set(&ControllerKey::SupplyPositions(id), &7u32);
            persistent.set(&ControllerKey::BorrowPositions(id), &7u32);
        }
    });
    env.as_contract(&nft, || {
        env.storage()
            .persistent()
            .set(&NftKey::Owner(u32::try_from(id).unwrap()), &7u32);
    });
    let before = ledger(&env);
    let cursor = event_cursor(&env);
    let payment = (hub_asset(cash), 1i128);
    for id in [unminted, unmintable, id] {
        assert_contract_error(
            supply(
                &env,
                &controller,
                &pool,
                &donor,
                (id, HARNESS_SPOKE),
                std::slice::from_ref(&payment),
                &[],
            ),
            errors::ACCOUNT_NOT_FOUND,
        );
        assert_eq!(ledger(&env), before);
        assert!(committed_events(&env, cursor).0.is_empty());
    }
    let repayment = Vec::from_array(&env, [payment]);
    let caller = address(&env, &donor);
    for (account_id, error) in [
        (id + 100, errors::ACCOUNT_NOT_IN_MARKET),
        (unminted, errors::ACCOUNT_NOT_FOUND),
        (unmintable, errors::ACCOUNT_NOT_FOUND),
        (id, errors::ACCOUNT_NOT_FOUND),
    ] {
        let invocation: xdr::SorobanAuthorizedInvocation = (&MockAuthInvoke {
            contract: &controller,
            fn_name: "repay",
            args: (caller.clone(), account_id, repayment.clone()).into_val(&env),
            sub_invokes: &[],
        })
            .into();
        assert_eq!(
            invoke_source_account(&env, &donor, invocation),
            Err(soroban_sdk::Error::from_contract_error(error)),
        );
        assert_eq!(ledger(&env), before);
        assert!(committed_events(&env, cursor).0.is_empty());
    }
}

#[test]
#[ignore = "requires Controller, Pool and Position NFT deploy Wasm fixtures"]
fn supply_two_markets_after_isolation_reads() {
    check_two_market_supply(false);
}

#[test]
#[ignore = "requires Controller, Pool and Position NFT deploy Wasm fixtures"]
fn supply_two_existing_markets_after_isolation_reads() {
    check_two_market_supply(true);
}

fn check_two_market_supply(existing_account: bool) {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    let source = account(72);
    let cash = fixture.resolve_asset("USDC");
    let alternate = fixture.resolve_asset("ETH");
    for asset in [&cash, &alternate] {
        seed_trustline(setup, asset, &source, 100);
    }
    for (contract, filename) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
    ] {
        replace_executable(setup, contract, filename);
    }

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    env.cost_estimate().disable_resource_limits();
    let rebind = |addr: &Address| xdr::ScAddress::from(addr).try_into_val(&env).unwrap();
    let (controller, pool, cash, alternate): (Address, Address, Address, Address) = (
        rebind(&fixture.controller),
        rebind(&pool),
        rebind(&cash),
        rebind(&alternate),
    );
    let deposits = [
        (hub_asset(cash.clone()), 13),
        (hub_asset(alternate.clone()), 17),
    ];
    let client = ControllerClient::new(&env, &controller);
    let transfers = [(&cash, 13), (&alternate, 17)];
    let account_id = if existing_account {
        supply(
            &env,
            &controller,
            &pool,
            &source,
            (0, HARNESS_SPOKE),
            &deposits,
            &transfers,
        )
        .unwrap()
    } else {
        0
    };
    let old_positions = (account_id != 0).then(|| client.get_account_positions(&account_id).0);
    let before = deposits
        .each_ref()
        .map(|(market, _)| pool_state(&env, &pool, market));
    let usage_before = deposits
        .each_ref()
        .map(|(market, _)| client.get_spoke_usage(&HARNESS_SPOKE, market));
    let id = supply(
        &env,
        &controller,
        &pool,
        &source,
        (account_id, HARNESS_SPOKE),
        &deposits,
        &transfers,
    )
    .unwrap();
    assert_eq!(id, 1);
    let (positions, _) = client.get_account_positions(&id);
    assert_eq!(positions.len(), 2);
    for (((market, amount), starting), prior_usage) in
        deposits.into_iter().zip(before).zip(usage_before)
    {
        let state = pool_state(&env, &pool, &market);
        let previous = old_positions
            .as_ref()
            .and_then(|rows| rows.get(market.clone()))
            .map_or(0, |row| row.scaled_amount);
        let minted = positions.get(market.clone()).unwrap().scaled_amount - previous;
        assert_eq!(state.cash - starting.cash, amount);
        assert!(minted > 0);
        assert_eq!(state.supplied - starting.supplied, minted);
        let usage = client.get_spoke_usage(&HARNESS_SPOKE, &market);
        assert_eq!(
            usage.supplied_scaled_ray - prior_usage.supplied_scaled_ray,
            minted
        );
        assert_eq!(usage.borrowed_scaled_ray, prior_usage.borrowed_scaled_ray);
    }
}

#[test]
#[ignore = "requires Controller, Pool and Position NFT deploy Wasm fixtures"]
fn supply_low_decimal_isolation_rolls_back_the_new_account() {
    use test_harness::{eth_preset, usdc_preset, AssetConfigPreset, MarketPreset};

    let standard = eth_preset();
    let fixture = LendingTest::new()
        .with_market(usdc_preset())
        .with_market(MarketPreset {
            name: "LOW",
            decimals: 0,
            initial_liquidity: 0.0,
            config: AssetConfigPreset {
                is_borrowable: false,
                is_flashloanable: false,
                flashloan_fee: 0,
                liquidation_fees: 0,
                ..standard.config
            },
            ..standard
        })
        .build();
    let setup = &fixture.env;
    let pool = fixture.ctrl_client().get_pool_address();
    let source = account(72);
    let cash = fixture.resolve_asset("USDC");
    let low = fixture.resolve_asset("LOW");
    seed_trustline(setup, &cash, &source, 100);
    for (contract, filename) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
    ] {
        replace_executable(setup, contract, filename);
    }

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    env.cost_estimate().disable_resource_limits();
    let rebind = |addr: &Address| xdr::ScAddress::from(addr).try_into_val(&env).unwrap();
    let (controller, pool, cash, low): (Address, Address, Address, Address) = (
        rebind(&fixture.controller),
        rebind(&pool),
        rebind(&cash),
        rebind(&low),
    );
    let before = ledger(&env);
    let cursor = event_cursor(&env);
    assert_contract_error(
        supply(
            &env,
            &controller,
            &pool,
            &source,
            (0, HARNESS_SPOKE),
            &[(hub_asset(cash.clone()), 13), (hub_asset(low), 17)],
            &[],
        ),
        errors::POSITION_LIMIT_EXCEEDED,
    );
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());

    let retry = env_from_ledger_snapshot(env.to_ledger_snapshot());
    retry.cost_estimate().disable_resource_limits();
    let rebind = |addr: &Address| xdr::ScAddress::from(addr).try_into_val(&retry).unwrap();
    let cash: Address = rebind(&cash);
    assert_eq!(
        supply(
            &retry,
            &rebind(&controller),
            &rebind(&pool),
            &source,
            (0, HARNESS_SPOKE),
            &[(hub_asset(cash.clone()), 13)],
            &[(&cash, 13)],
        ),
        Ok(1)
    );
}

#[test]
#[ignore = "requires the deploy Wasm fixtures"]
fn supply_gates_liquidation_refresh_on_post_deposit_health() {
    use common::{oracle::providers::reflector::ReflectorAsset, types::OracleReadMode};
    use soroban_sdk::{testutils::Ledger, Symbol};
    use test_harness::{
        oracle::{reflector_single_spot_config, set_reflector_read_mode},
        DEFAULT_TOLERANCE,
    };

    const UNIT: i128 = 10_000_000;
    let fixture = LendingTest::new().standard_two_asset_dust_disabled();
    let setup = &fixture.env;
    let source = account(74);
    let payer = address(setup, &source);
    let pool = fixture.ctrl_client().get_pool_address();
    let cash = fixture.resolve_asset("USDC");
    let debt = fixture.resolve_asset("ETH");
    let market = hub_asset(cash.clone());
    seed_trustline(setup, &cash, &source, (22_000 * UNIT).try_into().unwrap());
    seed_trustline(setup, &debt, &source, 0);
    let oracle_wasm = deploy_wasm("mock_oracle.wasm");
    let feed = setup.register(oracle_wasm.as_slice(), ());
    for (asset, name) in [(&cash, "USDC"), (&debt, "ETH")] {
        let price = fixture.resolve_market(name).price_wad;
        setup.invoke_contract::<()>(
            &feed,
            &Symbol::new(setup, "set_price_at"),
            (
                ReflectorAsset::Stellar(asset.clone()),
                price,
                setup.ledger().timestamp(),
            )
                .into_val(setup),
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
    let ctrl = fixture.ctrl_client();
    let id = ctrl.supply(
        &payer,
        &0,
        &HARNESS_SPOKE,
        &Vec::from_array(setup, [(market.clone(), 10_000 * UNIT)]),
    );
    ctrl.borrow(
        &payer,
        &id,
        &Vec::from_array(setup, [(hub_asset(debt.clone()), UNIT)]),
        &None,
    );
    let (positions, _) = ctrl.get_account_positions(&id);
    let original = positions.get(market).unwrap();
    fixture.edit_asset_config("USDC", |config| {
        config.loan_to_value = 800;
        config.liquidation_threshold = 1_000;
    });
    for (contract, filename) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, filename);
    }

    let snapshot = setup.to_ledger_snapshot();
    let open = |snapshot| {
        let env = env_from_ledger_snapshot(snapshot);
        env.cost_estimate().disable_resource_limits();
        env.cost_estimate().budget().reset_unlimited();
        let rebind = |address: &Address| xdr::ScAddress::from(address).try_into_val(&env).unwrap();
        let controller = rebind(&fixture.controller);
        let pool = rebind(&pool);
        let cash = rebind(&cash);
        (env, controller, pool, cash)
    };

    let (stale, controller, pool, cash) = open(snapshot.clone());
    stale
        .ledger()
        .set_timestamp(stale.ledger().timestamp() + 5_000);
    let before = ledger(&stale);
    let cursor = event_cursor(&stale);
    assert_contract_error(
        supply(
            &stale,
            &controller,
            &pool,
            &source,
            (id, HARNESS_SPOKE),
            &[(hub_asset(cash.clone()), UNIT)],
            &[(&cash, UNIT)],
        ),
        errors::PRICE_FEED_STALE,
    );
    let pool_id = xdr::ScAddress::from(&pool);
    assert!(stale.host().get_events().unwrap().0.iter().skip(cursor).any(|event| {
        let xdr::ContractEventBody::V0(body) = &event.event.body;
        event.failed_call
            && event.event.contract_id.clone().map(xdr::ScAddress::Contract) == Some(pool_id.clone())
            && matches!(body.topics.as_slice(), [xdr::ScVal::Symbol(category), xdr::ScVal::Symbol(action)]
                if category.0.to_string() == "market" && action.0.to_string() == "batch_state_update")
    }));
    assert_eq!(ledger(&stale), before);
    assert!(committed_events(&stale, cursor).0.is_empty());

    let (env, controller, pool, cash) = open(snapshot);
    env.ledger().set_timestamp(env.ledger().timestamp() + 120);
    let debt: Address = xdr::ScAddress::from(&debt).try_into_val(&env).unwrap();
    let debt_market = hub_asset(debt);
    let debt_before = pool_state(&env, &pool, &debt_market);
    let pool_client = pool::LiquidityPoolClient::new(&env, &pool);
    let sync = pool_client.get_sync_data(&debt_market);
    let simulated = common::rates::simulate_update_indexes(
        &env,
        env.ledger().timestamp() * common::constants::MS_PER_SECOND,
        &sync,
    );
    let before_indexes = ledger(&env);
    let indexes = pool_client.get_bulk_indexes(&Vec::from_array(&env, [debt_market.clone()]));
    assert_eq!(indexes.len(), 1);
    let index = indexes.get_unchecked(0);
    assert_eq!(index, common::types::MarketIndexRaw::from(&simulated));
    assert!(index.borrow_index > debt_before.borrow_index);
    assert_eq!(
        ledger(&env),
        before_indexes,
        "already-live TTLs and ledger values"
    );
    let market = hub_asset(cash.clone());
    let ctrl = ControllerClient::new(&env, &controller);
    let mut previous = original.scaled_amount;
    // At a 10% threshold, these deposits give hypothetical health of 0.55 and 1.10.
    for (amount, threshold) in [
        (1_000 * UNIT, original.liquidation_threshold),
        (11_000 * UNIT, 1_000),
    ] {
        let before = pool_state(&env, &pool, &market);
        assert_eq!(
            supply(
                &env,
                &controller,
                &pool,
                &source,
                (id, HARNESS_SPOKE),
                &[(market.clone(), amount)],
                &[(&cash, amount)],
            ),
            Ok(id)
        );
        let (positions, _) = ctrl.get_account_positions(&id);
        let row = positions.get(market.clone()).unwrap();
        let after = pool_state(&env, &pool, &market);
        let encode_state = |state: common::types::PoolStateRaw| -> xdr::ScVal {
            let value: soroban_sdk::Val = state.into_val(&env);
            value.try_into_val(&env).unwrap()
        };
        assert_eq!(
            encode_state(pool_state(&env, &pool, &debt_market)),
            encode_state(debt_before.clone())
        );
        assert_eq!(row.liquidation_threshold, threshold);
        assert_eq!(row.loan_to_value, 800);
        assert_eq!(after.cash - before.cash, amount);
        assert_eq!(
            after.last_timestamp,
            env.ledger().timestamp() * common::constants::MS_PER_SECOND
        );
        assert_eq!(
            row.scaled_amount - previous,
            (after.supplied - after.revenue) - (before.supplied - before.revenue)
        );
        previous = row.scaled_amount;
    }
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
    env.host().enable_debug().unwrap();
    let calls = |cursor: usize| {
        env.host().get_events().unwrap().0.into_iter().skip(cursor).filter_map(|entry| {
            let xdr::ContractEventBody::V0(body) = &entry.event.body;
            match body.topics.as_slice() {
                [xdr::ScVal::Symbol(label), xdr::ScVal::Bytes(target), xdr::ScVal::Symbol(function)]
                    if label.0.to_string() == "fn_call" =>
                    Some((target.0.to_vec(), function.0.to_string())),
                _ => None,
            }
        }).collect::<std::vec::Vec<_>>()
    };
    let contract_id = |address: &Address| {
        let xdr::ScAddress::Contract(id) = xdr::ScAddress::from(address) else {
            panic!("expected contract address");
        };
        id.0 .0.to_vec()
    };
    let rebind = |a: &Address| xdr::ScAddress::from(a).try_into_val(&env).unwrap();
    let (controller, pool, fresh_leg, feed): (Address, Address, Address, Address) = (
        rebind(&fixture.controller),
        rebind(&pool),
        rebind(&fresh_leg),
        rebind(&feed),
    );
    let payments = [(hub_asset(fresh_leg.clone()), 10_000)];
    let grants = [(&fresh_leg, 10_000)];
    // The newest observation is within the 900-second limit, but the
    // oldest of the three 300-second samples is 901 seconds old.
    let now = observed_at + 301;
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
    let price_call = (
        contract_id(&rebind(&fixture.price_aggregator)),
        "prices".to_string(),
    );
    let transfer_call = (contract_id(&fresh_leg), "transfer".to_string());
    let pool_call = (contract_id(&pool), "supply".to_string());
    let rejected_calls = calls(cursor);
    assert!(rejected_calls.contains(&price_call));
    assert!(!rejected_calls.contains(&transfer_call));
    assert!(!rejected_calls.contains(&pool_call));
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());

    let cursor = event_cursor(&env);
    set_price(&env, &feed, &fresh_leg, now);
    capture_outcome(&env, "price-refreshed", cursor);
    let key = common::types::PriceKey::Token(fresh_leg.clone());
    let quote =
        price_aggregator::PriceAggregatorClient::new(&env, &rebind(&fixture.price_aggregator))
            .prices(&Vec::from_array(&env, [key.clone()]))
            .get(key)
            .unwrap();
    assert_eq!(quote.price_wad, price);
    assert_eq!(quote.timestamp, now - 600);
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
    let accepted_calls = calls(cursor);
    let reached = |call| {
        accepted_calls
            .iter()
            .position(|observed| observed == call)
            .unwrap()
    };
    assert!(reached(&price_call) < reached(&transfer_call));
    assert!(reached(&transfer_call) < reached(&pool_call));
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

#[test]
#[ignore = "requires the Controller deploy Wasm fixture"]
fn supply_compiled_malformed_session_flags_trap_and_rollback() {
    for (flag, temporary) in [("Paused", false), ("FlashLoanOngoing", true)] {
        let fixture = LendingTest::new().standard_two_asset().build();
        let setup = &fixture.env;
        setup.as_contract(&fixture.controller, || {
            let key = soroban_sdk::vec![setup, soroban_sdk::Symbol::new(setup, flag)];
            if temporary {
                setup.storage().temporary().set(&key, &1u32);
            } else {
                setup.storage().instance().set(&key, &1u32);
            }
        });
        replace_executable(setup, &fixture.controller, "controller.wasm");

        let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
        let controller = xdr::ScAddress::from(&fixture.controller)
            .try_into_val(&env)
            .unwrap();
        let source = account(72);
        let caller_id = if temporary {
            source.clone()
        } else {
            account(73)
        };
        let caller = address(&env, &caller_id);
        let payments = Vec::<(HubAssetKey, i128)>::new(&env);
        let root = (&MockAuthInvoke {
            contract: &controller,
            fn_name: "supply",
            args: (caller, 0u64, HARNESS_SPOKE, payments).into_val(&env),
            sub_invokes: &[],
        })
            .into();
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        assert_eq!(
            invoke_source_account(&env, &source, root),
            Err(soroban_sdk::Error::from_type_and_code(
                xdr::ScErrorType::WasmVm,
                xdr::ScErrorCode::InvalidAction,
            )),
            "{flag} must trap before the empty payment check"
        );
        assert_eq!(ledger(&env), before);
        assert!(committed_events(&env, cursor).0.is_empty());
    }
}

#[test]
#[ignore = "requires the Controller deploy Wasm fixture"]
fn supply_compiled_malformed_account_metadata_traps_and_rolls_back() {
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let account_id = 1u64;
    setup.as_contract(&fixture.controller, || {
        setup
            .storage()
            .persistent()
            .set(&common::types::ControllerKey::AccountMeta(account_id), &1u32);
    });
    replace_executable(setup, &fixture.controller, "controller.wasm");

    let env = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    let rebind = |addr: &Address| xdr::ScAddress::from(addr).try_into_val(&env).unwrap();
    let controller = rebind(&fixture.controller);
    let pool = rebind(&fixture.ctrl_client().get_pool_address());
    let asset = rebind(&fixture.resolve_asset("USDC"));
    let before = ledger(&env);
    let cursor = event_cursor(&env);
    assert_eq!(
        supply(
            &env,
            &controller,
            &pool,
            &account(72),
            (account_id, HARNESS_SPOKE),
            &[(hub_asset(asset), 1)],
            &[],
        ),
        Err(soroban_sdk::Error::from_type_and_code(
            xdr::ScErrorType::WasmVm,
            xdr::ScErrorCode::InvalidAction,
        )),
    );
    assert_eq!(ledger(&env), before);
    assert!(committed_events(&env, cursor).0.is_empty());
}
