use super::*;
use soroban_sdk::{token::TokenClient, vec, BytesN};

#[allow(clippy::too_many_arguments)]
mod precept {
    soroban_sdk::contractimport!(file = "tests/vault/providers/fixtures/preceptmain.wasm");
}
#[allow(clippy::too_many_arguments)]
mod kl {
    soroban_sdk::contractimport!(file = "tests/vault/providers/fixtures/kltest.wasm");
}
const CT: &[u8] = include_bytes!("fixtures/klct.wasm");
const COMPOSER: &[u8] = include_bytes!("fixtures/klcomposer.wasm");

fn precept_pool(v: &Fixture) -> Market {
    precept_with_collateral(v, 0)
}

fn precept_with_collateral(v: &Fixture, c_factor: u32) -> Market {
    let e = &v.t.env;
    let admin = Address::generate(e);
    let backstop = e.register(backstop::MockBlendBackstop, ());
    let address = e.register(
        precept::WASM,
        (
            admin.clone(),
            String::from_str(e, "Precept"),
            v.usdc.clone(),
            0u32,
            4u32,
            0i128,
            backstop.clone(),
            backstop,
        ),
    );
    let c = precept::Client::new(e, &address);
    c.queue_set_reserve(
        &v.usdc,
        &precept::ReserveConfig {
            index: 0,
            decimals: 7,
            c_factor,
            l_factor: if c_factor == 0 { 10_000_000 } else { 9_800_000 },
            util: 9_000_000,
            max_util: 9_900_000,
            min_position: U,
            r_base: 1000,
            r_one: 799000,
            r_two: 1200000,
            r_three: 1200000,
            reactivity: 0,
            supply_cap: i128::MAX,
            enabled: true,
        },
    );
    c.set_reserve(&v.usdc);
    c.set_status(&if c_factor == 0 { 2 } else { 0 });
    Market {
        id: MarketId {
            hub_id: 2,
            spoke_id: 0,
        },
        cap: 1000 * U,
        cap_bps: 10000,
        provider: Provider::Blend(BlendPool {
            address,
            wasm_hash: e.deployer().upload_contract_wasm(precept::WASM),
        }),
    }
}

#[test]
fn precept_mainnet_supply_partial_and_full_exit() {
    let mut v = vault();
    let m = precept_pool(&v);
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    let user = v.depositor(100 * U);
    v.c().reallocate(
        &v.allocator,
        &vec![
            &v.t.env,
            Allocation {
                market: m.id.clone(),
                delta: 100 * U,
            },
        ],
    );
    assert_eq!(v.c().total_assets(), 100 * U);
    assert_eq!(v.c().max_withdraw(&user), 100 * U);
    v.c().withdraw(&(100 * U - 1), &user, &user, &user);
    assert_eq!(v.redeem_all(&user), 1);
    assert_eq!(v.balance(&user), 100 * U);
    let Provider::Blend(p) = m.provider else {
        unreachable!()
    };
    assert!(precept::Client::new(&v.t.env, &p.address)
        .get_positions(&v.id)
        .supply
        .is_empty());
}

