#!/usr/bin/env bash
# Re-extracts every crate to Lean (Charon + Aeneas) and checks every proof.
#
# Fails if
# * a hand-copied stand-in differs from the production item it copies
#   (check_standins.py), a copied proof file is out of date (sync_copies.py),
#   or the release profile no longer traps on overflow;
# * a regenerated Funs.lean/Types.lean differs from the tracked copy. The
#   default check leaves the sources alone. ALLOW_DRIFT=1 installs the
#   regenerated files before building the proofs;
# * any proof breaks, or any declaration depends on `sorry` or a non-standard
#   axiom (`#assert_standard_axioms` at the end of each library root).
#
# Needs AENEAS_HOME (the unpacked Aeneas release pinned in README.md), rustup
# and elan. Usage: ./run.sh [rates|pool|controller|oracle ...]  (default: all)
set -euo pipefail
invocation_dir=$PWD
cd "$(dirname "$0")"

: "${AENEAS_HOME:?set AENEAS_HOME to the unpacked Aeneas release (see README.md)}"

# Production code the crates carry as copies (not `#[path]` includes).
./check_standins.py
# Proof files that are renamed copies of RatesAeneas proofs.
./sync_copies.py --check

# Aeneas translates `+`, `-`, `*` on machine integers as aborting on overflow.
# Production behaves that way only while the release profile keeps overflow
# checks on (README.md, Trusted base).
if ! awk '/^\[/ { section = $0 }
          section == "[profile.release]" && /^overflow-checks *= *true/ { ok = 1 }
          END { exit !ok }' ../../Cargo.toml; then
  echo "Cargo.toml: [profile.release] must set overflow-checks = true; the proofs assume integer overflow aborts" >&2
  exit 1
fi

# Area -> crate directory, LLBC name and Lean library. Use an explicit mapping
# instead of Bash 4 associative arrays so the CI runner is also reproducible
# with the system Bash shipped by macOS.
area_config() {
  case "$1" in
    rates) AREA_DIR=.; AREA_LLBC=rates_aeneas; AREA_LIB=RatesAeneas ;;
    pool) AREA_DIR=pool; AREA_LLBC=pool_aeneas; AREA_LIB=PoolAeneas ;;
    controller) AREA_DIR=controller; AREA_LLBC=controller; AREA_LIB=ControllerAeneas ;;
    oracle) AREA_DIR=oracle; AREA_LLBC=oracle_aeneas; AREA_LIB=OracleAeneas ;;
    *) echo "unknown Aeneas proof area: $1" >&2; return 2 ;;
  esac
}

