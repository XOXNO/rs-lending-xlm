//! Share-to-asset conversions and dirty-tracked share supply mint/burn.

use soroban_sdk::{panic_with_error, Address};

use crate::cache::VaultCache;
use crate::errors::VaultError;
use crate::guards::{require_nonneg, require_positive};
use crate::ops::{scale_ceil, scale_floor};
use crate::storage::{get_balance, set_balance};

#[inline]
fn virtual_offset(decimals_offset: u32) -> i128 {
    10_i128.pow(decimals_offset)
}

impl VaultCache {
    pub(crate) fn convert_to_shares(&mut self, assets: i128, total_assets: i128) -> i128 {
        require_nonneg(&self.env, assets, VaultError::ZeroAmount);
        let total_supply = self.token_meta().total_supply;
        let offset = self.config().decimals_offset;
        scale_floor(
            &self.env,
            assets,
            total_supply + virtual_offset(offset),
            total_assets + 1,
        )
    }

    pub(crate) fn convert_to_assets(&mut self, shares: i128, total_assets: i128) -> i128 {
        require_nonneg(&self.env, shares, VaultError::ZeroAmount);
        let total_supply = self.token_meta().total_supply;
        let offset = self.config().decimals_offset;
        scale_floor(
            &self.env,
            shares,
            total_assets + 1,
            total_supply + virtual_offset(offset),
        )
    }

    pub(crate) fn preview_mint(&mut self, shares: i128, total_assets: i128) -> i128 {
        require_nonneg(&self.env, shares, VaultError::ZeroAmount);
        let total_supply = self.token_meta().total_supply;
        let offset = self.config().decimals_offset;
        scale_ceil(
            &self.env,
            shares,
            total_assets + 1,
            total_supply + virtual_offset(offset),
        )
    }

    pub(crate) fn preview_withdraw(&mut self, assets: i128, total_assets: i128) -> i128 {
        require_nonneg(&self.env, assets, VaultError::ZeroAmount);
        let total_supply = self.token_meta().total_supply;
        let offset = self.config().decimals_offset;
        scale_ceil(
            &self.env,
            assets,
            total_supply + virtual_offset(offset),
            total_assets + 1,
        )
    }

    pub(crate) fn mint_shares(&mut self, to: &Address, shares: i128) {
        require_positive(&self.env, shares, VaultError::ZeroShares);
        let bal = get_balance(&self.env, to);
        set_balance(&self.env, to, bal + shares);
        self.token_meta_mut().total_supply += shares;
    }

    pub(crate) fn mint_fee_shares(&mut self, recipient: &Address, shares: i128) {
        if shares > 0 {
            self.mint_shares(recipient, shares);
        }
    }

    pub(crate) fn burn_shares(&mut self, from: &Address, shares: i128) {
        require_positive(&self.env, shares, VaultError::ZeroShares);
        let bal = get_balance(&self.env, from);
        if bal < shares {
            panic_with_error!(&self.env, VaultError::InsufficientBalance);
        }
        set_balance(&self.env, from, bal - shares);
        self.token_meta_mut().total_supply -= shares;
    }
}
