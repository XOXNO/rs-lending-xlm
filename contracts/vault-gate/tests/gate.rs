//! The gate against target contracts with different interfaces. The vault side
//! runs in `tests/test-harness/tests/vault/gate.rs`.

use soroban_sdk::testutils::Address as _;
use soroban_sdk::{
    contract, contractimpl, symbol_short, vec, Address, BytesN, Env, Error, Executable, IntoVal,
    InvokeError, Symbol, Val, Vec,
};
use xoxno_vault_gate::{
    Check, GateConfig, GateError, XoxnoVaultGate, XoxnoVaultGateClient, MAX_CHECKS,
};

#[contract]
struct Registry;

/// Admits the account in storage, at level 2 or lower.
#[contractimpl]
impl Registry {
    pub fn __constructor(e: Env, listed: Address) {
        e.storage().instance().set(&0, &listed);
    }

    pub fn has_level(e: Env, scope: Symbol, who: Address, level: u32) -> bool {
        scope == symbol_short!("kyc") && level <= 2 && Self::is_listed(e, who)
    }

    pub fn is_listed(e: Env, who: Address) -> bool {
        e.storage().instance().get::<_, Address>(&0) == Some(who)
    }

    pub fn check(e: Env, who: Address) {
        assert!(Self::is_listed(e, who));
    }

    pub fn count(_e: Env, _who: Address) -> u32 {
        1
    }
}

struct Fixture {
    e: Env,
    registry: Address,
    listed: Address,
    other: Address,
}

fn fixture() -> Fixture {
    let e = Env::default();
    let listed = Address::generate(&e);
    let registry = e.register(Registry, (listed.clone(),));
    let other = Address::generate(&e);
    Fixture {
        e,
        registry,
        listed,
        other,
    }
}

impl Fixture {
    fn check(&self, function: &str, returns: Option<bool>) -> Check {
        Check {
            contract: self.registry.clone(),
            wasm_hash: None,
            function: Symbol::new(&self.e, function),
            args: Vec::new(&self.e),
            account_index: 0,
            returns,
        }
    }

    fn config(&self, checks: &[Check]) -> GateConfig {
        GateConfig {
            admin: None,
            checks: Vec::from_slice(&self.e, checks),
        }
    }

    fn gate(&self, checks: &[Check]) -> XoxnoVaultGateClient<'static> {
        let id = self.e.register(XoxnoVaultGate, (self.config(checks),));
        XoxnoVaultGateClient::new(&self.e, &id)
    }

    /// Whether `checks` admit the listed account and the other account.
    fn admits(&self, checks: &[Check]) -> (bool, bool) {
        let gate = self.gate(checks);
        let ask = |who| gate.try_verify_identity(who).is_ok();
        (ask(&self.listed), ask(&self.other))
    }
}

fn assert_error<T: core::fmt::Debug, E: core::fmt::Debug>(
    result: Result<Result<T, E>, Result<Error, InvokeError>>,
    expected: GateError,
) {
    let error = result.unwrap_err().unwrap();
    assert_eq!(error, Error::from_contract_error(expected as u32));
}

#[test]
fn a_check_can_return_nothing_or_a_boolean() {
    let f = fixture();
    assert_eq!(f.admits(&[f.check("check", None)]), (true, false));
    assert_eq!(f.admits(&[f.check("is_listed", Some(true))]), (true, false));
    // A list of blocked accounts.
    assert_eq!(
        f.admits(&[f.check("is_listed", Some(false))]),
        (false, true)
    );
}

#[test]
fn the_account_goes_between_the_fixed_arguments() {
    let f = fixture();
    let level = |level: u32| {
        let args: Vec<Val> = vec![
            &f.e,
            symbol_short!("kyc").into_val(&f.e),
            level.into_val(&f.e),
        ];
        Check {
            args,
            account_index: 1,
            ..f.check("has_level", Some(true))
        }
    };
    assert_eq!(f.admits(&[level(2)]), (true, false));
    assert_eq!(f.admits(&[level(3)]), (false, false));
    let misplaced = Check {
        account_index: 2,
        ..level(2)
    };
    assert_eq!(f.admits(&[misplaced]), (false, false));
}

