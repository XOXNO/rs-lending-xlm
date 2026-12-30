#!/usr/bin/env bash
# Run from any directory with the matching SorobanLean library already built.
set -euo pipefail
here=$(cd "$(dirname "$0")" && pwd)
root=$(cd "$here/../../../.." && pwd)
srbl=${SRBL_HOME:-"$root/../soroban-lean"}
toolchain=$(cat "$srbl/lean-toolchain")
export LEAN_PATH="$srbl/.lake/build/lib/lean"
cd "$root"
lean "+$toolchain" "$here/Vault.lean"
vectors=$(mktemp)
trap 'rm -f "$vectors"' EXIT
lean "+$toolchain" --run "$here/Vectors.lean" >"$vectors"
diff -u "$here/quotes.in" "$vectors"
cargo test --locked -p xoxno-vault --lib rust_quotes_match_the_soroban_lean_model
