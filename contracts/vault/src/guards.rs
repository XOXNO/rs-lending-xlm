//! Authorization and domain invariant guards for the vault contract.

use soroban_sdk::{panic_with_error, Address, Env};

use crate::errors::VaultError;
use crate::storage::{
    has_instance, is_whitelisted, FeeConfig, InstanceKey, RateLimits, Roles, VaultConfig,
    MAX_EXIT_FEE_BPS, MAX_MGMT_FEE_BPS, MAX_PERF_FEE_BPS, MAX_SHARE_BPS,
};

pub(crate) fn require_not_initialized(env: &Env) {
    if has_instance(env, &InstanceKey::Config) {
        panic_with_error!(env, VaultError::AlreadyInitialized);
    }
}

pub(crate) fn require_owner(roles: &Roles) {
    roles.owner.require_auth();
}

pub(crate) fn require_protocol_admin(roles: &Roles) {
    roles.protocol_admin.require_auth();
}

pub(crate) fn require_curator_or_owner(env: &Env, roles: &Roles, caller: &Address) {
    caller.require_auth();
    if *caller != roles.curator && *caller != roles.owner {
        panic_with_error!(env, VaultError::Unauthorized);
    }
}

pub(crate) fn require_guardian_or_curator_or_owner(env: &Env, roles: &Roles, caller: &Address) {
    caller.require_auth();
    if *caller != roles.guardian && *caller != roles.curator && *caller != roles.owner {
        panic_with_error!(env, VaultError::Unauthorized);
    }
}

pub(crate) fn require_allocator(env: &Env, roles: &Roles, caller: &Address) {
    caller.require_auth();
    if !roles.allocators.contains(caller) && *caller != roles.curator && *caller != roles.owner {
        panic_with_error!(env, VaultError::Unauthorized);
    }
}

pub(crate) fn validate_fee_config(env: &Env, fee: &FeeConfig) {
    if fee.mgmt_fee_bps > MAX_MGMT_FEE_BPS
        || fee.perf_fee_bps > MAX_PERF_FEE_BPS
        || fee.protocol_perf_fee_bps > MAX_PERF_FEE_BPS
        || fee.exit_fee_bps > MAX_EXIT_FEE_BPS
        || fee.protocol_share_bps > MAX_SHARE_BPS
        || fee.mgmt_partner_bps > MAX_SHARE_BPS
        || fee.perf_partner_bps > MAX_SHARE_BPS
    {
        panic_with_error!(env, VaultError::FeeTooHigh);
    }
}

pub(crate) fn validate_rate_limits(env: &Env, limits: &RateLimits) {
    if limits.deposit.cap < 0
        || limits.deposit.available < 0
        || limits.withdraw.cap < 0
        || limits.withdraw.available < 0
    {
        panic_with_error!(env, VaultError::InvalidConfig);
    }
}

pub(crate) fn check_whitelist(env: &Env, cfg: &VaultConfig, addr: &Address) {
    if cfg.whitelist_enabled && !is_whitelisted(env, addr) {
        panic_with_error!(env, VaultError::NotWhitelisted);
    }
}

pub(crate) fn require_deposits_open(
    env: &Env,
    cfg: &VaultConfig,
    from: &Address,
    receiver: &Address,
) {
    if cfg.paused_deposits {
        panic_with_error!(env, VaultError::DepositsPaused);
    }
    check_whitelist(env, cfg, from);
    check_whitelist(env, cfg, receiver);
}

pub(crate) fn require_withdrawals_open(env: &Env, cfg: &VaultConfig) {
    if cfg.paused_withdrawals {
        panic_with_error!(env, VaultError::WithdrawalsPaused);
    }
}

pub(crate) fn require_nonneg(env: &Env, amount: i128, err: VaultError) {
    if amount < 0 {
        panic_with_error!(env, err);
    }
}

pub(crate) fn require_positive(env: &Env, amount: i128, err: VaultError) {
    if amount <= 0 {
        panic_with_error!(env, err);
    }
}