fn klend_pool(v: &Fixture) -> (Market, Address) {
    let env = v.t.env.clone();
    let e = &env;
    let admin = v.user(10000 * U);
    let address = e.register(
        kl::WASM,
        (
            admin.clone(),
            e.deployer().upload_contract_wasm(CT),
            e.deployer().upload_contract_wasm(COMPOSER),
        ),
    );
    let c = kl::Client::new(e, &address);
    let m = c.init_market(&admin, &BytesN::from_array(e, &[0; 32]));

    TokenClient::new(e, &v.usdc).approve(&admin, &address, &100000, &1000000);
    let r = c.init_reserve(&m, &admin, &v.usdc);

    use kl::ConfigUpdate::*;
    let point = |u, b| kl::CurvePoint {
        utilization_rate_bps: u,
        borrow_rate_bps: b,
    };
    let mut curve = vec![e, point(0, 100), point(7500, 500)];
    while curve.len() < 11 {
        curve.push_back(point(10000, 5000));
    }
    c.update_reserve_config(&m, &admin, &r, &vec![e, BorrowRateCurve(curve)]);
    c.update_reserve_config(
        &m,
        &admin,
        &r,
        &vec![
            e,
            Status(0),
            ScopePricing(kl::ScopePricing {
                scope: Address::generate(e),
                max_age_twap_seconds: 3600,
                max_twap_divergence_bps: 500,
                price_alias: String::from_str(e, "USDC/USD"),
                twap_alias: String::from_str(e, "TWAP_USDC/USD"),
            }),
            PriceMaxAgeSeconds(31536000),
            LiquidationThresholdPct(85),
            LoanToValuePct(80),
            MinLiquidationBonusBps(200),
            MaxLiquidationBonusBps(500),
            BorrowFactorPct(100),
            DepositLimit(5000000000000000),
            BorrowLimit(4000000000000000),
        ],
    );
    let route = xoxno_vault::KlendReserve {
        pool: address,
        pool_hash: e.deployer().upload_contract_wasm(kl::WASM),
        market: m,
        reserve: r,
        ctoken: c.reserve_exchange(&m, &r).ctoken,
        ctoken_hash: e.deployer().upload_contract_wasm(CT),
    };
    (
        Market {
            id: MarketId {
                hub_id: 3,
                spoke_id: 0,
            },
            cap: 1000 * U,
            cap_bps: 5000,
            provider: Provider::Klend(route),
        },
        admin,
    )
}

#[test]
fn klend_receipts_are_protected_and_redeem_at_the_refreshed_exchange_rate() {
    use soroban_sdk::{
        testutils::{MockAuth, MockAuthInvoke},
        IntoVal,
    };
    let mut v = vault();
    let e = v.t.env.clone();
    let (m, admin) = klend_pool(&v);
    let Provider::Klend(p) = &m.provider else {
        unreachable!()
    };
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    let user = v.depositor(1000 * U);
    let legs = |delta| {
        vec![
            &e,
            Allocation {
                market: m.id.clone(),
                delta,
            },
        ]
    };
    let allocate = |v: &Fixture, delta| {
        let a = legs(delta);
        v.c()
            .mock_auths(&[MockAuth {
                address: &v.allocator,
                invoke: &MockAuthInvoke {
                    contract: &v.id,
                    fn_name: "reallocate",
                    args: (v.allocator.clone(), a.clone()).into_val(&e),
                    sub_invokes: &[],
                },
            }])
            .reallocate(&v.allocator, &a);
        e.mock_all_auths();
    };
    assert_vault_error(
        v.c().try_reallocate(&v.allocator, &legs(500 * U + 1)),
        VaultError::SupplyCapExceeded,
    );
    allocate(&v, 400 * U);
    let receipt = TokenClient::new(&e, &p.ctoken);
    assert_eq!(receipt.balance(&v.id), 400 * U);
    assert_vault_error(
        v.c().try_sweep_reward(&v.curator, &p.ctoken, &v.curator),
        VaultError::InvalidConfig,
    );
    let pool = kl::Client::new(&e, &p.pool);
    pool.update_lending_market(
        &p.market,
        &admin,
        &vec![&e, kl::MarketUpdate::ReserveRewardsMaxAprBps(5000)],
    );
    pool.update_reserve_config(
        &p.market,
        &admin,
        &p.reserve,
        &vec![&e, kl::ConfigUpdate::RewardsPerSecond(1234)],
    );
    pool.topup_reserve_rewards(&p.market, &admin, &p.reserve, &10000000);
    v.t.advance_time(DAY);
    assert!(v.c().total_assets() > 1000 * U);
    allocate(&v, 10 * U);
    allocate(&v, -20 * U);
    assert!(v.balance(&v.id) >= 610 * U);
    v.c().decrease_cap(&v.guardian, &m.id, &0);
    assert_vault_error(
        v.c().try_remove_market(&v.curator, &m.id),
        VaultError::MarketNotEmpty,
    );
    allocate(&v, i128::MIN);
    assert_eq!(receipt.balance(&v.id), 0);
    v.c().remove_market(&v.curator, &m.id);
    assert!(v.redeem_all(&user) > 1000 * U);
}

