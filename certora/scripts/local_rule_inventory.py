#!/usr/bin/env python3
"""Inventory every Certora rule without treating an old log as a proof.

Usage: python3 certora/scripts/local_rule_inventory.py [fresh-log-directory]
The optional directory must contain logs from the current artifact build.
"""

from __future__ import annotations

import csv
import json
import re
import sys
from pathlib import Path

from check_orphans import RULE_RE, read_rule_kinds
from focused_wasm import target_for_conf
from write_wasm_manifest import ROOT, artifact_staleness_errors


def rule_sources(layer: str) -> dict[str, Path]:
    result: dict[str, Path] = {}
    for source in sorted((ROOT / "certora" / layer / "spec").glob("*_rules.rs")):
        for rule in RULE_RE.findall(source.read_text()):
            if rule in result:
                raise ValueError(f"duplicate {layer} rule: {rule}")
            result[rule] = source
    return result


def profiles_by_conf() -> dict[str, list[str]]:
    data = json.loads((ROOT / "certora/profiles.json").read_text())["profiles"]
    result: dict[str, list[str]] = {}
    for profile in ("sanity", "fast", "core", "heavy"):
        for entry in data[profile]:
            if "conf" in entry:
                result.setdefault(str(entry["conf"]), []).append(profile)
    return result


def verdict(log: Path, rule: str) -> str:
    if not log.is_file() or not log.stat().st_size:
        return "NOT_RUN_CURRENT"
    body = log.read_text(errors="replace")
    if "Unwinding condition in a loop" in body:
        return "UNWIND"
    if "SANITY_FAILED" in body:
        return "SANITY_FAILED"
    if re.search(rf"^ *Violated: {re.escape(rule)}(?:-Assertions)?$", body, re.M):
        return "VIOLATED"
    if re.search(rf"^ *Verified: {re.escape(rule)}(?:-Assertions)?$", body, re.M):
        return "VERIFIED"
    if "KILLED:" in body:
        return "KILLED"
    if re.search(rf"^ *{re.escape(rule)}(?:-Assertions)?: Solver timed out$", body, re.M):
        return "TIMEOUT"
    if re.search(rf"^ *{re.escape(rule)}(?:-Assertions)?: Solver failed$", body, re.M):
        return "UNKNOWN"
    return "ERROR"


def main() -> None:
    logs = Path(sys.argv[1]).resolve() if len(sys.argv) > 1 else None
    profile_map = profiles_by_conf()
    artifact_current: dict[str, bool] = {}
    fields = [
        "layer", "conf", "profile", "rule", "kind", "source", "artifact",
        "artifact_current", "smt_timeout_s", "global_timeout_s", "loop_iter",
        "rule_sanity", "current_local_verdict",
    ]
    writer = csv.DictWriter(sys.stdout, fieldnames=fields, delimiter="\t", lineterminator="\n")
    writer.writeheader()
    for layer in ("common", "controller", "pool", "price-aggregator"):
        sources = rule_sources(layer)
        kinds = read_rule_kinds(ROOT / "certora" / layer / "spec")
        for conf in sorted((ROOT / "certora" / layer / "confs").glob("*.conf")):
            data = json.loads(conf.read_text())
            rules = data["rule"]
            if isinstance(rules, str):
                rules = [rules]
            rel = conf.relative_to(ROOT).as_posix()
            artifact = target_for_conf(conf, layer).artifact
            if artifact not in artifact_current:
                artifact_current[artifact] = not artifact_staleness_errors(artifact)
            current = artifact_current[artifact]
            for rule in rules:
                log = logs / f"{conf.stem}-{rule}.log" if logs else None
                writer.writerow({
                    "layer": layer,
                    "conf": rel,
                    "profile": ",".join(profile_map.get(rel, [])),
                    "rule": rule,
                    "kind": kinds.get(rule, "MISSING"),
                    "source": sources[rule].relative_to(ROOT).as_posix(),
                    "artifact": artifact,
                    "artifact_current": "yes" if current else "no",
                    "smt_timeout_s": data.get("smt_timeout", ""),
                    "global_timeout_s": data.get("global_timeout", ""),
                    "loop_iter": data.get("loop_iter", ""),
                    "rule_sanity": data.get("rule_sanity", ""),
                    "current_local_verdict": (
                        verdict(log, rule) if log and current else "NOT_RUN_CURRENT"
                    ),
                })


if __name__ == "__main__":
    main()
