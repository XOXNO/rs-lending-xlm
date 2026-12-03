#!/usr/bin/env python3
"""Statically inventory the Soroban Lean draft module graph.

This checker intentionally never invokes Lean, Lake, Elan, Cargo, or a replay.
The proof workspace currently flattens source files by basename, so basename
collisions and unresolved single-component imports are hard failures.
"""

from __future__ import annotations

import argparse
import json
from collections import defaultdict
from pathlib import Path
import re
import shlex
import shutil
import subprocess
import sys


EXTERNAL_PREFIXES = ("Init", "Lake", "Lean", "SorobanLean")
GENERATED_MODULES = {"LendingRelease"}
DRAFT_ALL_EXCLUDED_PREFIXES = ("refinement/", "supply/candidate/")
# The refinement overlay is a separate namespaced Lake package.  Flattening it
# into the global draft workspace breaks its qualified imports, while compiling
# its negative controls as ordinary roots would invert their meaning.  Keep the
# inventory exact so a newly added refinement file cannot silently evade both
# runners.  `verification/soroban/refinement/run.sh` checks every file below:
# the overlay library and its controls. The supply runner checks candidate
# modules with --foundation-rev against the newer Soroban Lean API.
DRAFT_ALL_EXCLUDED_PATHS = {
    "supply/candidate/PoolSupplyLinked.lean",
    "refinement/LendingVerification/Refinement/EndpointSpec.lean",
    "refinement/LendingVerification/Refinement/FnSpec.lean",
    "refinement/LendingVerification/Refinement/FunctionRefinement.lean",
    "refinement/LendingVerification/Refinement/LinkedEndpoint.lean",
    "refinement/LendingVerification/Refinement/PoolSupplySource.lean",
    "refinement/LendingVerification/Refinement/ProofAudit.lean",
    "refinement/LendingVerificationRefinement.lean",
    "refinement/examples/AxiomAudit.lean",
    "refinement/examples/EndpointSpecContract.lean",
    "refinement/examples/FnSpecContract.lean",
    "refinement/examples/FunctionRefinementContract.lean",
    "refinement/examples/negative/EndpointSpecEmptyBranches.lean",
    "refinement/examples/negative/EndpointSpecMissingBranch.lean",
    "refinement/examples/negative/FnSpecFalsePre.lean",
    "refinement/examples/negative/FunctionRefinementPrivateDomain.lean",
    "refinement/examples/negative/FunctionRefinementReflexiveReturn.lean",
    "refinement/examples/negative/FunctionRefinementSelfFulfillingProjection.lean",
    "refinement/examples/negative/FunctionRefinementSpecDependentBinding.lean",
    "refinement/examples/negative/FunctionRefinementWrongFunction.lean",
}
IGNORED_DIRECTORY_NAMES = {
    ".cache",
    ".git",
    ".lake",
    "__pycache__",
    "build",
    "cache",
    "dist",
    "node_modules",
    "target",
    "vendor",
}
IMPORT_RE = re.compile(r"^\s*import\s+(.+?)\s*$", re.MULTILINE)
MODULE_RE = re.compile(r"[A-Za-z_][A-Za-z0-9_']*(?:\.[A-Za-z_][A-Za-z0-9_']*)*")


def strip_comments(source: str) -> str:
    """Remove nested Lean comments while retaining line structure."""
    out: list[str] = []
    index = 0
    block_depth = 0
    while index < len(source):
        pair = source[index : index + 2]
        if block_depth:
            if pair == "/-":
                block_depth += 1
                out.extend("  ")
                index += 2
            elif pair == "-/":
                block_depth -= 1
                out.extend("  ")
                index += 2
            else:
                out.append("\n" if source[index] == "\n" else " ")
                index += 1
        elif pair == "/-":
            block_depth = 1
            out.extend("  ")
            index += 2
        elif pair == "--":
            newline = source.find("\n", index)
            if newline == -1:
                out.extend(" " * (len(source) - index))
                break
            out.extend(" " * (newline - index))
            index = newline
        else:
            out.append(source[index])
            index += 1
    return "".join(out)


def imports(path: Path) -> list[str]:
    source = strip_comments(path.read_text(encoding="utf-8"))
    result: list[str] = []
    for match in IMPORT_RE.finditer(source):
        result.extend(MODULE_RE.findall(match.group(1)))
    return result


def find_cycles(graph: dict[str, set[str]]) -> list[list[str]]:
    index = 0
    stack: list[str] = []
    on_stack: set[str] = set()
    indices: dict[str, int] = {}
    lowlinks: dict[str, int] = {}
    cycles: list[list[str]] = []

    def visit(node: str) -> None:
        nonlocal index
        indices[node] = index
        lowlinks[node] = index
        index += 1
        stack.append(node)
        on_stack.add(node)
        for dependency in sorted(graph[node]):
            if dependency not in indices:
                visit(dependency)
                lowlinks[node] = min(lowlinks[node], lowlinks[dependency])
            elif dependency in on_stack:
                lowlinks[node] = min(lowlinks[node], indices[dependency])
        if lowlinks[node] != indices[node]:
            return
        component: list[str] = []
        while True:
            member = stack.pop()
            on_stack.remove(member)
            component.append(member)
            if member == node:
                break
        component.sort()
        if len(component) > 1 or node in graph[node]:
            cycles.append(component)

    for node in sorted(graph):
        if node not in indices:
            visit(node)
    return sorted(cycles)


