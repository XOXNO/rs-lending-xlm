#![cfg(test)]

extern crate std;

use common::constants::{MILLISECONDS_PER_YEAR, MS_PER_SECOND, RAY};
use common::types::{HubAssetKey, MarketParamsRaw, PoolStateRaw, PoolSyncData};
use soroban_sdk::{
    contract, contractimpl, contracttype,
    testutils::{Address as _, Ledger},
    token::{StellarAssetClient, TokenClient},
    vec, Address, Env, String, Vec,
};

use crate::ops::allocate::AllocationOp;
use crate::storage::{BucketLimit, FeeConfig, RateLimits, Roles};
use crate::{XoxnoVault, XoxnoVaultClient};

#[contracttype]
#[derive(Clone)]
enum MockKey {
    NextId,
    PoolAddr,
    Collateral(u64, u32, Address),
    AccountExists(u64),
    Reserves(u32, Address),
    SyncData(u32, Address),
}

#[contract]
pub struct MockPool;

#[contractimpl]
impl MockPool {
    pub fn set_reserves(env: Env, hub_asset: HubAssetKey, reserves: i128) {
        env.storage().instance().set(
            &MockKey::Reserves(hub_asset.hub_id, hub_asset.asset),
            &reserves,
        );
    }

    pub fn get_reserves(env: Env, hub_asset: HubAssetKey) -> i128 {
        env.storage()
            .instance()
            .get(&MockKey::Reserves(hub_asset.hub_id, hub_asset.asset))
            .unwrap_or(0)
    }

    pub fn send_out(env: Env, asset: Address, to: Address, amount: i128) {
        TokenClient::new(&env, &asset).transfer(&env.current_contract_address(), &to, &amount);
    }

    pub fn set_sync_data(env: Env, hub_asset: HubAssetKey, sync: PoolSyncData) {
        env.storage().instance().set(
            &MockKey::SyncData(hub_asset.hub_id, hub_asset.asset),
            &sync,
        );
    }

    pub fn get_sync_data(env: Env, hub_asset: HubAssetKey) -> PoolSyncData {
        if let Some(sync) = env
            .storage()
            .instance()
            .get::<_, PoolSyncData>(&MockKey::SyncData(hub_asset.hub_id, hub_asset.asset.clone()))
        {
            return sync;
        }
        let cash = Self::get_reserves(env.clone(), hub_asset.clone());
        PoolSyncData {
            params: MarketParamsRaw {
                max_borrow_rate: 0,
                base_borrow_rate: 0,
                slope1: 0,
                slope2: 0,
                slope3: 0,
                mid_utilization: 0,
                optimal_utilization: 0,
                max_utilization: RAY,
                reserve_factor: 0,
                is_flashloanable: false,
                flashloan_fee: 0,
                asset_id: hub_asset.asset,
                asset_decimals: 7,
            },
            state: PoolStateRaw {
                supplied: cash * 100_000_000_000_000_000_000,
                borrowed: 0,
                revenue: 0,
                borrow_index: RAY,
                supply_index: RAY,
                last_timestamp: env.ledger().timestamp(),
                cash,
            },
        }
    }
}

#[contract]
pub struct MockController;

#[contractimpl]
impl MockController {
    pub fn init(env: Env, pool: Address) {
        env.storage().instance().set(&MockKey::PoolAddr, &pool);
        env.storage().instance().set(&MockKey::NextId, &100_u64);
    }

    pub fn get_pool_address(env: Env) -> Address {
        env.storage().instance().get(&MockKey::PoolAddr).unwrap()
    }

    pub fn supply(
        env: Env,
        caller: Address,
        account_id: u64,
        _spoke_id: u32,
        assets: Vec<(HubAssetKey, i128)>,
    ) -> u64 {
        caller.require_auth();
        let pool = Self::get_pool_address(env.clone());
        let id = if account_id == 0 {
            let next: u64 = env.storage().instance().get(&MockKey::NextId).unwrap_or(100);
            env.storage().instance().set(&MockKey::NextId, &(next + 1));
            env.storage()
                .instance()
                .set(&MockKey::AccountExists(next), &true);
            next
        } else {
            account_id
        };

        for (key, amount) in assets.iter() {
            TokenClient::new(&env, &key.asset).transfer(&caller, &pool, &amount);
            let k = MockKey::Collateral(id, key.hub_id, key.asset.clone());
            let cur: i128 = env.storage().instance().get(&k).unwrap_or(0);
            env.storage().instance().set(&k, &(cur + amount));

            let pool_client = MockPoolClient::new(&env, &pool);
            let cur_res = pool_client.get_reserves(&key);
            pool_client.set_reserves(&key, &(cur_res + amount));
        }
        id
    }

