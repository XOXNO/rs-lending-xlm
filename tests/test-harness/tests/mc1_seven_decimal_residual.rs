//! Specular finding xlm-v2d-core MC-1 on 7-decimal tokens.
//!
//! A liquidation that repays one base unit less than the debt ceiling can leave a solvent,
//! unhealthy account (HF < 1) whose remaining legs sit at the base-unit rounding boundary.
//! At `v2.1.0` the tested later liquidations of that account fail with `InvalidPayments` (16):
//! a 1-unit payment at the ceiling is credited at the floor debt value (`dfb8aeec`), every
//! collateral leg's share floors to zero, and the empty plan refunds the payment (#266).
//! At `v1.1.0` the 1-unit payment is credited at its token value and the legs close in full.
//!
//! The steps follow the model counterexample (`MC_hunt_bonus_weights_acct4`): supplies,
//! one borrow, one year of accrual, a TA price rise, then a Credit-mode liquidation that
//! offers `ceiling - 1` base units. Each scale multiplies every base-unit amount by `k` and
//! sets token prices so that the USD sizes of the positions match the model.
//!
//!   cargo test -p test-harness --test mc1_seven_decimal_residual -- --nocapture --test-threads=1

extern crate std;

use common::types::{HubAssetKey, SeizeMode};
use soroban_sdk::{vec, Vec};
use test_harness::presets::{
    AssetConfigPreset, MarketParamsPreset, MarketPreset, ALICE, BOB, CAROL, DAVE, EVE,
};
use test_harness::wasm::read_wasm_artifact;
use test_harness::{hub_asset, LendingTest};

const RAY: i128 = 1_000_000_000_000_000_000_000_000_000;
const WAD: i128 = 1_000_000_000_000_000_000;
const DECIMALS: u32 = 7;
const YEAR_SECS: u64 = 31_556_926;
const INVALID_PAYMENTS: u32 = 16;
const CANNOT_CLEAN_BAD_DEBT: u32 = 114;

/// One price scale. Prices are USD per whole token, as WAD.
#[derive(Clone, Copy)]
struct Scale {
    name: &'static str,
    /// Multiplier on every model base-unit amount (60, 60, 20, 20, 25).
    k: i128,
    ta_price_wad: i128,
    ta_price_after_wad: i128,
    tb_price_wad: i128,
}

/// One model unit is one 7-decimal base unit worth $1 (TA rises to $3).
/// Token prices are $10,000,000 and $30,000,000: unrealistic, but the base-unit
/// arithmetic is identical to the 3-decimal reproduction.
const EXACT: Scale = Scale {
    name: "exact (base unit = $1, token = $10M)",
    k: 1,
    ta_price_wad: 10_000_000 * WAD,
    ta_price_after_wad: 30_000_000 * WAD,
    tb_price_wad: 10_000_000 * WAD,
};

/// BTC-like token: $100,000, so a base unit is $0.01. Amounts scale by 100.
const BTC_LIKE: Scale = Scale {
    name: "BTC-like (token = $100,000)",
    k: 100,
    ta_price_wad: 100_000 * WAD,
    ta_price_after_wad: 300_000 * WAD,
    tb_price_wad: 100_000 * WAD,
};

/// XLM-like token: $0.30, so a base unit is $0.00000003. Amounts scale by 1/0.03e-6.
const XLM_LIKE: Scale = Scale {
    name: "XLM-like (token = $0.30)",
    k: 33_333_333,
    ta_price_wad: 3 * WAD / 10,
    ta_price_after_wad: 9 * WAD / 10,
    tb_price_wad: 3 * WAD / 10,
};

/// What the residual looks like after the first liquidation, and whether it can be liquidated.
#[derive(Debug, PartialEq, Eq)]
enum Outcome {
    /// The first liquidation did not leave a solvent account with HF < 1.
    NoUnhealthyResidual,
    /// A later liquidation of the residual succeeded.
    Liquidatable,
    /// None of the bounded, single-debt-leg liquidation attempts succeeded.
    NoTestedLiquidation,
}

/// Rate model of the counterexample: base 2%, max 200%, slopes 8/20/100%, mid 50%,
/// optimal 80%, max utilization 95%, reserve 10%.
fn model_params() -> MarketParamsPreset {
    MarketParamsPreset {
        max_borrow_rate: 2 * RAY,
        base_borrow_rate: RAY * 2 / 100,
        slope1: RAY * 8 / 100,
        slope2: RAY * 20 / 100,
        slope3: RAY,
        mid_utilization: RAY * 50 / 100,
        optimal_utilization: RAY * 80 / 100,
        max_utilization: RAY * 95 / 100,
        reserve_factor: 1000,
    }
}

