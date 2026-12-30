//! Factory configuration. Deployment runs in `tests/test-harness/tests/vault`.

use soroban_sdk::testutils::Address as _;
use soroban_sdk::{Address, BytesN, Env};
use vault_interface::{ProtocolConfig, ProtocolFee};
use xoxno_vault_factory::{FactoryConfig, XoxnoVaultFactory, XoxnoVaultFactoryClient};

fn config(e: &Env, hash: u8) -> FactoryConfig {
    FactoryConfig {
        admin: Address::generate(e),
        vault_wasm_hash: BytesN::from_array(e, &[hash; 32]),
        protocol: ProtocolConfig {
            controller: Address::generate(e),
            admin: Address::generate(e),
            fee: ProtocolFee {
                share_bps: 1000,
                perf_floor_bps: 500,
                recipient: Address::generate(e),
            },
        },
    }
}

#[test]
fn only_the_current_admin_replaces_the_configuration() {
    let e = Env::default();
    let (first, second) = (config(&e, 1), config(&e, 2));
    let id = e.register(XoxnoVaultFactory, (first.clone(),));
    let factory = XoxnoVaultFactoryClient::new(&e, &id);
    assert_eq!(factory.get_config(), first);
    assert!(factory.try_set_config(&second).is_err());

    e.mock_all_auths();
    factory.set_config(&second);
    assert_eq!(e.auths()[0].0, first.admin);
    assert_eq!(e.auths()[1].0, second.admin);
    factory.set_config(&second);
    assert_eq!(e.auths().len(), 1);
    assert_eq!(factory.get_config(), second);
}

#[test]
fn fee_boundaries_are_checked_before_saving_defaults() {
    let e = Env::default();
    e.mock_all_auths();
    let mut valid = config(&e, 1);
    valid.protocol.fee.share_bps = 10000;
    valid.protocol.fee.perf_floor_bps = 3000;
    let id = e.register(XoxnoVaultFactory, (valid.clone(),));
    let c = XoxnoVaultFactoryClient::new(&e, &id);
    for (share, floor) in [(10001, 3000), (10000, 3001)] {
        let mut next = valid.clone();
        next.protocol.fee.share_bps = share;
        next.protocol.fee.perf_floor_bps = floor;
        assert!(c.try_set_config(&next).is_err());
        assert_eq!(c.get_config(), valid);
    }
}
