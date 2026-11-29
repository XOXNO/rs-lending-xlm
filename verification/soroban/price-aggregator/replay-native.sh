#!/usr/bin/env bash
set -euo pipefail

[[ $# -eq 1 ]] || {
    printf 'Usage: %s /path/to/v2.1.0-wasm\n' "$0" >&2
    exit 2
}

here="$(cd "$(dirname "$0")" && pwd)"
supply="$(cd "$here/../supply" && pwd)"
lending="$(cd "$here/../../.." && pwd)"
inputs="$(cd "$1" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

artifacts="$scratch/artifacts"
mkdir "$artifacts"
for file in controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm; do
    cp "$inputs/$file" "$artifacts/$file"
done
(cd "$artifacts" && shasum -a 256 -c "$supply/v2.1.0.sha256")

cd "$lending"
LENDING_PRICE_AGGREGATOR_SNAPSHOT_DIR="$scratch" LENDING_PROOF_WASM_DIR="$artifacts" \
    POOL_WASM_PATH="$artifacts/pool.wasm" \
    cargo test --locked -p test-harness --test price_aggregator_linked_wasm \
        -- --ignored --exact empty_registry_reads_and_owner_guard

[[ -s "$scratch/direct-constructor.json" && -s "$scratch/direct-constructor.events.json" ]] || {
    printf '%s\n' 'Missing enforcing native constructor replay outcome' >&2
    exit 1
}
