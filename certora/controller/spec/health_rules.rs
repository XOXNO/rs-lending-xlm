use controller_interface::ControllerInterface;
use cvlr::macros::rule;
use cvlr::nondet::nondet;
use cvlr::{cvlr_assert, cvlr_assume, cvlr_satisfy};
use soroban_sdk::{Address, Env, Map, Vec, I256};

use crate::constants::WAD;
use crate::spec::fixture;
use crate::spec::health_ghost;
use crate::types::{AccountPositionRaw, DebtPositionRaw, HubAssetKey};
use common::math::fp::{Bps, Ray, Wad};

/// A book of known size whose risk tuple matches the listing, for the two
/// rules that compare a *valuation* across a supply.
///
/// `merge_supply_leg` restamps a supply position's risk tuple from the spoke
/// listing on every write. A havoced pre-book carries an
/// arbitrary `u32` threshold, so valuing it before the call and after the
/// restamp compares two different risk tuples and `post_weighted >=
/// pre_weighted` is violable for a reason that has nothing to do with the
/// property. Seeding through `fixture::seed_supply_position` writes exactly
/// the tuple `seed_market` lists (8_000 / 7_500), so the restamp is a no-op.
///
/// Excludes: any second asset, and any pre-book risk tuple other than the
/// listing's. Both branches of the supply verb stay reachable — `holds_supply
/// == false` is the new slot, `true` the top-up — and the optional debt
/// position is what makes the debt leg of the assertion non-trivial and the
/// unhealthy precondition satisfiable.
fn seed_valuation_book(e: &Env, account_id: u64, asset: &Address) {
    fixture::seed_empty_books(e, account_id);
    let holds_supply: bool = nondet();
    if holds_supply {
        let scaled: i128 = nondet();
        cvlr_assume!(scaled > 0 && scaled <= 20 * common::constants::RAY);
        fixture::seed_supply_position(e, account_id, asset, scaled);
    }
    let holds_debt: bool = nondet();
    if holds_debt {
        let scaled: i128 = nondet();
        cvlr_assume!(scaled > 0 && scaled <= 20 * common::constants::RAY);
        fixture::seed_debt_position(e, account_id, asset, scaled);
    }
}

/// A separate arithmetic oracle for the health-factor quotient. The
/// production risk body calls `Wad::div_floor_saturating`; this oracle uses
/// the host's 256-bit multiply/divide directly and saturates only at the
/// final i128 conversion. Its numerator fits signed I256 for every
/// non-negative i128 weighted collateral amount.
fn health_factor_i256_oracle(e: &Env, weighted: i128, debt: i128) -> i128 {
    let numerator = I256::from_i128(e, weighted).mul(&I256::from_i128(e, WAD));
    numerator
        .div(&I256::from_i128(e, debt))
        .to_i128()
        .unwrap_or(i128::MAX)
}

/// The real risk-totals body uses its debt-free branch, even with one
/// symbolic collateral position. No risk-totals summary is active under
/// `certora-health-rules`.
#[rule]
fn health_factor_formula_zero_debt(e: Env, asset: Address, supply_scaled: i128) {
    cvlr_assume!((0..=20 * common::constants::RAY).contains(&supply_scaled));
    let mut supplies = Map::new(&e);
    supplies.set(
        hub0(&asset),
        AccountPositionRaw {
            scaled_amount: supply_scaled,
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 100,
        },
    );
    let debts: Map<HubAssetKey, DebtPositionRaw> = Map::new(&e);
    let mut cache = crate::context::Context::new(&e);
    let totals = crate::risk::calculate_account_risk_totals(&e, &mut cache, &supplies, &debts);
    cvlr_assert!(totals.total_debt.raw() == 0);
    cvlr_assert!(totals.health_factor.raw() == i128::MAX);
}

