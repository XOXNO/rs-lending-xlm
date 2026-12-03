//! The production controller liquidation and spoke usage code
//! (`contracts/controller/src/positions/liquidation/{curve,math,plan,apply}.rs`,
//! `contracts/controller/src/risk/totals.rs`, `contracts/controller/src/spoke_usage.rs`) and the
//! common fixed-point and rate code it calls (`common/src/{math,rates}`),
//! compiled verbatim through `#[path]` includes for extraction to Lean with
//! Charon and Aeneas. Nothing under `common/` or `contracts/` is copied or
//! edited. See `../docs/extraction.md`.
//!
//! The controller files say `common::...` for the common crate and
//! `crate::...` for the controller crate. Both resolve to this crate:
//! `extern crate self as common` makes `common::x` mean `crate::x`, and the
//! modules below are laid out so that both path spellings exist.
#![no_std]
#![allow(dead_code)]

extern crate self as common;
extern crate self as stellar_access;

pub mod ownable;
extern crate self as stellar_contract_utils;

pub mod pausable {
    pub fn when_not_paused(_env: &soroban_sdk::Env) {
        unimplemented!("opaque: Soroban pause check")
    }
}

pub mod constants;
pub mod errors;
pub mod math;
pub mod rates;
#[path = "../../../../common/src/token/receipt.rs"]
pub mod receipt;
pub mod types;
pub mod validation;
#[path = "../../../../contracts/controller/src/config/spoke.rs"]
pub mod spoke_config;

pub mod market_admin_entry;
pub mod market_entry;
pub mod paused_entry;
pub mod markets;
#[path = "../../../../contracts/controller/src/strategies/swap/settlement.rs"]
pub mod router_input;
pub(crate) use router_input as settlement;
#[path = "../../../../contracts/controller/src/strategies/swap/refund.rs"]
mod router_refund;
#[path = "../../../../contracts/controller/src/strategies/swap/validation.rs"]
mod router_validation;
mod routed_strategy;
#[path = "../../../../contracts/controller/src/strategies/multiply.rs"]
pub(crate) mod multiply;
mod routed_swap_effects;
mod migration_inputs;
mod repay_collateral_routes;
pub mod positions;
#[path = "../../../../contracts/controller/src/strategies/flash_inputs.rs"]
mod flash_inputs;
#[path = "../../../../contracts/controller/src/strategies/flash_admission.rs"]
mod flash_admission;
#[path = "../../../../contracts/controller/src/strategies/flash_receipts.rs"]
mod flash_receipts;
#[path = "../../../../contracts/controller/src/strategies/flash_still_open.rs"]
mod flash_still_open;
#[path = "../../../../contracts/controller/src/strategies/flash_position.rs"]
pub(crate) mod flash_position;
pub mod config {
    pub(crate) use crate::spoke_config::require_hub_active;
}
pub mod strategies;
pub(crate) mod migrate_blend;
mod migration_observations;

// Controller modules: `risk/totals.rs` verbatim; the `Context` model; and
// stand-ins (see each file and `../docs/extraction.md`).
pub mod account_store;
#[path = "../../../../contracts/controller/src/account/mode_guard.rs"]
mod account_mode_guard;
pub mod collections;
pub mod context;
pub mod events;
pub mod external;
pub mod payment_legs;
pub mod risk;
#[path = "../../../../contracts/controller/src/spoke_usage.rs"]
pub mod spoke_usage;
pub mod storage;
pub(crate) use storage::protocol;
#[path = "../../../../contracts/controller/src/spec_hooks.rs"]
mod spec_hooks;

// `crate::account` and `crate::payments` are re-export modules: the items are
// defined in `account_store` / `payment_legs` because Aeneas would otherwise
// emit Lean names (`account.f`, `payments.f`) that the functions' own
// parameters named `account` / `payments` shadow.
pub mod account {
    pub(crate) use crate::account_store::{
        cleanup_account_if_empty, create_account_with, is_owner_or_delegate, load_or_create_account,
        remove_account_and_burn_nft, require_owner_or_delegate, AccountGuard, SpokeAdmission,
    };
    pub(crate) use crate::supply_position::{
        update_or_remove_debt_position, update_or_remove_supply_position,
    };
}
pub mod payments {
    pub(crate) use crate::payment_legs::{aggregate_positive_payments, balance_delta_since, refund_controller_balance_delta,
        snapshot_balances, transfer_amount_measured};
}

#[path = "../../../../contracts/controller/src/account/supply_position.rs"]
pub mod supply_position;
