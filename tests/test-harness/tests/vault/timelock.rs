use soroban_sdk::testutils::Address as _;
use soroban_sdk::Address;
use vault_interface::WithdrawLimit;
use xoxno_vault::{Action, VaultError, MAX_MARKETS, MAX_PENDING_ACTIONS};

use crate::helpers::{assert_vault_error, hub, vault, DAY, U};

#[test]
fn an_action_waits_for_the_delay_and_stays_visible() {
    let mut v = vault();
    let c = v.c();
    let action = Action::RaiseCap(hub(1), U);
    let id = c.submit_action(&v.curator, &action);
    assert_eq!(c.get_pending_actions().get_unchecked(id).action, action);
    v.t.advance_time(DAY - 1);
    let early = c.try_execute_action(&id);
    assert_vault_error(early, VaultError::TimelockNotElapsed);
    v.t.advance_time(1);
    c.execute_action(&id);
    assert_eq!(c.get_state().markets.get_unchecked(0).cap, U);
    let again = c.try_execute_action(&id);
    assert_vault_error(again, VaultError::ActionNotFound);
}

#[test]
fn a_cap_cut_cancels_queued_raises_and_zero_is_reversible() {
    let mut v = vault();
    v.list(1, 100 * U);
    let c = v.c();
    let raise = |cap: i128| c.submit_action(&v.curator, &Action::RaiseCap(hub(1), cap));
    let (first, second) = (raise(500 * U), raise(900 * U));
    v.t.advance_time(DAY);
    c.decrease_cap(&v.guardian, &hub(1), &(10 * U));
    for id in [first, second] {
        assert_vault_error(c.try_execute_action(&id), VaultError::ActionNotFound);
    }

    c.decrease_cap(&v.guardian, &hub(1), &0);
    v.list(1, 50 * U);
    v.depositor(50 * U);
    v.allocate(1, 50 * U);
}

#[test]
fn a_withdrawal_pause_restarts_the_exit_window() {
    let mut v = vault();
    let c = v.c();
    let id = c.submit_action(&v.curator, &Action::RaiseCap(hub(1), U));
    c.set_paused(&v.guardian, &false, &true);
    v.t.advance_time(3 * DAY);
    let error = VaultError::TimelockNotElapsed;
    assert_vault_error(c.try_execute_action(&id), error);
    c.set_paused(&v.guardian, &false, &false);
    v.t.advance_time(DAY - 1);
    // A repeated unpause does not restart the window.
    c.set_paused(&v.guardian, &false, &false);
    assert_vault_error(c.try_execute_action(&id), error);
    v.t.advance_time(1);
    c.execute_action(&id);
}

#[test]
fn a_withdrawal_pause_ends_on_its_own() {
    let mut v = vault();
    let user = v.depositor(100 * U);
    let c = v.c();
    let id = c.submit_action(&v.curator, &Action::RaiseCap(hub(1), U));
    c.set_paused(&v.guardian, &false, &true);
    v.t.advance_time(14 * DAY - 1);
    // A repeated pause does not extend the current one.
    c.set_paused(&v.owner, &false, &true);
    let blocked = c.try_withdraw(&U, &user, &user, &user);
    assert_vault_error(blocked, VaultError::WithdrawalsPaused);

    v.t.advance_time(1);
    c.withdraw(&U, &user, &user, &user);
    // Holders get a full delay after the reopening before a queued action.
    let early = c.try_execute_action(&id);
    assert_vault_error(early, VaultError::TimelockNotElapsed);
    v.t.advance_time(DAY);
    c.execute_action(&id);
}

#[test]
fn no_role_can_chain_withdrawal_pauses() {
    let mut v = vault();
    let c = v.c();
    c.set_paused(&v.guardian, &false, &true);
    v.t.advance_time(14 * DAY);
    let error = VaultError::PauseBudgetLow;
    for role in [&v.guardian, &v.curator, &v.owner] {
        assert_vault_error(c.try_set_paused(role, &false, &true), error);
    }
    // Deposits have no budget, so an operator can still stop them.
    c.set_paused(&v.guardian, &true, &false);

    // One day of budget needs 90/14 days of open withdrawals.
    v.t.advance_time(6 * DAY);
    assert_vault_error(c.try_set_paused(&v.owner, &true, &true), error);
    v.t.advance_time(DAY / 2);
    c.set_paused(&v.owner, &true, &true);
    v.t.advance_time(DAY + DAY / 50);
    assert_eq!(c.max_withdraw(&v.owner), 0);
    assert!(c.get_state().exits_open_since < v.t.env.ledger().timestamp());
}

