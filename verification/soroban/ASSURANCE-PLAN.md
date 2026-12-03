# Lending formal verification plan

Prove that every reachable lending transaction enforces its authorization,
custody, accounting, and risk rules. Start with one readable end-to-end Supply
theorem, then reuse its interfaces for the other operations. The release
criterion is checked evidence for the exact deployment and runtime in scope.

This plan continues the [accepted lending security plan](https://chatgpt.com/space/page_339693074c748191b55ad8536223b05e)
and the [proof design brief](https://chatgpt.com/space/page_2f2889de853c81918954291d5fc18ae7).
The first candidate is the Protocol 28 v2.1.0 release, with 128 function exports
across Controller, Pool, Position NFT, and Price Aggregator. The Rust extraction
and linked replays are the baseline. The strict gate's preflight checks the
existing reviewed bindings and the release artifacts. Full branch coverage
remains a release requirement. [Candidate gate](run.sh) · [Evidence inventory](inventory/README.md)

## Proofs required for release

1. **Rust behavior.** Inventory every math-bearing Controller and Pool function,
   including shared helpers that affect lending. Record the qualified Rust
   symbol, callers, input units and ranges, extraction root or dependency,
   independently written specification, checked theorem, and any external
   model it uses. Prove exact results, error or saturation behavior, rounding
   direction and error bounds. Prove admitted-input success and discharge fit
   hypotheses from reachable state where the protocol promises success.
2. **Compiled behavior.** Bind the source result and effects to the precise
   Wasm function and its call sites. Keep accounting and risk specifications
   at the Rust level. The artifact check identifies the deployed build and
   supplies witnesses for typed arguments, results, and Host effects. Resolve
   internal helpers from their callers and validate their ABI and instruction
   shape where possible. A compiler change that alters the shape requires
   fresh artifact evidence. Validate that extraction matches release integer,
   feature, overflow, and debug-assertion semantics on the verified domain.
3. **Linked contracts.** For every reachable public branch, execute the outer
   request and all relevant children under one related ledger. Prove the
   return or first error, token movements, authorization, writes, frame,
   permitted TTL changes, and ordered events. On a failed outer invocation,
   prove rollback even after a successful earlier effect. For caught child
   errors, prove what the parent observes and which effects survive.
4. **Reachable invariants.** Prove initialization and migration establish the
   invariant. Require preservation from every writer, including administrative
   changes, upgrades, and externally callable compatibility paths. Lift
   preservation to arbitrary permitted transaction sequences. Prove a phase
   invariant for pending prefunding, Pool mutations awaiting Controller merge,
   and outstanding flash obligations at nested and callback boundaries.
5. **Production correspondence.** Relate the linked model to native enforcing
   execution at the exact Stellar Core, Soroban Host, Wasm engine, protocol,
   and deployment versions. Cover request decoding, ABI dispatch, guest and
   native child calls, auth trees, footprints, storage and TTL, CPU and memory
   charging, traps, and final state and events. For signed transaction claims,
   include envelope admission, fees, sequence, and nonce effects. Model resource
   premises explicitly and prove the safety and rollback behavior when those
   limits are exceeded. [Stellar versioning](https://github.com/stellar/stellar-core/blob/master/docs/versioning-soroban.md) · [Resource metering](https://developers.stellar.org/docs/learn/fundamentals/fees-resource-limits-metering)

Record the reviewed specification, theorem type, transitive assumptions, artifact
and runtime binding, and enforcing native replay together. Keep unsupported or
unreviewed branches open. Check that the branch partition covers all reachable
requests and that the admitted branch domains have independently validated
witnesses. The Aeneas planning gate currently enforces an open
state for its linked obligations. Give completed proofs a reviewed evidence
path in the release gate. [Source proof inventory](inventory/aeneas-endpoint-plan.json) · [Release gate](inventory/gate.py)

## Accounting and funds safety

- Reconcile exact raw supply and debt shares across Controller accounts, Pool
  totals, revenue shares, and spoke usage. Reconcile actual Pool token holdings
  with all markets sharing that token, named unallocated balances and
  donations, and explicit in-flight obligations. Require zero discrepancy in
  the raw books. Prove that every outgoing transfer has the corresponding
  authorized withdrawal, debt creation, capped seizure, refund, revenue claim,
  or settled flash obligation, including recipient binding and actual delivery.
- Prove that each risk-increasing transition enforces the applicable post-risk,
  entry ceiling, liquidity, utilization, and authorization rules. Specify
  external prices and token and router behavior in the admitted domain. Cover
  rejected, stale or invalid external responses and unauthorized, malformed,
  and unsupported calls. Keep allowed bad debt, socialized loss, interest,
  fees, and price movement explicit in the economic model.
- Define a rational reference and the required direction for each conversion
  and final settlement. Supply mints floor shares, partial withdrawal burns
  ceiling shares, borrow mints ceiling debt, and partial repayment burns floor
  debt. Full-close payouts floor the value and full debt repayment ceils it.
  Prove exact fees and refunds against their own specifications. Prove exact
  inequalities through composed conversions,
  including split and reordered batches, duplicate legs, and repeated
  round trips. Require zero unexplained loss or surplus. Target zero
  unassigned dust and bound unavoidable dust to one **native base unit**
  wherever funds settle. Prove per-leg and transaction-level bounds separately.
  Across sequences, prove rounding cannot create withdrawable value and track
  any accumulated residue by market. Require at most one unallocated rounding
  unit per asset across committed sequences. Paths that exceed this budget
  require reviewed accounting or policy changes before closing the
  requirement. Keep explicit liquidation full-close and
  under-delivery rules distinct from dust. [Rounding policy](../../docs/explanation/decisions.md#adr-0003-indexed-shares-and-directed-rounding) · [Protocol invariant catalogue](../../docs/reference/invariants.md)
- At an unchanged supply index, the extracted Pool summaries reconcile the
  cash/share difference exactly to the sum of per-leg minting remainders.
  The remainder is exactly zero at the initialized RAY index. At a higher
  index, the extracted Supply leg admits the checked one-unit example from
  a synchronized cache at each stage. Its three minting remainders total
  more than one base unit and less than two. A sequence-wide limit therefore
  needs a stronger reachable-state bound or explicit accounting for
  accumulated remainders. The proof still assumes the corresponding market
  snapshots, and linked reachability and settlement remain open.
  [Supply rounding proof](../aeneas/lean/PoolAeneas/Proofs/SupplyRounding.lean)
- Use the existing decimal and index caps to prove the same-index
  supply/full-withdraw and borrow/full-repay loss bounds. Start with the source
  functions, then prove that endpoint admission establishes their range
  hypotheses. Treat low-decimal assets, mixed asset batches, interest between
  operations, liquidation, and strategies as separate proof obligations with
  their actual units and rounding policy. [Existing round-trip proofs](../aeneas/lean/RatesAeneas/Proofs/FloorCeilRoundTrip.lean)

The trace theorem quantifies over all allowed starting states and transaction
sequences, including changing prices, authorization modes, and aborts.
Every committed prefix preserves the books and custody invariant. Every debit
in a successful invocation has an allowed cause and a matched accounting
effect. Every rejected outer invocation preserves guest state and committed
guest events. Establish interim safety across nested calls using the phase
invariant.

## Delivery order

| Milestone | Checked deliverable |
| --- | --- |
| Reproducible baseline | Run isolated Charon extraction and Lean builds. Fix the generated Lean names that collide when Controller and Pool proofs are imported together. Add a combined-import check. Bind proof status to the exact release tuple and refresh stale evidence after successful audits and replays. |
| One linked Supply success | Quantify over an existing authorized owner adding one new collateral market to an indebted account. Link NFT ownership, the Price Aggregator and its provider interface, token balance/transfer/balance, Pool synchronization and accounting, Controller and spoke writes, and the outer commit in one trace. |
| Complete Supply | Add creation, owner/delegate and third-party top-up, duplicate and multi-market batches, supported token and auth modes, and precise rejections. Prove late cap rejection rolls back token, Pool, NFT, position, usage, TTL, and event effects as applicable. |
| Core financial transitions | Prove withdraw/full close, borrow, repay/refund, accrual/revenue, both liquidation modes, loss and bad-debt handling. Establish invariants at every writer and use explicit asset and payment conservation across calls. |
| Composed and administrative transitions | Prove swaps, multiply, collateral-funded repay, same-market settlement, flash operations, and Blend migration. Bind callbacks to reviewed artifacts or interfaces. Verify every remaining configuration, lifecycle, authorization and read branch, including their permitted effects. |
| Native release correspondence | Discharge Protocol 28 host/engine correspondence first for the Supply milestone and extend it by shared components as the remaining operations close. Qualify the actual deployment protocol independently if it differs from the historical release candidate. |

The first theorem starts at the admitted Controller invocation. Given valid
state, authorization, funds, a valid SAC trustline, current prices and the branch's
resource conditions, Supply returns the same account ID. The Controller uses
the measured increase in Pool token balance. After accrual, the Pool increments
cash by that receipt and mints the floor-rounded number of shares. Pool supply,
Controller position, and spoke usage increase by the same minted amount.
Prove the exact child results and writes in execution order, the committed
events and frame, and the invariant on the returned ledger. Keep the branch
specification independent of the executor and derive each handoff from the
previous step of the same trace. [Supply replays](supply/README.md) · [Existing refinement interfaces](refinement/README.md)

## Work ownership on the server

| Owner | First assignment | Handoff |
| --- | --- | --- |
| Integration and release | Maintain the release ledger, theorem contracts, dependency pins, evidence gate, and this plan. Review and integrate checked changes. | Independently audit claims and ownership boundaries. Keep one writer for shared manifests and the release gate. |
| Toolchain and CI | Make Charon and Aeneas extraction reproducible in scratch directories. Prove drift checks fail on changed generated output and succeed on the pinned baseline. | Own extraction roots, shim audits, namespace cleanup, and quick PR and full release checks. |
| Accounting and risk | Close the source rounding bounds and inventory missing math. Specify exact share, cash, custody, and risk relations. | Own extraction-based math specs across Pool and Controller. Give linked proofs typed math results and range lemmas. |
| Linked execution and native host | Reuse Soroban Lean to close one Supply trace and validate the upstream compatibility boundary. | Own deploy/ABI, auth, token and oracle link, write and event frames, and native correspondence. Reassign slots to independent flow families as shared interfaces stabilize. |

Run disjoint work in separate checkouts or with exclusive file ownership.
Keep Cargo outputs isolated by extraction crate and share caches keyed by the
pinned inputs. Limit simultaneous full builds and run focused Lean targets
before integration. Sign off a flow at an immutable checkpoint. Have someone
other than the proof author review its domain, conclusion and imported
assumptions.

## Toolchain, reuse, and tests

Keep Charon, Aeneas, the Lean backend, Lean/Lake and library manifests pinned.
Extract as much real Rust as the toolchain supports. Put proof-friendly pure
kernels on production call paths, record every shim and opaque boundary, and
prove or test its correspondence explicitly. Review the Controller extraction's
`--inline-anon-consts` workaround against the promoted-constant restrictions
of the pinned Charon binary. Keep generated definitions,
reviewed specs, and proofs distinct. Use shared integer and effect lemmas and
Aeneas step specifications for composition. Apply the existing axiom checks
and evaluate independent checked-statement comparison for the flagship
theorems using the pinned Lean tools. [Charon usage](https://github.com/AeneasVerif/charon/blob/main/docs/usage.md) · [Aeneas tutorial](https://github.com/AeneasVerif/aeneas/blob/main/documentation/getting-started.md) · [Lean proof validation](https://lean-lang.org/doc/reference/latest/ValidatingProofs/) · [Lake reference](https://lean-lang.org/doc/reference/latest/Build-Tools-and-Distribution/Lake/)

Give generated discriminant instances crate-qualified names and import
identical Rust library models from one place. Check the combined Controller
and Pool imports in CI before using the two extractions in one endpoint
theorem. Review the development and release configurations for debug-only
guards whose error behavior differs in the deployed Wasm.

From SymCrypt, use independent semantic specs, short reusable proof contracts,
and separately validated foreign models. From Cedar, pair a small formal model
with differential tests against the implementation. For lending, use exact
integer or rational reference tests, native-host versus Lean ledger and event
comparisons, deterministic boundary and late-failure fixtures, stateful
property testing, and mutation checks for wrong rounding or missing effects.
Include minimum amounts, index and decimal limits, cap boundaries, refunds,
repeated operations, and multiple markets backed by the same token. Tighten
stateful tolerances to the measured unit and the proven error budget for
each operation. Run
focused tests in PR CI and require exhaustive reviewed branch coverage for the
release gate. [SymCrypt verification methodology](https://arxiv.org/abs/2609.15648) · [Amazon Cedar](https://www.amazon.science/publications/how-we-built-cedar-a-verification-guided-approach)

Keep lending rules in this repo and reusable VM, Host, SDK, ABI, and native
correspondence in Soroban Lean. Reuse existing upstream modules first. When a
shared upstream change is required, test it in Soroban Lean, commit it and
push it to its `main`, then test lending against that published commit and
pin the exact SHA in the release inputs. Retain evidence for prior pins.
Simplify the lending proof tree by consolidating equivalent statements and
checkers and by using ordinary namespaced Lake targets. Review any removal
against the theorem types, import graph, axiom policy, and replay coverage.
[Upstream proof reference](https://github.com/mihaieremia/soroban-lean/blob/main/docs/proof-reference.md)

Use the extracted Supply accounting theorem as the source-level contract.
Keep receipt measurement, Pool arithmetic, commit, and rollback proofs with
their executing paths. Feed the actual states from the linked trace into the
existing Pool share and cash facts as the trace reaches them. Consolidate
parallel Supply wrappers once their callers use that common trace. Preserve
release-shape checks and native replay fixtures at the proof boundaries they
exercise. For each further flow, start with the public transaction statement
and extract the reachable Rust helpers needed to prove it.