    pub fn withdraw(
        env: Env,
        caller: Address,
        account_id: u64,
        withdrawals: Vec<(HubAssetKey, i128)>,
        to: Option<Address>,
    ) -> Vec<(HubAssetKey, i128)> {
        caller.require_auth();
        let pool = Self::get_pool_address(env.clone());
        let pool_client = MockPoolClient::new(&env, &pool);
        let dest = to.unwrap_or(caller);
        let mut out = Vec::new(&env);

        for (key, req) in withdrawals.iter() {
            let k = MockKey::Collateral(account_id, key.hub_id, key.asset.clone());
            let cur: i128 = env.storage().instance().get(&k).unwrap_or(0);
            let res = pool_client.get_reserves(&key);
            let actual = req.min(cur).min(res);
            env.storage().instance().set(&k, &(cur - actual));
            pool_client.set_reserves(&key, &(res - actual));
            if actual > 0 {
                pool_client.send_out(&key.asset, &dest, &actual);
            }
            out.push_back((key, actual));
        }

        let mut any_left = false;
        for hub in 1..=5_u32 {
            for (key, _) in withdrawals.iter() {
                let k = MockKey::Collateral(account_id, hub, key.asset.clone());
                let cur: i128 = env.storage().instance().get(&k).unwrap_or(0);
                if cur > 0 {
                    any_left = true;
                }
            }
        }
        if !any_left {
            env.storage()
                .instance()
                .set(&MockKey::AccountExists(account_id), &false);
        }
        out
    }

    pub fn get_collateral_amount(env: Env, account_id: u64, hub_asset: HubAssetKey) -> i128 {
        env.storage()
            .instance()
            .get(&MockKey::Collateral(
                account_id,
                hub_asset.hub_id,
                hub_asset.asset,
            ))
            .unwrap_or(0)
    }

    pub fn account_exists(env: Env, account_id: u64) -> bool {
        env.storage()
            .instance()
            .get(&MockKey::AccountExists(account_id))
            .unwrap_or(false)
    }

    pub fn add_yield(env: Env, account_id: u64, hub_asset: HubAssetKey, yield_amt: i128) {
        let pool = Self::get_pool_address(env.clone());
        StellarAssetClient::new(&env, &hub_asset.asset).mint(&pool, &yield_amt);
        let k = MockKey::Collateral(account_id, hub_asset.hub_id, hub_asset.asset.clone());
        let cur: i128 = env.storage().instance().get(&k).unwrap_or(0);
        env.storage().instance().set(&k, &(cur + yield_amt));
        let pool_client = MockPoolClient::new(&env, &pool);
        let res = pool_client.get_reserves(&hub_asset);
        pool_client.set_reserves(&hub_asset, &(res + yield_amt));
    }

    pub fn slash_collateral(env: Env, account_id: u64, hub_asset: HubAssetKey, loss_amt: i128) {
        let k = MockKey::Collateral(account_id, hub_asset.hub_id, hub_asset.asset.clone());
        let cur: i128 = env.storage().instance().get(&k).unwrap_or(0);
        env.storage().instance().set(&k, &(cur - loss_amt).max(0));
    }
}

struct Fixture<'a> {
    env: Env,
    usdc_id: Address,
    pool_id: Address,
    ctrl_id: Address,
    vault_id: Address,
    curator: Address,
    guardian: Address,
    allocator: Address,
    proto_rcpt: Address,
    curator_rcpt: Address,
    partner_rcpt: Address,
    alice: Address,
    bob: Address,
    _marker: core::marker::PhantomData<&'a ()>,
}

