#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 2 ]]; then
    printf 'Usage: %s /path/to/built/soroban-lean /path/to/v2.1.0-wasm\n' "$0" >&2
    exit 2
fi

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
artifacts="$scratch/wasm"
mkdir "$artifacts"
wasm=()
for contract in controller pool position_nft price_aggregator; do
    cp "$inputs/$contract.wasm" "$artifacts/"
    wasm+=("$artifacts/$contract.wasm")
done
(cd "$artifacts" && shasum -a 256 -c "$supply/v2.1.0.sha256")

test_name=metered_position_nft_total_supply_reads_absent_and_present_counters
cd "$lending"
LENDING_PROOF_WASM_DIR="$artifacts" LENDING_METERED_NFT_SNAPSHOTS="$scratch" \
    cargo test --locked -p test-harness --test position_nft_total_supply_metered \
    -- --ignored --exact "$test_name" --format pretty | tee "$scratch/test.log"
grep -Fxq "test $test_name ... ok" "$scratch/test.log" || {
    printf '%s\n' 'The enforcing native metering fixture did not run successfully' >&2
    exit 1
}

replay="$scratch/NftSupply.lean"
cat "$supply/LedgerProjection.lean.in" > "$replay"
python3 "$supply/project_snapshot.py" "$scratch/nft-metered-empty.json" "$artifacts" \
    --position-nft-only --after nativePopulated "$scratch/nft-metered-populated.json" >> "$replay"
cat "$here/PositionNftSupplyReplay.lean.in" >> "$replay"
LEAN_PATH="$foundation/.lake/build/lib/lean" \
    elan run "$(cat "$supply/lean-toolchain")" lean -DwarningAsError=true --run "$replay" "${wasm[@]}"
