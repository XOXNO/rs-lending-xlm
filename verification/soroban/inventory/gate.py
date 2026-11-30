#!/usr/bin/env python3
"""Audit whole-endpoint evidence for the pinned v2.1.0 Wasm."""

import argparse
from dataclasses import dataclass
from functools import lru_cache
import io
import json
import os
from pathlib import Path
import re
import shutil
import subprocess
import sys
import tarfile
import tomllib

from check import BASELINE, HERE, RELEASES, ROOT, canonical_json, check_candidate, command, require, sha256


FOUNDATION = "681b149eb63acc88f7688628dc5cf112d15c0900"
PROTOCOL = 28
BRANCH_FILES = {
    "controller": "controller-endpoints",
    "pool": "pool-endpoints",
    "position_nft": "position-nft",
    "price_aggregator": "price-aggregator",
}
ARTIFACT_DECLARATIONS = {
    "controller": "LendingRelease.controller",
    "pool": "LendingRelease.pool",
    "position_nft": "LendingRelease.positionNft",
    "price_aggregator": "LendingRelease.priceAggregator",
}
LEAN_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_]*(?:\.[A-Za-z_][A-Za-z0-9_]*)*")
BRANCH_ID = re.compile(r"[a-z][a-z0-9_]*")
DIGEST = re.compile(r"[0-9a-f]{64}")


@dataclass(frozen=True)
class EndpointEvidence:
    proof: tuple[Path, str]
    specification: tuple[Path, str]
    lean_support: list[Path]
    artifact_check: tuple[Path, Path] | None
    native_replay: Path


def unique_object(pairs):
    result = {}
    for key, value in pairs:
        require(key not in result, f"duplicate JSON key {key!r}")
        result[key] = value
    return result


def read_json(path):
    return json.loads(path.read_text(), object_pairs_hook=unique_object)


@lru_cache(maxsize=None)
def read_release_source(path):
    commit = RELEASES[BASELINE]["source_commit"]
    return command("git", "show", f"{commit}:{path}").splitlines()


@lru_cache(maxsize=1)
def locked_crates():
    lock = b"\n".join(read_release_source("Cargo.lock"))
    packages = tomllib.loads(lock.decode())["package"]
    return {(row["name"], f"{row['name']}-{row['version']}"): row["checksum"]
            for row in packages if row.get("source", "").startswith("registry+")
            and DIGEST.fullmatch(row.get("checksum", ""))}


@lru_cache(maxsize=None)
def locked_crate_archive(crate, directory):
    checksum = locked_crates().get((crate, directory))
    require(checksum is not None, f"{crate} ({directory}): crate is absent from tagged lock")
    cargo = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo"))
    for candidate in sorted((cargo / "registry" / "cache").glob(f"*/{directory}.crate")):
        content = candidate.read_bytes()
        if sha256(content) == checksum:
            return content
    raise ValueError(f"{crate} ({directory}): no cached archive matches the tagged Cargo.lock checksum")


@lru_cache(maxsize=None)
def read_crate_source(crate, path):
    content = locked_crate_archive(crate, path.parts[0])
    with tarfile.open(fileobj=io.BytesIO(content), mode="r:gz") as archive:
        member = archive.getmember(path.as_posix())
        require(member.isfile(), f"{crate}: {path} is not a source file in the locked archive")
        with archive.extractfile(member) as source:
            return source.read().splitlines()


def validate_source(ref, label):
    path = Path(ref["path"])
    line = ref["line"]
    require(type(line) is int and line > 0, f"{label}: invalid source line")
    require(not path.is_absolute() and path.parts and ".." not in path.parts,
            f"{label}: invalid source path")
    lines = read_crate_source(ref["crate"], path) if "crate" in ref else read_release_source(path)
    require(line <= len(lines), f"{label}: source line exceeds locked file {path}")


