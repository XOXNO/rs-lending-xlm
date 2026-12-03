#!/usr/bin/env python3
"""Extract and check the Wasmi fuel counter methods used by the Protocol 28 lending harness."""

import argparse
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys
import tarfile
import tomllib

from scope_native_wasmi_models import scope_external_models

ROOT = Path(__file__).resolve().parents[3]
HOST = ("soroban-env-host", "28.0.2", "36d7e5920c200939164cc58038224e2d90d7e2fabbfa505d6e2129d648dce7e2")
ENGINE = ("soroban-wasmi", "0.31.1-soroban.20.0.1", "710403de32d0e0c35375518cb995d4fc056d0d48966f2e56ea471b8cb8fc9719")
HOST_REVISION = "5061e9c40ce6fc74ade9b9b3b49465b0cf7fdccb"
ENGINE_REVISION = "0ed3f3dee30dc41ebe21972399e0a73a41944aa0"
ENGINE_ENTRY_HASH = "27c5d0df5b0d0ee7523ecdbec1f20de35a931f27857de18e095ceacc125e039d"
HOST_SOURCE_HASHES = {
    "src/budget/wasmi_helper.rs": "72c4869ce8a190b7afb82091692330700c6f43ba984164815d95ca3c1d62b6b3",
    "src/vm/fuel_refillable.rs": "b8e65b7971534028a2e4f2e865653cee23252a4b750ba5c9da35071b7b1cb110",
}
PREFLIGHT_WRAPPER = """
    pub fn check_counter(counter: &Fuel, delta: u64) -> Result<(), TrapCode> {
        counter.sufficient_fuel(delta)
    }
"""


def digest(data):
    return hashlib.sha256(data).hexdigest()


def require(condition, message):
    if not condition:
        raise ValueError(message)


def git(repo, *args):
    return subprocess.check_output(["git", "-C", str(repo), *args], text=True).strip()


def sources(source, expected):
    for path, sha256 in expected.items():
        require(digest((source / path).read_bytes()) == sha256, f"source SHA-256 differs: {path}")


def read_crate(path, package, revision, output):
    name, version, checksum = package
    require(digest(path.read_bytes()) == checksum, f"archive SHA-256 differs: {path}")
    with tarfile.open(path) as archive:
        archive.extractall(output, filter="data")
    root = output / f"{name}-{version}"
    metadata = json.loads((root / ".cargo_vcs_info.json").read_text())
    require(metadata["git"]["sha1"] == revision, f"crate VCS revision differs: {name}")
    return root


def package(lock, name, version=None):
    entries = [entry for entry in lock["package"] if entry["name"] == name and
               (version is None or entry["version"] == version)]
    require(len(entries) == 1, f"expected one lockfile entry for {name}")
    return entries[0]


def artifact_hashes(directory):
    pinned = ROOT / "verification/soroban/supply/v2.1.0.sha256"
    hashes = {}
    for line in pinned.read_text().splitlines():
        expected, artifact = line.split()
        require(Path(artifact).name == artifact, f"invalid pinned artifact name {artifact}")
        require(digest((directory / artifact).read_bytes()) == expected, f"artifact SHA-256 differs: {artifact}")
        hashes[artifact] = expected
    require(set(hashes) == {"controller.wasm", "pool.wasm", "position_nft.wasm", "price_aggregator.wasm"},
            "expected the four v2.1.0 lending artifacts")
    return hashes


