#!/usr/bin/env python3
"""Check the protocol-28 source anchors for the fresh Repay auth decision.

The Lean proof identifies the source-account decision once the Host's
fallible preparation and value comparisons have returned. It does not
extract the SDK compiler or certify guest instruction fuel.
"""

import hashlib
import os
from pathlib import Path
import re
import tarfile
import tomllib


ROOT = Path(__file__).resolve().parents[3]
LOCK = tomllib.loads((ROOT / "Cargo.lock").read_text())
CACHE = Path(os.environ.get("CARGO_HOME", Path.home() / ".cargo")) / "registry" / "cache"

REVIEWED = {
    ("soroban-sdk-macros", "28.0.0"): {
        "src/derive_fn.rs": (
            "UnwrapOptimized>::unwrap_optimized(",
            "try_from_val_for_contract_fn(",
        ),
    },
    ("soroban-sdk", "28.0.0"): {
        "src/address.rs": ("pub fn require_auth(&self) { self.env.require_auth(self); }",),
        "src/vec.rs": ("Ok(VecObject::try_from_val(env, val)?",),
    },
    ("soroban-env-host", "28.0.2"): {
        "src/host.rs": ("Frame::ContractVM { args, .. } => args,", "args.metered_clone(self)"),
        "src/auth.rs": (
            "SorobanCredentials::SourceAccount => ( host.source_account_address()?",
            "Frame::HostFunction(_) => return self.snapshot(host),",
            "if call_stack.len() < 2 { return Ok(false); }",
            "if !host.compare(&tracker.address, &address)?.is_eq() { continue; }",
            "tracker.maybe_authorize_invocation(host, self, function, !has_active_tracker)",
            'ScErrorType::Auth, ScErrorCode::InvalidAction, "Unauthorized function call for address"',
            "!self.root_authorized_invocation.is_exhausted && allow_matching_root",
            ".compare(&self.root_authorized_invocation.function, &function)?",
            "self.compare(&a.contract_address, &b.contract_address)?",
            "self.compare(&a.function_name, &b.function_name)?",
            "self.compare(&a.args, &b.args)",
            "if self.credentials.is_transaction_source_account() { return Ok(()); }",
        ),
        "src/host/frame.rs": (
            "storage: self.try_borrow_storage()?.map.metered_clone(self)?",
            "if res.is_err() { // Pop and rollback on error. self.pop_context(Some(rp))?",
            "self.try_borrow_storage_mut()?.map = rp.storage;",
            "self.try_borrow_events_mut()?.rollback(rp.events)?;",
        ),
        "src/e2e_invoke.rs": (
            "host.set_source_account(source_account)?;",
            "host.set_authorization_entries(auth_entries)?;",
            "ledger_changes: vec![], encoded_contract_events: vec![]",
        ),
    },
}


def compact(text):
    return re.sub(r"\s+", "", text)


def verify():
    for (name, version), sources in REVIEWED.items():
        package, = [pkg for pkg in LOCK["package"] if pkg["name"] == name and pkg["version"] == version]
        archive = next(
            (
                path for path in CACHE.glob(f"*/{name}-{version}.crate")
                if hashlib.sha256(path.read_bytes()).hexdigest() == package["checksum"]
            ),
            None,
        )
        if archive is None:
            raise SystemExit(f"No checksum-matching Cargo archive for {name} {version}; run cargo fetch --locked")
        with tarfile.open(archive, "r:gz") as crate:
            for file, anchors in sources.items():
                member = crate.extractfile(f"{name}-{version}/{file}")
                contents = compact(member.read().decode())
                for anchor in anchors:
                    if compact(anchor) not in contents:
                        raise SystemExit(f"Reviewed source anchor missing in {name} {file}: {anchor}")

    for file, anchor in (
        ("contracts/controller/src/lib.rs", "positions::process_repay(&env, &caller, account_id, &payments);"),
        ("contracts/controller/src/positions/debt.rs",
         "validation::require_authorized_caller(env, caller); let aggregated ="),
        ("contracts/controller/src/risk/validation/entry_auth.rs",
         "caller.require_auth(); require_not_flash_loaning(env);"),
    ):
        if compact(anchor) not in compact((ROOT / file).read_text()):
            raise SystemExit(f"Reviewed Controller entry anchor missing in {file}: {anchor}")
    print("Reviewed SDK, Protocol 28 source-account dispatch and rollback anchors match Cargo.lock")


if __name__ == "__main__":
    verify()
