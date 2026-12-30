//! The vault's gate: an OpenZeppelin identity stack used directly, and the
//! configurable gate contract.

mod oz;

use oz::Identities;
use soroban_sdk::token::{StellarAssetClient, TokenClient};
use soroban_sdk::{
    contract, contractimpl, symbol_short, vec, Address, Env, IntoVal, Symbol, Val, Vec,
};
use xoxno_vault::{Action, VaultError, XoxnoVault, XoxnoVaultClient};
use xoxno_vault_gate::{Check, GateConfig, XoxnoVaultGate};

use crate::helpers::{
    assert_vault_error, lending, params, protocol, vault, vault_on, vault_with, Fixture, DAY, U,
};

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
    ids.revoke();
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
    let user = v.depositor(100 * U);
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
    let holder = v.depositor(100 * U);
    let gate = v.t.env.register(PayingGate, (v.usdc.clone(), v.id.clone()));
    let curator = v.curator.clone();
    v.run(&curator, Action::SetGate(Some(gate.clone())));
    StellarAssetClient::new(&v.t.env, &v.usdc).mint(&gate, &(100 * U));

    let user = v.depositor(100 * U);
    assert_eq!(v.balance(&gate), 0);
    assert!((v.value(&user) - 100 * U).abs() <= 2, "{}", v.value(&user));
    assert!(v.value(&holder) > 199 * U, "{}", v.value(&holder));
}

proptest::proptest! {
    #![proptest_config(crate::vault_cases::config(16))]
    #[test]
    fn gate_requires_every_configured_answer(
        count in 1_u32..=xoxno_vault_gate::MAX_CHECKS,
        expected in 0_u32..16,
        answers in 0_u32..16,
    ) {
        let mut v = vault();
        let e = v.t.env.clone();
        let user = v.user(U);
        let mut checks = Vec::new(&e);
        let mut sources = std::vec::Vec::new();
        for index in 0..count {
            let id = e.register(XoxnoVault, (params(&v.t, &v.owner), protocol(&v.t)));
            let source = XoxnoVaultClient::new(&e, &id);
            let bit = 1 << index;
            source.set_whitelist(&v.owner, &vec![&e, user.clone()], &(answers & bit != 0));
            checks.push_back(Check {
                contract: id,
                wasm_hash: None,
                function: Symbol::new(&e, "is_whitelisted"),
                args: Vec::new(&e),
                account_index: 0,
                returns: Some(expected & bit != 0),
            });
            sources.push(source);
        }
        let gate = e.register(XoxnoVaultGate, (GateConfig { admin: None, checks },));
        set_gate(&mut v, Some(gate));
        let mask = (1 << count) - 1;
        let c = v.c();
        assert_eq!(c.max_deposit(&user) > 0, (answers ^ expected) & mask == 0);
        for (i, source) in sources.iter().enumerate() {
            source.set_whitelist(&v.owner, &vec![&e, user.clone()], &(expected & (1 << i) != 0));
        }
        v.deposit(&user, U);
        for (i, source) in sources.iter().enumerate() {
            let required = expected & (1 << i) != 0;
            source.set_whitelist(&v.owner, &vec![&e, user.clone()], &!required);
            assert_eq!(c.max_deposit(&user), 0);
            source.set_whitelist(&v.owner, &vec![&e, user.clone()], &required);
        }
        assert_eq!(v.redeem_all(&user), U);
    }
}
