//! KLend cash supply only. The vault owns transferable cTokens directly.
//! No obligation, collateral, oracle or composer operation is authorized.
use super::{
    field, idle,
    receipts::{self, Rate},
    require_pinned, Fields,
};
use crate::{
    accounting::math::scale, guards::require_accepted, types::Position, KlendReserve, State,
};
use common::{
    constants::{BPS, RAY},
    math::RatioRounding::Floor,
    token::authorize_transfer_as_current,
};
use soroban_sdk::{
    auth::{ContractContext, InvokerContractAuthEntry, SubContractInvocation},
    contractclient, contracttype, symbol_short,
    token::TokenClient,
    vec, Address, Env, IntoVal, Vec,
};

#[contracttype]
pub(crate) struct Exchange {
    collateral_supply: u64,
    ctoken: Address,
    liquidity_mint: Address,
    total_liquidity_sf: u128,
}

#[contractclient(name = "Client")]
#[allow(dead_code)]
trait Lending {
    fn market(e: Env, market: u32) -> Fields;
    fn reserve(e: Env, market: u32, reserve: u32) -> Fields;
    fn reserve_exchange(e: Env, market: u32, reserve: u32) -> Exchange;
    fn refresh_reserve_no_price(e: Env, market: u32, reserve: u32);
    fn deposit_reserve_liquidity(
        e: Env,
        market: u32,
        signer: Address,
        reserve: u32,
        amount: u64,
    ) -> (u64, u64);
    fn redeem_reserve_collateral(
        e: Env,
        market: u32,
        signer: Address,
        reserve: u32,
        shares: u64,
    ) -> u64;
}

#[contractclient(name = "ReceiptClient")]
#[allow(dead_code)]
trait Receipt {
    fn admin(e: Env) -> Address;
}

pub(super) fn validate(e: &Env, s: &State, p: &KlendReserve) {
    require_accepted(
        e,
        p.ctoken != s.asset && p.ctoken != e.current_contract_address(),
    );
    let held = balance(e, p);
    require_accepted(e, ReceiptClient::new(e, &p.ctoken).admin() == p.pool);
    exchange(e, s, p, held);
}

pub(super) fn balance(e: &Env, p: &KlendReserve) -> i128 {
    receipts::balance(e, &p.ctoken, &p.ctoken_hash)
}

// Both getters return stored values. Accrue first, including on NAV reads.
// The denominator includes KLend's seed liquidity, absent from token.total_supply.
fn exchange(e: &Env, s: &State, p: &KlendReserve, held: i128) -> Exchange {
    require_pinned(e, &p.pool, &p.pool_hash);
    let c = Client::new(e, &p.pool);
    c.refresh_reserve_no_price(&p.market, &p.reserve);
    let x = c.reserve_exchange(&p.market, &p.reserve);
    require_accepted(
        e,
        x.ctoken == p.ctoken
            && x.liquidity_mint == s.asset
            && x.collateral_supply > 0
            && held <= i128::from(x.collateral_supply),
    );
    x
}

impl Exchange {
    fn rate(&self) -> Rate {
        Rate {
            assets_sf: i128::try_from(self.total_liquidity_sf).unwrap(),
            issued: i128::from(self.collateral_supply),
        }
    }
}

fn withdrawal_room(e: &Env, config: &Fields, available: i128) -> i128 {
    let cap: Fields = field(config, "deposit_withdrawal_cap");
    let window = field::<u64>(&cap, "config_interval_length_seconds");
    if window == 0 {
        return available;
    }
    let elapsed = e
        .ledger()
        .timestamp()
        .saturating_sub(field(&cap, "last_interval_start_ts"));
    let used = if elapsed >= window {
        0
    } else {
        field::<i64>(&cap, "current_total")
    };
    let remaining = i128::from(field::<i64>(&cap, "config_capacity")) - i128::from(used);
    available.min(remaining.max(0))
}

pub(super) fn position(e: &Env, s: &State, p: &KlendReserve) -> Option<Position> {
    let held = balance(e, p);
    (held != 0).then(|| quote(e, s, p, held))
}

