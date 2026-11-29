#!/usr/bin/env bash
set -euo pipefail

[[ $# -eq 2 ]] || {
    printf 'Usage: %s /path/to/built/soroban-lean /path/to/v2.1.0-wasm\n' "$0" >&2
    exit 2
}

here="$(cd "$(dirname "$0")" && pwd)"
supply="$(cd "$here/../supply" && pwd)"
foundation="$(cd "$1" && pwd)"
inputs="$(cd "$2" && pwd)"
revision=681b149eb63acc88f7688628dc5cf112d15c0900

[[ "$(git -C "$foundation" rev-parse HEAD)" == "$revision" ]]
[[ -z "$(git -C "$foundation" status --porcelain --untracked-files=all)" ]]
cmp "$supply/lean-toolchain" "$foundation/lean-toolchain"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
cp "$inputs/price_aggregator.wasm" "$scratch/"
cp "$supply/ReceiptSubtraction.lean" "$supply/ContractError.lean" "$here/PriceResolutionError.lean" "$scratch/"
cd "$scratch"
grep '  price_aggregator\.wasm$' "$supply/v2.1.0.sha256" | shasum -a 256 -c

export LEAN_PATH="$scratch:$foundation/.lake/build/lib/lean"
lean=(elan run "$(cat "$supply/lean-toolchain")" lean -DwarningAsError=true)
for module in ReceiptSubtraction ContractError; do
    "${lean[@]}" -o "$scratch/$module.olean" "$scratch/$module.lean"
done
"${lean[@]}" --run "$scratch/PriceResolutionError.lean" "$scratch/price_aggregator.wasm"
