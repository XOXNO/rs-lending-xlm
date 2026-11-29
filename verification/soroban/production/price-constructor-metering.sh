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

test_name=direct_price_constructor_admission_is_metered_before_guest_dispatch
cd "$lending"
LENDING_PROOF_WASM_DIR="$scratch" cargo test --locked -p test-harness \
    --test price_constructor_metered -- --ignored --exact "$test_name" --format pretty |
    tee "$scratch/test.log"
grep -Fxq "test $test_name ... ok" "$scratch/test.log" || {
    printf '%s\n' 'The enforcing native metering fixture did not run successfully' >&2
    exit 1
}
