//! Continuous AUM management fee and hurdle-protected HWM performance fee accrual.

use common::constants::{BPS, MILLISECONDS_PER_YEAR, MS_PER_SECOND, RAY};
use common::math::fp::Ray;
use soroban_sdk::Env;

use crate::cache::VaultCache;
use crate::events;
use crate::ops::{bps_floor, scale_floor};
use crate::storage::FeeConfig;

fn compute_mgmt_fee(
    env: &Env,
    total_assets: i128,
    fee_cfg: &FeeConfig,
    dt_ms: i128,
    year_ms_bps: i128,
) -> i128 {
    if fee_cfg.mgmt_fee_bps == 0 {
        return 0;
    }
    let mgmt = scale_floor(
        env,
        total_assets,
        (fee_cfg.mgmt_fee_bps as i128) * dt_ms,
        year_ms_bps,
    );
    mgmt.min(total_assets - 1)
}

fn compute_effective_hwm(
    env: &Env,
    hwm_pps_ray: i128,
    fee_cfg: &FeeConfig,
    dt_ms: i128,
    year_ms_bps: i128,
) -> i128 {
    if fee_cfg.hurdle_rate_bps == 0 {
        return hwm_pps_ray;
    }
    let growth = scale_floor(
        env,
        hwm_pps_ray,
        (fee_cfg.hurdle_rate_bps as i128) * dt_ms,
        year_ms_bps,
    );
    hwm_pps_ray + growth
}

fn compute_perf_fee(
    env: &Env,
    assets_after_mgmt: i128,
    total_supply: i128,
    effective_hwm: i128,
    fee_cfg: &FeeConfig,
) -> (i128, i128, bool) {
    let pps_ray = Ray::from(assets_after_mgmt)
        .div_floor(env, Ray::from(total_supply))
        .raw();
    if pps_ray <= effective_hwm {
        return (0, 0, false);
    }
    let excess_assets = scale_floor(env, pps_ray - effective_hwm, total_supply, RAY);
    let curator_perf = bps_floor(env, excess_assets, fee_cfg.perf_fee_bps);
    let proto_floor = bps_floor(env, excess_assets, fee_cfg.protocol_perf_fee_bps);
    let gross_perf = curator_perf.max(proto_floor).min(assets_after_mgmt - 1);
    (gross_perf, proto_floor.min(gross_perf), true)
}

impl VaultCache {
    fn distribute_fee_shares(
        &mut self,
        total_shares: i128,
        proto_shares: i128,
        partner_bps: u32,
        fee_cfg: &FeeConfig,
    ) {
        let rem = total_shares - proto_shares;
        let partner_shares = bps_floor(&self.env, rem, partner_bps);
        let curator_shares = rem - partner_shares;

        self.mint_fee_shares(&fee_cfg.protocol_recipient, proto_shares);
        self.mint_fee_shares(&fee_cfg.partner_recipient, partner_shares);
        self.mint_fee_shares(&fee_cfg.curator_recipient, curator_shares);
    }

    fn split_and_mint_fees(
        &mut self,
        total_assets: i128,
        total_supply: i128,
        mgmt_assets: i128,
        perf_assets: i128,
        proto_floor_perf: i128,
        fee_cfg: &FeeConfig,
    ) -> (i128, i128) {
        let total_fee_assets = mgmt_assets + perf_assets;
        if total_fee_assets <= 0 || total_assets <= total_fee_assets {
            return (0, 0);
        }

        let denom = total_assets - total_fee_assets;
        let mgmt_shares = scale_floor(&self.env, mgmt_assets, total_supply, denom);
        let perf_shares = scale_floor(&self.env, perf_assets, total_supply, denom);

        if mgmt_shares > 0 {
            let proto_mgmt = bps_floor(&self.env, mgmt_shares, fee_cfg.protocol_share_bps);
            self.distribute_fee_shares(mgmt_shares, proto_mgmt, fee_cfg.mgmt_partner_bps, fee_cfg);
        }

        if perf_shares > 0 {
            let proto_by_share = bps_floor(&self.env, perf_shares, fee_cfg.protocol_share_bps);
            let proto_by_floor = if perf_assets > 0 {
                scale_floor(&self.env, perf_shares, proto_floor_perf, perf_assets)
            } else {
                0
            };
            let proto_perf = proto_by_share.max(proto_by_floor).min(perf_shares);
            self.distribute_fee_shares(perf_shares, proto_perf, fee_cfg.perf_partner_bps, fee_cfg);
        }

        (mgmt_shares, perf_shares)
    }

    fn update_hwm(&mut self, total_assets: i128, effective_hwm: i128, beat_hwm: bool, hurdle_bps: u32) {
        let total_supply = self.token_meta().total_supply;
        let now = self.now;
        let env = self.env.clone();

        let state = self.fee_state_mut();
        state.last_accrual_ts = now;
        if beat_hwm && total_supply > 0 {
            state.hwm_pps_ray = Ray::from(total_assets)
                .div_floor(&env, Ray::from(total_supply))
                .raw();
        } else if hurdle_bps > 0 {
            state.hwm_pps_ray = effective_hwm;
        }
    }

    /// Accrues management and hurdle-protected HWM performance fees using `common` RAY/BPS math.
    pub(crate) fn accrue_fees(&mut self, total_assets: i128) {
        let now = self.now;
        let last_ts = self.fee_state().last_accrual_ts;
        if now <= last_ts {
            return;
        }

        let total_supply = self.token_meta().total_supply;
        if total_supply == 0 || total_assets <= 0 {
            let decimals_offset = self.config().decimals_offset;
            let state = self.fee_state_mut();
            state.last_accrual_ts = now;
            if total_supply == 0 {
                state.hwm_pps_ray = RAY / 10_i128.pow(decimals_offset);
            }
            return;
        }

        let fee_cfg = self.fee_config().clone();
        let hwm_pps_ray = self.fee_state().hwm_pps_ray;
        let dt_ms = ((now - last_ts) as i128) * (MS_PER_SECOND as i128);
        let year_ms_bps = BPS * (MILLISECONDS_PER_YEAR as i128);

        let pre_mgmt_pps_ray = Ray::from(total_assets)
            .div_floor(&self.env, Ray::from(total_supply))
            .raw();
        let mgmt_assets = if pre_mgmt_pps_ray < hwm_pps_ray {
            0
        } else {
            compute_mgmt_fee(&self.env, total_assets, &fee_cfg, dt_ms, year_ms_bps)
        };
        let effective_hwm =
            compute_effective_hwm(&self.env, hwm_pps_ray, &fee_cfg, dt_ms, year_ms_bps);
        let (perf_assets, proto_floor_perf, beat_hwm) = compute_perf_fee(
            &self.env,
            total_assets - mgmt_assets,
            total_supply,
            effective_hwm,
            &fee_cfg,
        );

        let (mgmt_shares, perf_shares) = self.split_and_mint_fees(
            total_assets,
            total_supply,
            mgmt_assets,
            perf_assets,
            proto_floor_perf,
            &fee_cfg,
        );

        self.update_hwm(total_assets, effective_hwm, beat_hwm, fee_cfg.hurdle_rate_bps);
        let new_hwm = self.fee_state().hwm_pps_ray;
        events::emit_fees_accrued(&self.env, mgmt_shares, perf_shares, new_hwm);
    }
}
