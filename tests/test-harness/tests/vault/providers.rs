use super::helpers::*;
use soroban_sdk::{testutils::Address as _, vec, Address, String};
use vault_interface::MarketId;
use xoxno_vault::{Action, Allocation, BlendPool, Market, Provider, VaultError};

#[allow(clippy::too_many_arguments)] // The imported pool constructor fixes this signature.
mod pool {
    soroban_sdk::contractimport!(file = "../integration/fixtures/blend/blend_pool.wasm");
}

#[allow(unused_attributes)]
#[path = "../../../../mock/mock-blend-backstop/src/lib.rs"]
mod backstop;

#[allow(unused_attributes)]
#[path = "../../../../mock/mock-oracle/src/lib.rs"]
mod oracle;

fn blend(v: &Fixture) -> Market {
    blend_with(v, Address::generate(&v.t.env), None)
}

fn blend_with(v: &Fixture, oracle: Address, collateral: Option<&Address>) -> Market {
    let e = &v.t.env;
    let a = Address::generate(e);
    let backstop = e.register(backstop::MockBlendBackstop, ());
    let address = e.register(
        pool::WASM,
        (
            a.clone(),
            String::from_str(e, "blend"),
            oracle,
            5_000_000u32,
            6u32,
            0i128,
            backstop.clone(),
            backstop,
        ),
    );
    let c = pool::Client::new(e, &address);
    let mut config = pool::ReserveConfig {
        index: 0,
        decimals: 7,
        c_factor: 9800000,
        l_factor: 9800000,
        util: 9000000,
        max_util: 9800000,
        r_base: 50000,
        r_one: 500000,
        r_two: 1000000,
        r_three: 10000000,
        reactivity: 1000,
        supply_cap: i128::MAX,
        enabled: true,
    };
    c.queue_set_reserve(&v.usdc, &config);
    c.set_reserve(&v.usdc);
    if let Some(asset) = collateral {
        config.index = 1;
        c.queue_set_reserve(asset, &config);
        c.set_reserve(asset);
    }
    c.set_status(&0);
    Market {
        id: MarketId {
            hub_id: 1,
            spoke_id: 0,
        },
        cap: 1000 * U,
        cap_bps: 4000,
        provider: Provider::Blend(BlendPool {
            address,
            wasm_hash: e.deployer().upload_contract_wasm(pool::WASM),
        }),
    }
}

fn wasm_vault() -> Fixture {
    // Exercise both contract ABIs using the built vault and the pinned pool.
    let mut v = vault();
    let wasm = test_harness::wasm::read_wasm_artifact("VAULT_WASM_PATH", "xoxno_vault.wasm");
    let e = &v.t.env;
    let mut params = params(&v.t, &v.owner);
    params.curator = v.curator.clone();
    params.guardian = v.guardian.clone();
    params.allocators = vec![e, v.allocator.clone()];
    let mut protocol = protocol(&v.t);
    protocol.admin = v.protocol_admin.clone();
    v.id = e.register(wasm.as_slice(), (params, protocol));
    v
}

#[test]
fn mixed_queue_redeems_both_providers() {
    let mut v = wasm_vault();
    v.list(1, 1000 * U);
    let mut m = blend(&v);
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    let user = v.depositor(1000 * U);
    let leg = |delta| {
        vec![
            &v.t.env,
            Allocation {
                market: m.id.clone(),
                delta,
            },
        ]
    };
    assert_vault_error(
        v.c().try_reallocate(&v.allocator, &leg(400 * U + 1)),
        VaultError::SupplyCapExceeded,
    );
    v.c().reallocate(&v.allocator, &leg(400 * U));
    v.allocate(1, 600 * U);
    assert_eq!(v.c().total_assets(), 1000 * U);
    assert_eq!(v.c().max_withdraw(&user), 1000 * U);
    v.c().get_apr();
    v.c().reallocate(&v.allocator, &leg(-100 * U));
    assert_eq!(v.balance(&v.id), 100 * U);
    assert_eq!(v.redeem_all(&user), 1000 * U);
    assert_eq!(v.nft_count(), 0);
    m.id.hub_id = 2;
    assert_vault_error(
        v.c().try_submit_action(&v.curator, &Action::Configure(m)),
        VaultError::InvalidConfig,
    );
}

#[test]
fn relative_limit_rounds_down_and_survives_absolute_raise() {
    let mut v = vault();
    let mut m = Market {
        id: hub(1),
        cap: 500 * U,
        cap_bps: 3333,
        provider: Provider::Xoxno,
    };
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    v.list(1, 1000 * U);
    let user = v.depositor(1000 * U + 1);
    let amount = 3333 * U / 10;
    v.allocate(1, amount);
    assert_vault_error(
        v.c().try_reallocate(&v.allocator, &v.leg(1, 1)),
        VaultError::SupplyCapExceeded,
    );
    m.cap_bps = 10001;
    assert_vault_error(
        v.c().try_submit_action(&v.curator, &Action::Configure(m)),
        VaultError::InvalidConfig,
    );
    assert_eq!(v.redeem_all(&user), 1000 * U + 1);
}

