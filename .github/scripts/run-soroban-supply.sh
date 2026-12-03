#!/usr/bin/env bash
set -euo pipefail

if [[ $# -lt 1 || $# -gt 2 ]]; then
    printf 'Usage: %s EVIDENCE_DIR [FOUNDATION_GIT_SHA]\n' "$0" >&2
    exit 2
fi

foundation_args=()
if [[ $# -eq 2 ]]; then
    if [[ ! $2 =~ ^[0-9a-f]{40}$ ]]; then
        printf '%s\n' 'Provide the full lowercase Git SHA for a Soroban Lean candidate.' >&2
        exit 2
    fi
    foundation_args+=(--foundation-rev "$2")
fi

mkdir -p "$1"
evidence="$(cd "$1" && pwd)"
repo="$(cd "$(dirname "$0")/../.." && pwd)"
cd "$repo"

artifacts="$evidence/wasm"
mkdir "$artifacts"
fixture_build="$(mktemp -d)"
trap 'rm -rf "$fixture_build"' EXIT

supply=verification/soroban/supply
release=v2.1.0
release_url="https://github.com/XOXNO/rs-lending-xlm/releases/download/$release"
published=(controller.wasm pool.wasm position_nft.wasm price_aggregator.wasm)
for contract in "${published[@]}"; do
    curl -fsSL --retry 3 --proto '=https' -o "$artifacts/$contract" "$release_url/$contract"
done
(cd "$artifacts" && shasum -a 256 -c "$repo/$supply/$release.sha256")

stellar_version="$(stellar --version)"
if [[ ! $stellar_version =~ ^stellar\ 28\.0\.0([[:space:]]|$) ]]; then
    printf 'Expected stellar-cli 28.0.0, found %s\n' "$stellar_version" >&2
    exit 1
fi
build=(stellar contract build --locked --package mock-oracle --optimize=false --out-dir "$artifacts")
{
    printf 'Lending checkout: %s\n' "$(git rev-parse HEAD)"
    if [[ -n $(git status --porcelain) ]]; then
        printf '%s\n' 'Lending checkout has local changes.'
    fi
    printf 'Release contracts: %s\n' "$release_url"
    printf 'Supply foundation request: %s\n' "${2:-release-pin}"
    printf 'Mock oracle build:'
    printf ' %q' "${build[@]}"
    printf '\n'
    shasum -a 256 Cargo.lock
    printf '%s\n' "$stellar_version"
    rustc --version --verbose
    elan --version
    printf 'Lean toolchain: %s\n' "$(cat "$supply/lean-toolchain")"
} | tee "$evidence/provenance.txt"

CARGO_TARGET_DIR="$fixture_build" "${build[@]}" 2>&1 | tee "$evidence/fixture-build.log"
(cd "$artifacts" && shasum -a 256 "${published[@]}" mock_oracle.wasm) | tee "$evidence/wasm.sha256"

"$supply/run.sh" "${foundation_args[@]}" --published "$artifacts" "$release" \
    2>&1 | tee "$evidence/replay.log"