AREAS=("$@")
[ ${#AREAS[@]} -eq 0 ] && AREAS=(rates pool controller oracle)

# Charon extracts only when Cargo invokes rustc. Start every extraction with
# an empty target directory and keep the standalone crates' shims separate.
# CARGO_TARGET_DIR selects a parent directory for this run's scratch space.
scratch_parent=${CARGO_TARGET_DIR:-${TMPDIR:-/tmp}}
case "$scratch_parent" in
  /*) ;;
  *) scratch_parent="$invocation_dir/$scratch_parent" ;;
esac
mkdir -p "$scratch_parent"
scratch=$(mktemp -d "$scratch_parent/lending-aeneas.XXXXXX")
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/lean"

extract() {
  local area=$1
  local dir=$AREA_DIR llbc=$AREA_LLBC lib=$AREA_LIB
  local cargo_target="$scratch/cargo/$area" llbc_file="$scratch/$llbc.llbc"
  local lean_dest="$scratch/lean/$area"
  local generated="$lean_dest/$lib"
  echo "== extract $area"
  if [ "$area" = controller ]; then
    # Translates only the call graph of the proved functions (--start-from list).
    local check_totals=1
    if [ "${ALLOW_DRIFT:-0}" = 1 ]; then check_totals=0; fi
    (cd "$dir" && CARGO_TARGET_DIR="$cargo_target" AENEAS_LLBC_DEST="$llbc_file" \
      AENEAS_LEAN_DEST="$lean_dest" AENEAS_CHECK_TOTALS="$check_totals" \
      KEEP_TEMPLATES=1 ./extract.sh)
  else
    # pool/ reads its extraction roots from [package.metadata.charon].
    (cd "$dir" && CARGO_TARGET_DIR="$cargo_target" \
      "$AENEAS_HOME/charon" cargo --preset=aeneas --dest-file "$llbc_file" -- --locked &&
      "$AENEAS_HOME/aeneas" -backend lean -dest "$lean_dest" -subdir "$lib" -split-files "$llbc_file")
  fi

  # Optional, documented workaround for an Aeneas code-generation bug in this
  # area. The committed files include this postprocessing.
  if [ -x "$dir/postextract.sh" ]; then
    (cd "$dir" && ./postextract.sh "$generated")
  fi
  python3 qualify_discriminants.py "$generated/Types.lean"
}

updates=()
libraries=()
drift=false
for area in "${AREAS[@]}"; do
  area_config "$area"
  lean_dest="$scratch/lean/$area"
  generated="$lean_dest/$AREA_LIB"
  reference="lean/$AREA_LIB"
  # A repeated area argument needs only one extraction and audit.
  if [ -d "$lean_dest" ]; then continue; fi
  mkdir "$lean_dest"
  extract "$area"

  # Template output is illustrative. The checked FunsExternal.lean and
  # TypesExternal.lean define the behavior of external items.
  if [ "$area" = controller ] && [ "${ALLOW_DRIFT:-0}" = 1 ] && [ -n "${KEEP_TEMPLATES:-}" ]; then
    for file in FunsExternal_Template.lean TypesExternal_Template.lean; do
      if [ -f "$generated/$file" ]; then mv "$generated/$file" "$scratch/lean/$file"; fi
    done
  fi
  rm -f "$generated/FunsExternal_Template.lean" "$generated/TypesExternal_Template.lean"
  if ! diff -u <(printf '%s\n' "$AREA_LIB" "$AREA_LIB/Funs.lean" "$AREA_LIB/Types.lean") \
      <(cd "$lean_dest" && find . -print | sed -n 's|^\./||p' | LC_ALL=C sort); then
    echo "unexpected generated Lean file set for $area" >&2
    exit 1
  fi
  git ls-files --error-unmatch -- "$reference/Funs.lean" "$reference/Types.lean" >/dev/null
  for file in Funs.lean Types.lean; do
    if ! cmp -s "$reference/$file" "$generated/$file"; then
      echo "extraction drift: $reference/$file" >&2
      updates+=("$area/$AREA_LIB/$file")
      drift=true
    fi
  done
  libraries+=("$AREA_LIB")
done

if "$drift"; then
  if [ "${ALLOW_DRIFT:-0}" != 1 ]; then
    echo 'Run with ALLOW_DRIFT=1 to update the generated Lean files and rebuild the proofs.' >&2
    exit 1
  fi
  for file in "${updates[@]}"; do cp "$scratch/lean/$file" "lean/${file#*/}"; done
fi
for file in "$scratch/lean/"*_Template.lean; do
  if [ -f "$file" ]; then cp "$file" lean/ControllerAeneas/; fi
done

cd lean
lake exe cache get
# After each build the library root is elaborated once more outside Lake's
# cache: its last line, `#assert_standard_axioms`, also fails on a source
# file that no root imports, and adding such a file does not invalidate the
# cached root.
for lib in FixedPoint "${libraries[@]}" PositionNftModel; do
  echo "== build $lib"
  lake build "$lib" | grep -v 'declarations audited'
  lake env lean "$lib.lean"
done
if [[ " ${libraries[*]} " == *" ControllerAeneas "* && " ${libraries[*]} " == *" PoolAeneas "* ]]; then
  lake build CombinedAeneas
fi
