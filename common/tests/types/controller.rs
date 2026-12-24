use super::*;
use crate::constants::RAY;
use soroban_sdk::{testutils::Address as _, Env};

fn sample_spoke_asset_config() -> SpokeAssetConfig {
    SpokeAssetConfig {
        is_collateralizable: true,
        is_borrowable: true,
        paused: false,
        frozen: false,
        no_seize: false,
        loan_to_value: 7_500,
        liquidation_threshold: 8_000,
        liquidation_bonus: 500,
        liquidation_fees: 100,
        supply_cap: 0,
        borrow_cap: 0,
    }
}

#[test]
fn test_asset_config_projects_spoke_asset_risk() {
    let spoke = sample_spoke_asset_config();
    let cfg = AssetConfig::from(&spoke);
    assert_eq!(cfg.loan_to_value.raw() as u32, spoke.loan_to_value);
    assert_eq!(
        cfg.liquidation_threshold.raw() as u32,
        spoke.liquidation_threshold
    );
    assert_eq!(cfg.liquidation_bonus.raw() as u32, spoke.liquidation_bonus);
    assert_eq!(cfg.liquidation_fees.raw() as u32, spoke.liquidation_fees);
    assert_eq!(cfg.is_collateralizable, spoke.is_collateralizable);
    assert_eq!(cfg.is_borrowable, spoke.is_borrowable);
}

fn account_meta(_env: &Env, spoke_id: u32) -> AccountMeta {
    AccountMeta {
        spoke_id,
        mode: PositionMode::Normal,
    }
}

fn empty_account(env: &Env, meta: AccountMeta) -> Account {
    Account {
        owner: Address::generate(env),
        spoke_id: meta.spoke_id,
        mode: meta.mode,
        supply_positions: Map::new(env),
        borrow_positions: Map::new(env),
    }
}

#[test]
fn debt_free_is_true_iff_borrow_map_empty() {
    let env = Env::default();
    let meta = account_meta(&env, 1);
    let mut account = empty_account(&env, meta);
    assert!(account.debt_free());
    assert!(account.is_empty());

    let hub = HubAssetKey {
        hub_id: 0,
        asset: Address::generate(&env),
    };
    account
        .borrow_positions
        .set(hub, DebtPositionRaw { scaled_amount: 1 });
    assert!(!account.debt_free());
    assert!(!account.is_empty());
}

#[test]
fn test_account_attributes_carry_spoke_id() {
    let env = Env::default();
    let attrs = AccountAttributes::from(&account_meta(&env, 1));
    assert_eq!(attrs.spoke_id, 1);
}

#[test]
fn test_account_is_empty_only_when_both_sides_empty() {
    let env = Env::default();
    let mut account = empty_account(&env, account_meta(&env, 1));
    assert!(account.is_empty());

    let position = AccountPositionRaw {
        scaled_amount: 1,
        liquidation_threshold: 0,
        liquidation_bonus: 0,
        loan_to_value: 0,
        liquidation_fees: 0,
    };
    account.supply_positions.set(
        HubAssetKey {
            hub_id: 0,
            asset: Address::generate(&env),
        },
        position.clone(),
    );
    assert!(!account.is_empty());
}

#[test]
fn test_get_or_create_position_returns_existing() {
    let env = Env::default();
    let mut account = empty_account(&env, account_meta(&env, 0));
    let hub_asset = HubAssetKey {
        hub_id: 0,
        asset: Address::generate(&env),
    };
    let stored = AccountPositionRaw {
        scaled_amount: 42 * RAY,
        liquidation_threshold: 8_000,
        liquidation_bonus: 500,
        loan_to_value: 7_500,
        liquidation_fees: 1_000,
    };
    account
        .supply_positions
        .set(hub_asset.clone(), stored.clone());

    let cfg = AssetConfig::from(&sample_spoke_asset_config());
    let got = account.get_or_create_supply_position(&hub_asset, &cfg);
    assert_eq!(got.scaled_amount.raw(), stored.scaled_amount);
}

#[test]
fn test_get_or_create_supply_position_seeds_risk_from_config() {
    let env = Env::default();
    let account = empty_account(&env, account_meta(&env, 0));
    let cfg = AssetConfig::from(&sample_spoke_asset_config());
    let hub_asset = HubAssetKey {
        hub_id: 0,
        asset: Address::generate(&env),
    };

    let fresh = account.get_or_create_supply_position(&hub_asset, &cfg);
    assert_eq!(fresh.scaled_amount, Ray::ZERO);
    assert_eq!(fresh.loan_to_value, cfg.loan_to_value);
    assert_eq!(fresh.liquidation_threshold, cfg.liquidation_threshold);
    assert_eq!(fresh.liquidation_bonus, cfg.liquidation_bonus);
}

#[test]
fn test_get_or_create_debt_position_is_scaled_only() {
    let env = Env::default();
    let account = empty_account(&env, account_meta(&env, 0));
    let hub_asset = HubAssetKey {
        hub_id: 0,
        asset: Address::generate(&env),
    };

    let fresh = account.get_or_create_debt_position(&hub_asset);
    assert_eq!(fresh.scaled_amount, Ray::ZERO);
}
