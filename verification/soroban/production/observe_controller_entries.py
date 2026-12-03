#!/usr/bin/env python3
"""Read the pinned Wasmi code map and check native Controller entry prefixes."""

import argparse
import json
from pathlib import Path
import re
import subprocess
import tempfile
import tomllib

from check_protocol28_wasmi_fuel import (
    ENGINE, ENGINE_REVISION, HOST, HOST_REVISION, HOST_SOURCE_HASHES,
    ROOT, digest, package, read_crate, require, sources,
)

READERS = {
    "src/engine/mod.rs": ("pub(crate) fn resolve_instr(", "fn resolve_instr("),
    "src/engine/code_map.rs": ("pub fn get_instr(", "pub fn instr_end("),
}
LOCAL_READER = """
impl Engine {
    pub(crate) fn controller_probe_locals(&self, body: CompiledFunc) -> usize {
        self.inner.res.read().code_map.header(body).len_locals()
    }
}
"""


def append(path, text):
    with path.open("a") as source:
        source.write("\n" + text + "\n")


def observe(args, output):
    lock = (ROOT / "Cargo.lock").read_bytes()
    pinned_packages = tomllib.loads(lock.decode())["package"]
    for name, version, checksum in (HOST, ENGINE):
        pinned = package({"package": pinned_packages}, name)
        require((pinned["version"], pinned.get("checksum")) == (version, checksum), f"unexpected pin for {name}")

    host = read_crate(args.host_crate, HOST, HOST_REVISION, output)
    engine = read_crate(args.engine_crate, ENGINE, ENGINE_REVISION, output)
    sources(host, HOST_SOURCE_HASHES)
    config = (host / "src/budget/wasmi_helper.rs").read_text()
    costs = re.search(r"(?ms)^pub\(crate\) fn load_calibrated_fuel_costs\(\) -> FuelCosts \{.*?^\}", config)
    setup = re.search(r"(?ms)^    config\n        \.consume_fuel\(true\).*?\.set_fuel_costs\(fuel_costs\);", config)
    require(costs and setup, "pinned Host Wasmi configuration missing")

    hashes = {}
    for filename, declarations in READERS.items():
        path = engine / filename
        source = path.read_bytes()
        hashes[filename] = digest(source)
        text = source.decode()
        for declaration in declarations:
            marker = f"    #[cfg(test)]\n    {declaration}"
            require(text.count(marker) == 1, f"pinned Wasmi reader changed: {declaration}")
            text = text.replace(marker, f"    {declaration}", 1)
        path.write_text(text)
    append(engine / "src/engine/mod.rs", LOCAL_READER)
    probe = Path(__file__).with_name("CompiledControllerProbe.rs").read_text()
    append(engine / "src/module/mod.rs", probe)
    append(engine / "src/lib.rs", "pub use module::observe_controller_entries;")

    (output / "Cargo.toml").write_text(
        '[package]\nname = "controller_entry_probe"\nversion = "0.0.0"\nedition = "2021"\n'
        '[dependencies]\nsoroban-wasmi = { path = "' + engine.name + '" }\n'
        '[profile.dev]\ndebug = 0\n'
    )
    (output / "Cargo.lock").write_bytes(lock)
    (output / "src").mkdir()
    (output / "src/main.rs").write_text(
        "use soroban_wasmi::{Config, FuelCosts, FuelConsumptionMode, observe_controller_entries};\n"
        f"{costs[0]}\n"
        "fn main() {\n"
        '    let wasm = std::fs::read(std::env::args_os().nth(1).expect("Controller path")).unwrap();\n'
        "    let mut config = Config::default();\n"
        "    let fuel_costs = load_calibrated_fuel_costs();\n"
        f"{setup[0]}\n"
        "    observe_controller_entries(&wasm, &config);\n"
        "}\n"
    )
    controller = args.controller.resolve()
    artifact = controller.read_bytes()
    # Use one immutable snapshot for the report and the native compiler.
    (output / "controller.wasm").write_bytes(artifact)
    first = subprocess.run(
        ["cargo", "build", "--offline", "--quiet"], cwd=output, text=True, capture_output=True,
    )
    require(first.returncode == 0, first.stderr)
    run = subprocess.run(
        ["cargo", "run", "--offline", "--locked", "--quiet", "--", "controller.wasm"],
        cwd=output, text=True, capture_output=True,
    )
    require(run.returncode == 0, run.stderr)
    locked = {(dep["name"], dep["version"], dep.get("source"), dep.get("checksum")) for dep in pinned_packages}
    for dep in tomllib.loads((output / "Cargo.lock").read_text())["package"]:
        if dep["name"] not in (ENGINE[0], "controller_entry_probe"):
            require((dep["name"], dep["version"], dep.get("source"), dep.get("checksum")) in locked,
                    f"unlocked probe dependency: {dep['name']}")
    entries = {}
    for row in run.stdout.splitlines():
        name, amount, guard, *account = row.split()
        entries[name] = {
            "first_fuel": int(amount),
            "address_tag_guard_traps_before_import": guard == "true",
            "malformed_account_fuel": [int(charge) for charge in account],
        }
    require(entries.keys() == {"clean_bad_debt", "force_socialize_bad_debt", "repay", "supply"},
            "unexpected compiled prefix results")
    return {
        "controller_sha256": digest(artifact),
        "wasmi_archive_sha256": ENGINE[2],
        "host_archive_sha256": HOST[2],
        "observer_sha256": digest(probe.encode()),
        "instruction_readers_sha256": hashes,
        "entries": entries,
        "scope": "Native code-map observations and boundary executions after VM call admission",
    }


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for name in ("controller", "host-crate", "engine-crate"):
        parser.add_argument(f"--{name}", type=Path, required=True)
    parser.add_argument("--lean-output", type=Path, help="instantiate the Lean route theorems")
    args = parser.parse_args()
    with tempfile.TemporaryDirectory(prefix="controller-entry-probe-") as directory:
        report = observe(args, Path(directory))
    if args.lean_output:
        args.lean_output.write_text(lean_routes(report["entries"]))
    print(json.dumps(report, indent=2, sort_keys=True))


