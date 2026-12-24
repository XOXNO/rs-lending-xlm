//! Checks on the vault state and on the amounts of a call.

use soroban_sdk::{assert_with_error, Address, Env};

use crate::constants::MIN_PAUSE_BUDGET_SECS;
use crate::errors::VaultError;
use crate::types::{Action, PendingAction, State};

pub(crate) fn require_positive(e: &Env, amount: i128) {
    assert_with_error!(e, amount > 0, VaultError::InvalidAmount);
}

/// Shares are minted only for assets that arrived. This refuses an asset that
/// takes a transfer fee, and the vault as its own payer.
pub(crate) fn require_received(e: &Env, received: i128, amount: i128) {
    assert_with_error!(e, received == amount, VaultError::InvalidAmount);
}

pub(crate) fn require_deposits_open(e: &Env, s: &State) {
    assert_with_error!(e, !s.deposits_paused, VaultError::DepositsPaused);
}

pub(crate) fn require_withdrawals_open(e: &Env, s: &State) {
    assert_with_error!(e, !s.withdrawals_paused(e), VaultError::WithdrawalsPaused);
}

pub(crate) fn require_backed(e: &Env, backed: bool) {
    assert_with_error!(e, backed, VaultError::MarketNotBacked);
}

/// `total` is the vault's assets before the deposit.
pub(crate) fn require_tvl_room(e: &Env, s: &State, total: i128, assets: i128) {
    let cap = s.settings.tvl_cap;
    let fits = cap == 0 || assets <= cap - total;
    assert_with_error!(e, fits, VaultError::TvlCapExceeded);
}

pub(crate) fn require_within_limit(e: &Env, amount: i128, level: i128) {
    assert_with_error!(e, amount <= level, VaultError::RateLimitExceeded);
}

pub(crate) fn require_liquidity(e: &Env, filled: bool) {
    assert_with_error!(e, filled, VaultError::InsufficientLiquidity);
}

pub(crate) fn require_accepted(e: &Env, accepted: bool) {
    assert_with_error!(e, accepted, VaultError::MarketRejected);
}

/// `held` is what the vault already supplies to the market.
pub(crate) fn require_cap_room(e: &Env, cap: i128, held: i128, amount: i128) {
    assert_with_error!(e, amount <= cap - held, VaultError::SupplyCapExceeded);
}

pub(crate) fn require_idle_reserve(e: &Env, s: &State, idle: i128) {
    let kept = idle >= s.settings.min_idle_reserve;
    assert_with_error!(e, kept, VaultError::MinIdleReserveBreached);
}

pub(crate) fn require_full_queue(e: &Env, s: &State, len: u32) {
    assert_with_error!(e, len == s.markets.len(), VaultError::InvalidQueue);
}

/// Delisting a funded market would hide its assets from the share price.
pub(crate) fn require_empty_market(e: &Env, cap: i128, held: i128) {
    assert_with_error!(e, cap == 0 && held == 0, VaultError::MarketNotEmpty);
}

pub(crate) fn require_free_slot(e: &Env, len: u32, max: u32) {
    assert_with_error!(e, len < max, VaultError::LimitReached);
}

pub(crate) fn require_pause_budget(e: &Env, budget: i128) {
    let enough = budget >= MIN_PAUSE_BUDGET_SECS;
    assert_with_error!(e, enough, VaultError::PauseBudgetLow);
}

/// The vault asset and the vault share belong to the holders.
pub(crate) fn require_foreign_token(e: &Env, s: &State, token: &Address) {
    let foreign = *token != s.asset && *token != e.current_contract_address();
    assert_with_error!(e, foreign, VaultError::InvalidConfig);
}

/// Holders who disagree need open withdrawals for one full delay. During a
/// pause that delay starts when withdrawals reopen. A guardian change is
/// exempt, or a hostile guardian could block it with pauses.
pub(crate) fn require_unlocked(e: &Env, s: &State, pending: &PendingAction) {
    let exits_ready = match pending.action {
        Action::SetGuardian(_) => 0,
        _ => s.exits_open_since.saturating_add(s.timelock_delay),
    };
    let ready = e.ledger().timestamp() >= pending.unlock_ts.max(exits_ready);
    assert_with_error!(e, ready, VaultError::TimelockNotElapsed);
}

/// A hostile guardian must not be able to keep its role, so only the owner can
/// veto a guardian change.
pub(crate) fn require_veto_right(e: &Env, s: &State, caller: &Address, action: &Action) {
    let allowed = !matches!(action, Action::SetGuardian(_)) || *caller == s.owner;
    assert_with_error!(e, allowed, VaultError::Unauthorized);
}
