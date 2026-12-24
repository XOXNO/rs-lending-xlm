//! Attacks from the red-team review. Each one worked before its fix.
use soroban_sdk::testutils::Address as _;
use soroban_sdk::{contract, contractimpl, contracttype, Address, Env};
use vault_interface::WithdrawLimit;
use xoxno_vault::{Action, VaultError, XoxnoVault, XoxnoVaultClient};

use crate::helpers::*;

/// A deposit must not choose a market for the other holders. A round trip could
/// otherwise swap the vault's liquid market for one with a pending loss.
#[test]
fn an_outsider_cannot_move_the_vault_between_markets() {
    let (v, holder, second) = two_hubs();
    v.allocate(1, -500 * U);
    let supplied = |hub_id| {
        let account = v.c().get_state().accounts.get(1).unwrap();
        let key = common::types::HubAssetKey {
            hub_id,
            asset: v.usdc.clone(),
        };
        v.t.ctrl_client().get_collateral_amount(&account, &key)
    };
    let before = (supplied(1), supplied(second), v.balance(&v.id));
    let value = v.value(&holder);

    let bot = v.bot(5000 * U);
    let all = 5000 * U * 1_000_000;
    // One unit, and then a stake larger than the vault, in one transaction.
    assert_eq!(v.chain(&bot, &[(0, 1), (3, 1_000_000)]), 2);
    v.chain(&bot, &[(0, 5000 * U), (3, all), (2, 4999 * U)]);
    assert!(v.balance(&bot) >= 4999 * U);

    assert_eq!((supplied(1), supplied(second)), (before.0, before.1));
    assert!(v.balance(&v.id) >= before.2);
    assert!(v.value(&holder) >= value - 2);
}

/// The queued changes unlock together, and anyone can execute them.
#[test]
fn a_changed_withdrawal_limit_does_not_give_back_the_used_level() {
    let mut v = vault_with(|p, _| {
        p.withdraw_limit = WithdrawLimit {
            bps: 2500,
            floor: U,
        }
    });
    let holder = v.user(1000 * U);
    v.deposit(&holder, 1000 * U);
    v.t.advance_time(2 * DAY);
    let c = v.c();
    let ids = [500, 1000, 2500].map(|bps| {
        let limit = WithdrawLimit { bps, floor: U };
        c.submit_action(&v.curator, &Action::SetWithdrawLimit(limit))
    });
    v.t.advance_time(DAY);

    c.withdraw(&(250 * U), &holder, &holder, &holder);
    for id in ids {
        c.execute_action(&id);
        assert!(c.max_withdraw(&holder) <= 1);
    }
    v.t.advance_time(DAY);
    // A quarter of the 750 that remain.
    assert!((c.max_withdraw(&holder) - 1875 * U / 10).abs() <= 1);
}

#[test]
fn a_first_withdrawal_limit_starts_full_and_a_lower_one_caps_the_level() {
    let mut v = vault();
    let holder = v.user(1000 * U);
    v.deposit(&holder, 1000 * U);
    let curator = v.curator.clone();
    for bps in [2500, 500] {
        let limit = WithdrawLimit { bps, floor: U };
        v.run(&curator, Action::SetWithdrawLimit(limit));
        assert_eq!(v.c().max_withdraw(&holder), i128::from(bps) * U / 10);
    }
}

#[test]
#[should_panic(expected = "Error(Contract, #902)")]
fn the_constructor_refuses_a_duplicate_allocator() {
    vault_with(|p, _| {
        let allocator = p.allocators.get_unchecked(0);
        p.allocators.push_back(allocator);
    });
}

