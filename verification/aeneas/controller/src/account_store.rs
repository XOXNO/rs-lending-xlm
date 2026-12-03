//! Controller account routing, checked against production by check_standins.py.
//! The route and spoke guard are extracted. Storage, NFT and strategy checks
//! use typed boundaries in FunsExternal.lean.

use crate::context::Context;
use crate::external::position_nft::{nft_burn_call, nft_mint_call};
use crate::types::{Account, AccountMeta, PositionMode};
use crate::{errors::{GenericError, SpokeError}, storage};
use soroban_sdk::{assert_with_error, panic_with_error, Address, Env, Map};

/// Removes the account (and burns its NFT) when it has no positions left.
pub(crate) fn cleanup_account_if_empty(_env: &Env, _account: &Account, _account_id: u64) {
    unimplemented!("opaque: modelled in FunsExternal.lean")
}

pub(crate) enum AccountGuard {
    Supply,
    Migrate,
    Multiply,
}

/// Creates an account for `caller` when `account_id` is zero. Otherwise it loads the account. An
/// existing account requires a matching spoke. `Migrate` also requires an owner or active delegate.
/// `Multiply` also requires a matching mode.
pub(crate) fn load_or_create_account(
    env: &Env,
    caller: &Address,
    account_id: u64,
    spoke_id: u32,
    mode: PositionMode,
    guard: AccountGuard,
    cache: &mut Context,
) -> (u64, Account) {
    if account_id == 0 {
        return create_account(env, caller, spoke_id, mode, cache);
    }
    let account = storage::get_account(env, account_id);
    match guard {
        AccountGuard::Supply => require_spoke_match(env, &account, spoke_id),
        AccountGuard::Migrate => {
            require_owner_or_delegate(env, account_id, caller, &account.owner);
            require_spoke_match(env, &account, spoke_id);
        }
        AccountGuard::Multiply => {
            require_owner_or_delegate(env, account_id, caller, &account.owner);
            require_spoke_match(env, &account, spoke_id);
            require_mode_match(env, &account, mode);
        }
    }
    (account_id, account)
}

/// Requires the account to belong to `spoke_id`.
fn require_spoke_match(env: &Env, account: &Account, spoke_id: u32) {
    if spoke_id != account.spoke_id {
        panic_with_error!(env, SpokeError::SpokeMismatch);
    }
}

/// How strictly account creation treats a deprecated spoke.
#[derive(Clone, Copy)]
pub(crate) enum SpokeAdmission {
    /// New exposure requires an active spoke.
    ActiveOnly,
    /// Seizure receivers may enter deprecated spokes to unwind existing exposure.
    AllowDeprecated,
}

/// Mints an account NFT and stores empty-account metadata in an active spoke.
pub(crate) fn create_account(
    env: &Env,
    owner: &Address,
    spoke_id: u32,
    mode: PositionMode,
    cache: &mut Context,
) -> (u64, Account) {
    create_account_with(
        env,
        owner,
        spoke_id,
        mode,
        cache,
        SpokeAdmission::ActiveOnly,
    )
}

/// Mints an account NFT and stores metadata. Requires an existing, nonzero spoke. The `admission`
/// value decides whether a deprecated spoke is allowed. The extracted account
/// drops mode from its in-memory projection. The exact mode is still written to metadata.
pub(crate) fn create_account_with(
    env: &Env,
    owner: &Address,
    spoke_id: u32,
    mode: PositionMode,
    cache: &mut Context,
    admission: SpokeAdmission,
) -> (u64, Account) {
    assert_with_error!(env, spoke_id >= 1, SpokeError::SpokeNotFound);
    match admission {
        SpokeAdmission::ActiveOnly => {
            cache.active_spoke(spoke_id);
        }
        SpokeAdmission::AllowDeprecated => {
            let _ = cache.spoke_config(spoke_id);
        }
    }

    let nft = storage::get_position_nft(env);
    let account_id = nft_mint_call(env, &nft, owner);
    let account = Account {
        owner: owner.clone(),
        spoke_id,
        supply_positions: Map::new(env),
        borrow_positions: Map::new(env),
    };
    storage::set_account_meta(env, account_id, &AccountMeta { spoke_id, mode });

    (account_id, account)
}

fn require_mode_match(_env: &Env, _account: &Account, _mode: PositionMode) {
    unimplemented!("opaque: strategy-only account mode check; Supply does not read it")
}

/// Accepts the owner or a registered, active manager delegated by that owner.
pub(crate) fn is_owner_or_delegate(
    env: &Env,
    account_id: u64,
    caller: &Address,
    owner: &Address,
) -> bool {
    if caller == owner {
        return true;
    }
    let active_manager =
        storage::get_position_manager(env, caller).is_some_and(|config| config.is_active);
    active_manager && storage::get_delegates(env, account_id, owner).contains(caller)
}

/// Requires the owner or a registered, active manager delegated by that owner.
pub(crate) fn require_owner_or_delegate(
    env: &Env,
    account_id: u64,
    caller: &Address,
    owner: &Address,
) {
    if is_owner_or_delegate(env, account_id, caller, owner) {
        return;
    }
    panic_with_error!(env, GenericError::NotAuthorized);
}

/// Deletes all account entries and burns its NFT atomically. Account deletion must use this
/// function to preserve the NFT and account existence invariant.
pub(crate) fn remove_account_and_burn_nft(env: &Env, account_id: u64) {
    storage::remove_account_entry(env, account_id);
    let nft = storage::get_position_nft(env);
    nft_burn_call(env, &nft, account_id);
}
