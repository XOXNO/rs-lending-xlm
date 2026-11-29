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

for contract in controller pool position_nft price_aggregator; do
    cp "$inputs/$contract.wasm" "$scratch/"
done
(cd "$scratch" && shasum -a 256 -c "$here/../supply/v2.1.0.sha256")

test_name=repay_rejects_absent_and_nonmatching_source_account_grants
cd "$lending"
LENDING_PROOF_WASM_DIR="$scratch" cargo test --locked -p test-harness \
    --test repay_caller_grants_linked_wasm -- --ignored --exact "$test_name" --format pretty |
    tee "$scratch/test.log"
grep -Fxq "test $test_name ... ok" "$scratch/test.log" || {
    printf '%s\n' 'The enforcing native repay source-account grants fixture did not run successfully' >&2
    exit 1
}