def branch_ids(contract, expected_exports, reviewed_digest, reviewed_exports=None):
    reviewed_exports = reviewed_exports or {}
    path = HERE.parent / BRANCH_FILES[contract] / "branches.json"
    if not path.is_file():
        require(reviewed_digest is None and not reviewed_exports,
                f"{contract}: reviewed branch inventory is missing")
        return {}

    pins = RELEASES[BASELINE]
    inventory = read_json(path)
    require(inventory["contract"] == contract
            and inventory["source_commit"] == pins["source_commit"]
            and inventory["artifact_sha256"] == pins[contract], f"{contract}: stale branch pins")
    if reviewed_digest is not None:
        require(sha256(path.read_bytes()) == reviewed_digest, f"{contract}: stale branch review")
    exports = inventory["exports"]
    require(exports.keys() <= expected_exports, f"{contract}: unknown branch inventory export")
    require(reviewed_exports.keys() <= exports.keys(), f"{contract}: missing reviewed export branches")
    if reviewed_digest is not None:
        require(exports.keys() == expected_exports, f"{contract}: incomplete reviewed export inventory")
    obligations = {}
    for export, branches in exports.items():
        require(isinstance(branches, list) and branches, f"{contract}.{export}: empty branch inventory")
        if export in reviewed_exports:
            require(sha256(canonical_json(branches).encode()) == reviewed_exports[export],
                    f"{contract}.{export}: stale export branch review")
        for branch in branches:
            branch_id = branch["id"]
            require(BRANCH_ID.fullmatch(branch_id), f"{contract}.{export}: invalid branch ID {branch_id}")
            key = (contract, export, branch_id)
            require(key not in obligations, f"duplicate branch {'.'.join(key)}")
            require(branch["outcome"] in ("success", "rejection") and branch["description"].strip()
                    and branch["sources"], f"{'.'.join(key)}: missing outcome or source")
            for ref in branch["sources"]:
                validate_source(ref, ".".join(key))
            obligations[key] = branch
        require(any(branch["outcome"] == "success" for branch in branches),
                f"{contract}.{export}: no success case")
    return obligations


def reviewed_file(reference, suffix=None, directory="verification/soroban"):
    relative = Path(reference["path"])
    require(not relative.is_absolute() and ".." not in relative.parts
            and (suffix is None or relative.suffix == suffix), f"invalid reviewed path {relative}")
    path = ROOT / relative
    require(path.resolve().is_relative_to(ROOT / directory),
            f"reviewed file is outside {directory}: {relative}")
    require(sha256(path.read_bytes()) == reference["sha256"], f"stale reviewed file {relative}")
    return path


def lean_declaration(reference):
    name = reference["declaration"]
    require(LEAN_NAME.fullmatch(name), f"invalid Lean identifier {name}")
    return reviewed_file(reference, ".lean"), name


def write_artifact_module(workspace, artifacts):
    source = workspace / "LendingRelease.lean"
    require(not source.exists(), "candidate Lean module already exists")
    with source.open("w") as handle:
        handle.write("""namespace LendingRelease

private def nibble (byte : UInt8) : UInt8 :=
  if byte <= 57 then byte - 48 else byte - 87

private def fromHex (text : String) : ByteArray :=
  let bytes := text.toUTF8
  (bytes.size / 2).fold (init := ByteArray.empty) fun index _ out =>
    out.push (16 * nibble bytes[2 * index]! + nibble bytes[2 * index + 1]!)

""")
        for contract, name in ARTIFACT_DECLARATIONS.items():
            encoded = (artifacts / f"{contract}.wasm").read_bytes().hex()
            (workspace / f"{contract}.hex").write_text(encoded)
            handle.write(f'def {name.split(".")[-1]} : ByteArray := '
                         f'fromHex (include_str "{contract}.hex")\n')
        handle.write("\nend LendingRelease\n")
    return source