/// Positive-debt branch of the real risk-totals body. The one-market books
/// keep valuation tractable while allowing every non-zero scaled amount up
/// to 20 RAY. Positive scaled debt, price, and borrow index must produce a
/// positive ceiled debt value; this is asserted rather than assumed.
#[rule]
fn health_factor_formula_positive_debt(
    e: Env,
    asset: Address,
    supply_scaled: i128,
    debt_scaled: i128,
) {
    cvlr_assume!((0..=20 * common::constants::RAY).contains(&supply_scaled));
    cvlr_assume!((1..=20 * common::constants::RAY).contains(&debt_scaled));
    let key = hub0(&asset);
    let mut supplies = Map::new(&e);
    supplies.set(
        key.clone(),
        AccountPositionRaw {
            scaled_amount: supply_scaled,
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 100,
        },
    );
    let mut debts = Map::new(&e);
    debts.set(
        key,
        DebtPositionRaw {
            scaled_amount: debt_scaled,
        },
    );
    let mut cache = crate::context::Context::new(&e);
    let totals = crate::risk::calculate_account_risk_totals(&e, &mut cache, &supplies, &debts);
    cvlr_assert!(totals.total_debt.raw() > 0);
    cvlr_assert!(totals.weighted_collateral.raw() >= 0);
    cvlr_assert!(
        totals.health_factor.raw()
            == health_factor_i256_oracle(
                &e,
                totals.weighted_collateral.raw(),
                totals.total_debt.raw(),
            )
    );
}

/// Reachability witness for the positive-debt formula rule. A single supply
/// and debt share each must admit a successful real risk valuation with
/// strictly positive weighted collateral and debt.
#[rule]
fn health_factor_formula_positive_debt_fixture_completes(e: Env, asset: Address) {
    let key = hub0(&asset);
    let mut supplies = Map::new(&e);
    supplies.set(
        key.clone(),
        AccountPositionRaw {
            scaled_amount: common::constants::RAY,
            liquidation_threshold: 8_000,
            liquidation_bonus: 500,
            loan_to_value: 7_500,
            liquidation_fees: 100,
        },
    );
    let mut debts = Map::new(&e);
    debts.set(
        key,
        DebtPositionRaw {
            scaled_amount: common::constants::RAY,
        },
    );
    let mut cache = crate::context::Context::new(&e);
    let totals = crate::risk::calculate_account_risk_totals(&e, &mut cache, &supplies, &debts);
    cvlr_satisfy!(totals.total_debt.raw() > 0 && totals.weighted_collateral.raw() > 0);
}

fn hub0(asset: &Address) -> HubAssetKey {
    HubAssetKey {
        hub_id: crate::spec::fixture::HUB_ID,
        asset: asset.clone(),
    }
}

fn prime_position_inputs(cache: &mut crate::context::Context, keys: &Vec<HubAssetKey>) {
    cache.load_markets(keys);
}

/// Total debt (WAD) of an arbitrary debt book, valued with `cache`'s prices
/// and borrow indexes. Mirrors production's `total_debt` leg of
/// `calculate_account_risk_totals` (ceiling-rounded per position).
fn total_borrow_wad_of(
    env: &Env,
    cache: &mut crate::context::Context,
    positions: &Map<HubAssetKey, DebtPositionRaw>,
) -> Wad {
    let keys = positions.keys();
    prime_position_inputs(cache, &keys);
    let mut total = Wad::ZERO;
    for hub_asset in keys.iter() {
        let position = positions.get(hub_asset.clone()).unwrap();
        let feed = cache.cached_price(&hub_asset.asset);
        let market_index = cache.cached_market_index(&hub_asset);
        let value = crate::risk::position_value_ceil(
            env,
            Ray::from(position.scaled_amount),
            market_index.borrow_index,
            feed.price,
        );
        total = total.checked_add(env, value);
    }
    total
}

/// Liquidation-threshold-weighted collateral (WAD) of an arbitrary supply
/// book, valued with `cache`'s prices and supply indexes. Mirrors
/// production's `weighted_collateral` leg of `calculate_account_risk_totals`
/// (floor-rounded value, floor-scaled by the position's frozen threshold).
fn weighted_collateral_wad_of(
    env: &Env,
    cache: &mut crate::context::Context,
    positions: &Map<HubAssetKey, AccountPositionRaw>,
) -> Wad {
    let keys = positions.keys();
    prime_position_inputs(cache, &keys);
    let mut weighted = Wad::ZERO;
    for hub_asset in keys.iter() {
        let position = positions.get(hub_asset.clone()).unwrap();
        let feed = cache.cached_price(&hub_asset.asset);
        let market_index = cache.cached_market_index(&hub_asset);
        let value = crate::risk::position_value_floor(
            env,
            Ray::from(position.scaled_amount),
            market_index.supply_index,
            feed.price,
        );
        weighted = weighted.checked_add(
            env,
            Bps::from(position.liquidation_threshold).apply_to_wad_floor(env, value),
        );
    }
    weighted
}

