#!/usr/bin/env python3
"""Check pinned lending exports against Wasm, the contract spec, and Rust."""

import argparse
import difflib
import hashlib
import json
from pathlib import Path
import re
import subprocess
import sys


HERE = Path(__file__).resolve().parent
ROOT = HERE.parents[2]
LEGACY_CONTRACTS = ("controller", "pool")
SOURCE_PATHS = {
    "controller": "contracts/controller/src/lib.rs",
    "pool": "contracts/pool/src/lib.rs",
    "position_nft": "contracts/position-nft/src/contract.rs",
    "price_aggregator": "contracts/price-aggregator/src/lib.rs",
}
EXPORT_COUNTS = {"controller": 74, "pool": 25, "position_nft": 19, "price_aggregator": 10}
RELEASES = {
    "v2.0.0": {
        "source_commit": "b4d8d0b53abac65ad1b8c13d94e6532eadff72f2",
        "controller": "f2a2c8bdfac9185a027f21576a3c48b5a3584e2c259d1035d9420f7e01ca3456",
        "pool": "683c9ad4c1083f34fe5d3cc81f6d86a6be99a7c12b5d9bed20255ec913ad7e06",
    },
    "v2.1.0": {
        "source_commit": "72879c0935502441d0ce2f9bcce4468c85d8b3b5",
        "controller": "53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b",
        "pool": "808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928",
        "position_nft": "74ff76ca61f8e62de42fc3fdf5fd68fe969b6974fa362081ae1f4ffef5e2cffb",
        "price_aggregator": "a250d43bfca2867965910abdb39308a7b16173699edb12e6c9116eddd7c33542",
    },
}
BASELINE = "v2.1.0"
LENDING_OPERATIONS = ("supply", "withdraw", "borrow", "repay")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def command(*args):
    return subprocess.check_output(args, cwd=ROOT)


def sha256(data):
    return hashlib.sha256(data).hexdigest()


def canonical_json(value):
    return json.dumps(value, sort_keys=True, separators=(",", ":"), ensure_ascii=False)


def direct_types(spec_type):
    if isinstance(spec_type, str):
        return {"address": "Address", "bytes": "Bytes", "string": "String"}.get(
            spec_type, spec_type
        )
    [(kind, shape)] = spec_type.items()
    if kind == "udt":
        return shape["name"]
    if kind == "bytes_n":
        return f"BytesN<{shape['n']}>"
    if kind == "tuple":
        return "(" + ",".join(map(direct_types, shape["value_types"])) + ")"
    if kind == "map":
        return f"Map<{direct_types(shape['key_type'])},{direct_types(shape['value_type'])}>"
    if kind == "option":
        return f"Option<{direct_types(shape['value_type'])}>"
    if kind == "vec":
        return f"Vec<{direct_types(shape['element_type'])}>"
    raise ValueError(f"unrecognized Soroban spec type {spec_type!r}")


def normalize_rust_type(source):
    return re.sub(r",(?=[)>])", "", re.sub(r"\s+", "", source))


def split_parameters(params):
    nesting = 0
    start = 0
    for i, char in enumerate(params):
        if char in "<([":
            nesting += 1
        elif char in ">)]":
            nesting -= 1
        elif char == "," and nesting == 0:
            yield params[start:i].strip()
            start = i + 1
    require(nesting == 0, f"unbalanced Rust parameters {params!r}")
    if params[start:].strip():
        yield params[start:].strip()


def rust_functions(source):
    # These modules use column-zero attributes and rustfmt indentation.
    pattern = (r"(^#\[cfg\(any\(test, feature = \"testing\"\)\)\]\n)?"
               r"^#\[contractimpl(?:\(contracttrait\))?\]\nimpl\b[^\n{]*\{(.*?)^\}")
    # Empty trait impls inherit every method and end on the declaration line.
    source = re.sub(r"(^impl\b[^\n{]*\{)\}$", r"\1\n}", source, flags=re.M)
    blocks = re.findall(pattern, source, re.M | re.S)
    require(len(blocks) == len(re.findall(r"^#\[contractimpl(?:\(contracttrait\))?\]$",
                                          source, re.M)) > 0,
            "unrecognized #[contractimpl] block")
    signatures = {}
    for test_only, block in blocks:
        if test_only:
            continue
        methods = re.findall(r"^    (?:pub )?fn (\w+)\s*\(([^{}]*?)\)\s*(?:->\s*([^{}]+?))?\s*\{",
                             block, re.M)
        for name, params, result in methods:
            require(name not in signatures, f"duplicate Rust method {name}")
            inputs = []
            for param in split_parameters(params):
                identifier, separator, kind = param.partition(":")
                require(separator and re.fullmatch(r"\w+", identifier.strip()),
                        f"unrecognized Rust parameter {param!r} in {name}")
                inputs.append([identifier.strip(), normalize_rust_type(kind)])
            require(inputs and inputs[0][1] in ("Env", "&Env"), f"{name} does not start with Env")
            signatures[name] = {"inputs": inputs[1:], "output": normalize_rust_type(result) or "()"}
    return signatures


