#!/usr/bin/env bash
# Targeted Aeneas output fixes, run by ../run.sh on the generated Lean
# library directory (argument 1) after extraction.
#
# Bug: for the shim's `impl Iterator for VecIter<T>`, Aeneas emits the
# provided methods the code uses (`all`, `find`) as fields of the trait
# instance, although the Aeneas Lean library's `Iterator` structure has no
# such fields (Aeneas itself warns: "could not find the information for item
# 'all'/'find'"). The calls themselves go to
# `core.iter.traits.iterator.Iterator.{all,find}.default` directly, so the
# first fix deletes the two field definitions from the instance.
# The second fix below distinguishes controller-generated global discriminant
# instance and shim-helper names when imported with the pool/entrypoint suites.
# See ../docs/extraction.md ("Aeneas issues").
set -euo pipefail
f="$1/Funs.lean"
python3 - "$f" <<'PY'
import sys
p = sys.argv[1]
lines = open(p).read().split("\n")
out, fixed, i = [], 0, 0
name = "controller_soroban_sdk_aeneas_shim.VecIter.Insts.CoreIterTraitsIteratorIterator"
while i < len(lines):
    line = lines[i]
    out.append(line)
    i += 1
    # `impl_def <name> (T` on one line, or `impl_def` with the name on the next line
    if line.startswith(f"impl_def {name} ") or (
        line == "impl_def" and i < len(lines) and lines[i].strip().startswith(name)
    ):
        # copy up to and including the `next := ...` field
        while not lines[i].startswith("  next :="):
            out.append(lines[i]); i += 1
        out.append(lines[i]); i += 1
        while lines[i].startswith("    "):  # `next` value wrapped onto its own lines
            out.append(lines[i]); i += 1
        # drop the `all := ...` / `find := ...` fields (each continues on
        # lines indented by 4) up to the closing brace
        while lines[i].startswith("  all := ") or lines[i].startswith("  find := "):
            i += 1
            while lines[i].startswith("    "):
                i += 1
        if lines[i] != "}":
            sys.exit("postextract.sh: unexpected VecIter Iterator instance shape")
        fixed += 1
if fixed != 1:
    sys.exit(f"postextract.sh: expected one VecIter Iterator instance to fix, found {fixed}")
open(p, "w").write("\n".join(out))
PY
python3 - "$1" <<'PY'
from pathlib import Path
import sys

root = Path(sys.argv[1])
renames = {
    # Aeneas's discriminant macro creates global instance names from the
    # unqualified enum name. These collide when the controller and entrypoint
    # extractions are imported into one accounting bridge.
    "positions.FreezePolicy": "positions.ControllerFreezePolicy",
    "positions.WithdrawKind": "positions.ControllerWithdrawKind",
    "errors.GenericError": "errors.ControllerGenericError",
    "errors.CollateralError": "errors.ControllerCollateralError",
    "events.PositionAction": "events.ControllerPositionAction",
    "types.AccountPositionType": "types.ControllerAccountPositionType",
    "Shared0Vec.Insts.": "ControllerShared0Vec.Insts.",
}
sources = {name: (root / name).read_text() for name in ("Types.lean", "Funs.lean")}
for old in renames:
    if not any(old in source for source in sources.values()):
        sys.exit(f"postextract.sh: expected discriminant name {old}")
for name, original in sources.items():
    path = root / name
    source = original
    for old, new in renames.items():
        source = source.replace(old, new)
    path.write_text(source)
PY