#[test]
fn klend_and_precept_share_the_native_queue() {
    let mut v = vault();
    let e = v.t.env.clone();
    let (k, _) = klend_pool(&v);
    let p = precept_pool(&v);
    v.list(1, 1000 * U);
    for m in [k.clone(), p.clone()] {
        v.run(&v.curator.clone(), Action::Configure(m));
    }
    let user = v.depositor(1000 * U);
    v.c().reallocate(
        &v.allocator,
        &vec![
            &e,
            Allocation {
                market: hub(1),
                delta: 300 * U,
            },
            Allocation {
                market: k.id,
                delta: 400 * U,
            },
            Allocation {
                market: p.id,
                delta: 300 * U,
            },
        ],
    );
    assert_eq!(v.c().total_assets(), 1000 * U);
    assert_eq!(v.c().max_withdraw(&user), 1000 * U);
    v.c().get_apr();
    assert_eq!(v.redeem_all(&user), 1000 * U);
    assert_eq!(v.nft_count(), 0);
}

#[allow(clippy::too_many_arguments)]
mod kv {
    soroban_sdk::contractimport!(file = "tests/vault/providers/fixtures/kvtest.wasm");
}

fn inner_vault(v: &Fixture, p: &xoxno_vault::KlendReserve, admin: &Address) -> Market {
    let e = &v.t.env;
    let address = e.register(
        kv::WASM,
        (admin.clone(), p.pool.clone(), p.ctoken_hash.clone()),
    );
    let c = kv::Client::new(e, &address);

    let id = c.init_vault(admin, &v.usdc);

    c.update_vault_config(&id, admin, &kv::VaultConfigEntry::DepositCap(100000000000));
    c.update_reserve_allocation(&id, admin, &p.market, &p.reserve, &100, &u64::MAX, &0);
    let shares = c.vault(&id).shares;
    Market {
        id: MarketId {
            hub_id: 4,
            spoke_id: 0,
        },
        cap: 1000 * U,
        cap_bps: 10000,
        provider: Provider::Kvault(xoxno_vault::KvaultRoute {
            address: address.clone(),
            wasm_hash: e.deployer().upload_contract_wasm(kv::WASM),
            vault: id,
            shares: shares.clone(),
            shares_hash: p.ctoken_hash.clone(),
            underlying: p.clone(),
        }),
    }
}

#[test]
fn nested_kvault() {
    let mut v = vault();
    let env = v.t.env.clone();
    let e = &env;
    let (k, admin) = klend_pool(&v);
    let Provider::Klend(p) = k.provider else {
        unreachable!()
    };
    let m = inner_vault(&v, &p, &admin);
    let Provider::Kvault(route) = m.provider.clone() else {
        unreachable!()
    };
    let (address, id, shares) = (route.address, route.vault, route.shares);
    let c = kv::Client::new(e, &address);
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    assert_vault_error(
        v.c().try_submit_action(
            &v.curator,
            &Action::Configure(Market {
                provider: Provider::Klend(p.clone()),
                ..k
            }),
        ),
        VaultError::InvalidConfig,
    );
    v.list(1, 100 * U);
    let user = v.depositor(110 * U);
    v.allocate(1, 10 * U);
    let account = v.c().get_state().accounts.get_unchecked(1);
    assert_eq!(v.nft_owner(account), Some(v.id.clone()));
    v.c().reallocate(
        &v.allocator,
        &vec![
            e,
            Allocation {
                market: m.id.clone(),
                delta: 100 * U,
            },
        ],
    );
    assert_vault_error(
        v.c().try_sweep_reward(&v.curator, &shares, &v.curator),
        VaultError::InvalidConfig,
    );
    v.c().withdraw(&U, &user, &user, &user);
    c.invest(&id, &admin, &p.market, &p.reserve, &None);
    assert!(c.holdings(&id).invested_sf > 0);
    // Unsupported changes to the inner vault must not silently change pricing.
    c.update_vault_config(&id, &admin, &kv::VaultConfigEntry::ManagementFeeBps(10));
    assert_vault_error(v.c().try_total_assets(), VaultError::MarketRejected);
    // An unpriced nested position blocks shareholder settlement. A separate
    // disabled position can still be returned to the vault in full.
    v.c().set_paused(&v.guardian, &true, &false);
    v.c().decrease_cap(&v.guardian, &crate::helpers::hub(1), &0);
    let before = v.c().get_state();
    let supply = v.c().total_supply();
    assert_vault_error(
        v.c().try_withdraw(&U, &user, &user, &user),
        VaultError::MarketRejected,
    );
    assert_vault_error(
        v.c().try_reallocate(&v.allocator, &v.leg(1, -U)),
        VaultError::MarketRejected,
    );
    v.allocate(1, i128::MIN);
    assert_eq!(v.nft_owner(account), None);
    assert_eq!(v.balance(&v.id), 10 * U);
    assert_eq!(v.c().total_supply(), supply);
    let after = v.c().get_state();
    assert!(after.accounts.is_empty());
    assert_eq!(before.last_accrual_ts, after.last_accrual_ts);
    assert_eq!(before.high_water_mark, after.high_water_mark);
    assert_vault_error(v.c().try_total_assets(), VaultError::MarketRejected);
    c.update_vault_config(&id, &admin, &kv::VaultConfigEntry::ManagementFeeBps(0));
    v.c().decrease_cap(&v.guardian, &m.id, &0);
    assert_vault_error(
        v.c().try_remove_market(&v.curator, &m.id),
        VaultError::MarketNotEmpty,
    );
    assert_eq!(v.c().max_withdraw(&user), 109 * U);
    assert_eq!(v.redeem_all(&user), 109 * U);
    let receipt = TokenClient::new(e, &shares);
    assert_eq!(receipt.balance(&v.id), 0);
    assert_eq!(receipt.allowance(&v.id, &address), 0);
    v.c().remove_market(&v.curator, &m.id);
    assert!(v
        .c()
        .get_state()
        .markets
        .iter()
        .all(|other| other.id != m.id));
}