fn setup(
    fee_cfg: Option<FeeConfig>,
    rate_limits: Option<RateLimits>,
    timelock_delay: u64,
    whitelist_enabled: bool,
) -> Fixture<'static> {
    let env = Env::default();
    env.mock_all_auths_allowing_non_root_auth();
    env.ledger().with_mut(|l| {
        l.timestamp = 1_000_000;
        l.sequence_number = 100;
    });

    let admin = Address::generate(&env);
    let sac = env.register_stellar_asset_contract_v2(admin);
    let usdc_id = sac.address();

    let pool_id = env.register(MockPool, ());
    let ctrl_id = env.register(MockController, ());
    MockControllerClient::new(&env, &ctrl_id).init(&pool_id);

    let owner = Address::generate(&env);
    let curator = Address::generate(&env);
    let guardian = Address::generate(&env);
    let protocol_admin = Address::generate(&env);
    let allocator = Address::generate(&env);
    let proto_rcpt = Address::generate(&env);
    let curator_rcpt = Address::generate(&env);
    let partner_rcpt = Address::generate(&env);
    let alice = Address::generate(&env);
    let bob = Address::generate(&env);

    let roles = Roles {
        owner: owner.clone(),
        pending_owner: None,
        curator: curator.clone(),
        guardian: guardian.clone(),
        protocol_admin: protocol_admin.clone(),
        allocators: vec![&env, allocator.clone()],
    };

    let fees = fee_cfg.unwrap_or(FeeConfig {
        mgmt_fee_bps: 0,
        perf_fee_bps: 0,
        hurdle_rate_bps: 0,
        protocol_share_bps: 0,
        protocol_perf_fee_bps: 0,
        mgmt_partner_bps: 0,
        perf_partner_bps: 0,
        exit_fee_bps: 0,
        exit_fee_to_vault: true,
        protocol_recipient: proto_rcpt.clone(),
        curator_recipient: curator_rcpt.clone(),
        partner_recipient: partner_rcpt.clone(),
    });

    let limits = rate_limits.unwrap_or(RateLimits {
        deposit: BucketLimit {
            cap: 0,
            window_secs: 86_400,
            available: 0,
            last_update_ts: 1_000_000,
        },
        withdraw: BucketLimit {
            cap: 0,
            window_secs: 86_400,
            available: 0,
            last_update_ts: 1_000_000,
        },
    });

    let vault_id = env.register(
        XoxnoVault,
        (
            String::from_str(&env, "XOXNO USDC Vault"),
            String::from_str(&env, "xUSDC"),
            usdc_id.clone(),
            ctrl_id.clone(),
            7_u32,
            6_u32,
            roles,
            fees,
            limits,
            0_i128,
            0_i128,
            timelock_delay,
            whitelist_enabled,
        ),
    );

    StellarAssetClient::new(&env, &usdc_id).mint(&alice, &10_000_000_000);
    StellarAssetClient::new(&env, &usdc_id).mint(&bob, &10_000_000_000);

    Fixture {
        env,
        usdc_id,
        pool_id,
        ctrl_id,
        vault_id,
        curator,
        guardian,
        allocator,
        proto_rcpt,
        curator_rcpt,
        partner_rcpt,
        alice,
        bob,
        _marker: core::marker::PhantomData,
    }
}

fn add_market_now(f: &Fixture, hub_id: u32, spoke_id: u32, cap: i128) {
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let id = v.submit_add_market(&f.curator, &hub_id, &spoke_id, &cap);
    let cur_ts = f.env.ledger().timestamp();
    let delay = v.get_config().timelock_delay;
    f.env.ledger().with_mut(|l| l.timestamp = cur_ts + delay);
    v.execute_action(&id);
}

#[test]
fn test_sep56_deposit_mint_withdraw_redeem_and_rounding() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let usdc = TokenClient::new(&f.env, &f.usdc_id);

    let shares = v.deposit(&1_000_000, &f.alice, &f.alice);
    assert!(shares > 0);
    assert_eq!(v.balance(&f.alice), shares);
    assert_eq!(v.total_assets(), 1_000_000);

    let bob_shares = 500_000_000_000_i128;
    let assets_spent = v.mint(&bob_shares, &f.bob, &f.bob);
    assert_eq!(v.balance(&f.bob), bob_shares);
    assert!(assets_spent >= 500_000);

    let before = usdc.balance(&f.alice);
    v.withdraw(&500_000, &f.alice, &f.alice, &f.alice);
    assert_eq!(usdc.balance(&f.alice) - before, 500_000);

    let redeemed = v.redeem(&bob_shares, &f.bob, &f.bob, &f.bob);
    assert!(redeemed <= assets_spent);
    assert_eq!(v.balance(&f.bob), 0);
}

