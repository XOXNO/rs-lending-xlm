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

for file in controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm; do
    cp "$inputs/$file" "$scratch/$file"
done
(cd "$scratch" && shasum -a 256 -c "$supply/v2.1.0.sha256")

cd "$lending"
for test_name in price_aggregator_deployment_commits_owner_event_and_ttl \
    lending_deployment_requires_exact_source_account_grant; do
    LENDING_PROOF_WASM_DIR="$scratch" cargo test --locked -p test-harness \
        --test price_aggregator_deployment_linked_wasm \
        -- --ignored --exact "$test_name" --format pretty | tee "$scratch/native.log"
    grep -Fxq "test $test_name ... ok" "$scratch/native.log" || {
        printf '%s\n' 'The enforcing native deployment fixture did not run successfully' >&2
        exit 1
    }
done
