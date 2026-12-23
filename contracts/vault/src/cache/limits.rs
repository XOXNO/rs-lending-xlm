//! Sliding-window rate limits and TVL cap checks on [`VaultCache`].

use soroban_sdk::{panic_with_error, Env};

use crate::cache::VaultCache;
use crate::errors::VaultError;
use crate::storage::BucketLimit;

pub(crate) fn bucket_available(bucket: &BucketLimit, now: u64) -> i128 {
    if bucket.cap == 0 || bucket.window_secs == 0 {
        return i128::MAX;
    }
    let elapsed = now.saturating_sub(bucket.last_update_ts);
    let refilled = (bucket.cap * (elapsed as i128)) / (bucket.window_secs as i128);
    (bucket.available + refilled).min(bucket.cap)
}

fn consume_bucket(env: &Env, bucket: &mut BucketLimit, amount: i128, now: u64) {
    if bucket.cap == 0 || bucket.window_secs == 0 {
        return;
    }
    let avail = bucket_available(bucket, now);
    if amount > avail {
        panic_with_error!(env, VaultError::RateLimitExceeded);
    }
    bucket.available = avail - amount;
    bucket.last_update_ts = now;
}

impl VaultCache {
    pub(crate) fn deposit_available(&mut self) -> i128 {
        let now = self.now;
        bucket_available(&self.rate_limits().deposit, now)
    }

    pub(crate) fn withdraw_available(&mut self) -> i128 {
        let now = self.now;
        bucket_available(&self.rate_limits().withdraw, now)
    }

    pub(crate) fn consume_deposit_limit(&mut self, amount: i128) {
        let env = self.env.clone();
        let now = self.now;
        consume_bucket(&env, &mut self.rate_limits_mut().deposit, amount, now);
    }

    pub(crate) fn consume_withdraw_limit(&mut self, amount: i128) {
        let env = self.env.clone();
        let now = self.now;
        consume_bucket(&env, &mut self.rate_limits_mut().withdraw, amount, now);
    }

    pub(crate) fn check_tvl_cap(&mut self, total_assets: i128, incoming_assets: i128) {
        let tvl_cap = self.config().tvl_cap;
        if tvl_cap > 0 && total_assets + incoming_assets > tvl_cap {
            panic_with_error!(&self.env, VaultError::TvlCapExceeded);
        }
    }
}
