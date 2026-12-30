"""Compare two direct-call vault builds using wasm-tools and the Stellar CLI.

Function numbers depend on module order. Pair exports by name and follow each
direct call in instruction order. Require a one-to-one pairing of all functions.
This check is specific to the current vault's WASM shape, not a general prover.
"""

import argparse
import hashlib
import json
import re
import subprocess
from collections import Counter
from pathlib import Path


def run(*command):
    return subprocess.check_output(command, text=True)


def read_module(path):
    subprocess.run(["wasm-tools", "validate", path], check=True)
    wat = run("wasm-tools", "print", path)
    spec = run("stellar", "contract", "info", "interface", "--wasm", path, "--output", "json")
    entries = Counter(json.dumps(entry, sort_keys=True) for entry in json.loads(spec))
    types, functions, exports, sections = {}, {}, {}, []
    for item in re.split(r"^  (?=\()", wat, flags=re.MULTILINE)[1:]:
        # Only the outer list of ABI entries may be reordered.
        if item.startswith('(@custom "contractspecv0"'):
            continue
        if item.startswith(("(table ", "(elem ", "(start ")):
            raise ValueError("Expected a direct-call module without a start function")
        if item.startswith(("(type ", "(func ", "(import ")):
            index = re.search(r"\(;(\d+);\)", item)
            if not index:
                raise ValueError("Missing definition index")
            body = item.replace(index[0], "", 1)
            if item.startswith("(type "):
                types[index[1]] = body
            else:
                functions[index[1]] = re.sub(
                    r"\(type (\d+)\)", lambda match: types[match[1]], body
                )
        elif export := re.match(r'\(export "([^"]+)" \(func (\d+)\)\)', item):
            exports[export[1]] = export[2]
        else:
            sections.append(item)

    print(path, path.stat().st_size, hashlib.sha256(path.read_bytes()).hexdigest())
    return entries, Counter(types.values()), sections, exports, functions


def compare(before, after):
    abi, types, sections, exports, functions = read_module(before)
    other_abi, other_types, other_sections, other_exports, other_functions = read_module(after)
    if not abi or abi != other_abi or exports.keys() != other_exports.keys():
        raise ValueError("Interface or exported names differ")
    if types != other_types or sections != other_sections:
        raise ValueError("Type signatures, memory, globals, data or metadata differ")

    pairs = {}
    pending = [(index, other_exports[name]) for name, index in exports.items()]
    call = re.compile(r"\bcall (\d+)")
    while pending:
        left, right = pending.pop()
        if left in pairs:
            if pairs[left] != right:
                raise ValueError(f"Inconsistent target for function {left}")
            continue
        pairs[left] = right
        a, b = functions[left], other_functions[right]
        if call.sub("call", a) != call.sub("call", b):
            raise ValueError(f"Different definitions for functions {left} and {right}")
        pending.extend(zip(call.findall(a), call.findall(b), strict=True))

    if not pairs or len(pairs) != len(functions) or len(pairs) != len(other_functions):
        raise ValueError("Unmatched functions")
    if set(pairs.values()) != other_functions.keys():
        raise ValueError("Function mapping is not one-to-one")
    print(f"Matched {len(exports)} exports, {abi.total()} ABI entries and {len(pairs)} functions including imports")


if __name__ == "__main__":
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("before", type=Path)
    parser.add_argument("after", type=Path)
    args = parser.parse_args()
    compare(args.before, args.after)
