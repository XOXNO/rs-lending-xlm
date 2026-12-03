#!/usr/bin/env bash
# Build and audit public Controller settlement, SDK admission and native fuel models.
set -euo pipefail

cd "$(dirname "$0")/../lean"
unset LEAN_PATH
scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT

foundation=03362c85636d91a2226aa1dedee0e76a597cd5fb
git init -q "$scratch/soroban-lean"
git -C "$scratch/soroban-lean" fetch -q --depth=1 \
    https://github.com/mihaieremia/soroban-lean.git "$foundation"
git -C "$scratch/soroban-lean" checkout -q --detach "$foundation"
(cd "$scratch/soroban-lean" && lake build \
    SorobanLean.Host.GuestLedger SorobanLean.Host.ImportDispatch SorobanLean.Host.StellarAsset)

if [[ ${1:-} == --native-entry-fuel ]]; then
    : "${AENEAS_HOME:?set AENEAS_HOME to the unpacked Aeneas release}"
    cache="${CARGO_HOME:-$HOME/.cargo}/registry/cache"
    host=("$cache"/*/soroban-env-host-28.0.2.crate)
    engine=("$cache"/*/soroban-wasmi-0.31.1-soroban.20.0.1.crate)
    python3 -B ../../soroban/production/check_protocol28_wasmi_fuel.py \
        --foundation "$scratch/soroban-lean" --host-crate "${host[0]}" --engine-crate "${engine[0]}" \
        --output "$scratch/native-fuel" --charon "$AENEAS_HOME/charon" \
        --aeneas "$AENEAS_HOME/aeneas" --aeneas-library "$AENEAS_HOME/backends/lean"
    if [[ -n ${LENDING_CONTROLLER_WASM:-} ]]; then
        python3 -B ../../soroban/production/observe_controller_entries.py \
            --controller "$LENDING_CONTROLLER_WASM" --host-crate "${host[0]}" \
            --engine-crate "${engine[0]}" \
            --lean-output "$scratch/ObservedControllerRoutes.lean" \
            > "$scratch/compiled-controller-report.json"
    fi
fi

lake build Audit PoolAeneas ControllerAeneas OracleAeneas PositionNftModel \
    SourceBranches.PoolOwnerAdmission SourceBranches.ControllerPositionCoverage \
    SourceBranches.ControllerRepayEntry SourceBranches.PoolRepayRefund \
    SourceBranches.ControllerThresholdRefresh
mkdir "$scratch/proofs"
lake env bash -euo pipefail -c '
    export LEAN_PATH="$1/soroban-lean/.lake/build/lib/lean:$1/proofs:$LEAN_PATH"
    for module in PoolSupplyHost PoolOwnerAuthorization ControllerSupplyHost ControllerSupplyMarkets \
                  ControllerSupplyCreation SupplyPriceAggregator ControllerSupplySdk \
                  ControllerRepayHost ControllerLiquidationHost ControllerWithdrawHost \
                  ControllerPublicRepay ControllerRepaySourceAccount NativeSupplyFrameMemory NativeSupplyAuthFuel; do
        lean -DwarningAsError=true -R ../integration -o "$1/proofs/$module.olean" \
            "../integration/$module.lean"
    done
    lean -DwarningAsError=true --stdin
' bash "$scratch" <<'LEAN'
import Audit
import ControllerWithdrawHost
import ControllerLiquidationHost
import ControllerPublicRepay
import ControllerRepaySourceAccount
import NativeSupplyAuthFuel
import PoolOwnerAuthorization
import SourceBranches.ControllerPositionCoverage
import SourceBranches.ControllerRepayEntry
import SourceBranches.ControllerThresholdRefresh
import SourceBranches.PoolRepayRefund

