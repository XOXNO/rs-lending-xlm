# Lending release verification

The goal is to verify every Controller, Pool, Position NFT, and Price
Aggregator export against its reviewed specification. The proof scope includes
cross-contract calls and token effects. The proofs use the published
[Soroban Lean](https://github.com/mihaieremia/soroban-lean) package for the
linked Wasm, Host, storage, and authorization semantics.

## Run the release checks

From the lending root, run the native and Lean replays for the full endpoint
suite against the same `v2.1.0` artifacts.

```sh
verification/soroban/run.sh --published /path/to/release-wasm v2.1.0
```

Use the [artifact setup](supply/README.md#run-against-v210) to prepare the
release Wasm and mock oracle. This command checks hashes, builds the pinned
Soroban Lean package and test-only strategy router, runs native fixtures,
checks symbolic proof segments, and compares the Lean replays with the
resulting ledgers and events. The router build uses the Stellar CLI.

Run the whole-endpoint gate with the same inputs to audit pinned types,
axioms, and enforcing native replays for registered branches.

```sh
verification/soroban/run.sh --release-gate --published /path/to/release-wasm v2.1.0
```

Exit status 3 means the gate found incomplete branch evidence or review. The
[whole-endpoint inventory](inventory/README.md#whole-endpoint-gate) describes
the evidence requirements and the separate metered production obligation.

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

1. Pin the release artifacts and enumerate all four contracts' exports.
   Record relevant specifications, required callees, and proof obligations
   for each export. Track release Wasm, Rust extraction, linked replays, and
   production correspondence separately.
2. Develop supply, withdraw, borrow, repay, and liquidation in parallel.
   Reuse the linked frame dispatcher, authorization, storage, and call-effect lemmas. For
   each operation, connect the export to the linked child execution,
   accounting, and committed effects. Check exact errors and rollback after
   an earlier transfer or state change.
3. Prove that configuration setters enforce the rate and risk assumptions,
   and that initialization and the covered operations establish and
   preserve the ledger invariants. Extend those proofs through both
   liquidation paths, net settlement, and the remaining exports.
4. Bind the proofs to enforcing Host execution. Address authorization tree
   admission, ledger footprints and TTL, budget exhaustion, and publication
   at the outer transaction boundary.

## Checked today

The [release inventory](inventory/README.md) reconciles all 128 function
exports in the pinned `v2.1.0` Wasm with their embedded Soroban specs. It
records 74 Controller, 25 Pool, 19 Position NFT and 10 Price Aggregator
exports. The historical `v2.0.0` comparison covers the Controller and Pool.
The evidence inventory records the scope of each checked proof and replay.

| Operation | Checked linked Wasm segment |
| --- | --- |
| [Supply](supply/README.md) | Public entry through both U64 account ID encodings, exact malformed caller and spoke-tag rejection with outer rollback, receipt encoding, action-to-entry vector creation, and handoff of the exhausted accumulator to linked Pool dispatch. |
| [Withdraw](withdraw/README.md) | Public entry through consumption of both U64 account ID encodings, request construction through linked Pool return or trap, the mutation-vector length error, and an exact linked Stellar Asset payout from the positive Pool arm. The full-close replay checks the owner payout. |
| [Borrow](borrow/README.md) | Linked Controller caller authorization through entry to its flash-loan check, and Pool owner lookup, presence check, and authorization through the Borrow continuation. Extracted accounting proves the post-borrow utilization bound. |
| [Repay](repay/README.md) | The public Controller export decodes both U64 account ID forms. The reached Pool repay loop enters the shared payout helper and resumes the actual continuation after the exact debit, trustline credit, and transfer event. |
| [Liquidate](liquidation/README.md) | The public export preserves the mode word through account ID decoding. Enforcing native and Lean replays cover underlying transfer, new and existing same-spoke share credit, wrong-spoke rejection, and late payment denial. |

## Liquidation and repayment obligations

The Controller liquidation proof must cover both `SeizeMode` values with
the linked Pool and token calls. `Transfer` pays net underlying collateral
through the Pool liquidation withdrawal and returns zero. `Credit(id)`
moves net supply shares through Pool `seize_positions` and returns the
receiver ID. Prove credit to an authorized existing Normal-mode account
on the same spoke and to a new account created by `Credit(0)`. The two
modes share debt repayment, measured-receipt sizing, price and health
checks, fee bounds, and dust and bad-debt handling. Both need exact
rejection and outer rollback proofs.

Repayment coverage includes a third-party payer, duplicate market
aggregation in a bulk batch, partial repayment, exact payoff, and
overpayment with a refund. Rejection obligations include empty, zero
or negative payments, aggregate overflow, a market without active
debt, and a later leg or refund that fails after the payer has funded
an earlier leg. Preserve the available exits after freeze or delisting.

## Strategies

The [strategy verification plan](strategy/README.md) tracks the Controller
composition of lending operations, external swaps and callbacks, and the
shared Pool funding and settlement entrypoints. Native and Lean `swap_debt`
replays check full and partial repayment from measured swap output and
rollback on zero output and late insufficient collateral. The endpoint
inventory tracks whole-export strategy proofs.

See the [assurance plan addition](ASSURANCE-PLAN.md) for the remaining
release proof, invariant, authorization, and metered Host obligations.
The [Protocol 28 fuel counter proof](production/README.md) checks the
native engine dependency used by this release.

## Configuration and accounting

The [liquidation curve checks](config/LiquidationCurve.lean) cover the decoded
target health factor interval `(1, 10]`, the positive max-bonus health factor
below that target, and the bonus factor interval `[1, 10000]` in basis points.
An invalid decoded parameter reaches `InvalidLiquidationCurve` and leaves the
modeled Host frame unchanged.
The [spoke initialization proof](config/SpokeInit.lean) checks that
`add_spoke` builds a valid default curve and reaches the real setter.
The [Spoke storage proof](config/SpokeStorage.lean) checks the persistent write
of a prepared configuration and proves that it preserves other ordinary
storage slots using Soroban Lean's validated typed storage theorem.
The [map proof](config/SpokeMap.lean) checks the exact configured value
produced from the four typed field words. Connecting the original scratch
values and storage key, TTL extension, and outer commit remains open.

The [spoke asset risk check](config/SpokeAssetRisk.lean) binds the add and edit
exports to their shared upsert routine. Its first numerical guard opens
exactly when LTV is below LLTV and LLTV is at most 100%. The guard starts after
field decoding. A second checked guard rejects a computed bonus-adjusted
threshold above 10,000. The ceiling calculation that feeds the second guard,
fee validation, and successful writes remain open.

The [spoke cap proof](config/SpokeCap.lean) follows a computed scaled total
above its computed cap to the exact supply or borrow error. For the released
Controller's `supply` export, a checked trace to this comparison suffices to
prove that error 311 rolls back the entire ledger transaction. The arithmetic
proofs cover the shared saturating cap conversion. Deriving the comparison
operands and reachability from the entrypoint remains open.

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

The [share reconciliation lemmas](../aeneas/lean/PoolAeneas/Proofs/Reconciliation.lean)
establish the empty-market invariant and preserve it for any batch with the
same exact Controller, Pool, and spoke share deltas. The proofs work for
reordered account rows. Each endpoint still needs to establish its deltas
from the linked ledger execution.

The [Stellar Asset payout proof](SacPayout.lean) follows a resolved native
asset child call from an unsigned direct contract invoker to the exact debit,
credit, and transfer event for an authorized nonissuer trustline. It requires
explicit balance, footprint, TTL, and limit hypotheses. The
[shared Pool payout proof](shared/PoolPayout.lean) carries those hypotheses
through the Wasm argument preparation for repayment refunds and withdrawals.
Deriving them from public repay and withdraw accounting remains open.

Use strict release mode to check readiness against the same candidate.

```sh
verification/soroban/run.sh --release-gate --published /path/to/release-wasm v2.1.0
```

After the baseline checks pass, strict mode runs the
[whole-endpoint gate](inventory/README.md#whole-endpoint-gate). It exits with
status 3 while reviewed branch inventories, proofs or enforcing native
replays remain open. Every export in the four pinned artifacts is in scope,
including deployment constructors. The original 44 Controller and Pool
obligations remain viewable with
`python3 verification/soroban/inventory/check.py --endpoint-requirements v2.1.0`.

The fixtures use Protocol 28 and explicit source-account authorization trees.
For each lending invocation, the native harness records a footprint and
replays it through the enforcing Host under its default CPU and memory
budget. It checks the exact result, events, and full ledger against the SDK
fixture, which supplies the Lean replay snapshots. This is concrete fixture
evidence. A production-verification claim requires a general correspondence
theorem for the enforcing, metered Host. The pinned Soroban Lean Protocol 30
coverage inventory records model proofs for its 201 guest imports and zero
production execution registrations.
