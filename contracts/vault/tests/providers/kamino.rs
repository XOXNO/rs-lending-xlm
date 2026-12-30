use super::*;
use crate::providers::{klend, kvault, receipts::Q60};
use crate::{KlendReserve, KvaultRoute};
use common::constants::RAY;

const UNIT: u128 = Q60 as u128;

// Both providers normally issue one receipt per two assets. The vault starts
// with two receipts so each deposit must be checked against the balance change.
#[derive(Clone, Copy, PartialEq)]
enum Case {
    Normal,
    WrongMint,
    ReceiptAsset,
    ReceiptShares,
    ZeroSupply,
    ExcessHeld,
    CashShort,
    ZeroLiquidity,
    ZeroShares,
    Duplicate,
    WrongMarket,
    EmptyBook,
    BadTotal,
    ShortMint,
    WrongReport,
    NoDebit,
}

fn receipt(e: &Env, owner: Address, held: Rc<Cell<i128>>) -> Address {
    register(e, move |method, e, _| match method {
        "admin" => owner.into_val(e),
        "balance" => held.get().into_val(e),
        _ => panic!("unexpected receipt method"),
    })
}

fn route(e: &Env, s: &State, case: Case) -> KvaultRoute {
    use Case::*;
    let asset = s.asset.clone();
    let held = Rc::new(Cell::new(match case {
        ExcessHeld => 101,
        ZeroSupply => 0,
        _ => 2,
    }));
    let direct = held.clone();
    let pool = register(e, move |method, e, args| {
        let pool = e.current_contract_address();
        match method {
            "refresh_reserve_no_price" => ().into_val(e),
            "market" => fields!(e, "emergency_mode" => false).into_val(e),
            "reserve_exchange" => {
                let ctoken: Address = e.storage().instance().get(&0u32).unwrap();
                fields!(e,
                    "ctoken" => &ctoken,
                    "liquidity_mint" => match case { WrongMint => &pool, ReceiptAsset => &ctoken, _ => &asset },
                    "collateral_supply" => if case == ZeroSupply { 0u64 } else { 100 },
                    "total_liquidity_sf" => if case == ZeroLiquidity { 0 } else { 200 * UNIT }
                ).into_val(e)
            }
            "reserve" => {
                let cap = fields!(e, "config_interval_length_seconds" => 0u64);
                let point =
                    fields!(e, "utilization_rate_bps" => 10_000u32, "borrow_rate_bps" => 2_000u32);
                let config = fields!(e, "deposit_withdrawal_cap" => cap, "emergency_mode" => false,
                    "borrow_rate_curve" => vec![e, point], "protocol_take_rate_pct" => 0u32);
                fields!(e, "config" => config, "available" => 100u64, "borrowed_sf" => 100 * UNIT)
                    .into_val(e)
            }
            "deposit_reserve_liquidity" => {
                let paid = u64::from_val(e, &args[3]);
                deposit(e, &asset, &args[1], paid, paid / 2, &direct, case)
            }
            _ => panic!("unexpected lending method"),
        }
    });
    let ctoken = receipt(e, pool.clone(), held.clone());
    e.as_contract(&pool, || e.storage().instance().set(&0u32, &ctoken));
    fund(e, s, &pool, if case == CashShort { 99 } else { 100 });
    let underlying = KlendReserve {
        pool: pool.clone(),
        pool_hash: pin(&pool),
        market: 5,
        reserve: 0,
        ctoken: ctoken.clone(),
        ctoken_hash: pin(&ctoken),
    };

    let asset = s.asset.clone();
    let nested = Rc::new(Cell::new(if case == ZeroShares { 0i128 } else { 2 }));
    let minted_shares = nested.clone();
    let wrapper = register(e, move |method, e, args| {
        let zero = case == EmptyBook;
        match method {
            "global_config" => fields!(e, "pool" => &pool, "withdrawal_penalty_bps" => 0u64,
                "withdrawal_penalty_lamports" => 0u64)
            .into_val(e),
            "vault" => {
                let shares: Address = e.storage().instance().get(&0u32).unwrap();
                let slot = fields!(e, "market" => if case == WrongMarket { 6u32 } else { 5 },
                    "reserve" => 0u32, "ctoken" => &ctoken,
                    "ctoken_allocation" => if zero { 0u64 } else { 2 });
                let slots = vec![e, Some(slot.clone()), (case == Duplicate).then_some(slot)];
                fields!(e, "token" => &asset, "shares" => shares,
                    "withdrawal_penalty_bps" => 0u64, "withdrawal_penalty_lamports" => 0u64,
                    "performance_fee_bps" => 0u64, "management_fee_bps" => 0u64,
                    "crank_fund_fee_per_reserve" => 0u64, "min_withdraw_amount" => 0u64,
                    "reward_per_second" => 0u64, "allocations" => slots,
                    "shares_issued" => if case == ZeroShares { 0u64 } else { 4 })
                .into_val(e)
            }
            "holdings" => fields!(e, "available" => if zero { 0u64 } else { 4 },
                "invested_sf" => 4 * UNIT, "pending_fees_sf" => 0u128,
                "aum_sf" => match case { EmptyBook => 0, BadTotal => 9 * UNIT, _ => 8 * UNIT })
            .into_val(e),
            "deposit" => deposit(
                e,
                &asset,
                &args[1],
                u64::from_val(e, &args[2]),
                u64::from_val(e, &args[3]),
                &minted_shares,
                case,
            ),
            _ => panic!("unexpected wrapper method"),
        }
    });
    let shares = if case == ReceiptShares {
        underlying.ctoken.clone()
    } else {
        receipt(e, wrapper.clone(), nested)
    };
    e.as_contract(&wrapper, || e.storage().instance().set(&0u32, &shares));
    fund(e, s, &wrapper, 4);
    KvaultRoute {
        address: wrapper.clone(),
        wasm_hash: pin(&wrapper),
        vault: 0,
        shares: shares.clone(),
        shares_hash: pin(&shares),
        underlying,
    }
}