#[test]
fn a_guardian_cut_cancels_both_types_of_raise_and_preserves_exits() {
    let mut v = vault();
    v.list(1, 500 * U);
    let user = v.depositor(1000 * U);
    v.allocate(1, 250 * U);
    let c = v.c();
    c.submit_action(&v.curator, &Action::RaiseCap(hub(1), 600 * U));
    c.submit_action(
        &v.curator,
        &Action::Configure(Market {
            id: hub(1),
            cap: 500 * U,
            cap_bps: 8000,
            provider: Provider::Xoxno,
        }),
    );
    c.decrease_cap_bps(&v.guardian, &hub(1), &0);
    assert!(c.get_pending_actions().is_empty());
    assert_vault_error(
        c.try_decrease_cap_bps(&v.guardian, &hub(1), &1),
        VaultError::InvalidConfig,
    );
    assert_vault_error(
        c.try_reallocate(&v.allocator, &v.leg(1, 1)),
        VaultError::SupplyCapExceeded,
    );
    assert_eq!(v.redeem_all(&user), 1000 * U);
}

#[test]
fn an_external_listing_needs_both_signatures_and_the_approved_executable() {
    use soroban_sdk::{
        testutils::{MockAuth, MockAuthInvoke},
        IntoVal,
    };
    let v = vault();
    let mut m = blend(&v);
    let mut wrong = m.clone();
    if let Provider::Blend(p) = &mut wrong.provider {
        p.wasm_hash = soroban_sdk::BytesN::from_array(&v.t.env, &[0; 32]);
    }
    assert_vault_error(
        v.c()
            .try_submit_action(&v.curator, &Action::Configure(wrong)),
        VaultError::MarketRejected,
    );
    m.id.spoke_id = 1;
    assert_vault_error(
        v.c()
            .try_submit_action(&v.curator, &Action::Configure(m.clone())),
        VaultError::InvalidConfig,
    );
    m.id.spoke_id = 0;
    let action = Action::Configure(m);
    let result = v
        .c()
        .mock_auths(&[MockAuth {
            address: &v.curator,
            invoke: &MockAuthInvoke {
                contract: &v.id,
                fn_name: "submit_action",
                args: (v.curator.clone(), action.clone()).into_val(&v.t.env),
                sub_invokes: &[],
            },
        }])
        .try_submit_action(&v.curator, &action);
    assert!(result.is_err());
}

#[test]
fn only_the_allocator_signs_a_blend_supply_and_live_shares_prevent_delisting() {
    use soroban_sdk::{
        testutils::{MockAuth, MockAuthInvoke},
        IntoVal,
    };
    let mut v = vault();
    let m = blend(&v);
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    let user = v.depositor(1000 * U);
    let legs = vec![
        &v.t.env,
        Allocation {
            market: m.id.clone(),
            delta: 100 * U,
        },
    ];
    v.c()
        .mock_auths(&[MockAuth {
            address: &v.allocator,
            invoke: &MockAuthInvoke {
                contract: &v.id,
                fn_name: "reallocate",
                args: (v.allocator.clone(), legs.clone()).into_val(&v.t.env),
                sub_invokes: &[],
            },
        }])
        .reallocate(&v.allocator, &legs);
    v.t.env.mock_all_auths();
    v.c().decrease_cap(&v.guardian, &m.id, &0);
    assert_vault_error(
        v.c().try_remove_market(&v.curator, &m.id),
        VaultError::MarketNotEmpty,
    );
    assert_eq!(v.redeem_all(&user), 1000 * U);
    v.c().remove_market(&v.curator, &m.id);
    assert!(v.c().get_state().markets.is_empty());
}

fn borrowed_blend(
    v: &mut Fixture,
    debt: i128,
) -> (Address, Address, MarketId, pool::Client<'static>) {
    let e = v.t.env.clone();
    let oracle = e.register(oracle::MockReflectorOracle, ());
    let collateral = e
        .register_stellar_asset_contract_v2(Address::generate(&e))
        .address();
    let m = blend_with(v, oracle.clone(), Some(&collateral));
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    let user = v.depositor(1000 * U);
    v.c().reallocate(
        &v.allocator,
        &vec![
            &e,
            Allocation {
                market: m.id.clone(),
                delta: 400 * U,
            },
        ],
    );
    let Provider::Blend(pool) = m.provider else {
        unreachable!()
    };
    let c = pool::Client::new(&e, &pool.address);
    let prices = oracle::MockReflectorOracleClient::new(&e, &oracle);
    for asset in [&v.usdc, &collateral] {
        prices.set_price(
            &oracle::ReflectorAsset::Stellar(asset.clone()),
            &common::constants::WAD,
        );
    }
    let borrower = Address::generate(&e);
    soroban_sdk::token::StellarAssetClient::new(&e, &collateral).mint(&borrower, &(500 * U));
    c.submit(
        &borrower,
        &borrower,
        &borrower,
        &vec![
            &e,
            pool::Request {
                address: collateral,
                amount: 500 * U,
                request_type: 2,
            },
            pool::Request {
                address: v.usdc.clone(),
                amount: debt,
                request_type: 4,
            },
        ],
    );
    (user, borrower, m.id, c)
}

