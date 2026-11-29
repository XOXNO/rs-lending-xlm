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
artifacts="$scratch/artifacts"
mkdir "$artifacts"
paths=()
for file in controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm; do
    cp "$inputs/$file" "$artifacts/$file"
    paths+=("$artifacts/$file")
done
(cd "$artifacts" && shasum -a 256 -c "$supply/v2.1.0.sha256")

"$here/run-deployment-native.sh" "$artifacts"

cp "$here"/DeploymentCreation.lean "$here"/DeploymentReplay.lean "$scratch/"
cd "$scratch"
export LEAN_PATH="$scratch:$foundation/.lake/build/lib/lean"
lean=(elan run "$(cat "$supply/lean-toolchain")" lean -DwarningAsError=true)
"${lean[@]}" -o "$scratch/DeploymentCreation.olean" "$scratch/DeploymentCreation.lean"
"${lean[@]}" --run "$scratch/DeploymentReplay.lean" "${paths[@]}"
