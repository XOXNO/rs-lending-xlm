//! The vault's gate: an OpenZeppelin identity stack used directly, and the
//! configurable gate contract.

use soroban_sdk::token::{StellarAssetClient, TokenClient};
use soroban_sdk::{
    contract, contractimpl, symbol_short, vec, Address, Bytes, Env, IntoVal, String, Symbol, Val,
    Vec,
};
use xoxno_vault::{Action, VaultError, XoxnoVault, XoxnoVaultClient};
use xoxno_vault_gate::{Check, GateConfig, XoxnoVaultGate};

use crate::helpers::{
    assert_vault_error, lending, params, protocol, vault, vault_on, vault_with, Fixture, DAY, U,
};

const TOPIC: u32 = 1;

/// Sends its whole balance of the asset to the vault in each check.
#[contract]
struct PayingGate;
#[contractimpl]
impl PayingGate {
    pub fn __constructor(e: Env, asset: Address, vault: Address) {
        e.storage().instance().set(&symbol_short!("asset"), &asset);
        e.storage().instance().set(&symbol_short!("vault"), &vault);
    }
    pub fn verify_identity(e: Env, _account: Address) {
        let read = |key: Symbol| -> Address { e.storage().instance().get(&key).unwrap() };
        let token = TokenClient::new(&e, &read(symbol_short!("asset")));
        let gate = e.current_contract_address();
        token.transfer(&gate, read(symbol_short!("vault")), &token.balance(&gate));
    }
}

/// The contracts of the OpenZeppelin claim-based setup. Each one exports the
/// library functions. Only the issuer replaces the signature check by a flag.
mod oz {
    use soroban_sdk::{
        contract, contractimpl, symbol_short, Address, Bytes, BytesN, Env, Map, String, Vec,
    };
    use stellar_tokens::rwa::identity_verification::{
        claim_topics_and_issuers::storage as topics,
        identity_claims::{self as claims, Claim},
        identity_registry_storage::{
            self as registry, CountryData, CountryRelation, IdentityType, IndividualCountryRelation,
        },
        storage as verifier,
    };

    #[contract]
    pub struct Issuer;
    #[contractimpl]
    impl Issuer {
        pub fn revoke(e: Env) {
            e.storage().instance().set(&symbol_short!("revoked"), &());
        }
        pub fn is_claim_valid(
            e: Env,
            _identity: Address,
            _topic: u32,
            _scheme: u32,
            _signature: Bytes,
            _data: Bytes,
        ) {
            assert!(!e.storage().instance().has(&symbol_short!("revoked")));
        }
    }

    #[contract]
    pub struct Topics;
    #[contractimpl]
    impl Topics {
        pub fn __constructor(e: Env, topic: u32, issuer: Address) {
            topics::add_claim_topic(&e, topic);
            topics::add_trusted_issuer(&e, &issuer, &Vec::from_array(&e, [topic]));
        }
        pub fn get_claim_topics_and_issuers(e: Env) -> Map<u32, Vec<Address>> {
            topics::get_claim_topics_and_issuers(&e)
        }
    }

    #[contract]
    pub struct Identity;
    #[contractimpl]
    impl Identity {
        pub fn add_claim(e: Env, topic: u32, issuer: Address, proof: Bytes, uri: String) {
            claims::add_claim(&e, topic, 1, &issuer, &proof, &proof, &uri);
        }
        pub fn get_claim(e: Env, claim_id: BytesN<32>) -> Claim {
            claims::get_claim(&e, &claim_id)
        }
        pub fn get_claim_ids_by_topic(e: Env, topic: u32) -> Vec<BytesN<32>> {
            claims::get_claim_ids_by_topic(&e, topic)
        }
    }

    #[contract]
    pub struct Registry;
    #[contractimpl]
    impl Registry {
        pub fn add(e: Env, account: Address, identity: Address) {
            let country = CountryData {
                country: CountryRelation::Individual(IndividualCountryRelation::Residence(642)),
                metadata: None,
            };
            let countries = Vec::from_array(&e, [country]);
            let kind = IdentityType::Individual;
            registry::add_identity(&e, &account, &identity, kind, &countries);
        }
        pub fn stored_identity(e: Env, account: Address) -> Address {
            registry::stored_identity(&e, &account)
        }
    }

