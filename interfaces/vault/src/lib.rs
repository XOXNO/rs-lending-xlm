#![no_std]
//! Constructor and configuration types shared by the vault and its factory.

use soroban_sdk::{contractclient, contracttype, Address, Env, String, Vec};

/// Decides who may enter a vault. The function is the one of the OpenZeppelin
/// `IdentityVerifier`, so a vault accepts such a verifier directly.
#[contractclient(name = "GateClient")]
pub trait Gate {
    /// Fails when `account` is refused.
    fn verify_identity(e: Env, account: Address);
}

/// One controller market. The vault asset is implied.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct MarketId {
    pub hub_id: u32,
    pub spoke_id: u32,
}

/// Fees the curator sets through the timelock.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct FeeConfig {
    /// Annual management fee on assets, in BPS.
    pub mgmt_fee_bps: u32,
    /// Fee on share-price gains above the high-water mark, in BPS.
    pub perf_fee_bps: u32,
    /// Annual growth of the high-water mark, in BPS.
    pub hurdle_rate_bps: u32,
    /// Partner part of the management fee left after the protocol part.
    pub mgmt_partner_bps: u32,
    /// Partner part of the performance fee left after the protocol part.
    pub perf_partner_bps: u32,
    pub exit_fee_bps: u32,
    /// `true` leaves the exit fee to the remaining holders. `false` mints it
    /// to `partner_recipient` as vault shares.
    pub exit_fee_to_vault: bool,
    pub curator_recipient: Address,
    pub partner_recipient: Address,
}

/// Protocol part of the fees. Only the protocol admin changes it.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ProtocolFee {
    /// Part of every management and performance fee, in BPS.
    pub share_bps: u32,
    /// Minimum protocol fee on gains, in BPS, even when the curator fee is lower.
    pub perf_floor_bps: u32,
    pub recipient: Address,
}

/// Values the factory pins on every vault.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct ProtocolConfig {
    pub controller: Address,
    pub admin: Address,
    pub fee: ProtocolFee,
}

/// Net-flow limit in asset units. `cap = 0` means unlimited.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct RateLimit {
    pub cap: i128,
    pub window_secs: u64,
}

/// Net withdrawals allowed per day, as a part of the vault's assets.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct WithdrawLimit {
    /// Part of the total assets, in BPS, from 500 to 2500. `0` means unlimited.
    pub bps: u32,
    /// Asset amount allowed per day even when `bps` gives less. Without it the
    /// last holders of a shrinking vault could never exit in full.
    pub floor: i128,
}

/// Settings the curator or owner changes without delay.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct Settings {
    /// `0` means unlimited.
    pub tvl_cap: i128,
    /// Idle assets that allocations must leave in the vault.
    pub min_idle_reserve: i128,
    pub deposit_limit: RateLimit,
    pub auto_supply_enabled: bool,
    /// Market that receives excess idle assets on deposit.
    pub auto_supply_market: MarketId,
    /// Idle amount above which a deposit supplies the excess.
    pub auto_supply_threshold: i128,
    /// Restricts depositors and share receivers to the whitelist.
    pub whitelist_enabled: bool,
}

/// Parameters the vault deployer chooses.
#[contracttype]
#[derive(Clone, Debug, Eq, PartialEq)]
pub struct VaultParams {
    pub name: String,
    pub symbol: String,
    pub asset: Address,
    /// Share decimals above the asset decimals.
    pub decimals_offset: u32,
    pub owner: Address,
    pub curator: Address,
    pub guardian: Address,
    pub allocators: Vec<Address>,
    pub fees: FeeConfig,
    pub settings: Settings,
    pub withdraw_limit: WithdrawLimit,
    /// Contract that must also admit payers and share receivers. See `Gate`.
    pub gate: Option<Address>,
    pub timelock_delay: u64,
}
