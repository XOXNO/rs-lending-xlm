#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'Usage: %s /path/to/v2.1.0-wasm\n' "$0" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
lending="$(cd "$here/../../.." && pwd)"
inputs="$(cd "$1" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

for file in controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm; do
    cp "$inputs/$file" "$scratch/$file"
done
(cd "$scratch" && shasum -a 256 -c "$here/../supply/v2.1.0.sha256")

test_name=supply_requires_caller_authorization_before_validating_payments
cd "$lending"
LENDING_PROOF_WASM_DIR="$scratch" POOL_WASM_PATH="$scratch/pool.wasm" \
    cargo test --locked -p test-harness --test supply_authorization_linked_wasm \
    -- --ignored --exact "$test_name" --format pretty | tee "$scratch/native.log"
if ! grep -Fxq "test $test_name ... ok" "$scratch/native.log"; then
    printf '%s\n' 'The enforcing native Supply caller authorization fixture did not run successfully' >&2
    exit 1
fi
