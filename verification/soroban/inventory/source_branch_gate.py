#!/usr/bin/env python3
"""Audit candidate financial source evidence without release artifacts."""

import argparse
from collections import Counter
import json
from pathlib import Path
import re
import subprocess
import sys

from check import BASELINE, HERE, RELEASES, canonical_json, require, sha256
from funds_scope import classify
from gate import BRANCH_FILES, read_json


ROOT = HERE.parents[2]
LEAN = ROOT / "verification/aeneas/lean"
IDENTIFIER = re.compile(r"[A-Za-z_][A-Za-z_0-9]*(?:\.[A-Za-z_][A-Za-z_0-9]*)*")


def financial_inventory():
    signatures = read_json(HERE / "inventory.json")["release_function_signatures"]
    scope = read_json(HERE / "funds-scope.json")
    classes = classify(scope, signatures)
    financial = {key for key, (kind, _) in classes.items() if kind == "financial"}
    branches = {}
    for contract in sorted({contract for contract, _ in financial}):
        inventory = read_json(HERE.parent / BRANCH_FILES[contract] / "branches.json")
        require(inventory["source_commit"] == RELEASES[BASELINE]["source_commit"]
                and inventory["contract"] == contract, f"{contract}: stale release branch seed")
        for endpoint, rows in inventory["exports"].items():
            if (contract, endpoint) not in financial:
                continue
            for row in rows:
                key = f"{contract}.{endpoint}.{row['id']}"
                require(key not in branches, f"duplicate financial branch {key}")
                branches[key] = sha256(canonical_json(row).encode())
    endpoints = {tuple(key.split(".")[:2]) for key in branches}
    require(endpoints == financial, "financial branch seed omits an endpoint")
    return branches


def identifier(value):
    require(isinstance(value, str) and IDENTIFIER.fullmatch(value), f"invalid Lean name {value!r}")
    return value


def check_inputs(files, prefix=None):
    require(files, "proof group must pin its reviewed inputs")
    for name, digest in files.items():
        path = Path(name)
        require(not path.is_absolute() and ".." not in path.parts, f"invalid reviewed path {name}")
        if prefix is not None:
            require(path.parts[0] in prefix and path.suffix == ".rs", f"invalid Rust source {name}")
        require(sha256((ROOT / path).read_bytes()) == digest, f"reviewed input changed: {name}")


def audit(manifest, inventory, *, machine_readable=False):
    require(manifest["schema_version"] == 1 and manifest["seed_release"] == BASELINE,
            "unexpected source evidence schema or branch seed")
    seen = set()
    modules = []
    commands = []
    external_checks = set()
    for group in manifest["proof_groups"]:
        module = identifier(group["module"])
        require(module not in modules, f"duplicate proof group {module}")
        proof_file = str((LEAN / Path(*module.split(".")).with_suffix(".lean")).relative_to(ROOT))
        check_inputs({proof_file: group["module_sha256"]})
        check_inputs(group["rust_sources"], {"contracts", "common"})
        require(group["boundary"].strip(), f"{module}: missing proof boundary")
        paths = {endpoint: [identifier(function) for function in path]
                 for endpoint, path in group.get("call_paths", {}).items()}
        require(all(len(path) >= 2 for path in paths.values()), f"{module}: invalid generated call path")
        if paths:
            require(paths.keys() == {row["branch"].rsplit(".", 1)[0] for row in group["rows"]},
                    f"{module}: generated call paths must cover exactly the registered endpoints")
        edges = {(caller, callee) for path in paths.values() for caller, callee in zip(path, path[1:])}
        for row in group["rows"]:
            key = row["branch"]
            require(key in inventory and key not in seen, f"unknown or duplicate source branch {key}")
            require(row["branch_sha256"] == inventory[key], f"{key}: release branch description changed")
            theorem, spec, function = (identifier(row[field]) for field in ("theorem", "spec", "function"))
            if function.startswith(("pool_aeneas.ownable.", "controller_aeneas.market_admin_entry.")):
                external_checks.add(ROOT / "verification/aeneas/pool/check-ownable.py")
            if function.startswith(("controller_aeneas.paused_entry.", "controller_aeneas.market_entry.",
                                    "controller_aeneas.market_admin_entry.")):
                external_checks.add(ROOT / "verification/aeneas/check_standins.py")
            if paths:
                require(paths[key.rsplit(".", 1)[0]][-1] == function, f"{key}: call path misses proof target")
            if "call_path" in row:
                path = [identifier(item) for item in row["call_path"]]
                require(len(path) >= 2 and path[-1] == function, f"{key}: invalid row call path")
                edges.update(zip(path, path[1:]))
            commands.append(f"#assert_source_branch {theorem} matches {spec} for {function} in {module}")
            seen.add(key)
        commands.extend(f"#assert_math_calls {caller} with {callee}" for caller, callee in sorted(edges))
        require(group["rows"], f"{module}: empty proof group")
        commands.append(f"#assert_standard_axioms {module}")
        modules.append(module)
    require(modules, "source evidence contains no proof groups")

    for check in sorted(external_checks):
        checked_source = subprocess.run([sys.executable, "-B", str(check)], cwd=ROOT, text=True,
                                        stdout=subprocess.PIPE if machine_readable else None)
        require(checked_source.returncode == 0, f"external source checker failed: {check.name}")

    build = subprocess.run(["lake", "build", "Audit", *modules], cwd=LEAN, text=True,
                           stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    if build.returncode:
        raise SystemExit(build.stdout)
    lines = ["import Audit", *(f"import {module}" for module in modules), *commands]
    checked = subprocess.run(
        ["lake", "env", "lean", "-DwarningAsError=true", "--stdin"],
        cwd=LEAN, text=True, input="\n".join(lines) + "\n",
        stdout=subprocess.PIPE if machine_readable else None,
    )
    if checked.returncode:
        if checked.stdout:
            print(checked.stdout, file=sys.stderr, end="")
        raise SystemExit(checked.returncode)
    return seen


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--manifest", type=Path, default=HERE / "source-branch-evidence.json")
    parser.add_argument("--show-open", action="store_true",
                        help="include all endpoints and list branch IDs without checked source evidence")
    parser.add_argument("--json", action="store_true",
                        help="report every branch and its checked source-component status as JSON")
    args = parser.parse_args()
    inventory = financial_inventory()
    proven = audit(read_json(args.manifest), inventory, machine_readable=args.json)
    counts = Counter(key.rsplit(".", 1)[0] for key in proven)
    totals = Counter(key.rsplit(".", 1)[0] for key in inventory)
    if args.json:
        print(json.dumps({
            "seed_release": BASELINE,
            "endpoints": {
                endpoint: {"registered": total, "checked_source_component": counts[endpoint]}
                for endpoint, total in sorted(totals.items())
            },
            "branches": {
                key: {"seed_sha256": digest, "checked_source_component": key in proven}
                for key, digest in sorted(inventory.items())
            },
        }, indent=2))
        return
    print(f"Financial release seed: {len(inventory)} branches across {len(totals)} endpoints")
    endpoints = totals if args.show_open else counts
    for endpoint in sorted(endpoints):
        print(f"  {endpoint}: {counts[endpoint]}/{totals[endpoint]} branches have checked source-component evidence")
    if args.show_open:
        print("Branch IDs without checked source-component evidence:")
        for key in sorted(inventory.keys() - proven):
            print(f"  {key}")
    print(f"Checked source-component evidence: {len(proven)}/{len(inventory)}; release credit unchanged")


if __name__ == "__main__":
    main()
