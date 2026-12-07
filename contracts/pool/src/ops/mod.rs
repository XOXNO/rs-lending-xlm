//! Market mutation operations invoked from the pool's public interface.
//!
//! Each submodule implements one logical action (supply, borrow, and others). Shared
//! helpers here load an interest-synced [`Cache`], run multi-leg batches, and
//! emit market state events after each batch.

pub(crate) mod borrow;
pub(crate) mod flash;
pub(crate) mod market;
pub(crate) mod net_settle;
pub(crate) mod recapitalize;
pub(crate) mod repay;
pub(crate) mod revenue;
pub(crate) mod seize;
pub(crate) mod strategy;
pub(crate) mod supply;
pub(crate) mod withdraw;

use common::errors::GenericError;
use common::math::fp::Ray;
use common::ttl::renew_instance;
use common::types::{HubAssetKey, MarketStateSnapshot, PoolAction};
use common::validation::require_nonneg_amount;

use soroban_sdk::{assert_with_error, Env, IntoVal, TryFromVal, Val, Vec};

use crate::cache::Cache;
use crate::{events, interest};

/// Loads a market cache and accrues interest through the current ledger time.
pub(crate) fn synced_market(env: &Env, hub_asset: &HubAssetKey) -> Cache {
    let mut cache = Cache::load(env, hub_asset);
    interest::global_sync(env, &mut cache);
    cache
}

/// Renews instance TTL, then loads and accrues the market.
pub(crate) fn renewed_market(env: &Env, hub_asset: &HubAssetKey) -> Cache {
    renew_instance(env);
    synced_market(env, hub_asset)
}

/// Validates `action.amount ≥ 0` and `action.position.scaled_amount ≥ 0`, syncs
/// the market, and returns (cache, scaled position).
pub(crate) fn load_leg(env: &Env, action: &PoolAction) -> (Cache, Ray) {
    require_nonneg_amount(env, action.amount);
    require_nonneg_amount(env, action.position.scaled_amount);
    let cache = synced_market(env, &action.hub_asset);
    (cache, Ray::from(action.position.scaled_amount))
}

/// Runs a multi-entry batch: renews the instance, applies `leg` per entry, and emits one
/// market state batch event (none for an empty batch).
///
/// Each leg returns a result `R` plus a [`MarketStateSnapshot`] for the event batch.
/// With `unique_markets`, a batch that repeats a market panics with `InvalidPayments`.
/// Each leg carries a position read before the batch, so a second leg would be stale.
pub(crate) fn run_batch<E, R>(
    env: &Env,
    entries: Vec<E>,
    unique_markets: bool,
    leg: impl FnMut(&Env, &E) -> (R, MarketStateSnapshot),
) -> Vec<R>
where
    E: IntoVal<Env, Val> + TryFromVal<Env, Val> + Clone,
    R: IntoVal<Env, Val> + TryFromVal<Env, Val> + Clone,
{
    run_batch_with(env, entries, unique_markets, ClosureLeg(leg))
}

pub(super) trait BatchLeg<E, R> {
    fn apply(&mut self, env: &Env, entry: &E) -> (R, MarketStateSnapshot);
}

struct ClosureLeg<F>(F);

impl<E, R, F> BatchLeg<E, R> for ClosureLeg<F>
where
    F: FnMut(&Env, &E) -> (R, MarketStateSnapshot),
{
    fn apply(&mut self, env: &Env, entry: &E) -> (R, MarketStateSnapshot) {
        (self.0)(env, entry)
    }
}

fn run_batch_with<E, R>(
    env: &Env,
    entries: Vec<E>,
    unique_markets: bool,
    mut leg: impl BatchLeg<E, R>,
) -> Vec<R>
where
    E: IntoVal<Env, Val> + TryFromVal<Env, Val> + Clone,
    R: IntoVal<Env, Val> + TryFromVal<Env, Val> + Clone,
{
    renew_instance(env);

    let mut results = Vec::new(env);
    let mut snapshots = Vec::new(env);
    let mut markets = Vec::new(env);
    for entry in entries.iter() {
        let (result, snapshot) = leg.apply(env, &entry);
        if unique_markets {
            let repeated = markets.contains(&snapshot.hub_asset);
            assert_with_error!(env, !repeated, GenericError::InvalidPayments);
            markets.push_back(snapshot.hub_asset.clone());
        }
        results.push_back(result);
        snapshots.push_back(snapshot);
    }

    events::emit_market_state_batch(env, snapshots);
    results
}
