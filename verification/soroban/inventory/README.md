# Release Wasm export inventory

The checker reconciles the pinned Wasm export tables with their embedded
Soroban contract specs. It also checks explicit entrypoint signatures against
the tagged Rust source and the working tree.

## Check the inventory

Install Python 3.11 or later, the Stellar CLI, and WABT. Fetch both Git tags. Put the
four pinned artifacts for `v2.1.0` in one directory and the historic
`controller.wasm` and `pool.wasm` artifacts for `v2.0.0` in another.
Run the checker from the lending repository.

```sh
python3 verification/soroban/inventory/check.py \
  --v2.0.0 /path/to/v2.0.0 \
  --v2.1.0 /path/to/v2.1.0
```

`v2.1.0` has 128 function exports including constructors. The Controller
has 74, Pool has 25, Position NFT has 19, and Price Aggregator has 10.
The historical `v2.0.0` comparison covers the Controller and Pool.
Their function signatures match in both releases. The Controller spec gains
`UpdatePositionManagerEvent` in `v2.1.0`. The Pool spec has identical entries.

`inventory.json` records the release source and artifact pins, function and
type indices, and non-function spec entry hashes. Each spec function must map
to a defined Wasm function with one `i64` per argument and one `i64` result.
For the Position NFT's 13 inherited trait methods, the checker reconciles
the names and signatures between the embedded contract spec and the Wasm ABI.
It reads the six explicit methods from the tagged Rust contract.

Check the current release on its own with this command.

```sh
python3 verification/soroban/inventory/check.py --check-candidate /path/to/v2.1.0
```

`working_source` records the current Rust entrypoint file hashes and paths
that differ from the `v2.1.0` checkout outside `tests/` and `verification/`.
It tracks source parity. The Wasm checks use the supplied release files.

Pass `--emit` to print a candidate inventory to stdout. Review the output
against `inventory.json` before replacing it.

## Read the evidence

`evidence.json` registers selected lending proof and replay evidence. Each entry names the
property, relevant exports, exact declarations, and proof or replay boundary.
The checker confirms that registered exports and declarations exist. It also
checks the hashes of files that contain referenced declarations.

