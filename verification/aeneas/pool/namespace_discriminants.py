#!/usr/bin/env python3
"""Give PoolAeneas's shared error discriminants stable, distinct instance names.

Aeneas's `discriminant` attribute creates unnamed instances whose global names
ignore the enclosing namespace. The controller extraction creates three enums
with the same short names. This postprocessor replaces only those three
generated attributes with equivalent explicit definitions and named instances.
"""

import re
import sys
from pathlib import Path


def transform(source: str) -> str:
    definitions = []
    for enum in ("GenericError", "CollateralError", "FlashLoanError"):
        pattern = re.compile(
            rf"@\[discriminant u32 \[([0-9,]+)\]\]\n"
            rf"inductive errors\.{enum} where\n"
            rf"((?:\| [^\n]+\n)+)"
        )
        match = pattern.search(source)
        if match is None:
            raise RuntimeError(f"expected exactly one generated {enum} discriminant")
        if len(pattern.findall(source)) != 1:
            raise RuntimeError(f"multiple generated {enum} discriminants")
        codes = [int(code) for code in match.group(1).split(",")]
        constructors = re.findall(r"^\| (\w+) : errors\." + enum + r"$", match.group(2), re.M)
        if len(codes) != len(constructors):
            raise RuntimeError(f"{enum}: {len(codes)} codes for {len(constructors)} constructors")
        source = source[: match.start()] + match.group(0).split("\n", 1)[1] + source[match.end() :]
        branches = "\n".join(f"  | .{ctor} => {code}#u32" for ctor, code in zip(constructors, codes))
        definitions.append(
            f"public def errors.{enum}.read_discriminant "
            f"(value : errors.{enum}) : Std.U32 :=\n"
            f"  match value with\n{branches}\n\n"
            f"public instance pool{enum}Discriminant : "
            f"Aeneas.Std.Discriminant errors.{enum} Std.U32 where\n"
            f"  read_discriminant := errors.{enum}.read_discriminant\n"
        )
    marker = "\nend pool_aeneas\n"
    if source.count(marker) != 1:
        raise RuntimeError("expected one pool_aeneas namespace end")
    return source.replace(marker, "\n" + "\n".join(definitions) + marker)


if __name__ == "__main__":
    path = Path(sys.argv[1])
    path.write_text(transform(path.read_text()))
