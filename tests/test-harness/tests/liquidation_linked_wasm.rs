use std::path::PathBuf;

use common::{
    constants::{RAY, WAD},
    oracle::providers::reflector::ReflectorAsset,
    types::{HubAssetKey, OracleReadMode, PositionMode, SeizeMode},
};
use controller::ControllerClient;
use position_nft::PositionNftClient;
use soroban_sdk::{
    testutils::MockAuthInvoke, token, xdr, Address, Env, IntoVal, Symbol, TryIntoVal, Vec,
};
use test_harness::{
    env_from_ledger_snapshot, errors, hub_asset,
    oracle::{reflector_single_spot_config, set_reflector_read_mode},
    wasm::linked_wasm::{
        account, address, capture_outcome, committed_events, deploy_wasm, event_cursor,
        invoke_source_account, ledger, pool_state, replace_executable, seed_trustline,
    },
    LendingTest, DEFAULT_TOLERANCE, HARNESS_SPOKE, STABLECOIN_SPOKE,
};

const UNIT: i128 = 10_000_000;
const COLLATERAL: i128 = 10_000 * UNIT;
const DEBT: i128 = 3 * UNIT;
const OFFER: i128 = UNIT;
const OWNER: u8 = 91;
const LIQUIDATOR: u8 = 92;
const POSITION: u64 = 1;
const RECEIVER: u64 = 2;
const OTHER_SPOKE: u32 = 2;
const OTHER_RECEIVER: u64 = 3;
const RECEIVER_SUPPLY: i128 = 25 * UNIT;

fn liquidate(
    env: &Env,
    controller: &Address,
    pool: &Address,
    debt: &HubAssetKey,
    mode: SeizeMode,
    grant_debt_transfer: bool,
) -> Result<xdr::ScVal, soroban_sdk::Error> {
    let source = account(LIQUIDATOR);
    let caller = address(env, &source);
    let transfers = [MockAuthInvoke {
        contract: &debt.asset,
        fn_name: "transfer",
        args: (caller.clone(), pool.clone(), OFFER).into_val(env),
        sub_invokes: &[],
    }];
    let root = (&MockAuthInvoke {
        contract: controller,
        fn_name: "liquidate",
        args: (
            caller,
            POSITION,
            Vec::from_array(env, [(debt.clone(), OFFER)]),
            mode,
        )
            .into_val(env),
        sub_invokes: if grant_debt_transfer { &transfers } else { &[] },
    })
        .into();
    invoke_source_account(env, &source, root)
}

#[test]
#[ignore = "requires the v2.1.0 deploy Wasm and mock oracle fixtures"]
fn liquidate_compiled_transfer_credit_and_auth_rollback() {
    run_liquidation_cases(false);
}

#[test]
#[ignore = "requires the v2.1.0 deploy Wasm and mock oracle fixtures"]
fn liquidate_compiled_existing_credit_checks_spoke_and_preserves_account() {
    run_liquidation_cases(true);
}

