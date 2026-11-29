#!/usr/bin/env python3
"""Fail-closed validation for reviewed branch batches without endpoint credit."""

import hashlib
import json
from pathlib import Path
import re
import sys


ROOT = Path(__file__).resolve().parents[3]
REGISTRY = Path(__file__).with_name("branch-batch-evidence.json")
FOUNDATION = "681b149eb63acc88f7688628dc5cf112d15c0900"
ARTIFACTS = {
    "controller.wasm": "53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b",
    "pool.wasm": "808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928",
    "position_nft.wasm": "74ff76ca61f8e62de42fc3fdf5fd68fe969b6974fa362081ae1f4ffef5e2cffb",
    "price_aggregator.wasm": "a250d43bfca2867965910abdb39308a7b16173699edb12e6c9116eddd7c33542",
}
BRANCH_FILES = {
    "controller": ROOT / "verification/soroban/controller-endpoints/branches.json",
    "pool": ROOT / "verification/soroban/pool-endpoints/branches.json",
    "position_nft": ROOT / "verification/soroban/position-nft/branches.json",
    "price_aggregator": ROOT / "verification/soroban/price-aggregator/branches.json",
}
DIGEST = re.compile(r"[0-9a-f]{64}")
COMMIT = re.compile(r"[0-9a-f]{40}")
LEAN_NAME = re.compile(r"[A-Za-z_][A-Za-z0-9_']*(?:\.[A-Za-z_][A-Za-z0-9_']*)+")


def require(condition, message):
    if not condition:
        raise ValueError(message)


def reviewed_file(reference, label):
    require(isinstance(reference, dict) and set(reference) == {"path", "sha256"},
            f"{label}: invalid file reference")
    relative = Path(reference["path"])
    require(not relative.is_absolute() and ".." not in relative.parts,
            f"{label}: invalid path")
    require(DIGEST.fullmatch(reference["sha256"]) is not None,
            f"{label}: invalid digest")
    path = ROOT / relative
    require(path.is_file(), f"{label}: missing file")
    actual = hashlib.sha256(path.read_bytes()).hexdigest()
    require(actual == reference["sha256"], f"{label}: stale reviewed file")
    return path


def endpoint_branches(contract, export):
    require(contract in BRANCH_FILES, f"unknown contract {contract}")
    document = json.loads(BRANCH_FILES[contract].read_text())
    require(export in document["exports"], f"unknown export {contract}.{export}")
    return {branch["id"] for branch in document["exports"][export]}


def main():
    document = json.loads(REGISTRY.read_text())
    require(document["schema_version"] == 1 and document["release"] == "v2.1.0"
            and document["protocol"] == 28
            and document["foundation_commit"] == FOUNDATION,
            "stale registry pins")
    seen = set()
    for entry in document["entries"]:
        entry_id = entry["id"]
        require(entry_id not in seen, f"duplicate entry {entry_id}")
        seen.add(entry_id)
        status = entry["status"]
        require(status in {"reviewed_passing", "reviewed_kernel_artifact_seam"},
                f"{entry_id}: unsupported review status")
        require(COMMIT.fullmatch(entry["source_commit"]) is not None,
                f"{entry_id}: invalid source commit")
        contract = entry["contract"]
        export = entry["export"]
        related = entry["related_endpoint_branches"]
        require(isinstance(related, list) and related and len(related) == len(set(related))
                and set(related) <= endpoint_branches(contract, export),
                f"{entry_id}: stale endpoint branch relation")
        require(entry["whole_endpoint_credit"] is False
                and entry["arithmetic_formula_credit"] is False
                and entry["production_correspondence"] is False,
                f"{entry_id}: narrow registry cannot grant endpoint, formula or production credit")
        require(entry["coverage_boundary"].strip() and entry["excluded"],
                f"{entry_id}: missing boundary or exclusions")

        theorem = entry["theorem"]
        if "source" in theorem:
            sources = [reviewed_file(theorem["source"], f"{entry_id}.theorem")]
        else:
            require(isinstance(theorem.get("sources"), list) and theorem["sources"],
                    f"{entry_id}: missing theorem sources")
            sources = [
                reviewed_file(reference, f"{entry_id}.theorem[{index}]")
                for index, reference in enumerate(theorem["sources"])
            ]
        source_text = "\n".join(source.read_text() for source in sources)
        declarations = theorem["exact_type_declarations"]
        require(declarations and len(declarations) == len(set(declarations)),
                f"{entry_id}: exact theorem type set changed")
        for declaration in declarations:
            require(LEAN_NAME.fullmatch(declaration) is not None
                    and f"theorem {declaration.rsplit('.', 1)[1]}" in source_text,
                    f"{entry_id}: missing exact theorem declaration {declaration}")

        binding = entry["artifact_binding"]
        artifact = binding["artifact"]
        require(artifact in ARTIFACTS and binding["sha256"] == ARTIFACTS[artifact],
                f"{entry_id}: stale artifact binding")
        reviewed_file(binding["checker"], f"{entry_id}.checker")
        reviewed_file(binding["release_manifest"], f"{entry_id}.release_manifest")

        audit = entry["axiom_audit"]
        require(audit["audited_declarations"] >= len(declarations)
                and audit["custom_axioms"] == [],
                f"{entry_id}: incomplete or unsafe axiom audit")
        reviewed_file(audit["transcript"], f"{entry_id}.audit_transcript")

        replay = entry["enforcing_replay"]
        if status == "reviewed_passing":
            require(entry["replay_credit"] is True and isinstance(replay, dict),
                    f"{entry_id}: passing batch requires enforcing replay credit")
            reviewed_file(replay["test"], f"{entry_id}.native_test")
            require(replay["artifact_sha256"] == binding["sha256"]
                    and replay["result"] == "1 passed; 0 failed",
                    f"{entry_id}: stale or failing enforcing replay")
        else:
            require(entry["replay_credit"] is False and replay is None,
                    f"{entry_id}: seam record must not claim replay evidence")

        review = entry["independent_review"]
        require(review["reviewer"] != "" and review["decision"] == "approved",
                f"{entry_id}: independent review missing")
        reviewed_file(review["report"], f"{entry_id}.review_digest")

    passing = sum(entry["status"] == "reviewed_passing" for entry in document["entries"])
    seams = len(seen) - passing
    print(f"{passing} replay-backed branch batches and {seams} kernel/artifact seams; "
          "0 whole-endpoint credits.")
    return 0


if __name__ == "__main__":
    try:
        sys.exit(main())
    except (OSError, ValueError, KeyError, TypeError, json.JSONDecodeError) as error:
        sys.exit(f"branch-batch gate: {error}")
