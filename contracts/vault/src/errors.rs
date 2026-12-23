//! Vault contract error codes.

use soroban_sdk::contracterror;

#[contracterror]
#[derive(Copy, Clone, Debug, Eq, PartialEq, PartialOrd, Ord)]
#[repr(u32)]
pub enum VaultError {
    AlreadyInitialized = 1,
    Unauthorized = 2,
    ZeroAmount = 3,
    ZeroShares = 4,
    ZeroAssets = 5,
    DepositsPaused = 6,
    NotWhitelisted = 7,
    TvlCapExceeded = 8,
    RateLimitExceeded = 9,
    InsufficientLiquidity = 10,
    InsufficientBalance = 11,
    InsufficientAllowance = 12,
    MarketNotFound = 13,
    MarketDisabled = 14,
    MarketAlreadyExists = 15,
    TooManyMarkets = 16,
    TooManyAllocators = 17,
    SupplyCapExceeded = 18,
    MinIdleReserveBreached = 19,
    InvalidQueue = 20,
    MarketNotEmpty = 21,
    ActionNotFound = 22,
    TimelockNotElapsed = 23,
    FeeTooHigh = 24,
    InvalidSweepToken = 25,
    MathOverflow = 26,
    InvalidConfig = 27,
    PoolInsolvent = 28,
    WithdrawalsPaused = 29,
}
