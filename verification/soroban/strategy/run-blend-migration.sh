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
oracle_fixture_hash=7d85cd7893d814ed1e7e8fd1c889a129cb8450a4fa1cd8636220ce955bf08fac
blend_fixture_hash=a41fc53d6753b6c04eb15b021c55052366a4c8e0e21bc72700f461264ec1350e
backstop_fixture_hash=a9d0b0f6db44d618f99ddddeb6380cc506f487162beb03993f55fcf5c3b627e3

[[ "$(git -C "$foundation" rev-parse HEAD)" == "$revision" ]]
[[ -z "$(git -C "$foundation" status --porcelain --untracked-files=all)" ]]
cmp "$supply/lean-toolchain" "$foundation/lean-toolchain"

scratch="$(mktemp -d)"
trap 'rm -rf "$scratch"' EXIT
artifacts="$scratch/wasm"
mkdir "$artifacts"
release=(controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm)
for file in "${release[@]}" mock_oracle.wasm; do
    cp "$inputs/$file" "$artifacts/$file"
done
cp "$lending/tests/integration/fixtures/blend/blend_pool.wasm" "$artifacts/"
cd "$lending"
stellar contract build --locked --package mock-blend-backstop \
    --optimize=false --out-dir "$artifacts"
(
    cd "$artifacts"
    shasum -a 256 -c "$supply/v2.1.0.sha256"
    printf '%s  %s\n' "$oracle_fixture_hash" mock_oracle.wasm "$blend_fixture_hash" blend_pool.wasm \
        "$backstop_fixture_hash" mock_blend_backstop.wasm | shasum -a 256 -c
)

test_name=blend_migration_compiled_sweeps_collateral_and_restores_late_rejection
LENDING_PROOF_WASM_DIR="$artifacts" POOL_WASM_PATH="$artifacts/pool.wasm" \
LENDING_BLEND_MIGRATION_SNAPSHOT_DIR="$scratch" \
    cargo test --locked -p test-harness --test blend_migration_linked_wasm \
    -- --ignored --exact "$test_name" --format pretty | tee "$scratch/native.log"
if ! grep -Fxq "test $test_name ... ok" "$scratch/native.log"; then
    printf '%s\n' 'The enforcing native Blend migration fixture did not run successfully' >&2
    exit 1
fi

replay="$scratch/BlendMigration.lean"
cat "$supply/LedgerProjection.lean.in" > "$replay"
python3 "$supply/project_snapshot.py" "$scratch/blend-migration-initial.json" "$artifacts" \
    mock_oracle blend_pool mock_blend_backstop \
    --after nativeMigrated "$scratch/blend-migration-created.json" \
    --after nativeEmpty "$scratch/blend-migration-empty.json" \
    --after nativeCap "$scratch/blend-migration-cap.json" >> "$replay"
cat "$supply/Supply.lean.in" "$here/BlendMigrationReplay.lean.in" >> "$replay"

wasm=()
for file in "${release[@]}" mock_oracle.wasm blend_pool.wasm mock_blend_backstop.wasm; do
    wasm+=("$artifacts/$file")
done
LEAN_PATH="$foundation/.lake/build/lib/lean" \
    elan run "$(cat "$supply/lean-toolchain")" lean -DwarningAsError=true --run "$replay" "${wasm[@]}"