def spec_entries(path):
    entries = json.loads(command("stellar", "--quiet", "contract", "info", "interface",
                                 "--wasm", path, "--output", "json"))
    functions = {}
    metadata = {}
    for entry in entries:
        [(kind, row)] = entry.items()
        name = row["name"]
        if kind == "function_v0":
            require(name not in functions, f"duplicate spec function {name} in {path}")
            require(len(row["outputs"]) <= 1, f"unexpected multiple spec results in {name}")
            inputs = [[arg["name"], direct_types(arg["type"])] for arg in row["inputs"]]
            outputs = list(map(direct_types, row["outputs"]))
            functions[name] = {"inputs": inputs, "output": outputs[0] if outputs else "()"}
        else:
            key = f"{kind}:{name}"
            require(key not in metadata, f"duplicate spec entry {key} in {path}")
            metadata[key] = sha256(canonical_json(row).encode())
    return functions, metadata


def wasm_exports(path, functions):
    types = {}
    defined = {}
    exported = {}
    section = ""
    export_count = None
    for line in command("wasm-objdump", "-x", path).decode().splitlines():
        header = re.fullmatch(r"(\w+)(?:\[(\d+)\])?:", line)
        if header:
            section, count = header.groups()
            if section == "Export":
                export_count = int(count)
            continue
        if not line.startswith(" - "):
            continue
        if section == "Type":
            index, inputs, output = re.fullmatch(r" - type\[(\d+)\] \((.*)\) -> (.*)", line).groups()
            types[int(index)] = (inputs.split(", ") if inputs else [], output)
        elif section == "Function":
            index, type_index = re.match(r" - func\[(\d+)\] sig=(\d+)(?: |$)", line).groups()
            defined[int(index)] = int(type_index)
        elif section == "Export":
            kind, index, name = re.fullmatch(r' - (\w+)\[(\d+)\](?: <.*>)? -> "(.*)"', line).groups()
            require(name not in exported, f"duplicate Wasm export {name} in {path}")
            exported[name] = {"kind": kind, "index": int(index)}
    require(export_count == len(exported), f"could not read every export in {path}")
    function_exports = {name for name, row in exported.items() if row["kind"] == "func"}
    same_names(function_exports, set(functions), f"{path} Wasm and spec")
    for name in function_exports:
        index = exported[name]["index"]
        require(index in defined, f"{path} exports imported function {name}")
        type_index = defined[index]
        arity = len(functions[name]["inputs"])
        require(types.get(type_index) == (["i64"] * arity, "i64"),
                f"{path} export {name} has invalid Soroban ABI {types.get(type_index)}")
        exported[name]["type_index"] = type_index
    return exported


def same_names(found, expected, label):
    require(found == expected,
            f"{label}: missing {sorted(expected - found)} and unexpected {sorted(found - expected)}")


def compare_signatures(found, expected, label):
    same_names(set(found), set(expected), label)
    for name in sorted(expected):
        require(found[name] == expected[name],
                f"{label}: signature mismatch for {name}: {found[name]} != {expected[name]}")


# These public methods are inherited from the pinned stellar-tokens traits.
# Their signatures are checked against the embedded spec and Wasm ABI.
NFT_INHERITED_EXPORTS = frozenset({
    "approve", "approve_for_all", "balance", "get_approved", "get_owner_token_id",
    "get_token_id", "is_approved_for_all", "name", "owner_of", "symbol", "total_supply",
    "transfer", "transfer_from",
})


def compare_rust(source, functions, contract, label):
    inherited = NFT_INHERITED_EXPORTS if contract == "position_nft" else ()
    for name in inherited:
        require(name in functions, f"{label}: inherited export {name} absent")
    explicit = {name: row for name, row in functions.items() if name not in inherited}
    compare_signatures(rust_functions(source.decode()), explicit, label)


