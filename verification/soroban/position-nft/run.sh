#!/usr/bin/env bash
set -euo pipefail

if [[ $# != 2 ]]; then
    printf 'Usage: %s /path/to/soroban-lean-git /path/to/v2.1.0-wasm\n' "$0" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
shared="$here/../supply"
lending="$(cd "$here/../../.." && pwd)"
foundation="$(git -C "$1" rev-parse --show-toplevel)"
inputs="$(cd "$2" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

artifacts="$scratch/wasm"
mkdir "$artifacts"
contracts=(controller pool position_nft price_aggregator)
for name in "${contracts[@]}"; do
    cp "$inputs/$name.wasm" "$artifacts/"
done
(cd "$artifacts" && shasum -a 256 -c "$shared/v2.1.0.sha256")

cd "$lending"
LENDING_PROOF_WASM_DIR="$artifacts" POOL_WASM_PATH="$artifacts/pool.wasm" \
    POSITION_NFT_WASM_PATH="$artifacts/position_nft.wasm" LENDING_POSITION_NFT_SNAPSHOTS="$scratch" \
    cargo test --locked -p test-harness --test position_nft_linked_wasm -- --ignored

snapshots=()
for event_path in "$scratch"/nft_*.events.json; do
    name="$(basename "$event_path" .events.json)"
    snapshots+=(--after "$name" "$scratch/$name.json")
done
cat "$shared/LedgerProjection.lean.in" > "$scratch/NftReplay.lean"
python3 "$shared/project_snapshot.py" "$scratch/position-nft-initial.json" "$artifacts" \
    "${snapshots[@]}" >> "$scratch/NftReplay.lean"
cat "$here/Replay.lean.in" >> "$scratch/NftReplay.lean"

proof_workspace="$scratch/proof"
mkdir "$proof_workspace"
cp "$shared"/{lakefile.lean,lean-toolchain} "$proof_workspace/"
cd "$proof_workspace"
lakeproof=(elan run "$(cat lean-toolchain)" lake -K "sorobanLeanGit=$foundation")
"${lakeproof[@]}" --keep-toolchain update soroban_lean
pinned_checkout="$proof_workspace/.lake/packages/soroban_lean"
pin=681b149eb63acc88f7688628dc5cf112d15c0900
if [[ "$(git -C "$pinned_checkout" rev-parse HEAD)" != "$pin" ||
      -n "$(git -C "$pinned_checkout" status --porcelain --untracked-files=all)" ]]; then
    printf 'The Soroban Lean dependency must match pin %s.\n' "$pin" >&2
    exit 1
fi
cmp lean-toolchain "$pinned_checkout/lean-toolchain"
"${lakeproof[@]}" build SorobanLean
lean_lib="$proof_workspace/.lake/build/lib/lean"
mkdir -p "$lean_lib"
cp "$here/TotalSupplyReturn.lean" "$proof_workspace/"
"${lakeproof[@]}" env lean -DwarningAsError=true -o "$lean_lib/TotalSupplyReturn.olean" \
    "$proof_workspace/TotalSupplyReturn.lean"
"${lakeproof[@]}" env lean -DwarningAsError=true --run \
    "$here/TotalSupplyReleaseProbe.lean" "$artifacts/position_nft.wasm"
"${lakeproof[@]}" env lean -DwarningAsError=true --run "$scratch/NftReplay.lean" \
    "$artifacts"/{controller,pool,position_nft,price_aggregator}.wasm
