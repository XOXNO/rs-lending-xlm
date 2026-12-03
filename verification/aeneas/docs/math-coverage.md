# Controller and Pool math coverage

This inventory follows the Rust call paths for public Supply, Withdraw, Borrow,
Repay, Liquidation, bad-debt handling and strategies. It records the extracted
statements and the work needed to compose them. The
[endpoint planning registry](../../soroban/inventory/aeneas-endpoint-plan.json)
tracks release endpoint credit independently.

The [binding audit](../tools/MathBindings.lean) checks the imported Lean
environment. Each named theorem must directly reference the corresponding
generated function in its type. It also checks the listed references in the
elaborated bodies of generated functions, including calls to modeled host
operations. A successful-return hypothesis stays a hypothesis. Read each
theorem for its domain, failure behavior and postcondition.

The current audit checks 96 bindings between 88 distinct theorem statements and
72 distinct generated functions. It checks a further 81 direct references in
generated bodies, including explicitly marked external models. Composed
theorems can name multiple generated functions. These counts describe the
listed source evidence. Endpoint and production correspondence remain in the
release registries.

## Controller

| Production math and flow | Current source evidence | Open connection |
| --- | --- | --- |
| [`payments::aggregate_positive_payments`, `aggregate_payment_amount`](../../../contracts/controller/src/payments.rs), used by all four flows. Positive amounts are added by hub-asset key in first-seen order. | `check_standins.py` compares both copied Rust functions verbatim. Charon reaches them through liquidation. `SupplyPayments.aggregate_batch_matches` and `successful_batch_exact` constrain the generated execution, and `valid_batch_succeeds` supplies an admitted input domain. | Establish Soroban collection and validation behavior and connect each public call to the resulting ordered batch. The source shim assigns different abstract error classes from those in the compiled contracts. |
| [`risk::validation::validate_bulk_position_limits` and `require_whole_unit_isolation`](../../../contracts/controller/src/risk/validation.rs), via [`validate_position_entry_gates`](../../../contracts/controller/src/positions/mod.rs). Supply checks both, Borrow checks the position limit. | Neither counting path is extracted. | Prove new-key counting, already-held key behavior, overflow and decimals decisions. Preserve the error order in the actual entry path. |
| [`common::token::transfer_amount_measured`](../../../common/src/token.rs), called by [`process_deposit`](../../../contracts/controller/src/positions/supply.rs) and [`settle_repay`](../../../contracts/controller/src/positions/debt.rs). | The liquidation model supplies an opaque `transferReceived` value. The Controller Supply Host bridge now uses the extracted production checked subtraction with Soroban Lean’s Stellar Asset Contract calls and proves the corresponding Pool cash delta. | Derive the admitted deposit list and linked calls from the public Controller execution, including custom-token and Repay correspondence. [Controller Supply Host bridge](../integration/README.md#controller-supply) |
| [`apply_leg_usage`](../../../contracts/controller/src/positions/mod.rs), [`Context::apply_spoke_entry` and `apply_spoke_exit`](../../../contracts/controller/src/context.rs), and [`SpokeUsageContext::{apply_entry,apply_exit}`](../../../contracts/controller/src/spoke_usage.rs). Supply and Borrow increase usage. Withdraw and Repay decrease it. | `SpokeUsage.enforce_spoke_cap_admitted` specifies the selected-side sum, rational cap comparison, and overflow against admitted inputs. `SpokeUsage.exit_usage_row_spec` proves that a nonnegative debit subtracts exactly from the selected side, preserves the other side, and rejects an insufficient counter. | Supply binds the checked delta to the Pool mutation, returned index and decimals. Credit liquidation replays the ordered debt debits and positive fee debits, skipping zero debits and missing rows. Both writeback models use the same persistent row and TTL semantics. Production per-leg exit error order and metering remain open. |
| [`risk::totals::{calculate_account_risk_totals,calculate_ltv_collateral_wad,sum_debt_usd}`](../../../contracts/controller/src/risk/totals.rs). Borrow and Withdraw call the totals after a Pool leg. | `gen_totals.py --check` validates the copied module with the documented higher-ranked function-pointer specialization. `calculate_account_risk_totals_spec`, `calculate_account_risk_totals_conservative`, `calculate_ltv_collateral_wad_spec` and `sum_debt_usd_spec` bind the generated definitions. Hypotheses include served price/index inputs and valid valuation domains. | Link the actual market and price reads to those inputs. |
| [`enforce_post_pool_solvency`](../../../contracts/controller/src/positions/mod.rs), [`restamp_listed_supply_ltv` and `refresh_supply_risk_params`](../../../contracts/controller/src/risk/params.rs), and [`require_post_pool_risk_gates` and `require_whole_unit_collateral_floor`](../../../contracts/controller/src/risk/validation.rs). | The totals proof establishes arithmetic for the value consumed by the gate. These restamp, minimum-collateral, whole-unit floor and decision wrappers have no direct generated binding in this pass. | Prove the exact gate from real prices, thresholds and position rows, including debt-free bypass, branch order and rollback after late rejection. |

The Supply-only price path calls `fetch_prices` for a new leg on an indebted
account before sending entries to Pool. The Withdraw and Borrow paths check
solvency after receiving Pool results. Repay reads the stored debt position,
funds the leg with its measured receipt, and passes the payer to Pool for any
overpayment refund. Controller merges the returned debt mutation.
The outer [Controller entrypoints](../../../contracts/controller/src/lib.rs)
and these orchestration functions remain separate from the extracted math.

## Pool

The [Pool extraction roots](../pool/Cargo.toml) reach the real operation
bodies by [path inclusion](../pool/src/lib.rs). Every core leg calls
`ops::load_leg`, checks non-negative inputs and synchronizes the cache.
`synced_market_spec`, `global_sync_spec` and `accrue_chunk_spec` bind this
shared math to the generated cache and accrual bodies in their stated
domains. Time and storage are modeled inputs. In particular
`Cache::commit` computes the returned snapshot and calls the modeled
`storage.write_state`, which returns unit without persisting a ledger.
Supply now reaches the production batch driver after SDK decoding and owner
authorization. The batch proof composes the existing accounting summary for
each leg, checks mutation and snapshot order, and proves repeat rejection
even after a successful prefix. It exposes the raw storage and batch event
arguments and gives their atomic accounting projection. SDK persistence,
event encoding and publication, TTL, and accrual diagnostics still need
Host correspondence.
[Pool batch proof](../lean/PoolAeneas/Proofs/SupplyBatch.lean) ·
[Pool batch driver](../../../contracts/pool/src/ops/mod.rs) ·
[Pool external model](../lean/PoolAeneas/FunsExternal.lean)

| Production leg | Bound Aeneas math | Still required at the export |
| --- | --- | --- |
| [`ops::supply::apply`](../../../contracts/pool/src/ops/supply.rs) | `supply_accounting_vertical_spec` proves floor mint, identical position and total-share increase, exact cash receipt, the resulting entry ceiling, and the returned snapshot with a frame for the other fields. `require_backed_market_spec` covers the backing calculation and `supply_accounting_admitted` proves existence on the backed, representable domain with room under the entry ceiling. | Match the decoded Pool argument and synchronized cache to the real Controller handoff, actual storage write and reconciled Controller position and spoke rows. Prove the result prior to later event and outer transaction commit. |
| [`ops::withdraw::accounting`](../../../contracts/pool/src/ops/withdraw.rs) | `withdraw_source_spec` proves the full-close comparator and floor payout, the partial ceiling share burn, supply/revenue/cash changes, fee and net payout bounds, and the cache invariant on a successful leg. A source-level zero-request dust close exists. | Account for the public Controller's positive-input aggregation, exact token credit to the recipient, synchronized accounting writeback, and rollback on late solvency failure. The normal Controller path passes zero protocol fee. |
| [`ops::borrow::{accounting,mint_debt}`](../../../contracts/pool/src/ops/borrow.rs) | `borrow_accounting_spec_nofit` and `mint_debt_ok` bind ceiling debt mint, equal account and Pool debt increments, cash debit, entry ceiling and utilization-related guards. The summary recovers the scale fit from successful execution. | Prove Pool token payout and Controller authorization, position and spoke writeback, real price/index inputs and late rejection rollback. |
| [`ops::repay::accounting`](../../../contracts/pool/src/ops/repay.rs) | `repay_accounting_summary_nofit` and `resolve_repay_spec` bind the full-close threshold, partial floor debt burn, cash credited, refund and debt delta. On success, booked amount plus refund equals received amount. | Tie each funding transfer and refund to the intended payer and exported Pool amount, persist both debt books and prove rollback if any batch step fails. |

The [shared conversion code](../../../common/src/rates/scaling.rs) is called
through [`Cache` wrappers](../../../contracts/pool/src/cache/scale.rs). The
binding audit follows those wrapper calls explicitly. It checks separate
invariant-preserving share updates in [`cache/shares.rs`](../../../contracts/pool/src/cache/shares.rs)
and cash bounds in [`cache/cash.rs`](../../../contracts/pool/src/cache/cash.rs).

Supply rounding is bounded per leg by less than one token base unit within the
stated index and decimal limits. Three floor conversions can accumulate more
than one base unit. The extracted Supply guards admit each stage from the
specified synchronized cache. Proving reachability of those caches and a
sequence-wide dust bound requires additional evidence.
[Supply rounding](../lean/PoolAeneas/Proofs/SupplyRounding.lean)

## Liquidation and bad debt

| Production math | Checked source evidence | Open connection |
| --- | --- | --- |
| [Controller quote and curve](../../../contracts/controller/src/positions/liquidation/curve.rs) and [account bonus and seizure weighting](../../../contracts/controller/src/positions/liquidation/math.rs) | Direct bindings for the target-HF calculation, linear bonus, ceiling by liquidation threshold or HF, account-weighted bonus, seizure proportion and combined estimate. `liquidation_estimate_vertical_spec` applies under `EstDomain`. | Bind the real account totals, curve configuration and prices to that domain. The production plan checks its pre-liquidation HF below one. The Rust helper `calculate_post_liquidation_hf` is test-only. |
| [Controller plan and normalization](../../../contracts/controller/src/positions/liquidation/plan.rs) | `repayment_plan_spec` binds gross-token allocation between kept and refund rows, per-leg limits and the USD sum. The v2.1.0 statement also implies insolvency when `seize_all = true`. `liquidation_plan_vertical_spec` proves that returned seizure keys are unique and held and that their shares lie within the position. | The tagged `health_after_executed_plan` requires `seize_all = false` and assumes modeled account updates. The tagged insolvency implication does not bound seized value by repayment. The candidate's linked Credit and Transfer theorems use measured repayment for that bound and compute health before bad-debt cleanup. [Liquidation proof scope](liquidation-vertical.md#what-the-candidate-establishes-for-seize_all) |
| [Controller measured repayment and Transfer/Credit seizure](../../../contracts/controller/src/positions/liquidation/apply.rs) | Exact bindings for offered-amount lookup, the measured-USD cap, floor scaling on underdelivery, transfer-mode delegation, and same-spoke Credit success. The fee split ceilings the permitted bonus portion and conserves permitted scaled shares between fee and credit under its stated domain. | The extracted measurement reads an opaque receipt and delegates to modeled Pool repay, withdraw and seize operations. Connect actual balance reads, payouts, Credit account creation/validation, position-limit checks, persisted rows, and event order in [the public flow](../../../contracts/controller/src/positions/liquidation/mod.rs). |
| [Controller cleanup selection](../../../contracts/controller/src/positions/liquidation/mod.rs) and [cleanup execution](../../../contracts/controller/src/positions/liquidation/bad_debt.rs) | `is_socializable_bad_debt_spec` gives the exact insolvency and five-WAD collateral threshold predicate. `liquidation_bad_debt_vertical_eq` binds the post-liquidation three-way selector. It calls an opaque cleanup model. | The standalone dust-capped selector and forced insolvency-only selector have separate Rust wrappers. Link authorization, position enumeration and usage release, Pool seizure, account removal, NFT burn and the terminal cleanup event. |
| [Pool seizure and bad-debt index write-down](../../../contracts/pool/src/ops/seize.rs) | `seize_apply_spec` proves no cash movement and either supply-to-revenue reclassification or exact debt share burn plus index nonincrease. `apply_bad_debt_spec` binds the half-up supplied valuation, capped loss, two floor operations and `10^24` index floor under the representability premises. | Bind the authenticated batch inputs to the Controller's rows and prove persistent writeback, including repeated-market synchronization and preservation across the batch. Account for any residual when the index floor binds. [Interest arithmetic](../../../contracts/pool/src/interest.rs) |
| [Pool recapitalization](../../../contracts/pool/src/ops/recapitalize.rs) and [revenue claims](../../../contracts/pool/src/ops/revenue.rs) | Direct specs for backing shortfall, recap amount/refund, revenue-share burn and revenue accounting. Recapitalization increases cash by the lesser of the supplied amount and modeled shortfall, preserving shares and indexes. | Bind prefunding, recipient payout/refund, persistence and event wrappers to the actual receipt and exact Pool transaction. |

## Strategies and flash flows

The [Controller extraction roots](../controller/extract.sh) cover liquidation,
valuation, aggregation and the cap helper. Controller strategy production
wrappers currently need their own extracted or linked evidence. The checked
Pool lemmas share the extracted fee, debt mint, withdrawal, supply, and
repayment computations.

| Production path | Direct source bindings | Open connection |
| --- | --- | --- |
| [Pool `create_strategy`](../../../contracts/pool/src/ops/strategy.rs), used by Controller `borrow_into_controller` | `strategy_origination_vertical_spec`, `compute_fee_ok`, and the revenue-share specs bind the exact ceiling debt mint, optional half-up fee and its positive-rate minimum, floor fee shares, and exact net cash debit on the admitted charged path. [Controller funding wrapper](../../../contracts/controller/src/positions/debt.rs) | Link the Pool wrapper's token payout and fee/market events. Controller reads the receiver balance delta under a flash guard and requires a positive receipt equal to the mutation. Establish that condition from the actual call. |
| [Multiply](../../../contracts/controller/src/strategies/multiply.rs), [Swap Debt](../../../contracts/controller/src/strategies/swap_debt.rs), [Swap Collateral](../../../contracts/controller/src/strategies/swap_collateral.rs), and [Repay Debt With Collateral](../../../contracts/controller/src/strategies/repay_debt_with_collateral.rs) | For routed distinct-asset scenarios, the composition theorems bind strategy plus repay, withdraw plus supply, or withdraw plus repay. They take admitted router balances and exact Pool receipt as premises. The same-market net-settlement proof binds the conservative share burn, cash/revenue frame, and modeled position/spoke reconciliation. | Prove `multiply`'s checked initial-payment and collateral sums, each flow's custody/refund deltas and the post-strategy solvency decision. Same-market netting compares full hub-asset keys and uses an empty route. Cross-market paths with matching tokens have an empty-route passthrough in [the router helper](../../../contracts/controller/src/strategies/swap.rs), whose baseline and custody rules need their own proof. |
| [Flash Position](../../../contracts/controller/src/strategies/flash_position.rs) | The checked source draft binds fee-free Pool strategy funding and a successful Supply leg. Its one-collateral composition takes both successes as hypotheses. | Establish the Controller's authorized forward/callback, post-forward baselines, per-token minimums, positive-delta filtering, subsequent measured Pool deposits, and refund preservation. |
| [Flash Loan](../../../contracts/pool/src/ops/flash.rs) | The generated `prepare` proofs cover principal, market load, enablement and reserves in source order. `flash_terms_exact_or_overflow`, `flash_book_fee_exact_or_overflow` and `flash_finalize_from_terms_exact` bind the fee, expected balances, overflow and subsequent exact booking. | Link the public call to the prepared market, live token baseline, payout, callback, repayment allowance and balance checks in execution order, along with the Controller guard. [Controller flash loan](../../../contracts/controller/src/strategies/flash_loan.rs) |
| [Blend migration](../../../contracts/controller/src/strategies/migrate_blend.rs) | Its Pool legs can use the existing source specs for fee-free origination, supply and repay. Controller `execute_migration_debt_leg`, `deposit_withdrawn` and `reconcile_debt_refunds` have no generated bindings here. | Prove the exact approved Blend action order, withdrawal receipts, debt caps, positive baseline deltas, matching Pool arguments, and pre-existing Controller balance preservation. |

The Controller router computes input spend from balance snapshots, rejects
input gains or overspend, refunds the unused part, then requires a positive
measured output. Controller repayment snapshots the balance again after
funding the Pool and refunds the repayment delta. Shared treatment of these
wrappers should reuse the same checked balance-delta and transaction-frame
specification. [Router wrapper](../../../contracts/controller/src/strategies/swap.rs) ·
[Strategy legs](../../../contracts/controller/src/strategies/legs.rs) ·
[Balance helpers](../../../contracts/controller/src/payments.rs)

## Financial branch evidence

The [financial source branch plan](financial-source-branch-plan.md) defines
the work packages, parallel ownership, current coverage report and the
criteria for closing an endpoint.

The [source evidence manifest](../../soroban/inventory/source-branch-evidence.json)
covers shared Controller payment validation, selected Pool lending and
treasury legs, the Pool Supply batch, and Pool market loading and
administration. The Supply batch recovers the ordered leg witnesses from
the generated return, including the zero and positive credit cases. The
empty batch preserves its accounting projection. Duplicate markets, a
reached nonpositive mint rejection, and excess post-mint share or valued
totals restore the same projection after any successful prefix. Under the
synchronized cache bounds, a successfully scaled positive deposit always
mints positive shares. The source gate
checks the release seed, reviewed source fingerprints, exact Lean proposition,
reference to the generated Rust function, and transitive axioms. Shared
loading and parameter validation also check the generated caller paths.

[Market parameter validation](../lean/SourceBranches/MarketAdmin.lean)
proves that the generated verifier implements the ordered checks, including
exact kink comparisons stated as cross products. It includes a fixture for
each parameter rejection. Aeneas represents those errors as abstract assertion
failures. Successful validation establishes the typed rate-model invariant
used by the interest accrual proofs. [Market lifecycle](../lean/SourceBranches/MarketLifecycle.lean)
checks creation with zero cash and shares and both indexes at RAY, rejects
duplicates before time conversion, and derives the accounting invariant when
the storage adapter serves the initial row. The first synchronization
preserves that invariant when the adapter serves the initial state and
validated params and the load succeeds. The replacement proof checks the
asset and decimals frame. The source gate reports these component results
separately from endpoint and release credit.

## Reproduce

From the repository root, use the pinned Charon and Aeneas release configured
in [Aeneas setup](../README.md).

```sh
AENEAS_HOME=/path/to/pinned-aeneas ./verification/aeneas/run.sh pool controller
(cd verification/aeneas/lean && lake env lean -DwarningAsError=true ../tools/MathBindings.lean)
python3 verification/soroban/inventory/source_branch_gate.py
python3 verification/soroban/inventory/aeneas_endpoint_gate.py
python3 verification/soroban/inventory/branch_batch_gate.py
```

Add `--show-open` to the source branch gate to print all endpoint totals
and exact branch IDs available for assignment following the Lean audit.

The Aeneas workflow runs extraction, axiom audits and the binding audit in
that order. The planning and branch gates retain their respective evidence
scopes. This source inventory claims zero public endpoint credits and zero
production correspondence credits.
