#!/usr/bin/env bash
# One canonical build for release and manual E2E. Fixtures never write candidates.
set -euo pipefail
mode="${1:-candidate}"
root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$root"
# Cargo gives these variables precedence over build.rustflags. Pin both paths
# so a developer's inherited flags cannot change the candidate build.
unset CARGO_ENCODED_RUSTFLAGS
export RUSTFLAGS="-C link-arg=-zstack-size=16384"
export CARGO_BUILD_RUSTFLAGS="$RUSTFLAGS"
case "$mode" in
candidate)
    out=artifacts/wasm/deploy
    mkdir -p "$out" target/optimized
    for pkg in controller pool governance price-aggregator position-nft defindex-strategy swap-aggregator xoxno-oracle curator; do
        stellar contract build --locked --package "$pkg" --optimize --out-dir target/optimized
        name="${pkg//-/_}"
        case "$pkg" in swap-aggregator) name=aggregator;; xoxno-oracle) name=xoxno-oracle-adapter;; esac
        if [ "$name" != "${pkg//-/_}" ]; then
            mv "target/optimized/${pkg//-/_}.wasm" "target/optimized/$name.wasm"
        fi
        python3 scripts/strip_spec_docs.py "target/optimized/$name.wasm" "$out/$name.wasm"
    done
    python3 tests/integration/artifacts.py create "$out"
    ;;
fixtures)
    out=artifacts/wasm/fixtures
    mkdir -p "$out"
    # Native registry and factory tests load Cargo's default-feature Wasm.
    for pkg in curator xoxno-vault; do
        stellar contract build --locked --package "$pkg" --optimize --out-dir target/optimized
    done
    # The vault factory and gate are not release candidates yet.
    for pkg in mock-oracle mock-redstone mock-blend-backstop flash-loan-receiver flash-position-receiver script-runner production-fixture \
        xoxno-vault-factory xoxno-vault-gate; do
        stellar contract build --locked --package "$pkg" --optimize --out-dir "$out"
    done
    # Blend v2 pool executable for the live Blend lanes; pinned, never rebuilt.
    blend_pool=tests/integration/fixtures/blend/blend_pool.wasm
    echo "a41fc53d6753b6c04eb15b021c55052366a4c8e0e21bc72700f461264ec1350e  $blend_pool" | sha256sum --strict --check --quiet \
        || { echo "$blend_pool does not match its pinned SHA-256" >&2; exit 1; }
    cp "$blend_pool" "$out/blend_pool.wasm"
    # Governance and the vault for live-network runs: the `short-timelock`
    # feature lowers the sensitive delay floor from about 7 days to 12 ledgers,
    # and the vault timelock floor from one day to one minute. Both build in
    # their own target directory so they never replace Cargo's deployable
    # files, and they are never release candidates.
    short_marker=e2e-short-sensitive-delay
    short_target="${CARGO_TARGET_DIR:-target}/e2e-short-timelock"
    for pkg in governance xoxno-vault; do
        name="${pkg//-/_}"
        CARGO_TARGET_DIR="$short_target" stellar contract build --locked \
            --package "$pkg" --features short-timelock --optimize \
            --out-dir "$short_target/optimized"
        python3 scripts/strip_spec_docs.py \
            "$short_target/optimized/$name.wasm" "$out/${name}_e2e.wasm"
        grep -aq "$short_marker" "$out/${name}_e2e.wasm" \
            || { echo "${name}_e2e.wasm lacks the $short_marker stamp" >&2; exit 1; }
    done
    ;;
*) echo "unknown build mode: $mode" >&2; exit 2;;
esac
