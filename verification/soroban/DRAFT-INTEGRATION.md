# Static draft integration

The draft proof tree must pass its static module-graph gate before the first
Lean or Lake run:

```sh
python3 -B verification/soroban/tools/check_lean_module_graph.py
```

This command only reads Lean source and Git's tracked-file inventory. It does
not invoke Lean, Lake, Elan, Cargo, an artifact probe, or a native replay. It
prunes `.lake`, `.git`, build, cache, target, and vendor directories at every
depth so materialized dependency sources cannot enter the local proof graph. It
fails closed on:

- unresolved local imports;
- duplicate basenames, because the current proof workspace is flat;
- local import cycles.

At the draft freeze, capture the complete review inventory with:

```sh
python3 -B verification/soroban/tools/check_lean_module_graph.py --json
```

The `modules` list is the authoritative copy inventory. The
`dependency_layers` list is the dependency-first parallel schedule, and the
`untracked_modules` list isolates modules added by the current draft wave.

After the graph is clean, these two static emitters provide patch-ready inputs
for the existing `verification/soroban/run.sh` proof workspace:

```sh
python3 -B verification/soroban/tools/check_lean_module_graph.py --draft-all --emit-copy-list
python3 -B verification/soroban/tools/check_lean_module_graph.py --draft-all --emit-lake-roots
```

The default graph inventory covers every tracked Lean module, including the
separately built `refinement/` package. The `--draft-all` selection is the
reviewed flat-workspace inventory after its exact exclusions: 194
copied source modules and 195 Lake roots once the generated `LendingRelease`
root is included. The copy list replaces the manually maintained `cp` groups.
In `--draft-all` mode the emitted Lake roots replace the `LendingDraftAll` placeholder in the
temporary Lakefile, allowing Lake to schedule every independent module in
parallel. A single aggregator import is insufficient because Lake schedules
library roots, not arbitrary source imports. `LendingRelease.lean` remains a
generated release-bound module and must still be produced by the existing
fail-closed inventory preflight before the proof build. No evidence entry or
endpoint gate may be opened merely because this static check passes.

The draft runner stages exactly this pruned inventory with `--copy-to`; it does
not use an independent `find` traversal that could drift from the graph gate.
The namespaced `refinement/` package is deliberately not flattened into that
workspace. Its exact 19-file exclusion inventory is embedded in the graph
checker, which fails if a refinement file is added, removed, or renamed without
review. After the flat build passes, `--draft-all` runs
`refinement/run.sh` against the same pinned Soroban Lean checkout. That runner
builds the refinement library and positive contracts and requires every
negative control to fail for its reviewed reason.

The linked Supply candidate module uses the newer Soroban Lean child-call
theorem. The supply runner checks it with `--foundation-rev`. The historical
draft build excludes that candidate file at its older foundation pin.

`BorrowMatcherCheck.lean` and `RepaySacBalanceProbe.lean` remain ordinary
draft roots. The draft build supplies both with the exact staged Controller
artifact, so their compile-time checks cannot be skipped merely because they
need an artifact environment variable.

## Frozen build-first orchestration

- The global `LendingDraftAll` run plus its mandatory dedicated refinement
  package run form the integrated draft build. Endpoint
  owners fix their assigned compiler failure; blocker owners resolve shared
  imports or runner failures; a different owner performs semantic review.
- Do not start new broad drafts. Route one authoritative global-build failure
  at a time, then rerun the same global target.
- Register a passing branch batch immediately only after its exact theorem
  type, pinned artifact checker, kernel and axiom audit, enforcing same-hash
  replay, and independent review digest all pass. Batch registration grants no
  whole-endpoint credit and does not modify the release gate.
- Authoritative global build `99008` finished with the earlier
  `PoolFlashMinimum` and `SupplyFlashRead` failures cleared. Its remaining
  local-only failure was `SupplyWrongPaymentArity.lean`, together with its
  untracked payment-decoder support modules. These uncompiled modules
  are not tracked or staged by the published runner and earn no evidence
  credit; integrate them only after the compiler errors are fixed and their
  exact theorem and replay gates pass.
- The independently reviewed `PoolFlashMinimum` registration remains limited
  to its narrow minimum-fee handoff. All wider Pool flash arithmetic, rollback,
  callback, repayment, accounting, authorization, and endpoint obligations
  remain open.
- Authoritative build `52959` compiled every selected proof root and reached
  `[433/435]`; its sole failure was the old single-root aggregator not causing
  Lake to schedule `BorrowAuthorization`. The runner now stages every reviewed
  flat-workspace module as an actual `LendingDraftAll` library root. This wiring
  fix awaits the next sole authoritative rerun.
- `BorrowPublicRecipient` remains unregistered: its pinned Controller checker
  rejects both decoder and pipeline shapes because the shared prefix matcher
  does not yet recognize the nested `ite`/`ret` body. Its native replay also
  lacks the malformed-recipient/status-two rejection. The Withdraw owner owns
  that matcher fix; no evidence credit is permitted before a new review.