#[test]
fn an_early_unpause_returns_the_unused_budget() {
    let mut v = vault();
    let c = v.c();
    c.set_paused(&v.guardian, &false, &true);
    v.t.advance_time(4 * DAY);
    c.set_paused(&v.guardian, &false, &false);
    c.set_paused(&v.guardian, &false, &true);
    let now = v.t.env.ledger().timestamp();
    assert_eq!(c.get_state().exits_open_since, now + 10 * DAY);
}

#[test]
fn many_short_pauses_share_one_budget() {
    let mut v = vault();
    let c = v.c();
    let (mut closed, days) = (0, 180);
    for _ in 0..days * 2 {
        let _ = c.try_set_paused(&v.guardian, &false, &true);
        let state = c.get_state();
        if state.exits_open_since > v.t.env.ledger().timestamp() {
            closed += 1;
        }
        v.t.advance_time(DAY / 2);
        c.set_paused(&v.guardian, &false, &false);
    }
    // 14 days, plus 14 for each 90 days since the first pause.
    assert!((28..=84).contains(&closed), "{closed} half days closed");
}

#[test]
fn a_hostile_guardian_cannot_keep_its_role() {
    let mut v = vault();
    let c = v.c();
    let next = Address::generate(&v.t.env);
    let action = Action::SetGuardian(next.clone());
    let error = VaultError::Unauthorized;
    assert_vault_error(c.try_submit_action(&v.curator, &action), error);

    let id = c.submit_action(&v.owner, &action);
    assert_vault_error(c.try_veto_action(&v.guardian, &id), error);
    c.set_paused(&v.guardian, &true, &true);
    v.t.advance_time(DAY);
    c.execute_action(&id);
    assert_eq!(c.get_state().guardian, next);
    assert_vault_error(c.try_set_paused(&v.guardian, &true, &true), error);

    let id = c.submit_action(&v.owner, &action);
    c.veto_action(&v.owner, &id);
    assert!(c.get_pending_actions().is_empty());
}

#[test]
fn an_executed_action_cancels_the_older_ones_it_replaces() {
    let mut v = vault();
    let c = v.c();
    let mut fees = c.get_fees();
    fees.perf_fee_bps = 2000;
    let old_fees = c.submit_action(&v.curator, &Action::SetFees(fees.clone()));
    let old_cap = c.submit_action(&v.curator, &Action::RaiseCap(hub(1), 9 * U));
    assert_eq!(v.open_hub(0.0), 2);
    let other = c.submit_action(&v.curator, &Action::RaiseCap(hub(2), 9 * U));
    fees.perf_fee_bps = 1000;
    let new_fees = c.submit_action(&v.curator, &Action::SetFees(fees));
    let new_cap = c.submit_action(&v.curator, &Action::RaiseCap(hub(1), U));
    v.t.advance_time(DAY);
    c.execute_action(&new_fees);
    c.execute_action(&new_cap);
    for id in [old_fees, old_cap] {
        assert_vault_error(c.try_execute_action(&id), VaultError::ActionNotFound);
    }
    c.execute_action(&other);
    assert_eq!(c.get_fees().perf_fee_bps, 1000);
}

#[test]
fn a_longer_delay_is_immediate_and_a_shorter_one_waits() {
    let mut v = vault();
    let c = v.c();
    c.increase_timelock(&(3 * DAY));
    let error = VaultError::InvalidConfig;
    for delay in [DAY, 3 * DAY, 31 * DAY] {
        assert_vault_error(c.try_increase_timelock(&delay), error);
    }
    for delay in [0, DAY - 1, 3 * DAY] {
        let action = Action::LowerTimelock(delay);
        assert_vault_error(c.try_submit_action(&v.owner, &action), error);
    }
    let owner = v.owner.clone();
    v.run(&owner, Action::LowerTimelock(DAY));
    assert_eq!(c.get_state().timelock_delay, DAY);
}

#[test]
fn a_new_withdrawal_limit_waits_for_the_delay() {
    let mut v = vault();
    let user = v.depositor(100 * U);
    let limit = |bps, floor| Action::SetWithdrawLimit(WithdrawLimit { bps, floor });
    for (bps, floor) in [(499, U), (2501, U), (500, 0), (500, -1)] {
        let result = v.c().try_submit_action(&v.curator, &limit(bps, floor));
        assert_vault_error(result, VaultError::InvalidConfig);
    }
    let curator = v.curator.clone();
    v.run(&curator, limit(500, 1));
    assert_eq!(v.c().max_withdraw(&user), 5 * U);
    // A higher limit starts at the level of the old one and refills in a day.
    v.run(&curator, limit(2500, 1));
    assert_eq!(v.c().max_withdraw(&user), 5 * U);
    v.t.advance_time(DAY);
    assert_eq!(v.c().max_withdraw(&user), 25 * U);
    v.run(&curator, limit(0, 0));
    assert_eq!(v.c().max_withdraw(&user), 100 * U);
}