def dependency_layers(graph: dict[str, set[str]]) -> list[list[str]]:
    """Return deterministic dependency-first layers; omit cyclic residue."""
    remaining = {node: set(dependencies) for node, dependencies in graph.items()}
    layers: list[list[str]] = []
    resolved: set[str] = set()
    while remaining:
        layer = sorted(
            node for node, dependencies in remaining.items()
            if dependencies <= resolved
        )
        if not layer:
            break
        layers.append(layer)
        resolved.update(layer)
        for node in layer:
            remaining.pop(node)
    return layers


def transitive_modules(
    report: dict[str, object], requested_roots: list[str]
) -> list[dict[str, str]]:
    """Return the deterministic local import closure of selected module roots."""
    modules = {
        entry["module"]: entry
        for entry in report["modules"]
    }
    missing = sorted(set(requested_roots) - modules.keys())
    if missing:
        raise ValueError(f"unknown module roots: {', '.join(missing)}")
    imports_by_path = report["imports"]
    selected: set[str] = set()
    pending = list(requested_roots)
    while pending:
        module = pending.pop()
        if module in selected:
            continue
        selected.add(module)
        path = modules[module]["path"]
        pending.extend(
            dependency
            for dependency in imports_by_path[path]
            if dependency in modules
        )
    return [modules[module] for module in sorted(selected)]


def draft_all_modules(report: dict[str, object]) -> list[dict[str, str]]:
    """Select flat-workspace roots and fail closed on exclusion drift."""
    modules = report["modules"]
    paths = {entry["path"] for entry in modules}
    excluded_scope = {
        path for path in paths
        if path.startswith(DRAFT_ALL_EXCLUDED_PREFIXES)
    }
    if excluded_scope != DRAFT_ALL_EXCLUDED_PATHS:
        missing = sorted(DRAFT_ALL_EXCLUDED_PATHS - excluded_scope)
        unexpected = sorted(excluded_scope - DRAFT_ALL_EXCLUDED_PATHS)
        details: list[str] = []
        if missing:
            details.append("missing: " + ", ".join(missing))
        if unexpected:
            details.append("unreviewed: " + ", ".join(unexpected))
        raise ValueError(
            "draft-all exclusion inventory drift ("
            + "; ".join(details)
            + ")"
        )
    return [
        entry for entry in modules
        if entry["path"] not in DRAFT_ALL_EXCLUDED_PATHS
    ]


def analyze(root: Path) -> dict[str, object]:
    paths = sorted(
        path for path in root.rglob("*.lean")
        if path.name != "lakefile.lean"
        and not any(
            part in IGNORED_DIRECTORY_NAMES
            for part in path.relative_to(root).parts[:-1]
        )
    )
    by_basename: dict[str, list[Path]] = defaultdict(list)
    for path in paths:
        by_basename[path.stem].append(path)

    duplicates = {
        module: [str(path.relative_to(root)) for path in matches]
        for module, matches in sorted(by_basename.items())
        if len(matches) > 1
    }
    unique = {
        module: matches[0]
        for module, matches in by_basename.items()
        if len(matches) == 1
    }
    graph: dict[str, set[str]] = {module: set() for module in unique}
    external: dict[str, list[str]] = defaultdict(list)
    missing: dict[str, list[str]] = defaultdict(list)
    imported_by_file: dict[str, list[str]] = {}

    for module, path in sorted(unique.items()):
        module_imports = imports(path)
        relative = str(path.relative_to(root))
        imported_by_file[relative] = module_imports
        for dependency in module_imports:
            if dependency in unique:
                graph[module].add(dependency)
            elif dependency in GENERATED_MODULES or dependency.startswith(EXTERNAL_PREFIXES):
                external[dependency].append(relative)
            elif "." in dependency:
                external[dependency].append(relative)
            else:
                missing[dependency].append(relative)

    cycles = find_cycles(graph)
    cycle_details = [
        {
            "modules": component,
            "edges": [
                [module, dependency]
                for module in component
                for dependency in sorted(graph[module])
                if dependency in component
            ],
        }
        for component in cycles
    ]
    layers = dependency_layers(graph)
    repository = root.parents[1]
    tracked_result = subprocess.run(
        ["git", "-C", str(repository), "ls-files", "-z", "--", "verification/soroban"],
        check=True,
        stdout=subprocess.PIPE,
    )
    tracked_paths = {
        item.decode("utf-8")
        for item in tracked_result.stdout.split(b"\0")
        if item
    }
    tracked_modules: list[str] = []
    untracked_modules: list[str] = []
    for path in paths:
        relative_to_repository = str(path.relative_to(repository))
        target = tracked_modules if relative_to_repository in tracked_paths else untracked_modules
        target.append(str(path.relative_to(root)))
    return {
        "root": str(root),
        "module_count": len(paths),
        "modules": [
            {"module": path.stem, "path": str(path.relative_to(root))}
            for path in paths
        ],
        "imports": imported_by_file,
        "external_imports": dict(sorted(external.items())),
        "missing_imports": dict(sorted(missing.items())),
        "duplicate_basenames": duplicates,
        "cycles": cycle_details,
        "dependency_layers": layers,
        "layered_module_count": sum(map(len, layers)),
        "tracked_module_count": len(tracked_modules),
        "tracked_modules": tracked_modules,
        "untracked_module_count": len(untracked_modules),
        "untracked_modules": untracked_modules,
    }