#[test]
fn blend_apr_tracks_the_target_and_both_sides_of_the_high_utilization_kink() {
    // At 400 supplied, 360 is the target and 380 is the 95% kink.
    // Backstop takes half of the interest and 600 stays idle.
    for (borrowed, rate_bps) in [(360, 550), (370, 1050), (380, 1550), (384, 3550)] {
        let mut v = vault();
        let _ = borrowed_blend(&mut v, borrowed * U);
        let income = borrowed * U * rate_bps / 20_000;
        let expected = income * common::constants::RAY / (1000 * U + 1);
        assert_eq!(v.c().get_apr().before_fees, expected, "borrowed {borrowed}");
    }
}

#[test]
fn blend_interest_increases_nav_but_borrowed_cash_is_unavailable() {
    let mut v = vault();
    let (user, borrower, id, c) = borrowed_blend(&mut v, 200 * U);
    let e = v.t.env.clone();
    // The final 201 units keep rounded utilization below 100%.
    assert_eq!(v.c().max_withdraw(&user), 800 * U - 201);
    assert!(v.c().get_apr().before_fees > 0);
    v.t.advance_time(DAY);
    assert!(v.c().total_assets() > 1000 * U);
    let available = v.c().max_withdraw(&user);
    v.c().withdraw(&available, &user, &user, &user);
    assert_eq!(v.balance(&user), available);

    // Restore the borrowed liquidity and close the remaining fractional position.
    soroban_sdk::token::StellarAssetClient::new(&e, &v.usdc).mint(&borrower, &U);
    c.submit(
        &borrower,
        &borrower,
        &borrower,
        &vec![
            &e,
            pool::Request {
                address: v.usdc.clone(),
                amount: 201 * U,
                request_type: 5,
            },
        ],
    );
    v.c().reallocate(
        &v.allocator,
        &vec![
            &e,
            Allocation {
                market: id,
                delta: i128::MIN,
            },
        ],
    );
    v.redeem_all(&user);
    assert!(v.balance(&user) > 1000 * U);
    assert!(c.get_positions(&v.id).supply.is_empty());
}
mod deployed;

#[test]
fn bounded_flows_enforce_net_amounts_and_idle_only_skips_unwinds() {
    let mut v = vault();
    v.list(1, 100 * U);
    let u = v.user(100 * U);
    let c = v.c();
    let shares = c.preview_deposit(&(50 * U));
    assert_vault_error(
        c.try_deposit_min(&(50 * U), &(shares + 1), &u, &u, &u),
        VaultError::Slippage,
    );
    assert_eq!(c.deposit_min(&(50 * U), &shares, &u, &u, &u), shares);
    assert_vault_error(
        c.try_mint_max(&shares, &(50 * U - 1), &u, &u, &u),
        VaultError::Slippage,
    );
    assert_eq!(c.mint_max(&shares, &(50 * U), &u, &u, &u), 50 * U);
    v.allocate(1, 50 * U);
    assert_vault_error(
        c.try_withdraw_max(&(50 * U), &(shares - 1), &u, &u, &u, &false),
        VaultError::Slippage,
    );
    assert_vault_error(
        c.try_redeem_min(&shares, &(50 * U + 1), &u, &u, &u, &false),
        VaultError::Slippage,
    );
    assert_eq!(
        c.withdraw_max(&(50 * U), &shares, &u, &u, &u, &true),
        shares
    );
    assert_vault_error(
        c.try_redeem_min(&shares, &(50 * U), &u, &u, &u, &true),
        VaultError::InsufficientLiquidity,
    );
    assert_eq!(v.nft_count(), 1);
    assert_eq!(c.redeem_min(&shares, &(50 * U), &u, &u, &u, &false), 50 * U);
    assert_eq!(v.nft_count(), 0);
}

#[test]
fn performing_blend_loans_back_a_second_allocation() {
    let mut v = vault();
    let (_, _, market, pool) = borrowed_blend(&mut v, 200 * U);
    v.depositor(10 * U); // Leave room under the 40% cap.
    let e = &v.t.env;
    v.c()
        .reallocate(&v.allocator, &vec![e, Allocation { market, delta: U }]);
    assert_eq!(v.c().total_assets(), 1010 * U);
    assert_eq!(pool.get_positions(&v.id).supply.get(0), Some(401 * U));
}
