//! KLend cTokens and KVault shares use the same Q60 exchange math.
//! Keep the fractional numerator until the final rounding step.
use super::idle;
use crate::{accounting::math::scale, guards::require_accepted, State};
use common::math::RatioRounding::{self, Ceil, Floor};
use soroban_sdk::{token::TokenClient, Address, BytesN, Env};

pub(super) const Q60: i128 = 1 << 60;

pub(super) fn balance(e: &Env, token: &Address, hash: &BytesN<32>) -> i128 {
    super::require_pinned(e, token, hash);
    let held = TokenClient::new(e, token).balance(&e.current_contract_address());
    require_accepted(e, held >= 0);
    held
}

/// Total assets in Q60 and the corresponding whole receipt supply.
pub(crate) struct Rate {
    pub(super) assets_sf: i128,
    pub(super) issued: i128,
}

impl Rate {
    pub(super) fn assets(&self, e: &Env, shares: i128) -> i128 {
        scale(e, Floor, shares, self.assets_sf, self.issued * Q60)
    }

    pub(super) fn shares(&self, e: &Env, rounding: RatioRounding, assets: i128) -> i128 {
        scale(e, rounding, assets, self.issued * Q60, self.assets_sf)
    }

    /// The first burn that would pay limit + 1 is too large. Burn one fewer.
    pub(super) fn withdrawable_assets(&self, e: &Env, assets: i128, limit: i128) -> i128 {
        if limit >= assets {
            assets
        } else {
            self.assets(e, self.shares(e, Ceil, limit + 1) - 1)
        }
    }

    /// A full exit must also burn any fraction worth less than one asset unit.
    fn burn(&self, e: &Env, held: i128, amount: i128) -> i128 {
        require_accepted(e, held <= self.issued);
        if amount >= self.assets(e, held) {
            held
        } else {
            self.shares(e, Ceil, amount)
        }
    }

    pub(super) fn withdrawal(&self, e: &Env, s: &State, held: i128, amount: i128) -> Withdrawal {
        let shares = self.burn(e, held, amount);
        Withdrawal {
            shares,
            payout: self.assets(e, shares),
            held,
            cash: idle(e, s),
        }
    }
}

pub(super) struct Withdrawal {
    pub shares: i128,
    pub payout: i128,
    held: i128,
    cash: i128,
}

impl Withdrawal {
    /// After a successful call, the decoded payout and both balance deltas
    /// must agree. A provider rejection is handled before reaching this point.
    pub fn verify(self, e: &Env, s: &State, paid: Option<u64>, remaining: impl FnOnce() -> i128) {
        require_accepted(
            e,
            paid.map(i128::from) == Some(self.payout)
                && idle(e, s) - self.cash == self.payout
                && self.held - remaining() == self.shares,
        );
    }
}

#[cfg(test)]
#[path = "../../tests/receipts.rs"]
mod tests;