#[test]
fn klend_rechecks_executables_and_rejects_duplicate_bindings() {
    let mut v = vault();
    let (m, _) = klend_pool(&v);
    for pool in [true, false] {
        let mut wrong = m.clone();
        let Provider::Klend(route) = &mut wrong.provider else {
            unreachable!()
        };
        let hash = if pool {
            &mut route.pool_hash
        } else {
            &mut route.ctoken_hash
        };
        *hash = BytesN::from_array(&v.t.env, &[0; 32]);
        assert_vault_error(
            v.c()
                .try_submit_action(&v.curator, &Action::Configure(wrong)),
            VaultError::MarketRejected,
        );
    }
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    let mut duplicate = m.clone();
    duplicate.id.hub_id += 1;
    assert_vault_error(
        v.c()
            .try_submit_action(&v.curator, &Action::Configure(duplicate)),
        VaultError::InvalidConfig,
    );
    let mut changed = m;
    let Provider::Klend(route) = &mut changed.provider else {
        unreachable!()
    };
    route.reserve += 1;
    assert_vault_error(
        v.c()
            .try_submit_action(&v.curator, &Action::Configure(changed)),
        VaultError::InvalidConfig,
    );
}

#[test]
fn five_route_exit_uses_the_built_vault_and_all_provider_binaries() {
    mixed_exit(0);
}

#[test]
fn eight_route_exit_with_three_more_precept_pools() {
    mixed_exit(3);
}

/// Run with the compiled controller and gate in addition to the normal binaries.
/// Upgrading the fixture keeps its initialized pools, NFT and governance.
#[test]
#[ignore = "requires CONTROLLER_WASM_PATH and VAULT_GATE_WASM_PATH"]
fn compiled_eight_route_exit_with_four_entry_checks() {
    mixed_exit_case(3, true, false);
    mixed_exit_case(3, true, true);
}

fn mixed_exit(extra: u32) {
    mixed_exit_case(extra, false, false);
}

