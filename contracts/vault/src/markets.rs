//! Controller markets: valuation, supply, withdrawal, and allocation.

use common::constants::{MS_PER_SECOND, RAY};
use common::math::fp::Ray;
use common::rates::{simulate_update_indexes, unscale_supply_floor};
use common::token::authorize_transfer_as_current;
use controller_interface::ControllerClient;
use pool_interface::LiquidityPoolClient;
use soroban_sdk::{
    assert_with_error, contractimpl, contracttype, token::TokenClient, vec, Address, Env, Map, Vec,
};
use vault_interface::MarketId;

use crate::errors::VaultError;
use crate::events::{QueueUpdated, Reallocated};
use crate::flows::open;
use crate::state::{Market, State};
use crate::{XoxnoVault, XoxnoVaultArgs, XoxnoVaultClient};

#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Allocation {
    pub market: MarketId,
    /// Positive supplies idle assets. Negative withdraws to idle.
    pub delta: i128,
}

/// Vault position in one market, at indexes accrued to now.
pub(crate) struct Position {
    /// Value rounded down, which is what the pool pays.
    pub(crate) assets: i128,
    /// Amount the pool can pay now, within its cash and max utilization. Every
    /// spoke of a hub shares it. It can be low until the pool accrues, because
    /// the simulation leaves out pending protocol revenue.
    room: i128,
    /// `false` when the market has a backing shortfall (INV-ACCT-04).
    pub(crate) backed: bool,
}

pub(crate) fn position(e: &Env, s: &State, market: &MarketId) -> Position {
    let key = s.hub_asset(market);
    let controller = ControllerClient::new(e, &s.controller);
    let held = s.accounts.get(market.spoke_id).and_then(|id| {
        let (supplies, _) = controller.get_account_positions(&id);
        supplies.get(key.clone())
    });
    let Some(held) = held else {
        return Position {
            assets: 0,
            room: 0,
            backed: true,
        };
    };

    let sync = LiquidityPoolClient::new(e, &s.pool).get_sync_data(&key);
    let index = simulate_update_indexes(e, e.ledger().timestamp() * MS_PER_SECOND, &sync);
    let decimals = sync.params.asset_decimals;
    let assets = unscale_supply_floor(
        e,
        Ray::from(held.scaled_amount),
        index.supply_index,
        decimals,
    );

    let claims = Ray::from(sync.state.supplied).mul_floor(e, index.supply_index);
    let debt = Ray::from(sync.state.borrowed).mul_ceil(e, index.borrow_index);
    let cash = sync.state.cash;
    let backed = claims <= debt || claims.checked_sub(e, debt).to_asset_floor(e, decimals) <= cash;

    let mut room = cash;
    let max_utilization = Ray::from(sync.params.max_utilization);
    if max_utilization.raw() < RAY && debt.raw() > 0 {
        // Supply that must stay so that `debt <= supply * max_utilization`.
        let locked = debt.div_ceil(e, max_utilization);
        let unlocked = if claims > locked {
            claims.checked_sub(e, locked).to_asset_floor(e, decimals) - 1
        } else {
            0
        };
        room = room.min(unlocked).max(0);
    }
    Position {
        assets,
        room,
        backed,
    }
}

pub(crate) fn idle(e: &Env, s: &State) -> i128 {
    TokenClient::new(e, &s.asset).balance(&e.current_contract_address())
}

/// Idle and supplied assets, and whether every held market is backed.
pub(crate) fn totals(e: &Env, s: &State) -> (i128, bool) {
    s.markets.iter().fold((idle(e, s), true), |sum, market| {
        let held = position(e, s, &market.id);
        (sum.0 + held.assets, sum.1 && held.backed)
    })
}

/// Assets that an exit can reach now.
pub(crate) fn liquidity(e: &Env, s: &State) -> i128 {
    let controller = ControllerClient::new(e, &s.controller);
    let mut rooms: Map<u32, i128> = Map::new(e);
    s.markets.iter().fold(idle(e, s), |sum, Market { id, .. }| {
        let listing = controller.try_get_spoke_asset(&id.spoke_id, &s.hub_asset(&id));
        if matches!(listing, Ok(Ok(listing)) if listing.paused) {
            return sum;
        }
        let held = position(e, s, &id);
        let room = rooms.get(id.hub_id).unwrap_or(held.room);
        let liquid = held.assets.min(room);
        rooms.set(id.hub_id, room - liquid);
        sum + liquid
    })
}

/// Supplies `amount` of idle assets. Returns `false` when the controller
/// rejects it, for example because the listing is paused, frozen, or capped.
fn try_supply(e: &Env, s: &mut State, market: &MarketId, amount: i128) -> bool {
    let vault = e.current_contract_address();
    authorize_transfer_as_current(e, &s.asset, &vault, &s.pool, amount);
    let account_id = s.accounts.get(market.spoke_id).unwrap_or(0);
    let result = ControllerClient::new(e, &s.controller).try_supply(
        &vault,
        &account_id,
        &market.spoke_id,
        &vec![e, (s.hub_asset(market), amount)],
    );
    let Ok(Ok(account_id)) = result else {
        return false;
    };
    s.accounts.set(market.spoke_id, account_id);
    true
}