#[test]
fn test_inflation_attack_resistance() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let usdc = TokenClient::new(&f.env, &f.usdc_id);

    let s1 = v.deposit(&1, &f.alice, &f.alice);
    assert_eq!(s1, 1_000_000);

    usdc.transfer(&f.alice, &f.vault_id, &1_000_000);

    let s2 = v.deposit(&1_000_000, &f.bob, &f.bob);
    assert!(s2 > 0);
    assert!(v.convert_to_assets(&s2) >= 999_000);
}

#[test]
fn test_multi_market_rebalance_and_position_nft_lifecycle() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let ctrl = MockControllerClient::new(&f.env, &f.ctrl_id);

    add_market_now(&f, 1, 10, 5_000_000);
    add_market_now(&f, 2, 20, 5_000_000);
    v.deposit(&3_000_000, &f.alice, &f.alice);

    v.reallocate(
        &f.allocator,
        &vec![
            &f.env,
            AllocationOp {
                hub_id: 1,
                spoke_id: 10,
                delta: 2_000_000,
            },
            AllocationOp {
                hub_id: 2,
                spoke_id: 20,
                delta: 1_000_000,
            },
        ],
    );

    assert_eq!(v.idle_assets(), 0);
    assert_eq!(v.deployed_assets(), 3_000_000);
    let acct10 = v.get_spoke_account(&10).unwrap();
    let acct20 = v.get_spoke_account(&20).unwrap();
    assert_ne!(acct10, acct20);
    assert!(ctrl.account_exists(&acct10));

    v.reallocate(
        &f.allocator,
        &vec![
            &f.env,
            AllocationOp {
                hub_id: 1,
                spoke_id: 10,
                delta: -2_000_000,
            },
            AllocationOp {
                hub_id: 2,
                spoke_id: 20,
                delta: 2_000_000,
            },
        ],
    );
    assert_eq!(v.get_spoke_account(&10), None);
    assert!(!ctrl.account_exists(&acct10));
    assert_eq!(v.deployed_assets(), 3_000_000);
}

#[test]
fn test_withdraw_queue_waterfall_skips_illiquid_hub() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let pool = MockPoolClient::new(&f.env, &f.pool_id);

    add_market_now(&f, 1, 10, 5_000_000);
    add_market_now(&f, 2, 20, 5_000_000);
    v.deposit(&2_000_000, &f.alice, &f.alice);

    v.reallocate(
        &f.allocator,
        &vec![
            &f.env,
            AllocationOp {
                hub_id: 1,
                spoke_id: 10,
                delta: 1_000_000,
            },
            AllocationOp {
                hub_id: 2,
                spoke_id: 20,
                delta: 1_000_000,
            },
        ],
    );

    pool.set_reserves(
        &HubAssetKey {
            hub_id: 1,
            asset: f.usdc_id.clone(),
        },
        &100_000,
    );

    v.withdraw(&800_000, &f.alice, &f.alice, &f.alice);
    assert_eq!(v.deployed_assets(), 1_200_000);
}

#[test]
fn test_fees_mgmt_hwm_hurdle_and_three_way_split() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let ctrl = MockControllerClient::new(&f.env, &f.ctrl_id);

    let mut fee_cfg = v.get_fee_config();
    fee_cfg.mgmt_fee_bps = 200;
    fee_cfg.perf_fee_bps = 2000;
    fee_cfg.hurdle_rate_bps = 500;
    fee_cfg.mgmt_partner_bps = 5000;
    fee_cfg.perf_partner_bps = 2000;
    let act = v.submit_fee_config(&f.curator, &fee_cfg);
    v.execute_action(&act);
    v.set_protocol_fee(&1000, &0, &f.proto_rcpt);

    add_market_now(&f, 1, 10, 100_000_000);
    v.deposit(&10_000_000, &f.alice, &f.alice);
    v.reallocate(
        &f.allocator,
        &vec![
            &f.env,
            AllocationOp {
                hub_id: 1,
                spoke_id: 10,
                delta: 10_000_000,
            },
        ],
    );

    let secs_per_year = MILLISECONDS_PER_YEAR / MS_PER_SECOND;
    f.env.ledger().with_mut(|l| l.timestamp += secs_per_year);

    let acct10 = v.get_spoke_account(&10).unwrap();
    ctrl.add_yield(
        &acct10,
        &HubAssetKey {
            hub_id: 1,
            asset: f.usdc_id.clone(),
        },
        &2_000_000,
    );

    v.harvest_fees();
    assert!(v.balance(&f.proto_rcpt) > 0);
    assert!(v.balance(&f.partner_rcpt) > 0);
    assert!(v.balance(&f.curator_rcpt) > v.balance(&f.partner_rcpt));

    let hwm_before = v.get_fee_state().hwm_pps_ray;
    f.env.ledger().with_mut(|l| l.timestamp += secs_per_year);
    v.harvest_fees();
    assert!(v.get_fee_state().hwm_pps_ray > hwm_before);
}