    #[contract]
    pub struct Verifier;
    #[contractimpl]
    impl Verifier {
        pub fn __constructor(e: Env, topics: Address, registry: Address) {
            verifier::set_claim_topics_and_issuers(&e, &topics);
            verifier::set_identity_registry_storage(&e, &registry);
        }
        pub fn verify_identity(e: Env, account: Address) {
            verifier::verify_identity(&e, &account);
        }
    }
}

struct Identities {
    e: Env,
    issuer: Address,
    registry: Address,
    verifier: Address,
}

impl Identities {
    fn new(e: &Env) -> Self {
        let issuer = e.register(oz::Issuer, ());
        let topics = e.register(oz::Topics, (TOPIC, issuer.clone()));
        let registry = e.register(oz::Registry, ());
        let verifier = e.register(oz::Verifier, (topics, registry.clone()));
        Self {
            e: e.clone(),
            issuer,
            registry,
            verifier,
        }
    }

    /// Registers an identity and returns it. It has no claim yet.
    fn register(&self, user: &Address) -> Address {
        let identity = self.e.register(oz::Identity, ());
        oz::RegistryClient::new(&self.e, &self.registry).add(user, &identity);
        identity
    }

    fn attest(&self, identity: &Address) {
        let (proof, uri) = (Bytes::new(&self.e), String::from_str(&self.e, ""));
        oz::IdentityClient::new(&self.e, identity).add_claim(&TOPIC, &self.issuer, &proof, &uri);
    }

    fn admit(&self, user: &Address) {
        self.attest(&self.register(user));
    }
}

fn set_gate(v: &mut Fixture, gate: Option<Address>) {
    let curator = v.curator.clone();
    v.run(&curator, Action::SetGate(gate));
}

fn assert_refused(v: &Fixture, from: &Address, receiver: &Address) {
    let result = v.c().try_deposit(&U, receiver, from, from);
    assert_vault_error(result, VaultError::NotWhitelisted);
}

#[test]
fn an_openzeppelin_verifier_gates_entries_directly() {
    let mut v = vault();
    let ids = Identities::new(&v.t.env);
    let (user, other) = (v.user(100 * U), v.user(100 * U));
    set_gate(&mut v, Some(ids.verifier.clone()));
    let c = v.c();

    // An identity without the required claim is not enough.
    assert_refused(&v, &user, &user);
    let identity = ids.register(&user);
    assert_refused(&v, &user, &user);
    ids.attest(&identity);
    assert_eq!(c.max_deposit(&user), i128::MAX);
    let shares = v.deposit(&user, 50 * U);

    assert_eq!(c.max_deposit(&other), 0);
    assert_refused(&v, &other, &user);
    assert_refused(&v, &user, &other);
    let moved = c.try_transfer(&user, &other, &shares);
    assert_vault_error(moved, VaultError::NotWhitelisted);
    ids.admit(&other);
    c.transfer(&user, &other, &(shares / 2));

    // The issuer revokes. New entries stop at once, and exits stay open.
    oz::IssuerClient::new(&v.t.env, &ids.issuer).revoke();
    assert_refused(&v, &user, &user);
    v.redeem_all(&user);
    v.redeem_all(&other);
}

#[test]
fn a_bridge_can_deposit_for_a_verified_user() {
    let mut v = vault();
    let ids = Identities::new(&v.t.env);
    let (bridge, user) = (v.user(100 * U), v.user(0));
    set_gate(&mut v, Some(ids.verifier.clone()));
    ids.admit(&bridge);
    assert_refused(&v, &bridge, &user);
    ids.admit(&user);
    let shares = v.c().deposit(&(100 * U), &user, &bridge, &bridge);
    assert_eq!(v.c().balance(&user), shares);
}

fn configurable(e: &Env, check: Check) -> Address {
    let config = GateConfig {
        admin: None,
        checks: vec![e, check],
    };
    e.register(XoxnoVaultGate, (config,))
}

