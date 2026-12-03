# Financial source branch verification plan

## Baseline and completion target

The source branch gate uses the `v2.1.0` inventory as a stable list of 497 obligations across 33 endpoints and checks the candidate Rust and Lean inputs. The seed contains 71 successful outcomes and 426 rejections. Keep each release row ID and digest for traceability. If the candidate adds a reachable outcome, record it separately. If the candidate removes or makes an old outcome unreachable, prove that against the candidate entry path and its reachable-state invariant. Report source coverage and pinned release assurance separately.

The December 2, 2026 integration moved checked source-component evidence from 110 to 192 of 497 seed rows. The next wave reused shared Controller admission and position lookup proofs, added a typed Supply success theorem, and extended Pool arithmetic coverage for Borrow, Withdraw, Net Settlement, Flash Loan, Create Strategy and Seize Positions. The live gate is the source of truth for coverage and assignments.

The next parallel batch reused four solvency proofs across six strategy
routes, checked six Pool payout or payout-owner rows, and added four
Controller Claim Revenue rows, including ordered batch receipts. One
generated owner-prelude theorem now covers source error propagation before
operation work for all 13 Pool wrappers. The Soroban Lean theorem derives
the fresh source-account Host denial and relates it to the generated call
under an explicit SDK correspondence hypothesis. Other credential modes
and native correspondence remain separate.

The ordinary Controller Repay success row has checked source evidence for
normalized funding order, debt-only updates and receipt reconciliation.
The translated Pool repayment leg uses the exact overpayment in its
token call to the payer and skips the call at zero. Execution of that
call through the native token contract remains separate.

The shared router input helper proves balance-increase rejection before
subtraction, overspend rejection after representable subtraction and the
exact remainder on success. Its reached source evidence covers four
routes. The liquidation Credit receiver checks reject self-credit before
the account load, then require matching spoke and Normal mode before
entitlement. Both proof batches begin at their reached source boundaries.

A closed row states what the extracted source does for the branch and how the public source operation reaches that branch. Group rows into a small number of case theorems over generated functions. Give each endpoint an outcome theorem with exhaustive cases, the first observable error or the exact successful accounting changes, and explicit assumptions for any SDK and cross-contract effects. Source theorems may compose through typed Soroban Lean interfaces for authorization, reads, token and oracle results, storage, events, and rollback. Record which properties follow from those interfaces and which Host behaviors the interface assumes. This work requires no Wasm byte, Wasm offset, or guest fuel proofs.

The latest Controller batch adds the shared direct hub and recipient guards,
two pause wrappers expanded by the production macro, seven Flash Position
input checks, the bad-debt insolvency gate, the index update dispatch, and
recapitalization receipt accounting. The recapitalization theorem reuses
the Pool shortfall calculation and assumes agreement with the typed Pool
reply for the same market. The Flash Position validators are extracted from
production through a direct include.

The parallel follow-up expands the pinned pause macro on nine more typed
Controller entries and checks their dispatch signatures against production.
Three shared router theorems cover four strategy endpoints. Flash Position
uses the extracted collateral collector and closing guard. Withdraw returns
the ordered Pool payout list and reuses the Pool partial and full withdrawal
proofs when the typed child reply agrees with the accounting result. The
zero-ID Supply path proves the mint recipient, ID widening, and Normal
metadata write under typed SDK effects. Two additional Repay authorization
and rollback proofs run against the pinned Soroban Lean transaction model.
One account dispatcher theorem covers wrong-spoke rejection in Flash
Position, Multiply, and Blend Migration. Flash Position's successful
admission guarantees a positive minimum on the same collateral vector used
after the callback. A successful collection loop therefore makes the final
empty-deposits rejection unreachable in the typed source model.

When a seed row mixes source behavior with a runtime condition, prove the contract consequence at the typed boundary and record the runtime condition as an assumption. If the row describes runtime behavior alone, record the exact remaining obligation and keep it out of the source-theorem total.

## Controller completion evidence

The combined source gate checks 490 of the seed's 497 rows across all
33 financial endpoints, up from 418. It covers all 216 Pool rows and
274 Controller rows. Seven Controller Host and SDK seed rows remain
outside the source count.

The typed Controller execution proofs share the generated account loader and
owner-or-active-delegate decision. Borrow binds the selected recipient to the
Pool request, checks reply lengths, merges debt in request order and checks
solvency before finalization. Liquidate binds admitted Credit or Transfer to
measured repayment, scaled seizures, account writes, events and returned ID.
Clean and forced cleanup share the open-debt check and generated seizure,
usage writeback, event and NFT-removal sequence. The proof groups record their
individual assumptions about SDK and child execution.

The settlement check builds and audits the SDK and Host models against
the pinned Soroban Lean library. The source check also validates the locked
SDK macro, primitive conversions, native authorization decision, Wasmi fuel
and Host rollback and publication order.

