# Controller and Pool verification

The goal is to prove every Controller and Pool export against its reviewed
specification, including calls between the contracts and calls to tokens.
The proofs use the published
[Soroban Lean](https://github.com/mihaieremia/soroban-lean) package for the
linked Wasm, Host, storage, and authorization semantics.

## Run the release checks

From the lending root, run the native and Lean replays for all four
operations against the same `v2.1.0` artifacts.

```sh
verification/soroban/run.sh --published /path/to/release-wasm v2.1.0
```

Use the [artifact setup](supply/README.md#run-against-v210) to prepare the
release Wasm and mock oracle. This command checks hashes, builds the pinned
Soroban Lean package, runs native fixtures, checks symbolic proof segments,
and compares the Lean replays with the resulting ledgers and events.

## What counts as an end-to-end proof

An end-to-end theorem starts at the exported function of a hash-pinned Wasm
artifact. It quantifies over admitted input values and reachable starting
states. The specification covers authorization and ownership, assertion
failures, accounting, token transfers, and the committed return value,
ledger changes, and events. A rejection theorem identifies its error and
which effects the transaction rolls back.

For cross-contract calls, the proof follows the encoded request into the
callee at its pinned artifact or native handler. It carries the result and
effects back to the calling frame. For a claim about production, a checked
correspondence must relate the modeled execution to the enforcing, metered
Host under the specified protocol.

The pinned Soroban Lean theorem `LinkedLedger.runExport_terminates` connects a
complete linked VM trace to the exported return and outer transaction. It
commits the decoded return, events and ledger on success and keeps the initial
ledger on failure. The runner audits this shared theorem before the replays.

## Work order

1. Pin release artifacts and enumerate the Controller and Pool exports.
   Record relevant specifications, required callees, and proof obligations
   for each export. Track release Wasm, Rust extraction, linked replays, and
   production correspondence separately.
2. Develop supply, withdraw, borrow, and repay in parallel. Reuse the linked
   frame dispatcher, authorization, storage, and call-effect lemmas. For
   each operation, connect the export to the linked child execution,
   accounting, and committed effects. Check exact errors and rollback after
   an earlier transfer or state change.
3. Prove that configuration setters enforce the rate and risk assumptions,
   and that initialization and the covered operations establish and
   preserve the ledger invariants. Extend those proofs through net
   settlement, liquidation, and the remaining exports.
4. Bind the proofs to enforcing Host execution. Address authorization tree
   admission, ledger footprints and TTL, budget exhaustion, and publication
   at the outer transaction boundary.

## Checked today

The [release inventory](inventory/README.md) reconciles 74 Controller and 25
Pool function exports with the embedded Soroban specs and the tagged Rust
signatures in both `v2.0.0` and `v2.1.0`. It records which properties have
proof or replay evidence and the boundary of each claim.

| Operation | Checked linked Wasm segment |
| --- | --- |
| [Supply](supply/README.md) | Controller receipt encoding, a continuous action-to-entry vector trace, and linked Pool dispatch. |
| [Withdraw](withdraw/README.md) | Controller request construction through linked Pool return or trap. The full-close replay checks the owner payout and committed effects. |
| [Borrow](borrow/README.md) | Controller caller authorization and Pool owner lookup, presence check, and authorization through the Borrow continuation. |
| [Repay](repay/README.md) | Pool signed refund amount, scratch copy, vector construction, token dispatch, Void assertion, and return or trap. The Controller and Pool share the signed amount encoder proof. |

The [liquidation curve checks](config/LiquidationCurve.lean) cover the decoded
target health factor interval `(1, 10]`, the positive max-bonus health factor
below that target, and the bonus factor interval `[1, 10000]` in basis points.
An invalid decoded parameter reaches `InvalidLiquidationCurve` and leaves the
modeled Host frame unchanged.

The [spoke asset risk check](config/SpokeAssetRisk.lean) binds the add and edit
exports to their shared upsert routine. Its first numerical guard opens
exactly when LTV is below LLTV and LLTV is at most 100%. The guard starts after
field decoding. A second checked guard rejects a computed bonus-adjusted
threshold above 10,000. The ceiling calculation that feeds the second guard,
fee validation, and successful writes remain open.

The [Aeneas proofs](../aeneas/README.md) cover specified arithmetic and accounting
functions. The [host arithmetic bridge](../aeneas/integration/README.md)
relates the extracted Pool's checked addition, subtraction, multiplication,
division, and Euclidean remainder to Soroban Lean. The extracted
[steepness kernel](../aeneas/lean/PoolAeneas/Proofs/RatesAdmission.lean) proves
that saturating floor division preserves the exact slope comparison at a kink.
The [Pool Wasm check](config/PoolRateSlope.lean) identifies both kink call
sites and proves the comparator's exact signed result from the quotient limbs.
Connecting those limbs to the extracted kernel and proving the write remain
open.

The runner checks the current evidence. The release gate requires both passing
native replays on the candidate Wasm and complete linked success and rejection
theorems from the exported entrypoints. The latter obligations are open for all
four operations.

The native fixtures use Protocol 28, explicit source-account authorization
trees, test storage, and unlimited metering. Metered production Host
correspondence remains a separate requirement for a production-verification
claim. The pinned Soroban Lean Protocol 30 coverage inventory records model
proofs for its 201 guest imports and zero production execution registrations.