#[test]
fn test_protocol_perf_floor_on_zero_fee_promo_vault() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let ctrl = MockControllerClient::new(&f.env, &f.ctrl_id);

    v.set_protocol_fee(&0, &500, &f.proto_rcpt);

    add_market_now(&f, 1, 10, 100_000_000);
    v.deposit(&10_000_000, &f.alice, &f.alice);
    v.reallocate(
        &f.allocator,
        &vec![
            &f.env,
            AllocationOp {
                hub_id: 1,
                spoke_id: 10,
                delta: 10_000_000,
            },
        ],
    );

    f.env.ledger().with_mut(|l| l.timestamp += 86_400);
    let acct10 = v.get_spoke_account(&10).unwrap();
    ctrl.add_yield(
        &acct10,
        &HubAssetKey {
            hub_id: 1,
            asset: f.usdc_id.clone(),
        },
        &1_000_000,
    );

    v.harvest_fees();
    assert!(v.balance(&f.proto_rcpt) > 0);
    assert_eq!(v.balance(&f.curator_rcpt), 0);
    assert_eq!(v.balance(&f.partner_rcpt), 0);
}

#[test]
fn test_exit_fee_to_partner() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let usdc = TokenClient::new(&f.env, &f.usdc_id);

    let mut cfg = v.get_fee_config();
    cfg.exit_fee_bps = 100;
    cfg.exit_fee_to_vault = false;
    let act = v.submit_fee_config(&f.curator, &cfg);
    v.execute_action(&act);

    let shares = v.deposit(&1_000_000, &f.alice, &f.alice);
    let partner_before = usdc.balance(&f.partner_rcpt);
    let net = v.redeem(&shares, &f.alice, &f.alice, &f.alice);
    assert_eq!(net, 990_000);
    assert_eq!(usdc.balance(&f.partner_rcpt) - partner_before, 10_000);
}

#[test]
fn test_sliding_window_rate_limits_and_refill() {
    let limits = RateLimits {
        deposit: BucketLimit {
            cap: 1_000_000,
            window_secs: 1000,
            available: 1_000_000,
            last_update_ts: 1_000_000,
        },
        withdraw: BucketLimit {
            cap: 500_000,
            window_secs: 1000,
            available: 500_000,
            last_update_ts: 1_000_000,
        },
    };
    let f = setup(None, Some(limits), 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);

    v.deposit(&1_000_000, &f.alice, &f.alice);
    assert!(v.try_deposit(&1, &f.bob, &f.bob).is_err());

    f.env.ledger().with_mut(|l| l.timestamp += 500);
    assert_eq!(v.max_deposit(&f.bob), 500_000);
    v.deposit(&500_000, &f.bob, &f.bob);

    assert!(v.try_withdraw(&500_001, &f.alice, &f.alice, &f.alice).is_err());
    v.withdraw(&500_000, &f.alice, &f.alice, &f.alice);
}