fn mixed_exit_case(extra: u32, compiled: bool, retry: bool) {
    let mut v = wasm_vault();
    let env = v.t.env.clone();
    let e = &env;
    if compiled {
        let bytes = std::fs::read(std::env::var("CONTROLLER_WASM_PATH").unwrap()).unwrap();
        let hash = e.deployer().upload_contract_wasm(bytes.as_slice());
        v.t.ctrl_client().upgrade(&hash);
        v.t.ctrl_client().unpause();
        assert_eq!(
            v.t.controller_address().executable(),
            Some(soroban_sdk::Executable::Wasm(hash))
        );
    }
    let (direct, _) = klend_pool(&v);
    let (underlying, admin) = klend_pool(&v);
    let Provider::Klend(p) = underlying.provider else {
        unreachable!()
    };
    let nested = inner_vault(&v, &p, &admin);
    let Provider::Kvault(ref route) = nested.provider else {
        unreachable!()
    };
    let inner = kv::Client::new(e, &route.address);
    let id = route.vault;
    let native = if retry { 1000 * U } else { 5 * U };
    let mut legs = v.leg(1, native);
    v.list(1, if retry { 1_000_000 * U } else { 50 * U });
    for m in [blend(&v), precept_pool(&v), nested, direct] {
        legs.push_back(Allocation {
            market: m.id.clone(),
            delta: 5 * U,
        });
        v.run(&v.curator.clone(), Action::Configure(m));
    }
    for i in 0..extra {
        let mut m = precept_pool(&v);
        m.id.hub_id = 5 + i;
        legs.push_back(Allocation {
            market: m.id.clone(),
            delta: 5 * U,
        });
        v.run(&v.curator.clone(), Action::Configure(m));
    }
    let external = (20 + i128::from(extra) * 5) * U;
    let principal = native + external;
    let user = v.user(principal);
    if compiled {
        use xoxno_vault_gate::{Check, GateConfig};
        let wasm = std::fs::read(std::env::var("VAULT_GATE_WASM_PATH").unwrap()).unwrap();
        let source_wasm = std::fs::read(std::env::var("VAULT_WASM_PATH").unwrap()).unwrap();
        let pin = e.deployer().upload_contract_wasm(source_wasm.as_slice());
        let mut checks = soroban_sdk::Vec::new(e);
        for _ in 0..4 {
            let source = e.register(
                source_wasm.as_slice(),
                (params(&v.t, &v.owner), protocol(&v.t)),
            );
            xoxno_vault::XoxnoVaultClient::new(e, &source).set_whitelist(
                &v.owner,
                &vec![e, user.clone()],
                &true,
            );
            checks.push_back(Check {
                contract: source,
                wasm_hash: Some(pin.clone()),
                function: soroban_sdk::Symbol::new(e, "is_whitelisted"),
                args: vec![e],
                account_index: 0,
                returns: Some(true),
            });
        }
        let gate = e.register(
            wasm.as_slice(),
            (GateConfig {
                admin: None,
                checks,
            },),
        );
        v.run(&v.curator.clone(), Action::SetGate(Some(gate)));
    }
    v.deposit(&user, principal);
    if compiled {
        eprintln!("four checks {:?}", e.cost_estimate().resources());
    }
    v.c().reallocate(&v.allocator, &legs);
    inner.invest(&id, &admin, &p.market, &p.reserve, &None);
    if retry {
        // The native route has no quoted room until the hub realizes revenue.
        // Empty every external route first, then require a native retry.
        v.borrow_usdc(1874.0);
        v.t.advance_time(30 * DAY);
        assert_eq!(v.c().max_withdraw(&user), external);
        let payout = external + 1000;
        v.c().withdraw(&payout, &user, &user, &user);
        let used = e.cost_estimate().resources();
        eprintln!("retry {used:?}");
        assert!(used.mem_bytes < 40 * 1024 * 1024, "{used:?}");
        assert_eq!(v.balance(&user), payout);
        assert_eq!(v.nft_count(), 1);
        return;
    }
    let max = v.c().max_withdraw(&user);
    assert_eq!(max, principal);
    assert_eq!(v.redeem_all(&user), max);
    // The testnet memory ceiling hit by the original five-route exit.
    // The controller runs natively here, so also exercise the deployed build.
    let used = e.cost_estimate().resources();
    eprintln!("extra={extra} {used:?}");
    assert!(used.mem_bytes < 40 * 1024 * 1024, "{used:?}");
    assert_eq!(v.nft_count(), 0);
    assert_eq!(v.c().total_assets(), 0);
}

