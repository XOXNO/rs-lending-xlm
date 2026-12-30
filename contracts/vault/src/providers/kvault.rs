//! Single-reserve KVault. Bind the entire route and reject fee or strategy
//! changes that would invalidate the asset/share conversion below.
use super::{
    field, idle, klend,
    receipts::{self, Rate, Q60},
    require_pinned, Fields,
};
use crate::{
    accounting::math::scale, guards::require_accepted, types::Position, KvaultRoute, State,
};
use common::{math::RatioRounding::Floor, token::authorize_transfer_as_current};
use soroban_sdk::{contractclient, token::TokenClient, Address, Env, Vec};

#[contractclient(name = "Client")]
#[allow(dead_code)]
trait Vault {
    fn global_config(e: Env) -> Fields;
    fn vault(e: Env, id: u32) -> Fields;
    fn holdings(e: Env, vault: u32) -> Fields;
    fn deposit(
        e: Env,
        vault: u32,
        user: Address,
        max_amount: u64,
        min_shares_out: u64,
    ) -> (u64, u64);
    fn withdraw(e: Env, vault: u32, user: Address, shares: u64, market: u32, reserve: u32) -> u64;
    fn withdraw_from_available(e: Env, vault: u32, user: Address, shares: u64) -> u64;
}

pub(crate) struct KvaultSnapshot {
    rate: Rate,
    available: i128,
    withdrawable_assets: i128,
    backed: bool,
}

pub(super) fn validate(e: &Env, s: &State, p: &KvaultRoute) {
    require_accepted(
        e,
        p.shares != s.asset
            && p.shares != e.current_contract_address()
            && p.shares != p.underlying.ctoken,
    );
    klend::validate(e, s, &p.underlying);
    read(e, s, p, balance(e, p));
}

pub(super) fn balance(e: &Env, p: &KvaultRoute) -> i128 {
    receipts::balance(e, &p.shares, &p.shares_hash)
}

// Mutable terms are checked on each valuation, even for an approved executable.
fn check_terms(e: &Env, s: &State, p: &KvaultRoute, global: &Fields, v: &Fields) {
    let zero = |map: &Fields, key| field::<u64>(map, key) == 0;
    require_accepted(
        e,
        field::<Address>(global, "pool") == p.underlying.pool
            && field::<Address>(v, "token") == s.asset
            && field::<Address>(v, "shares") == p.shares
            && zero(global, "withdrawal_penalty_bps")
            && zero(global, "withdrawal_penalty_lamports")
            && zero(v, "withdrawal_penalty_bps")
            && zero(v, "withdrawal_penalty_lamports")
            && zero(v, "performance_fee_bps")
            && zero(v, "management_fee_bps")
            && zero(v, "crank_fund_fee_per_reserve")
            && zero(v, "min_withdraw_amount")
            && zero(v, "reward_per_second"),
    );
}

fn read(e: &Env, s: &State, p: &KvaultRoute, held: i128) -> KvaultSnapshot {
    require_pinned(e, &p.address, &p.wasm_hash);
    let c = Client::new(e, &p.address);
    let global = c.global_config();
    let v = c.vault(&p.vault);
    let r = &p.underlying;
    check_terms(e, s, p, &global, &v);
    let issued = i128::from(field::<u64>(&v, "shares_issued"));
    let slots: Vec<Option<Fields>> = field(&v, "allocations");
    let mut routes = slots.iter().flatten();
    let slot = routes
        .next()
        .unwrap_or_else(|| soroban_sdk::panic_with_error!(e, crate::VaultError::MarketRejected));
    require_accepted(
        e,
        issued > 0
            && issued >= held
            && routes.next().is_none()
            && field::<u32>(&slot, "market") == r.market
            && field::<u32>(&slot, "reserve") == r.reserve
            && field::<Address>(&slot, "ctoken") == r.ctoken,
    );
    let ctokens = i128::from(field::<u64>(&slot, "ctoken_allocation"));
    require_pinned(e, &r.ctoken, &r.ctoken_hash);
    require_accepted(
        e,
        TokenClient::new(e, &r.ctoken).balance(&p.address) >= ctokens,
    );
    let invested = klend::quote(e, s, r, ctokens);
    let h = c.holdings(&p.vault);
    let available = i128::from(field::<u64>(&h, "available"));
    let assets_sf = i128::try_from(field::<u128>(&h, "aum_sf"))
        .unwrap_or_else(|_| soroban_sdk::panic_with_error!(e, crate::VaultError::MarketRejected));
    require_accepted(
        e,
        field::<u128>(&h, "pending_fees_sf") == 0
            && assets_sf > 0
            && assets_sf / Q60 == available + invested.assets
            && TokenClient::new(e, &s.asset).balance(&p.address) >= available,
    );
    KvaultSnapshot {
        rate: Rate { assets_sf, issued },
        available,
        withdrawable_assets: invested.withdrawable_assets,
        backed: invested.backed,
    }
}

