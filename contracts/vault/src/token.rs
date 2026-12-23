//! SEP-41 user balance and allowance primitives (uncached persistent storage).

use soroban_sdk::{panic_with_error, Address, Env};

use crate::errors::VaultError;
use crate::events;
use crate::guards::require_nonneg;
use crate::storage::{bump_instance, get_allowance, get_balance, set_allowance, set_balance};

pub(crate) fn transfer_shares(env: &Env, from: &Address, to: &Address, amount: i128) {
    require_nonneg(env, amount, VaultError::ZeroAmount);
    bump_instance(env);
    let from_bal = get_balance(env, from);
    if from_bal < amount {
        panic_with_error!(env, VaultError::InsufficientBalance);
    }
    set_balance(env, from, from_bal - amount);
    let to_bal = get_balance(env, to);
    set_balance(env, to, to_bal + amount);
    events::emit_transfer(env, from, to, amount);
}

pub(crate) fn approve_shares(
    env: &Env,
    from: &Address,
    spender: &Address,
    amount: i128,
    expiration_ledger: u32,
) {
    from.require_auth();
    bump_instance(env);
    set_allowance(env, from, spender, amount, expiration_ledger);
    events::emit_approve(env, from, spender, amount, expiration_ledger);
}

pub(crate) fn spend_allowance(env: &Env, owner: &Address, spender: &Address, amount: i128) {
    let cur = get_allowance(env, owner, spender);
    if cur.amount < amount {
        panic_with_error!(env, VaultError::InsufficientAllowance);
    }
    set_allowance(
        env,
        owner,
        spender,
        cur.amount - amount,
        cur.expiration_ledger,
    );
}