def lean_routes(entries):
    clean = entries["clean_bad_debt"]["malformed_account_fuel"]
    force = entries["force_socialize_bad_debt"]["malformed_account_fuel"]
    require(len(clean) == 4 and len(force) == 5, "unexpected account decoder charge layout")
    require(clean[1:] == force[1:4], "cleanup entries do not share the decoder fuel sequence")
    clean_args, force_args = (" ".join(map(str, charges)) for charges in (clean, force))
    supply = entries["supply"]["first_fuel"]
    repay = entries["repay"]["first_fuel"]
    return f"""import Audit
import ControllerCompiledEntry

namespace ObservedControllerRoutes
open LendingVerification.ControllerCompiledEntry SorobanLean.Host

def cleanBadDebt : CheckedPrefix := .cleanBadDebt {clean_args}
def forceSocializeBadDebt : CheckedPrefix := .forceSocializeBadDebt {force_args}
def supply : CheckedPrefix := .callerTag {supply}
def repay : CheckedPrefix := .callerTag {repay}

theorem cleanWrongCaller (caller account : BitVec 64) (bad : Value.rawTag caller ≠ 77#8) :
    rejectionCharges cleanBadDebt caller account = some [{clean[0]}] :=
  clean_bad_debt_wrong_caller {clean_args} caller account bad

theorem cleanWrongAccount (caller account : BitVec 64) (address : Value.rawTag caller = 77#8)
    (wrongSmall : Value.rawTag account ≠ 6#8) (wrongObject : Value.rawTag account ≠ 64#8) :
    rejectionCharges cleanBadDebt caller account = some {clean} :=
  clean_bad_debt_wrong_account {clean_args} caller account address wrongSmall wrongObject

theorem forceWrongAccount (caller account : BitVec 64)
    (wrongSmall : Value.rawTag account ≠ 6#8) (wrongObject : Value.rawTag account ≠ 64#8) :
    rejectionCharges forceSocializeBadDebt caller account = some {force} :=
  force_socialize_wrong_account {force_args} caller account wrongSmall wrongObject

#check fun caller account bad =>
  rejected_prefix_rolls_back cleanBadDebt caller account [{clean[0]}] (cleanWrongCaller caller account bad)
#check fun caller account address wrongSmall wrongObject =>
  rejected_prefix_rolls_back cleanBadDebt caller account {clean}
    (cleanWrongAccount caller account address wrongSmall wrongObject)
#check fun caller account wrongSmall wrongObject =>
  rejected_prefix_rolls_back forceSocializeBadDebt caller account {force}
    (forceWrongAccount caller account wrongSmall wrongObject)
#check malformed_caller_rollback (charge := {supply})
#check malformed_caller_rollback (charge := {repay})
end ObservedControllerRoutes
"""


if __name__ == "__main__":
    main()