pub(super) fn position(e: &Env, s: &State, p: &KvaultRoute) -> Option<Position> {
    let held = balance(e, p);
    if held == 0 {
        return None;
    }
    let book = read(e, s, p, held);
    let assets = book.rate.assets(e, held);
    let withdrawable_assets =
        book.rate
            .withdrawable_assets(e, assets, book.available + book.withdrawable_assets);
    Some(Position {
        assets,
        withdrawable_assets,
        backed: book.backed,
        redemption: super::Redemption::Kvault(book),
    })
}

pub(super) fn supply(e: &Env, s: &State, p: &KvaultRoute, amount: i128) {
    let held = balance(e, p);
    let book = read(e, s, p, held);
    require_accepted(e, book.backed);
    let min = book.rate.shares(e, Floor, amount);
    require_accepted(
        e,
        min > 0 && u64::try_from(min).is_ok() && u64::try_from(amount).is_ok(),
    );
    let vault = e.current_contract_address();
    let cash = idle(e, s);
    authorize_transfer_as_current(e, &s.asset, &vault, &p.address, amount);
    let result =
        Client::new(e, &p.address).try_deposit(&p.vault, &vault, &(amount as u64), &(min as u64));
    let delta = balance(e, p) - held;
    require_accepted(
        e,
        matches!(result, Ok(Ok((paid, minted)))
            if i128::from(paid) == amount && i128::from(minted) == delta)
            && delta >= min
            && cash - idle(e, s) == amount,
    );
}

pub(super) fn try_withdraw(
    e: &Env,
    s: &State,
    p: &KvaultRoute,
    amount: i128,
    book: KvaultSnapshot,
) -> bool {
    let held = balance(e, p);
    if held == 0 {
        return false;
    }
    require_pinned(e, &p.address, &p.wasm_hash);
    let reserve = &p.underlying;
    require_pinned(e, &reserve.pool, &reserve.pool_hash);
    require_pinned(e, &reserve.ctoken, &reserve.ctoken_hash);
    let withdrawal = book.rate.withdrawal(e, s, held, amount);
    let burn = withdrawal.shares;
    let vault = e.current_contract_address();
    let shares = TokenClient::new(e, &p.shares);
    // KVault pulls shares with transfer_from. Scope approval to this ledger
    // and revoke any remainder even on a caught provider rejection.
    shares.approve(&vault, &p.address, &burn, &e.ledger().sequence());
    let c = Client::new(e, &p.address);
    let burn = burn as u64;
    let result = if withdrawal.payout <= book.available {
        c.try_withdraw_from_available(&p.vault, &vault, &burn)
    } else {
        c.try_withdraw(&p.vault, &vault, &burn, &reserve.market, &reserve.reserve)
    };
    shares.approve(&vault, &p.address, &0, &0);
    let Ok(result) = result else {
        return false;
    };
    withdrawal.verify(e, s, result.ok(), || balance(e, p));
    true
}

pub(super) fn apr(e: &Env, p: &KvaultRoute) -> i128 {
    let h = Client::new(e, &p.address).holdings(&p.vault);
    scale(
        e,
        Floor,
        klend::apr(e, &p.underlying),
        i128::try_from(field::<u128>(&h, "invested_sf")).unwrap(),
        i128::try_from(field::<u128>(&h, "aum_sf")).unwrap_or_else(|_| {
            soroban_sdk::panic_with_error!(e, crate::VaultError::MarketRejected)
        }),
    )
}
