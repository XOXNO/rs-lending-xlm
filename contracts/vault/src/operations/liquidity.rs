//! Portfolio totals and withdrawal queue. Providers own all position accounting.
use crate::errors::VaultError;
use crate::providers::{self, idle, position, try_withdraw};
use crate::types::{Earnings, Holdings, Market, Position, State};

use common::{constants::RAY, math::RatioRounding::Floor};

use soroban_sdk::{assert_with_error, Env, Map};

/// Read views skip empty listings, even when another market shares the spoke or hub.
fn positions<'a>(e: &'a Env, s: &'a State) -> impl Iterator<Item = (Market, Position)> + 'a {
    s.markets.iter().filter_map(move |market| {
        let held = position(e, s, &market)?;
        Some((market, held))
    })
}

/// Idle and supplied assets, and whether every held market is backed.
pub(crate) fn holdings(e: &Env, s: &State) -> Holdings {
    let mut sum = Holdings {
        positions: core::array::from_fn(|_| None),
        assets: idle(e, s),
        backed: true,
    };
    for (i, market) in s.markets.iter().enumerate() {
        let Some(held) = position(e, s, &market) else {
            continue;
        };
        sum.assets += held.assets;
        sum.backed &= held.backed;
        sum.positions[i] = Some(held);
    }
    sum
}

/// Assets, and what they earn in one year at the current pool rates. The pool
/// rate is after the pool's own reserve cut. Idle assets earn nothing.
pub(crate) fn earnings(e: &Env, s: &State) -> Earnings {
    let mut sum = Earnings {
        assets: idle(e, s),
        income: 0,
    };
    for (id, held) in positions(e, s) {
        let rate = providers::apr(e, s, &id);
        sum.assets += held.assets;
        sum.income += crate::accounting::math::scale(e, Floor, rate, held.assets, RAY);
    }
    sum
}

/// Total assets for pricing and the portion available to pay exits, in one pass.
pub(crate) fn liquidity(e: &Env, s: &State) -> (i128, i128) {
    let mut rooms: Map<u32, i128> = Map::new(e);
    let mut total = idle(e, s);
    let mut available = total;
    for (market, held) in positions(e, s) {
        total += held.assets;
        available += providers::liquid(e, s, &market, held, &mut rooms);
    }
    (total, available)
}

/// Fills idle assets to `needed` from the markets in queue order. A market
/// that cannot pay is skipped.
pub(crate) fn ensure_idle(e: &Env, s: &mut State, needed: i128, mut holdings: Holdings) {
    let mut keys = providers::HubsToRefresh::new(e);
    if withdraw_from_queue(e, s, needed, Some((&mut keys, &mut holdings))) {
        return;
    }
    providers::refresh(e, s, &keys);
    let filled = withdraw_from_queue(e, s, needed, None);
    assert_with_error!(e, filled, VaultError::InsufficientLiquidity);
}

/// On the first pass, collect only the hubs that still hold supply for a retry.
fn withdraw_from_queue(
    e: &Env,
    s: &mut State,
    needed: i128,
    mut retry: Option<(&mut providers::HubsToRefresh, &mut Holdings)>,
) -> bool {
    let mut held = idle(e, s);
    for (i, market) in s.markets.clone().iter().enumerate() {
        if held >= needed {
            break;
        }
        // Shared controller hubs can lose liquidity earlier in the queue.
        // On retry the first pass may have changed any position.
        let quote = match &mut retry {
            Some((_, book)) if market.provider != crate::Provider::Xoxno => {
                book.positions[i].take()
            }
            _ => position(e, s, &market),
        };
        let Some(p) = quote else {
            continue;
        };
        let amount = p.assets.min(p.withdrawable_assets).min(needed - held);
        // A request for the whole value closes the position. An exact amount
        // could leave a part below one asset unit, and with it the account NFT.
        let full = amount == p.assets;
        let request = if full { i128::MAX } else { amount };
        if amount > 0 && try_withdraw(e, s, &market, request, p) {
            held = idle(e, s);
            if full || held >= needed {
                continue;
            }
        }
        if let Some((keys, _)) = &mut retry {
            providers::queue_refresh(s, &market, keys);
        }
    }
    held >= needed
}

#[cfg(test)]
#[path = "../../tests/providers/queue.rs"]
mod tests;
