use soroban_sdk::testutils::{Address as _, Events as _};
use soroban_sdk::{vec, Address};
use xoxno_vault::{Action, VaultError, MAX_ALLOCATORS};

use crate::helpers::{assert_vault_error, hub, two_hubs, vault, vault_with, DAY, U};

#[test]
fn a_stranger_holds_no_role() {
    let (v, _, _) = two_hubs();
    let c = v.c();
    let e = &v.t.env;
    let stranger = v.user(0);
    let settings = c.get_state().settings;
    let raise = Action::RaiseCap(hub(1), 2_000_000 * U);
    let id = c.submit_action(&v.curator, &raise);
    let error = VaultError::Unauthorized;

    assert_vault_error(c.try_reallocate(&stranger, &v.leg(1, -U)), error);
    let queue = vec![e, hub(1)];
    assert_vault_error(c.try_set_withdraw_queue(&stranger, &queue), error);
    assert_vault_error(c.try_submit_action(&stranger, &raise), error);
    assert_vault_error(c.try_veto_action(&stranger, &id), error);
    assert_vault_error(c.try_decrease_cap(&stranger, &hub(1), &0), error);
    assert_vault_error(c.try_remove_market(&stranger, &hub(1)), error);
    assert_vault_error(c.try_set_paused(&stranger, &true, &true), error);
    assert_vault_error(c.try_set_settings(&stranger, &settings), error);
    assert_vault_error(c.try_set_allocator(&stranger, &stranger, &true), error);
    let users = vec![e, stranger.clone()];
    assert_vault_error(c.try_set_whitelist(&stranger, &users, &true), error);
    let sweep = c.try_sweep_reward(&stranger, &v.usdc, &stranger);
    assert_vault_error(sweep, error);
}

#[test]
fn a_lower_role_cannot_use_a_higher_one() {
    let v = vault();
    let c = v.c();
    let settings = c.get_state().settings;
    let error = VaultError::Unauthorized;
    assert_vault_error(c.try_set_settings(&v.guardian, &settings), error);
    assert_vault_error(c.try_set_settings(&v.allocator, &settings), error);
    assert_vault_error(c.try_set_paused(&v.allocator, &true, &true), error);
    let raise = Action::RaiseCap(hub(1), U);
    assert_vault_error(c.try_submit_action(&v.guardian, &raise), error);
}

#[test]
fn owner_and_protocol_entrypoints_need_a_signature() {
    let v = vault();
    let c = v.c();
    let fee = c.get_state().protocol_fee;
    v.t.env.set_auths(&[]);
    assert!(c.try_set_protocol_fee(&fee).is_err());
    assert!(c.try_increase_timelock(&(2 * DAY)).is_err());
    assert!(c.try_set_curator(&v.owner).is_err());
    assert!(c.try_propose_owner(&v.curator).is_err());
    assert!(c.try_accept_owner().is_err());
    assert!(c.try_set_protocol_admin(&v.owner).is_err());
}

#[test]
fn ownership_moves_in_two_steps() {
    let v = vault();
    let c = v.c();
    assert_vault_error(c.try_accept_owner(), VaultError::Unauthorized);
    c.propose_owner(&v.curator);
    assert_eq!(c.get_state().owner, v.owner);
    c.accept_owner();
    assert_eq!(c.get_state().owner, v.curator);
    assert_eq!(c.get_state().pending_owner, None);
    c.set_curator(&v.guardian);
    assert_eq!(c.get_state().curator, v.guardian);
}

#[test]
fn the_protocol_admin_hands_over_its_role() {
    let v = vault();
    v.c().set_protocol_admin(&v.owner);
    assert_eq!(v.t.env.auths()[0].0, v.protocol_admin);
    assert_eq!(v.c().get_state().protocol_admin, v.owner);
}

#[test]
fn allocators_are_bounded_and_unique() {
    let v = vault();
    let c = v.c();
    c.set_allocator(&v.curator, &v.allocator, &true);
    assert_eq!(c.get_state().allocators.len(), 1);
    for _ in 1..MAX_ALLOCATORS {
        c.set_allocator(&v.curator, &Address::generate(&v.t.env), &true);
    }
    let extra = Address::generate(&v.t.env);
    let full = c.try_set_allocator(&v.curator, &extra, &true);
    assert_vault_error(full, VaultError::LimitReached);
    c.set_allocator(&v.curator, &extra, &false);
    assert_eq!(c.get_state().allocators.len(), MAX_ALLOCATORS);
    c.set_allocator(&v.curator, &v.allocator, &false);
    assert!(!c.get_state().allocators.contains(&v.allocator));
    // Removing an unknown address must not add it.
    c.set_allocator(&v.curator, &extra, &false);
    assert!(!c.get_state().allocators.contains(&extra));
}

