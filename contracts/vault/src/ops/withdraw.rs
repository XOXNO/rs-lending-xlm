//! SEP-56 withdraw and redeem state machines (`load -> validate -> process -> execute -> commit -> emit`).

use common::constants::BPS;
use common::math::fp::Bps;
use soroban_sdk::{token::TokenClient, Address, Env};

use crate::cache::VaultCache;
use crate::errors::VaultError;
use crate::events;
use crate::guards::{require_positive, require_withdrawals_open};
use crate::ops::scale_ceil;
use crate::token::spend_allowance;

fn execute_withdraw_leg(
    cache: &mut VaultCache,
    caller: &Address,
    receiver: &Address,
    owner: &Address,
    net_assets: i128,
    gross_assets: i128,
    exit_fee: i128,
    shares: i128,
) {
    let env = cache.env().clone();
    let cfg = cache.config().clone();
    let fee_cfg = cache.fee_config().clone();

    cache.consume_withdraw_limit(gross_assets);
    if caller != owner {
        spend_allowance(&env, owner, caller, shares);
    }
    cache.burn_shares(owner, shares);

    let total_out = if fee_cfg.exit_fee_to_vault {
        net_assets
    } else {
        gross_assets
    };
    cache.ensure_liquidity(total_out);

    let token = TokenClient::new(&env, &cfg.asset);
    let self_addr = env.current_contract_address();
    token.transfer(&self_addr, receiver, &net_assets);
    if !fee_cfg.exit_fee_to_vault && exit_fee > 0 {
        token.transfer(&self_addr, &fee_cfg.partner_recipient, &exit_fee);
    }

    cache.commit();
    events::emit_withdraw(&env, caller, receiver, owner, net_assets, shares, exit_fee);
}

pub(crate) fn withdraw(
    env: &Env,
    assets: i128,
    receiver: Address,
    owner: Address,
    caller: Address,
) -> i128 {
    // 1. Load & Validate
    caller.require_auth();
    require_positive(env, assets, VaultError::ZeroAmount);
    let mut cache = VaultCache::new(env);
    require_withdrawals_open(env, cache.config());

    // 2. Process
    let ta = cache.total_assets();
    cache.accrue_fees(ta);

    let exit_fee_bps = cache.fee_config().exit_fee_bps;
    let gross_assets = if exit_fee_bps > 0 {
        scale_ceil(env, assets, BPS, BPS - (exit_fee_bps as i128))
    } else {
        assets
    };
    let exit_fee = gross_assets - assets;

    let shares = cache.preview_withdraw(gross_assets, ta);
    require_positive(env, shares, VaultError::ZeroShares);

    // 3-5. Execute -> Commit -> Emit
    execute_withdraw_leg(
        &mut cache,
        &caller,
        &receiver,
        &owner,
        assets,
        gross_assets,
        exit_fee,
        shares,
    );
    shares
}

pub(crate) fn redeem(
    env: &Env,
    shares: i128,
    receiver: Address,
    owner: Address,
    caller: Address,
) -> i128 {
    // 1. Load & Validate
    caller.require_auth();
    require_positive(env, shares, VaultError::ZeroShares);
    let mut cache = VaultCache::new(env);
    require_withdrawals_open(env, cache.config());

    // 2. Process
    let ta = cache.total_assets();
    cache.accrue_fees(ta);

    let gross_assets = cache.convert_to_assets(shares, ta);
    require_positive(env, gross_assets, VaultError::ZeroAssets);

    let exit_fee_bps = cache.fee_config().exit_fee_bps;
    let exit_fee = Bps::from(exit_fee_bps as i128).apply_to_ceil(env, gross_assets);
    let net_assets = gross_assets - exit_fee;
    require_positive(env, net_assets, VaultError::ZeroAssets);

    // 3-5. Execute -> Commit -> Emit
    execute_withdraw_leg(
        &mut cache,
        &caller,
        &receiver,
        &owner,
        net_assets,
        gross_assets,
        exit_fee,
        shares,
    );
    net_assets
}