def pinned_checks(artifacts, workspace, lake, entries):
    output = workspace / ".lake/build/lib/lean"
    output.mkdir(parents=True, exist_ok=True)
    compiled = {}

    def compile_module(source):
        module = source.stem
        require(LEAN_NAME.fullmatch(module) and "." not in module, f"invalid Lean module {module}")
        if module in compiled:
            require(compiled[module] == source, f"conflicting Lean modules named {module}")
        else:
            target = output / f"{module}.olean"
            staged = workspace / source.name
            if source != staged:
                if staged.exists():
                    require(staged.read_bytes() == source.read_bytes(),
                            f"existing staged source differs from reviewed module: {module}")
                else:
                    shutil.copyfile(source, staged)
            subprocess.run([*lake, "env", "lean", "-DwarningAsError=true", "-o", target, staged],
                           cwd=workspace, check=True)
            compiled[module] = source

    compile_module(HERE / "EndpointAudit.lean")
    compile_module(write_artifact_module(workspace, artifacts))
    checks = []
    replays = set()
    artifact_checks = set()
    pins = " ".join(ARTIFACT_DECLARATIONS.values())
    for entry in entries:
        proof_path, proof_name = entry.proof
        spec_path, spec_name = entry.specification
        for source in entry.lean_support:
            compile_module(source)
        compile_module(spec_path)
        compile_module(proof_path)
        checks.append(f"#audit_soroban_theorem {proof_name}")
        checks.append(f"#audit_lending_endpoint {proof_name} from {proof_path.stem} "
                      f"against {spec_name} from {spec_path.stem} for {pins}")
        if entry.artifact_check is not None:
            artifact_checks.add(entry.artifact_check)
        replays.add(entry.native_replay)
    script = workspace / "AuditPinnedEndpoints.lean"
    with script.open("w") as handle:
        for module in compiled:
            handle.write(f"import {module}\n")
        handle.write("\n" + "\n".join(checks))
        handle.write("\n\ndef main (args : List String) : IO Unit := do\n")
        handle.write('  let [directory] := args | throw (IO.userError "expected artifact directory")\n')
        for contract, declaration in ARTIFACT_DECLARATIONS.items():
            handle.write(f'  unless {declaration} == (← IO.FS.readBinFile '
                         f'(System.FilePath.mk directory / "{contract}.wasm")) do\n')
            handle.write(f'    throw (IO.userError "audited Lean bytes differ for {contract}.wasm")\n')
        names = ", ".join(ARTIFACT_DECLARATIONS.values())
        handle.write(f"  let .ok _ := SorobanLean.Host.LinkedArtifact.loadRegistry [{names}] 28\n")
        handle.write('    | throw (IO.userError "the pinned artifacts do not form a valid linked registry")\n')
    subprocess.run([*lake, "env", "lean", "-DwarningAsError=true", "--run", script, artifacts],
                   cwd=workspace, check=True)
    for source, artifact in sorted(artifact_checks):
        subprocess.run([*lake, "env", "lean", "-DwarningAsError=true", "--run", source, artifacts / artifact],
                       cwd=workspace, check=True)
    for replay in sorted(replays):
        subprocess.run(["bash", replay, artifacts], cwd=ROOT, check=True)