#[test]
fn every_check_must_pass() {
    let f = fixture();
    let (allow, block) = (
        f.check("is_listed", Some(true)),
        f.check("is_listed", Some(false)),
    );
    assert_eq!(f.admits(&[allow.clone(), block.clone()]), (false, false));
    assert_eq!(f.admits(&[block, allow]), (false, false));
}

#[test]
fn an_unexpected_result_or_target_refuses() {
    let f = fixture();
    for (function, returns) in [
        ("is_listed", None),
        ("check", Some(true)),
        ("count", Some(true)),
        ("count", None),
    ] {
        let gate = f.gate(&[f.check(function, returns)]);
        assert_error(gate.try_verify_identity(&f.listed), GateError::Refused);
    }
    let missing = Check {
        contract: Address::generate(&f.e),
        ..f.check("check", None)
    };
    assert_eq!(f.admits(&[missing]), (false, false));
    assert_eq!(f.admits(&[f.check("absent", None)]), (false, false));
}

#[test]
fn a_pinned_target_must_keep_its_code() {
    let f = fixture();
    let Some(Executable::Wasm(live)) = f.registry.executable() else {
        panic!("the registry has code");
    };
    let pinned = |hash| Check {
        wasm_hash: Some(hash),
        ..f.check("check", None)
    };
    assert_eq!(f.admits(&[pinned(live)]), (true, false));
    let gate = f.gate(&[pinned(BytesN::from_array(&f.e, &[7; 32]))]);
    assert_error(gate.try_verify_identity(&f.listed), GateError::CodeChanged);
}

#[test]
fn only_the_admin_replaces_the_checks() {
    let f = fixture();
    let first = GateConfig {
        admin: Some(f.other.clone()),
        checks: vec![&f.e, f.check("check", None)],
    };
    let id = f.e.register(XoxnoVaultGate, (first.clone(),));
    let gate = XoxnoVaultGateClient::new(&f.e, &id);
    assert_eq!(gate.get_config(), first);
    let next = f.config(&[f.check("is_listed", Some(false))]);
    assert!(gate.try_set_config(&next).is_err());

    f.e.mock_all_auths();
    gate.set_config(&next);
    assert_eq!(f.e.auths()[0].0, f.other);
    assert_eq!(gate.get_config(), next);
    // The new configuration has no admin.
    assert_error(gate.try_set_config(&first), GateError::Fixed);
}

#[test]
fn invalid_checks_are_rejected() {
    let f = fixture();
    f.e.mock_all_auths();
    let ok = f.check("check", None);
    let config = |checks: &[Check]| GateConfig {
        admin: Some(f.other.clone()),
        ..f.config(checks)
    };
    let full = std::vec![ok.clone(); MAX_CHECKS as usize];
    let id = f.e.register(XoxnoVaultGate, (config(&full),));
    let gate = XoxnoVaultGateClient::new(&f.e, &id);
    let past = Check {
        account_index: 1,
        ..ok.clone()
    };
    let many = std::vec![ok.clone(); MAX_CHECKS as usize + 1];
    for checks in [&[][..], &[ok, past][..], &many[..]] {
        let result = gate.try_set_config(&config(checks));
        assert_error(result, GateError::InvalidConfig);
    }
}

#[test]
fn replacing_a_gate_admin_requires_both_signatures() {
    let f = fixture();
    f.e.mock_all_auths();
    let mut config = GateConfig {
        admin: Some(f.other.clone()),
        checks: vec![&f.e, f.check("check", None)],
    };
    let id = f.e.register(XoxnoVaultGate, (config.clone(),));
    let c = XoxnoVaultGateClient::new(&f.e, &id);
    config.admin = Some(f.listed.clone());
    c.set_config(&config);
    let auth = f.e.auths();
    assert_eq!(auth.len(), 2);
    assert_eq!(auth[0].0, f.other);
    assert_eq!(auth[1].0, f.listed);
    c.set_config(&config);
    assert_eq!(f.e.auths().len(), 1);
}
