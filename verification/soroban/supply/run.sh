#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 3 || (${3:-v2.1.0} != v2.1.0) ]]; then
    printf 'Usage: %s /path/to/soroban-lean [/path/to/deploy-wasm [v2.1.0]]\n' "$0" >&2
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
if [[ $# -eq 3 ]]; then
    (cd "$artifacts" && shasum -a 256 -c "$here/v2.1.0.sha256")
fi
shasum -a 256 "${common[@]}" "$artifacts/mock_oracle.wasm"
git -C "$foundation" rev-parse HEAD

cd "$lending"
LENDING_PROOF_WASM_DIR="$artifacts" POOL_WASM_PATH="$artifacts/pool.wasm" \
LENDING_SUPPLY_SNAPSHOT="$scratch/basic.json" LENDING_PRICE_SUPPLY_SNAPSHOT="$scratch/price.json" \
LENDING_SUPPLY_AFTER_DIR="$scratch" \
    cargo test --locked -p test-harness --test supply_linked_wasm -- --ignored

cat "$here/LedgerProjection.lean.in" > "$scratch/Basic.lean"
python3 "$here/project_snapshot.py" "$scratch/basic.json" "$artifacts" \
    --after nativeCreated "$scratch/basic-created.json" \
    --after nativeToppedUp "$scratch/basic-topped-up.json" >> "$scratch/Basic.lean"
cat "$here/Supply.lean.in" "$here/Replay.lean.in" >> "$scratch/Basic.lean"

cat "$here/LedgerProjection.lean.in" > "$scratch/Price.lean"
python3 "$here/project_snapshot.py" "$scratch/price.json" "$artifacts" mock_oracle \
    --after nativeRefreshed "$scratch/price-refreshed.json" \
    --after nativeSupplied "$scratch/price-supplied.json" >> "$scratch/Price.lean"
cat "$here/Supply.lean.in" "$here/PriceReplay.lean.in" >> "$scratch/Price.lean"

cd "$foundation"
lake build SorobanLean
if [[ $# -eq 3 ]]; then
    lake env lean --run "$here/SacSupply.lean" "$artifacts/controller.wasm"
else
    lake env lean "$here/SacSupply.lean"
fi
lake env lean -R "$here" -o "$scratch/OwnerStorage.olean" "$here/OwnerStorage.lean"
if [[ $# -eq 3 ]]; then
    LEAN_PATH="$scratch${LEAN_PATH:+:$LEAN_PATH}" \
        lake env lean --run "$here/OwnerOfEntry.lean" "$artifacts/position_nft.wasm"
fi
lake env lean --run "$scratch/Basic.lean" "${common[@]}"
lake env lean --run "$scratch/Price.lean" "${common[@]}" "$artifacts/mock_oracle.wasm"