fn inline_total_borrow_wad(env: &Env, cache: &mut crate::context::Context, account_id: u64) -> Wad {
    let account = crate::storage::get_account(env, account_id);
    total_borrow_wad_of(env, cache, &account.borrow_positions)
}

fn inline_weighted_collateral_wad(
    env: &Env,
    cache: &mut crate::context::Context,
    account_id: u64,
) -> Wad {
    let account = crate::storage::get_account(env, account_id);
    weighted_collateral_wad_of(env, cache, &account.supply_positions)
}

/// The post-gate fence, shared by every `post_gate_*` rule.
///
/// Asserts that the position book the post-pool solvency gate valued is worth
/// exactly what the account's *persisted* end-of-transaction book is worth, on
/// both the debt and the weighted-collateral leg. Both snapshots are valued
/// through one `Context`, so a single frozen price/index basis applies to each
/// side and the comparison isolates the only thing a post-gate step could
/// change: the account's positions and the sides of them that get persisted.
///
/// A step after the gate of `enforce_post_pool_solvency` or `strategy_finalize`
/// that changes either compared valuation breaks an assertion. Changes hidden
/// by rounding or offset by other changes can preserve both totals. A change
/// to `loan_to_value` alone, such as a dropped LTV restamp write, is not in
/// either valuation.
///
/// The assertions are implications: the gate returns early for a debt-free
/// account, and `supply`/`repay` carry no post-pool gate at all, so those paths
/// have no observation to contradict.
fn assert_gate_observation_is_final(e: &Env, account_id: u64) {
    let observed = health_ghost::gate_observed();
    let mut cache = crate::context::Context::new(e);

    let gate_supply = health_ghost::observed_supply(e);
    let gate_debt = health_ghost::observed_debt(e);
    let gate_weighted = weighted_collateral_wad_of(e, &mut cache, &gate_supply);
    let gate_total_debt = total_borrow_wad_of(e, &mut cache, &gate_debt);

    let final_supply = crate::storage::get_supply_positions(e, account_id);
    let final_debt = crate::storage::get_debt_positions(e, account_id);
    let final_weighted = weighted_collateral_wad_of(e, &mut cache, &final_supply);
    let final_total_debt = total_borrow_wad_of(e, &mut cache, &final_debt);

    cvlr_assert!(!observed || final_total_debt.raw() == gate_total_debt.raw());
    cvlr_assert!(!observed || final_weighted.raw() == gate_weighted.raw());
}

#[rule]
fn supply_preserves_frozen_valuation_health_components(
    e: Env,
    caller: Address,
    asset: Address,
    amount: i128,
) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);
    seed_valuation_book(&e, account_id, &asset);

    let mut cache = crate::context::Context::new(&e);
    let pre_weighted = inline_weighted_collateral_wad(&e, &mut cache, account_id);
    let pre_debt = inline_total_borrow_wad(&e, &mut cache, account_id);

    crate::spec::compat::supply_single(e.clone(), caller, account_id, asset, amount);

    let post_weighted = inline_weighted_collateral_wad(&e, &mut cache, account_id);
    let post_debt = inline_total_borrow_wad(&e, &mut cache, account_id);

    cvlr_assert!(post_weighted.raw() >= pre_weighted.raw());
    cvlr_assert!(post_debt.raw() == pre_debt.raw());
}

#[rule]
fn hf_borrow_sanity(e: Env, caller: Address, asset: Address) {
    let account_id: u64 = 1;
    let amount = WAD;
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);
    crate::spec::compat::supply_single(
        e.clone(),
        caller.clone(),
        account_id,
        asset.clone(),
        amount * 4,
    );
    crate::spec::compat::borrow_single(e, caller, account_id, asset, amount);
    cvlr_satisfy!(true);
}