def release_inventory(tag, directory):
    pins = RELEASES[tag]
    source_commit = command("git", "rev-parse", f"{tag}^{{commit}}").decode().strip()
    require(source_commit == pins["source_commit"], f"{tag} resolves to unexpected {source_commit}")
    contracts = {}
    for contract in SOURCE_PATHS:
        if contract not in pins:
            continue
        artifact = directory / f"{contract}.wasm"
        digest = sha256(artifact.read_bytes())
        require(digest == pins[contract], f"{artifact}: SHA-256 mismatch, got {digest}")
        source_path = SOURCE_PATHS[contract]
        source = command("git", "show", f"{source_commit}:{source_path}")
        functions, metadata = spec_entries(artifact)
        count = EXPORT_COUNTS[contract]
        require(len(functions) == count, f"{tag} {contract}: expected {count} function exports")
        compare_rust(source, functions, contract, f"{tag} {contract} Rust and spec")
        contracts[contract] = {
            "artifact_sha256": digest,
            "rust_entrypoint_sha256": sha256(source),
            "functions": functions,
            "wasm_exports": wasm_exports(artifact, functions),
            "metadata": metadata,
        }
    return {"source_commit": source_commit, "contracts": contracts}


def working_inventory(release):
    changed = command("git", "diff", "--name-only", "--no-renames", "-z", BASELINE, "--", ".")
    untracked = command("git", "ls-files", "--others", "--exclude-standard", "-z")
    production_paths = sorted({path for path in (changed + untracked).decode().split("\0")
                               if path and not path.startswith(("tests/", "verification/"))})
    entrypoints = {}
    for contract in release["contracts"]:
        path = SOURCE_PATHS[contract]
        source = (ROOT / path).read_bytes()
        functions = release["contracts"][contract]["functions"]
        compare_rust(source, functions, contract, f"working {contract} Rust and spec")
        entrypoints[contract] = {"path": path, "sha256": sha256(source)}
    return {"abi_reference": BASELINE, "changed_production_paths": production_paths, "entrypoints": entrypoints}


def spec_changes(older, newer):
    return {
        "added": sorted(newer.keys() - older.keys()),
        "removed": sorted(older.keys() - newer.keys()),
        "changed": sorted(key for key in older.keys() & newer.keys() if older[key] != newer[key]),
    }


def evidence_inventory(releases):
    declarations = {
        "source_theorem": r"^theorem\s+{name}(?=\s|[(:])",
        "source_host_bridge": r"^theorem\s+{name}(?=\s|[(:])",
        "linked_model_segment": r"^theorem\s+{name}(?=\s|[(:])",
        "host_theorem": r"^theorem\s+{name}(?=\s|[(:])",
        "fixture_replay": r"^(?:pub(?:\([^)]*\))?\s+)?fn\s+{name}\(",
    }
    evidence = json.loads((HERE / "evidence.json").read_text())
    files = {}
    evidence_ids = set()
    for item in evidence:
        scope = item["scope"]
        require(scope in declarations, f"unknown evidence scope {scope}")
        require(item["id"] not in evidence_ids, f"duplicate evidence ID {item['id']}")
        evidence_ids.add(item["id"])
        for tag in item["release_scope"]:
            for export in item["exports"]:
                contract, name = export.split(".")
                require(name in releases[tag]["contracts"][contract]["functions"],
                        f"evidence {item['id']} references absent {tag} export {export}")
        for reference in item["references"]:
            path = reference["path"]
            if path not in files:
                files[path] = (ROOT / path).read_bytes()
            source = files[path].decode()
            for name in reference["symbols"]:
                pattern = declarations[scope].format(name=re.escape(name))
                require(re.search(pattern, source, re.M), f"missing evidence symbol {path}:{name}")
    return {"items": evidence, "reference_sha256": {path: sha256(data) for path, data in files.items()}}


