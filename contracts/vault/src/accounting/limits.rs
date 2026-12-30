//! Net-flow rate limits. A bucket refills from zero to `cap` in one window. A
//! flow takes from its own bucket and adds to the opposite one, so a deposit
//! followed by a withdrawal cannot use up the limit of other holders. A level
//! above `cap` falls back toward `cap` over one window.

use common::math::RatioRounding::Floor;
use soroban_sdk::{assert_with_error, Env};
use vault_interface::{RateLimit, WithdrawLimit};

use crate::accounting::math::scale;
use crate::constants::WITHDRAW_WINDOW_SECS;
use crate::errors::VaultError;
use crate::types::Bucket;

/// Withdrawal limit of a vault that holds `total` assets. A flow passes the
/// total from before it, so a deposit cannot speed up the refill in one step.
pub(crate) fn exit_limit(e: &Env, limit: &WithdrawLimit, total: i128) -> RateLimit {
    let cap = match limit.bps {
        0 => 0,
        bps => crate::accounting::math::bps_floor(e, total, bps).max(limit.floor),
    };
    RateLimit {
        cap,
        window_secs: WITHDRAW_WINDOW_SECS,
    }
}

impl Bucket {
    /// Full for every limit, because the last update is more than one window ago.
    pub(crate) const FULL: Self = Self {
        available: 0,
        updated_ts: 0,
    };

    pub(crate) fn full(e: &Env, limit: &RateLimit) -> Self {
        Self {
            available: limit.cap,
            updated_ts: e.ledger().timestamp(),
        }
    }

    pub(crate) fn level(&self, e: &Env, limit: &RateLimit) -> i128 {
        if limit.cap == 0 {
            return i128::MAX;
        }
        let elapsed = e.ledger().timestamp().saturating_sub(self.updated_ts);
        if elapsed >= limit.window_secs {
            return limit.cap;
        }
        let part = |amount| scale(e, Floor, amount, elapsed.into(), limit.window_secs.into());
        if self.available < limit.cap {
            self.available
                .saturating_add(part(limit.cap))
                .min(limit.cap)
        } else {
            self.available - part(self.available - limit.cap)
        }
    }

    /// Level to start `new` with. A changed limit must not give back what the
    /// holders already used.
    pub(crate) fn carried(&self, e: &Env, old: &RateLimit, new: &RateLimit) -> Self {
        Self {
            available: self.level(e, old).min(new.cap),
            updated_ts: e.ledger().timestamp(),
        }
    }

    pub(crate) fn take(&mut self, e: &Env, limit: &RateLimit, amount: i128) {
        let level = self.level(e, limit);
        assert_with_error!(e, amount <= level, VaultError::RateLimitExceeded);
        self.set(e, limit, level - amount);
    }

    pub(crate) fn give(&mut self, e: &Env, limit: &RateLimit, amount: i128) {
        self.set(e, limit, self.level(e, limit).saturating_add(amount));
    }

    fn set(&mut self, e: &Env, limit: &RateLimit, available: i128) {
        if limit.cap > 0 {
            self.available = available;
            self.updated_ts = e.ledger().timestamp();
        }
    }
}
