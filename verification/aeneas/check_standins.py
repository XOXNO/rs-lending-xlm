#!/usr/bin/env python3
"""Checks the hand-written stand-ins of the extraction crates against production.

Most production code reaches Lean through `#[path]` includes, so `run.sh`
notices any change to it (the regenerated Lean differs). The items in
`standins.json` are the exception: production code that an extraction crate
carries as a copy, because the file it lives in cannot be included whole. A
change to the production item would leave the copy, the generated Lean and
every proof untouched. This check closes that gap.

The checker is soroban-lean's `aeneas-bridge/scripts/check_standins.py`, at
the commit `lean/lakefile.lean` pins. Three kinds of check, all on the source
text with comments, attributes and whitespace removed:

* verbatim: the stand-in item equals the production item.
* subset: every field / variant of the stand-in item is one of the production
  item's (the stand-in documents which ones it leaves out).
* pinned: a stand-in adaptation or Lean source projection depends on a
  production item's text. When production changes, the check fails; review
  the model against the new code (each entry's `note` says what depends on
  it), then update the hash in `standins.json`.

Usage: ./check_standins.py     (exit status 1 on any mismatch)
"""
import pathlib
import subprocess
import sys

HERE = pathlib.Path(__file__).resolve().parent
ROOT = HERE.parent.parent
CHECKER = HERE / "lean/.lake/packages/soroban_lean_aeneas/aeneas-bridge/scripts/check_standins.py"

if not CHECKER.is_file():
    sys.exit(f"check_standins: {CHECKER} is missing; fetch the Lake dependencies first "
             "(cd lean && lake exe cache get)")
sys.exit(subprocess.call([sys.executable, str(CHECKER), "--root", str(ROOT),
                          "--config", str(HERE / "standins.json")]))
