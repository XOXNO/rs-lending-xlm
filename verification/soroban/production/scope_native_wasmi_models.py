"""Isolate Wasmi foreign model names for linking with other Aeneas extractions."""

import hashlib
from pathlib import Path
import re


def scope_external_models(proof: Path):
    module = proof / "NativeWasmiFuel"
    external = [module / f"Code/{kind}External.lean" for kind in ("Funs", "Types")]
    names = {name for path in external
             for name in re.findall(r"(?m)^(?:def|abbrev) ([\w.]+)", path.read_text())
             if not name.startswith("NativeWasmiFuel.")}
    if not names:
        raise ValueError("the Wasmi extraction has no unscoped external models")
    pattern = re.compile(r"(?<![\w.])(" + "|".join(map(re.escape, sorted(names))) + r")(?![\w.])")
    scoped_hashes = {}
    for path in [*external, module / "Code/Types.lean", module / "Code/Funs.lean", module / "Bridge.lean"]:
        scoped = pattern.sub(r"NativeWasmiFuel.External.\1", path.read_text()).encode()
        path.write_bytes(scoped)
        scoped_hashes[str(path.relative_to(proof))] = hashlib.sha256(scoped).hexdigest()
    return {"scoped_external_models": sorted(names), "scoped_lean_sha256": scoped_hashes}
