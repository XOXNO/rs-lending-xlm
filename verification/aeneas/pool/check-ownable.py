#!/usr/bin/env python3
"""Check the extracted owner prelude against the locked protocol dependencies."""

import hashlib
import io
import os
from pathlib import Path
import re
import sys
import tarfile
import tomllib
from urllib.request import urlopen

POOL = Path(__file__).resolve().parent
ROOT = POOL.parents[2]
sys.path.insert(0, str(POOL.parent))
from check_standins import find, members, squash, strip

MACRO_ITEMS = {
    "src/lib.rs": {
        "only_owner": "5f597f8143922b59bc009cb6e95700f768394086d351e258a7fc9a0c9b263bbf",
    },
    "src/helpers.rs": {
        "generate_auth_check": "9654ba0dffd925f76f8dd9d528c33800663d6d70fecc7c51ad540bf2d00014e0",
        "parse_env_arg": "bd8b44d14d9ceee1acdc6ab6af12a761f97af694e8ae847490270ff169743562",
        "check_env_arg": "90526ceb26e7863027419a70b5e4dc51d010a5828e892100fa8b720327e09407",
        "check_is_env": "fdb03672132a81f6735adc73bdb9a3a34104f7d1e51a14f6dd5c2ceded577abe",
    },
}

FINANCIAL_OWNER_EXPORTS = {
    "borrow", "claim_revenue", "create_market", "create_strategy", "flash_loan",
    "net_settle", "recapitalize", "repay", "seize_positions", "supply",
    "update_indexes", "update_params", "withdraw",
}


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def locked_archive(packages, name):
    matches = [item for item in packages if item["name"] == name]
    require(len(matches) == 1, f"expected one locked {name} dependency")
    package = matches[0]
    require(
        package["source"] == "registry+https://github.com/rust-lang/crates.io-index",
        f"unexpected source for {name}",
    )
    versioned = f"{name}-{package['version']}"
    registry = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo")) / "registry/cache"
    cached = next(registry.glob(f"*/{versioned}.crate"), None)
    if cached is None:
        with urlopen(f"https://static.crates.io/crates/{name}/{versioned}.crate", timeout=30) as reply:
            data = reply.read()
    else:
        data = cached.read_bytes()
    require(hashlib.sha256(data).hexdigest() == package["checksum"], f"bad checksum for {versioned}")
    return versioned, tarfile.open(fileobj=io.BytesIO(data), mode="r:gz")


def item(source, selector):
    selected = find(strip(source), selector)
    require(selected is not None, f"expected one Rust item {selector}")
    return selected


def main():
    packages = tomllib.loads((ROOT / "Cargo.lock").read_text())["package"]
    mirror = (POOL / "src/ownable.rs").read_text()
    prefix, owner_archive = locked_archive(packages, "stellar-access")
    with owner_archive:
        source = owner_archive.extractfile(f"{prefix}/src/ownable/storage.rs").read().decode()
        for selector in ("fn get_owner", "fn enforce_owner_auth", "enum OwnableStorageKey"):
            require(squash(item(source, selector)) == squash(item(mirror, selector)),
                    f"Pool extraction differs from {prefix}: {selector}")
        errors = owner_archive.extractfile(f"{prefix}/src/ownable/mod.rs").read().decode()
        production = members(item(errors, "enum OwnableError"))
        copied = members(item(mirror, "enum OwnableError"))
        require(copied == {"OwnerNotSet=2100"} and copied <= production, "Pool owner error code changed")

    prefix, macro_archive = locked_archive(packages, "stellar-macros")
    with macro_archive:
        for path, functions in MACRO_ITEMS.items():
            source = macro_archive.extractfile(f"{prefix}/{path}").read().decode()
            for name, digest in functions.items():
                actual = hashlib.sha256(squash(item(source, f"fn {name}")).encode()).hexdigest()
                require(actual == digest, f"re-review the changed {prefix} macro helper {name}")

    lib = (ROOT / "contracts/pool/src/lib.rs").read_text()
    require("use stellar_macros::only_owner;" in lib, "Pool owner macro import changed")
    guarded = set(re.findall(r"#\[only_owner\]\s*fn\s+(\w+)\s*\(\s*env:\s*Env\b", lib))
    require(FINANCIAL_OWNER_EXPORTS <= guarded, "Pool financial owner macro coverage changed")
    print(f"Checked locked owner source and {len(FINANCIAL_OWNER_EXPORTS)} Pool wrapper bindings.")


if __name__ == "__main__":
    main()