def check(args):
    foundation = args.foundation.resolve()
    if args.artifacts:
        pin_file = ROOT / "verification/soroban/supply/lakefile.lean"
        pin_pattern = r'sorobanLeanRev \|>.getD "([0-9a-f]{40})"'
    else:
        pin_file = ROOT / "verification/aeneas/integration/check-settlement.sh"
        pin_pattern = r'^foundation=([0-9a-f]{40})$'
    match = re.search(pin_pattern, pin_file.read_text(), re.M)
    require(match is not None, "missing lending SorobanLean pin")
    revision = match.group(1)
    require(git(foundation, "rev-parse", "HEAD") == revision, f"expected SorobanLean {revision}")
    require(not git(foundation, "status", "--porcelain", "--untracked-files=all"), "dirty SorobanLean checkout")
    sys.dont_write_bytecode = True
    sys.path.insert(0, str(foundation / "scripts"))
    import test_native_wasmi_fuel as native

    lock_bytes = (ROOT / "Cargo.lock").read_bytes()
    lock = tomllib.loads(lock_bytes.decode())
    for name, version, sha256 in (HOST, ENGINE):
        entry = package(lock, name)
        require((entry["version"], entry.get("checksum")) == (version, sha256), f"unexpected pin for {name}")
    host_dependencies = package(lock, HOST[0])["dependencies"]
    engine_dependencies = package(lock, ENGINE[0])["dependencies"]
    require(ENGINE[0] in host_dependencies and "wasmparser 0.116.1" in host_dependencies,
            "unexpected Soroban host Wasm dependencies")
    names = ("smallvec", "spin", "wasmi_arena", "wasmi_core", "wasmparser-nostd")
    require(set(names) == set(engine_dependencies), "unexpected Wasmi runtime dependencies")
    dependencies = {name: package(lock, name) for name in names}
    require(dependencies["wasmi_core"]["version"] == "0.13.0", "unexpected Wasmi core version")
    artifacts = artifact_hashes(args.artifacts) if args.artifacts else None

    output = args.output.resolve()
    require(not output.exists() or (output.is_dir() and not any(output.iterdir())), "use an empty output directory")
    source_root = output / "source"
    source_root.mkdir(parents=True)
    host = read_crate(args.host_crate, HOST, HOST_REVISION, source_root)
    sources(host, HOST_SOURCE_HASHES)
    engine = read_crate(args.engine_crate, ENGINE, ENGINE_REVISION, source_root)
    engine_sources = {**native.SOURCE_HASHES, native.ENTRY: ENGINE_ENTRY_HASH}
    sources(engine, engine_sources)
    (engine / "Cargo.lock").write_bytes(lock_bytes)
    entry = engine / native.ENTRY
    wrappers = native.WRAPPERS.rstrip().removesuffix("}") + PREFLIGHT_WRAPPER + "}\n"
    with entry.open("a") as source:
        source.write(wrappers)

    bridge = output / "Bridge.lean"
    extra_bridge = Path(__file__).with_name("WasmiFuelPreflight.lean.inc")
    bridge.write_text((native.EXAMPLE / "Bridge.lean").read_text() + "\n" + extra_bridge.read_text())
    methods = {*native.METHODS, "NativeWasmiFuel.Code.store.Fuel.sufficient_fuel"}
    theorems = [*native.THEOREMS, "NativeWasmiFuel.Bridge.sufficient_fuel_matches",
                "NativeWasmiFuel.Bridge.sufficient_fuel_projects"]

    proof = output / "proof"
    command = [
        sys.executable, str(foundation / "scripts/extract.py"),
        "--manifest", str(engine / "Cargo.toml"), "--output", str(proof), "--name", "NativeWasmiFuel",
        "--bridge", str(bridge), "--external-models", str(native.EXAMPLE),
        "--cargo-arg=--lib", "--scope-lean-discriminants", "--check",
        "--charon", str(args.charon.resolve()), "--aeneas", str(args.aeneas.resolve()),
        "--aeneas-library", str(args.aeneas_library.resolve()),
    ]
    for name in re.findall(r"^    pub fn (\w+)\(", wrappers, re.M):
        command.extend(("--root", f"crate::native_fuel_proof::{name}"))
    for name in native.OPAQUE_TYPES:
        command.extend(("--opaque", name))
    for name in theorems:
        command.extend(("--theorem", name))
    subprocess.run(command, check=True)

    extraction = json.loads((proof / "extraction.json").read_text())
    translation = json.loads((proof / "translation.json").read_text())
    translated = {
        row["lean_name"] for row in translation["functions"]
        if row["is_local"] and not row["is_opaque"] and row["source"]["file"] in (native.STORE_SOURCE, native.CALLER_SOURCE)
    }
    require(translation["crate"] == "soroban_wasmi" and methods <= translated,
            "Wasmi fuel methods were not translated")
    translated_sources = {**engine_sources, native.ENTRY: digest(entry.read_bytes())}
    require(extraction["translated_local_sources_sha256"] == translated_sources,
            "translated source hashes do not match the pinned Wasmi engine")
    require(extraction["lean_build_checked"] and set(extraction["checked_theorems"]) == set(theorems),
            "Lean did not audit every required fuel theorem")
    functions = {row["rust_name"] for row in translation["functions"] if row["is_opaque"]}
    types = {row["rust_name"] for row in translation["types"]
             if row["lean_file"] == "NativeWasmiFuel/Code/TypesExternal_Template.lean"}
    require(functions == native.EXTERNAL_FUNCTIONS and types == native.EXTERNAL_TYPES and
            not extraction["missing_external_models"], "unexpected Aeneas external dependencies")
    extracted_lock = tomllib.loads((engine / "Cargo.lock").read_text())
    for name, expected in dependencies.items():
        require(package(extracted_lock, name) == expected, f"extraction changed the locked dependency {name}")

    # Keep the original extraction hashes and record a separately checked
    # namespaced build for linking with the lending Aeneas modules.
    scoped = scope_external_models(proof)
    subprocess.run(["lake", "build"], cwd=proof, check=True)
    native_report = {
        "scope": "Protocol 28 dependency source extraction for Wasmi fuel counters",
        "protocol": 28,
        "lending_release": "v2.1.0" if artifacts else None,
        "lending_artifacts_sha256": artifacts,
        "lending_lock_sha256": digest(lock_bytes),
        "soroban_lean_revision": revision,
        "native_host": {"version": HOST[1], "revision": HOST_REVISION, "archive_sha256": HOST[2]},
        "native_wasmi": {"version": ENGINE[1], "revision": ENGINE_REVISION, "archive_sha256": ENGINE[2]},
        "native_host_boundary_sources_sha256": HOST_SOURCE_HASHES,
        "native_wasmi_sources_sha256": engine_sources,
        "tool_versions": {"charon": translation["charon_version"], "aeneas": translation["aeneas_version"],
                          "lean": (foundation / "lean-toolchain").read_text().strip()},
        "native_wasmi_dependencies": dependencies,
        "translated_methods": sorted(methods),
        "checked_theorems": extraction["checked_theorems"],
        "external_models_sha256": extraction["external_models_sha256"],
        **scoped,
        "assumptions": [
            "Aeneas models the reviewed foreign Rust types and functions used by the fuel methods.",
            "The fuel projection starts from translated Wasmi Fuel, Store, or Caller values.",
            "The refill theorem takes the CPU budget and instruction-rate projection as premises.",
        ],
        "open": [
            "Relate compiled lending execution to native Wasmi fuel charges and Soroban's live host budget.",
            "Connect native metered outcomes, committed effects, and rollback to the linked Lean VM.",
        ],
        "extraction_report": "proof/extraction.json",
    }
    report = output / "protocol28-wasmi-fuel.json"
    report.write_text(json.dumps(native_report, indent=2, sort_keys=True) + "\n")
    print(report)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--artifacts", type=Path, help="optionally verify the v2.1.0 artifact hashes")
    for name in ("foundation", "host-crate", "engine-crate", "output", "charon", "aeneas", "aeneas-library"):
        parser.add_argument(f"--{name}", required=True, type=Path)
    try:
        check(parser.parse_args())
    except (OSError, ValueError, subprocess.CalledProcessError) as error:
        parser.exit(1, f"Protocol 28 Wasmi fuel check failed: {error}\n")


if __name__ == "__main__":
    main()