def report_endpoint_requirements(tag):
    """List release obligations until their reviewed Lean types can be audited."""
    recorded = json.loads((HERE / "inventory.json").read_text())
    targets = [(contract, operation, "") for contract in LEGACY_CONTRACTS for operation in LENDING_OPERATIONS]
    targets.extend([
        ("controller", "liquidate", "Transfer"),
        ("controller", "liquidate", "Credit"),
        ("pool", "withdraw", "liquidation"),
        ("pool", "seize_positions", ""),
        ("pool", "create_strategy", ""),
        ("pool", "net_settle", ""),
        ("pool", "flash_loan", ""),
        ("controller", "multiply", ""),
        ("controller", "swap_debt", ""),
        ("controller", "swap_collateral", ""),
        ("controller", "repay_debt_with_collateral", ""),
        ("controller", "flash_position", ""),
        ("controller", "flash_loan", ""),
        ("controller", "migrate_from_blend", ""),
    ])
    for contract, operation, mode in targets:
        export = f"{contract}.{operation}"
        require(operation in recorded["release_function_signatures"][contract],
                f"unknown release export {export}")
        operation_label = f"{export} [{mode}]" if mode else export
        for outcome in ("success", "rejection"):
            print(f"{tag} {operation_label} {outcome}: whole-endpoint proof required", file=sys.stderr)
    return 3


def check_candidate(directory):
    candidate = release_inventory(BASELINE, directory)
    recorded = json.loads((HERE / "inventory.json").read_text())
    require(recorded["schema_version"] == 2, "unsupported export inventory schema")
    functions = {contract: row.pop("functions") for contract, row in candidate["contracts"].items()}
    require(candidate == recorded["releases"][BASELINE], "candidate artifact inventory drift")
    require(functions == recorded["release_function_signatures"], "candidate function signature drift")
    count = sum(map(len, functions.values()))
    print(f"Checked {count} candidate function exports against exact {BASELINE} artifact hashes.")


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    for tag in RELEASES:
        parser.add_argument(f"--{tag}", metavar="WASM_DIR", type=Path)
    parser.add_argument("--check-candidate", metavar="WASM_DIR", type=Path,
                        help="check the v2.1.0 artifacts without the historical comparison")
    parser.add_argument("--emit", action="store_true", help="print a fresh inventory to stdout")
    parser.add_argument("--endpoint-requirements", choices=(BASELINE,),
                        help="report open whole-endpoint proof obligations for the pinned release")
    args = vars(parser.parse_args())
    if args["check_candidate"] is not None:
        if args["emit"] or args["endpoint_requirements"] or any(args[tag] is not None for tag in RELEASES):
            parser.error("--check-candidate cannot be combined with other checks")
        return check_candidate(args["check_candidate"].resolve())
    if args["endpoint_requirements"]:
        if args["emit"] or any(args[tag] is not None for tag in RELEASES):
            parser.error("--endpoint-requirements cannot be combined with an inventory check")
        sys.exit(report_endpoint_requirements(args["endpoint_requirements"]))
    for tag in RELEASES:
        if args[tag] is None:
            parser.error(f"the following arguments are required: --{tag}")

    releases = {tag: release_inventory(tag, args[tag].resolve()) for tag in RELEASES}
    older = releases["v2.0.0"]["contracts"]
    newer = releases[BASELINE]["contracts"]
    for contract in LEGACY_CONTRACTS:
        compare_signatures(older[contract]["functions"], newer[contract]["functions"],
                           f"{contract} release signatures")
    working = working_inventory(releases[BASELINE])
    evidence = evidence_inventory(releases)
    functions = {contract: row["functions"] for contract, row in newer.items()}
    for release in releases.values():
        for row in release["contracts"].values():
            del row["functions"]
    inventory = {
        "schema_version": 2,
        "release_function_signatures": functions,
        "releases": releases,
        "spec_metadata_changes": {contract: spec_changes(older[contract]["metadata"], newer[contract]["metadata"])
                                  for contract in LEGACY_CONTRACTS},
        "working_source": working,
        "registered_evidence": evidence,
    }
    generated = json.dumps(inventory, sort_keys=True, indent=2, ensure_ascii=False) + "\n"
    if args["emit"]:
        sys.stdout.write(generated)
        return
    recorded = (HERE / "inventory.json").read_text()
    if recorded != generated:
        sys.stderr.writelines(difflib.unified_diff(recorded.splitlines(True), generated.splitlines(True),
                                                  fromfile="inventory.json", tofile="regenerated"))
        raise ValueError("inventory drift; review the changes above")
    counts = ", ".join(f"{contract} {len(functions[contract])}" for contract in SOURCE_PATHS)
    print(f"Checked the {BASELINE} export inventory ({counts}), legacy Controller and Pool, working signatures, "
          f"and {len(evidence['items'])} evidence registrations.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, AttributeError, subprocess.CalledProcessError) as error:
        sys.exit(f"inventory: {error}")
