//! Bounds of the vault configuration, and time units of the fees.

use common::constants::{BPS, MILLISECONDS_PER_YEAR, MS_PER_SECOND};
use vault_interface::RateLimit;

pub const MAX_MARKETS: u32 = 8;
pub const MAX_ALLOCATORS: u32 = 4;
pub const MAX_PENDING_ACTIONS: u32 = 16;
/// The `short-timelock` feature lowers this to one minute for the end-to-end
/// build only, so a live network run can execute an action. No deploy or
/// release artifact enables that feature.
#[cfg(not(feature = "short-timelock"))]
pub const MIN_TIMELOCK_SECS: u64 = 86_400;
#[cfg(feature = "short-timelock")]
pub const MIN_TIMELOCK_SECS: u64 = 60;
pub const MAX_TIMELOCK_SECS: u64 = 30 * 86_400;
/// Withdrawal pauses share 14 days, which refill over 90 days of open
/// withdrawals. A pause ends when the budget does, so no role can chain pauses.
pub const PAUSE_BUDGET: RateLimit = RateLimit {
    cap: 14 * 86_400,
    window_secs: 90 * 86_400,
};
/// Budget needed to start a pause. After the budget runs out, it takes more
/// than six days of open withdrawals to refill this much.
pub const MIN_PAUSE_BUDGET_SECS: i128 = 86_400;
/// Range of a withdrawal limit, as a part of the vault's assets per day.
pub const MIN_WITHDRAW_LIMIT_BPS: u32 = 500;
pub const MAX_WITHDRAW_LIMIT_BPS: u32 = 2_500;
pub const WITHDRAW_WINDOW_SECS: u64 = 86_400;
/// The virtual shares are `10^offset`. A small offset weakens the defence
/// against share-price inflation by donation, and makes one share coarse.
pub const MIN_DECIMALS_OFFSET: u32 = 6;
pub const MAX_DECIMALS_OFFSET: u32 = 10;

pub(crate) const MAX_MGMT_FEE_BPS: u32 = 500;
pub(crate) const MAX_PERF_FEE_BPS: u32 = 3_000;
pub(crate) const MAX_EXIT_FEE_BPS: u32 = 100;
pub(crate) const MAX_HURDLE_BPS: u32 = 5_000;

pub(crate) const YEAR_SECS: u64 = MILLISECONDS_PER_YEAR / MS_PER_SECOND;
pub(crate) const YEAR_BPS: i128 = BPS * YEAR_SECS as i128;
