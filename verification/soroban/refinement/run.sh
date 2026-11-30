#!/usr/bin/env bash
set -euo pipefail

if [[ $# -ne 1 ]]; then
    printf 'Usage: %s /path/to/soroban-lean-git-or-url\n' "$0" >&2
    exit 2
fi

here="$(cd "$(dirname "$0")" && pwd)"
if foundation_root="$(git -C "$1" rev-parse --show-toplevel 2>/dev/null)"; then
    foundation_git="$foundation_root"
else
    foundation_git="$1"
fi
pin=681b149eb63acc88f7688628dc5cf112d15c0900
cd "$here"

lakeproof=(elan run "$(cat lean-toolchain)" lake -K "sorobanLeanGit=$foundation_git")
"${lakeproof[@]}" --keep-toolchain update soroban_lean

resolved="$(python3 - "$foundation_git" <<'PY'
import json
from pathlib import Path
import sys

packages = json.loads(Path("lake-manifest.json").read_text())["packages"]
entry = next(package for package in packages if package["name"] == "soroban_lean")
if (entry["type"] != "git" or entry["url"] != sys.argv[1]
        or entry["inputRev"] != entry["rev"]):
    raise SystemExit("Soroban Lean did not resolve to an immutable Git revision")
print(entry["rev"])
PY
)"

if [[ "$resolved" != "$pin" ]] ||
   [[ "$(git -C .lake/packages/soroban_lean rev-parse HEAD)" != "$pin" ]] ||
   [[ -n "$(git -C .lake/packages/soroban_lean status --porcelain --untracked-files=all)" ]]; then
    printf 'Soroban Lean dependency differs from exact pin %s\n' "$pin" >&2
    exit 1
fi
cmp lean-toolchain .lake/packages/soroban_lean/lean-toolchain

"${lakeproof[@]}" -Kjobs=1 build LendingVerificationRefinement
python3 scripts/test_refinement_overlay.py
printf 'Pinned Soroban Lean commit %s\n' "$pin"
