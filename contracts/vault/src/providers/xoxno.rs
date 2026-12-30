//! Controller markets: valuation, supply, and withdrawal.

use super::{field, Fields};
use crate::accounting::math::scale;
use common::token::authorize_transfer_as_current;
use common::types::HubAssetKey;
use common::{
    constants::RAY,
    math::RatioRounding::{Ceil, Floor},
};

use controller_interface::ControllerClient;
use pool_interface::LiquidityPoolClient;
use soroban_sdk::{
    contractclient, panic_with_error, symbol_short, vec, Address, Env, Error, IntoVal, Map, Val,
};
use vault_interface::MarketId;

use crate::errors::VaultError;
use crate::guards::require_accepted;
use crate::types::{Position, State};

// Project the external structs onto the fields used for valuation.
#[contractclient(name = "ReadClient")]
#[allow(dead_code)]
trait Read {
    fn get_sync_data(e: Env, key: HubAssetKey) -> Fields;
    fn get_spoke_asset(e: Env, spoke_id: u32, key: HubAssetKey) -> Fields;
    fn get_account_positions(e: Env, id: u64) -> (Map<HubAssetKey, Fields>, Map<HubAssetKey, Val>);
}

pub(crate) fn validate_native(e: &Env, s: &State, id: &MarketId) {
    let listing =
        ReadClient::new(e, &s.controller).try_get_spoke_asset(&id.spoke_id, &s.hub_asset(id));
    require_accepted(e, matches!(listing, Ok(Ok(_))));
}

// Native routes use the deployment controller and pool. The dispatcher
// checks the spoke ID when listing. Look up live state on the native route.
pub(super) fn paused(e: &Env, s: &State, id: &MarketId) -> bool {
    let listing =
        ReadClient::new(e, &s.controller).try_get_spoke_asset(&id.spoke_id, &s.hub_asset(id));
    matches!(listing, Ok(Ok(listing)) if field::<bool>(&listing, "paused"))
}

/// Only an absent entry means a closed position. Its payout can round to zero.
pub(super) fn scaled_supply(e: &Env, s: &State, market: &MarketId) -> Option<i128> {
    let id = s.accounts.get(market.spoke_id)?;
    let (supplies, debts) = ReadClient::new(e, &s.controller).get_account_positions(&id);
    // A missing account also returns two empty maps. A tracked vault account
    // must still hold supply, even when it is on another hub of this spoke.
    require_accepted(e, !supplies.is_empty() && debts.is_empty());
    Some(field(&supplies.get(s.hub_asset(market))?, "scaled_amount"))
}

pub(super) fn position(e: &Env, s: &State, market: &MarketId) -> Option<Position> {
    let scaled = scaled_supply(e, s, market)?;
    let key = s.hub_asset(market);
    let pool = LiquidityPoolClient::new(e, &s.pool);
    let sync = ReadClient::new(e, &s.pool).get_sync_data(&key);
    let params: Fields = field(&sync, "params");
    let state: Fields = field(&sync, "state");
    let index = pool.get_bulk_indexes(&vec![e, key]).get_unchecked(0);
    let unit = 10i128.pow(field(&params, "asset_decimals"));
    let to_asset = |ray| scale(e, Floor, ray, unit, RAY);
    let supply = |shares| scale(e, Floor, shares, index.supply_index, RAY);
    let assets = to_asset(supply(scaled));
    let claims = supply(field(&state, "supplied"));
    let debt = scale(e, Ceil, field(&state, "borrowed"), index.borrow_index, RAY);
    let cash: i128 = field(&state, "cash");
    let backed = claims <= debt || to_asset(claims - debt) <= cash;
    let mut withdrawable_assets = cash;
    let max_utilization = field(&params, "max_utilization");
    if max_utilization < RAY && debt > 0 {
        // Supply that must stay so that debt <= supply * max_utilization.
        let locked = scale(e, Ceil, debt, RAY, max_utilization);
        let unlocked = to_asset((claims - locked).max(0)) - 1;
        withdrawable_assets = withdrawable_assets.min(unlocked).max(0);
    }
    Some(Position {
        redemption: super::Redemption::Native,
        assets,
        withdrawable_assets,
        backed,
    })
}

// Controller deployment and position NFT ABI (see position-nft/README.md).
const POSITION_NFT_DEPLOY_SALT: [u8; 32] = [1; 32];
const NON_EXISTENT_TOKEN: Error = Error::from_contract_error(200);

/// Only the explicit missing-token error proves absence. An unavailable
/// contract or an unreadable owner must roll back.
fn nft_owner(e: &Env, s: &State, account_id: u64) -> Option<Address> {
    let token_id = u32::try_from(account_id)
        .unwrap_or_else(|_| panic_with_error!(e, VaultError::MarketRejected));
    let nft = e
        .deployer()
        .with_address(s.controller.clone(), POSITION_NFT_DEPLOY_SALT)
        .deployed_address();
    let owner = e.try_invoke_contract::<Address, Error>(
        &nft,
        &symbol_short!("owner_of"),
        (token_id,).into_val(e),
    );
    match owner {
        Ok(Ok(owner)) => Some(owner),
        Err(Ok(error)) if error == NON_EXISTENT_TOKEN => None,
        _ => panic_with_error!(e, VaultError::MarketRejected),
    }
}

/// Supplies idle assets. A rejected allocation reverts the entire rebalance.
pub(super) fn supply(e: &Env, s: &mut State, market: &MarketId, amount: i128) {
    let vault = e.current_contract_address();
    authorize_transfer_as_current(e, &s.asset, &vault, &s.pool, amount);
    let account_id = s.accounts.get(market.spoke_id).unwrap_or(0);
    let result = ControllerClient::new(e, &s.controller).try_supply(
        &vault,
        &account_id,
        &market.spoke_id,
        &vec![e, (s.hub_asset(market), amount)],
    );
    let Ok(Ok(returned)) = result else {
        panic_with_error!(e, VaultError::MarketRejected);
    };
    if account_id == 0 {
        require_accepted(e, returned != 0 && nft_owner(e, s, returned) == Some(vault));
        s.accounts.set(market.spoke_id, returned);
    } else {
        require_accepted(e, returned == account_id);
    }
}

/// Withdraws up to `amount` to idle. Returns `false` when the controller
/// rejects it, for example because the listing is paused.
pub(super) fn try_withdraw(e: &Env, s: &mut State, market: &MarketId, amount: i128) -> bool {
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
    let Ok(payout) = result else {
        return false;
    };
    // A successful call with an unreadable response may have changed custody.
    require_accepted(e, payout.is_ok_and(|paid| paid.len() == 1));
    // Several markets can share a spoke. Only forget its ID after both
    // the controller account and its NFT are gone in this transaction.
    if !controller.account_exists(&account_id) {
        require_accepted(e, nft_owner(e, s, account_id).is_none());
        s.accounts.remove(market.spoke_id);
    }
    true
}

pub(super) fn apr(e: &Env, s: &State, market: &MarketId) -> i128 {
    LiquidityPoolClient::new(e, &s.pool).get_deposit_rate(&s.hub_asset(market))
}