#[test]
fn a_sweep_cannot_take_the_asset_or_the_shares() {
    let v = vault();
    let c = v.c();
    let to = v.user(0);
    for token in [&v.usdc, &v.id] {
        let result = c.try_sweep_reward(&v.curator, token, &to);
        assert_vault_error(result, VaultError::InvalidConfig);
    }
    let reward = v.t.resolve_asset("ETH");
    soroban_sdk::token::StellarAssetClient::new(&v.t.env, &reward).mint(&v.id, &77);
    c.sweep_reward(&v.curator, &reward, &to);
    let token = soroban_sdk::token::TokenClient::new(&v.t.env, &reward);
    assert_eq!(token.balance(&to), 77);
}

#[test]
fn invalid_settings_are_rejected() {
    let v = vault();
    let c = v.c();
    let base = c.get_state().settings;
    let mut cases = [(); 4].map(|_| base.clone());
    cases[0].tvl_cap = -1;
    cases[1].min_idle_reserve = -1;
    cases[2].auto_supply_threshold = -1;
    cases[3].deposit_limit.cap = 1; // No window.
    for settings in &cases {
        let result = c.try_set_settings(&v.curator, settings);
        assert_vault_error(result, VaultError::InvalidConfig);
    }
}

macro_rules! rejected_constructor {
    ($($name:ident: $code:literal, $edit:expr;)*) => {$(
        #[test]
        #[should_panic(expected = $code)]
        fn $name() {
            vault_with($edit);
        }
    )*};
}

rejected_constructor! {
    constructor_rejects_no_timelock: "Error(Contract, #902)", |p, _| p.timelock_delay = 0;
    constructor_rejects_a_long_timelock: "Error(Contract, #902)", |p, _| p.timelock_delay = 31 * DAY;
    constructor_rejects_a_small_offset: "Error(Contract, #902)", |p, _| p.decimals_offset = 2;
    constructor_rejects_a_large_offset: "Error(Contract, #902)", |p, _| p.decimals_offset = 11;
    constructor_rejects_a_high_hurdle: "Error(Contract, #902)", |p, _| p.fees.hurdle_rate_bps = 5_001;
    constructor_rejects_a_high_exit_fee: "Error(Contract, #902)", |p, _| p.fees.exit_fee_bps = 101;
    constructor_rejects_a_high_protocol_share: "Error(Contract, #902)", |_, c| c.fee.share_bps = 10_001;
    constructor_rejects_a_negative_tvl_cap: "Error(Contract, #902)", |p, _| p.settings.tvl_cap = -1;
    constructor_rejects_a_negative_limit: "Error(Contract, #902)", |p, _| p.settings.deposit_limit.cap = -1;
    constructor_rejects_a_low_withdrawal_limit: "Error(Contract, #902)", |p, _| p.withdraw_limit.bps = 499;
    constructor_rejects_many_allocators: "Error(Contract, #916)", |p, _| {
        for _ in 0..MAX_ALLOCATORS {
            p.allocators.push_back(p.owner.clone());
        }
    };
}

#[test]
fn role_and_cap_changes_are_published() {
    let (v, _, _) = two_hubs();
    let c = v.c();
    let count = || {
        let events = v.t.env.events().all().filter_by_contract(&v.id);
        events.events().len()
    };
    c.set_curator(&v.owner);
    assert_eq!(count(), 1);
    c.set_allocator(&v.owner, &v.guardian, &true);
    assert_eq!(count(), 1);
    c.decrease_cap(&v.guardian, &hub(1), &(1000 * U));
    assert_eq!(count(), 1);
    c.set_paused(&v.guardian, &true, &true);
    assert_eq!(count(), 1);
}

#[test]
fn the_allocator_curator_and_owner_can_reallocate() {
    let (v, _, _) = two_hubs();
    for caller in [&v.allocator, &v.curator, &v.owner] {
        v.c().reallocate(caller, &v.leg(1, -U));
    }
    let guardian = v.c().try_reallocate(&v.guardian, &v.leg(1, -U));
    assert_vault_error(guardian, VaultError::Unauthorized);
}