#[test]
fn test_security_allocator_cannot_breach_caps_or_reserve() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);

    add_market_now(&f, 1, 10, 1_000_000);
    v.set_min_idle_reserve(&f.curator, &500_000);
    v.deposit(&2_000_000, &f.alice, &f.alice);

    assert!(v
        .try_reallocate(
            &f.allocator,
            &vec![
                &f.env,
                AllocationOp {
                    hub_id: 1,
                    spoke_id: 10,
                    delta: 1_200_000,
                }
            ]
        )
        .is_err());

    let act = v.submit_increase_cap(&f.curator, &1, &10, &2_000_000);
    v.execute_action(&act);
    assert!(v
        .try_reallocate(
            &f.allocator,
            &vec![
                &f.env,
                AllocationOp {
                    hub_id: 1,
                    spoke_id: 10,
                    delta: 1_600_000,
                }
            ]
        )
        .is_err());

    assert!(v
        .try_reallocate(
            &f.allocator,
            &vec![
                &f.env,
                AllocationOp {
                    hub_id: 9,
                    spoke_id: 99,
                    delta: 100_000,
                }
            ]
        )
        .is_err());
}

#[test]
fn test_security_timelock_guardian_veto_and_instant_cap_zero() {
    let f = setup(None, None, 86_400, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);

    let act = v.submit_add_market(&f.curator, &1, &10, &5_000_000);
    assert!(v.try_execute_action(&act).is_err());

    v.veto_action(&f.guardian, &act);
    f.env.ledger().with_mut(|l| l.timestamp += 86_400);
    assert!(v.try_execute_action(&act).is_err());

    add_market_now(&f, 1, 10, 5_000_000);
    v.decrease_cap(&f.guardian, &1, &10, &0);
    v.set_paused_deposits(&f.guardian, &true);
    assert!(v.try_deposit(&100_000, &f.alice, &f.alice).is_err());
}

#[test]
fn test_whitelist_auto_supply_2step_owner_and_reward_sweep() {
    let f = setup(None, None, 0, true);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);

    assert!(v.try_deposit(&100_000, &f.alice, &f.alice).is_err());

    v.set_whitelist(&f.curator, &vec![&f.env, f.alice.clone()], &true);
    add_market_now(&f, 1, 10, 5_000_000);
    v.set_auto_supply(&f.curator, &true, &1, &10, &100_000);

    v.deposit(&1_000_000, &f.alice, &f.alice);
    assert_eq!(v.deployed_assets(), 1_000_000);

    v.propose_owner(&f.bob);
    v.accept_owner();
    assert_eq!(v.get_roles().owner, f.bob);

    assert!(v
        .try_sweep_reward(&f.curator, &f.usdc_id, &f.curator_rcpt)
        .is_err());
    assert!(v
        .try_sweep_reward(&f.curator, &f.vault_id, &f.curator_rcpt)
        .is_err());

    let reward_sac = f
        .env
        .register_stellar_asset_contract_v2(Address::generate(&f.env));
    let reward_id = reward_sac.address();
    StellarAssetClient::new(&f.env, &reward_id).mint(&f.vault_id, &777_000);
    v.sweep_reward(&f.curator, &reward_id, &f.curator_rcpt);
    assert_eq!(
        TokenClient::new(&f.env, &reward_id).balance(&f.curator_rcpt),
        777_000
    );
}

#[test]
fn test_events_and_rate_limit_validation() {
    use soroban_sdk::testutils::Events as _;

    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);

    v.deposit(&1_000_000, &f.alice, &f.alice);
    assert!(!f.env.events().all().events().is_empty());

    let bad_limits = RateLimits {
        deposit: BucketLimit {
            cap: -1,
            window_secs: 1000,
            available: 0,
            last_update_ts: 1_000_000,
        },
        withdraw: BucketLimit {
            cap: 0,
            window_secs: 1000,
            available: 0,
            last_update_ts: 1_000_000,
        },
    };
    assert!(v.try_set_rate_limits(&f.curator, &bad_limits).is_err());

    assert!(v.try_deposit(&0, &f.alice, &f.alice).is_err());
    assert!(v.try_withdraw(&0, &f.alice, &f.alice, &f.alice).is_err());
}

fn make_sync(asset: Address, cash: i128, supplied_assets: i128, borrowed_assets: i128) -> PoolSyncData {
    // 7 decimals -> 10^20 scale factor to RAY (10^27)
    let scale = 100_000_000_000_000_000_000_i128;
    PoolSyncData {
        params: MarketParamsRaw {
            max_borrow_rate: 0,
            base_borrow_rate: 0,
            slope1: 0,
            slope2: 0,
            slope3: 0,
            mid_utilization: 0,
            optimal_utilization: 0,
            max_utilization: RAY,
            reserve_factor: 0,
            is_flashloanable: false,
            flashloan_fee: 0,
            asset_id: asset,
            asset_decimals: 7,
        },
        state: PoolStateRaw {
            supplied: supplied_assets * scale,
            borrowed: borrowed_assets * scale,
            revenue: 0,
            borrow_index: RAY,
            supply_index: RAY,
            last_timestamp: 1_000_000,
            cash,
        },
    }
}

