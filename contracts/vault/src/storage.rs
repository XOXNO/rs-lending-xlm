//! Vault storage. One instance entry holds the whole state except pending
//! actions, whitelist flags, and the OpenZeppelin share-token entries.

use common::constants::{TTL_BUMP_USER, TTL_THRESHOLD_USER};
use common::types::HubAssetKey;
use common::validation::expect_invariant;
use soroban_sdk::{contracttype, panic_with_error, Address, Env, Map};
use vault_interface::MarketId;

use crate::errors::VaultError;
use crate::types::{Listing, PendingAction, State};

#[contracttype]
enum Key {
    State,
    Pending,
    NextActionId,
    Whitelist(Address),
}

/// Administrative writes renew the instance without triggering a valuation.
pub(crate) fn load_and_renew(e: &Env) -> State {
    common::ttl::renew_instance(e);
    State::load(e)
}

impl State {
    pub(crate) fn load(e: &Env) -> Self {
        // The constructor writes this key.
        expect_invariant(e, e.storage().instance().get(&Key::State))
    }

    pub(crate) fn save(&self, e: &Env) {
        e.storage().instance().set(&Key::State, self);
    }

    pub(crate) fn hub_asset(&self, market: &MarketId) -> HubAssetKey {
        HubAssetKey {
            hub_id: market.hub_id,
            asset: self.asset.clone(),
        }
    }

    pub(crate) fn listing(&self, id: &MarketId) -> Option<Listing> {
        self.markets
            .iter()
            .enumerate()
            .find(|(_, market)| market.id == *id)
            .map(|(index, market)| Listing {
                index: index as u32,
                market,
            })
    }

    pub(crate) fn require_market(&self, e: &Env, id: &MarketId) -> Listing {
        self.listing(id)
            .unwrap_or_else(|| panic_with_error!(e, VaultError::MarketNotFound))
    }

    pub(crate) fn withdrawals_paused(&self, e: &Env) -> bool {
        e.ledger().timestamp() < self.exits_open_since
    }
}

pub(crate) fn pending_actions(e: &Env) -> Map<u64, PendingAction> {
    e.storage()
        .instance()
        .get(&Key::Pending)
        .unwrap_or_else(|| Map::new(e))
}

pub(crate) fn save_pending_actions(e: &Env, actions: &Map<u64, PendingAction>) {
    e.storage().instance().set(&Key::Pending, actions);
}

pub(crate) fn next_action_id(e: &Env) -> u64 {
    let id: u64 = e.storage().instance().get(&Key::NextActionId).unwrap_or(1);
    e.storage().instance().set(&Key::NextActionId, &(id + 1));
    id
}

pub(crate) fn is_whitelisted(e: &Env, user: &Address) -> bool {
    e.storage().persistent().has(&Key::Whitelist(user.clone()))
}

pub(crate) fn set_whitelisted(e: &Env, user: &Address, allowed: bool) {
    let key = Key::Whitelist(user.clone());
    let store = e.storage().persistent();
    if allowed {
        store.set(&key, &());
        store.extend_ttl(&key, TTL_THRESHOLD_USER, TTL_BUMP_USER);
    } else {
        store.remove(&key);
    }
}

pub(crate) fn renew_whitelist(e: &Env, user: &Address) {
    e.storage().persistent().extend_ttl(
        &Key::Whitelist(user.clone()),
        TTL_THRESHOLD_USER,
        TTL_BUMP_USER,
    );
}
