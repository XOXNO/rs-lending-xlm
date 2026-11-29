# Lending verification plan addition

This addition continues the [accepted lending security plan](https://chatgpt.com/space/page_339693074c748191b55ad8536223b05e) and its [proof design brief](https://chatgpt.com/space/page_2f2889de853c81918954291d5fc18ae7).
Assume admitted prices are correct. Verify how the contracts consume those
prices, apply risk parameters, and handle rejected price inputs.

## Baseline and release criteria

The Protocol 28 `v2.1.0` candidate has 128 function exports including
constructors across the Controller, Pool, Position NFT, and Price Aggregator.
At `02570140`, 63 proof-segment and fixture records were registered and the
legacy gate had 44 open whole-endpoint obligations. The enforcing replay
suite includes a late `swap_debt` risk rejection with full rollback.
Protocol 30 import coverage in Soroban Lean does not establish metered
correspondence for this Protocol 28 release.

The lending milestone requires a reviewed branch inventory for every export
and a kernel- and axiom-checked theorem and enforcing Host replay for every
required branch. The proof starts at public invocation or deployment and
accounts for exact outcome, authorization, ledger and token effects, and
committed events. Review verifies that branch statements cover reachable
requests, first-error precedence and rollback. Establish the metered
production relation separately before claiming production verification.

Each endpoint check should import its reviewed specification and require the
proof to inhabit that exact type. Bind the proof entry to the export, mode,
outcome, Protocol 28 Wasm hashes, and Soroban Lean revision. Audit the theorem
and its dependencies before accepting the entry. Check that the success
preconditions admit reachable fixture states and that each rejection theorem
states the precedence of earlier guards. A replay or a theorem about an
internal frame earns its own inventory record.

## Work units

| Unit | Work and acceptance check |
| --- | --- |
| 1. Whole exports | Start from the existing Supply prefix and Pool dispatch proofs. For each endpoint, audit the assumptions at each handoff, then discharge them from the preceding trace. Prove at least one success branch and one exact late rejection before extending the statement to all specified branches. Keep every uncovered branch open until its reviewed type and enforcing replay pass the gate. |
| 2. Universal coverage | Define valid starting ledgers and requests. Quantify over positions, token amounts, rounding boundaries, permitted assets, batch ordering, batch duplicates and authorization modes. Pair each branch family with a candidate-Wasm replay. Record which cases follow from a theorem and which are fixture evidence. |
| 3. Production correspondence | Start with one Protocol 28 transaction and the exact native call boundary. Relate module resolution, Host imports, authorization, footprint and TTL, CPU and memory budget, nested traps, and committed output. Track the native-to-model relation separately from interpreter fuel and from Protocol 30 import coverage. Reuse that relation for later endpoints when its premises hold. |
| 4. Reachable invariants | State ledger invariants for cash, indexed debt and supply shares, spoke usage, ownership, and parameters. Establish them at initialization and migrations. Prove preservation by each writer, including configuration changes, reserve and revenue paths, and liquidation. Discharge the admission and arithmetic range assumptions from the ledger relation. |
| 5. Authorization | Cover public caller, owner, active delegate, third-party repay and liquidation, and the Pool's Controller authorization. Bind nested authorization to exact contract, symbol and arguments. Add contract accounts, router and receiver callbacks, reentry prevention, and rollback after a later failure. Existing Credit must retain ownership for the authorized same-spoke account and reject the wrong spoke. |
| 6. Strategy composition | Extend `swap_debt` with late final-risk rejection, then close the proof over Pool funding, measured router effects, repayment and refunds. Reuse the result for `multiply`, `swap_collateral` and collateral-funded repayment, including same-market net settlement. Then verify both flash paths and Blend migration. Identify the router or callback artifact or state the exact behavior required of it. Preserve the withdrawal full-close rule in every applicable path. |

Use the existing four endpoint ownership areas for independent work. Keep
shared interfaces and the candidate gate under one integrator. Local proofs
own lending policy. Soroban Lean owns reusable Host, VM and SDK semantics.

## Execution order

1. Prioritize `supply`, `borrow`, `repay`, `withdraw`, `liquidate`, `swap_debt`,
   `swap_collateral`, `multiply`, `repay_debt_with_collateral`, `migrate_from_blend`,
   `flash_loan`, and `flash_position`. For each flow, compose the Controller
   entry, the Pool and token effects, and the outer transaction. Cover the
   full set of success and rejection branches. Work on getters or admin
   exports during this phase when they discharge a premise of a user flow.
2. Group endpoint proofs by shared code. Prove the public entry, authorization,
   typed storage, result encoding, and rollback rules once for each checked
   Wasm pattern. Each consuming export checks its own bytecode shape and
   discharges the premises for its exact artifact. Reuse the exact Pool
   arithmetic and accounting lemmas across every writer in the same family.
3. Assign independent user flows to separate checkouts and give one
   integrator ownership of shared modules, review digests, and the gate.
   Reuse the checked public argument, executable resolution, and rollback
   proofs across flows. Publish checked units while other proofs continue.
4. Iterate with focused kernel, axiom, artifact, and enforcing replay checks
   on the already built pinned Lean dependency. Run the full gate from an
   immutable Git checkpoint when integrating a group of changes. Count an
   export only after its branch list and full evidence pass.
5. Continue Protocol 28 metered correspondence alongside the endpoint work.
   Bind the native budgets, request decoding, and committed effects to the
   modeled invocation before making a production claim.

The [funds scope](inventory/funds-scope.json) tracks the Controller and Pool
financial transitions and their dependency obligations. The first vertical
slice is Supply, from request and authorization through payment aggregation,
measured token receipt, Pool shares and cash, Controller account and spoke
reconciliation, and outer commit. Its late rejection must establish rollback
after a successful earlier effect. Pool proofs state the raw owner-authorized
ABI and compose with Controller prefunding to establish custody. The custody
relation accounts for all markets that share a token and for unallocated
balances. Position authority follows actual NFT ownership and active delegation.

The candidate gate is rerunnable from [run.sh](run.sh). The evidence inventory
records the claim and boundary of each proof and replay. The
[decision log](assurance-decisions.tsv) records the order and outcomes.

The endpoint-first composition queue is recorded in
[`inventory/aeneas-endpoint-plan.json`](inventory/aeneas-endpoint-plan.json).
Its static gate rejects stale Aeneas theorem files, changed release hashes,
missing prioritized flows, Aeneas-only or offset-only endpoint credit, and any
production claim without separate metered correspondence evidence. The plan
keeps source arithmetic, exact Wasm refinement, linked Host behavior, native
replay, and production correspondence as distinct assurance layers.