#[test]
fn test_backing_shortfall_blocks_entry_until_recapitalized() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let pool = MockPoolClient::new(&f.env, &f.pool_id);

    add_market_now(&f, 1, 10, 10_000_000);
    add_market_now(&f, 2, 20, 10_000_000);

    // Deposit and allocate ONLY to hub 1 (hub 2 is unexposed).
    v.deposit(&2_000_000, &f.alice, &f.alice);
    v.reallocate(
        &f.allocator,
        &vec![
            &f.env,
            AllocationOp {
                hub_id: 1,
                spoke_id: 10,
                delta: 2_000_000,
            },
        ],
    );

    // Shortfall on unexposed hub 2 does NOT block entry.
    let hub2 = HubAssetKey {
        hub_id: 2,
        asset: f.usdc_id.clone(),
    };
    pool.set_sync_data(&hub2, &make_sync(f.usdc_id.clone(), 0, 1_000_000, 0));
    v.deposit(&100_000, &f.bob, &f.bob);

    // Shortfall on exposed hub 1 (claims 2_000_000 > cash 1_500_000 + debt 0) blocks deposit & mint.
    let hub1 = HubAssetKey {
        hub_id: 1,
        asset: f.usdc_id.clone(),
    };
    pool.set_sync_data(&hub1, &make_sync(f.usdc_id.clone(), 1_500_000, 2_000_000, 0));
    assert!(v.try_deposit(&100_000, &f.bob, &f.bob).is_err());
    assert!(v.try_mint(&100_000, &f.bob, &f.bob).is_err());

    // Recapitalize hub 1 -> entry succeeds again.
    pool.set_sync_data(&hub1, &make_sync(f.usdc_id.clone(), 2_000_000, 2_000_000, 0));
    v.deposit(&100_000, &f.bob, &f.bob);
}

#[test]
fn test_zero_mgmt_and_perf_fee_in_drawdown() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let ctrl = MockControllerClient::new(&f.env, &f.ctrl_id);

    let mut fee_cfg = v.get_fee_config();
    fee_cfg.mgmt_fee_bps = 200; // 2%
    fee_cfg.perf_fee_bps = 2000; // 20%
    let act = v.submit_fee_config(&f.curator, &fee_cfg);
    v.execute_action(&act);

    add_market_now(&f, 1, 10, 100_000_000);
    v.deposit(&10_000_000, &f.alice, &f.alice);
    v.reallocate(
        &f.allocator,
        &vec![
            &f.env,
            AllocationOp {
                hub_id: 1,
                spoke_id: 10,
                delta: 10_000_000,
            },
        ],
    );

    // Establish HWM after 1 year of positive yield.
    let secs_per_year = MILLISECONDS_PER_YEAR / MS_PER_SECOND;
    let acct10 = v.get_spoke_account(&10).unwrap();
    let key = HubAssetKey {
        hub_id: 1,
        asset: f.usdc_id.clone(),
    };
    ctrl.add_yield(&acct10, &key, &1_000_000);
    f.env.ledger().with_mut(|l| l.timestamp += secs_per_year);
    v.harvest_fees();
    let curator_before = v.balance(&f.curator_rcpt);
    assert!(curator_before > 0);

    // Simulate bad-debt drawdown dropping PPS below HWM.
    ctrl.slash_collateral(&acct10, &key, &3_000_000);
    f.env.ledger().with_mut(|l| l.timestamp += secs_per_year);
    v.harvest_fees();
    assert_eq!(v.balance(&f.curator_rcpt), curator_before);

    // Recover above HWM -> fees resume.
    ctrl.add_yield(&acct10, &key, &5_000_000);
    f.env.ledger().with_mut(|l| l.timestamp += secs_per_year);
    v.harvest_fees();
    assert!(v.balance(&f.curator_rcpt) > curator_before);
}

