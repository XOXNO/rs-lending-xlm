//! Allocator entrypoints: moves between markets, and the withdrawal order.

use soroban_sdk::{assert_with_error, contractimpl, Address, Env, Vec};
use vault_interface::MarketId;

use crate::accounting::fees::preview_accrual;
use crate::errors::VaultError;
use crate::events::{QueueUpdated, Reallocated};
use crate::guards::{require_accepted, require_cap_room, require_idle_reserve};
use crate::operations::liquidity::holdings;
use crate::providers::{idle, position, supply, try_withdraw};
use crate::types::{Allocation, Listing};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contractimpl]
impl XoxnoVault {
    /// Runs the withdrawals (`delta < 0`), then the supplies (`delta > 0`).
    pub fn reallocate(e: &Env, caller: Address, allocations: Vec<Allocation>) {
        let mut s = crate::storage::load_and_renew(e);
        s.require_allocator(e, &caller);

        // A provider that cannot be priced must not prevent the allocator
        // from bringing a separate, disabled position back to idle. This
        // narrowly scoped operation never prices shares or changes fee marks.
        let unwind = s.deposits_paused && allocations.len() == 1 && {
            let leg = allocations.get_unchecked(0);
            leg.delta == i128::MIN && s.require_market(e, &leg.market).market.cap == 0
        };
        let (total, backed) = if unwind {
            // No positive leg can use this value.
            (0, false)
        } else {
            let portfolio = holdings(e, &s);
            let total = portfolio.assets;
            preview_accrual(e, &s, total).fees.apply(e, &mut s);
            (total, portfolio.backed)
        };

        // Finish every pull before supplying, regardless of the input order.
        for a in allocations.iter().filter(|a| a.delta < 0) {
            let m = s.require_market(e, &a.market).market;
            let amount = a.delta.saturating_neg();
            let paid = position(e, &s, &m).is_some_and(|q| try_withdraw(e, &mut s, &m, amount, q));
            require_accepted(e, paid);
        }
        // Each supply uses the original NAV and the latest balance of its route.
        let mut supplied = false;
        for a in allocations.iter().filter(|a| a.delta > 0) {
            let m = s.require_market(e, &a.market).market;
            assert_with_error!(e, backed, VaultError::MarketNotBacked);
            let relative = crate::accounting::math::bps_floor(e, total, m.cap_bps);
            let cap = m.cap.min(relative);
            let held = position(e, &s, &m).map_or(0, |p| p.assets);
            require_cap_room(e, cap, held, a.delta);
            supply(e, &mut s, &m, a.delta);
            supplied = true;
        }
        // Pulling assets out of markets is always allowed.
        if supplied {
            require_idle_reserve(e, &s, idle(e, &s));
        }

        s.save(e);
        Reallocated {
            caller,
            allocations,
        }
        .publish(e);
    }

    /// Reorders the markets. Withdrawals draw on them in this order.
    pub fn set_withdraw_queue(e: &Env, caller: Address, order: Vec<MarketId>) {
        let mut s = crate::storage::load_and_renew(e);
        s.require_allocator(e, &caller);
        assert_with_error!(e, order.len() == s.markets.len(), VaultError::InvalidQueue);

        // Moving each market out of the old list rejects duplicates and unknowns.
        let mut markets = Vec::new(e);
        for id in order.iter() {
            let Listing { index, market } = s.require_market(e, &id);
            s.markets.remove(index);
            markets.push_back(market);
        }
        s.markets = markets;
        s.save(e);
        QueueUpdated { order }.publish(e);
    }
}
