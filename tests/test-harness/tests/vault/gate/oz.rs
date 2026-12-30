//! OpenZeppelin claim verification for the vault gate tests.
//! Only the issuer substitutes a revocation flag for signature validation.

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

const TOPIC: u32 = 1;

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

pub(super) struct Identities {
    e: Env,
    issuer: Address,
    registry: Address,
    pub(super) verifier: Address,
}

impl Identities {
    pub(super) fn new(e: &Env) -> Self {
        let issuer = e.register(Issuer, ());
        let topics = e.register(Topics, (TOPIC, issuer.clone()));
        let registry = e.register(Registry, ());
        let verifier = e.register(Verifier, (topics, registry.clone()));
        Self {
            e: e.clone(),
            issuer,
            registry,
            verifier,
        }
    }

    /// Registers an identity and returns it. It has no claim yet.
    pub(super) fn register(&self, user: &Address) -> Address {
        let identity = self.e.register(Identity, ());
        RegistryClient::new(&self.e, &self.registry).add(user, &identity);
        identity
    }

    pub(super) fn attest(&self, identity: &Address) {
        let (proof, uri) = (Bytes::new(&self.e), String::from_str(&self.e, ""));
        IdentityClient::new(&self.e, identity).add_claim(&TOPIC, &self.issuer, &proof, &uri);
    }

    pub(super) fn admit(&self, user: &Address) {
        self.attest(&self.register(user));
    }

    pub(super) fn revoke(&self) {
        IssuerClient::new(&self.e, &self.issuer).revoke();
    }
}
