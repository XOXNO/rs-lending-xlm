#!/usr/bin/env bash
set -euo pipefail

release_gate=false
draft_all=false
while true; do
    case ${1:-} in
        --release-gate)
            release_gate=true
            shift
            ;;
        --draft-all)
            draft_all=true
            shift
            ;;
        *) break ;;
    esac
done

scope=all
if [[ ${1:-} == --supply-only ]]; then
    scope=supply
    shift
fi

supply_jobs=${LENDING_SUPPLY_CHECK_JOBS:-1}
if [[ $scope == supply && ! $supply_jobs =~ ^[1-9][0-9]?$ ]]; then
    printf '%s\n' 'LENDING_SUPPLY_CHECK_JOBS must be between 1 and 99' >&2
    exit 2
fi

build_only=false
if [[ $scope == supply && ${1:-} == --build-only ]]; then
    build_only=true
    shift
fi

foundation_candidate=
if [[ ${1:-} == --foundation-rev ]]; then
    foundation_candidate=${2:-}
    if [[ $scope != supply || ! $foundation_candidate =~ ^[0-9a-f]{40}$ ]]; then
        printf '%s\n' '--foundation-rev requires the supply runner and a full Git SHA' >&2
        exit 2
    fi
    shift 2
fi

git_source=false
if [[ ${1:-} == --published ]]; then
    shift
    set -- --foundation-git https://github.com/mihaieremia/soroban-lean.git "$@"
fi
if [[ ${1:-} == --foundation-git ]]; then
    git_source=true
    shift
fi
if "$release_gate" && [[ $scope != all ]]; then
    printf '%s\n' '--release-gate requires the full replay suite' >&2
    exit 2
fi
if "$draft_all" && [[ $scope != all ]]; then
    printf '%s\n' '--draft-all requires the full proof workspace' >&2
    exit 2
fi
if "$draft_all" && "$release_gate"; then
    printf '%s\n' '--draft-all is a build-only draft pass; run --release-gate separately' >&2
    exit 2
