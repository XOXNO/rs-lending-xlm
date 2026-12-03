#!/usr/bin/env python3
"""Extract pinned Host and Wasmi fuel methods using Soroban Lean's models."""

import argparse
import hashlib
import json
import os
from pathlib import Path
import subprocess
import sys
import tarfile
import tempfile
import tomllib


HOST_REVISION = "5061e9c40ce6fc74ade9b9b3b49465b0cf7fdccb"


def extract_wasmi(args, scripts, output):
    from test_native_wasmi_fuel import EXAMPLE, METHODS, OPAQUE_TYPES, WRAPPERS
    sys.path.insert(0, str(Path(__file__).resolve().parents[2] / "soroban/production"))
    from scope_native_wasmi_models import scope_external_models

    lock = (Path(__file__).resolve().parents[3] / "Cargo.lock").read_bytes()
    pin, = (item for item in tomllib.loads(lock.decode())["package"]
            if item["name"] == "soroban-wasmi")
    with args.wasmi_crate.open("rb") as archive:
        if hashlib.file_digest(archive, "sha256").hexdigest() != pin["checksum"]:
            raise ValueError("the Wasmi archive differs from the lending Cargo.lock")
    unpacked = output / "wasmi-source"
    unpacked.mkdir()
    with tarfile.open(args.wasmi_crate) as archive:
        archive.extractall(unpacked, filter="data")
    source = unpacked / f"soroban-wasmi-{pin['version']}"
    (source / "Cargo.lock").write_bytes(lock)
    with (source / "src/lib.rs").open("a") as entry:
        entry.write(WRAPPERS)
    proof = output / "wasmi-proof"
    command = [
        sys.executable, scripts / "extract.py", "--manifest", source / "Cargo.toml",
        "--output", proof, "--name", "NativeWasmiFuel", "--bridge", EXAMPLE / "Bridge.lean",
        "--external-models", EXAMPLE, "--cargo-arg=--lib", "--scope-lean-discriminants",
        "--aeneas-home", args.aeneas_home.resolve(),
    ]
    for root in ("reset_counter", "consumed_counter", "add_counter", "consume_counter",
                 "reset_store", "add_store", "consumed_store", "total_store",
                 "consumed_caller", "total_caller", "add_caller", "reset_caller"):
        command.extend(("--root", f"crate::native_fuel_proof::{root}"))
    for boundary in OPAQUE_TYPES:
        command.extend(("--opaque", boundary))
    subprocess.run(command, check=True)
    translation = json.loads((proof / "translation.json").read_bytes())
    translated = {item["lean_name"] for item in translation["functions"]
                  if item["is_local"] and not item["is_opaque"]
                  and item["source"]["file"] in ("src/store.rs", "src/func/caller.rs")}
    if not METHODS.keys() <= translated:
        raise ValueError("the pinned Wasmi fuel methods were not translated")

    # Keep Wasmi's external projections separate from the Pool and budget
    # extractions, which already define some of the same Rust names.
    path = proof / "extraction.json"
    evidence = json.loads(path.read_bytes())
    if evidence["missing_external_models"]:
        raise ValueError("the Wasmi fuel extraction has missing external models")
    evidence["wasmi_archive_sha256"] = pin["checksum"]
    evidence.update(scope_external_models(proof))
    path.write_text(json.dumps(evidence, indent=2) + "\n")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for arg in ("host", "soroban-lean", "aeneas-home", "output"):
        parser.add_argument(f"--{arg}", type=Path, required=True)
    parser.add_argument("--wasmi-crate", type=Path, help="Cargo registry archive pinned by lending Cargo.lock")
    args = parser.parse_args()
    output = args.output.resolve()
    scripts = args.soroban_lean.resolve() / "scripts"
    sys.path.insert(0, str(scripts))
    from test_native_fuel_settlement import (
        EXAMPLE, EXTERNAL_FUNCTIONS, EXTERNAL_TYPES, METHOD, OPAQUE_MODULES,
        RUST_METHOD, SOURCE, SOURCE_SHA256, WRAPPER, qualify_host_namespace,
    )

    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryFile() as archive:
        subprocess.run(["git", "-C", args.host, "archive", HOST_REVISION],
                       stdout=archive, check=True)
        archive.seek(0)
        source = output / "source"
        source.mkdir()
        subprocess.run(["tar", "-xf", "-", "-C", source], stdin=archive, check=True)
    entry = source / SOURCE
    original = entry.read_bytes()
    if hashlib.sha256(original).hexdigest() != SOURCE_SHA256:
        raise ValueError("the fuel method differs from the reviewed Host source")
    entry.write_bytes(original + WRAPPER)
    proof = output / "proof"
    command = [
        sys.executable, scripts / "extract.py", "--manifest", source / "Cargo.toml",
        "--output", proof, "--name", "NativeFuelSettlement",
        "--bridge", EXAMPLE / "Bridge.lean", "--external-models", EXAMPLE / "SourceModels",
        "--root", "crate::vm::fuel_refillable::native_fuel_settlement",
        "--cargo-arg=-p", "--cargo-arg=soroban-env-host", "--cargo-arg=--lib",
        "--cargo-arg=--locked", "--aeneas-home", args.aeneas_home.resolve(),
        "--scope-lean-discriminants",
    ]
    for module in OPAQUE_MODULES:
        command.extend(("--opaque", module))
    subprocess.run(command, env={**os.environ, "GIT_REVISION": HOST_REVISION}, check=True)
    evidence_path = proof / "extraction.json"
    evidence = json.loads(evidence_path.read_bytes())
    translation = json.loads((proof / "translation.json").read_bytes())
    matches = [
        item for item in translation["functions"]
        if item["lean_name"] == METHOD and item["rust_name"] == RUST_METHOD
        and item["is_local"] and not item["is_opaque"] and item["source"]["file"] == SOURCE
    ]
    external_functions = {item["rust_name"] for item in translation["functions"] if item["is_opaque"]}
    external_types = {
        item["rust_name"] for item in translation["types"]
        if item["lean_file"] == "NativeFuelSettlement/Code/TypesExternal_Template.lean"
    }
    if (len(matches) != 1 or translation["crate"] != "soroban_env_host"
            or evidence["translated_local_sources_sha256"].get(SOURCE)
            != hashlib.sha256(original + WRAPPER).hexdigest()
            or evidence["missing_external_models"]
            or external_functions != EXTERNAL_FUNCTIONS or external_types != EXTERNAL_TYPES):
        raise ValueError("extraction differs from the reviewed settlement method or its models")
    evidence["host_revision"] = HOST_REVISION
    evidence["qualification"] = qualify_host_namespace(proof)
    evidence_path.write_text(json.dumps(evidence, indent=2) + "\n")
    if args.wasmi_crate is not None:
        extract_wasmi(args, scripts, output)


if __name__ == "__main__":
    main()
