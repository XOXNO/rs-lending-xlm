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
    assert_eq!(factory.get_config(), second);
}
