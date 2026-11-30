#!/usr/bin/env bash
set -euo pipefail

[[ $# -eq 2 ]] || {
    printf 'Usage: %s /path/to/built/soroban-lean /path/to/v2.1.0-wasm\n' "$0" >&2
    exit 2
}

here="$(cd "$(dirname "$0")" && pwd)"
supply="$(cd "$here/../supply" && pwd)"
lending="$(cd "$here/../../.." && pwd)"
foundation="$(cd "$1" && pwd)"
inputs="$(cd "$2" && pwd)"
revision=681b149eb63acc88f7688628dc5cf112d15c0900

[[ "$(git -C "$foundation" rev-parse HEAD)" == "$revision" ]]
[[ -z "$(git -C "$foundation" status --porcelain --untracked-files=all)" ]]
cmp "$supply/lean-toolchain" "$foundation/lean-toolchain"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
artifacts="$scratch/artifacts"
mkdir "$artifacts"
files=(controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm)
common=()
for file in "${files[@]}"; do
    cp "$inputs/$file" "$artifacts/$file"
    common+=("$artifacts/$file")
done
(cd "$artifacts" && shasum -a 256 -c "$supply/v2.1.0.sha256")

cd "$lending"
LENDING_PRICE_AGGREGATOR_SNAPSHOT_DIR="$scratch" LENDING_PROOF_WASM_DIR="$artifacts" \
    POOL_WASM_PATH="$artifacts/pool.wasm" \
    cargo test --locked -p test-harness --test price_aggregator_linked_wasm -- --ignored

{
    cat "$supply/LedgerProjection.lean.in"
    python3 "$supply/project_snapshot.py" "$scratch/oracle-before.json" "$artifacts" \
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
    cat "$supply/Supply.lean.in" "$here/Replay.lean.in"
} > "$scratch/PriceAggregator.lean"

cd "$foundation"
elan run "$(cat lean-toolchain)" lake env lean -DwarningAsError=true \
    --run "$here/PublicEntry.lean" "$artifacts/price_aggregator.wasm"
elan run "$(cat lean-toolchain)" lake env lean -DwarningAsError=true \
    --run "$here/OwnerReturn.lean" "$artifacts/price_aggregator.wasm"
elan run "$(cat lean-toolchain)" lake env lean -DwarningAsError=true \
    --run "$scratch/PriceAggregator.lean" "${common[@]}"
