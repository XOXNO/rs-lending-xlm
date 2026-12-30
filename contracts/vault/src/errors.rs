//! Vault errors.

use soroban_sdk::contracterror;

#[contracterror]
#[derive(Copy, Clone, Debug, Eq, PartialEq)]
#[repr(u32)]
pub enum VaultError {
    Unauthorized = 901,
    InvalidConfig = 902,
    /// The amount, or its converted counterpart, is not positive.
    InvalidAmount = 903,
    MathOverflow = 904,
    DepositsPaused = 905,
    WithdrawalsPaused = 906,
    NotWhitelisted = 907,
    TvlCapExceeded = 908,
    RateLimitExceeded = 909,
    /// Idle assets and every reachable market cannot pay the withdrawal.
    InsufficientLiquidity = 910,
    MarketNotFound = 911,
    MarketNotEmpty = 912,
    SupplyCapExceeded = 913,
    MinIdleReserveBreached = 914,
    InvalidQueue = 915,
    /// Markets, allocators, or pending actions are at their maximum count.
    LimitReached = 916,
    ActionNotFound = 917,
    TimelockNotElapsed = 918,
    /// A market the vault is exposed to has a backing shortfall.
    MarketNotBacked = 919,
    /// The controller refused a supply or a withdrawal.
    MarketRejected = 920,
    /// Too little withdrawal-pause budget is left to start a pause.
    PauseBudgetLow = 921,
    Slippage = 922,
}
