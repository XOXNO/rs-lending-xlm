#!/usr/bin/env python3
"""Compile positive contracts and reject vacuous refinement constructions."""

from pathlib import Path
import subprocess
import sys


ROOT = Path(__file__).resolve().parents[1]
POSITIVE = [
    ROOT / "examples" / "AxiomAudit.lean",
    ROOT / "examples" / "FnSpecContract.lean",
    ROOT / "examples" / "FunctionRefinementContract.lean",
    ROOT / "examples" / "EndpointSpecContract.lean",
]
NEGATIVE = [
    (ROOT / "examples" / "negative" / "FnSpecFalsePre.lean", "⊢ False"),
    (
        ROOT / "examples" / "negative" / "EndpointSpecEmptyBranches.lean",
        "⊢ False",
    ),
    (
        ROOT / "examples" / "negative" / "EndpointSpecMissingBranch.lean",
        "case false",
    ),
    (
        ROOT / "examples" / "negative" / "FunctionRefinementReflexiveReturn.lean",
        "⊢ False",
    ),
    (
        ROOT / "examples" / "negative" / "FunctionRefinementPrivateDomain.lean",
        "`domain` is not a field of structure `Binding`",
    ),
    (
        ROOT / "examples" / "negative" / "FunctionRefinementWrongFunction.lean",
        "VM.functionType wasm wrongReference.index",
    ),
    (
        ROOT
        / "examples"
        / "negative"
        / "FunctionRefinementSelfFulfillingProjection.lean",
        "must be representation-only; it depends on source model",
    ),
    (
        ROOT
        / "examples"
        / "negative"
        / "FunctionRefinementSpecDependentBinding.lean",
        "must be representation-only; it depends on function specification",
    ),
]


def lean(path: Path) -> subprocess.CompletedProcess[str]:
    return subprocess.run(
        ["lake", "env", "lean", str(path)],
        cwd=ROOT,
        text=True,
        stdout=subprocess.PIPE,
        stderr=subprocess.STDOUT,
        check=False,
    )


for path in POSITIVE:
    result = lean(path)
    if result.returncode != 0:
        sys.stderr.write(result.stdout)
        raise SystemExit(f"positive refinement contract failed: {path.name}")

for path, expected_error in NEGATIVE:
    result = lean(path)
    if result.returncode == 0:
        raise SystemExit(f"negative control unexpectedly compiled: {path.name}")
    if "error:" not in result.stdout or expected_error not in result.stdout:
        sys.stderr.write(result.stdout)
        raise SystemExit(f"negative control failed for the wrong reason: {path.name}")

print(f"PASS positive={len(POSITIVE)} rejected={len(NEGATIVE)}")
