//! Native Blend V2 pool ABI. A compatible fork needs separate approval of its
//! executable and reserve semantics. The vault owns only non-collateral bTokens.
use super::{field, idle, require_pinned, Fields};
use crate::{accounting::math::scale, guards::require_accepted, types::Position, BlendPool, State};
use common::constants::RAY;
use common::math::RatioRounding::{Ceil, Floor};
use common::token::authorize_transfer_as_current;
use soroban_sdk::{contractclient, contracttype, token::TokenClient, vec, Address, Env, Map, Vec};

const RATE: i128 = 1_000_000_000_000;
const ONE: i128 = 10_000_000;

#[contracttype]
#[derive(Clone)]
struct Request {
    address: Address,
    amount: i128,
    request_type: u32,
}

#[contracttype]
struct Positions {
    supply: Map<u32, i128>,
    collateral: Map<u32, i128>,
    liabilities: Map<u32, i128>,
}

#[contractclient(name = "Client")]
#[allow(dead_code)]
trait Pool {
    fn get_positions(e: Env, address: Address) -> Positions;
    fn get_reserve(e: Env, asset: Address) -> Fields;
    fn get_config(e: Env) -> Fields;
    fn submit(
        e: Env,
        from: Address,
        spender: Address,
        to: Address,
        requests: Vec<Request>,
    ) -> Positions;
}

/// Only these values travel from the valuation pass to settlement.
pub(crate) struct Holding {
    pub(super) shares: i128,
    assets: i128,
    index: u32,
}

pub(super) struct Balance {
    pub holding: Holding,
    data: Fields,
    config: Fields,
}

fn shares(e: &Env, p: Positions, index: u32) -> i128 {
    let b = p.supply.get(index).unwrap_or(0);
    require_accepted(
        e,
        p.collateral.is_empty()
            && p.liabilities.is_empty()
            && b >= 0
            && p.supply.len() == u32::from(b > 0),
    );
    b
}

// Listing and live valuation use the same checks. Every position must be
// non-collateral supply in the configured reserve, with no liabilities.
pub(super) fn read(e: &Env, s: &State, p: &BlendPool) -> Balance {
    require_pinned(e, &p.address, &p.wasm_hash);
    let client = Client::new(e, &p.address);
    let r = client.get_reserve(&s.asset);
    let config = field(&r, "config");
    let data = field(&r, "data");
    let index = field(&config, "index");
    let positions = client.get_positions(&e.current_contract_address());
    let shares = shares(e, positions, index);
    let rate = field(&data, "b_rate");
    require_accepted(e, field::<Address>(&r, "asset") == s.asset && rate > 0);
    let assets = scale(e, Floor, shares, rate, RATE);
    Balance {
        holding: Holding {
            shares,
            assets,
            index,
        },
        data,
        config,
    }
}

pub(super) fn position(e: &Env, s: &State, p: &BlendPool) -> Option<Position> {
    let b = read(e, s, p);
    if b.holding.shares == 0 {
        return None;
    }
    let cash = TokenClient::new(e, &s.asset).balance(&p.address);
    let (claims, debt) = b.totals(e);
    // Blend rejects ceil(debt / claims) >= 100% in seven-decimal units.
    // Reserve enough whole bTokens before converting the burnable rest to cash.
    let rate = field(&b.data, "b_rate");
    let required = scale(e, Ceil, debt, ONE, ONE - 1);
    let locked = scale(e, Ceil, required, RATE, rate);
    let free = (field::<i128>(&b.data, "b_supply") - locked).max(0);
    let withdrawable_assets = cash.min(scale(e, Floor, free, rate, RATE));
    Some(Position {
        assets: b.holding.assets,
        redemption: super::Redemption::Blend(b.holding),
        withdrawable_assets,
        backed: claims - debt <= cash,
    })
}

impl Balance {
    fn totals(&self, e: &Env) -> (i128, i128) {
        let d = &self.data;
        (
            scale(e, Floor, field(d, "b_supply"), field(d, "b_rate"), RATE),
            scale(e, Ceil, field(d, "d_supply"), field(d, "d_rate"), RATE),
        )
    }
}

pub(super) fn supply(e: &Env, s: &State, p: &BlendPool, amount: i128) {
    let balance = read(e, s, p);
    let (claims, debt) = balance.totals(e);
    require_accepted(
        e,
        claims - debt <= TokenClient::new(e, &s.asset).balance(&p.address),
    );
    let before = balance.holding;
    require_accepted(e, submit(e, s, p, amount, before, Direction::Supply));
}

pub(super) fn try_withdraw(
    e: &Env,
    s: &State,
    p: &BlendPool,
    amount: i128,
    before: Holding,
) -> bool {
    require_pinned(e, &p.address, &p.wasm_hash);
    submit(e, s, p, amount, before, Direction::Withdraw)
}

// Blend's non-collateral request codes.
enum Direction {
    Supply = 0,
    Withdraw = 1,
}

fn submit(
    e: &Env,
    s: &State,
    p: &BlendPool,
    amount: i128,
    before: Holding,
    direction: Direction,
) -> bool {
    let supply = matches!(direction, Direction::Supply);
    let vault = e.current_contract_address();
    let cash = idle(e, s);
    let full = !supply && amount >= before.assets;
    if supply {
        authorize_transfer_as_current(e, &s.asset, &vault, &p.address, amount);
    } else if before.shares == 0 {
        return false;
    }
    // One unit above the floor forces a full burn without scaling i128::MAX.
    let request = Request {
        address: s.asset.clone(),
        amount: if full { before.assets + 1 } else { amount },
        request_type: direction as u32,
    };
    let Ok(result) =
        Client::new(e, &p.address).try_submit(&vault, &vault, &vault, &vec![e, request])
    else {
        return false;
    };
    let remaining = shares(e, result.unwrap(), before.index);
    let delta = idle(e, s) - cash;
    require_accepted(
        e,
        if supply {
            remaining > before.shares && delta == -amount
        } else if full {
            remaining == 0 && delta == before.assets
        } else {
            remaining < before.shares && delta == amount
        },
    );
    true
}

/// Project the instantaneous supply rate, excluding token incentives.
pub(super) fn apr(e: &Env, s: &State, p: &BlendPool) -> i128 {
    let b = read(e, s, p);
    let (claims, debt) = b.totals(e);
    if claims == 0 || debt == 0 {
        return 0;
    }
    let util = scale(e, Ceil, debt, ONE, claims).min(ONE);
    let param = |k| i128::from(field::<u32>(&b.config, k));
    let target = param("util");
    let kink = 9_500_000;
    require_accepted(e, (1..kink).contains(&target));
    let segment =
        |name, used, width| scale(e, Ceil, param(name), scale(e, Ceil, used, ONE, width), ONE);
    let mut base = param("r_base") + segment("r_one", util.min(target), target);
    if util > target {
        base += segment("r_two", util.min(kink) - target, kink - target);
    }
    let mut rate = scale(e, Ceil, base, field(&b.data, "ir_mod"), ONE);
    if util > kink {
        rate += segment("r_three", util - kink, ONE - kink);
    }
    let cut = field::<u32>(&Client::new(e, &p.address).get_config(), "bstop_rate");
    scale(
        e,
        Floor,
        rate * (RAY / ONE),
        util * (ONE - i128::from(cut)),
        ONE * ONE,
    )
}

#[cfg(test)]
#[path = "../../tests/blend_positions.rs"]
mod tests;
