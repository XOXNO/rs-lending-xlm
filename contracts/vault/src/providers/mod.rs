//! Typed, internal dispatch. Listings select a pool, never arbitrary call data.
mod blend;
mod klend;
mod kvault;
mod receipts;
mod xoxno;

use crate::{types::Position, Market, Provider, State, VaultError};
use common::types::HubAssetKey;
use controller_interface::ControllerClient;

use soroban_sdk::{
    assert_with_error, Address, BytesN, Env, Executable, Map, Symbol, TryFromVal, Val,
};

/// Settlement inputs captured at the same time as NAV. A holder exit never
/// needs to value the same independent receipt three times in one ledger.
pub(crate) enum Redemption {
    Native,
    Blend(blend::Holding),
    Klend(receipts::Rate),
    Kvault(kvault::KvaultSnapshot),
}

/// Underlying cash held directly by this vault.
pub(crate) fn idle(e: &Env, s: &State) -> i128 {
    soroban_sdk::token::TokenClient::new(e, &s.asset).balance(&e.current_contract_address())
}

impl Provider {
    pub(crate) fn receipt(&self) -> Option<&Address> {
        match self {
            Self::Klend(r) => Some(&r.ctoken),
            Self::Kvault(r) => Some(&r.shares),
            _ => None,
        }
    }

    fn reserve(&self) -> Option<&crate::KlendReserve> {
        match self {
            Self::Klend(r) => Some(r),
            Self::Kvault(r) => Some(&r.underlying),
            _ => None,
        }
    }

    // A wrapper and a direct listing can refer to the same underlying reserve.
    fn overlaps(&self, other: &Self) -> bool {
        if let (Self::Blend(a), Self::Blend(b)) = (self, other) {
            return a.address == b.address;
        }
        let (Some(a), Some(b)) = (self.reserve(), other.reserve()) else {
            return false;
        };
        self.receipt() == other.receipt()
            || a.ctoken == b.ctoken
            || (a.pool == b.pool && a.market == b.market && a.reserve == b.reserve)
    }
}

fn require_pinned(e: &Env, address: &Address, hash: &BytesN<32>) {
    let expected = Executable::Wasm(hash.clone());
    crate::guards::require_accepted(e, address.executable() == Some(expected));
}

pub(crate) use xoxno::validate_native;

pub(crate) fn validate_new(e: &Env, s: &State, m: &Market) {
    // Spoke zero is reserved for external routes. The hub field is a local key.
    let valid_spoke = (m.id.spoke_id == 0) == (m.provider != Provider::Xoxno);
    assert_with_error!(e, valid_spoke, VaultError::InvalidConfig);
    match &m.provider {
        Provider::Xoxno => return validate_native(e, s, &m.id),
        Provider::Blend(pool) => {
            blend::read(e, s, pool);
        }
        Provider::Kvault(route) => kvault::validate(e, s, route),
        Provider::Klend(route) => klend::validate(e, s, route),
    }
    // A second listing of the same balance would count the assets twice.
    let duplicate = s
        .markets
        .iter()
        .any(|other| m.provider.overlaps(&other.provider));
    assert_with_error!(e, !duplicate, VaultError::InvalidConfig);
}

pub(crate) fn empty(e: &Env, s: &State, m: &Market) -> bool {
    match &m.provider {
        Provider::Kvault(p) => kvault::balance(e, p) == 0,
        Provider::Klend(p) => klend::balance(e, p) == 0,
        Provider::Blend(pool) => blend::read(e, s, pool).holding.shares == 0,
        Provider::Xoxno => xoxno::scaled_supply(e, s, &m.id).is_none(),
    }
}

pub(crate) fn position(e: &Env, s: &State, m: &Market) -> Option<Position> {
    match &m.provider {
        Provider::Kvault(p) => kvault::position(e, s, p),
        Provider::Klend(p) => klend::position(e, s, p),
        Provider::Blend(pool) => blend::position(e, s, pool),
        Provider::Xoxno => xoxno::position(e, s, &m.id),
    }
}

pub(crate) fn supply(e: &Env, s: &mut State, m: &Market, amount: i128) {
    match &m.provider {
        Provider::Kvault(p) => kvault::supply(e, s, p, amount),
        Provider::Klend(p) => klend::supply(e, s, p, amount),
        Provider::Blend(pool) => blend::supply(e, s, pool, amount),
        Provider::Xoxno => xoxno::supply(e, s, &m.id, amount),
    }
}

pub(crate) fn try_withdraw(
    e: &Env,
    s: &mut State,
    m: &Market,
    amount: i128,
    quote: Position,
) -> bool {
    match (&m.provider, quote.redemption) {
        (Provider::Kvault(p), Redemption::Kvault(book)) => {
            kvault::try_withdraw(e, s, p, amount, book)
        }
        (Provider::Klend(p), Redemption::Klend(rate)) => klend::try_withdraw(e, s, p, amount, rate),
        (Provider::Blend(pool), Redemption::Blend(holding)) => {
            blend::try_withdraw(e, s, pool, amount, holding)
        }
        (Provider::Xoxno, Redemption::Native) => xoxno::try_withdraw(e, s, &m.id, amount),
        _ => soroban_sdk::panic_with_error!(e, VaultError::MarketRejected),
    }
}

type Fields = Map<Symbol, Val>;
pub(crate) fn apr(e: &Env, s: &State, m: &Market) -> i128 {
    match &m.provider {
        Provider::Kvault(p) => kvault::apr(e, p),
        Provider::Klend(p) => klend::apr(e, p),
        Provider::Blend(pool) => blend::apr(e, s, pool),
        Provider::Xoxno => xoxno::apr(e, s, &m.id),
    }
}

// Decode only fields used by the vault. Missing or mistyped data aborts valuation.
fn field<T: TryFromVal<Env, Val>>(map: &Fields, key: &str) -> T {
    let e = map.env();
    T::try_from_val(e, &map.get_unchecked(Symbol::new(e, key)))
        .ok()
        .unwrap()
}

pub(crate) fn liquid(
    e: &Env,
    s: &State,
    market: &Market,
    held: Position,
    rooms: &mut Map<u32, i128>,
) -> i128 {
    if market.provider != Provider::Xoxno {
        return held.assets.min(held.withdrawable_assets);
    }
    let id = &market.id;
    if xoxno::paused(e, s, id) {
        return 0;
    }
    let withdrawable_assets = rooms.get(id.hub_id).unwrap_or(held.withdrawable_assets);
    let liquid = held.assets.min(withdrawable_assets);
    rooms.set(id.hub_id, withdrawable_assets - liquid);
    liquid
}

// Native markets can free additional liquidity by booking pending revenue.
pub(crate) type HubsToRefresh = soroban_sdk::Vec<HubAssetKey>;

pub(crate) fn queue_refresh(s: &State, m: &Market, keys: &mut HubsToRefresh) {
    if m.provider == Provider::Xoxno {
        let key = s.hub_asset(&m.id);
        if !keys.contains(&key) {
            keys.push_back(key);
        }
    }
}

pub(crate) fn refresh(e: &Env, s: &State, keys: &HubsToRefresh) {
    assert_with_error!(e, !keys.is_empty(), VaultError::InsufficientLiquidity);
    let _ = ControllerClient::new(e, &s.controller)
        .try_update_indexes(&e.current_contract_address(), keys);
}

#[cfg(test)]
#[path = "../../tests/overlap.rs"]
mod overlap;

#[cfg(test)]
#[path = "../../tests/providers/mod.rs"]
pub(crate) mod scenarios;
