#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'Usage: %s /path/to/v2.1.0-wasm\n' "$0" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
lending="$(cd "$here/../../.." && pwd)"
artifacts="$(cd "$1" && pwd)"
(cd "$artifacts" && shasum -a 256 -c "$here/../supply/v2.1.0.sha256")

test_name=direct_constructor_calls_fail_before_guest_entry
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
cd "$lending"
LENDING_PROOF_WASM_DIR="$artifacts" cargo test --locked -p test-harness \
    --test reserved_constructors_linked_wasm -- --ignored --exact "$test_name" --format pretty |
    tee "$scratch/test.log"
grep -Fxq "test $test_name ... ok" "$scratch/test.log" || {
    printf '%s\n' 'The enforcing native reserved constructor replay did not run successfully' >&2
    exit 1
}