/// Withdraws up to `amount` to idle. Returns `false` when the controller
/// rejects it, for example because the listing is paused.
fn try_withdraw(e: &Env, s: &mut State, market: &MarketId, amount: i128) -> bool {
    let Some(account_id) = s.accounts.get(market.spoke_id) else {
        return false;
    };
    let controller = ControllerClient::new(e, &s.controller);
    let result = controller.try_withdraw(
        &e.current_contract_address(),
        &account_id,
        &vec![e, (s.hub_asset(market), amount)],
        &None,
    );
    if !matches!(result, Ok(Ok(_))) {
        return false;
    }
    // The controller burns the account NFT with its last position, in the same
    // call. The next supply must then open a new account.
    if !controller.account_exists(&account_id) {
        s.accounts.remove(market.spoke_id);
    }
    true
}

/// Fills idle assets to `needed` from the markets in queue order. A market
/// that cannot pay is skipped.
pub(crate) fn ensure_idle(e: &Env, s: &mut State, needed: i128) {
    if pull(e, s, needed) {
        return;
    }
    // Accrual books pending protocol revenue, which can free more room. The
    // controller rejects it while paused.
    let mut keys = Vec::new(e);
    for market in s.markets.iter() {
        let key = s.hub_asset(&market.id);
        if !keys.contains(&key) {
            keys.push_back(key);
        }
    }
    let vault = e.current_contract_address();
    let _ = ControllerClient::new(e, &s.controller).try_update_indexes(&vault, &keys);
    let filled = pull(e, s, needed);
    assert_with_error!(e, filled, VaultError::InsufficientLiquidity);
}

fn pull(e: &Env, s: &mut State, needed: i128) -> bool {
    let mut held = idle(e, s);
    for market in s.markets.clone().iter() {
        if held >= needed {
            break;
        }
        let p = position(e, s, &market.id);
        let amount = p.assets.min(p.room).min(needed - held);
        // A request for the whole value closes the position. An exact amount
        // could leave a part below one asset unit, and with it the account NFT.
        let request = if amount == p.assets {
            i128::MAX
        } else {
            amount
        };
        if amount > 0 && try_withdraw(e, s, &market.id, request) {
            held = idle(e, s);
        }
    }
    held >= needed
}

/// Supplies idle assets above the reserve once they pass the threshold. The
/// assets stay idle when the market cannot take them.
pub(crate) fn auto_supply(e: &Env, s: &mut State) {
    if !s.settings.auto_supply_enabled {
        return;
    }
    let id = s.settings.auto_supply_market.clone();
    let Some(market) = s.market_index(&id).and_then(|i| s.markets.get(i)) else {
        return;
    };
    let idle = idle(e, s);
    let reserve = s.settings.min_idle_reserve;
    if idle <= s.settings.auto_supply_threshold.max(reserve) {
        return;
    }
    let room = market.cap - position(e, s, &id).assets;
    let amount = room.min(idle - reserve);
    if amount > 0 {
        try_supply(e, s, &id, amount);
    }
}

#[contractimpl]
impl XoxnoVault {
    /// Runs the withdrawals (`delta < 0`), then the supplies (`delta > 0`).
    pub fn reallocate(e: &Env, caller: Address, allocations: Vec<Allocation>) {
        let (mut s, ..) = open(e);
        s.require_allocator(e, &caller);

        for a in allocations.iter().filter(|a| a.delta < 0) {
            s.require_market(e, &a.market);
            let amount = a.delta.saturating_neg();
            let paid = try_withdraw(e, &mut s, &a.market, amount);
            assert_with_error!(e, paid, VaultError::MarketRejected);
        }
        let mut supplied = false;
        for a in allocations.iter().filter(|a| a.delta > 0) {
            let (_, market) = s.require_market(e, &a.market);
            let room = market.cap - position(e, &s, &a.market).assets;
            assert_with_error!(e, a.delta <= room, VaultError::SupplyCapExceeded);
            let accepted = try_supply(e, &mut s, &a.market, a.delta);
            assert_with_error!(e, accepted, VaultError::MarketRejected);
            supplied = true;
        }
        // Pulling assets out of markets is always allowed.
        let reserve_kept = !supplied || idle(e, &s) >= s.settings.min_idle_reserve;
        assert_with_error!(e, reserve_kept, VaultError::MinIdleReserveBreached);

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
        assert_with_error!(e, order.len() == s.markets.len(), VaultError::InvalidQueue);

        // Moving each market out of the old list rejects duplicates and unknowns.
        let mut markets = Vec::new(e);
        for id in order.iter() {
            let (index, market) = s.require_market(e, &id);
            s.markets.remove(index);
            markets.push_back(market);
        }
        s.markets = markets;
        s.save(e);
        QueueUpdated { order }.publish(e);
    }
}