def gate(artifacts, revision, workspace, lake, *, preflight=False):
    check_candidate(artifacts)
    recorded = read_json(HERE / "inventory.json")
    signatures = recorded["release_function_signatures"]
    review = read_json(HERE / "endpoint-evidence.json")
    require(review["schema_version"] == 1 and review["release"] == BASELINE
            and review["source_commit"] == RELEASES[BASELINE]["source_commit"]
            and review["foundation_commit"] == revision == FOUNDATION
            and review["protocol"] == PROTOCOL, "endpoint review uses stale release or foundation pins")
    reviewed = review["reviewed_branch_sha256"]
    require(reviewed.keys() <= BRANCH_FILES.keys(), "unknown reviewed branch inventory")
    require(all(isinstance(digest, str) and DIGEST.fullmatch(digest) for digest in reviewed.values()),
            "invalid branch review digest")
    per_export = review.get("reviewed_export_sha256", {})
    require(isinstance(per_export, dict) and per_export.keys() <= BRANCH_FILES.keys(),
            "unknown contract in export reviews")
    for contract, exports in per_export.items():
        require(isinstance(exports, dict) and exports.keys() <= signatures[contract].keys(),
                f"{contract}: unknown export review")
        require(all(isinstance(digest, str) and DIGEST.fullmatch(digest) for digest in exports.values()),
                f"{contract}: invalid export review digest")

    obligations = {}
    reviewed_export_keys = set()
    pending_export_reviews = set()
    for contract in BRANCH_FILES:
        actual = signatures[contract].keys()
        export_reviews = per_export.get(contract, {})
        obligations.update(branch_ids(contract, actual, reviewed.get(contract), export_reviews))
        approved = actual if contract in reviewed else export_reviews.keys()
        reviewed_export_keys.update((contract, export) for export in approved)
        pending_export_reviews.update((contract, export) for export in actual - approved)
    entries = []
    covered = set()
    declarations = set()
    for row in review["whole_endpoint_evidence"]:
        key = (row["contract"], row["export"], row["branch"])
        require(key in obligations, f"unknown branch {'.'.join(key)}")
        require(key not in covered, f"duplicate evidence for {'.'.join(key)}")
        branch_digest = sha256(canonical_json(obligations[key]).encode())
        require(row["branch_sha256"] == branch_digest, f"{'.'.join(key)}: stale branch evidence")
        proof_path, proof_name = lean_declaration(row["proof"])
        spec_path, spec_name = lean_declaration(row["specification"])
        require(proof_path != spec_path and proof_name not in declarations and spec_name not in declarations
                and proof_name != spec_name, f"{'.'.join(key)}: evidence must have distinct reviewed declarations")
        replay_record = row["native_replay"]
        replay = reviewed_file(replay_record, ".sh")
        require(replay_record["tests"], f"{'.'.join(key)}: missing reviewed native tests")
        for test in replay_record["tests"]:
            reviewed_file(test, ".rs", "tests/test-harness/tests")
        for dependency in row["inputs"]:
            reviewed_file(dependency, directory="")
        support = [reviewed_file(source, ".lean") for source in row.get("lean_support", [])]
        require(proof_path not in support and spec_path not in support,
                f"{'.'.join(key)}: the proof and specification cannot be support modules")
        checker = row.get("artifact_check")
        artifact_check = (reviewed_file(checker, ".lean"), Path(f"{key[0]}.wasm")) if checker else None
        covered.add(key)
        declarations.update((proof_name, spec_name))
        entries.append(EndpointEvidence((proof_path, proof_name), (spec_path, spec_name), support,
                                        artifact_check, replay))

    if preflight:
        print(f"Validated artifact and reviewed file bindings for {len(entries)} branch registrations.")
        return 0

    if entries:
        require(workspace is not None and lake, "whole-endpoint audit requires the pinned Lean workspace")
        pinned_checks(artifacts, workspace, lake, entries)

    for key in sorted(covered):
        print(f"{'.'.join(key)}: reviewed theorem and enforcing native replay passed.", flush=True)
    pending_branch_proofs = obligations.keys() - covered
    for key in sorted(pending_export_reviews):
        print(f"{'.'.join(key)}: reviewed branch inventory required", file=sys.stderr)
    for key in sorted(pending_branch_proofs):
        if key[:2] in reviewed_export_keys:
            print(f"{'.'.join(key)}: whole-endpoint theorem and enforcing native replay required", file=sys.stderr)
    complete_exports = reviewed_export_keys - {key[:2] for key in pending_branch_proofs}
    print(f"{len(complete_exports)} complete exports, {len(covered)} audited branch proofs, "
          f"{len(pending_branch_proofs)} recorded branches without full evidence, and "
          f"{len(pending_export_reviews)} exports pending branch inventory review.", file=sys.stderr)
    return 3 if pending_export_reviews or pending_branch_proofs else 0


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--preflight", action="store_true",
                        help="validate reviewed file bindings before running the proof and replay suites")
    parser.add_argument("artifacts", type=Path)
    parser.add_argument("foundation_commit")
    parser.add_argument("workspace", type=Path)
    parser.add_argument("lake", nargs=argparse.REMAINDER)
    args = parser.parse_args()
    return gate(args.artifacts.resolve(), args.foundation_commit, args.workspace.resolve(), args.lake,
                preflight=args.preflight)


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError, AttributeError, tarfile.TarError, subprocess.CalledProcessError) as error:
        sys.exit(f"endpoint gate: {error}")
