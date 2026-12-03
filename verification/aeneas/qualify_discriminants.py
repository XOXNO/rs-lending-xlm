#!/usr/bin/env python3
"""Use enum-qualified instance names in the pinned Aeneas Types output."""

from pathlib import Path
import sys


types = Path(sys.argv[1])
source = types.read_text()
import_line = "public import Aeneas\n"
attribute = "@[discriminant "
if source.count(import_line) != 1 or attribute not in source:
    sys.exit(f"{types}: unexpected generated discriminant layout")
source = source.replace(
    import_line, import_line + "public meta import LendingAeneas.Discriminant\n", 1
).replace(attribute, "@[lending_discriminant ")
types.write_text(source)
