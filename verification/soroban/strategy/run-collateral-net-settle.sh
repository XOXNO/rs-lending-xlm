#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
    printf 'Usage: %s /path/to/built/soroban-lean /path/to/v2.1.0-wasm\n' "$0" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
supply="$(cd "$here/../supply" && pwd)"
lending="$(cd "$here/../../.." && pwd)"
foundation="$(cd "$1" && pwd)"
inputs="$(cd "$2" && pwd)"
revision=681b149eb63acc88f7688628dc5cf112d15c0900
oracle_fixture_hash=7d85cd7893d814ed1e7e8fd1c889a129cb8450a4fa1cd8636220ce955bf08fac

[[ "$(git -C "$foundation" rev-parse HEAD)" == "$revision" ]]
[[ -z "$(git -C "$foundation" status --porcelain --untracked-files=all)" ]]
cmp "$supply/lean-toolchain" "$foundation/lean-toolchain"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
artifacts="$scratch/wasm"
mkdir "$artifacts"
wasm=(controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm mock_oracle.wasm)
for file in "${wasm[@]}"; do
    cp "$inputs/$file" "$artifacts/$file"
done
(
    cd "$artifacts"
    shasum -a 256 -c "$supply/v2.1.0.sha256"
    printf '%s  mock_oracle.wasm\n' "$oracle_fixture_hash" | shasum -a 256 -c
)

test_name=collateral_net_settle_compiled_reconciles_shares_and_rolls_back
cd "$lending"
LENDING_PROOF_WASM_DIR="$artifacts" POOL_WASM_PATH="$artifacts/pool.wasm" \
LENDING_COLLATERAL_NET_SETTLE_SNAPSHOT_DIR="$scratch" \
    cargo test --locked -p test-harness --test collateral_net_settle_linked_wasm \
    -- --ignored --exact "$test_name" --format pretty | tee "$scratch/native.log"
if ! grep -Fxq "test $test_name ... ok" "$scratch/native.log"; then
    printf '%s\n' 'The enforcing native collateral net settlement fixture did not run successfully' >&2
    exit 1
fi

replay="$scratch/CollateralNetSettle.lean"
cat "$supply/LedgerProjection.lean.in" > "$replay"
python3 "$supply/project_snapshot.py" "$scratch/collateral-net-initial.json" "$artifacts" mock_oracle \
    --after nativeSettled "$scratch/collateral-net-settled.json" \
    --after nativeRouteRejected "$scratch/collateral-net-route-rejected.json" \
    --after nativeCloseRejected "$scratch/collateral-net-close-rejected.json" >> "$replay"
cat "$supply/Supply.lean.in" "$here/CollateralNetSettleReplay.lean.in" >> "$replay"

common=()
for file in "${wasm[@]}"; do
    common+=("$artifacts/$file")
done
LEAN_PATH="$foundation/.lake/build/lib/lean" \
    elan run "$(cat "$supply/lean-toolchain")" lean -DwarningAsError=true --run "$replay" "${common[@]}"