fn run_liquidation_cases(existing_receivers: bool) {
    let builder = LendingTest::new()
        .standard_two_asset()
        .with_dust_disabled_all_markets();
    let fixture = if existing_receivers {
        builder
            .with_spoke(OTHER_SPOKE, STABLECOIN_SPOKE)
            .with_spoke_asset(OTHER_SPOKE, "USDC", true, true)
            .build()
    } else {
        builder.build()
    };
    let setup = &fixture.env;
    let owner = account(OWNER);
    let liquidator = account(LIQUIDATOR);
    let owner_address = address(setup, &owner);
    let pool = fixture.ctrl_client().get_pool_address();
    let usdc = fixture.resolve_asset("USDC");
    let eth = fixture.resolve_asset("ETH");
    seed_trustline(setup, &usdc, &owner, COLLATERAL.try_into().unwrap());
    seed_trustline(setup, &eth, &owner, 0);
    let liquidator_usdc = if existing_receivers {
        2 * RECEIVER_SUPPLY
    } else {
        0
    };
    seed_trustline(
        setup,
        &usdc,
        &liquidator,
        liquidator_usdc.try_into().unwrap(),
    );
    seed_trustline(setup, &eth, &liquidator, OFFER.try_into().unwrap());
    let ctrl = fixture.ctrl_client();
    assert_eq!(
        ctrl.supply(
            &owner_address,
            &0,
            &HARNESS_SPOKE,
            &Vec::from_array(setup, [(hub_asset(usdc.clone()), COLLATERAL)]),
        ),
        POSITION,
    );
    ctrl.borrow(
        &owner_address,
        &POSITION,
        &Vec::from_array(setup, [(hub_asset(eth.clone()), DEBT)]),
        &None,
    );
    assert!(!ctrl.is_liquidatable(&POSITION));
    if existing_receivers {
        for (spoke, expected_id) in [(HARNESS_SPOKE, RECEIVER), (OTHER_SPOKE, OTHER_RECEIVER)] {
            assert_eq!(
                ctrl.supply(
                    &address(setup, &liquidator),
                    &0,
                    &spoke,
                    &Vec::from_array(setup, [(hub_asset(usdc.clone()), RECEIVER_SUPPLY)]),
                ),
                expected_id,
            );
        }
    }

    // Replace the setup price feed with a linked mock oracle. The account becomes
    // liquidatable when the collateral price falls, without modifying its positions.
    let price_oracle = deploy_wasm("mock_oracle.wasm");
    let feed = setup.register(price_oracle.as_slice(), ());
    for (asset, price) in [
        (&usdc, WAD / 2),
        (&eth, fixture.resolve_market("ETH").price_wad),
    ] {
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
    for (contract, file) in [
        (&fixture.controller, "controller.wasm"),
        (&pool, "pool.wasm"),
        (&fixture.position_nft, "position_nft.wasm"),
        (&fixture.price_aggregator, "price_aggregator.wasm"),
    ] {
        replace_executable(setup, contract, file);
    }
    // Resolve the released Price Aggregator once so the observer calls share
    // an initial ledger with a live, renewed oracle executable.
    let warmed = env_from_ledger_snapshot(setup.to_ledger_snapshot());
    warmed.cost_estimate().disable_resource_limits();
    warmed.cost_estimate().budget().reset_unlimited();
    let controller = xdr::ScAddress::from(&fixture.controller)
        .try_into_val(&warmed)
        .unwrap();
    assert!(ControllerClient::new(&warmed, &controller).is_liquidatable(&POSITION));
    let initial = warmed.to_ledger_snapshot();
    assert_eq!(initial.protocol_version, 28);
    let capture = std::env::var_os("LENDING_LIQUIDATION_SNAPSHOT_DIR").map(PathBuf::from);
    if let Some(directory) = &capture {
        let file = if existing_receivers {
            "liquidation-existing-initial.json"
        } else {
            "liquidation-initial.json"
        };
        initial.write_file(directory.join(file)).unwrap();
    }

    let cases: &[(_, _, _)] = if existing_receivers {
        &[
            (
                "liquidation-credit-existing",
                SeizeMode::Credit(RECEIVER),
                true,
            ),
            (
                "liquidation-credit-spoke-rejected",
                SeizeMode::Credit(OTHER_RECEIVER),
                true,
            ),
        ]
    } else {
        &[
            ("liquidation-transfer", SeizeMode::Transfer, true),
            ("liquidation-credit", SeizeMode::Credit(0), true),
            (
                "liquidation-authorization-rejected",
                SeizeMode::Credit(0),
                false,
            ),
        ]
    };
    for &(name, mode, grant_debt_transfer) in cases {
        let env = env_from_ledger_snapshot(initial.clone());
        env.cost_estimate().disable_resource_limits();
        env.cost_estimate().budget().reset_unlimited();
        let rebind = |value: &Address| -> Address {
            xdr::ScAddress::from(value).try_into_val(&env).unwrap()
        };
        let controller = rebind(&fixture.controller);
        let pool = rebind(&pool);
        let nft = rebind(&fixture.position_nft);
        let usdc = rebind(&usdc);
        let eth = rebind(&eth);
        let debt = hub_asset(eth.clone());
        let collateral = hub_asset(usdc.clone());
        let owner = address(&env, &owner);
        let liquidator = address(&env, &liquidator);
        let client = ControllerClient::new(&env, &controller);
        let nft_client = PositionNftClient::new(&env, &nft);
        let debt_token = token::Client::new(&env, &eth);
        let collateral_token = token::Client::new(&env, &usdc);
        let before = ledger(&env);
        let cursor = event_cursor(&env);
        let result = liquidate(&env, &controller, &pool, &debt, mode, grant_debt_transfer);
        if let Some(directory) = &capture {
            capture_outcome(&env, directory, name, cursor);
        }
        let expected_error = if !grant_debt_transfer {
            Some(soroban_sdk::Error::from_type_and_code(
                xdr::ScErrorType::Auth,
                xdr::ScErrorCode::InvalidAction,
            ))
        } else if mode == SeizeMode::Credit(OTHER_RECEIVER) {
            Some(soroban_sdk::Error::from_contract_error(
                errors::SPOKE_MISMATCH,
            ))
        } else {
            None
        };
        if let Some(error) = expected_error {
            assert_eq!(result, Err(error));
            if !grant_debt_transfer {
                let xdr::ScAddress::Contract(nft_id) = xdr::ScAddress::from(&nft) else {
                    panic!("expected a Position NFT contract");
                };
                assert!(env.host().get_events().unwrap().0[cursor..].iter().any(|entry| {
                    let xdr::ContractEventBody::V0(body) = &entry.event.body;
                    entry.failed_call
                        && entry.event.type_ == xdr::ContractEventType::Contract
                        && entry.event.contract_id.as_ref() == Some(&nft_id)
                        && matches!(body.topics.as_slice(), [xdr::ScVal::Symbol(name), ..] if name.0.to_string() == "mint")
                }), "authorization failed before provisional receiver mint");
            }
            assert!(
                ledger(&env) == before,
                "rejection changed ledger entries or TTLs"
            );
            assert!(committed_events(&env, cursor).0.is_empty());
            continue;
        }

        let receiver = if mode == SeizeMode::Transfer {
            0
        } else {
            RECEIVER
        };
        assert_eq!(result, Ok(xdr::ScVal::U64(receiver)));
        assert!(!committed_events(&env, cursor).0.is_empty());
        // Read the starting state in a separate environment. This keeps the
        // invocation's event cursor independent of the baseline views.
        let baseline = env_from_ledger_snapshot(initial.clone());
        baseline.cost_estimate().disable_resource_limits();
        baseline.cost_estimate().budget().reset_unlimited();
        let at_baseline = |value: &Address| -> Address {
            xdr::ScAddress::from(value).try_into_val(&baseline).unwrap()
        };
        let baseline_controller = at_baseline(&controller);
        let baseline_pool = at_baseline(&pool);
        let baseline_nft_addr = at_baseline(&nft);
        let baseline_debt = hub_asset(at_baseline(&eth));
        let baseline_collateral = hub_asset(at_baseline(&usdc));
        let baseline_liquidator = address(&baseline, &account(LIQUIDATOR));
        let baseline_client = ControllerClient::new(&baseline, &baseline_controller);
        let baseline_nft = PositionNftClient::new(&baseline, &baseline_nft_addr);
        let baseline_debt_token = token::Client::new(&baseline, &baseline_debt.asset);
        let baseline_collateral_token = token::Client::new(&baseline, &baseline_collateral.asset);
        assert!(baseline_client.is_liquidatable(&POSITION));
        let initial_receiver_shares = if existing_receivers {
            for (id, spoke) in [(RECEIVER, HARNESS_SPOKE), (OTHER_RECEIVER, OTHER_SPOKE)] {
                assert!(baseline_client.account_exists(&id));
                assert_eq!(baseline_nft.owner_of(&(id as u32)), baseline_liquidator);
                let attributes = baseline_client.get_account_attributes(&id);
                assert_eq!(attributes.spoke_id, spoke);
                assert_eq!(attributes.mode, PositionMode::Normal);
            }
            let (supply, debt) = baseline_client.get_account_positions(&RECEIVER);
            assert_eq!(supply.len(), 1);
            assert!(debt.is_empty());
            let shares = supply
                .get(baseline_collateral.clone())
                .unwrap()
                .scaled_amount;
            assert_eq!(shares, RECEIVER_SUPPLY * (RAY / UNIT));
            shares
        } else {
            assert!(!baseline_client.account_exists(&RECEIVER));
            0
        };
        let (positions, debts) = baseline_client.get_account_positions(&POSITION);
        assert_eq!(
            baseline_nft.owner_of(&1),
            address(&baseline, &account(OWNER))
        );
        let initial_debt = debts.get(baseline_debt.clone()).unwrap().scaled_amount;
        let initial_collateral = positions
            .get(baseline_collateral.clone())
            .unwrap()
            .scaled_amount;
        let debt_before = pool_state(&baseline, &baseline_pool, &baseline_debt);
        let collateral_before = pool_state(&baseline, &baseline_pool, &baseline_collateral);
        assert_eq!(debt_before.borrow_index, RAY);
        assert_eq!(collateral_before.supply_index, RAY);
        let debt_wallet = baseline_debt_token.balance(&baseline_liquidator);
        let debt_pool = baseline_debt_token.balance(&baseline_pool);
        let collateral_wallet = baseline_collateral_token.balance(&baseline_liquidator);
        let collateral_pool = baseline_collateral_token.balance(&baseline_pool);
        let debt_usage = baseline_client.get_spoke_usage(&HARNESS_SPOKE, &baseline_debt);
        let collateral_usage =
            baseline_client.get_spoke_usage(&HARNESS_SPOKE, &baseline_collateral);
        let estimate = baseline_client.get_liquidation_estimate(
            &POSITION,
            &Vec::from_array(&baseline, [(baseline_debt.clone(), OFFER)]),
            &mode,
        );
        assert!(estimate.refunds.is_empty());
        assert_eq!(estimate.seized_collaterals.len(), 1);
        assert_eq!(estimate.protocol_fees.len(), 1);
        let gross = estimate.seized_collaterals.get_unchecked(0);
        let fee = estimate.protocol_fees.get_unchecked(0);
        assert_eq!(gross.asset, baseline_collateral.asset);
        assert_eq!(fee.asset, baseline_collateral.asset);
        assert!(gross.amount > fee.amount && fee.amount > 0);
        assert!(
            ledger(&baseline) == before,
            "observers changed the initial ledger"
        );

        let (positions, debts) = client.get_account_positions(&POSITION);
        assert_eq!(nft_client.owner_of(&1), owner);
        let debt_after = pool_state(&env, &pool, &debt);
        let collateral_after = pool_state(&env, &pool, &collateral);
        let debt_burn = OFFER * (RAY / UNIT);
        let seized = initial_collateral - positions.get(collateral.clone()).unwrap().scaled_amount;
        assert_eq!(
            debts.get(debt.clone()).unwrap().scaled_amount,
            initial_debt - debt_burn
        );
        assert_eq!(debt_after.borrowed, debt_before.borrowed - debt_burn);
        assert_eq!(debt_after.cash, debt_before.cash + OFFER);
        assert_eq!(debt_after.borrow_index, RAY);
        assert_eq!(debt_token.balance(&liquidator), debt_wallet - OFFER);
        assert_eq!(debt_token.balance(&pool), debt_pool + OFFER);
        assert_eq!(
            client
                .get_spoke_usage(&HARNESS_SPOKE, &debt)
                .borrowed_scaled_ray,
            debt_usage.borrowed_scaled_ray - debt_burn
        );
        assert_eq!(collateral_after.supply_index, RAY);
        let usage_after = client
            .get_spoke_usage(&HARNESS_SPOKE, &collateral)
            .supplied_scaled_ray;
        match mode {
            SeizeMode::Transfer => {
                let paid = gross.amount - fee.amount;
                let fee_shares = fee.amount * (RAY / UNIT);
                assert_eq!(seized, gross.amount * (RAY / UNIT));
                assert_eq!(
                    collateral_token.balance(&liquidator),
                    collateral_wallet + paid
                );
                assert_eq!(collateral_token.balance(&pool), collateral_pool - paid);
                assert_eq!(collateral_after.cash, collateral_before.cash - paid);
                assert_eq!(
                    collateral_after.revenue,
                    collateral_before.revenue + fee_shares
                );
                assert_eq!(
                    collateral_after.supplied,
                    collateral_before.supplied - seized + fee_shares
                );
                assert_eq!(usage_after, collateral_usage.supplied_scaled_ray - seized);
                assert!(!client.account_exists(&RECEIVER));
            }
            SeizeMode::Credit(_) => {
                let (supply, debt) = client.get_account_positions(&receiver);
                assert_eq!(supply.len(), 1);
                assert!(debt.is_empty());
                let credited =
                    supply.get(collateral).unwrap().scaled_amount - initial_receiver_shares;
                assert!(credited > 0);
                assert_eq!(seized, gross.amount);
                assert_eq!(credited + fee.amount, seized);
                assert_eq!(collateral_token.balance(&liquidator), collateral_wallet);
                assert_eq!(collateral_token.balance(&pool), collateral_pool);
                assert_eq!(collateral_after.cash, collateral_before.cash);
                assert_eq!(collateral_after.supplied, collateral_before.supplied);
                assert_eq!(
                    collateral_after.revenue,
                    collateral_before.revenue + fee.amount
                );
                assert_eq!(
                    usage_after,
                    collateral_usage.supplied_scaled_ray - fee.amount
                );
                let attributes = client.get_account_attributes(&receiver);
                assert_eq!(attributes.spoke_id, HARNESS_SPOKE);
                assert_eq!(attributes.mode, PositionMode::Normal);
                assert_eq!(nft_client.owner_of(&(receiver as u32)), liquidator);
                if existing_receivers {
                    assert!(client.account_exists(&OTHER_RECEIVER));
                    assert!(!client.account_exists(&(OTHER_RECEIVER + 1)));
                }
            }
        }
    }
}
