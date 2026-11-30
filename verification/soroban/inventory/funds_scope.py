#!/usr/bin/env python3
"""Reconcile and report funds obligations using the pinned release inventory."""

import argparse
from collections import defaultdict
from contextlib import redirect_stdout
import json
from pathlib import Path
import sys

from check import BASELINE, HERE, RELEASES, canonical_json, check_candidate, require, sha256
from gate import BRANCH_FILES, FOUNDATION, PROTOCOL, branch_ids, read_json, validate_source


KINDS = {"financial", "dependency", "frame", "release_only"}


def classify(scope, signatures):
    require(scope["schema_version"] == 1 and scope["release"] == BASELINE
            and scope["release_source_commit"] == RELEASES[BASELINE]["source_commit"]
            and scope["foundation_commit"] == FOUNDATION and scope["protocol"] == PROTOCOL,
            "funds scope has stale release or foundation pins")
    require(scope["contracts"].keys() == signatures.keys(), "funds scope must classify every release contract")
    classes = {}
    for contract, groups in scope["contracts"].items():
        for group in groups:
            kind, reason, exports = group["kind"], group["reason"], group["exports"]
            require(kind in KINDS and isinstance(reason, str) and reason.strip() and exports,
                    f"{contract}: missing or invalid scope classification")
            for export in exports:
                key = (contract, export)
                require(export in signatures[contract] and key not in classes,
                        f"{contract}.{export}: unknown or duplicate scope classification")
                classes[key] = (kind, reason)
    expected = {(contract, export) for contract, exports in signatures.items() for export in exports}
    require(classes.keys() == expected, "funds scope omits one or more pinned exports")
    return classes


def validate_dependencies(scope, classes):
    external = scope["external_dependencies"]
    external_names = {f"external.{entry['name']}" for entry in external}
    require(len(external_names) == len(external) and all(entry["obligation"].strip() for entry in external),
            "external dependencies must be unique and state an obligation")
    exports = {".".join(key): kind for key, (kind, _) in classes.items()}
    seen = set()
    for edge in scope["dependency_edges"]:
        caller, callee = edge["caller"], edge["callee"]
        require(exports.get(caller) in {"financial", "dependency", "frame"}
                and (exports.get(callee) in {"financial", "dependency", "frame"} or callee in external_names),
                f"{caller} to {callee}: invalid funds dependency")
        require((caller, callee) not in seen and edge["condition"].strip() and edge["sources"],
                f"{caller} to {callee}: duplicate edge or missing condition and sources")
        for source in edge["sources"]:
            validate_source(source, f"{caller} to {callee}")
        seen.add((caller, callee))


def build_report():
    scope = read_json(HERE / "funds-scope.json")
    signatures = read_json(HERE / "inventory.json")["release_function_signatures"]
    classes = classify(scope, signatures)
    validate_dependencies(scope, classes)
    evidence = read_json(HERE / "endpoint-evidence.json")
    require(evidence["release"] == BASELINE and evidence["source_commit"] == scope["release_source_commit"]
            and evidence["foundation_commit"] == FOUNDATION and evidence["protocol"] == PROTOCOL,
            "funds report has stale branch evidence pins")
    contract_reviews = evidence["reviewed_branch_sha256"]
    export_reviews = evidence.get("reviewed_export_sha256", {})
    require(contract_reviews.keys() <= BRANCH_FILES.keys() and export_reviews.keys() <= BRANCH_FILES.keys(),
            "unknown contract in branch review")

    branches = {}
    for contract, exports in signatures.items():
        branches.update(branch_ids(contract, exports.keys(), contract_reviews.get(contract),
                                   export_reviews.get(contract, {})))
    registered = {}
    for row in evidence["whole_endpoint_evidence"]:
        key = (row["contract"], row["export"], row["branch"])
        require(key in branches and key not in registered, f"{'.'.join(key)}: unknown or duplicate branch evidence")
        require(row["branch_sha256"] == sha256(canonical_json(branches[key]).encode()),
                f"{'.'.join(key)}: stale branch evidence")
        registered[key] = row

    by_export = defaultdict(list)
    for key, branch in branches.items():
        by_export[key[:2]].append(dict(branch, evidence=registered.get(key)))
    report = []
    for (contract, export), (kind, reason) in classes.items():
        reviewed = contract in contract_reviews or export in export_reviews.get(contract, {})
        report.append({"contract": contract, "export": export, "kind": kind, "reason": reason,
                       "branch_inventory_reviewed": reviewed, "branches": by_export[(contract, export)]})
    return {"pins": {key: scope[key] for key in ("baseline_proof_commit", "release", "release_source_commit",
                                                "foundation_commit", "protocol")},
            "external_dependencies": scope["external_dependencies"],
            "dependency_edges": scope["dependency_edges"],
            "dependency_edges_review_complete": scope["dependency_edges_review_complete"], "exports": report}


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("artifacts", type=Path, help="directory of pinned v2.1.0 Wasm files")
    parser.add_argument("--json", action="store_true", help="print per-export branch and evidence details")
    args = parser.parse_args()
    if args.json:
        with redirect_stdout(sys.stderr):
            check_candidate(args.artifacts)
    else:
        check_candidate(args.artifacts)
    report = build_report()
    if args.json:
        print(json.dumps(report, indent=2))
    else:
        for kind in ("financial", "dependency", "frame", "release_only"):
            exports = [row for row in report["exports"] if row["kind"] == kind]
            branches = [branch for row in exports for branch in row["branches"]]
            evidence = sum(branch["evidence"] is not None for branch in branches)
            reviewed = sum(row["branch_inventory_reviewed"] for row in exports)
            print(f"{kind}: {len(exports)} exports, {evidence}/{len(branches)} registered branch proofs, "
                  f"{reviewed} reviewed branch inventories")
        print("This report reconciles scope and registrations. Run the release gate to audit proofs and replays.")


if __name__ == "__main__":
    try:
        main()
    except (OSError, ValueError, KeyError, TypeError, AttributeError) as error:
        sys.exit(f"funds scope: {error}")