/// Listing of the counterexample: LTV 75%, LT 80%, collateral and borrowable.
fn model_config(bonus: u32, fees: u32) -> AssetConfigPreset {
    AssetConfigPreset {
        loan_to_value: 7500,
        liquidation_threshold: 8000,
        liquidation_bonus: bonus,
        liquidation_fees: fees,
        is_collateralizable: true,
        is_borrowable: true,
        is_flashloanable: false,
        flashloan_fee: 0,
    }
}

fn build(s: Scale) -> LendingTest {
    let controller_wasm = read_wasm_artifact("CONTROLLER_WASM_PATH", "controller.wasm");
    LendingTest::new()
        .with_market(MarketPreset {
            name: "TA",
            decimals: DECIMALS,
            price_wad: s.ta_price_wad,
            initial_liquidity: 0.0,
            config: model_config(500, 1000),
            params: model_params(),
        })
        .with_market(MarketPreset {
            name: "TB",
            decimals: DECIMALS,
            price_wad: s.tb_price_wad,
            initial_liquidity: 0.0,
            config: model_config(1200, 500),
            params: model_params(),
        })
        .build_with_controller_wasm(&controller_wasm)
}

fn wad_str(v: i128) -> std::string::String {
    std::format!("{}.{:018}", v / WAD, (v % WAD).abs())
}

fn ray_str(v: i128) -> std::string::String {
    std::format!("{}.{:027}", v / RAY, (v % RAY).abs())
}

fn err(code: u32) -> Result<u64, soroban_sdk::Error> {
    Err(soroban_sdk::Error::from_contract_error(code))
}

/// Prints the account's stored shares, base-unit views, USD totals and HF.
fn report(t: &LendingTest, label: &str, account_id: u64) {
    let ctrl = t.ctrl_client();
    std::println!("---- {label} (account {account_id})");
    if !ctrl.account_exists(&account_id) {
        std::println!("  account removed (all positions closed)");
        return;
    }
    let (supply, debt) = ctrl.get_account_positions(&account_id);
    for name in ["TA", "TB"] {
        let key = hub_asset(t.resolve_asset(name));
        if let Some(p) = supply.get(key.clone()) {
            std::println!(
                "  supply {name}: scaled={} view_base_units={}",
                ray_str(p.scaled_amount),
                ctrl.get_collateral_amount(&account_id, &key)
            );
        }
        if let Some(p) = debt.get(key.clone()) {
            std::println!(
                "  debt   {name}: scaled={} view_base_units(ceil)={}",
                ray_str(p.scaled_amount),
                ctrl.get_borrow_amount(&account_id, &key)
            );
        }
    }
    let coll = ctrl.get_total_collateral_usd(&account_id);
    let debt_usd = ctrl.get_total_borrow_usd(&account_id);
    std::println!(
        "  collateral_usd={} debt_usd={} HF={} solvent={} liquidatable_view={}",
        wad_str(coll),
        wad_str(debt_usd),
        wad_str(ctrl.get_health_factor(&account_id)),
        coll > debt_usd,
        ctrl.is_liquidatable(&account_id)
    );
}

/// Mints `raw` base units of `asset` to `liquidator`, then calls the public `liquidate`
/// entry point. On failure the minted balance is burned again.
fn try_liquidate_raw(
    t: &mut LendingTest,
    liquidator: &str,
    account_id: u64,
    asset: &str,
    raw: i128,
    mode: SeizeMode,
) -> Result<u64, soroban_sdk::Error> {
    let liq = t.get_or_create_user(liquidator);
    let market = t.resolve_market(asset);
    market.token_admin.mint(&liq, &raw);
    let asset_addr = market.asset.clone();
    let payments: Vec<(HubAssetKey, i128)> = vec![&t.env, (hub_asset(asset_addr.clone()), raw)];
    let res = match t
        .ctrl_client()
        .try_liquidate(&liq, &account_id, &payments, &mode)
    {
        Ok(Ok(id)) => Ok(id),
        Ok(Err(e)) => Err(e),
        Err(e) => Err(e.expect("expected a contract error, got an InvokeError")),
    };
    if res.is_err() {
        soroban_sdk::token::TokenClient::new(&t.env, &asset_addr).burn(&liq, &raw);
    }
    res
}