#[rule]
fn hf_withdraw_sanity(e: Env, caller: Address, asset: Address) {
    let account_id: u64 = 1;
    let amount = WAD;
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);
    crate::spec::compat::supply_single(
        e.clone(),
        caller.clone(),
        account_id,
        asset.clone(),
        amount * 2,
    );
    crate::spec::compat::withdraw_single(e, caller, account_id, asset, amount);
    cvlr_satisfy!(true);
}

fn scaled_supply_at(env: &Env, account_id: u64, asset: &Address) -> i128 {
    let account = crate::storage::get_account(env, account_id);
    account
        .supply_positions
        .get(hub0(asset))
        .map(|p| p.scaled_amount)
        .unwrap_or(0)
}

fn scaled_borrow_at(env: &Env, account_id: u64, asset: &Address) -> i128 {
    let account = crate::storage::get_account(env, account_id);
    account
        .borrow_positions
        .get(hub0(asset))
        .map(|p| p.scaled_amount)
        .unwrap_or(0)
}

#[rule]
fn borrow_safe_or_health_gated(e: Env, caller: Address, asset: Address, amount: i128) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);

    let pre_account = crate::storage::get_account(&e, account_id);
    cvlr_assume!(pre_account.supply_positions.len() <= 1);
    cvlr_assume!(pre_account.borrow_positions.len() <= 1);

    let reserve = cvlr_soroban::nondet_address();
    cvlr_assume!(
        reserve == asset
            || pre_account.supply_positions.contains_key(hub0(&reserve))
            || pre_account.borrow_positions.contains_key(hub0(&reserve))
    );
    let pre_coll = scaled_supply_at(&e, account_id, &reserve);
    let pre_debt = scaled_borrow_at(&e, account_id, &reserve);

    health_ghost::reset();
    crate::spec::compat::borrow_single(e.clone(), caller, account_id, asset, amount);

    let post_account = crate::storage::get_account(&e, account_id);
    let has_debt = !post_account.borrow_positions.is_empty();
    let post_coll = scaled_supply_at(&e, account_id, &reserve);
    let post_debt = scaled_borrow_at(&e, account_id, &reserve);

    cvlr_assert!(
        health_ghost::get_checked()
            || !has_debt
            || (post_coll >= pre_coll && post_debt <= pre_debt)
    );
}

#[rule]
fn withdraw_safe_or_health_gated(e: Env, caller: Address, asset: Address, amount: i128) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);

    let pre_account = crate::storage::get_account(&e, account_id);
    cvlr_assume!(pre_account.supply_positions.len() <= 1);
    cvlr_assume!(pre_account.borrow_positions.len() <= 1);

    let reserve = cvlr_soroban::nondet_address();
    cvlr_assume!(
        reserve == asset
            || pre_account.supply_positions.contains_key(hub0(&reserve))
            || pre_account.borrow_positions.contains_key(hub0(&reserve))
    );
    let pre_coll = scaled_supply_at(&e, account_id, &reserve);
    let pre_debt = scaled_borrow_at(&e, account_id, &reserve);

    health_ghost::reset();
    crate::spec::compat::withdraw_single(e.clone(), caller, account_id, asset, amount);

    let post_account = crate::storage::get_account(&e, account_id);
    let has_debt = !post_account.borrow_positions.is_empty();
    let post_coll = scaled_supply_at(&e, account_id, &reserve);
    let post_debt = scaled_borrow_at(&e, account_id, &reserve);

    cvlr_assert!(
        health_ghost::get_checked()
            || !has_debt
            || (post_coll >= pre_coll && post_debt <= pre_debt)
    );
}

#[rule]
fn borrow_gated_sanity(e: Env, caller: Address, asset: Address) {
    let account_id: u64 = 1;
    let amount = WAD;
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);
    crate::spec::compat::supply_single(
        e.clone(),
        caller.clone(),
        account_id,
        asset.clone(),
        amount * 4,
    );
    health_ghost::reset();
    crate::spec::compat::borrow_single(e, caller, account_id, asset, amount);
    cvlr_satisfy!(health_ghost::get_checked());
}