def print_human(report: dict[str, object]) -> None:
    print(f"Lean modules: {report['module_count']}")
    print(f"Tracked Lean modules: {report['tracked_module_count']}")
    print(f"New untracked Lean modules: {report['untracked_module_count']}")
    print(f"Dependency layers: {len(report['dependency_layers'])}")
    print(f"Layered modules: {report['layered_module_count']}")
    for label, key in (
        ("Missing imports", "missing_imports"),
        ("Duplicate basenames", "duplicate_basenames"),
        ("Dependency cycles", "cycles"),
    ):
        value = report[key]
        count = len(value) if isinstance(value, (dict, list)) else 0
        print(f"{label}: {count}")
        if isinstance(value, dict):
            for item, paths in value.items():
                print(f"  {item}: {', '.join(paths)}")
        elif isinstance(value, list):
            for cycle in value:
                print(f"  modules: {', '.join(cycle['modules'])}")
                for source, target in cycle["edges"]:
                    print(f"    {source} -> {target}")


def main() -> int:
    parser = argparse.ArgumentParser()
    parser.add_argument(
        "--root",
        type=Path,
        default=Path(__file__).resolve().parents[1],
        help="verification/soroban directory",
    )
    parser.add_argument("--json", action="store_true")
    parser.add_argument("--emit-copy-list", action="store_true")
    parser.add_argument("--emit-lake-roots", action="store_true")
    parser.add_argument(
        "--include-generated-roots",
        action="store_true",
        help="append generated module names to --emit-lake-roots output",
    )
    parser.add_argument("--emit-import-module", action="store_true")
    parser.add_argument(
        "--draft-all",
        action="store_true",
        help=(
            "select the exact flat-workspace draft inventory; the excluded "
            "refinement and candidate modules have dedicated checks"
        ),
    )
    parser.add_argument(
        "--relative-paths",
        action="store_true",
        help="emit repository-relative paths with --emit-copy-list",
    )
    parser.add_argument(
        "--module-root",
        action="append",
        default=[],
        help=(
            "restrict copy/import output to the transitive local import closure "
            "of this module; repeat for multiple roots"
        ),
    )
    parser.add_argument(
        "--copy-to",
        type=Path,
        help="copy exactly the clean, pruned module inventory into a flat workspace",
    )
    parser.add_argument(
        "--output",
        type=Path,
        help="write the selected static report to this path instead of stdout",
    )
    args = parser.parse_args()
    if args.include_generated_roots and not args.emit_lake_roots:
        parser.error("--include-generated-roots requires --emit-lake-roots")
    report = analyze(args.root.resolve())
    try:
        if args.module_root and args.draft_all:
            parser.error("--module-root and --draft-all are mutually exclusive")
        selected_modules = (
            transitive_modules(report, args.module_root)
            if args.module_root
            else draft_all_modules(report)
            if args.draft_all
            else report["modules"]
        )
    except ValueError as error:
        parser.error(str(error))

    if args.json:
        rendered = json.dumps(report, indent=2, sort_keys=True)
    elif args.emit_copy_list:
        rendered = "\n".join(
            shlex.quote(
                str((args.root / entry["path"]).relative_to(args.root.parents[1]))
                if args.relative_paths
                else str(args.root / entry["path"])
            )
            for entry in selected_modules
        )
    elif args.emit_lake_roots:
        modules = [entry["module"] for entry in selected_modules]
        if args.include_generated_roots:
            modules.extend(sorted(GENERATED_MODULES))
        rendered = "roots := #[" + ", ".join(f"`{module}" for module in modules) + "]"
    elif args.emit_import_module:
        rendered = "\n".join(
            f"import {entry['module']}"
            for entry in selected_modules
        )
    elif args.copy_to:
        args.copy_to.mkdir(parents=True, exist_ok=True)
        for entry in selected_modules:
            source = args.root / entry["path"]
            shutil.copy2(source, args.copy_to / source.name)
        rendered = None
    else:
        if args.output:
            parser.error(
                "--output requires --json, --emit-copy-list, --emit-lake-roots, "
                "or --emit-import-module"
            )
        print_human(report)
        rendered = None

    if rendered is not None:
        if args.output:
            args.output.write_text(rendered + "\n", encoding="utf-8")
        else:
            print(rendered)

    return 1 if (
        report["missing_imports"]
        or report["duplicate_basenames"]
        or report["cycles"]
    ) else 0


if __name__ == "__main__":
    raise SystemExit(main())
