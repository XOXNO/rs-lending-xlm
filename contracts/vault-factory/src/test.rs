#![cfg(test)]

use soroban_sdk::{
    contract, contractimpl,
    testutils::{Address as _, Events},
    Address, BytesN, Env, IntoVal, String, TryFromVal, Val, Vec,
};

#[contract]
struct UninitializedContract;

#[contractimpl]
impl UninitializedContract {}

use crate::{
    guards, ops::build_constructor_args, storage, BucketLimit, DeployVaultParams, FeeConfig,
    RateLimits, Roles, XoxnoVaultFactory, XoxnoVaultFactoryClient,
};

fn setup_factory(env: &Env) -> (Address, Address, Address, Address, BytesN<32>) {
    let admin = Address::generate(env);
    let protocol_admin = Address::generate(env);
    let controller = Address::generate(env);
    let hash1 = BytesN::from_array(env, &[1u8; 32]);

    let factory_id = env.register(
        XoxnoVaultFactory,
        (
            admin.clone(),
            protocol_admin.clone(),
            controller.clone(),
            hash1.clone(),
        ),
    );
    (factory_id, admin, protocol_admin, controller, hash1)
}

fn sample_deploy_params(env: &Env) -> DeployVaultParams {
    let owner = Address::generate(env);
    let curator = Address::generate(env);
    let guardian = Address::generate(env);
    let protocol_admin = Address::generate(env);
    let protocol_recipient = Address::generate(env);
    let curator_recipient = Address::generate(env);
    let partner_recipient = Address::generate(env);

    DeployVaultParams {
        salt: BytesN::from_array(env, &[7u8; 32]),
        name: String::from_str(env, "XOXNO XLM Vault"),
        symbol: String::from_str(env, "xXLM"),
        asset: Address::generate(env),
        decimals: 7,
        decimals_offset: 3,
        roles: Roles {
            owner,
            pending_owner: None,
            curator,
            guardian,
            protocol_admin,
            allocators: Vec::new(env),
        },
        fee_config: FeeConfig {
            mgmt_fee_bps: 100,
            perf_fee_bps: 1_000,
            hurdle_rate_bps: 200,
            protocol_share_bps: 2_000,
            protocol_perf_fee_bps: 500,
            mgmt_partner_bps: 0,
            perf_partner_bps: 0,
            exit_fee_bps: 10,
            exit_fee_to_vault: true,
            protocol_recipient,
            curator_recipient,
            partner_recipient,
        },
        rate_limits: RateLimits {
            deposit: BucketLimit {
                cap: 1_000_000,
                window_secs: 3_600,
                available: 1_000_000,
                last_update_ts: 0,
            },
            withdraw: BucketLimit {
                cap: 500_000,
                window_secs: 3_600,
                available: 500_000,
                last_update_ts: 0,
            },
        },
        tvl_cap: 10_000_000,
        min_idle_reserve: 100_000,
        timelock_delay: 86_400,
        whitelist_enabled: false,
    }
}

#[test]
fn test_factory_init_and_wasm_update() {
    let env = Env::default();
    env.mock_all_auths();

    let (factory_id, admin, protocol_admin, controller, hash1) = setup_factory(&env);
    let hash2 = BytesN::from_array(&env, &[2u8; 32]);
    let client = XoxnoVaultFactoryClient::new(&env, &factory_id);

    let cfg = client.get_config();
    assert_eq!(cfg.admin, admin);
    assert_eq!(cfg.protocol_admin, protocol_admin);
    assert_eq!(cfg.controller, controller);
    assert_eq!(cfg.vault_wasm_hash, hash1);
    assert_eq!(client.get_vaults().len(), 0);
    assert_eq!(client.get_vault_count(), 0);

    client.set_wasm_hash(&hash2);
    assert_eq!(env.events().all().events().len(), 1);
    assert_eq!(client.get_config().vault_wasm_hash, hash2);
}