#[rule]
fn hf_multiply_sanity(e: Env, caller: Address, collateral_token: Address, debt_token: Address) {
    let steps = cvlr_soroban::nondet_bytes1();
    let flash_amount = WAD;
    cvlr_assume!(collateral_token != debt_token);
    crate::spec::fixture::seed_market(&e, &collateral_token);
    crate::spec::fixture::seed_market(&e, &debt_token);
    crate::spec::compat::multiply_minimal(
        e,
        caller,
        crate::spec::fixture::SPOKE_ID,
        collateral_token,
        flash_amount,
        debt_token,
        1,
        steps,
    );
    cvlr_satisfy!(true);
}

#[rule]
fn unhealthy_repay_improves_frozen_valuation_components(
    e: Env,
    caller: Address,
    asset: Address,
    amount: i128,
) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);

    let pre_account = crate::storage::get_account(&e, account_id);
    cvlr_assume!(pre_account.supply_positions.len() <= 1);
    cvlr_assume!(pre_account.borrow_positions.len() <= 1);

    let mut cache = crate::context::Context::new(&e);
    let pre_weighted = inline_weighted_collateral_wad(&e, &mut cache, account_id);
    let pre_debt = inline_total_borrow_wad(&e, &mut cache, account_id);
    cvlr_assume!(pre_weighted.raw() < pre_debt.raw());

    crate::spec::compat::repay_single(e.clone(), caller, account_id, asset, amount);

    let post_weighted = inline_weighted_collateral_wad(&e, &mut cache, account_id);
    let post_debt = inline_total_borrow_wad(&e, &mut cache, account_id);

    cvlr_assert!(post_debt.raw() <= pre_debt.raw());
    cvlr_assert!(post_weighted.raw() >= pre_weighted.raw());
}

fn nondet_swap_steps() -> crate::types::StrategySwap {
    cvlr_soroban::nondet_bytes1()
}

/// Seeds a single-asset live account and bounds both position books to one
/// entry, the shape the single-asset `post_gate_*` verb rules start from.
fn seed_bounded_account(e: &Env, account_id: u64, caller: &Address, asset: &Address) {
    fixture::seed_live_account(e, account_id, caller, asset);
    fixture::assume_books_at_most_one(e, account_id);
}

#[rule]
fn post_gate_supply_totals_are_final(e: Env, caller: Address, asset: Address, amount: i128) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    seed_bounded_account(&e, account_id, &caller, &asset);

    health_ghost::reset();
    crate::spec::compat::supply_single(e.clone(), caller, account_id, asset, amount);

    assert_gate_observation_is_final(&e, account_id);
}

#[rule]
fn post_gate_withdraw_totals_are_final(e: Env, caller: Address, asset: Address, amount: i128) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    seed_bounded_account(&e, account_id, &caller, &asset);

    health_ghost::reset();
    crate::spec::compat::withdraw_single(e.clone(), caller, account_id, asset, amount);

    assert_gate_observation_is_final(&e, account_id);
}

#[rule]
fn post_gate_borrow_totals_are_final(e: Env, caller: Address, asset: Address, amount: i128) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    seed_bounded_account(&e, account_id, &caller, &asset);

    health_ghost::reset();
    crate::spec::compat::borrow_single(e.clone(), caller, account_id, asset, amount);

    assert_gate_observation_is_final(&e, account_id);
}

#[rule]
fn post_gate_repay_totals_are_final(e: Env, caller: Address, asset: Address, amount: i128) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    seed_bounded_account(&e, account_id, &caller, &asset);

    health_ghost::reset();
    crate::spec::compat::repay_single(e.clone(), caller, account_id, asset, amount);

    assert_gate_observation_is_final(&e, account_id);
}

#[rule]
fn post_gate_multiply_totals_are_final(
    e: Env,
    caller: Address,
    collateral_token: Address,
    debt_token: Address,
) {
    let steps = nondet_swap_steps();
    cvlr_assume!(collateral_token != debt_token);
    crate::spec::fixture::seed_market(&e, &collateral_token);
    crate::spec::fixture::seed_market(&e, &debt_token);
    // `multiply` opens a fresh account, whose id comes from a havoced counter
    // and whose books are then arbitrary. Pin the id and assume its books
    // empty, so the fence compares the gate's snapshot against a book this call built.
    fixture::seed_empty_books(&e, fixture::seed_next_account_id(&e, 0));

    health_ghost::reset();
    let account_id = crate::spec::compat::multiply_minimal(
        e.clone(),
        caller,
        crate::spec::fixture::SPOKE_ID,
        collateral_token,
        WAD,
        debt_token,
        1,
        steps,
    );

    assert_gate_observation_is_final(&e, account_id);
}

