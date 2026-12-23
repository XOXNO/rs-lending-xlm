//! Vault contract events emitted on share, allocation, fee, and governance mutations.

use soroban_sdk::{contractevent, Address, Env, Symbol};

#[contractevent(topics = ["vault", "deposit"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DepositEvent {
    pub from: Address,
    pub receiver: Address,
    pub assets: i128,
    pub shares: i128,
}

#[contractevent(topics = ["vault", "withdraw"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct WithdrawEvent {
    pub caller: Address,
    pub receiver: Address,
    pub owner: Address,
    pub assets: i128,
    pub shares: i128,
    pub exit_fee: i128,
}

#[contractevent(topics = ["vault", "transfer"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct TransferEvent {
    pub from: Address,
    pub to: Address,
    pub amount: i128,
}

#[contractevent(topics = ["vault", "approve"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ApproveEvent {
    pub from: Address,
    pub spender: Address,
    pub amount: i128,
    pub expiration_ledger: u32,
}

#[contractevent(topics = ["vault", "fees_accrued"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FeesAccruedEvent {
    pub mgmt_shares: i128,
    pub perf_shares: i128,
    pub hwm_pps_ray: i128,
}

#[contractevent(topics = ["vault", "reallocate"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ReallocateEvent {
    pub caller: Address,
    pub op_count: u32,
}

#[contractevent(topics = ["vault", "queue_updated"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct QueueUpdatedEvent {
    pub caller: Address,
    pub len: u32,
}

#[contractevent(topics = ["vault", "timelock"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct TimelockEvent {
    pub action_id: u64,
    pub status: Symbol,
}

#[contractevent(topics = ["vault", "market_updated"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct MarketUpdatedEvent {
    pub hub_id: u32,
    pub spoke_id: u32,
    pub supply_cap: i128,
    pub enabled: bool,
}

#[contractevent(topics = ["vault", "config_updated"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ConfigUpdatedEvent {
    pub key: Symbol,
}

#[contractevent(topics = ["vault", "role_updated"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RoleUpdatedEvent {
    pub role: Symbol,
    pub account: Address,
    pub active: bool,
}

#[contractevent(topics = ["vault", "reward_swept"])]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RewardSweptEvent {
    pub token: Address,
    pub to: Address,
    pub amount: i128,
}

pub(crate) fn emit_deposit(
    env: &Env,
    from: &Address,
    receiver: &Address,
    assets: i128,
    shares: i128,
) {
    DepositEvent {
        from: from.clone(),
        receiver: receiver.clone(),
        assets,
        shares,
    }
    .publish(env);
}

pub(crate) fn emit_withdraw(
    env: &Env,
    caller: &Address,
    receiver: &Address,
    owner: &Address,
    assets: i128,
    shares: i128,
    exit_fee: i128,
) {
    WithdrawEvent {
        caller: caller.clone(),
        receiver: receiver.clone(),
        owner: owner.clone(),
        assets,
        shares,
        exit_fee,
    }
    .publish(env);
}

pub(crate) fn emit_transfer(env: &Env, from: &Address, to: &Address, amount: i128) {
    TransferEvent {
        from: from.clone(),
        to: to.clone(),
        amount,
    }
    .publish(env);
}

pub(crate) fn emit_approve(
    env: &Env,
    from: &Address,
    spender: &Address,
    amount: i128,
    expiration_ledger: u32,
) {
    ApproveEvent {
        from: from.clone(),
        spender: spender.clone(),
        amount,
        expiration_ledger,
    }
    .publish(env);
}

pub(crate) fn emit_fees_accrued(
    env: &Env,
    mgmt_shares: i128,
    perf_shares: i128,
    hwm_pps_ray: i128,
) {
    if mgmt_shares == 0 && perf_shares == 0 {
        return;
    }
    FeesAccruedEvent {
        mgmt_shares,
        perf_shares,
        hwm_pps_ray,
    }
    .publish(env);
}

pub(crate) fn emit_reallocate(env: &Env, caller: &Address, op_count: u32) {
    ReallocateEvent {
        caller: caller.clone(),
        op_count,
    }
    .publish(env);
}

pub(crate) fn emit_queue_updated(env: &Env, caller: &Address, len: u32) {
    QueueUpdatedEvent {
        caller: caller.clone(),
        len,
    }
    .publish(env);
}

pub(crate) fn emit_timelock(env: &Env, action_id: u64, status: &str) {
    TimelockEvent {
        action_id,
        status: Symbol::new(env, status),
    }
    .publish(env);
}

pub(crate) fn emit_market_updated(
    env: &Env,
    hub_id: u32,
    spoke_id: u32,
    supply_cap: i128,
    enabled: bool,
) {
    MarketUpdatedEvent {
        hub_id,
        spoke_id,
        supply_cap,
        enabled,
    }
    .publish(env);
}

pub(crate) fn emit_config_updated(env: &Env, key: &str) {
    ConfigUpdatedEvent {
        key: Symbol::new(env, key),
    }
    .publish(env);
}

pub(crate) fn emit_role_updated(env: &Env, role: &str, account: &Address, active: bool) {
    RoleUpdatedEvent {
        role: Symbol::new(env, role),
        account: account.clone(),
        active,
    }
    .publish(env);
}

pub(crate) fn emit_reward_swept(env: &Env, token: &Address, to: &Address, amount: i128) {
    if amount <= 0 {
        return;
    }
    RewardSweptEvent {
        token: token.clone(),
        to: to.clone(),
        amount,
    }
    .publish(env);
}
