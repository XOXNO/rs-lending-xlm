//! The production strategy repayment entry to the measured Pool batch.
use common::types::{Account, DebtPosition, HubAssetKey, PoolPositionMutation};
use common::validation::expect_invariant;
use soroban_sdk::{Address, Env, Vec};

use crate::context::Context;
use crate::events;
use super::{apply_repay_batch, enforce_spoke_asset_flags, make_pool_action, FreezePolicy};

// SDK vec! builds this one-item array, then converts it to a Soroban Vec.
macro_rules! vec {
    ($env:expr, $item:expr $(,)?) => {{
        Vec::from_array($env, [$item])
    }};
}

pub(crate) struct RepaymentRequest<'a> {
    pub hub_asset: &'a HubAssetKey,
    pub position: &'a DebtPosition,
    pub amount: i128,
}

pub(crate) fn repay_prefunded_position(
    env: &Env,
    account: &mut Account,
    refund_to: &Address,
    action: events::PositionAction,
    req: RepaymentRequest<'_>,
    cache: &mut Context,
) -> PoolPositionMutation {
    enforce_spoke_asset_flags(
        env,
        cache,
        account.spoke_id,
        req.hub_asset,
        FreezePolicy::AllowOnExit,
    );
    let actions = vec![
        env,
        make_pool_action(req.position, req.amount, req.hub_asset.clone()),
    ];
    let results = apply_repay_batch(env, account, refund_to, action, &actions, cache);
    expect_invariant(env, results.get(0))
}