#[rule]
fn post_gate_repay_with_collateral_totals_are_final(
    e: Env,
    caller: Address,
    account_id: u64,
    collateral_token: Address,
    collateral_amount: i128,
    debt_token: Address,
    collateral_scaled_before: i128,
    debt_scaled_before: i128,
) {
    let steps = nondet_swap_steps();
    cvlr_assume!(collateral_amount > 0);
    cvlr_assume!(collateral_token != debt_token);
    cvlr_assume!(
        collateral_scaled_before > 0 && collateral_scaled_before <= 20 * common::constants::RAY
    );
    cvlr_assume!(debt_scaled_before > 0 && debt_scaled_before <= 20 * common::constants::RAY);
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &collateral_token);
    crate::spec::fixture::seed_market(&e, &debt_token);
    fixture::seed_empty_books(&e, account_id);
    crate::spec::fixture::seed_supply_position(
        &e,
        account_id,
        &collateral_token,
        collateral_scaled_before,
    );
    crate::spec::fixture::seed_debt_position(&e, account_id, &debt_token, debt_scaled_before);

    health_ghost::reset();
    crate::spec::compat::repay_debt_with_collateral_minimal(
        e.clone(),
        caller,
        account_id,
        collateral_token,
        collateral_amount,
        debt_token,
        steps,
    );

    assert_gate_observation_is_final(&e, account_id);
}

#[rule]
fn post_gate_swap_collateral_totals_are_final(
    e: Env,
    caller: Address,
    account_id: u64,
    current_collateral: Address,
    from_amount: i128,
    new_collateral: Address,
    scaled_before: i128,
) {
    let steps = nondet_swap_steps();
    cvlr_assume!(from_amount > 0);
    cvlr_assume!(current_collateral != new_collateral);
    cvlr_assume!(scaled_before > 0 && scaled_before <= 20 * common::constants::RAY);
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &current_collateral);
    crate::spec::fixture::seed_market(&e, &new_collateral);
    fixture::seed_empty_books(&e, account_id);
    crate::spec::fixture::seed_supply_position(&e, account_id, &current_collateral, scaled_before);

    health_ghost::reset();
    crate::Controller::swap_collateral(
        e.clone(),
        caller,
        account_id,
        hub0(&current_collateral),
        from_amount,
        hub0(&new_collateral),
        steps,
    );

    assert_gate_observation_is_final(&e, account_id);
}

#[rule]
fn post_gate_swap_debt_totals_are_final(
    e: Env,
    caller: Address,
    account_id: u64,
    existing_debt_token: Address,
    new_debt_amount: i128,
    new_debt_token: Address,
    scaled_before: i128,
) {
    let steps = nondet_swap_steps();
    cvlr_assume!(new_debt_amount > 0);
    cvlr_assume!(existing_debt_token != new_debt_token);
    cvlr_assume!(scaled_before > 0 && scaled_before <= 20 * common::constants::RAY);
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &existing_debt_token);
    crate::spec::fixture::seed_market(&e, &new_debt_token);
    fixture::seed_empty_books(&e, account_id);
    crate::spec::fixture::seed_debt_position(&e, account_id, &existing_debt_token, scaled_before);

    health_ghost::reset();
    crate::Controller::swap_debt(
        e.clone(),
        caller,
        account_id,
        hub0(&existing_debt_token),
        new_debt_amount,
        hub0(&new_debt_token),
        steps,
    );

    assert_gate_observation_is_final(&e, account_id);
}