open LendingVerification.ControllerSupplySdk
#check LendingVerification.ControllerSupplyHost.measured_supply_batch_uses_source_constructor
#check LendingVerification.ControllerSupplyHost.supply_spoke_mismatch_agrees_with_aeneas
#check LendingVerification.ControllerSupplyHost.supply_and_repay_missing_account_meta
#check LendingVerification.ControllerSupplyHost.supply_and_repay_unresolved_account_owner
#check LendingVerification.ControllerSupplyHost.configured_nft_missing_owner_row
#check LendingVerification.ControllerSupplyHost.nft_owner_malformed_row_precedes_renewal
#check LendingVerification.ControllerSupplyHost.configured_nft_propagates_unrecoverable_failure
#check LendingVerification.ControllerSupplyHost.configured_nft_success_matches_extracted
#check LendingVerification.ControllerSupplyHost.configured_nft_range_rejection_matches_extracted
#check LendingVerification.ControllerPublicRepay.public_repay_account_load_failure_rolls_back
#check LendingVerification.ControllerRepaySourceAccount.source_account_caller_mismatch
#check LendingVerification.ControllerRepaySourceAccount.source_account_missing_grant
#check LendingVerification.ControllerRepaySourceAccount.native_repay_source_account_denial
#check LendingVerification.NativeSupplyAuthFuel.fresh_supply_source_account_denied
#check LendingVerification.NativeSupplyAuthFuel.exhausted_at_entry_grants_zero
#check LendingVerification.NativeSupplyAuthFuel.zero_fuel_cannot_reach_import
#check LendingVerification.NativeSupplyAuthFuel.supply_pause_fuel_cut
#check LendingVerification.NativeSupplyAuthFuel.supply_authorization_fuel_cut
#check ControllerAeneas.Proofs.SupplyMerge.merge_supply_batch_credits_pool
#check LendingVerification.ControllerSupplyHost.supply_position_map_matches_extracted_update
#check LendingVerification.ControllerSupplyHost.supply_merge_listing_error_precedes_position
#check LendingVerification.ControllerSupplyHost.hypothetical_supply_health_agrees_with_source
#check LendingVerification.ControllerSupplyHost.decoded_supply_put_permuted
#check LendingVerification.ControllerSupplyHost.decoded_hypothetical_supply_health_agrees
#check LendingVerification.ControllerSupplyHost.decoded_supply_risk_refresh_agrees
#check LendingVerification.ControllerSupplyHost.supply_merge_records_source_risk_row
#check LendingVerification.ControllerSupplyHost.supply_writeback_preserves_merged_row
#check LendingVerification.ControllerSupplyHost.supply_batch_event_records_merged_risk
#check LendingVerification.ControllerSupplyHost.finalized_supply_stores_and_emits_source_risk
#check LendingVerification.ControllerSupplyHost.merged_supply_account_decodes
#check LendingVerification.ControllerSupplyHost.supply_merge_steps_preserve_account_decode
#check LendingVerification.ControllerSupplyHost.supply_writeback_preserves_account_decode
#check LendingVerification.ControllerSupplyHost.supply_writeback_preserves_debt_value
#check LendingVerification.ControllerSupplyCreation.supply_writeback_feeds_existing_resolution
#check sdk_supply_existing_resolution_follows_writeback
#check source_account_caller_rejected
#check source_account_empty_payments_roll_back
#check LendingVerification.ControllerLiquidationHost.malformed_cleanup_caller_precedes_account
#check LendingVerification.ControllerLiquidationHost.malformed_cleanup_account_precedes_authorization
#check LendingVerification.ControllerLiquidationHost.malformed_force_cleanup_account_precedes_owner_lookup
#check LendingVerification.ControllerSupplyCreation.supply_resolution_new_account_decodes
#check LendingVerification.ControllerSupplyHost.source_risk_market_load_agrees
#check LendingVerification.ControllerSupplyMarkets.loaded_supply_risk_market_lookups
#check LendingVerification.ControllerSupplyMarkets.linked_supply_listing_step
#check LendingVerification.ControllerSupplyMarkets.source_supply_limit_matches_preparation
#check LendingVerification.ControllerSupplyMarkets.source_isolation_plan_matches_preparation
#check LendingVerification.ControllerSupplyMarkets.prepared_supply_isolation_markets_distinct
#check LendingVerification.ControllerSupplyMarkets.linked_supply_isolation_rejects_low_decimal
#check LendingVerification.ControllerSupplyMarkets.linked_supply_isolation_success
#check LendingVerification.ControllerSupplyMarkets.supply_preparation_error_precedes_isolation
#check LendingVerification.ControllerSupplyMarkets.supply_listing_failure_precedes_prices
#check linked_supply_market_rejection_restores_entry
#check LendingVerification.ControllerSupplyMarkets.source_risk_market_load_replays_linked
#check LendingVerification.ControllerSupplyMarkets.loaded_supply_risk_markets_skip_source_load
#check LendingVerification.ControllerSupplyMarkets.warm_supply_risk_market_reads_agree
#check LendingVerification.ControllerSupplyMarkets.warm_supply_risk_load_matches_permuted
#check public_supply_settlement_or_rollback
#check public_supply_batch_records_source_risk
#check public_supply_history_rounding
#check LendingVerification.ControllerWithdrawHost.checked_controller_withdraw_payouts_or_rollback
#check LendingVerification.ControllerPublicRepay.public_repay_settlement_or_rollback
#check LendingVerification.PoolSupplyHost.repay_refund_continuation_matches
#check LendingVerification.PoolSupplyHost.repay_apply_matches_staged_refund
#check LendingVerification.PoolSupplyHost.repay_scan_resumes_after_prefix
#check LendingVerification.PoolSupplyHost.repay_refund_source_abort_and_rollback
#check LendingVerification.ControllerRepayHost.repay_child_propagates_pool_error
#check LendingVerification.ControllerPublicRepay.public_repay_pool_error_rolls_back