#[test]
fn pending_actions_are_bounded() {
    let v = vault();
    let c = v.c();
    for cap in 1..=i128::from(MAX_PENDING_ACTIONS) {
        c.submit_action(&v.curator, &Action::RaiseCap(hub(1), cap));
    }
    let extra = c.try_submit_action(&v.curator, &Action::RaiseCap(hub(1), U));
    assert_vault_error(extra, VaultError::LimitReached);
}

#[test]
fn an_action_is_checked_again_at_execution() {
    let mut v = vault();
    let c = v.c();
    let high = c.submit_action(&v.curator, &Action::RaiseCap(hub(1), 5 * U));
    let low = c.submit_action(&v.curator, &Action::RaiseCap(hub(1), U));
    v.t.advance_time(DAY);
    c.execute_action(&high);
    let stale = c.try_execute_action(&low);
    assert_vault_error(stale, VaultError::InvalidConfig);
}

#[test]
fn listed_markets_are_bounded() {
    let mut v = vault();
    let curator = v.curator.clone();
    for hub_id in 1..=MAX_MARKETS {
        if hub_id > 1 {
            assert_eq!(v.open_hub(0.0), hub_id);
        }
        v.run(&curator, Action::RaiseCap(hub(hub_id), U));
    }
    let extra = Action::RaiseCap(hub(MAX_MARKETS + 1), U);
    let full = v.c().try_submit_action(&curator, &extra);
    assert_vault_error(full, VaultError::LimitReached);
}

#[test]
fn a_handover_cancels_the_queued_owner_actions() {
    let mut v = vault();
    let c = v.c();
    let guardian = Action::SetGuardian(Address::generate(&v.t.env));
    c.increase_timelock(&(2 * DAY));
    let closed = [
        c.submit_action(&v.owner, &guardian),
        c.submit_action(&v.owner, &Action::LowerTimelock(DAY)),
    ];
    let kept = c.submit_action(&v.curator, &Action::RaiseCap(hub(1), U));
    let next = Address::generate(&v.t.env);
    c.propose_owner(&next);
    // A proposal alone changes nothing.
    assert_eq!(c.get_pending_actions().len(), 3);
    c.accept_owner();
    v.t.advance_time(2 * DAY);
    for id in closed {
        assert_vault_error(c.try_execute_action(&id), VaultError::ActionNotFound);
    }
    c.execute_action(&kept);
    let state = c.get_state();
    assert_eq!((state.owner, state.guardian), (next, v.guardian.clone()));
}

#[test]
fn protocol_floor_increases_need_authority_and_open_exits() {
    let mut v = vault();
    let c = v.c();
    let mut fee = c.get_state().protocol_fee;
    fee.perf_floor_bps = 3000;
    assert_vault_error(c.try_set_protocol_fee(&fee), VaultError::InvalidConfig);
    let queue = |bps| c.submit_action(&v.protocol_admin, &Action::SetProtocolFloor(bps));
    assert_vault_error(
        c.try_submit_action(&v.owner, &Action::SetProtocolFloor(1)),
        VaultError::Unauthorized,
    );
    assert_vault_error(
        c.try_submit_action(&v.protocol_admin, &Action::SetProtocolFloor(3001)),
        VaultError::InvalidConfig,
    );
    let old = queue(2000);
    let id = queue(3000);
    c.set_paused(&v.guardian, &false, &true);
    v.t.advance_time(DAY);
    c.set_paused(&v.guardian, &false, &false);
    assert_vault_error(c.try_execute_action(&id), VaultError::TimelockNotElapsed);
    v.t.advance_time(DAY);
    c.execute_action(&id);
    assert_eq!(c.get_state().protocol_fee, fee);
    assert!(!c.get_pending_actions().contains_key(old));
    fee.perf_floor_bps = 100;
    c.set_protocol_fee(&fee);
    let cancelled = queue(200);
    fee.perf_floor_bps = 0;
    c.set_protocol_fee(&fee);
    assert!(!c.get_pending_actions().contains_key(cancelled));
    let cancelled = queue(500);
    c.set_protocol_admin(&v.owner);
    assert!(!c.get_pending_actions().contains_key(cancelled));
}

#[test]
fn the_protocol_floor_queue_survives_unrelated_role_and_split_changes() {
    let mut v = vault();
    let c = v.c();
    let id = c.submit_action(&v.protocol_admin, &Action::SetProtocolFloor(1));
    let mut fee = c.get_state().protocol_fee;
    fee.share_bps = 1;
    c.set_protocol_fee(&fee);
    c.set_curator(&v.owner);
    c.propose_owner(&v.guardian);
    c.accept_owner();
    assert!(c.get_pending_actions().contains_key(id));
    v.t.advance_time(DAY);
    c.execute_action(&id);
    fee.perf_floor_bps = 1;
    assert_eq!(c.get_state().protocol_fee, fee);
}