/// Witness: a borrow really does reach the post-pool gate, so
/// `post_gate_borrow_totals_are_final` is not an empty implication.
#[rule]
fn post_gate_borrow_observes_gate_witness(e: Env, caller: Address, asset: Address) {
    let account_id: u64 = 1;
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);
    crate::spec::compat::supply_single(
        e.clone(),
        caller.clone(),
        account_id,
        asset.clone(),
        WAD * 4,
    );

    health_ghost::reset();
    crate::spec::compat::borrow_single(e.clone(), caller, account_id, asset, WAD);

    cvlr_satisfy!(health_ghost::gate_observed());
}

/// Witness: a withdrawal from an account that carries debt reaches the
/// post-pool gate, so `post_gate_withdraw_totals_are_final` is not an empty
/// implication.
#[rule]
fn post_gate_withdraw_observes_gate_witness(e: Env, caller: Address, asset: Address) {
    let account_id: u64 = 1;
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);
    crate::spec::compat::supply_single(
        e.clone(),
        caller.clone(),
        account_id,
        asset.clone(),
        WAD * 4,
    );
    crate::spec::compat::borrow_single(e.clone(), caller.clone(), account_id, asset.clone(), WAD);

    health_ghost::reset();
    crate::spec::compat::withdraw_single(e.clone(), caller, account_id, asset, WAD);

    cvlr_satisfy!(health_ghost::gate_observed());
}

/// Witness: `strategy_finalize`'s gate is reachable, so the strategy-tail
/// post-gate rules are not empty implications.
#[rule]
fn post_gate_multiply_observes_gate_witness(
    e: Env,
    caller: Address,
    collateral_token: Address,
    debt_token: Address,
) {
    let steps = nondet_swap_steps();
    cvlr_assume!(collateral_token != debt_token);
    crate::spec::fixture::seed_market(&e, &collateral_token);
    crate::spec::fixture::seed_market(&e, &debt_token);

    health_ghost::reset();
    crate::spec::compat::multiply_minimal(
        e.clone(),
        caller,
        crate::spec::fixture::SPOKE_ID,
        collateral_token,
        WAD,
        debt_token,
        1,
        steps,
    );

    cvlr_satisfy!(health_ghost::gate_observed());
}

/// Witness: `supply` completes without reaching a post-pool solvency gate,
/// which is why `post_gate_supply_totals_are_final` holds vacuously.
#[rule]
fn post_gate_supply_skips_gate_witness(e: Env, caller: Address, asset: Address) {
    let account_id: u64 = 1;
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);

    health_ghost::reset();
    crate::spec::compat::supply_single(e.clone(), caller, account_id, asset, WAD);

    cvlr_satisfy!(!health_ghost::gate_observed());
}

/// Witness: `repay` completes without reaching a post-pool solvency gate,
/// which is why `post_gate_repay_totals_are_final` holds vacuously.
#[rule]
fn post_gate_repay_skips_gate_witness(e: Env, caller: Address, asset: Address) {
    let account_id: u64 = 1;
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);
    crate::spec::fixture::seed_debt_position(&e, account_id, &asset, common::constants::RAY);

    health_ghost::reset();
    crate::spec::compat::repay_single(e.clone(), caller, account_id, asset, WAD);

    cvlr_satisfy!(!health_ghost::gate_observed());
}

#[rule]
fn unhealthy_supply_improves_frozen_valuation_components(
    e: Env,
    caller: Address,
    asset: Address,
    amount: i128,
) {
    let account_id: u64 = 1;
    cvlr_assume!(amount > 0 && amount <= WAD * 1000);
    crate::spec::fixture::seed_live_account(&e, account_id, &caller, &asset);
    seed_valuation_book(&e, account_id, &asset);

    let mut cache = crate::context::Context::new(&e);
    let pre_weighted = inline_weighted_collateral_wad(&e, &mut cache, account_id);
    let pre_debt = inline_total_borrow_wad(&e, &mut cache, account_id);
    cvlr_assume!(pre_weighted.raw() < pre_debt.raw());

    crate::spec::compat::supply_single(e.clone(), caller, account_id, asset, amount);

    let post_weighted = inline_weighted_collateral_wad(&e, &mut cache, account_id);
    let post_debt = inline_total_borrow_wad(&e, &mut cache, account_id);

    cvlr_assert!(post_debt.raw() <= pre_debt.raw());
    cvlr_assert!(post_weighted.raw() >= pre_weighted.raw());
}