fn deposit(
    e: &Env,
    asset: &Address,
    user: &Val,
    paid: u64,
    min: u64,
    held: &Cell<i128>,
    case: Case,
) -> Val {
    if case != Case::NoDebit {
        TokenClient::new(e, asset).transfer(
            &Address::from_val(e, user),
            e.current_contract_address(),
            &i128::from(paid),
        );
    }
    let minted = if case == Case::ShortMint {
        min - 1
    } else {
        min
    };
    held.set(held.get() + i128::from(minted));
    (
        paid,
        if case == Case::WrongReport {
            minted + 1
        } else {
            minted
        },
    )
        .into_val(e)
}

fn check(case: Case, run: impl FnOnce(&Env, &mut State, &mut KvaultRoute)) {
    let (e, id, mut s) = fixture();
    let mut p = route(&e, &s, case);
    fund(&e, &s, &id, 20);
    e.as_contract(&id, || run(&e, &mut s, &mut p));
}

fn validate(case: Case) {
    check(case, |e, s, p| kvault::validate(e, s, p));
}

fn supply(case: Case, nested: bool, amount: i128) {
    check(case, |e, s, p| {
        if nested {
            kvault::supply(e, s, p, amount);
        } else {
            klend::supply(e, s, &p.underlying, amount);
        }
    });
}

#[test]
fn nested_yield_only_counts_the_invested_half() {
    check(Case::Normal, |e, s, p| {
        kvault::validate(e, s, p);
        // 50% utilization at a 10% borrow rate, half the vault invested.
        assert_eq!(klend::apr(e, &p.underlying), RAY / 20);
        assert_eq!(kvault::apr(e, p), RAY / 40);
    });
}

#[test]
fn reserve_backing_requires_both_cash_and_positive_liquidity() {
    for case in [Case::Normal, Case::CashShort, Case::ZeroLiquidity] {
        check(case, |e, s, p| {
            let quote = klend::quote(e, s, &p.underlying, 2);
            assert_eq!(quote.backed, case == Case::Normal);
        });
    }
}

