#!/usr/bin/env bash
# Minimal fix of one Aeneas code-generation bug, run by ../run.sh on the
# generated Lean library directory (argument 1) after extraction.
#
# Bug: for the shim's `VecIter<T>` and Rust's iterator `Map<I, F>`, Aeneas emits the
# provided methods the code uses (`all`, `chain`, `find`, `map`, `zip`) as fields of the trait
# instance, although the Aeneas Lean library's `Iterator` structure has no
# such fields (Aeneas itself warns: "could not find the information for item
# 'all'/'find'"). The calls themselves go to
# the Lean iterator default functions directly, so the
# fix deletes the extra field definitions from the instance and nothing else.
# See ../docs/extraction.md ("Aeneas issues").
set -euo pipefail
f="$1/Funs.lean"
python3 - "$f" <<'PY'
import sys
p = sys.argv[1]
lines = open(p).read().split("\n")
out, fixed, i = [], 0, 0
heads = (
    "impl_def aeneas_soroban_shim.VecIter.Insts.CoreIterTraitsIteratorIterator ",
    "impl_def core.iter.adapters.map.Map.Insts.CoreIterTraitsIteratorIterator ",
)
while i < len(lines):
    line = lines[i]
    out.append(line)
    i += 1
    if line.startswith(heads):
        # copy up to and including the `next := ...` field
        while not lines[i].startswith("  next := "):
            out.append(lines[i]); i += 1
        out.append(lines[i]); i += 1
        while lines[i].startswith("    "):
            out.append(lines[i]); i += 1
        # drop the extra method fields (each continues on
        # lines indented by 4) up to the closing brace
        while lines[i].startswith(("  all := ", "  chain := ", "  find := ", "  map := ", "  zip := ")):
            i += 1
            while lines[i].startswith("    "):
                i += 1
        if lines[i] != "}":
            sys.exit("postextract.sh: unexpected Iterator instance shape")
        fixed += 1
if fixed not in (1, 2):
    sys.exit(f"postextract.sh: expected one VecIter instance and optional Map instance, found {fixed}")
open(p, "w").write("\n".join(line.rstrip() for line in out))
PY
