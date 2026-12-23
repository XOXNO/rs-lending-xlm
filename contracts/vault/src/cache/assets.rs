//! Asset accounting, controller supply/withdraw legs, and liquidity waterfall.

use common::math::fp::Ray;
use common::types::HubAssetKey;
use controller_interface::ControllerClient;
use pool_interface::LiquidityPoolClient;
use soroban_sdk::{panic_with_error, token::TokenClient, vec, Address, Vec};

use crate::cache::VaultCache;
use crate::errors::VaultError;
use crate::ops::authorize_supply_transfer;

impl VaultCache {
    pub(crate) fn pool_address(&mut self) -> Address {
        if let Some(ref addr) = self.pool_address {
            return addr.clone();
        }
        let ctrl_addr = self.config().controller.clone();
        let addr = ControllerClient::new(&self.env, &ctrl_addr).get_pool_address();
        self.pool_address = Some(addr.clone());
        addr
    }

    pub(crate) fn idle_assets(&mut self) -> i128 {
        if let Some(idle) = self.idle_assets {
            return idle;
        }
        let asset = self.config().asset.clone();
        let bal = TokenClient::new(&self.env, &asset).balance(&self.env.current_contract_address());
        self.idle_assets = Some(bal);
        bal
    }

    pub(crate) fn deployed_assets(&mut self) -> i128 {
        let cfg = self.config().clone();
        let ctrl = ControllerClient::new(&self.env, &cfg.controller);
        let markets = self.markets().clone();
        let accounts = self.spoke_accounts().clone();
        let mut total: i128 = 0;

        for slot in markets.iter() {
            if let Some(account_id) = accounts.get(slot.spoke_id) {
                let key = HubAssetKey {
                    hub_id: slot.hub_id,
                    asset: cfg.asset.clone(),
                };
                total += ctrl.get_collateral_amount(&account_id, &key);
            }
        }
        total
    }

    pub(crate) fn total_assets(&mut self) -> i128 {
        self.idle_assets() + self.deployed_assets()
    }

    pub(crate) fn market_collateral(&mut self, spoke_id: u32, hub_id: u32) -> i128 {
        let account_id = self.spoke_accounts().get(spoke_id).unwrap_or(0);
        if account_id == 0 {
            return 0;
        }
        let cfg = self.config().clone();
        ControllerClient::new(&self.env, &cfg.controller).get_collateral_amount(
            &account_id,
            &HubAssetKey {
                hub_id,
                asset: cfg.asset,
            },
        )
    }

    pub(crate) fn supply_to_market(&mut self, hub_id: u32, spoke_id: u32, amount: i128) {
        let cfg = self.config().clone();
        let pool_addr = self.pool_address();
        let existing_id = self.spoke_accounts().get(spoke_id).unwrap_or(0);

        authorize_supply_transfer(&self.env, &cfg.asset, &pool_addr, amount);
        let key = HubAssetKey {
            hub_id,
            asset: cfg.asset,
        };
        let new_id = ControllerClient::new(&self.env, &cfg.controller).supply(
            &self.env.current_contract_address(),
            &existing_id,
            &spoke_id,
            &vec![&self.env, (key, amount)],
        );
        if existing_id == 0 {
            self.spoke_accounts_mut().set(spoke_id, new_id);
        }
        self.invalidate_idle();
    }

    pub(crate) fn withdraw_from_market(
        &mut self,
        hub_id: u32,
        spoke_id: u32,
        account_id: u64,
        amount: i128,
    ) -> i128 {
        let cfg = self.config().clone();
        let ctrl = ControllerClient::new(&self.env, &cfg.controller);
        let key = HubAssetKey {
            hub_id,
            asset: cfg.asset,
        };
        let res: Vec<(HubAssetKey, i128)> = ctrl.withdraw(
            &self.env.current_contract_address(),
            &account_id,
            &vec![&self.env, (key, amount)],
            &None,
        );
        let withdrawn = res.get(0).map(|x| x.1).unwrap_or(0);
        if !ctrl.account_exists(&account_id) {
            self.spoke_accounts_mut().remove(spoke_id);
        }
        self.invalidate_idle();
        withdrawn
    }

    pub(crate) fn ensure_liquidity(&mut self, needed: i128) {
        let current_idle = self.idle_assets();
        if current_idle >= needed {
            return;
        }

        let mut shortfall = needed - current_idle;
        let cfg = self.config().clone();
        let pool_addr = self.pool_address();
        let pool = LiquidityPoolClient::new(&self.env, &pool_addr);
        let markets = self.markets().clone();

        for slot in markets.iter() {
            if shortfall <= 0 {
                break;
            }
            let account_id = match self.spoke_accounts().get(slot.spoke_id) {
                Some(id) if id > 0 => id,
                _ => continue,
            };
            let supplied = self.market_collateral(slot.spoke_id, slot.hub_id);
            if supplied <= 0 {
                continue;
            }
            let key = HubAssetKey {
                hub_id: slot.hub_id,
                asset: cfg.asset.clone(),
            };
            let reserves = pool.get_reserves(&key);
            if reserves <= 0 {
                continue;
            }
            let pull = shortfall.min(supplied).min(reserves);
            if pull <= 0 {
                continue;
            }
            let withdrawn =
                self.withdraw_from_market(slot.hub_id, slot.spoke_id, account_id, pull);
            shortfall = shortfall.saturating_sub(withdrawn);
        }

        if self.idle_assets() < needed {
            panic_with_error!(&self.env, VaultError::InsufficientLiquidity);
        }
    }

    pub(crate) fn require_markets_backed(&mut self) {
        let cfg = self.config().clone();
        let markets = self.markets().clone();
        let pool_addr = self.pool_address();
        let pool = LiquidityPoolClient::new(&self.env, &pool_addr);
        let mut checked_hubs: Vec<u32> = Vec::new(&self.env);

        for slot in markets.iter() {
            if checked_hubs.contains(slot.hub_id) {
                continue;
            }
            if self.market_collateral(slot.spoke_id, slot.hub_id) <= 0 {
                continue;
            }
            checked_hubs.push_back(slot.hub_id);

            let key = HubAssetKey {
                hub_id: slot.hub_id,
                asset: cfg.asset.clone(),
            };
            let sync = pool.get_sync_data(&key);
            let claims = Ray::from(sync.state.supplied)
                .mul_floor(&self.env, Ray::from(sync.state.supply_index));
            let debt = Ray::from(sync.state.borrowed)
                .mul_ceil(&self.env, Ray::from(sync.state.borrow_index));
            if claims > debt {
                let uncovered = claims
                    .checked_sub(&self.env, debt)
                    .to_asset_floor(&self.env, sync.params.asset_decimals);
                if uncovered > sync.state.cash {
                    panic_with_error!(&self.env, VaultError::PoolInsolvent);
                }
            }
        }
    }
}