#[test]
fn deposits_add_to_preexisting_receipts() {
    supply(Case::Normal, false, 8);
    supply(Case::Normal, true, 8);
}

rejected!(reserve_must_use_the_vault_asset, validate(Case::WrongMint));
rejected!(
    reserve_requires_positive_issuance,
    check(Case::ZeroSupply, |e, s, p| klend::validate(
        e,
        s,
        &p.underlying
    ))
);
rejected!(balance_cannot_exceed_issuance, validate(Case::ExcessHeld));
rejected!(
    wrapper_requires_positive_issuance,
    validate(Case::ZeroShares)
);
rejected!(wrapper_requires_one_slot, validate(Case::Duplicate));
rejected!(
    wrapper_must_use_the_configured_market,
    validate(Case::WrongMarket)
);
rejected!(wrapper_requires_positive_assets, validate(Case::EmptyBook));
rejected!(wrapper_assets_must_reconcile, validate(Case::BadTotal));
rejected!(
    direct_deposit_requires_a_whole_receipt,
    supply(Case::Normal, false, 1)
);
rejected!(
    nested_deposit_requires_a_whole_share,
    supply(Case::Normal, true, 1)
);
rejected!(
    direct_deposit_checks_the_report,
    supply(Case::WrongReport, false, 8)
);
rejected!(direct_deposit_checks_cash, supply(Case::NoDebit, false, 8));
rejected!(
    nested_deposit_checks_the_report,
    supply(Case::WrongReport, true, 8)
);
rejected!(nested_deposit_checks_cash, supply(Case::NoDebit, true, 8));
rejected!(
    nested_deposit_enforces_the_quote,
    supply(Case::ShortMint, true, 8)
);
rejected!(
    wrapper_shares_cannot_be_the_reserve_receipt,
    validate(Case::ReceiptShares)
);
rejected!(
    receipt_cannot_be_the_asset,
    check(Case::ReceiptAsset, |e, s, p| {
        s.asset = p.underlying.ctoken.clone();
        klend::validate(e, s, &p.underlying);
    })
);
rejected!(
    direct_supply_needs_backing,
    supply(Case::CashShort, false, 8)
);
rejected!(
    nested_supply_needs_backing,
    supply(Case::CashShort, true, 8)
);

rejected!(
    zero_liquidity_is_a_provider_error_on_apr,
    check(Case::ZeroLiquidity, |e, _, p| {
        klend::apr(e, &p.underlying);
    })
);

#[test]
fn an_impaired_holding_blocks_new_supply_even_to_a_different_market() {
    use crate::{Allocation, Market, Provider, VaultError, XoxnoVaultClient};
    use vault_interface::MarketId;
    let (e, id, mut state) = fixture();
    let impaired = route(&e, &state, Case::CashShort);
    let other = route(&e, &state, Case::Normal);
    let target = MarketId {
        spoke_id: 0,
        hub_id: 2,
    };
    for (hub_id, p) in [(1, impaired), (2, other)] {
        state.markets.push_back(Market {
            id: MarketId {
                spoke_id: 0,
                hub_id,
            },
            provider: Provider::Klend(p.underlying),
            cap: 100,
            cap_bps: 10000,
        });
    }
    fund(&e, &state, &id, 20);
    e.as_contract(&id, || state.save(&e));
    let c = XoxnoVaultClient::new(&e, &id);
    let result = c.try_reallocate(
        &state.owner,
        &vec![
            &e,
            Allocation {
                market: target,
                delta: 8,
            },
        ],
    );
    let expected = soroban_sdk::Error::from_contract_error(VaultError::MarketNotBacked as u32);
    assert!(matches!(result,Err(Ok(err)) if err==expected));
    assert_eq!(c.get_state(), state);
    assert_eq!(TokenClient::new(&e, &state.asset).balance(&id), 20);
}
