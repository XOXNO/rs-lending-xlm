//! Exercise the first queue pass directly. A successful retry could hide
//! an unnecessary controller withdrawal or a stale first-pass quote.
extern crate std;

use super::{holdings, withdraw_from_queue};
use crate::{
    providers::{
        scenarios::{fields, fixture, fund, register},
        HubsToRefresh,
    },
    Market, Provider,
};
use common::{
    constants::RAY,
    types::{HubAssetKey, MarketIndexRaw},
};
use soroban_sdk::{token::TokenClient, vec, Address, FromVal, IntoVal, Map, Symbol, Val, Vec};
use std::{cell::Cell, rc::Rc};
use vault_interface::MarketId;

type Fields = Map<Symbol, Val>;

const UNIT: i128 = RAY / 10_000_000;

fn first_pass(cash: i128, needed: i128, has_supply: bool) -> (bool, u32, u32) {
    let (e, id, mut s) = fixture();
    let market = MarketId {
        spoke_id: 1,
        hub_id: 1,
    };
    let key = s.hub_asset(&market);
    let asset = s.asset.clone();
    let available = Rc::new(Cell::new(100));
    let live_cash = available.clone();
    let withdrawals = Rc::new(Cell::new(0));
    let calls = withdrawals.clone();
    let controller = register(&e, move |m, e, args| match m {
        "get_account_positions" => {
            let mut supply = Map::new(e);
            if has_supply {
                supply.set(key.clone(), fields!(e, "scaled_amount" => 10 * UNIT));
            }
            (supply, Map::<HubAssetKey, Val>::new(e)).into_val(e)
        }
        "get_sync_data" => {
            let params = fields!(e, "asset_decimals" => 7u32, "max_utilization" => RAY/2);
            let state = fields!(e, "supplied" => 20 * UNIT, "borrowed" => 8 * UNIT, "cash" => live_cash.get());
            fields!(e, "params" => params, "state" => state).into_val(e)
        }
        "get_bulk_indexes" => vec![
            e,
            MarketIndexRaw {
                borrow_index: RAY,
                supply_index: RAY,
            },
        ]
        .into_val(e),
        "withdraw" => {
            calls.set(calls.get() + 1);
            let request = Vec::<(HubAssetKey, i128)>::from_val(e, &args[2]);
            let (_, amount) = request.get_unchecked(0);
            TokenClient::new(e, &asset).transfer(
                &e.current_contract_address(),
                Address::from_val(e, &args[0]),
                &amount,
            );
            request.into_val(e)
        }
        "account_exists" => true.into_val(e),
        _ => panic!("unexpected controller method"),
    });
    s.controller = controller.clone();
    s.pool = controller.clone();
    s.accounts.set(1, 1);
    s.markets.push_back(Market {
        id: market,
        provider: Provider::Xoxno,
        cap: 100,
        cap_bps: 10_000,
    });
    fund(&e, &s, &controller, 100);
    e.as_contract(&id, || {
        let mut book = holdings(&e, &s);
        // Twenty supplied less sixteen locked and one rounding unit.
        assert_eq!(book.positions[0].as_ref().unwrap().withdrawable_assets, 3);
        // An earlier market on the same hub may have consumed this liquidity.
        available.set(cash);
        let mut keys = HubsToRefresh::new(&e);
        let filled = withdraw_from_queue(&e, &mut s, needed, Some((&mut keys, &mut book)));
        (filled, withdrawals.get(), keys.len())
    })
}

#[test]
fn shared_hubs_recheck_cash_and_refresh_only_unfilled_exits() {
    assert_eq!(first_pass(0, 2, true), (false, 0, 1));
    assert_eq!(first_pass(1, 2, true), (false, 1, 1));
    assert_eq!(first_pass(2, 2, true), (true, 1, 0));
}

#[test]
#[should_panic(expected = "Error(Contract, #920)")]
fn tracked_account_requires_supply() {
    first_pass(1, 2, false);
}