Run the [linked proof and replay checks](../README.md#run-the-release-checks)
for all four lending operations and the [Aeneas proof
build](../../aeneas/README.md) for the extracted contracts and arithmetic.
Each operation guide lists its remaining export-to-commit obligations.


## Funds scope

The [funds scope](funds-scope.json) records 33 financial endpoints across the
Controller and Pool. `create_liquidity_pool` establishes market accounting,
and `upgrade_liquidity_pool_params` accrues current claims before replacing
the rate model. Both belong in the financial scope. The inventory also lists
authority, lifecycle, configuration, and input dependencies, and identifies
view exports that need a storage or TTL frame proof.

```sh
python3 verification/soroban/inventory/funds_scope.py /path/to/v2.1.0
```

Add `--json` for each export, recorded branch and linked evidence entry.
The reporter checks scope against all pinned Wasm exports and reconciles the
branch inventory and evidence registrations. The release gate audits the
theorem types, axioms and enforcing replays. Full funds assurance also requires
branch exhaustiveness, checked invariant preservation, reviewed external
boundaries, and metered Protocol 28 correspondence.

At proof commit `9524b980`, the financial scope had five audited branch
theorems out of 494 recorded branches. Complete endpoint and production
correspondence proofs remain open. The wider gate still covers all 128 exports.

## Whole-endpoint gate

`run.sh --release-gate` runs the existing linked checks and replays before
auditing whole-endpoint evidence. The gate regenerates the export inventory
from the hash-checked release Wasm and requires reviewed branch coverage for
every export. Exit status 3 means coverage is incomplete. Invalid or stale
evidence fails the gate.

`endpoint-evidence.json` pins the release and foundation. A contract enters
`reviewed_branch_sha256` only after its branch file has been reviewed against
the release. Review includes transitive guards, exact first-error precedence,
authorization modes, and which constructor paths run at deployment. A branch
file can record source-level work in progress before this review is complete.
Reviewers can also record an individual export in
`reviewed_export_sha256[contract][export]` using the SHA-256 of its canonical
branch list. The gate counts that export as complete once all of its
branches have audited evidence. A contract-wide digest covers every export
in its branch file. The gate checks cited source paths and line bounds in
the tagged release
tree. For registry dependencies it checks the cached `.crate` archive
against the checksum in the tagged `Cargo.lock` before checking its source
references. The locked native build populates the Cargo cache. The summary
reports outstanding branch proofs and exports awaiting inventory review.

For every branch, register its contract, export, branch ID, and canonical
branch SHA-256 with the reviewed Lean specification, theorem, and enforcing
native replay. The branch digest binds the evidence to the reviewed outcome. Both Lean
references carry a repository-relative path, SHA-256 and declaration name.
The replay reference carries its runner path and SHA-256 and the paths and
hashes of its Rust tests. The runner receives the release Wasm directory
as its first argument and must fail if any required fixture is skipped or
differs from its expected result, state, authorization or events. List shared
proof and replay inputs with their paths and SHA-256 in the evidence entry's
`inputs` array. Declare additional Lean modules with their paths and SHA-256 in
`lean_support` in import order. If the theorem assumes a bytecode shape
predicate or other executable artifact check, record the reviewed Lean
checker and its hash in `artifact_check`. The gate runs it against the
contract's release Wasm before replay. A reviewed branch can pass before review of its contract's
complete inventory. The outstanding export review still blocks the release.

The gate compiles the registered Lean sources from scratch in the pinned
workspace. The reviewed specification is a closed proposition definition in
its own module. Its body applies `LinkedArtifact.Satisfies` or
`LendingVerification.ForExactRegistry` to
`[LendingRelease.controller, LendingRelease.pool, LendingRelease.positionNft,
LendingRelease.priceAggregator]` at protocol 28. The gate generates those
constants from the release bytes and checks their values against the files
used for replay and decodes and validates the four artifacts as a registry.
`ForExactRegistry` quantifies over every validated registry with those exact
ordered bytes. The gate matches the theorem's full type against the reviewed
statement, checks its kernel declaration and allowed axioms, and runs the
registered native replays. Reviewers must check that the registry property
states the public invocation, the exact outcome and state
transition, all authorization assumptions, and the bounds of external calls.
Source segments and fixture-only evidence remain in `evidence.json`.

Production correspondence requires its own metered Host theorem and
verification. Passing the whole-endpoint gate alone establishes claims about
the linked model and the named native fixtures.

## Reviewed branch batches

`branch-batch-evidence.json` records independently reviewed internal batches
that passed their exact theorem-type build, pinned artifact checker, kernel and
axiom audit, and same-hash enforcing replay. Run:

```sh
python3 -B verification/soroban/inventory/branch_batch_gate.py
```

This registry is deliberately separate from `endpoint-evidence.json`. Every
entry must keep `whole_endpoint_credit` false and state its open composition
boundary. Passing this check never completes an endpoint branch or export and
never weakens `run.sh --release-gate`.

## Aeneas-first endpoint plan

`aeneas-endpoint-plan.json` inventories the reusable Aeneas source theorems
for the twelve prioritized user flows. It records each theorem file at an
exact hash, the opaque effects that remain outside the source model, the
required Soroban Lean composition obligations, the pinned artifact exports,
and the target final linked theorem.

Run its fail-closed gate and negative controls with:

```sh
python3 -B verification/soroban/inventory/aeneas_endpoint_gate.py
python3 -B verification/soroban/inventory/test_aeneas_endpoint_gate.py
```

This version of the planning gate unconditionally gives zero endpoint and
production credit. It rejects evidence fields as well as Aeneas-only
arithmetic, Wasm-offset seams, and fixtures. Completed branch inventories,
linked theorem types, kernel audits and same-hash replays must move through
the separate enforcing endpoint gate (or an explicitly reviewed schema
version), while metered production correspondence remains a separate claim.