#[test]
#[should_panic(expected = "Error(Contract, #1)")]
fn test_double_init_panics() {
    let env = Env::default();
    env.mock_all_auths();

    let (factory_id, admin, protocol_admin, controller, hash1) = setup_factory(&env);
    env.as_contract(&factory_id, || {
        XoxnoVaultFactory::__constructor(env.clone(), admin, protocol_admin, controller, hash1);
    });
}

#[test]
#[should_panic]
fn test_set_wasm_hash_unauthorized_panics() {
    let env = Env::default();
    let (factory_id, _, _, _, _) = setup_factory(&env);
    let client = XoxnoVaultFactoryClient::new(&env, &factory_id);
    let hash2 = BytesN::from_array(&env, &[2u8; 32]);

    client.set_wasm_hash(&hash2);
}

#[test]
#[should_panic(expected = "Error(Contract, #2)")]
fn test_get_config_not_initialized_panics() {
    let env = Env::default();
    let contract_id = env.register(UninitializedContract, ());
    env.as_contract(&contract_id, || {
        let _ = storage::get_config(&env);
    });
}

#[test]
fn test_deploy_params_validation_and_vault_abi_compat() {
    let env = Env::default();
    let controller = Address::generate(&env);
    let factory_protocol_admin = Address::generate(&env);
    let params = sample_deploy_params(&env);
    assert_ne!(params.roles.protocol_admin, factory_protocol_admin);

    guards::validate_deploy_params(&env, &params);

    let args = build_constructor_args(&env, &controller, &factory_protocol_admin, &params);
    assert_eq!(args.len(), 13);

    // Verify controller and roles.protocol_admin are pinned to factory config.
    let encoded_controller = Address::try_from_val(&env, &args.get(3).unwrap()).unwrap();
    assert_eq!(encoded_controller, controller);
    let encoded_roles = xoxno_vault::storage::Roles::try_from_val(&env, &args.get(6).unwrap()).unwrap();
    assert_eq!(encoded_roles.protocol_admin, factory_protocol_admin);
    assert_eq!(encoded_roles.owner, params.roles.owner);
    assert_eq!(encoded_roles.curator, params.roles.curator);

    // Verify typed structs match xoxno-vault's #[contracttype] wire layout.
    let roles_val: Val = params.roles.clone().into_val(&env);
    let vault_roles = xoxno_vault::storage::Roles::try_from_val(&env, &roles_val).unwrap();
    assert_eq!(vault_roles.owner, params.roles.owner);
    assert_eq!(vault_roles.curator, params.roles.curator);

    let fee_val: Val = params.fee_config.clone().into_val(&env);
    let vault_fees = xoxno_vault::storage::FeeConfig::try_from_val(&env, &fee_val).unwrap();
    assert_eq!(vault_fees.mgmt_fee_bps, params.fee_config.mgmt_fee_bps);
    assert_eq!(vault_fees.exit_fee_to_vault, params.fee_config.exit_fee_to_vault);

    let limits_val: Val = params.rate_limits.clone().into_val(&env);
    let vault_limits = xoxno_vault::storage::RateLimits::try_from_val(&env, &limits_val).unwrap();
    assert_eq!(vault_limits.deposit.cap, params.rate_limits.deposit.cap);
    assert_eq!(vault_limits.withdraw.window_secs, params.rate_limits.withdraw.window_secs);
}

#[test]
#[should_panic(expected = "Error(Contract, #4)")]
fn test_deploy_params_negative_tvl_cap_panics() {
    let env = Env::default();
    let mut params = sample_deploy_params(&env);
    params.tvl_cap = -1;
    guards::validate_deploy_params(&env, &params);
}

#[test]
#[should_panic(expected = "Error(Contract, #4)")]
fn test_deploy_params_negative_idle_reserve_panics() {
    let env = Env::default();
    let mut params = sample_deploy_params(&env);
    params.min_idle_reserve = -1;
    guards::validate_deploy_params(&env, &params);
}