fi
if [[ $# -lt 1 || $# -gt 3 || (${3:-v2.1.0} != v2.1.0) ]] ||
   [[ $scope == all && $# -ne 3 ]]; then
    usage_args='/path/to/release-wasm v2.1.0'
    candidate_arg=
    if [[ $scope == supply ]]; then
        usage_args='[/path/to/deploy-wasm [v2.1.0]]'
        candidate_arg='[--build-only] [--foundation-rev SHA] '
    fi
    printf 'Usage: %s [--release-gate | --draft-all] %s{--published | /path/to/soroban-lean | --foundation-git URL} %s\n' \
        "$0" "$candidate_arg" "$usage_args" >&2
    exit 2
fi

verification="$(cd "$(dirname "$0")" && pwd)"
here="$verification/supply"
lending="$(cd "$verification/../.." && pwd)"
if "$git_source"; then
    foundation_git="$1"
else
    foundation_git="$(git -C "$1" rev-parse --show-toplevel)"
fi
inputs="$(cd "${2:-$lending/artifacts/wasm/deploy}" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

artifacts="$scratch/wasm"
mkdir "$artifacts"
files=(controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm)
for file in "${files[@]}" mock_oracle.wasm; do
    cp "$inputs/$file" "$artifacts/$file"
done
if [[ $# -eq 3 ]]; then
    (cd "$artifacts" && shasum -a 256 -c "$here/v2.1.0.sha256")
fi
(cd "$artifacts" && shasum -a 256 "${files[@]}" mock_oracle.wasm)
common=()
for file in "${files[@]}"; do
    common+=("$artifacts/$file")
done

proof_workspace="$scratch/lean"
mkdir "$proof_workspace"
cp "$verification/controller-endpoints"/{SupplyPause.lean,SupplyPauseCheck.lean,PauseStorage.lean,PauseStorageCheck.lean} \
    "$verification/controller-endpoints"/{PauseReader.lean,PauseReaderCheck.lean,PauseKeyVector.lean} \
    "$verification/controller-endpoints"/{PauseSymbol.lean,PauseKeyBuilder.lean,SupplyPaused.lean,SupplyPausedCheck.lean} \
    "$verification/controller-endpoints"/{SupplyUnpaused.lean,SupplyAuthorization.lean,SupplyFlashSymbol.lean,SupplyFlashVector.lean,SupplyFlashRecord.lean,SupplyFlashBuilder.lean,SupplyFlashRead.lean,FlashOngoingReject.lean,FlashOngoingRejectCheck.lean,SupplyPublicUnpaused.lean,SupplyPublicBatch.lean,SupplyPrepared.lean,CheckSupplyAuthorization.lean} \
    "$proof_workspace/"
cp "$here"/{lakefile.lean,lean-toolchain,SupplyRefinement.lean,ReceiptSubtraction.lean,ReceiptEncoding.lean,ReceiptEncodingCheck.lean} \
    "$here"/{BalanceRequest.lean,TransferRequest.lean,SacSupply.lean,SupplyReceiptProof.lean,SupplyReceiptComposition.lean,PoolSupplyDispatch.lean} \
    "$here"/{SupplyActionMap.lean,SupplyActionMapCheck.lean,SupplyEntryVector.lean,SupplyEntryVectorCheck.lean} \
    "$here"/{SupplyActionReturn.lean,SupplyActionReturnCheck.lean} \
    "$here"/{SupplyActionAppend.lean,SupplyLoopExit.lean,SupplyExport.lean,ThreeWordCopy.lean,ContractError.lean} \
    "$here"/{SupplyAggregation.lean,SupplyAggregationCheck.lean,SupplyAggregationInit.lean,SupplyCursor.lean,SupplyPaymentIterator.lean,SupplyPaymentTuple.lean,SupplyAggregationInitCheck.lean} \
    "$verification/shared"/{AccountIdDecoder.lean,I128Order.lean} "$verification/SacPayout.lean" \
    "$verification/config/SpokeCap.lean" \
    "$here"/{OwnerStorage.lean,OwnerOfEntry.lean,OwnerProofAudit.lean} "$proof_workspace/"
targets=(SorobanLean LendingSupply)
if [[ -n $foundation_candidate ]]; then
    cp "$here/candidate"/{PoolSupplyLinked.lean,PoolSupplyReadEntry.lean,PoolSupplyActionDecode.lean,PoolSupplyActionWasm.lean,PoolSupplyAssetDecode.lean,PoolSupplyPositionDecode.lean,PoolSupplyActionReturn.lean,PoolSupplyLoadLeg.lean,PoolSupplyRecordCopy.lean,PoolSupplyCacheLoad.lean,PoolSupplyParamsRead.lean,PoolSupplyMarketKey.lean,PoolInstanceRenewal.lean,PoolOwnerKey.lean} \
        "$verification/borrow/PoolBorrowOwner.lean" "$verification/repay/RepaySacBalanceDecoder.lean" \
        "$verification/pool-endpoints"/{ReservesHost.lean,ReservesMarshal.lean} "$proof_workspace/"
    targets+=(LendingPoolOwner LendingSupplyCandidate)
fi
if [[ $scope == all ]]; then
    cp "$verification/controller-endpoints"/{AppVersionRead.lean,AppVersionKey.lean,AppVersionEndpoint.lean,AppVersionRelease.lean,AppVersionReadCheck.lean,AppVersionReleaseProbe.lean} "$proof_workspace/"
    cp "$verification/shared"/{PublicExportArity.lean,ResolvePinnedWasm.lean} "$proof_workspace/"
    cp "$verification/position-nft"/{TotalSupplyReturn.lean,TotalSupplyReleaseProbe.lean} "$proof_workspace/"
    cp "$verification/withdraw"/{PoolRequest.lean,PoolDispatch.lean,PoolWithdrawPayout.lean,ResultGuard.lean,PoolCheck.lean,PoolWithdrawDebit.lean,PoolWithdrawDebitCheck.lean} "$proof_workspace/"
    cp "$verification/liquidation"/{LiquidationEntry.lean,CreditReceiver.lean} "$proof_workspace/"
    cp "$verification/strategy"/{PoolStrategy.lean,SwapGuard.lean,SwapGuardCheck.lean} "$proof_workspace/"
    cp "$verification/borrow"/{BorrowAuthorization.lean,PoolBorrowOwner.lean,PoolBorrowOwnerCheck.lean} \
        "$verification/shared"/{PoolPayoutAmount.lean,PoolPayout.lean} \
        "$verification/repay"/{ControllerRepayEntry.lean,ControllerRepayEntryCheck.lean,RepayMeasuredHandoff.lean,RepayMeasuredHandoffProbe.lean,PoolRepayRefund.lean,PoolRepayLoopPayout.lean,PoolRepayCheck.lean} \
        "$verification/repay"/{RepaySacCallsShape.lean,RepaySacCalls.lean,RepaySacBalanceDecoder.lean,RepaySacBalanceEntry.lean,RepaySacBalanceImport.lean,RepaySacBalanceFinish.lean,RepaySacTransfer.lean,RepaySacBalanceProbe.lean} \
        "$verification/config"/{LiquidationCurve.lean,SpokeAssetRisk.lean,SpokeStorage.lean,SpokeMap.lean,SpokeCheck.lean,SpokeInit.lean,PoolRateSlope.lean} \
        "$proof_workspace/"
    cp "$verification/pool-endpoints"/{MarketTtl.lean,ReservesHost.lean,MarketTtlLinked.lean,ReservesResult.lean} \
        "$verification/pool-endpoints"/{ReservesRead.lean,ReservesUnpack.lean,ReservesMarshal.lean,ReservesTypedUnpack.lean,CheckReservesDecode.lean} \
        "$verification/pool-endpoints"/{PoolU64Result.lean,PoolU64ResultCheck.lean} \
        "$verification/pool-endpoints"/{PoolSupplyShares.lean,PoolSupplyCash.lean,PoolSupplyPartialSeams.lean,PoolSupplyAccountingCheck.lean,PoolSupplyCeiling.lean,PoolSupplyCeilingCheck.lean} \
        "$proof_workspace/"
    cp "$verification/pool-endpoints"/{PoolHalfUpArithmetic.lean,PoolHalfUpExecution.lean,PoolHalfUpHost.lean,PoolHalfUpValuation.lean,PoolHalfUpValuationCheck.lean,PoolHalfUpReplay.lean} \
        "$verification/pool-endpoints"/{PoolMarketCommit.lean,PoolMarketCommitCheck.lean,PoolFlashMinimum.lean,PoolFlashMinimumCheck.lean} "$proof_workspace/"
    targets+=(LendingControllerViews LendingPositionNft LendingWithdraw LendingRepay LendingLiquidation LendingStrategy LendingConfig LendingPoolOwner LendingPoolEndpoints)
    if "$draft_all"; then
        python3 -B "$verification/tools/check_lean_module_graph.py"
        python3 -B "$verification/tools/check_lean_module_graph.py" \
            --draft-all \
            --copy-to "$proof_workspace"
        python3 -B "$verification/tools/check_lean_module_graph.py" \
            --draft-all \
            --emit-lake-roots --include-generated-roots \
            --output "$proof_workspace/LendingDraftAll.roots"
        python3 -B "$verification/tools/stage_draft_lakefile.py" \
            "$proof_workspace/lakefile.lean" "$proof_workspace/LendingDraftAll.roots"
        python3 -B - "$verification/inventory" "$artifacts" "$proof_workspace" <<'PY'
from pathlib import Path
import sys

sys.path.insert(0, sys.argv[1])
import gate

artifacts = Path(sys.argv[2])
workspace = Path(sys.argv[3])
gate.check_candidate(artifacts)
gate.write_artifact_module(workspace, artifacts)
PY
        targets+=(LendingDraftAll)
    fi
fi
# Keep local proof objects between runs when explicitly requested. CI uses the
# temporary workspace by default. Replay inputs and snapshots remain per-run.
if [[ -n ${LENDING_SUPPLY_LEAN_CACHE:-} ]]; then
    if [[ $scope != supply ]]; then
        printf '%s\n' 'LENDING_SUPPLY_LEAN_CACHE requires the Supply runner.' >&2
        exit 2
    fi
    cache_key="$(
        cd "$proof_workspace"
        printf '%s\n' "$foundation_git" "${foundation_candidate:-historical}" \
            "$(cat lean-toolchain)" *
    )"
    cache_key="$(printf '%s\n' "$cache_key" | shasum -a 256 | cut -d ' ' -f 1)"
    mkdir -p "$LENDING_SUPPLY_LEAN_CACHE/$cache_key"
    cached="$(cd "$LENDING_SUPPLY_LEAN_CACHE/$cache_key" && pwd)"
    exec 9>"$cached/.lock"
    flock 9
    for staged in "$proof_workspace"/*; do
        destination="$cached/${staged##*/}"
        if ! cmp -s "$staged" "$destination"; then
            cp "$staged" "$destination"
        fi
    done
    proof_workspace="$cached"
fi

cd "$proof_workspace"
lakeproof=(elan run "$(cat lean-toolchain)" lake -K "sorobanLeanGit=$foundation_git")
if [[ -n $foundation_candidate ]]; then
    lakeproof+=(-K "sorobanLeanRev=$foundation_candidate")
fi
"${lakeproof[@]}" --keep-toolchain update soroban_lean
revision="$(python3 - "$foundation_git" <<'PY'
import json
from pathlib import Path
import re
import sys

packages = json.loads(Path("lake-manifest.json").read_text())["packages"]
entry = next(package for package in packages if package["name"] == "soroban_lean")
revision = entry["rev"]
if (entry["type"] != "git" or entry["url"] != sys.argv[1]
        or entry["inputRev"] != revision or not re.fullmatch(r"[0-9a-f]{40}", revision)):
    sys.exit("Lake did not resolve SorobanLean from the requested Git source at its exact pin")
print(revision)
PY
)"
if [[ -n $foundation_candidate && $revision != "$foundation_candidate" ]]; then
    printf '%s\n' 'Lake resolved a different Soroban Lean revision from the requested candidate' >&2
    exit 1
fi
foundation="$proof_workspace/.lake/packages/soroban_lean"
if [[ "$(git -C "$foundation" rev-parse HEAD)" != "$revision" ||
      -n "$(git -C "$foundation" status --porcelain --untracked-files=all)" ]]; then
    printf 'SorobanLean checkout differs from pinned commit %s\n' "$revision" >&2
    exit 1
fi
cmp lean-toolchain "$foundation/lean-toolchain"
printf 'Pinned SorobanLean commit %s\n' "$revision"
if "$release_gate"; then
    python3 -B "$verification/inventory/aeneas_endpoint_gate.py"
    python3 -B "$verification/inventory/gate.py" --preflight "$artifacts" "$revision" "$proof_workspace"
fi
if "$draft_all"; then
    LENDING_BORROW_CONTROLLER_WASM="$artifacts/controller.wasm" \
    LENDING_REPAY_CONTROLLER_WASM="$artifacts/controller.wasm" \
        "${lakeproof[@]}" build "${targets[@]}"
else
    "${lakeproof[@]}" build "${targets[@]}"
fi

if "$build_only"; then
    printf '%s\n' 'Supply Lean build and in-source audits passed.'
    exit 0
fi

if "$draft_all"; then
    "$verification/refinement/run.sh" "$foundation_git"
    printf '%s\n' \
        'Draft-all Lean build and dedicated refinement controls passed; release evidence and replay gates remain closed.'
    exit 0
fi

if [[ $scope == all ]]; then
    "${lakeproof[@]}" env lean -DwarningAsError=true --stdin <<'LEAN'
import SorobanLean.ProofAudit

#audit_soroban_theorem SorobanLean.Host.LinkedLedger.runExport_terminates
#audit_soroban_theorem SorobanLean.Host.LinkedLedger.runChild_resolvedStellarAsset
#audit_soroban_theorem SorobanLean.Host.GuestStorage.validated_typed_put_wire_ok
LEAN
fi

cd "$lending"
LENDING_PROOF_WASM_DIR="$artifacts" POOL_WASM_PATH="$artifacts/pool.wasm" \
LENDING_SUPPLY_SNAPSHOT="$scratch/basic.json" LENDING_PRICE_SUPPLY_SNAPSHOT="$scratch/price.json" \
LENDING_SUPPLY_AFTER_DIR="$scratch" \
    cargo test --locked -p test-harness --test supply_linked_wasm -- --ignored

generate_replay() {
    local output="$1" initial="$2" template="$3"
    shift 3
    cat "$here/LedgerProjection.lean.in" > "$output"
    python3 "$here/project_snapshot.py" "$initial" "$artifacts" "$@" >> "$output"
    cat "$here/Supply.lean.in" "$template" >> "$output"
}

generate_replay "$scratch/Basic.lean" "$scratch/basic.json" "$here/Replay.lean.in" \
    --after nativeCreated "$scratch/basic-created.json" \
    --after nativeToppedUp "$scratch/basic-topped-up.json"
generate_replay "$scratch/Price.lean" "$scratch/price.json" "$here/PriceReplay.lean.in" mock_oracle \
    --after nativeRefreshed "$scratch/price-refreshed.json" \
    --after nativeSupplied "$scratch/price-supplied.json"
generate_replay "$scratch/Pause.lean" "$scratch/supply-paused-initial.json" \
    "$verification/controller-endpoints/PauseReplay.lean.in" \
    --after nativePaused "$scratch/supply-paused-rejected.json"

if [[ $scope == all ]]; then
    stellar contract build --locked --package strategy-replay-router --optimize=false --out-dir "$artifacts"
    stellar contract build --locked --package flash-loan-receiver --optimize=false --out-dir "$artifacts"
    stellar contract build --locked --package flash-position-receiver --optimize=false --out-dir "$artifacts"
    export LENDING_PROOF_WASM_DIR="$artifacts" POOL_WASM_PATH="$artifacts/pool.wasm"
    export LENDING_WITHDRAW_SNAPSHOT_DIR="$scratch"
    export LENDING_BORROW_SNAPSHOTS="$scratch"
    export LENDING_REPAY_SNAPSHOT_DIR="$scratch"
    export LENDING_LIQUIDATION_SNAPSHOT_DIR="$scratch"
    export LENDING_STRATEGY_SNAPSHOT_DIR="$scratch"
    export LENDING_MULTIPLY_SNAPSHOT_DIR="$scratch"
    export LENDING_SWAP_COLLATERAL_SNAPSHOTS="$scratch"
    export LENDING_COLLATERAL_REPAYMENT_SNAPSHOTS="$scratch"
    export LENDING_FLASH_LOAN_SNAPSHOT_DIR="$scratch"
    export LENDING_FLASH_POSITION_SNAPSHOT_DIR="$scratch"
    export LENDING_POOL_RESERVES_SNAPSHOT_DIR="$scratch"
    export LENDING_PRICE_AGGREGATOR_SNAPSHOT_DIR="$scratch"
    export LENDING_POSITION_NFT_SNAPSHOTS="$scratch"
    export POSITION_NFT_WASM_PATH="$artifacts/position_nft.wasm"
    cargo test --locked -p test-harness \
        --test withdraw_linked_wasm --test borrow_linked_wasm --test repay_linked_wasm \
        --test liquidation_linked_wasm --test strategy_linked_wasm \
        --test pool_reserves_linked_wasm --test position_nft_linked_wasm \
        --test price_aggregator_linked_wasm --test flash_loan_linked_wasm \
        --test flash_position_linked_wasm --test multiply_linked_wasm \
        --test swap_collateral_linked_wasm --test collateral_repayment_linked_wasm \
        --test app_version_linked_wasm --test app_version_arity_linked_wasm -- --ignored

    generate_replay "$scratch/WithdrawClose.lean" "$scratch/basic-created.json" \
        "$verification/withdraw/Replay.lean.in" --after nativeWithdraw "$scratch/withdraw-full-close.json"
    generate_replay "$scratch/WithdrawRisk.lean" "$scratch/price-refreshed.json" \
        "$verification/withdraw/Replay.lean.in" mock_oracle \
        --after nativeWithdraw "$scratch/withdraw-late-risk-rejected.json"
    generate_replay "$scratch/Borrow.lean" "$scratch/borrow-before.json" \
        "$verification/borrow/BorrowReplay.lean.in" mock_oracle --after nativeBorrowed "$scratch/borrow-at-cap.json"
    generate_replay "$scratch/Repay.lean" "$scratch/repay-initial.json" "$verification/repay/Replay.lean.in" \
        --after nativePartial "$scratch/repay-partial.json" --after nativeRefunded "$scratch/repay-refunded.json" \
        --after nativeExact "$scratch/repay-exact.json" --after nativeBulk "$scratch/repay-bulk.json"
    liquidation="$verification/liquidation"
    cat "$liquidation/Request.lean.in" "$liquidation/Replay.lean.in" > "$scratch/Liquidation.lean.in"
    generate_replay "$scratch/Liquidation.lean" "$scratch/liquidation-initial.json" \
        "$scratch/Liquidation.lean.in" mock_oracle \
        --after nativeTransfer "$scratch/liquidation-transfer.json" \
        --after nativeCredit "$scratch/liquidation-credit.json" \
        --after nativeRejected "$scratch/liquidation-authorization-rejected.json"
    cat "$liquidation/Request.lean.in" "$liquidation/ExistingReplay.lean.in" > "$scratch/LiquidationExisting.lean.in"
    generate_replay "$scratch/LiquidationExisting.lean" "$scratch/liquidation-existing-initial.json" \
        "$scratch/LiquidationExisting.lean.in" mock_oracle \
        --after nativeExisting "$scratch/liquidation-credit-existing.json" \
        --after nativeWrongSpoke "$scratch/liquidation-credit-spoke-rejected.json"
    generate_replay "$scratch/SwapDebt.lean" "$scratch/strategy-initial.json" \
        "$verification/strategy/SwapDebtReplay.lean.in" mock_oracle strategy_replay_router \
        --after nativeFull "$scratch/strategy-refinance-full.json" \
        --after nativePartial "$scratch/strategy-refinance-partial.json" \
        --after nativeNoOutput "$scratch/strategy-refinance-no-output.json" \
        --after nativeInsolvent "$scratch/strategy-refinance-insolvent.json"
    generate_replay "$scratch/Multiply.lean" "$scratch/multiply-initial.json" \
        "$verification/strategy/MultiplyReplay.lean.in" mock_oracle strategy_replay_router \
        --after nativeMultiply "$scratch/multiply-opened.json" \
        --after nativeInsolvent "$scratch/multiply-insolvent.json"
    generate_replay "$scratch/SwapCollateral.lean" "$scratch/swap-collateral-initial.json" \
        "$verification/strategy/SwapCollateralReplay.lean.in" mock_oracle strategy_replay_router \
        --after nativeFullClose "$scratch/swap-collateral-full-close.json" \
        --after nativeInsolvent "$scratch/swap-collateral-insolvent.json"
    generate_replay "$scratch/CollateralRepayment.lean" "$scratch/collateral-repayment-initial.json" \
        "$verification/strategy/CollateralRepaymentReplay.lean.in" mock_oracle strategy_replay_router \
        --after nativeClosed "$scratch/collateral-repayment-close.json" \
        --after nativeDebtRemains "$scratch/collateral-repayment-debt-remains.json"
    generate_replay "$scratch/FlashLoan.lean" "$scratch/flash-loan-initial.json" \
        "$verification/strategy/FlashLoanReplay.lean.in" flash_loan_receiver \
        --after feePaid "$scratch/flash-loan-minimum-fee.json" \
        --after shortfall "$scratch/flash-loan-shortfall.json"
    generate_replay "$scratch/FlashPosition.lean" "$scratch/flash-position-initial.json" \
        "$verification/strategy/FlashPositionReplay.lean.in" mock_oracle flash_position_receiver \
        --after nativeOpened "$scratch/flash-position-open.json" \
        --after nativeShort "$scratch/flash-position-collateral-shortfall.json"
    generate_replay "$scratch/PoolReserves.lean" "$scratch/pool-reserves-initial.json" \
        "$verification/pool-endpoints/ReservesReplay.lean.in" \
        --after nativeRenewed "$scratch/pool-reserves-renewed.json" \
        --after nativeMissing "$scratch/pool-reserves-missing.json"
    generate_replay "$scratch/PriceAggregator.lean" "$scratch/oracle-before.json" \
        "$verification/price-aggregator/Replay.lean.in" \
        --after directConstructor "$scratch/direct-constructor.json" \
        --after readOwner "$scratch/read-owner.json" \
        --after readOracle "$scratch/read-oracle.json" \
        --after emptyPrices "$scratch/empty-prices.json" \
        --after emptyQuotes "$scratch/empty-quotes.json" \
        --after unknownQuotes "$scratch/unknown-quotes.json" \
        --after unknownPrices "$scratch/unknown-prices.json" \
        --after unknownSpread "$scratch/unknown-spread.json" \
        --after unauthorizedBand "$scratch/unauthorized-band.json" \
        --after unknownBand "$scratch/unknown-band.json"
    nft_snapshots=()
    for event_path in "$scratch"/nft_*.events.json; do
        snapshot="$(basename "$event_path" .events.json)"
        nft_snapshots+=(--after "$snapshot" "$scratch/$snapshot.json")
    done
    generate_replay "$scratch/PositionNft.lean" "$scratch/position-nft-initial.json" \
        "$verification/position-nft/Replay.lean.in" "${nft_snapshots[@]}"
fi

# These checks consume immutable proof artifacts and separate replay inputs.
# Wait for the entire batch before the scratch directory can be removed.
check_pids=()
check_logs=()
check_count=0
flush_supply_checks() {
    local index status=0
    for index in "${!check_pids[@]}"; do
        if ! wait "${check_pids[$index]}"; then
            status=1
        fi
        cat "${check_logs[$index]}"
    done
    check_pids=()
    check_logs=()
    return "$status"
}

supply_check() {
    if [[ $scope != supply || $supply_jobs == 1 ]]; then
        "$@"
        return
    fi
    local log="$scratch/supply-check-$check_count.log"
    check_count=$((check_count + 1))
    "$@" >"$log" 2>&1 &
    check_pids+=("$!")
    check_logs+=("$log")
    if (( ${#check_pids[@]} >= supply_jobs )); then
        flush_supply_checks
    fi
}

cd "$proof_workspace"
supply_check "${lakeproof[@]}" env lean SupplyReceiptProof.lean
supply_check "${lakeproof[@]}" env lean OwnerProofAudit.lean
if [[ $# -eq 3 ]]; then
    supply_check "${lakeproof[@]}" env lean --run SacSupply.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run ReceiptEncodingCheck.lean "$artifacts/controller.wasm" "$artifacts/pool.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run SupplyActionMapCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run SupplyActionReturnCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run SupplyEntryVectorCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run SupplyAggregationCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run SupplyAggregationInitCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean --run PoolSupplyDispatch.lean "$artifacts/controller.wasm" "$artifacts/pool.wasm"
    if [[ -n $foundation_candidate ]]; then
        cat >"$scratch/PoolSupplyEntryCheck.lean" <<'LEAN'
import PoolSupplyLinked

#eval show IO Unit from do
  let some path ← IO.getEnv "LENDING_POOL_ENTRY_WASM"
    | throw (IO.userError "missing Pool Wasm path")
  LendingSupply.PoolSupplyLinked.checkPoolSupplyEntryArtifact path
LEAN
        supply_check env LENDING_POOL_ENTRY_WASM="$artifacts/pool.wasm" \
            "${lakeproof[@]}" env lean -DwarningAsError=true "$scratch/PoolSupplyEntryCheck.lean"
    fi
    supply_check "${lakeproof[@]}" env lean --run OwnerOfEntry.lean "$artifacts/position_nft.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run SupplyPauseCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run PauseStorageCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run PauseReaderCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run SupplyPausedCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run CheckSupplyAuthorization.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run FlashOngoingRejectCheck.lean "$artifacts/controller.wasm"
    supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run SpokeCap.lean "$artifacts/controller.wasm"
fi
supply_check "${lakeproof[@]}" env lean --run "$scratch/Basic.lean" "${common[@]}"
supply_check "${lakeproof[@]}" env lean --run "$scratch/Price.lean" "${common[@]}" "$artifacts/mock_oracle.wasm"
supply_check "${lakeproof[@]}" env lean -DwarningAsError=true --run "$scratch/Pause.lean" "${common[@]}"
flush_supply_checks

if [[ $scope == all ]]; then
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        BorrowAuthorization.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        PoolBorrowOwnerCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        PoolCheck.lean "$artifacts/controller.wasm" "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run PoolWithdrawDebitCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        PoolRepayCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        ControllerRepayEntryCheck.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        RepayMeasuredHandoffProbe.lean "$artifacts/controller.wasm"
    LENDING_REPAY_CONTROLLER_WASM="$artifacts/controller.wasm" \
        "${lakeproof[@]}" env lean -DwarningAsError=true RepaySacBalanceProbe.lean
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        LiquidationEntry.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        CreditReceiver.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        PoolStrategy.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        SwapGuardCheck.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        LiquidationCurve.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        SpokeAssetRisk.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        SpokeCheck.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        SpokeInit.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        PoolRateSlope.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean --run "$scratch/WithdrawClose.lean" close "${common[@]}"
    "${lakeproof[@]}" env lean --run "$scratch/WithdrawRisk.lean" risk "${common[@]}" "$artifacts/mock_oracle.wasm"
    "${lakeproof[@]}" env lean --run "$scratch/Borrow.lean" "${common[@]}" "$artifacts/mock_oracle.wasm"
    "${lakeproof[@]}" env lean --run "$scratch/Repay.lean" "${common[@]}"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$scratch/Liquidation.lean" "${common[@]}" "$artifacts/mock_oracle.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$scratch/LiquidationExisting.lean" "${common[@]}" "$artifacts/mock_oracle.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$scratch/SwapDebt.lean" "${common[@]}" "$artifacts/mock_oracle.wasm" "$artifacts/strategy_replay_router.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$scratch/FlashLoan.lean" "${common[@]}" "$artifacts/flash_loan_receiver.wasm"
    for strategy in Multiply SwapCollateral CollateralRepayment; do
        "${lakeproof[@]}" env lean -DwarningAsError=true --run \
            "$scratch/$strategy.lean" "${common[@]}" "$artifacts/mock_oracle.wasm" "$artifacts/strategy_replay_router.wasm"
    done
    "$verification/strategy/run-collateral-net-settle.sh" "$foundation" "$artifacts"
    "$verification/strategy/run-blend-migration.sh" "$foundation" "$artifacts"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$scratch/FlashPosition.lean" "${common[@]}" "$artifacts/mock_oracle.wasm" "$artifacts/flash_position_receiver.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run AppVersionReadCheck.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run AppVersionReleaseProbe.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run MarketTtl.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run PoolU64ResultCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run PoolSupplyAccountingCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run PoolSupplyCeilingCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run PoolHalfUpValuationCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run PoolHalfUpReplay.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run PoolMarketCommitCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run PoolFlashMinimumCheck.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$verification/pool-endpoints/ElapsedTime.lean" "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run ReservesResult.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$verification/pool-endpoints/ReservesMissing.lean" "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$verification/pool-endpoints/ReservesKeyVector.lean" "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run CheckReservesDecode.lean "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run "$scratch/PoolReserves.lean" "${common[@]}"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run TotalSupplyReleaseProbe.lean "$artifacts/position_nft.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run "$scratch/PositionNft.lean" "${common[@]}"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$verification/price-aggregator/PublicEntry.lean" "$artifacts/price_aggregator.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$verification/price-aggregator/OwnerReturn.lean" "$artifacts/price_aggregator.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run \
        "$verification/price-aggregator/OwnerRenewal.lean" "$artifacts/price_aggregator.wasm"
    "${lakeproof[@]}" env lean -DwarningAsError=true --run "$scratch/PriceAggregator.lean" "${common[@]}"
    "$verification/price-aggregator/run-deployment.sh" "$foundation" "$artifacts"
    "$verification/price-aggregator/run-resolution.sh" "$foundation" "$artifacts"
    "${lakeproof[@]}" env lean -DwarningAsError=true "$verification/shared/ResolvedWasmChild.lean"
    "${lakeproof[@]}" env lean -DwarningAsError=true "$verification/shared/DeploymentGrantMatching.lean"
fi

if "$release_gate"; then
    python3 -B "$verification/inventory/gate.py" \
        "$artifacts" "$revision" "$proof_workspace" "${lakeproof[@]}"
fi
