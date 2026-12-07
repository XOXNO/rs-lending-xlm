#!/usr/bin/env bash
set -euo pipefail

if command -v elan >/dev/null; then
    elan --version
    exit 0
fi

version=v4.2.4
sha256=42b94d4244e8353142c456ec0e4ca6528fd898a6c604d4059f494e706e431f63
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

curl -fsSL --retry 3 --proto '=https' -o "$tmp/elan.tar.gz" \
    "https://github.com/leanprover/elan/releases/download/$version/elan-x86_64-unknown-linux-gnu.tar.gz"
printf '%s  %s\n' "$sha256" "$tmp/elan.tar.gz" | sha256sum -c -
tar -xzf "$tmp/elan.tar.gz" -C "$tmp"
"$tmp/elan-init" -y --no-modify-path --default-toolchain none

elan_bin="${ELAN_HOME:-$HOME/.elan}/bin"
if [[ -n ${GITHUB_PATH:-} ]]; then
    printf '%s\n' "$elan_bin" >> "$GITHUB_PATH"
fi
"$elan_bin/elan" --version