#[test]
fn a_configured_check_gates_entries() {
    let mut v = vault();
    let e = v.t.env.clone();
    // Another vault's whitelist is a contract with a boolean answer.
    let params = params(&v.t, &v.owner);
    let id = e.register(XoxnoVault, (params, protocol(&v.t)));
    let source = XoxnoVaultClient::new(&e, &id);
    let user = v.user(100 * U);
    let gate = configurable(
        &e,
        Check {
            contract: source.address.clone(),
            wasm_hash: None,
            function: Symbol::new(&e, "is_whitelisted"),
            args: Vec::new(&e),
            account_index: 0,
            returns: Some(true),
        },
    );
    set_gate(&mut v, Some(gate));
    assert_refused(&v, &user, &user);
    source.set_whitelist(&v.owner, &vec![&e, user.clone()], &true);
    v.deposit(&user, U);
}

#[test]
fn a_gate_cannot_move_the_assets_of_the_vault() {
    let mut v = vault();
    let e = v.t.env.clone();
    let (holder, thief) = (v.user(100 * U), v.user(U));
    v.deposit(&holder, 100 * U);

    // The asset itself as the gate has no `verify_identity`.
    let asset = v.usdc.clone();
    set_gate(&mut v, Some(asset.clone()));
    assert_refused(&v, &thief, &thief);

    // The configured call runs as the gate contract, not as the vault.
    let args: Vec<Val> = vec![&e, v.id.into_val(&e), (100 * U).into_val(&e)];
    let transfer = Check {
        contract: asset,
        wasm_hash: None,
        function: Symbol::new(&e, "transfer"),
        args,
        account_index: 1,
        returns: None,
    };
    let gate = configurable(&e, transfer);
    set_gate(&mut v, Some(gate));
    // Use the real authorization rules.
    e.set_auths(&[]);
    assert_eq!(v.c().max_deposit(&thief), 0);
    assert_eq!(v.balance(&v.id), 100 * U);
    assert_eq!(v.balance(&thief), U);
}

#[test]
fn a_broken_gate_does_not_stop_exits() {
    let mut v = vault();
    let user = v.user(100 * U);
    v.deposit(&user, 100 * U);
    let nowhere = v.user(0);
    set_gate(&mut v, Some(nowhere));
    assert_refused(&v, &user, &user);
    assert!(v.c().max_withdraw(&user) > 0);
    v.redeem_all(&user);
    set_gate(&mut v, None);
    v.deposit(&user, U);
}

#[test]
fn a_gate_waits_for_the_timelock_and_adds_to_the_whitelist() {
    let mut v = vault_with(|p, _| p.settings.whitelist_enabled = true);
    let ids = Identities::new(&v.t.env);
    let user = v.user(100 * U);
    let c = v.c();
    let action = Action::SetGate(Some(ids.verifier.clone()));
    let result = c.try_submit_action(&v.guardian, &action);
    assert_vault_error(result, VaultError::Unauthorized);
    let id = c.submit_action(&v.curator, &action);
    v.t.advance_time(DAY - 1);
    let early = c.try_execute_action(&id);
    assert_vault_error(early, VaultError::TimelockNotElapsed);
    v.t.advance_time(1);
    c.execute_action(&id);
    assert_eq!(c.get_state().gate, Some(ids.verifier.clone()));

    ids.admit(&user);
    assert_refused(&v, &user, &user);
    c.set_whitelist(&v.curator, &vec![&v.t.env, user.clone()], &true);
    v.deposit(&user, U);
}

#[test]
fn a_vault_can_start_with_a_gate() {
    let t = lending();
    let ids = Identities::new(&t.env);
    let verifier = ids.verifier.clone();
    let v = vault_on(t, |p, _| p.gate = Some(verifier));
    let user = v.user(U);
    assert_refused(&v, &user, &user);
    ids.admit(&user);
    v.deposit(&user, U);
}

#[test]
fn assets_that_a_gate_adds_belong_to_the_earlier_holders() {
    let mut v = vault();
    let holder = v.user(100 * U);
    v.deposit(&holder, 100 * U);
    let gate = v.t.env.register(PayingGate, (v.usdc.clone(), v.id.clone()));
    let curator = v.curator.clone();
    v.run(&curator, Action::SetGate(Some(gate.clone())));
    StellarAssetClient::new(&v.t.env, &v.usdc).mint(&gate, &(100 * U));

    let user = v.user(100 * U);
    v.deposit(&user, 100 * U);
    assert_eq!(v.balance(&gate), 0);
    assert!((v.value(&user) - 100 * U).abs() <= 2, "{}", v.value(&user));
    assert!(v.value(&holder) > 199 * U, "{}", v.value(&holder));
}