// Native vault code is recompiled by cargo-mutants. Keep the provider binaries
// identical to the end-to-end runs, including the independent nested reserve.
proptest::proptest! {
    #![proptest_config(crate::vault_cases::config(6))]
    #[test]
    fn native_mixed_portfolio_conserves_assets(
        units in 2_i128..=100,
        extra in 0_u32..=3,
        ordering in proptest::array::uniform8(proptest::num::u8::ANY),
        partial in 1_i128..=9999,
        invested in proptest::bool::ANY,
    ) {
        settle_portfolio(units * U, extra, ordering, partial, invested);
    }
}

fn settle_portfolio(amount: i128, extra: u32, ordering: [u8; 8], partial: i128, invested: bool) {
    let mut v = vault();
    let env = v.t.env.clone();
    let e = &env;
    let (direct, _) = klend_pool(&v);
    let (underlying, admin) = klend_pool(&v);
    let Provider::Klend(p) = underlying.provider else {
        unreachable!()
    };
    let nested = inner_vault(&v, &p, &admin);
    let Provider::Kvault(route) = nested.provider.clone() else {
        unreachable!()
    };
    let Provider::Klend(reserve) = direct.provider.clone() else {
        unreachable!()
    };
    let inner = kv::Client::new(e, &route.address);
    let mut legs = v.leg(1, amount);
    v.list(1, amount);
    let mut external = std::vec![blend(&v), precept_pool(&v), direct, nested];
    for i in 0..extra {
        let mut m = precept_pool(&v);
        m.id.hub_id = 5 + i;
        external.push(m);
    }
    for m in external {
        legs.push_back(Allocation {
            market: m.id.clone(),
            delta: amount,
        });
        v.run(&v.curator.clone(), Action::Configure(m));
    }
    let count = legs.len();
    let principal = amount * i128::from(count);
    let alice = v.depositor(principal - amount);
    let bob = v.depositor(amount);
    let c = v.c();
    c.reallocate(&v.allocator, &legs);
    if invested {
        inner.invest(&route.vault, &admin, &p.market, &p.reserve, &None);
    }
    let mut order: std::vec::Vec<_> = legs.iter().enumerate().collect();
    order.sort_by_key(|(i, _)| ordering[*i]);
    let mut queue = soroban_sdk::Vec::new(e);
    for (_, leg) in &order {
        queue.push_back(leg.market.clone());
    }
    c.set_withdraw_queue(&v.allocator, &queue);
    let actual: std::vec::Vec<_> = c.get_state().markets.iter().map(|m| m.id).collect();
    assert_eq!(actual, queue.iter().collect::<std::vec::Vec<_>>());
    assert_eq!(v.balance(&v.id), 0);
    assert_eq!(c.total_assets(), principal);
    assert_eq!(c.get_apr().before_fees, 0);
    assert_eq!(c.max_withdraw(&bob), amount);
    let pay = amount * partial / 10000;
    let quote = c.preview_withdraw(&pay);
    assert_eq!(
        c.withdraw_max(&pay, &quote, &bob, &bob, &bob, &false),
        quote
    );
    assert_eq!(v.balance(&bob), pay);
    assert_eq!(c.total_assets(), principal - pay);
    assert_eq!(v.redeem_all(&bob), amount - pay);
    assert_eq!(
        v.nft_count(),
        u32::from(queue.first().unwrap().spoke_id != 1)
    );
    assert_eq!(c.total_assets(), principal - amount);
    assert_eq!(v.redeem_all(&alice), principal - amount);
    assert_eq!(c.total_supply(), 0);
    assert_eq!(c.total_assets(), 0);
    assert_eq!(v.balance(&alice) + v.balance(&bob), principal);
    assert_eq!(v.nft_count(), 0);
    assert!(c.get_state().accounts.is_empty());
    assert_eq!(TokenClient::new(e, &reserve.ctoken).balance(&v.id), 0);
    let receipt = TokenClient::new(e, &route.shares);
    assert_eq!(receipt.balance(&v.id), 0);
    assert_eq!(receipt.allowance(&v.id, &route.address), 0);
}

