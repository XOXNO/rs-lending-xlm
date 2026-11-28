#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    printf 'Usage: %s /path/to/soroban-lean [/path/to/deploy-wasm]\n' "$0" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
lending="$(cd "$here/../../.." && pwd)"
foundation="$(cd "$1" && pwd)"
artifacts="$(cd "${2:-$lending/artifacts/wasm/deploy}" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

common=("$artifacts/controller.wasm" "$artifacts/pool.wasm"
        "$artifacts/position_nft.wasm" "$artifacts/price_aggregator.wasm")
shasum -a 256 "${common[@]}" "$artifacts/mock_oracle.wasm"
git -C "$foundation" rev-parse HEAD

cd "$lending"
LENDING_PROOF_WASM_DIR="$artifacts" POOL_WASM_PATH="$artifacts/pool.wasm" \
LENDING_SUPPLY_SNAPSHOT="$scratch/basic.json" LENDING_PRICE_SUPPLY_SNAPSHOT="$scratch/price.json" \
    cargo test --locked -p test-harness --test supply_linked_wasm -- --ignored

python3 "$here/project_snapshot.py" "$scratch/basic.json" "$artifacts" > "$scratch/Basic.lean"
cat "$here/Supply.lean.in" "$here/Replay.lean.in" >> "$scratch/Basic.lean"
python3 "$here/project_snapshot.py" "$scratch/price.json" "$artifacts" mock_oracle > "$scratch/Price.lean"
cat "$here/Supply.lean.in" "$here/PriceReplay.lean.in" >> "$scratch/Price.lean"

cd "$foundation"
lake build SorobanLean
lake env lean --run "$scratch/Basic.lean" "${common[@]}"
lake env lean --run "$scratch/Price.lean" "${common[@]}" "$artifacts/mock_oracle.wasm"
