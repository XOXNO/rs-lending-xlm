#!/usr/bin/env bash
# Re-extracts the controller liquidation, risk and cap code to Lean.
# Usage: AENEAS_HOME=/path/to/aeneas-release ./extract.sh
# Charon is started only from the functions below (and translates what they
# call); see ../docs/extraction.md for the stand-ins and the opaque items.
set -euo pipefail
cd "$(dirname "$0")"
: "${AENEAS_HOME:?set AENEAS_HOME to the unpacked Aeneas release}"
# risk/totals.rs is generated from production (one fn-pointer substitution).
if [ "${AENEAS_CHECK_TOTALS:-0}" = 1 ]; then
  ./gen_totals.py --check
else
  ./gen_totals.py
fi
M=crate::positions::liquidation::math
A=crate::positions::liquidation::apply
START=(
  crate::positions::supply_entry::supply
  crate::positions::recipient::require_external_recipient
  crate::positions::repay_entry::process_repay
  crate::positions::withdraw_entry::process_withdraw
  crate::market_admin_entry::create_liquidity_pool
  crate::market_admin_entry::force_socialize_bad_debt
  crate::market_admin_entry::upgrade_liquidity_pool_params
  crate::market_entry::claim_revenue
  crate::market_entry::update_indexes
  crate::paused_entry::borrow
  crate::positions::liquidation::process_liquidation
  crate::positions::liquidation::process_clean_bad_debt
  crate::positions::liquidation::process_force_socialize_bad_debt
  crate::paused_entry::flash_loan
  crate::paused_entry::flash_position
  crate::paused_entry::multiply
  crate::paused_entry::swap_debt
  crate::paused_entry::swap_collateral
  crate::paused_entry::repay_debt_with_collateral
  crate::paused_entry::migrate_from_blend
  crate::paused_entry::update_account_threshold
  crate::markets::claim_revenue
  crate::flash_inputs
  crate::flash_admission
  crate::account_mode_guard::require_matching_position_mode
  crate::flash_receipts
  crate::flash_still_open::require_flash_position_still_open
  crate::markets::update_indexes
  crate::markets::recapitalize
  crate::router_input::remaining_router_input
  crate::router_refund::refund_router_input
  crate::routed_strategy::swap_tokens_or_passthrough
  crate::migration_inputs::validate_migration_request
  crate::migration_inputs::require_unique_debt_assets
  crate::repay_collateral_routes::settle_collateral_debt
  crate::repay_collateral_routes::close_repaid_position
  crate::router_validation
  crate::validation::liquidation_curve::validate_liquidation_curve
  crate::spoke_config::add_spoke
  crate::spoke_config::require_hub_active
  crate::spoke_config::remove_spoke
  crate::spoke_config::set_spoke_liquidation_curve
  crate::supply_position::supply_position_row
  crate::receipt::checked_receipt
  crate::rates::value::position_value
  crate::rates::value::position_value_floor
  crate::rates::value::position_value_ceil
  crate::math::fp::Bps::apply_to_wad_floor
  crate::positions::liquidation::curve::is_socializable_bad_debt
  crate::positions::liquidation::curve::calculate_linear_bonus_with_target
  crate::positions::liquidation::curve::max_bonus_for_threshold
  crate::positions::liquidation::curve::max_hf_preserving_bonus_bps
  crate::positions::liquidation::curve::estimate_liquidation_amount
  $M::split_seized_shares
  $M::sum_repaid_usd
  $M::scale_seizures_to_received
  $M::calculate_seized_collateral
  $M::calculate_repayment_amounts
  $M::get_account_bonus_params
  $M::normalize_repayment_plan
  $M::release_unbacked_repayment
  $M::calculate_seizure_proportions
  $M::process_excess_payment
  crate::positions::liquidation::plan::build_liquidation_plan
  $A::apply_liquidation_repayments
  $A::apply_liquidation_seizures
  $A::apply_liquidation_share_credit
  crate::positions::liquidation::receiver_guards
  $A::credited_shares
  $A::share_credit_update
  $A::check_bad_debt_after_liquidation
  crate::positions::withdraw_settlement::prepare_withdraw_merge
  crate::positions::withdraw_settlement::finish_withdraw_merge
  crate::risk::position_params::favors_liquidator
  crate::risk::position_params::clears_refresh_health_gate
  crate::risk::position_params::refresh_listed_supply_params
  crate::risk::validation::require_post_pool_risk_gates
  crate::risk::totals::calculate_account_risk_totals
  crate::risk::totals::calculate_ltv_collateral_wad
  crate::risk::totals::sum_debt_usd
  crate::spoke_usage::entry_usage_row
  crate::spoke_usage::exit_usage_row
  crate::spoke_usage::enforce_spoke_cap
)
# Kept opaque: host/storage/cross-contract effects, modelled in FunsExternal.lean.
OPAQUE=(
  aeneas_soroban_shim::Env
  aeneas_soroban_shim::Storage
  aeneas_soroban_shim::Instance
  crate::storage::try_get_pool
  crate::external::pool::pool_create_market_call
  crate::external::pool::pool_update_params_call
  aeneas_soroban_shim::empty_env
  crate::pausable::when_not_paused
  crate::external::pool::pool_borrow_call
  crate::strategies::borrow_into_controller
  crate::storage::is_blend_pool_approved
  crate::external::blend
  crate::migration_observations::observe_balance
  crate::flash_position::invoke_receiver
  aeneas_soroban_shim::Bytes
  crate::storage::is_flash_loan_ongoing
  crate::storage::set_flash_loan_ongoing
  crate::external::pool::pool_flash_loan_call
  crate::storage::renew_controller_instance
  crate::storage::set_supply_positions
  crate::storage::set_debt_positions
  crate::storage::renew_user_account
  crate::storage::set_account_meta
  'crate::external::position_nft::_::mint'
  crate::account_store::require_mode_match
  crate::storage::try_get_account_meta
  crate::storage::protocol::try_get_position_nft
  'crate::external::position_nft::_::try_owner_of'
  crate::storage::get_supply_positions
  crate::storage::get_debt_positions
  crate::storage::get_position_manager
  crate::storage::get_delegates
  crate::storage::get_position_limits
  crate::risk::restamp_listed_supply_ltv
  crate::storage::try_get_accumulator
  crate::payment_legs::balance_delta_since
  crate::routed_strategy::swap_tokens
  crate::routed_swap_effects::withdraw_collateral_to_controller
  crate::migration_inputs::storage::is_blend_pool_approved
  crate::repay_collateral_routes::net_settle_collateral_against_debt
  crate::repay_collateral_routes::execute_withdraw_all
  crate::external::pool::pool_claim_revenue_call
  crate::external::pool::pool_recapitalize_call
  crate::external::pool::pool_update_indexes_call
  'aeneas_soroban_shim::_::current_contract_address'
  aeneas_soroban_shim::token
  crate::storage::get_min_borrow_collateral_usd_wad
  'crate::context::_::cached_pool_sync_data'
  crate::external::pool::pool_supply_call
  'crate::context::_::fetch_prices'
  'crate::context::_::persist_spoke_usage'
  'crate::context::_::emit_position_batch'
  crate::storage::increment_spoke_id
  crate::storage::get_spoke
  crate::storage::get_hub
  crate::storage::set_spoke
  'crate::events::_::publish'
  'crate::context::_::load_markets'
  'crate::context::_::cached_pool_address'
  'crate::context::_::require_spoke_asset'
  'crate::context::_::require_hub_active'
  'crate::context::_::spoke_config'
  'crate::context::_::apply_spoke_exit'
  'crate::context::_::apply_spoke_entry'
  'crate::context::_::reset_spoke_context'
  'crate::context::_::record_supply_position_update'
  'crate::context::_::record_debt_position_update'
  crate::external::fetch_market_index
  crate::external::pool::pool_seize_positions_call
  crate::external::pool::pool_repay_call
  crate::payment_legs::transfer_amount_measured
  'crate::context::_::cached_spoke_asset'
  crate::positions::apply_withdraw_batch
  crate::positions::liquidation::load_credit_receiver
  crate::storage::remove_account_entry
  crate::external::position_nft::nft_burn_call
  crate::account_store::cleanup_account_if_empty
)
ARGS=()
for s in "${START[@]}"; do ARGS+=(--start-from "$s"); done
for s in "${OPAQUE[@]}"; do ARGS+=(--opaque "$s"); done
llbc_file=${AENEAS_LLBC_DEST:-$PWD/target/llbc/controller.llbc}
mkdir -p "$(dirname "$llbc_file")"
# --inline-anon-consts works around an Aeneas internal error (InterpAbs.ml)
# on `while x > Wad::ZERO && ...` loops (process_excess_payment). Charon
# excludes promoted constants used with a 'static lifetime from this option's
# valid domain. See ../docs/extraction.md.
"$AENEAS_HOME/charon" cargo --preset=aeneas --inline-anon-consts --dest-file "$llbc_file" "${ARGS[@]}" -- --locked
"$AENEAS_HOME/aeneas" -backend lean -dest "${AENEAS_LEAN_DEST:-../lean}" -subdir ControllerAeneas -split-files "$llbc_file"
# The hand-written external files live in FunsExternal.lean / TypesExternal.lean.
[ -n "${KEEP_TEMPLATES:-}" ] || rm -f "${AENEAS_LEAN_DEST:-../lean}"/ControllerAeneas/*_Template.lean