| Registered rows | Checked model | Scope |
| --- | --- | --- |
| `repay.source_account_caller_mismatch`, `repay.source_account_missing_grant` | `ControllerRepaySourceAccount` | After successful preparation and native value comparisons, the fresh invocation matches only an exact root grant for the transaction source. Lean derives Auth/InvalidAction and rollback and links the rejection to the extracted Repay prelude. Native enforcing fixtures check both conditions with inline and object-backed IDs. |
| `supply.source_account_caller_authorization`, `supply.source_account_empty_payments` | `ControllerSupplySdk`, `NativeSupplyAuthFuel` | The fresh root authorization decision is shared with Repay. Denial precedes flash and payment checks. After authorization and the inactive flash guard an empty vector produces InvalidPayments and restores grant consumption. |
| `clean_bad_debt.malformed_caller_tag`, `clean_bad_debt.malformed_account_id`, `force_socialize_bad_debt.malformed_account_id` | `ControllerLiquidationHost` | The SDK checks the caller tag before converting the account ID for permissionless cleanup. Both inline and object-backed U64 IDs have checked conversion branches. Wrong tags trap before caller authorization or owner lookup. The typed transaction restores its ledger, expirations and events. |

The Protocol 28 extraction covers both the Wasmi deduction and the lazy
preflight fuel check. `NativeEntryFuelTrace.native_segment_projects`
proves that any supplied segment of those operations produces the same
first failure and reached counter in the extracted code and the Host
model. `native_import_projects` connects the successful segment to
Soroban Lean's metered import dispatcher. `native_import_fuel_cut` proves
that a rejected block skips the import, settles the accepted prefix,
refunds the opening frame memory, and restores the entry state. A
settlement error takes precedence over Budget/ExceededLimit from the VM
trap. A native enforcing test checks two observed cut points before the
first import and before `require_auth`, including the exact diagnostics
and empty ledger change and event outputs.

Closing the seven rows requires a correspondence theorem from the
compiled public entries to the reached operations. The theorem needs to
derive which imports execute, in what order, with which arguments, and
which preflights and deductions occur between them for every admitted
input, including budget-limited prefixes. Charon and Aeneas recover the
Rust source computation. Their extraction does not include the
compiler's instruction selection or Wasmi's cost insertion.

The compiled Controller code-map observer now checks four public export
signatures and opening fuel operations under Protocol 28's calibrated
Wasmi configuration. For the candidate Controller used by the linked
tests, Clean Bad Debt has an opening charge of 314, Force Socialize Bad
Debt 372, Repay 998, and Supply 927. The observer follows Clean and
Force Socialize through their shared checked U64 decoder. Malformed
account tags take charges 314, 85, 9, 5 and 372, 85, 9, 5, 2
respectively before an unreachable trap. It executes every other low-byte
tag at every charge boundary and checks the exact consumed fuel and
absence of an import. Lean's `ControllerCompiledEntry.rejected_prefix_rolls_back`
proves the corresponding Host settlement, exact error precedence, and
state rollback for any initial counter and budget. The observer generates
typed Lean route instances from those charges and checks them in the
integration audit when `LENDING_CONTROLLER_WASM` is set.

These are complete malformed-input prefixes after VM call admission.
The native code-map observer is still a trusted Rust check of the
compiled program. A theorem linking the entire compiled interpreter
execution to the Lean route model for every input is still required to
count the cleanup rows as formally closed. Repay and Supply authorization
and empty-payment rows require their later import paths as well.
The old Supply and Repay specs also refer to the release interpreter's
semantic step count and `.outOfFuel` result. Native Wasmi block costs
and Budget/ExceededLimit do not certify that step partition.

The threshold seed omitted a rule already in the pinned v2.1.0 Rust.
For a full refresh it accepts final health at or above 1.05, or health
that is at least the prior health. The registered candidate theorem proves
that exact rule and when it reads prior health. The native regression
exercises a persisted LTV update at unchanged 0.8 health. The release
description and digest retain the original inventory text for traceability.

## Work queues

Each endpoint has one owner. A shared proof may discharge rows in several queues. Review the public path and premises of existing registrations during integration, especially where a generated call path is absent. Use the source gate's JSON report for current evidence counts and exact row assignments.

