#!/usr/bin/env python3
"""Replace the draft-all Lake placeholder with an exact checked root list."""

from pathlib import Path
import re
import sys


PLACEHOLDER = (
    "  -- DRAFT_ALL_ROOTS: run.sh replaces this placeholder in its temporary workspace.\n"
    "  roots := #[`LendingDraftAll]"
)
ROOTS = re.compile(r"roots := #\[((?:`[A-Za-z_][A-Za-z0-9_']*,?\s*)+)\]")
MODULE = re.compile(r"`([A-Za-z_][A-Za-z0-9_']*)")


def main() -> int:
    if len(sys.argv) != 3:
        raise SystemExit("usage: stage_draft_lakefile.py LAKEFILE ROOTS")
    lakefile = Path(sys.argv[1])
    roots_file = Path(sys.argv[2])
    source = lakefile.read_text()
    roots = roots_file.read_text().strip()
    match = ROOTS.fullmatch(roots)
    if match is None:
        raise SystemExit("draft-all root inventory is not valid Lake roots syntax")
    modules = MODULE.findall(roots)
    if not modules or len(modules) != len(set(modules)):
        raise SystemExit("draft-all root inventory is empty or contains duplicates")
    if source.count(PLACEHOLDER) != 1:
        raise SystemExit("draft-all Lake root placeholder is missing or duplicated")
    replacement = "  -- DRAFT_ALL_ROOTS: exact statically checked module inventory.\n  " + roots
    staged = source.replace(PLACEHOLDER, replacement)
    lakefile.write_text(staged)
    staged_tail = staged.split(
        "  -- DRAFT_ALL_ROOTS: exact statically checked module inventory.\n", 1
    )[1]
    staged_match = ROOTS.match(staged_tail.strip())
    if staged_match is None or MODULE.findall(staged_match.group(0)) != modules:
        raise SystemExit("staged Lake roots differ from the checked inventory")
    print(f"Staged {len(modules)} exact LendingDraftAll roots.")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())
