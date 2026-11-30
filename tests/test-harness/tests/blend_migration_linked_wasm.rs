use std::path::PathBuf;

use common::{oracle::providers::reflector::ReflectorAsset, types::OracleReadMode};
use controller::{constants::BLEND_WITHDRAW_ALL_AMOUNT, ControllerClient};
use position_nft::PositionNftClient;
use soroban_sdk::{
    contracttype, testutils::MockAuthInvoke, token, xdr, Address, Env, IntoVal, Map,
    String as ScString, Symbol, TryIntoVal, Vec,
};
use test_harness::{
    env_from_ledger_snapshot, errors, hub_asset,
    oracle::{reflector_single_spot_config, set_reflector_read_mode},
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, pool_state, replace_executable, seed_trustline,
    },
    LendingTest, DEFAULT_TOLERANCE, HARNESS_HUB, HARNESS_SPOKE,
};

const UNIT: i128 = 10_000_000;
const RAY: i128 = 10i128.pow(27);
const COLLATERAL: i128 = 2_000 * UNIT;
const CONTROLLER_RESERVE: i128 = 77;

#[contracttype]
#[derive(Clone)]
struct ReserveConfig {
    c_factor: u32,
    decimals: u32,
    enabled: bool,
    index: u32,
    l_factor: u32,
    max_util: u32,
    r_base: u32,
    r_one: u32,
    r_three: u32,
    r_two: u32,
    reactivity: u32,
    supply_cap: i128,
    util: u32,
}

#[contracttype]
#[derive(Clone)]
struct Request {
    address: Address,
    amount: i128,
    request_type: u32,
}

#[contracttype]
#[derive(Clone)]
struct Positions {
    collateral: Map<u32, i128>,
    liabilities: Map<u32, i128>,
    supply: Map<u32, i128>,
}

fn position(env: &Env, blend: &Address, owner: &Address) -> Positions {
    env.invoke_contract(
        blend,
        &Symbol::new(env, "get_positions"),
        (owner,).into_val(env),
    )
}

fn reverted_blend_sweep(env: &Env, cursor: usize, blend: &Address) -> bool {
    let xdr::ScAddress::Contract(blend_id) = xdr::ScAddress::from(blend) else {
        panic!("expected Blend pool contract");
    };
    let symbol = |name: &str| xdr::ScVal::Symbol(xdr::ScSymbol(name.try_into().unwrap()));
    let returned = [symbol("fn_return"), symbol("submit")];
    env.host().get_events().unwrap().0[cursor..]
        .iter()
        .any(|entry| {
            let xdr::ContractEventBody::V0(body) = &entry.event.body;
            entry.failed_call
                && entry.event.type_ == xdr::ContractEventType::Diagnostic
                && entry.event.contract_id.as_ref() == Some(&blend_id)
                && body.topics.as_slice() == returned
        })
}