| Queue | Controller endpoints | Pool endpoints | Registered | Shared proof work |
| --- | --- | --- | ---: | --- |
| Supply | `supply` | `supply` | 38 | Payment and account admission, market checks, measured receipts, Pool batch and Controller credit |
| Core positions | `borrow`, `repay`, `withdraw` | `borrow`, `repay`, `withdraw` | 110 | Payment aggregation, market loading and sync, share math, liquidity, health and position updates |
| Liquidation and bad debt | `liquidate`, `clean_bad_debt`, `force_socialize_bad_debt` | `seize_positions` | 46 | Measured repayment, partial and full seizure bounds, Credit and Transfer, health before cleanup, loss allocation |
| Flash | `flash_loan`, `flash_position` | `flash_loan` | 61 | Fee and repayment, callback balance deltas, flash lock, receiver checks, final health |
| Composite operations | `multiply`, `repay_debt_with_collateral`, `swap_collateral`, `swap_debt`, `migrate_from_blend` | `net_settle` | 116 | Prove local validation and net settlement first, then compose reviewed primitives with typed external-call results |
| Market and risk configuration | `create_liquidity_pool`, `update_account_threshold`, `update_indexes`, `upgrade_liquidity_pool_params` | `create_market`, `create_strategy`, `update_indexes`, `update_params` | 90 | Reuse market loaders and parameter validation, then prove initialization, threshold changes and accrual before parameter replacement |
| Treasury | `claim_revenue`, `recapitalize` | `claim_revenue`, `recapitalize` | 36 | Reserve and cash limits, measured backing, revenue accounting and authorized settlement |
| **Total** | **20 endpoints** | **13 endpoints** | **497** | |

## Execution order and concurrency

1. **Freeze the worker baseline.** Snapshot the reviewed candidate with its current uncommitted inputs and pin Rust, Charon, Aeneas, Lean and any Soroban Lean interfaces used. Keep the existing checkout intact. Generate the open-row list with the source gate, classify each row as extracted decision, shared contract boundary, or provably unreachable, and assign it to one worker. Use a single owner for Pool extraction, a single owner for Controller extraction, and one integration owner for shared specs, imports and registrations. A proof worker requesting a new extraction root gives its owner the production source path and required callees.
2. **Run an independent first wave.** Start Supply admission and measured receipts, Pool market loading and lifecycle, Pool core settlement, and treasury with their existing imports. Start Controller payment aggregation, account and position admission, liquidation repayment and seizure math, and flash and composite input validation as capacity permits. Route repeated owner failures through a shared authorization interface with explicit assumptions. Determine which arithmetic failures remain reachable after validated inputs and the market invariant, then prove their exact outcome or unreachability. Continue the ready work while extraction owners batch new roots.
3. **Compose the endpoint proofs.** Use Pool and Controller position summaries for liquidation and flash accounting. Prove the applicable measured-repayment backing and post-liquidation health or terminal-state properties for both partial seizure and `seize_all`. Use the reviewed primitive contracts for composite flows and discharge the caller-side preconditions at each step. Local validation and later composition can proceed independently if the interfaces and theorem statements are frozen. Finish with one shared reachable-state argument that establishes invariants at initialization and preserves them across financial transitions. Include the effects of non-financial operations that can change the invariant inputs as explicit dependencies of that argument.
4. **Merge and replay continuously.** Keep worker bundles in isolated checkouts with immutable, version-keyed dependency caches. Use focused `lake build` jobs during proof development. Extraction owners batch changes and publish one generated snapshot per area and revision. The integration owner merges reviewed bundles, regenerates from the pinned Rust with `run.sh`, and runs the full source gate. Give each worker a separate Lean module or a clearly owned section of an existing module. Queue shared changes through their owner. Avoid full extraction per worker.

Keep the number of queued bundles unrestricted and limit simultaneous compiler and solver jobs to measured server capacity. This session supports three workers alongside the coordinator. Rotate them onto ready bundles, or assign independent bundles to additional sessions with pinned inputs and private build outputs. The warm baseline source gate took about 11 seconds. For each wave, capture proof time, time waiting on extraction or interfaces, review time, and cold and warm Lean build time. Forecast by the longest remaining dependency chain and the measured rate of accepted independent bundles. Add workers while merged throughput rises. A growing review or extraction queue calls for more capacity there or smaller batches. The baseline count alone cannot provide a reliable completion date.

Each assignment should include the branch IDs, the common source decision, the generated root and its caller, the proposed proof module, and the dependencies required to start. Workers hand back one focused validation command and a manifest fragment. Use `--manifest` to validate the fragment in isolation. Only the integration owner writes the combined registry. Assign the reviewer separately so they can check vacuity, public reachability, error order, and any conditional SDK contract against source.

