use soroban_sdk::testutils::Address as _;
use soroban_sdk::{token::StellarAssetClient, vec, Address, Bytes, BytesN};
use test_harness::wasm::read_wasm_artifact;
use test_harness::LendingTest;
use xoxno_vault::{Action, Allocation, XoxnoVaultClient};
use xoxno_vault_factory::{FactoryConfig, XoxnoVaultFactory, XoxnoVaultFactoryClient};

use crate::helpers::{hub, lending, params, protocol, DAY, U};

fn factory(t: &LendingTest) -> (XoxnoVaultFactoryClient<'static>, FactoryConfig) {
    let e = &t.env;
    let wasm = read_wasm_artifact("VAULT_WASM_PATH", "xoxno_vault.wasm");
    let mut protocol = protocol(t);
    protocol.fee.share_bps = 1000;
    let config = FactoryConfig {
        admin: Address::generate(e),
        vault_wasm_hash: e
            .deployer()
            .upload_contract_wasm(Bytes::from_slice(e, &wasm)),
        protocol,
    };
    let id = e.register(XoxnoVaultFactory, (config.clone(),));
    (XoxnoVaultFactoryClient::new(e, &id), config)
}

#[test]
fn a_vault_gets_the_protocol_values_from_the_factory() {
    let t = lending();
    let (f, config) = factory(&t);
    let deployer = Address::generate(&t.env);
    let salt = BytesN::from_array(&t.env, &[7; 32]);
    let id = f.deploy_vault(&deployer, &salt, &params(&t, &deployer));
    let state = XoxnoVaultClient::new(&t.env, &id).get_state();
    assert_eq!(state.controller, config.protocol.controller);
    assert_eq!(state.protocol_admin, config.protocol.admin);
    assert_eq!(state.protocol_fee, config.protocol.fee);
    assert_eq!(state.owner, deployer);
    assert_eq!(state.timelock_delay, DAY);
}

#[test]
fn factory_wasm_opens_and_closes_a_real_controller_account() {
    let mut t = lending();
    let (f, _) = factory(&t);
    let e = t.env.clone();
    let owner = Address::generate(&e);
    let params = params(&t, &owner);
    let id = f.deploy_vault(&owner, &BytesN::from_array(&e, &[3; 32]), &params);
    let vault = XoxnoVaultClient::new(&e, &id);
    let action = vault.submit_action(&owner, &Action::RaiseCap(hub(1), U));
    t.advance_time(DAY);
    vault.execute_action(&action);
    StellarAssetClient::new(&e, &params.asset).mint(&owner, &U);
    let shares = vault.deposit(&U, &owner, &owner, &owner);
    vault.reallocate(
        &owner,
        &vec![
            &e,
            Allocation {
                market: hub(1),
                delta: U,
            },
        ],
    );
    let account = vault.get_state().accounts.get_unchecked(1);
    assert_eq!(t.nft_owner_of(account), id);
    assert_eq!(vault.max_redeem(&owner), shares);
    assert_eq!(vault.redeem(&shares, &owner, &owner, &owner), U);
    assert!(vault.get_state().accounts.is_empty());
    assert!(!t.account_exists(account));
    assert!(!t.try_nft_owner_of(account));
}

#[test]
fn deployers_can_use_the_same_salt() {
    let t = lending();
    let (f, _) = factory(&t);
    let salt = BytesN::from_array(&t.env, &[7; 32]);
    let deploy = |who: &Address| f.try_deploy_vault(who, &salt, &params(&t, who));
    let (a, b) = (Address::generate(&t.env), Address::generate(&t.env));
    assert_ne!(deploy(&a).unwrap().unwrap(), deploy(&b).unwrap().unwrap());
    assert!(deploy(&a).is_err());
}

#[test]
fn the_factory_cannot_deploy_an_invalid_vault() {
    let t = lending();
    let (f, _) = factory(&t);
    let who = Address::generate(&t.env);
    let mut p = params(&t, &who);
    let salt = BytesN::from_array(&t.env, &[1; 32]);
    // Select the expected minimum independently of the binary under test.
    let minimum = match std::env::var("VAULT_TEST_TIMELOCK").as_deref() {
        Err(std::env::VarError::NotPresent) | Ok("standard") => DAY,
        Ok("short") => 60,
        _ => panic!("expected VAULT_TEST_TIMELOCK=standard or short"),
    };
    for delay in [0, minimum - 1] {
        p.timelock_delay = delay;
        assert!(f.try_deploy_vault(&who, &salt, &p).is_err());
    }
    p.timelock_delay = minimum;
    let id = f.deploy_vault(&who, &salt, &p);
    assert_eq!(
        XoxnoVaultClient::new(&t.env, &id)
            .get_state()
            .timelock_delay,
        minimum
    );
}

#[test]
fn only_the_admin_changes_the_factory() {
    let t = lending();
    let (f, config) = factory(&t);
    let mut next = config.clone();
    next.admin = Address::generate(&t.env);
    next.vault_wasm_hash = BytesN::from_array(&t.env, &[9; 32]);
    next.protocol.fee.share_bps = 2000;
    f.set_config(&next);
    assert_eq!(t.env.auths()[0].0, config.admin);
    assert_eq!(f.get_config(), next);
    f.set_config(&config);
    assert_eq!(t.env.auths()[0].0, next.admin);

    t.env.set_auths(&[]);
    assert!(f.try_set_config(&next).is_err());
}

proptest::proptest! {
    #![proptest_config(crate::vault_cases::config(8))]
    #[test]
    fn deployed_vaults_keep_the_protocol_terms_at_creation(
        salt in proptest::array::uniform32(proptest::num::u8::ANY),
        split in 0_u32..=10_000,
        floor in 0_u32..=3_000,
    ) {
        let t = lending();
        let e = &t.env;
        let (f, initial) = factory(&t);
        let salt = BytesN::from_array(e, &salt);
        let deploy = || {
            let who = Address::generate(e);
            let id = f.deploy_vault(&who, &salt, &params(&t, &who));
            XoxnoVaultClient::new(e, &id)
        };
        let old = deploy();
        let mut next = initial.clone();
        next.protocol.admin = Address::generate(e);
        next.protocol.fee.share_bps = split;
        next.protocol.fee.perf_floor_bps = floor;
        next.protocol.fee.recipient = Address::generate(e);
        f.set_config(&next);
        let new = deploy();
        assert_ne!(old.address, new.address);
        for (client, config) in [(old, initial), (new, next)] {
            let state = client.get_state();
            assert_eq!(state.protocol_admin, config.protocol.admin);
            assert_eq!(state.protocol_fee, config.protocol.fee);
            assert_eq!(state.controller, config.protocol.controller);
        }
    }
}
