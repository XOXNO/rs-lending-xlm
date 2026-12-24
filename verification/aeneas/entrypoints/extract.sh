#!/usr/bin/env bash
# Re-extracts outer orchestration & entrypoint modules across swap-aggregator,
# controller strategies, pool flash/market ops, and DeFindex strategy to Lean
# (`verification/aeneas/lean/EntrypointsAeneas`).
#
# Usage: AENEAS_HOME=/path/to/aeneas-release ./extract.sh
set -euo pipefail
cd "$(dirname "$0")"
: "${AENEAS_HOME:?set AENEAS_HOME to the unpacked Aeneas release}"

INCLUDE=(
  common
  swap_agg_aeneas
  pool_ops_aeneas
  ctrl_strat_aeneas
  defindex_strategy
)

START=(
  # Proved swap-aggregator targets (exposed via swap_agg_aeneas::roots)
  swap_agg_aeneas::roots::residual_allowance
  swap_agg_aeneas::roots::scale_amount
  swap_agg_aeneas::roots::set_static_fee
  swap_agg_aeneas::roots::checked_protocol_fee_bps
  swap_agg_aeneas::roots::fee_amounts
  swap_agg_aeneas::roots::claim_referral_fees
  swap_agg_aeneas::roots::take_fee_bucket
  swap_agg_aeneas::roots::apply_fees_on_token
  swap_agg_aeneas::roots::accrue_fixed_output_fees
  swap_agg_aeneas::storage::reserve

  # Proved pool flash & market targets (exposed via pool_ops_aeneas::roots)
  pool_ops_aeneas::roots::flash_apply
  pool_ops_aeneas::roots::market_create
  pool_ops_aeneas::roots::market_replace_rate_model
  pool_ops_aeneas::roots::market_accrue
  pool_ops_aeneas::storage::read_state
  pool_ops_aeneas::storage::write_state

  # Proved controller strategy & payment targets (exposed via ctrl_strat_aeneas::roots)
  ctrl_strat_aeneas::roots::aggregate_positive_payments
  ctrl_strat_aeneas::roots::make_supply_action
  ctrl_strat_aeneas::roots::make_debt_action
  ctrl_strat_aeneas::roots::process_flash_loan
  ctrl_strat_aeneas::roots::process_repay_debt_with_collateral
  ctrl_strat_aeneas::roots::process_swap_collateral
  ctrl_strat_aeneas::roots::process_swap_debt
  ctrl_strat_aeneas::positions::persist_account_positions
  ctrl_strat_aeneas::positions::finalize_position_flow
  ctrl_strat_aeneas::positions::make_pool_action
  ctrl_strat_aeneas::account::upsert_or_remove_position
  ctrl_strat_aeneas::account::update_or_remove_supply_position
  ctrl_strat_aeneas::account::update_or_remove_debt_position
  ctrl_strat_aeneas::storage::set_supply_positions
  ctrl_strat_aeneas::storage::set_debt_positions
  ctrl_strat_aeneas::roots::require_flash_position_still_open
  ctrl_strat_aeneas::payments::balance_delta_since

  # Proved DeFindex strategy targets
  crate::roots::defindex_asset
  defindex_strategy::config
  defindex_strategy::resolve_vault_account
  defindex_strategy::set_vault_account
  defindex_strategy::clear_vault_account
  defindex_strategy::extend_vault_account_ttl
)

# Kept opaque: host/storage/cross-contract effects, `synced_market` (already
# verified in `RatesAeneas`/`PoolAeneas`), and the 3 reverse-graph loop helpers
# in `swap-aggregator/src/execute/reverse.rs` (blocked by Aeneas's unsupported
# nested shared-borrow join inside loops).
OPAQUE=(
  common::token::authorize_transfer_as_current
  pool_ops_aeneas::ops::synced_market
  pool_ops_aeneas::storage::market_exists
  pool_ops_aeneas::storage::read_params
  pool_ops_aeneas::storage::load_state
  pool_ops_aeneas::storage::load_sync_data
  pool_ops_aeneas::storage::write_params
  pool_ops_aeneas::storage::write_rate_model
  pool_ops_aeneas::storage::renew_market
  pool_ops_aeneas::time
  pool_ops_aeneas::events
  pool_ops_aeneas::ownable
  swap_agg_aeneas::venues
  swap_agg_aeneas::execute::reverse
  ctrl_strat_aeneas::account::load_or_create_account
  ctrl_strat_aeneas::account::require_owner_or_delegate
  ctrl_strat_aeneas::config
  ctrl_strat_aeneas::context
  ctrl_strat_aeneas::external
  ctrl_strat_aeneas::positions::enforce_post_pool_solvency
  ctrl_strat_aeneas::storage::renew_user_account
  ctrl_strat_aeneas::account::cleanup_account_if_empty
  ctrl_strat_aeneas::positions::enforce_spoke_asset_flags
  ctrl_strat_aeneas::positions::require_can_supply
  ctrl_strat_aeneas::positions::validate_position_entry_gates
  ctrl_strat_aeneas::positions::borrow_into_controller
  ctrl_strat_aeneas::positions::execute_withdrawal
  ctrl_strat_aeneas::positions::repay_prefunded_position
  ctrl_strat_aeneas::positions::merge_withdraw_leg
  ctrl_strat_aeneas::positions::merge_debt_leg
  ctrl_strat_aeneas::positions::supply
  ctrl_strat_aeneas::risk::account_price_assets
  ctrl_strat_aeneas::storage::get_account
  ctrl_strat_aeneas::storage::get_position_limits
  ctrl_strat_aeneas::storage::get_swap_aggregator
  ctrl_strat_aeneas::storage::is_blend_pool_approved
  ctrl_strat_aeneas::storage::is_flash_loan_ongoing
  ctrl_strat_aeneas::storage::set_flash_loan_ongoing
  ctrl_strat_aeneas::strategies::legs::withdraw_collateral_to_controller
)

ARGS=()
for i in "${INCLUDE[@]}"; do ARGS+=(--include "$i"); done
for s in "${START[@]}"; do ARGS+=(--start-from "$s"); done
for o in "${OPAQUE[@]}"; do ARGS+=(--opaque "$o"); done

mkdir -p target/llbc
"$AENEAS_HOME/charon" cargo --preset=aeneas --dest-file target/llbc/entrypoints_aeneas.llbc "${ARGS[@]}"
DEST="${AENEAS_LEAN_DEST:-../lean}"
mkdir -p "$DEST/EntrypointsAeneas"
"$AENEAS_HOME/aeneas" -backend lean -dest "$DEST" -subdir EntrypointsAeneas -split-files target/llbc/entrypoints_aeneas.llbc
[ -n "${KEEP_TEMPLATES:-}" ] || rm -f "$DEST"/EntrypointsAeneas/*_Template.lean
python3 "$(dirname "$0")/fix_nonzero_fields.py" "$DEST/EntrypointsAeneas"
