//! Source-checked swap dispatch with typed strategy settlement boundaries.
use crate::context::Context;
use crate::events;
use crate::positions::get_supply_position_or_panic;
use crate::routed_strategy::swap_tokens_or_passthrough;
use crate::types::{Account, AccountPosition, HubAssetKey};
use soroban_sdk::{Address, Bytes, Env};

type StrategySwap = Bytes;

pub(crate) use crate::strategies::{repay_debt_from_controller, StrategyRepay};

pub(super) struct StrategyWithdraw<'a> {
    pub hub_asset: &'a HubAssetKey,
    pub amount: i128,
    pub position: &'a AccountPosition,
    pub action: events::PositionAction,
}

fn withdraw_collateral_to_controller(
    _env: &Env, _account: &mut Account, _cache: &mut Context, _request: StrategyWithdraw<'_>,
) -> i128 {
    unimplemented!("opaque: strategy withdrawal receipt and updated account")
}

pub(crate) fn withdraw_and_swap_from_supply(
    env: &Env,
    account: &mut Account,
    cache: &mut Context,
    caller: &Address,
    from: &HubAssetKey,
    amount: i128,
    token_out: &Address,
    swap: &StrategySwap,
    action: events::PositionAction,
) -> i128 {
    let supply_pos = get_supply_position_or_panic(env, account, from);

    let actual_withdrawn = withdraw_collateral_to_controller(
        env,
        account,
        cache,
        StrategyWithdraw {
            hub_asset: from,
            amount,
            position: &supply_pos,
            action,
        },
    );

    swap_tokens_or_passthrough(env, caller, &from.asset, actual_withdrawn, token_out, swap)
}
