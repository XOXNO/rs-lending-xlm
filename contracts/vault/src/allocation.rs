//! Allocator entrypoints: moves between markets, and the withdrawal order.

use soroban_sdk::{contractimpl, Address, Env, Vec};
use vault_interface::MarketId;

use crate::events::{QueueUpdated, Reallocated};
use crate::flows::open;
use crate::guards::{require_accepted, require_cap_room, require_full_queue, require_idle_reserve};
use crate::markets::{idle, position, try_supply, try_withdraw};
use crate::types::{Allocation, Listing, State};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contractimpl]
impl XoxnoVault {
    /// Runs the withdrawals (`delta < 0`), then the supplies (`delta > 0`).
    pub fn reallocate(e: &Env, caller: Address, allocations: Vec<Allocation>) {
        let mut s = open(e).state;
        s.require_allocator(e, &caller);

        for a in allocations.iter().filter(|a| a.delta < 0) {
            s.require_market(e, &a.market);
            let amount = a.delta.saturating_neg();
            let paid = try_withdraw(e, &mut s, &a.market, amount);
            require_accepted(e, paid);
        }
        let mut supplied = false;
        for a in allocations.iter().filter(|a| a.delta > 0) {
            let cap = s.require_market(e, &a.market).market.cap;
            let held = position(e, &s, &a.market).assets;
            require_cap_room(e, cap, held, a.delta);
            let accepted = try_supply(e, &mut s, &a.market, a.delta);
            require_accepted(e, accepted);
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
        let mut s = State::load(e);
        s.require_allocator(e, &caller);
        require_full_queue(e, &s, order.len());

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
