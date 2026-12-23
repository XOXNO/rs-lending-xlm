//! SEP-56 deposit and mint state machines (`load -> validate -> process -> execute -> commit -> emit`).

use soroban_sdk::{token::TokenClient, Address, Env};

use crate::cache::VaultCache;
use crate::errors::VaultError;
use crate::events;
use crate::guards::{require_deposits_open, require_positive};
use crate::storage::find_market;

fn maybe_auto_supply(cache: &mut VaultCache) {
    let cfg = cache.config().clone();
    if !cfg.auto_supply_enabled {
        return;
    }
    let idle = cache.idle_assets();
    let threshold = cfg.max_idle_before_deploy.max(cfg.min_idle_reserve);
    let excess = idle - cfg.min_idle_reserve;
    if idle <= threshold || excess <= 0 {
        return;
    }

    let slot = match find_market(cache.markets(), cfg.auto_supply_hub_id, cfg.auto_supply_spoke_id) {
        Some(s) if s.enabled => s,
        _ => return,
    };

    let current = cache.market_collateral(cfg.auto_supply_spoke_id, cfg.auto_supply_hub_id);
    let to_supply = excess.min(slot.supply_cap - current);
    if to_supply > 0 {
        cache.supply_to_market(cfg.auto_supply_hub_id, cfg.auto_supply_spoke_id, to_supply);
    }
}

fn execute_deposit_leg(
    cache: &mut VaultCache,
    from: &Address,
    receiver: &Address,
    total_assets: i128,
    assets: i128,
    shares: i128,
) {
    let env = cache.env().clone();
    let asset = cache.config().asset.clone();

    cache.check_tvl_cap(total_assets, assets);
    cache.consume_deposit_limit(assets);

    TokenClient::new(&env, &asset).transfer(from, env.current_contract_address(), &assets);
    cache.invalidate_idle();
    cache.mint_shares(receiver, shares);
    maybe_auto_supply(cache);

    cache.commit();
    events::emit_deposit(&env, from, receiver, assets, shares);
}

pub(crate) fn deposit(env: &Env, assets: i128, receiver: Address, from: Address) -> i128 {
    // 1. Load
    from.require_auth();
    require_positive(env, assets, VaultError::ZeroAmount);
    let mut cache = VaultCache::new(env);

    // 2. Validate
    let cfg = cache.config().clone();
    require_deposits_open(env, &cfg, &from, &receiver);
    cache.require_markets_backed();

    // 3. Process
    let ta = cache.total_assets();
    cache.accrue_fees(ta);
    let shares = cache.convert_to_shares(assets, ta);
    require_positive(env, shares, VaultError::ZeroShares);

    // 4-6. Execute -> Commit -> Emit
    execute_deposit_leg(&mut cache, &from, &receiver, ta, assets, shares);
    shares
}

pub(crate) fn mint(env: &Env, shares: i128, receiver: Address, from: Address) -> i128 {
    // 1. Load
    from.require_auth();
    require_positive(env, shares, VaultError::ZeroShares);
    let mut cache = VaultCache::new(env);

    // 2. Validate
    let cfg = cache.config().clone();
    require_deposits_open(env, &cfg, &from, &receiver);
    cache.require_markets_backed();

    // 3. Process
    let ta = cache.total_assets();
    cache.accrue_fees(ta);
    let assets = cache.preview_mint(shares, ta);
    require_positive(env, assets, VaultError::ZeroAssets);

    // 4-6. Execute -> Commit -> Emit
    execute_deposit_leg(&mut cache, &from, &receiver, ta, assets, shares);
    assets
}