#[test]
fn klend_cash_window_limits_liquidity_without_changing_nav() {
    use kl::ConfigUpdate::{DepositWithdrawalCap, EmergencyMode};
    let mut v = vault();
    let e = v.t.env.clone();
    let (m, admin) = klend_pool(&v);
    let Provider::Klend(p) = m.provider.clone() else {
        unreachable!()
    };
    v.run(&v.curator.clone(), Action::Configure(m.clone()));
    let holder = v.depositor(1000 * U);
    let c = v.c();
    c.reallocate(
        &v.allocator,
        &vec![
            &e,
            Allocation {
                market: m.id,
                delta: 400 * U,
            },
        ],
    );
    let pool = kl::Client::new(&e, &p.pool);
    let change =
        |config| pool.update_reserve_config(&p.market, &admin, &p.reserve, &vec![&e, config]);
    change(EmergencyMode(true));
    assert_eq!(c.total_assets(), 1000 * U);
    assert_eq!(c.max_withdraw(&holder), 600 * U);
    change(EmergencyMode(false));
    change(DepositWithdrawalCap((25 * U) as u64, DAY));
    v.t.advance_time(DAY + 1);
    assert_eq!(c.total_assets(), 1000 * U);
    assert_eq!(c.max_withdraw(&holder), 625 * U);
    c.withdraw(&(625 * U), &holder, &holder, &holder);
    assert_eq!(c.total_assets(), 375 * U);
    assert_eq!(c.max_withdraw(&holder), 0);
    v.t.advance_time(DAY + 1);
    assert_eq!(c.max_withdraw(&holder), 25 * U);
}

#[test]
fn supply_is_credited_to_the_position_owner_on_both_pool_binaries() {
    let v = vault();
    let e = &v.t.env;
    let receiver = v.user(0);
    for market in [blend(&v), precept_with_collateral(&v, 8_000_000)] {
        let Provider::Blend(p) = market.provider else {
            unreachable!()
        };
        let pool = pool::Client::new(e, &p.address);
        for request_type in [0, 2] {
            let from = v.user(10 * U);
            pool.submit(
                &from,
                &from,
                &receiver,
                &vec![
                    e,
                    pool::Request {
                        address: v.usdc.clone(),
                        amount: 10 * U,
                        request_type,
                    },
                ],
            );
            let owner = pool.get_positions(&from);
            let other = pool.get_positions(&receiver);
            assert!(other.supply.is_empty() && other.collateral.is_empty());
            let credited = if request_type == 0 {
                owner.supply
            } else {
                owner.collateral
            };
            assert_eq!(credited.get(0), Some(10 * U));
        }
    }
}

#[test]
fn frozen_blend_pools_still_honor_exit_quotes() {
    for precept in [false, true] {
        let mut v = vault();
        let market = if precept { precept_pool(&v) } else { blend(&v) };
        let Provider::Blend(p) = market.provider.clone() else {
            unreachable!()
        };
        v.run(&v.curator.clone(), Action::Configure(market.clone()));
        let holder = v.depositor(100 * U);
        let e = &v.t.env;
        v.c().reallocate(
            &v.allocator,
            &vec![
                e,
                Allocation {
                    market: market.id,
                    delta: 40 * U,
                },
            ],
        );
        pool::Client::new(e, &p.address).set_status(&4);
        assert_eq!(v.c().max_withdraw(&holder), 100 * U);
        assert_eq!(v.redeem_all(&holder), 100 * U);
    }
}

#[test]
fn klend_supply_restrictions_preserve_direct_exit_quotes() {
    use kl::ConfigUpdate::{BlockCTokenUsage, Status};
    for config in [BlockCTokenUsage(true), Status(1)] {
        let mut v = vault();
        let (market, admin) = klend_pool(&v);
        let Provider::Klend(p) = market.provider.clone() else {
            unreachable!()
        };
        v.run(&v.curator.clone(), Action::Configure(market.clone()));
        let holder = v.depositor(100 * U);
        let e = &v.t.env;
        v.c().reallocate(
            &v.allocator,
            &vec![
                e,
                Allocation {
                    market: market.id,
                    delta: 40 * U,
                },
            ],
        );
        let pool = kl::Client::new(e, &p.pool);
        pool.update_reserve_config(&p.market, &admin, &p.reserve, &vec![e, config]);
        assert_eq!(v.c().max_withdraw(&holder), 100 * U);
        assert_eq!(v.redeem_all(&holder), 100 * U);
    }
}
