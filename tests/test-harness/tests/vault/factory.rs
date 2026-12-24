use soroban_sdk::testutils::Address as _;
use soroban_sdk::{Address, Bytes, BytesN};
use test_harness::wasm::read_wasm_artifact;
use test_harness::LendingTest;
use xoxno_vault::XoxnoVaultClient;
use xoxno_vault_factory::{FactoryConfig, XoxnoVaultFactory, XoxnoVaultFactoryClient};

use crate::helpers::{lending, params, protocol, DAY};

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
    p.timelock_delay = 0;
    let salt = BytesN::from_array(&t.env, &[1; 32]);
    assert!(f.try_deploy_vault(&who, &salt, &p).is_err());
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
