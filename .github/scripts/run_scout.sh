#!/usr/bin/env bash

set -euo pipefail

# Every deployable contract in the workspace. Mocks are test doubles and are
# deliberately not audited. Keep this list in sync with the `contracts/*`
# members of the root Cargo.toml.
contracts=(
  contracts/pool/Cargo.toml
  contracts/controller/Cargo.toml
  contracts/governance/Cargo.toml
  contracts/price-aggregator/Cargo.toml
  contracts/defindex-strategy/Cargo.toml
  contracts/position-nft/Cargo.toml
  contracts/swap-aggregator/Cargo.toml
  contracts/xoxno-oracle/Cargo.toml
  contracts/curator/Cargo.toml
  contracts/vault/Cargo.toml
  contracts/vault-factory/Cargo.toml
  contracts/vault-gate/Cargo.toml
)

format="${SCOUT_OUTPUT_FORMAT:-md}"
out_dir="${SCOUT_OUTPUT_DIR:-target/scout-audit}"
repo_root="$(pwd)"

out_dir_abs="$(python3 -c 'import os,sys; print(os.path.realpath(sys.argv[1]))' "$out_dir")"
case "$out_dir_abs" in
  "$repo_root"/target/scout-audit|"$repo_root"/target/scout-audit/*) ;;
  *)
    echo "Refusing to clean Scout output outside target/scout-audit: $out_dir_abs" >&2
    exit 1
    ;;
esac

work_dir="$(mktemp -d)"
file_list="$(mktemp)"
raw_file_list="$(mktemp)"
trap 'rm -rf "$work_dir"; rm -f "$file_list" "$raw_file_list"' EXIT
rm -rf "$out_dir_abs"
mkdir -p "$out_dir_abs" "$HOME/.scout-audit/telemetry"
printf DONOTTRACK >"$HOME/.scout-audit/telemetry/user_id.txt"
export SOROBAN_SDK_BUILD_SYSTEM_SUPPORTS_SPEC_SHAKING_V2=1

# Stage a source-only copy of the repository. The file list comes from git
# (tracked and untracked files, minus .gitignore), so build outputs such as
# target/, test_snapshots/ and mutants.out/ stay out, and uncommitted
# working-tree changes are still audited.
#
# Do not use `tar --exclude` here: bsdtar strips the leading './' before it
# matches, so '*/target' misses the top-level 'target' and the whole build
# cache gets staged.
git ls-files -z --cached --others --exclude-standard >"$raw_file_list"
while IFS= read -r -d '' path; do
  if [ -f "$path" ] || [ -L "$path" ]; then
    printf '%s\0' "$path"
  fi
done <"$raw_file_list" >"$file_list"
if [ ! -s "$file_list" ]; then
  echo "Refusing to run: git produced an empty source file list" >&2
  exit 1
fi
tar --null -T "$file_list" -cf - | (cd "$work_dir" && tar -xf -)

find "$work_dir/contracts" "$work_dir/common" -name Cargo.toml -print0 |
  xargs -0 perl -0pi -e 's/crate-type = \["cdylib", "rlib"\]/crate-type = ["rlib"]/g'

scout_exclude="dos-unexpected-revert-with-storage"
scout_source_dir="${SCOUT_SOURCE_DIR:-}"
if [ -z "$scout_source_dir" ]; then
  scout_source_dir="$repo_root/target/scout-audit-source"
  if [ ! -d "$scout_source_dir/.git" ]; then
    git clone -q --no-checkout https://github.com/mihaieremia/scout-audit.git "$scout_source_dir"
  fi
  git -C "$scout_source_dir" fetch -q --depth 1 origin 5fd254bd83fc0593f0d23ab5079a37a7ceac8499
  git -C "$scout_source_dir" checkout -q --detach FETCH_HEAD
fi
if [ ! -d "$scout_source_dir/nightly" ]; then
  echo "Scout detector tree not found: $scout_source_dir/nightly" >&2
  exit 1
fi
scout_local_flags=(--scout-source "$scout_source_dir" --local-detectors "$scout_source_dir/nightly")

incomplete=0
for manifest in "${contracts[@]}"; do
  crate="$(basename "$(dirname "$manifest")")"
  out="$out_dir_abs/$crate.$format"
  log="$out_dir_abs/$crate.log"
  echo "Running Scout on $manifest"
  if ! cargo scout-audit \
    --manifest-path "$work_dir/$manifest" \
    "${scout_local_flags[@]}" \
    --debug \
    --exclude "$scout_exclude" \
    --output-format "$format" \
    --output-path "$out" \
    -- --locked >"$log" 2>&1 || [ ! -f "$out" ] || [ ! -s "$out" ]; then
    echo "Scout failed for $manifest; see $log" >&2
    incomplete=$((incomplete + 1))
    continue
  fi
  perl -0pi -e "s|\Q$work_dir\E|$repo_root|g" "$out" "$log"
  if grep -q "Compilation errors\\|report is incomplete" "$out"; then
    echo "Scout report for $manifest is incomplete; see $log" >&2
    incomplete=$((incomplete + 1))
  fi
done

echo "Scout reports written to $out_dir"
if [ "$incomplete" -gt 0 ]; then
  echo "Scout completed with $incomplete incomplete report(s)."
  [ "${SCOUT_STRICT:-0}" = "1" ] && exit 1
fi
