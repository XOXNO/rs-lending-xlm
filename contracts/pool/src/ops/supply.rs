//! Supply leg: mint supply shares and credit cash for deposited assets.
//!
//! The controller transfers the underlying into the pool before this call.
//! Rejects a market with a backing shortfall, so suppliers do not enter an
//! insolvent book (INV-ACCT-04), and a total above the entry ceiling
//! (INV-ACCT-11).

use common::errors::GenericError;
use common::math::fp::Ray;
use common::types::{MarketStateSnapshot, PoolPositionMutation, PoolSupplyEntry};

use soroban_sdk::{assert_with_error, Env, Vec};

use crate::{cache::Cache, guards, ops};

pub(crate) fn apply_batch(env: &Env, entries: Vec<PoolSupplyEntry>) -> Vec<PoolPositionMutation> {
    ops::run_batch_with(env, entries, true, SupplyLeg)
}

struct SupplyLeg;

impl ops::BatchLeg<PoolSupplyEntry, PoolPositionMutation> for SupplyLeg {
    fn apply(
        &mut self,
        env: &Env,
        entry: &PoolSupplyEntry,
    ) -> (PoolPositionMutation, MarketStateSnapshot) {
        apply(env, entry)
    }
}

/// Accrues interest, mints scaled supply shares, credits cash, and commits the
/// market state. A zero amount mints no shares. A positive amount that rounds
/// to zero shares panics with `SupplyRoundsToZeroShares`. A mint that takes a
/// market total above the entry ceiling panics with `MarketCeilingReached`.
/// Returns the position mutation (updated scaled supply and indexes) and the
/// market snapshot.
pub(crate) fn apply(
    env: &Env,
    entry: &PoolSupplyEntry,
) -> (PoolPositionMutation, MarketStateSnapshot) {
    let (cache, position) = prepare(env, entry);
    let snapshot = cache.commit();
    (
        cache.position_mutation(position, entry.action.amount),
        snapshot,
    )
}

/// Runs the leg's accounting and returns the state about to be committed.
fn prepare(env: &Env, entry: &PoolSupplyEntry) -> (Cache, Ray) {
    let (mut cache, mut position) = ops::load_leg(env, &entry.action);
    let amount = entry.action.amount;

    guards::require_backed_market(env, &cache);

    let minted = cache.calculate_scaled_supply(amount);
    assert_with_error!(
        env,
        amount == 0 || minted.raw() > 0,
        GenericError::SupplyRoundsToZeroShares
    );

    position = position.checked_add(env, minted);
    cache.mint_supply(minted);
    guards::require_within_entry_ceiling(env, &cache);

    cache.credit_cash(amount);

    (cache, position)
}