/// Replays the counterexample at scale `s`. Returns (BOB's account, ALICE's account).
fn replay(t: &mut LendingTest, s: Scale) -> (u64, u64) {
    std::println!("==== scale: {}", s.name);
    t.supply_raw(BOB, "TB", 60 * s.k);
    t.supply_raw(CAROL, "TA", 60 * s.k);
    // The model supplies both legs in one call. `supply_bulk` takes f64 token amounts, which
    // truncate at 7 decimals, so ALICE supplies each leg in its own raw call.
    t.supply_raw(ALICE, "TA", 20 * s.k);
    t.supply_raw(ALICE, "TB", 20 * s.k);
    t.borrow_raw(ALICE, "TA", 25 * s.k);
    let bob = t.resolve_account_id(BOB);
    let alice = t.resolve_account_id(ALICE);
    t.advance_and_sync(YEAR_SECS);
    t.set_price("TA", s.ta_price_after_wad);
    report(t, "before the first liquidation", alice);

    let ceiling = t
        .ctrl_client()
        .get_borrow_amount(&alice, &hub_asset(t.resolve_asset("TA")));
    let offer = ceiling - 1;
    let r = try_liquidate_raw(t, BOB, alice, "TA", offer, SeizeMode::Credit(bob));
    std::println!("first liquidation: ceiling={ceiling} offer={offer} Credit({bob}) -> {r:?}");
    assert!(r.is_ok(), "the first partial liquidation must succeed");
    report(t, "after the first liquidation", alice);
    (bob, alice)
}

/// Tries both seizure modes over every base-unit offer through the original
/// 27-unit debt ceiling, plus a one-token overpayment, stopping at first success.
/// The only debt leg is TA. This is a bounded regression, not a proof over all
/// possible callers, payment vectors, or amounts.
fn attempt_all(
    t: &mut LendingTest,
    bob: u64,
    alice: u64,
) -> std::vec::Vec<(std::string::String, Result<u64, soroban_sdk::Error>)> {
    let modes = [
        ("Credit(existing)", BOB, SeizeMode::Credit(bob)),
        ("Credit(new)", EVE, SeizeMode::Credit(0)),
        ("Transfer", DAVE, SeizeMode::Transfer),
    ];
    let mut out = std::vec::Vec::new();
    for raw in (1..=27).chain(std::iter::once(10_000_000)) {
        for (mode_name, who, mode) in modes {
            let label = std::format!("{mode_name}, offer={raw}");
            let r = try_liquidate_raw(t, who, alice, "TA", raw, mode);
            let ok = r.is_ok();
            out.push((label, r));
            if ok {
                return out;
            }
        }
    }
    out
}

/// Runs scale `s` and classifies the residual.
fn run(s: Scale) -> Outcome {
    let mut t = build(s);
    let (bob, alice) = replay(&mut t, s);
    if !t.ctrl_client().account_exists(&alice) {
        std::println!(
            "RESULT[{}]: the first liquidation closed the account",
            s.name
        );
        return Outcome::NoUnhealthyResidual;
    }
    let ctrl = t.ctrl_client();
    let coll = ctrl.get_total_collateral_usd(&alice);
    let debt = ctrl.get_total_borrow_usd(&alice);
    let hf = ctrl.get_health_factor(&alice);
    if !(hf < WAD && coll > debt) {
        std::println!(
            "RESULT[{}]: no solvent, unhealthy residual (HF={}, C={}, D={})",
            s.name,
            wad_str(hf),
            wad_str(coll),
            wad_str(debt)
        );
        return Outcome::NoUnhealthyResidual;
    }
    assert!(
        ctrl.is_liquidatable(&alice),
        "the protocol's own view says liquidatable"
    );

    let results = attempt_all(&mut t, bob, alice);
    if results.iter().any(|(_, r)| r.is_ok()) {
        report(&t, "after the successful liquidation", alice);
        std::println!("RESULT[{}]: LIQUIDATABLE", s.name);
        return Outcome::Liquidatable;
    }
    for (label, r) in &results {
        assert_eq!(
            *r,
            err(INVALID_PAYMENTS),
            "{label}: expected InvalidPayments (16)"
        );
    }
    // Both cleanup paths need debt above collateral, so they refuse this solvent account.
    let clean = t.try_clean_bad_debt_by_id(alice);
    assert_eq!(
        clean,
        Err(soroban_sdk::Error::from_contract_error(
            CANNOT_CLEAN_BAD_DEBT
        ))
    );
    std::println!(
        "RESULT[{}]: NO TESTED LIQUIDATION SUCCEEDED ({} attempts), solvent HF={}; clean_bad_debt -> {clean:?}",
        s.name,
        results.len(),
        wad_str(hf)
    );
    Outcome::NoTestedLiquidation
}

/// The 3-decimal reproduction replayed on 7-decimal tokens with the same USD per base unit.
#[test]
fn mc1_exact_scale() {
    assert_eq!(run(EXACT), Outcome::NoTestedLiquidation);
}

/// Same steps at a BTC-like price.
#[test]
fn mc1_btc_like_scale() {
    std::println!("outcome: {:?}", run(BTC_LIKE));
}

/// Same steps at an XLM-like price.
#[test]
fn mc1_xlm_like_scale() {
    std::println!("outcome: {:?}", run(XLM_LIKE));
}
