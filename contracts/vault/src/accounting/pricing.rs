//! Conversions and exit quotes. Round amounts owed up and payouts down.
//! Exit fees apply to gross assets before the receiver is paid.
use super::math::scale;
use crate::types::{Amounts, ExitAmounts, Price, State};
use common::{
    constants::{BPS, WAD},
    math::RatioRounding::{self, Ceil, Floor},
};
use soroban_sdk::{Env, I256};
use vault_interface::FeeConfig;

/// Exit fee on `gross` assets, rounded up.
pub(crate) fn exit_fee(e: &Env, fees: &FeeConfig, gross: i128) -> i128 {
    scale(e, Ceil, gross, fees.exit_fee_bps.into(), BPS)
}

/// Smallest gross amount that pays `net` after the exit fee.
pub(crate) fn gross_up(e: &Env, fees: &FeeConfig, net: i128) -> i128 {
    scale(e, Ceil, net, BPS, BPS - i128::from(fees.exit_fee_bps))
}

impl Price {
    pub(crate) fn to_shares(&self, e: &Env, rounding: RatioRounding, assets: i128) -> i128 {
        scale(e, rounding, assets, self.shares, self.assets)
    }

    pub(crate) fn to_assets(&self, e: &Env, rounding: RatioRounding, shares: i128) -> i128 {
        scale(e, rounding, shares, self.assets, self.shares)
    }

    /// A withdrawal fixes the net payout and rounds the shares owed up.
    pub(crate) fn withdraw_amounts(&self, e: &Env, fees: &FeeConfig, net: i128) -> ExitAmounts {
        let gross = gross_up(e, fees, net);
        ExitAmounts {
            gross,
            net,
            shares: self.to_shares(e, Ceil, gross),
        }
    }

    /// A redemption fixes the share burn and rounds the gross payout down.
    pub(crate) fn redeem_amounts(&self, e: &Env, fees: &FeeConfig, shares: i128) -> ExitAmounts {
        let gross = self.to_assets(e, Floor, shares);
        ExitAmounts {
            gross,
            net: gross - exit_fee(e, fees, gross),
            shares,
        }
    }
}

pub(crate) const NO_EXIT: Amounts = Amounts {
    assets: 0,
    shares: 0,
};

impl Price {
    pub(crate) fn max_exit(
        &self,
        e: &Env,
        fees: &FeeConfig,
        balance: i128,
        limit: i128,
    ) -> Amounts {
        let full = self.redeem_amounts(e, fees, balance).net;
        if full == 0 || limit == 0 {
            return NO_EXIT;
        }
        if full <= limit {
            return Amounts {
                assets: full,
                shares: balance,
            };
        }

        // The withdrawal quote is the fewest shares that pay at least the limit.
        // If a whole share overshoots, the preceding share count gives the best
        // attainable redemption. Quote it again to avoid burning extra shares
        // for the same payout. A withdrawal can still pay the exact limit.
        let required = self.withdraw_amounts(e, fees, limit).shares;
        let shares = if self.redeem_amounts(e, fees, required).net > limit {
            let net = self.redeem_amounts(e, fees, required - 1).net;
            self.withdraw_amounts(e, fees, net).shares
        } else {
            required
        };
        Amounts {
            assets: limit,
            shares,
        }
    }
}

impl Price {
    /// One WAD per virtual share bundle at inception. The numerator fits
    /// in 256 bits even at the largest offset and asset balance.
    pub(super) fn mark(&self, e: &Env, s: &State) -> I256 {
        I256::from_i128(e, WAD * s.virtual_shares)
            .mul(&I256::from_i128(e, self.assets))
            .div(&I256::from_i128(e, self.shares))
    }
}