#[test]
fn test_emergency_pause_withdrawals() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);

    let shares = v.deposit(&1_000_000, &f.alice, &f.alice);
    v.set_paused_withdrawals(&f.guardian, &true);
    assert_eq!(v.max_withdraw(&f.alice), 0);
    assert_eq!(v.max_redeem(&f.alice), 0);
    assert!(v.try_withdraw(&100_000, &f.alice, &f.alice, &f.alice).is_err());
    assert!(v.try_redeem(&shares, &f.alice, &f.alice, &f.alice).is_err());

    v.set_paused_withdrawals(&f.guardian, &false);
    assert_eq!(v.max_redeem(&f.alice), shares);
    v.redeem(&shares, &f.alice, &f.alice, &f.alice);
}

#[test]
fn test_rounding_loop_cannot_extract_profit() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let usdc = TokenClient::new(&f.env, &f.usdc_id);

    // Seed vault with bob's deposit + odd donation.
    v.deposit(&1_000_003, &f.bob, &f.bob);
    usdc.transfer(&f.bob, &f.vault_id, &37);

    let alice_start = usdc.balance(&f.alice);
    let primes = [7_i128, 13, 29, 97, 251, 997, 4999, 10007, 31337, 65521];
    for i in 0..50_usize {
        let amt = primes[i % primes.len()];
        let s = v.deposit(&amt, &f.alice, &f.alice);
        v.redeem(&s, &f.alice, &f.alice, &f.alice);
        let minted_assets = v.mint(&s, &f.alice, &f.alice);
        if minted_assets > 1 {
            v.withdraw(&(minted_assets - 1), &f.alice, &f.alice, &f.alice);
        }
        let rem = v.balance(&f.alice);
        if rem > 0 && v.preview_redeem(&rem) > 0 {
            v.redeem(&rem, &f.alice, &f.alice, &f.alice);
        }
    }

    assert!(usdc.balance(&f.alice) <= alice_start);
    assert_eq!(
        v.balance(&f.alice) + v.balance(&f.bob),
        v.total_supply()
    );
}

#[test]
fn test_donation_and_harvest_sandwich_cannot_profit() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);
    let usdc = TokenClient::new(&f.env, &f.usdc_id);

    let mut fee_cfg = v.get_fee_config();
    fee_cfg.perf_fee_bps = 2000;
    let act = v.submit_fee_config(&f.curator, &fee_cfg);
    v.execute_action(&act);

    // Bob is an existing depositor.
    v.deposit(&5_000_000, &f.bob, &f.bob);

    let alice_start = usdc.balance(&f.alice);
    let s = v.deposit(&1_000_000, &f.alice, &f.alice);
    // Alice donates directly to inflate PPS, harvests fees, then redeems.
    usdc.transfer(&f.alice, &f.vault_id, &500_000);
    f.env.ledger().with_mut(|l| l.timestamp += 86_400);
    v.harvest_fees();
    v.redeem(&s, &f.alice, &f.alice, &f.alice);

    assert!(usdc.balance(&f.alice) < alice_start);
}

#[test]
fn test_unauthorized_burn_and_transfer_from_blocked() {
    let f = setup(None, None, 0, false);
    let v = XoxnoVaultClient::new(&f.env, &f.vault_id);

    let shares = v.deposit(&1_000_000, &f.alice, &f.alice);

    // Non-owner cannot withdraw/redeem without allowance.
    assert!(v.try_withdraw(&100_000, &f.bob, &f.alice, &f.bob).is_err());
    assert!(v.try_redeem(&100_000, &f.bob, &f.alice, &f.bob).is_err());
    assert!(v.try_transfer_from(&f.bob, &f.alice, &f.bob, &100_000).is_err());

    // Approve with expiration in the past -> blocked.
    let cur_seq = f.env.ledger().sequence();
    v.approve(&f.alice, &f.bob, &shares, &(cur_seq - 1));
    assert!(v.try_transfer_from(&f.bob, &f.alice, &f.bob, &100_000).is_err());
    assert!(v.try_redeem(&100_000, &f.bob, &f.alice, &f.bob).is_err());

    // Approve less than requested -> blocked.
    v.approve(&f.alice, &f.bob, &50_000, &(cur_seq + 100));
    assert!(v.try_transfer_from(&f.bob, &f.alice, &f.bob, &100_000).is_err());
    assert!(v.try_withdraw(&100_000, &f.bob, &f.alice, &f.bob).is_err());
}
