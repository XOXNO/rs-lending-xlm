//! Typed deployment parameters matching `xoxno-vault`'s `#[contracttype]` layout.
//!
//! Keeping these definitions in sync with `xoxno-vault` removes opaque `Val`
//! arguments from [`crate::XoxnoVaultFactory::deploy_vault`].

use soroban_sdk::{contracttype, Address, BytesN, String, Vec};

/// Role assignments passed to a newly deployed vault.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Roles {
    pub owner: Address,
    pub pending_owner: Option<Address>,
    pub curator: Address,
    pub guardian: Address,
    pub protocol_admin: Address,
    pub allocators: Vec<Address>,
}

/// Fee schedule and recipient addresses passed to a newly deployed vault.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FeeConfig {
    pub mgmt_fee_bps: u32,
    pub perf_fee_bps: u32,
    pub hurdle_rate_bps: u32,
    pub protocol_share_bps: u32,
    pub protocol_perf_fee_bps: u32,
    pub mgmt_partner_bps: u32,
    pub perf_partner_bps: u32,
    pub exit_fee_bps: u32,
    pub exit_fee_to_vault: bool,
    pub protocol_recipient: Address,
    pub curator_recipient: Address,
    pub partner_recipient: Address,
}

/// Token-bucket rate limit parameters for deposits or withdrawals.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct BucketLimit {
    pub cap: i128,
    pub window_secs: u64,
    pub available: i128,
    pub last_update_ts: u64,
}

/// Deposit and withdrawal rate limits passed to a newly deployed vault.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RateLimits {
    pub deposit: BucketLimit,
    pub withdraw: BucketLimit,
}

/// Full typed parameter bundle for [`crate::XoxnoVaultFactory::deploy_vault`].
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct DeployVaultParams {
    pub salt: BytesN<32>,
    pub name: String,
    pub symbol: String,
    pub asset: Address,
    pub decimals: u32,
    pub decimals_offset: u32,
    pub roles: Roles,
    pub fee_config: FeeConfig,
    pub rate_limits: RateLimits,
    pub tvl_cap: i128,
    pub min_idle_reserve: i128,
    pub timelock_delay: u64,
    pub whitelist_enabled: bool,
}