| Dependency | Unblocks | Exit condition |
| --- | --- | --- |
| Controller extraction | Supply, core positions and liquidation public paths, then flash and composites | Extract the source call around each financial decision. Keep Host effects behind typed calls and preserve contract error variants at the boundary. Publish generated roots and known opaque callees. |
| Pool extraction | Batch sequencing, market writes, Treasury and flash | Extend the existing accounting roots to the source orchestration. Reuse the market load, checks and mutation results so every batch proves its own stopping point and returned effects. |
| Shared effect contracts | Owner and caller authorization, reads, token receipts, rollback and events | Fix one contract per effect with its exact result type and frame conditions. Each endpoint can then use the same success and failure cases. Record any production Host behavior required by the contract. |
| Reachable market and position invariants | Unreachable branches, division by zero, arithmetic range, and dust | Prove initialization plus preservation, then discharge the proof premises at the call sites. |
| Primitive summaries | Flash position, liquidation and routed strategies | Establish the upstream guarantees each caller relies on. Prove the rest of the caller's guards in parallel before composition. |

Pool Flash admission has a generated `ops::flash::prepare` root. Its storage and TTL calls reuse the existing modeled boundaries. Pool Flash callback and repayment checks still need the source orchestration. The Controller SDK entry calls the extracted typed Supply function. Extraction includes the pause macro, payment aggregation, flash check, third-party position loop, deposit, paired result merge, shared finalizer and return. The Soroban funding witness proves that each observed receipt and decoded old position produce the same entry in the extracted constructor, in batch order. The source merge preserves the paired Pool shares on success. Account and NFT resolution, stateful token transfer, listing and price calls, risk and usage effects, and final writes and event publication still need their per-effect correspondence proofs.

The next three-worker wave is Controller Supply effect composition, Pool wrapper and owner-gate extraction, and reusable arithmetic and invariant proofs for already generated Pool and liquidation decisions. As roots are published, assign the ready caller compositions to independent workers. Hold flash and routed success composition on the corresponding primitive summaries while continuing their input guard and fee work.

The latest proof wave used separate modules and isolated manifests. Three source slices can be prepared in parallel and submitted to the Controller and Pool extraction owners for regeneration.

| Area | Next source slice | Proofs this unlocks |
| --- | --- | --- |
| Controller risk | `require_post_pool_risk_gates` and its whole-unit floor, with typed price and index reads | Order the LTV, health and collateral-floor outcomes for Borrow and the routed callers |
| Controller positions | `process_repay`, `settle_repay`, and the borrow-only account loader, with typed metadata, Position NFT and token calls | Link Repay admission and measured receipts to the existing settlement proofs |
| Pool execution | `ops::flash::apply`, the shared owner prelude and typed token operations | Prove receiver, callback, balance and allowance checks, then compose exact errors and rollback |

## What counts as closed

- **Source binding.** Each proof uses a generated candidate function. The registry identifies the exact reviewed theorem type, Rust source, and audited generated call path from the supported entrypoint or the named boundary. Record hand-written shims and opaque external functions with their reviewed contracts. `#assert_math_calls` checks that the generated call edges exist. The endpoint theorem must also prove the branch conditions under which those calls execute.
- **Branch semantics.** A reviewer checks the path, the earliest failing guard and exact error, or the successful return value and ledger effects at the modeled boundary. Cover precedence when guards overlap. Check that success assumptions are established by the preceding code or the independently proved reachable-state invariant. Close an impossible branch with a checked unreachability proof, and report it distinctly from executable outcomes. Include an admitted witness or an independently justified reachability argument for executable branches so that impossible premises cannot inflate coverage.
- **Accounting.** State the applicable conservation, backing, share and debt reconciliation, index, utilization, health and authorization invariants at the relevant transition boundaries. Check integer overflow domains and source-native units explicitly. Prove rounding direction and a `≤ 1` native-unit dust bound where required, including repeated and composed operations where the bound is claimed. If a valid candidate transition violates an invariant or the dust target, leave the obligation open with the failing property until the implementation or the approved specification is corrected.
- **Proof hygiene.** Require the kernel and axiom audit, generated-file parity, and a reviewed binding for every row. Share lemmas by operation or invariant, reuse current Pool and Controller proofs, and keep row-level wrappers thin when the registry needs separate names. The existing source gate checks declared types, inputs, optional call edges and axioms. Extend the source gate to require the final public-path evidence, exhaustive endpoint cases, distinct boundary and unreachable dispositions, and explicit candidate-only outcomes before issuing a full-coverage report.

```sh
python3 -B verification/soroban/inventory/source_branch_gate.py --show-open
python3 -B verification/soroban/inventory/source_branch_gate.py --json > /tmp/lending-source-branches.json
jq -r '.branches | to_entries[] | select(.value.checked_source_component | not) | .key' /tmp/lending-source-branches.json
cd verification/aeneas/lean
lake build SourceBranches.LiquidationAdmission
cd ..
./run.sh
```

Completion requires disposition of all 497 seed rows, a reviewed inventory of candidate-only outcomes, and a checked summary for each of the 33 financial endpoints. Every summary should state its source and Soroban Lean boundary so coverage is interpretable even where a live Host correspondence proof is outside the source pass.