pub(super) fn quote(e: &Env, s: &State, p: &KlendReserve, held: i128) -> Position {
    let rate = exchange(e, s, p, held).rate();
    let c = Client::new(e, &p.pool);
    let reserve = c.reserve(&p.market, &p.reserve);
    let config: Fields = field(&reserve, "config");
    let available = i128::from(field::<u64>(&reserve, "available"));
    let cash = TokenClient::new(e, &s.asset).balance(&p.pool);
    let assets = rate.assets(e, held);
    let limit = withdrawal_room(e, &config, cash.min(available));
    let withdrawable_assets = if field::<bool>(&config, "emergency_mode")
        || field::<bool>(&c.market(&p.market), "emergency_mode")
    {
        0
    } else {
        rate.withdrawable_assets(e, assets, limit)
    };
    Position {
        assets,
        withdrawable_assets,
        backed: cash >= available && rate.assets_sf > 0,
        redemption: super::Redemption::Klend(rate),
    }
}

pub(super) fn supply(e: &Env, s: &State, p: &KlendReserve, amount: i128) {
    let held = balance(e, p);
    // Include empty destinations in the backing check on first supply.
    let position = quote(e, s, p, held);
    require_accepted(e, position.backed);
    let super::Redemption::Klend(rate) = position.redemption else {
        unreachable!()
    };
    let shares = rate.shares(e, Floor, amount);
    require_accepted(e, shares > 0 && u64::try_from(amount).is_ok());
    let vault = e.current_contract_address();
    let before = idle(e, s);
    authorize_transfer_as_current(e, &s.asset, &vault, &p.pool, amount);
    let client = Client::new(e, &p.pool);
    let result =
        client.try_deposit_reserve_liquidity(&p.market, &vault, &p.reserve, &(amount as u64));
    require_accepted(
        e,
        matches!(result, Ok(Ok((paid, minted)))
            if i128::from(paid) == amount && i128::from(minted) == shares)
            && before - idle(e, s) == amount
            && balance(e, p) - held == shares,
    );
}

pub(super) fn try_withdraw(e: &Env, s: &State, p: &KlendReserve, amount: i128, rate: Rate) -> bool {
    let held = balance(e, p);
    if held == 0 {
        return false;
    }
    require_pinned(e, &p.pool, &p.pool_hash);
    let withdrawal = rate.withdrawal(e, s, held, amount);
    let shares = withdrawal.shares;
    let vault = e.current_contract_address();
    // Authorize only the exact receipt burn nested in this redemption.
    let burn = InvokerContractAuthEntry::Contract(SubContractInvocation {
        context: ContractContext {
            contract: p.ctoken.clone(),
            fn_name: symbol_short!("burn"),
            args: (vault.clone(), shares).into_val(e),
        },
        sub_invocations: Vec::new(e),
    });
    e.authorize_as_current_contract(vec![e, burn]);
    let client = Client::new(e, &p.pool);
    let Ok(result) =
        client.try_redeem_reserve_collateral(&p.market, &vault, &p.reserve, &(shares as u64))
    else {
        return false;
    };
    withdrawal.verify(e, s, result.ok(), || balance(e, p));
    true
}

// Interest only. As with Blend, exclude promotional rewards.
pub(super) fn apr(e: &Env, p: &KlendReserve) -> i128 {
    let c = Client::new(e, &p.pool);
    let reserve = c.reserve(&p.market, &p.reserve);
    let debt = field::<u128>(&reserve, "borrowed_sf");
    if debt == 0 {
        return 0;
    }
    let total = c.reserve_exchange(&p.market, &p.reserve).total_liquidity_sf;
    let config: Fields = field(&reserve, "config");
    require_accepted(e, total > 0);
    let util = scale(
        e,
        Floor,
        i128::try_from(debt.min(total)).unwrap(),
        RAY,
        i128::try_from(total).unwrap(),
    );
    let curve: Vec<Fields> = field(&config, "borrow_rate_curve");
    let mut previous = (0, 0);
    for point in curve.iter() {
        let x = i128::from(field::<u32>(&point, "utilization_rate_bps")) * (RAY / BPS);
        let y = i128::from(field::<u32>(&point, "borrow_rate_bps")) * (RAY / BPS);
        if util <= x && x > previous.0 {
            let rate =
                previous.1 + scale(e, Floor, y - previous.1, util - previous.0, x - previous.0);
            let take = i128::from(field::<u32>(&config, "protocol_take_rate_pct"));
            return scale(e, Floor, scale(e, Floor, rate, util, RAY), 100 - take, 100);
        }
        previous = (x, y);
    }
    soroban_sdk::panic_with_error!(e, crate::VaultError::MarketRejected)
}

#[cfg(test)]
mod tests;