#[test]
fn a_replaced_curator_keeps_no_power() {
    let mut v = vault();
    let c = v.c();
    let old = v.curator.clone();
    c.set_allocator(&old, &old, &true);
    let fees = c.get_fees();
    let queued = c.submit_action(&old, &Action::SetFees(fees));
    let guardian = Address::generate(&v.t.env);
    let owned = c.submit_action(&v.owner, &Action::SetGuardian(guardian.clone()));

    let new = Address::generate(&v.t.env);
    c.set_curator(&new);
    assert!(c.get_state().allocators.is_empty());
    let result = c.try_reallocate(&old, &v.leg(1, U));
    assert_vault_error(result, VaultError::Unauthorized);

    v.t.advance_time(DAY);
    assert_vault_error(c.try_execute_action(&queued), VaultError::ActionNotFound);
    // The owner's own actions stay.
    c.execute_action(&owned);
    assert_eq!(c.get_state().guardian, guardian);
}

#[test]
fn an_exit_in_steps_pays_the_full_exit_fee() {
    let paid = |steps: i128| {
        let v = vault_with(|p, _| p.fees.exit_fee_bps = 100);
        let small = v.user(100_000 * U);
        v.deposit(&small, 100_000 * U);
        let bot = v.bot(900_000 * U);
        v.chain(&bot, &[(0, 900_000 * U)]);
        let part = v.c().balance(&bot) / steps;
        let ops = std::vec![(3, part); steps as usize];
        assert_eq!(v.chain(&bot, &ops), steps as u32);
        // The fee of a leaver does not reach a holder who enters just before.
        assert!((v.value(&small) - 100_000 * U).abs() <= 2);
        900_000 * U - v.balance(&bot)
    };
    assert_eq!(paid(1), 9_000 * U);
    assert!((paid(10) - 9_000 * U).abs() <= 10);
}

#[test]
fn the_last_exit_fee_leaves_no_assets_without_an_owner() {
    let v = vault_with(|p, _| p.fees.exit_fee_bps = 100);
    let user = v.user(1_000_000 * U);
    v.deposit(&user, 1_000_000 * U);
    v.redeem_all(&user);
    let partner = v.c().get_fees().partner_recipient;
    assert!((v.value(&partner) - 10_000 * U).abs() <= 1);
    // One share is still worth less than one asset unit.
    assert!(v.c().convert_to_assets(&1_000_000) <= 1);
}

/// The host refuses this call without the vault's own consent. The vault must
/// not depend on that alone, so this test mocks every consent.
#[test]
fn the_vault_cannot_pay_for_new_shares() {
    let v = vault();
    let holder = v.user(1000 * U);
    v.deposit(&holder, 1000 * U);
    let thief = v.user(0);
    let result = v.c().try_deposit(&(1000 * U), &thief, &v.id, &v.id);
    assert_vault_error(result, VaultError::InvalidAmount);
    assert_eq!(v.c().balance(&thief), 0);
}

#[contracttype]
enum TokenKey {
    Balance(Address),
}

/// Keeps 1% of every transfer.
#[contract]
struct FeeToken;

#[contractimpl]
impl FeeToken {
    pub fn mint(e: Env, to: Address, amount: i128) {
        let total = Self::balance(e.clone(), to.clone()) + amount;
        e.storage().persistent().set(&TokenKey::Balance(to), &total);
    }

    pub fn balance(e: Env, id: Address) -> i128 {
        let key = TokenKey::Balance(id);
        e.storage().persistent().get(&key).unwrap_or(0)
    }

    pub fn decimals(_e: Env) -> u32 {
        7
    }

    pub fn transfer(e: Env, from: Address, to: Address, amount: i128) {
        from.require_auth();
        Self::mint(e.clone(), from, -amount);
        Self::mint(e, to, amount - amount / 100);
    }
}

#[test]
fn an_asset_with_a_transfer_fee_is_refused() {
    let t = lending();
    let e = t.env.clone();
    let user = Address::generate(&e);
    let asset = e.register(FeeToken, ());
    FeeTokenClient::new(&e, &asset).mint(&user, &(1000 * U));
    let mut p = params(&t, &user);
    p.asset = asset;
    let id = e.register(XoxnoVault, (p, protocol(&t)));
    let c = XoxnoVaultClient::new(&e, &id);
    let result = c.try_deposit(&(1000 * U), &user, &user, &user);
    assert_vault_error(result, VaultError::InvalidAmount);
    assert_eq!(c.total_supply(), 0);
}