open Aeneas.Std controller_aeneas in
open LendingVerification.ControllerSupplyHost (sourceMarketReplay) in
open ControllerAeneas.Proofs (mapLookup) in
-- Cold replay must consume the observed nonzero feed and indexes.
example :
    let key : types.HubAssetKey := ⟨7#u32, 99⟩
    let feed : types.PriceFeedRaw := ⟨123#i128, 7#u32, 42#u64⟩
    let index : types.MarketIndexRaw := ⟨101#i128, 103#i128⟩
    let before : context.Context := ⟨default, [], []⟩
    let observed : context.Context := ⟨default, [(key.asset, feed)], [(key, index)]⟩
    let replay := sourceMarketReplay before observed
    context.Context.load_markets replay [key] =
      Result.ok ⟨replay.env, observed.token_prices, observed.market_indexes⟩ := by
  classical
  simp [context.Context.load_markets, loadOne, sourceMarketReplay, oraclePrice, poolIndex, mapLookup]

#check LendingVerification.PoolOwnerAuthorization.denied_owner_stops_host_and_source
#check LendingVerification.PoolOwnerAuthorization.fresh_source_denial_at_generated_owner
#check SourceBranches.PoolRepayRefund.repay_apply_refunds_payer
#check SourceBranches.PoolRepayRefund.repay_refund_errors
#check SourceBranches.PoolRepayRefund.accounting_with_token_effects
#assert_math_calls pool_aeneas.ops.repay.apply with pool_aeneas.ops.repay.accounting, pool_aeneas.market_cache.cash.Cache.transfer_out
#assert_math_calls pool_aeneas.market_cache.cash.Cache.transfer_out with aeneas_pool_shim.token.Client.transfer
#assert_standard_axioms SourceBranches.PoolRepayRefund
#assert_standard_axioms PoolSupplyHost
#check SourceBranches.ControllerPositionCoverage.linked_repay_batch_accounting
#check SourceBranches.ControllerRepayEntry.admitted_repay
#assert_standard_axioms SourceBranches.ControllerPositionCoverage
#assert_standard_axioms SourceBranches.ControllerRepayEntry
#assert_source_branch SourceBranches.ControllerThresholdRefresh.threshold_outcome matches
  SourceBranches.ControllerThresholdRefresh.thresholdOutcome for
  controller_aeneas.paused_entry.update_account_threshold in SourceBranches.ControllerThresholdRefresh
#assert_standard_axioms SourceBranches.ControllerThresholdRefresh
#assert_standard_axioms PoolOwnerAuthorization
#assert_standard_axioms ControllerSupplyHost
#assert_standard_axioms ControllerSupplyMarkets
#assert_standard_axioms ControllerSupplyCreation
#assert_standard_axioms ControllerSupplySdk
#assert_standard_axioms ControllerLiquidationHost
#assert_standard_axioms ControllerWithdrawHost
#assert_standard_axioms ControllerPublicRepay
#assert_standard_axioms ControllerRepaySourceAccount
#assert_standard_axioms NativeSupplyAuthFuel
LEAN

if [[ ${1:-} == --native-entry-fuel ]]; then
    lake env bash -euo pipefail -c '
        export LEAN_PATH="$1/proofs:$1/native-fuel/proof/.lake/build/lib/lean:$1/soroban-lean/.lake/build/lib/lean:$LEAN_PATH"
        lean -DwarningAsError=true -R ../integration -o "$1/proofs/NativeEntryFuelTrace.olean" \
            ../integration/NativeEntryFuelTrace.lean
        lean -DwarningAsError=true -R ../integration -o "$1/proofs/ControllerCompiledEntry.olean" \
            ../integration/ControllerCompiledEntry.lean
        lean -DwarningAsError=true --stdin
    ' bash "$scratch" <<'LEAN'
import Audit
import ControllerCompiledEntry
#check LendingVerification.NativeEntryFuelTrace.native_import_fuel_cut
#check LendingVerification.ControllerCompiledEntry.opening_fuel_rejection
#check LendingVerification.ControllerCompiledEntry.malformed_caller_rollback
#assert_standard_axioms NativeEntryFuelTrace
#assert_standard_axioms ControllerCompiledEntry
LEAN
    if [[ -f "$scratch/ObservedControllerRoutes.lean" ]]; then
        lake env bash -euo pipefail -c '
            export LEAN_PATH="$1/proofs:$1/native-fuel/proof/.lake/build/lib/lean:$1/soroban-lean/.lake/build/lib/lean:$LEAN_PATH"
            lean -DwarningAsError=true "$1/ObservedControllerRoutes.lean"
        ' bash "$scratch"
    fi
fi
