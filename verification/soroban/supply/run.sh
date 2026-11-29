#!/usr/bin/env bash
set -euo pipefail

git_source=false
if [[ ${1:-} == --published ]]; then
    shift
    set -- --foundation-git https://github.com/mihaieremia/soroban-lean.git "$@"
fi
if [[ ${1:-} == --foundation-git ]]; then
    git_source=true
    shift
fi
if [[ $# -lt 1 || $# -gt 3 || (${3:-v2.1.0} != v2.1.0) ]]; then
    printf 'Usage: %s {--published | /path/to/soroban-lean | --foundation-git URL} [/path/to/deploy-wasm [v2.1.0]]\n' "$0" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
lending="$(cd "$here/../../.." && pwd)"
if "$git_source"; then
    foundation_git="$1"
else
    foundation_git="$(git -C "$1" rev-parse --show-toplevel)"
fi
inputs="$(cd "${2:-$lending/artifacts/wasm/deploy}" && pwd)"
scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT

artifacts="$scratch/wasm"
mkdir "$artifacts"
files=(controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm)
for file in "${files[@]}" mock_oracle.wasm; do
    cp "$inputs/$file" "$artifacts/$file"
done
if [[ $# -eq 3 ]]; then
    (cd "$artifacts" && shasum -a 256 -c "$here/v2.1.0.sha256")
fi
(cd "$artifacts" && shasum -a 256 "${files[@]}" mock_oracle.wasm)
common=()
for file in "${files[@]}"; do
    common+=("$artifacts/$file")
done

proof_workspace="$scratch/lean"
mkdir "$proof_workspace"
cp "$here"/{lakefile.lean,lean-toolchain,ReceiptSubtraction.lean,BalanceRequest.lean,TransferRequest.lean,SacSupply.lean,OwnerStorage.lean,OwnerOfEntry.lean} \
    "$proof_workspace/"
cp "$here"/{SupplyReceiptProof.lean,OwnerProofAudit.lean} "$proof_workspace/"
cp "$here/PoolSupplyDispatch.lean" "$proof_workspace/"
cd "$proof_workspace"
lakeproof=(elan run "$(cat lean-toolchain)" lake -K "sorobanLeanGit=$foundation_git")
"${lakeproof[@]}" --keep-toolchain update soroban_lean
revision="$(python3 - "$foundation_git" <<'PY'
import json
from pathlib import Path
import re
import sys

packages = json.loads(Path("lake-manifest.json").read_text())["packages"]
entry = next(package for package in packages if package["name"] == "soroban_lean")
revision = entry["rev"]
if (entry["type"] != "git" or entry["url"] != sys.argv[1]
        or entry["inputRev"] != revision or not re.fullmatch(r"[0-9a-f]{40}", revision)):
    sys.exit("Lake did not resolve SorobanLean from the requested Git source at its exact pin")
print(revision)
PY
)"
foundation="$proof_workspace/.lake/packages/soroban_lean"
if [[ "$(git -C "$foundation" rev-parse HEAD)" != "$revision" ||
      -n "$(git -C "$foundation" status --porcelain --untracked-files=all)" ]]; then
    printf 'SorobanLean checkout differs from pinned commit %s\n' "$revision" >&2
    exit 1
fi
cmp lean-toolchain "$foundation/lean-toolchain"
printf 'Pinned SorobanLean commit %s\n' "$revision"
"${lakeproof[@]}" build SorobanLean LendingSupply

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

cd "$proof_workspace"
"${lakeproof[@]}" env lean SupplyReceiptProof.lean
"${lakeproof[@]}" env lean OwnerProofAudit.lean
if [[ $# -eq 3 ]]; then
    "${lakeproof[@]}" env lean --run SacSupply.lean "$artifacts/controller.wasm"
    "${lakeproof[@]}" env lean --run PoolSupplyDispatch.lean "$artifacts/controller.wasm" "$artifacts/pool.wasm"
    "${lakeproof[@]}" env lean --run OwnerOfEntry.lean "$artifacts/position_nft.wasm"
fi
"${lakeproof[@]}" env lean --run "$scratch/Basic.lean" "${common[@]}"
"${lakeproof[@]}" env lean --run "$scratch/Price.lean" "${common[@]}" "$artifacts/mock_oracle.wasm"
