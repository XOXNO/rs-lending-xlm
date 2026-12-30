#!/usr/bin/env python3
"""Rename Aeneas's duplicate ZeroablePrimitive Copy field after extraction.

This is the same Aeneas code-generation issue handled in pool/postextract.sh.
Only field labels change; both marker proofs retain their types and values.
"""

from pathlib import Path
import sys


def replace_once(path: Path, old: str, new: str) -> None:
    source = path.read_text()
    count = source.count(old)
    if count != 1:
        raise RuntimeError(f"{path}: expected one occurrence, found {count}: {old!r}")
    path.write_text(source.replace(old, new, 1))


directory = Path(sys.argv[1])
types = directory / "Types.lean"
funs = directory / "Funs.lean"
replace_once(
    types,
    '(parentClauses := ["markerCopyInst", "markerCopyInst"])',
    '(parentClauses := ["markerCopyInst", "markerCopyInst1"])',
)
replace_once(
    types,
    "  markerCopyInst : core.marker.Copy Self\n  markerCopyInst : core.marker.Copy Self_NonZeroInner\n",
    "  markerCopyInst : core.marker.Copy Self\n  markerCopyInst1 : core.marker.Copy Self_NonZeroInner\n",
)
replace_once(
    funs,
    "  markerCopyInst := core.marker.CopyU64\n  markerCopyInst := core.num.niche_types.NonZeroU64Inner.Insts.CoreMarkerCopy\n",
    "  markerCopyInst := core.marker.CopyU64\n  markerCopyInst1 := core.num.niche_types.NonZeroU64Inner.Insts.CoreMarkerCopy\n",
)
