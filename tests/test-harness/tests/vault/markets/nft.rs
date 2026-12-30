//! Check rollback when an NFT contract cannot confirm the last withdrawal.

use soroban_sdk::{
    contract, contractimpl, contracttype, panic_with_error, symbol_short, Address, Env,
};
use xoxno_vault::VaultError;

use crate::helpers::{assert_vault_error, vault, U};

#[contracttype]
enum Burn {
    Reject,
    KeepOwner,
    Unreadable,
}

/// Substitute only the NFT. The vault, controller and pool run their ordinary flows.
#[contract]
struct TestNft;

#[contractimpl]
impl TestNft {
    pub fn __constructor(e: Env, owner: Address, mode: Burn) {
        e.storage().instance().set(&symbol_short!("owner"), &owner);
        e.storage().instance().set(&symbol_short!("mode"), &mode);
    }

    pub fn mint(_e: Env, _to: Address) -> u32 {
        1
    }

    pub fn owner_of(e: Env, _id: u32) -> Address {
        let store = e.storage().instance();
        if store.has(&symbol_short!("failed")) {
            panic_with_error!(&e, VaultError::InvalidConfig);
        }
        store.get(&symbol_short!("owner")).unwrap()
    }

    pub fn burn(e: Env, _id: u32) {
        let store = e.storage().instance();
        match store.get(&symbol_short!("mode")).unwrap() {
            Burn::Reject => panic_with_error!(&e, VaultError::InvalidConfig),
            Burn::KeepOwner => (),
            Burn::Unreadable => store.set(&symbol_short!("failed"), &true),
        }
    }
}

#[test]
fn first_supply_requires_the_vault_to_own_the_minted_nft() {
    let mut v = vault();
    v.list(1, 100 * U);
    let holder = v.depositor(100 * U);
    v.t.env
        .register_at(&v.t.position_nft, TestNft, (holder, Burn::Reject));
    let result = v.c().try_reallocate(&v.allocator, &v.leg(1, 100 * U));
    assert_vault_error(result, VaultError::MarketRejected);
    assert_eq!(v.balance(&v.id), 100 * U);
    assert!(v.c().get_state().accounts.is_empty());
    assert!(!v.t.ctrl_client().account_exists(&1));
}

#[test]
fn a_failed_burn_live_owner_or_ambiguous_lookup_preserves_the_account() {
    for mode in [Burn::Reject, Burn::KeepOwner, Burn::Unreadable] {
        let mut v = vault();
        v.list(1, 100 * U);
        let holder = v.depositor(100 * U);
        v.allocate(1, 100 * U);
        let c = v.c();
        let state = c.get_state();
        let id = state.accounts.get_unchecked(1);
        let ctrl = v.t.ctrl_client();
        let positions = ctrl.get_account_positions(&id);
        let shares = c.balance(&holder);
        v.t.env
            .register_at(&v.t.position_nft, TestNft, (v.id.clone(), mode));
        let result = c.try_reallocate(&v.allocator, &v.leg(1, i128::MIN));
        assert_vault_error(result, VaultError::MarketRejected);
        assert!(c.try_redeem(&shares, &holder, &holder, &holder).is_err());
        assert_eq!(c.balance(&holder), shares);
        assert_eq!(v.balance(&holder), 0);
        assert_eq!(v.balance(&v.id), 0);
        assert_eq!(c.get_state(), state);
        assert!(ctrl.account_exists(&id));
        assert_eq!(ctrl.get_account_positions(&id), positions);
        assert_eq!(v.nft_owner(id), Some(v.id.clone()));
    }
}