#[test]
#[ignore = "requires the pinned supplying and Blend Wasm fixtures"]
fn blend_migration_compiled_sweeps_collateral_and_restores_late_rejection() {
    let output = PathBuf::from(
        std::env::var_os("LENDING_BLEND_MIGRATION_SNAPSHOT_DIR").expect("replay output directory"),
    );
    let fixture = LendingTest::new().standard_two_asset().build();
    let setup = &fixture.env;
    let usdc = fixture.resolve_asset("USDC");
    let market = hub_asset(usdc.clone());
    let ctrl = fixture.ctrl_client();
    let pool = ctrl.get_pool_address();
    let admin = fixture.admin.clone();

    let backstop = setup.register(deploy_wasm("mock_blend_backstop.wasm").as_slice(), ());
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

    let blend = setup.register(
        deploy_wasm("blend_pool.wasm").as_slice(),
        (
            admin,
            ScString::from_str(setup, "migration replay"),
            oracle,
            5_000_000u32,
            6u32,
            0i128,
            backstop.clone(),
            backstop,
        ),
    );
    let reserve = ReserveConfig {
        c_factor: 9_800_000,
        decimals: 7,
        enabled: true,
        index: 0,
        l_factor: 9_800_000,
        max_util: 9_800_000,
        r_base: 50_000,
        r_one: 500_000,
        r_three: 10_000_000,
        r_two: 1_000_000,
        reactivity: 1_000,
        supply_cap: i128::MAX,
        util: 9_000_000,
    };
    setup.invoke_contract::<()>(
        &blend,
        &Symbol::new(setup, "queue_set_reserve"),
        (usdc.clone(), reserve).into_val(setup),
    );
    let index = setup.invoke_contract::<u32>(
        &blend,
        &Symbol::new(setup, "set_reserve"),
        (usdc.clone(),).into_val(setup),
    );
    assert_eq!(index, 0);
    setup.invoke_contract::<()>(
        &blend,
        &Symbol::new(setup, "set_status"),
        (0u32,).into_val(setup),
    );
    ctrl.approve_blend_pool(&blend);
    let listing = ctrl.get_spoke_asset(&HARNESS_SPOKE, &market);
    fixture.edit_asset_in_spoke_caps(
        "USDC",
        HARNESS_SPOKE,
        true,
        true,
        listing.loan_to_value,
        listing.liquidation_threshold,
        listing.liquidation_bonus,
        COLLATERAL,
        listing.borrow_cap,
    );
    fixture
        .resolve_market("USDC")
        .token_admin
        .mint(&fixture.controller, &CONTROLLER_RESERVE);

    for (source, amount) in [(account(72), COLLATERAL), (account(73), COLLATERAL + UNIT)] {
        let owner = address(setup, &source);
        seed_trustline(setup, &usdc, &source, amount.try_into().unwrap());
        let requests = Vec::from_array(
            setup,
            [Request {
                address: usdc.clone(),
                amount,
                request_type: 2,
            }],
        );
        let opened = setup.invoke_contract::<Positions>(
            &blend,
            &Symbol::new(setup, "submit"),
            (owner.clone(), owner.clone(), owner, requests).into_val(setup),
        );
        assert_eq!(opened.collateral.get(0), Some(amount));
        assert!(opened.liabilities.is_empty() && opened.supply.is_empty());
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
    initial
        .write_file(output.join("blend-migration-initial.json"))
        .unwrap();

    for (stage, source, with_collateral, error) in [
        ("blend-migration-created", account(72), true, None),
        (
            "blend-migration-empty",
            account(72),
            false,
            Some(errors::INVALID_PAYMENTS),
        ),
        (
            "blend-migration-cap",
            account(73),
            true,
            Some(errors::SPOKE_SUPPLY_CAP_REACHED),
        ),
    ] {
        let env = env_from_ledger_snapshot(initial.clone());
        env.cost_estimate().disable_resource_limits();
        env.cost_estimate().budget().reset_unlimited();
        let rebind = |value: &Address| -> Address {
            xdr::ScAddress::from(value).try_into_val(&env).unwrap()
        };
        let (controller, pool, blend, usdc, nft) = (
            rebind(&fixture.controller),
            rebind(&pool),
            rebind(&blend),
            rebind(&usdc),
            rebind(&fixture.position_nft),
        );
        let owner = address(&env, &source);
        let token = token::Client::new(&env, &usdc);
        let market = hub_asset(usdc.clone());
        let ctrl = ControllerClient::new(&env, &controller);
        let before_pool = pool_state(&env, &pool, &market);
        let before_spoke = ctrl.get_spoke_usage(&HARNESS_SPOKE, &market);
        let blend_balance = token.balance(&blend);
        let pool_balance = token.balance(&pool);
        assert_eq!(token.balance(&owner), 0);
        let mut collateral = Vec::new(&env);
        let mut children = std::vec::Vec::new();
        if with_collateral {
            collateral.push_back(usdc.clone());
            children.push(MockAuthInvoke {
                contract: &blend,
                fn_name: "submit",
                args: (
                    owner.clone(),
                    controller.clone(),
                    controller.clone(),
                    Vec::from_array(
                        &env,
                        [Request {
                            address: usdc.clone(),
                            amount: BLEND_WITHDRAW_ALL_AMOUNT,
                            request_type: 3,
                        }],
                    ),
                )
                    .into_val(&env),
                sub_invokes: &[],
            });
        }
        let root = MockAuthInvoke {
            contract: &controller,
            fn_name: "migrate_from_blend",
            args: (
                owner.clone(),
                0u64,
                HARNESS_SPOKE,
                HARNESS_HUB,
                blend.clone(),
                collateral,
                Vec::<Address>::new(&env),
                Vec::<(Address, i128)>::new(&env),
            )
                .into_val(&env),
            sub_invokes: &children,
        }
        .into();
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let outcome = invoke_source_account(&env, &source, root);
        capture_outcome(&env, &output, stage, cursor);

        if let Some(code) = error {
            assert_eq!(
                outcome,
                Err(soroban_sdk::Error::from_contract_error(code)),
                "{stage}"
            );
            if with_collateral {
                assert!(
                    reverted_blend_sweep(&env, cursor, &blend),
                    "Blend sweep did not return"
                );
            }
            assert_eq!(ledger(&env), before, "{stage} changed the ledger");
            assert!(committed_events(&env, cursor).0.is_empty());
            continue;
        }

        assert_eq!(outcome, Ok(xdr::ScVal::U64(1)));
        let after_pool = pool_state(&env, &pool, &market);
        let after_spoke = ctrl.get_spoke_usage(&HARNESS_SPOKE, &market);
        assert_eq!(
            (before_pool.supply_index, after_pool.supply_index),
            (RAY, RAY)
        );
        let shares = 2_000 * RAY;
        assert_eq!(after_pool.supplied - before_pool.supplied, shares);
        assert_eq!(
            after_spoke.supplied_scaled_ray - before_spoke.supplied_scaled_ray,
            shares
        );
        assert_eq!(after_pool.cash - before_pool.cash, COLLATERAL);
        assert_eq!(after_pool.borrowed, before_pool.borrowed);
        assert_eq!(after_pool.revenue, before_pool.revenue);
        assert_eq!(
            after_spoke.borrowed_scaled_ray,
            before_spoke.borrowed_scaled_ray
        );
        let (supply, debt) = ctrl.get_account_positions(&1);
        assert_eq!(supply.get(market).unwrap().scaled_amount, shares);
        assert!(debt.is_empty());
        assert_eq!(PositionNftClient::new(&env, &nft).owner_of(&1), owner);
        assert!(position(&env, &blend, &owner).collateral.is_empty());
        assert_eq!(
            position(&env, &blend, &address(&env, &account(73)))
                .collateral
                .get(0),
            Some(COLLATERAL + UNIT)
        );
        assert_eq!(blend_balance - token.balance(&blend), COLLATERAL);
        assert_eq!(token.balance(&pool) - pool_balance, COLLATERAL);
        assert_eq!(token.balance(&controller), CONTROLLER_RESERVE);
        assert_eq!(token.balance(&owner), 0);
    }
}
