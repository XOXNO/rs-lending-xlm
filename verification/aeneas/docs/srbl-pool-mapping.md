# SRBL coverage of the pool proofs

This page compares the hand-written pool theorems with the drafts that `srbl repo --strict --package pool` checks. Use it to decide which theorems SRBL can replace.

## Run

| Item | Value |
|---|---|
| soroban-lean | `a81ac07` (main) |
| rs-lending-xlm | `3e3b4fb8` on `verify/soroban-lean-integration` |
| Command | `srbl repo --strict --package pool --timeout 1800` |
| Result | `incomplete`, exit 3 |
| Endpoints | 25 known; SRBL gives each the verdict "no rule" |
| Checked drafts | 6 `state-keyed_member_reconciliation` drafts, all `conditional` |
| Axioms | Each draft module passes `#assert_module_standard_axioms` |

The six drafts state one fact each: the stored `PoolState.cash` after one successful call.

| Draft | Endpoint | Statement |
|---|---|---|
| Keyed0 | `borrow` | `cash` after = `cash` before − amount |
| Keyed1 | `repay` | `cash` after = `cash` before + amount − overpayment |
| Keyed2 | `supply` | `cash` after = `cash` before + amount |
| Keyed3 | `withdraw` | `cash` after = `cash` before − gross amount |
| Keyed4, Keyed5 | `withdraw` (liquidation fee) | `cash` after = `cash` before − gross amount + protocol fee |

Each draft is a lemma about a straight-line `step` function that SRBL builds from the source. It is not a lemma about the Aeneas extraction (`pool_aeneas.*`). SRBL records these assumptions for each draft:

- The call succeeds. Assertions are not modeled.
- `#[only_owner]` authorises the call. The link to `Ownable.withOnlyOwner` is open.
- Inlined helpers follow their cited sources. SDK, host and token-balance correspondence are open.
- Computed values are free integers. Overflow aborts the call.

The other 21 endpoints have no draft: SRBL reports 12 as "unsupported effects" and 9 as "no supported update".

## Classes

| Class | Meaning | Theorems |
|---|---|---|
| Subsumed | A checked SRBL draft states the same property of the same code. Candidate for deletion. | 0 |
| Partially covered | A checked SRBL draft states one clause of the theorem. The table says what is missing. | 15 |
| Protocol-specific | No SRBL draft states any clause of the theorem. The table says why. | 371 |
| Total | Hand-written theorems in `PoolAeneas/Proofs/*.lean` and `SorobanBridge/PoolHost.lean`, private ones included | 386 |

Transported modules (`transport_theorems`) are not counted. They hold no hand-written theorems.

## Result

No theorem is subsumed, so this page proposes no deletion. Two gaps keep the 15 partially covered theorems from being subsumed:

1. The drafts are about SRBL's `step` model, not about `pool_aeneas.ops.*`. A draft subsumes a PR theorem only when SRBL proves that its `step` equals the extracted function.
2. Each draft states the `cash` member only. The PR theorems also state shares, indexes, `borrowed`, `supplied`, `PoolInv`, rounding and failure conditions.

If SRBL closes gap 1, only the `cash` clause of these theorems becomes redundant. Each theorem has other clauses that no draft states, so keep the theorems.

## Bridge to the extraction

[`PoolAeneas/Proofs/SrblBridge.lean`](../lean/PoolAeneas/Proofs/SrblBridge.lean) closes gap 1 for the `cash` clause. It copies the six draft `step` functions and proves that each extracted leg gives the same `cash` as its draft:

| Theorem | Draft | Extracted function |
|---|---|---|
| `supply_cash_refines_srbl` | Keyed2 | `ops.supply.apply` |
| `borrow_cash_refines_srbl` | Keyed0 | `ops.borrow.accounting` |
| `repay_cash_refines_srbl` | Keyed1 | `ops.repay.accounting` |
| `withdraw_cash_refines_srbl` | Keyed3 | `ops.withdraw.accounting`, no withheld fee |
| `withdraw_fee_cash_refines_srbl` | Keyed4, Keyed5 | `ops.withdraw.accounting`, withheld liquidation fee |

The pre-state is the `cash` of the synced cache. `synced_cash_eq_stored` proves that it equals the stored `PoolStateRaw.cash`. The post-state is the `cash` of the snapshot that `Cache.commit` writes. Each theorem takes the hypotheses of the leg specification that it reuses.

## Per file

| File | Partially covered | Protocol-specific |
|---|---|---|
| `PoolAeneas/Proofs/Accrual.lean` | 0 | 14 |
| `PoolAeneas/Proofs/AllLegs.lean` | 4 | 12 |
| `PoolAeneas/Proofs/Basic.lean` | 0 | 27 |
| `PoolAeneas/Proofs/Cash.lean` | 2 | 2 |
| `PoolAeneas/Proofs/Compound.lean` | 0 | 6 |
| `PoolAeneas/Proofs/Flash.lean` | 0 | 5 |
| `PoolAeneas/Proofs/GlobalSync.lean` | 0 | 11 |
| `PoolAeneas/Proofs/Guards.lean` | 0 | 14 |
| `PoolAeneas/Proofs/Interest.lean` | 0 | 3 |
| `PoolAeneas/Proofs/Legs.lean` | 5 | 22 |
| `PoolAeneas/Proofs/Legs2.lean` | 0 | 13 |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 0 | 43 |
| `PoolAeneas/Proofs/NoFit.lean` | 0 | 6 |
| `PoolAeneas/Proofs/Reconciliation.lean` | 0 | 14 |
| `PoolAeneas/Proofs/Shares.lean` | 0 | 9 |
| `PoolAeneas/Proofs/Summaries.lean` | 0 | 11 |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 0 | 27 |
| `PoolAeneas/Proofs/Wrappers.lean` | 0 | 8 |
| `SorobanBridge/PoolHost.lean` | 4 | 124 |

## Theorems

Paths are relative to `verification/aeneas/lean/`.

| File | Line | Theorem | Class | SRBL draft | Missing or reason |
|---|---|---|---|---|---|
| `PoolAeneas/Proofs/AllLegs.lean` | 17 | `supply_reconciles` | partially covered | Keyed2 (supply) | Only the `cash` clause matches. Missing: the share-book reconciliation and `PoolInv`. |
| `PoolAeneas/Proofs/AllLegs.lean` | 46 | `borrow_reconciles` | partially covered | Keyed0 (borrow) | Only the `cash` clause matches. Missing: the share-book reconciliation and `PoolInv`. |
| `PoolAeneas/Proofs/AllLegs.lean` | 72 | `repay_reconciles` | partially covered | Keyed1 (repay) | Only the `cash` clause matches. Missing: the share-book reconciliation, `PoolInv`, and the amount split. |
| `PoolAeneas/Proofs/AllLegs.lean` | 157 | `withdraw_reconciles` | partially covered | Keyed3, Keyed4, Keyed5 (withdraw) | Only the `cash` clause matches. Missing: the share-book reconciliation and `PoolInv`. |
| `PoolAeneas/Proofs/Cash.lean` | 19 | `credit_cash_spec` | partially covered | Keyed1, Keyed2 (inlined) | The drafts inline this helper as a checked addition. Missing: the helper statement itself, its overflow condition, and the frame `c' = { c with cash }`. |
| `PoolAeneas/Proofs/Cash.lean` | 42 | `debit_cash_spec` | partially covered | Keyed0, Keyed3–Keyed5 (inlined) | The drafts inline this helper as a checked subtraction. Missing: the reserve check (drafts do not model assertions), non-negative result, and the frame. |
| `PoolAeneas/Proofs/Legs.lean` | 130 | `supply_apply_spec` | partially covered | Keyed2 (supply) | The draft states only `cash` after = before + amount, on an SRBL straight-line model. Missing: the link to `ops.supply.apply`, the minted shares, `supplied`, `PoolInv`, and the failure conditions. |
| `PoolAeneas/Proofs/Legs.lean` | 234 | `borrow_accounting_spec` | partially covered | Keyed0 (borrow) | The draft states only `cash` after = before − amount. Missing: the link to `ops.borrow.accounting`, the reserve and liquidation-buffer guards, the ceiling-rounded debt mint, and `borrowed`. |
| `PoolAeneas/Proofs/Legs.lean` | 281 | `repay_accounting_spec` | partially covered | Keyed1 (repay) | The draft states only `cash` after = before + amount − overpayment. Missing: the link to `ops.repay.accounting`, the ceiling-rounded burn, the overpayment bound, and `borrowed`. |
| `PoolAeneas/Proofs/Legs.lean` | 426 | `gate_and_debit_ok` | partially covered | Keyed3, Keyed4, Keyed5 (withdraw) | The drafts give the cash debit of the whole call. Missing: the helper itself, the exit-utilisation and backing gates, and the reserve check. |
| `PoolAeneas/Proofs/Legs.lean` | 439 | `withdraw_accounting_spec` | partially covered | Keyed3, Keyed4, Keyed5 (withdraw) | The drafts state only `cash` after = before − gross (+ protocol fee). Missing: the link to `ops.withdraw.accounting`, the half-up and floor rounding of the burn, the close-or-partial split, and the fee bound. |
| `SorobanBridge/PoolHost.lean` | 781 | `supplyFlow_accounting_and_isolation` | partially covered | Keyed2 (supply) | The draft covers the stored `cash` member only. Missing: the rest of the stored snapshot, slot isolation, events, and the position mutation. |
| `SorobanBridge/PoolHost.lean` | 810 | `withdrawFlow_accounting_and_isolation` | partially covered | Keyed3, Keyed4, Keyed5 (withdraw) | The drafts cover the stored `cash` member only. Missing: the rest of the stored snapshot, slot isolation, events, and the position mutation. |
| `SorobanBridge/PoolHost.lean` | 843 | `borrowFlow_accounting_and_isolation` | partially covered | Keyed0 (borrow) | The draft covers the stored `cash` member only. Missing: the rest of the stored snapshot, slot isolation, events, and the position mutation. |
| `SorobanBridge/PoolHost.lean` | 895 | `repayFlow_accounting_and_isolation` | partially covered | Keyed1 (repay) | The draft covers the stored `cash` member only. Missing: the rest of the stored snapshot, slot isolation, events, and the position mutation. |
| `PoolAeneas/Proofs/Accrual.lean` | 15 | `hu_scale_le` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 20 | `hu_le_of_le` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 23 | `hu_lt_of_lt` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 26 | `hu_add_le` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 30 | `max_compound_delta_val` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 33 | `compound_x_le` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 40 | `protocol_fee_shares_spec` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 58 | `update_supply_index_strong` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 106 | `supply_index_reward_shortfall_total` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 122 | `market_value_spec` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 130 | `value_room_spec` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 145 | `cap_borrow_index_spec` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 180 | `accrue_step_spec` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Accrual.lean` | 280 | `accrue_step_within_ceiling` | protocol-specific | — | Interest accrual: index growth with fixed-point rounding. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/AllLegs.lean` | 98 | `recapitalize_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 117 | `revenue_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 186 | `strategy_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 219 | `MarketsReconcile.append_zero` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 229 | `MarketsReconcile.update` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 246 | `transfer_liquidation_two_market_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 294 | `repay_preserves_params` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 308 | `transfer_liquidation_same_market_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 356 | `credit_liquidation_two_market_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 433 | `credit_liquidation_same_market_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 495 | `credit_liquidation_same_market_no_fee_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/AllLegs.lean` | 533 | `bad_debt_seize_both_sides_same_market_reconciles` | protocol-specific | — | Share-book reconciliation for an endpoint that SRBL marks "unsupported effects" or for a multi-leg liquidation. |
| `PoolAeneas/Proofs/Basic.lean` | 15 | `checked_add_raw_eq_ok` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 22 | `checked_add_raw_spec` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 30 | `checked_sub_nonneg_eq_ok` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 44 | `ray_checked_add_eq_ok` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 49 | `ray_checked_add_spec` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 54 | `ray_checked_sub_eq_ok` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 60 | `ray_checked_sub_spec` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 72 | `isFloor_ediv` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 75 | `isCeil_exists` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 77 | `floor_fits` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 83 | `IsFloor.nonneg` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 86 | `ray_val_inj` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 89 | `ray_lt_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 95 | `ray_le_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 102 | `ray_ge_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 109 | `ray_gt_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 115 | `ray_eq_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 119 | `ray_ne_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 125 | `ray_min_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 131 | `ray_max_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 137 | `zero_val` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 139 | `spec_ok_eq` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 143 | `mul_div_ceil_eq_ok` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 191 | `sat_sub_val` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 197 | `min_i128_val` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 200 | `max_i128_val` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Basic.lean` | 203 | `ray_one_val` | protocol-specific | — | Fixed-point and scaling lemmas. SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Cash.lean` | 9 | `require_nonneg_amount_iff` | protocol-specific | — | Guard lemma. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Cash.lean` | 14 | `require_reserves_iff` | protocol-specific | — | Guard lemma. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Compound.lean` | 12 | `ci_loop_nil` | protocol-specific | — | Compound-interest arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Compound.lean` | 17 | `ci_loop_nil_spec` | protocol-specific | — | Compound-interest arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Compound.lean` | 21 | `ci_loop_cons` | protocol-specific | — | Compound-interest arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Compound.lean` | 32 | `hu_pow_bound` | protocol-specific | — | Compound-interest arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Compound.lean` | 39 | `ci_step` | protocol-specific | — | Compound-interest arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Compound.lean` | 65 | `compound_interest_spec` | protocol-specific | — | Compound-interest arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Flash.lean` | 13 | `isHalfUp_exists` | protocol-specific | — | Flash-loan fee booking. SRBL marks `flash_loan` as "unsupported effects". |
| `PoolAeneas/Proofs/Flash.lean` | 14 | `bps_const_val` | protocol-specific | — | Flash-loan fee booking. SRBL marks `flash_loan` as "unsupported effects". |
| `PoolAeneas/Proofs/Flash.lean` | 16 | `flash_loan_fee_on_spec` | protocol-specific | — | Flash-loan fee booking. SRBL marks `flash_loan` as "unsupported effects". |
| `PoolAeneas/Proofs/Flash.lean` | 34 | `terms_spec` | protocol-specific | — | Flash-loan fee booking. SRBL marks `flash_loan` as "unsupported effects". |
| `PoolAeneas/Proofs/Flash.lean` | 64 | `book_fee_spec` | protocol-specific | — | Flash-loan fee booking. SRBL marks `flash_loan` as "unsupported effects". |
| `PoolAeneas/Proofs/GlobalSync.lean` | 11 | `min_u64_val` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 14 | `sat_sub_u64_val` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 37 | `ChunkPost.refl` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 40 | `ChunkPost.trans` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 46 | `AccrualDomain.of_chunk` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 53 | `accrue_chunk_spec` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 72 | `global_sync_loop_spec` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 93 | `elapsed_val` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 96 | `global_sync_noop` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 104 | `global_sync_spec_of_inv` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/GlobalSync.lean` | 125 | `global_sync_spec` | protocol-specific | — | Index sync for all markets (`update_indexes`, "unsupported effects" in SRBL). |
| `PoolAeneas/Proofs/Guards.lean` | 12 | `require_supply_for_debt_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 23 | `require_utilization_below_max_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 64 | `require_exit_utilization_below_max_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 79 | `require_exit_utilization_ok` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 92 | `maxMarketEntry_eq` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 95 | `max_market_value_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 102 | `max_market_entry_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 111 | `fits_entry_ceiling_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 136 | `require_within_entry_ceiling_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 153 | `require_within_entry_ceiling_congr` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 161 | `liq_buffer_val` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 164 | `require_liquidation_buffer_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 194 | `backing_shortfall_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Guards.lean` | 233 | `require_backed_market_spec` | protocol-specific | — | Guard predicate. SRBL drafts do not model assertions. |
| `PoolAeneas/Proofs/Interest.lean` | 12 | `supply_index_floor_spec` | protocol-specific | — | Rate-curve arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Interest.lean` | 18 | `add_protocol_revenue_spec` | protocol-specific | — | Rate-curve arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Interest.lean` | 58 | `apply_bad_debt_spec` | protocol-specific | — | Rate-curve arithmetic. No SRBL counterpart. |
| `PoolAeneas/Proofs/Legs.lean` | 35 | `nonneg_of_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 39 | `positive_of_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 44 | `massert_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 47 | `commit_eq` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 52 | `market_index_eq` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 56 | `position_mutation_eq` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 62 | `strategy_mutation_eq` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 68 | `renewed_market_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 72 | `load_leg_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 81 | `PoolInv.si_pos` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 84 | `PoolInv.bi_pos` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 87 | `PoolInv.of_eq` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 93 | `sync_bind_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 100 | `renew_bind_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 108 | `load_bind_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 119 | `require_within_entry_ceiling_of_cash` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 124 | `isFloor_zero_eq` (private) | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 127 | `isCeil_zero_eq` (private) | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 189 | `ceil_le_of_index_ge_ray` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 194 | `mint_debt_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 274 | `sub_unwrap_eq_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs.lean` | 377 | `withhold_liquidation_fee_ok` | protocol-specific | — | Fixed-point helper of a leg (rounding, share mint or burn). SRBL drafts model only checked addition and subtraction. |
| `PoolAeneas/Proofs/Legs2.lean` | 57 | `net_settle_apply_eq_with_load` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 60 | `net_settle_with_load_spec` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 176 | `seize_apply_eq_with_load` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 179 | `seize_with_load_spec` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 235 | `backing_shortfall_nonneg` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 248 | `recapitalize_accounting_spec` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 275 | `bps_from_into_eq` (private) | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 278 | `compute_fee_ok` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 304 | `strategy_accounting_spec` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 374 | `revenue_accounting_spec` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 406 | `load_ok` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 423 | `AccrualDomain.of_poolInv` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/Legs2.lean` | 427 | `synced_market_spec` | protocol-specific | — | Leg of an endpoint that SRBL marks "unsupported effects" (seize, recapitalize, strategy, revenue), or a storage-load lemma. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 11 | `mul_div_floor_eq_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 59 | `from_asset_eq_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 99 | `supply_fit_of_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 117 | `mint_debt_fit_of_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 129 | `borrow_fit_of_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 138 | `strategy_fit_of_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 149 | `net_settle_fit_of_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 176 | `require_nonneg_amount_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 181 | `require_nonneg_amount_ok` (private) | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 186 | `require_nonneg_bind_fail` (private) | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 193 | `require_nonneg_amount_fail_min` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 197 | `require_positive_amount_fail_nonpos` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 202 | `require_positive_amount_fail_zero` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 206 | `require_positive_amount_fail_min` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 210 | `load_leg_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 216 | `supply_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 221 | `supply_fail_min_amount` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 226 | `withdraw_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 233 | `withdraw_fail_min_amount` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 238 | `withhold_liquidation_fee_neg_reduces_revenue` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 275 | `borrow_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 280 | `borrow_fail_min_amount` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 285 | `mint_debt_fail_nonpos` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 290 | `borrow_fail_nonpos_no_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 297 | `borrow_fail_zero_synced` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 307 | `repay_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 312 | `repay_fail_min_amount` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 317 | `net_settle_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 325 | `net_settle_fail_min_amount` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 330 | `seize_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 335 | `seize_fail_min_scaled` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 340 | `recapitalize_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 345 | `recapitalize_fail_min_amount` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 349 | `strategy_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 355 | `strategy_fail_min_amount` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 360 | `strategy_fail_nonpos_no_ok` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 369 | `bps_from_into_eq` (private) | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 372 | `compute_fee_zero_cases` (private) | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 401 | `strategy_fail_zero_synced` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 415 | `flash_terms_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 429 | `flash_terms_fail_min_amount` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 433 | `flash_book_fee_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NegativeInputs.lean` | 440 | `flash_finalize_fail_neg` | protocol-specific | — | Failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NoFit.lean` | 13 | `resolve_withdrawal_aborts` | protocol-specific | — | Overflow failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NoFit.lean` | 23 | `withdraw_fit_of_ok` | protocol-specific | — | Overflow failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NoFit.lean` | 37 | `withdraw_summary_partial_nofit` | protocol-specific | — | Overflow failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NoFit.lean` | 51 | `withdraw_poolInv_nofit` | protocol-specific | — | Overflow failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NoFit.lean` | 59 | `repay_fit_of_ok` | protocol-specific | — | Overflow failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/NoFit.lean` | 74 | `repay_summary_holds_nofit` | protocol-specific | — | Overflow failure path. SRBL drafts assume one successful call. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 23 | `SharesReconcile.empty` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 35 | `SharesReconcile.zeroBook` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 47 | `SharesReconcile.append_zero` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 60 | `sum_update` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 81 | `SharesReconcile.update` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 101 | `SharesReconcile.update_unique` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 120 | `credit_liquidation_reconciles` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 176 | `SharesReconcile.position_le` (private) | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 202 | `net_settle_reconciles` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 297 | `net_settle_trace_reconciles` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 356 | `seize_reconciles` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 426 | `global_sync_reconciles` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 445 | `same_market_cleanup_reconciles` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Reconciliation.lean` | 506 | `net_settle_trace_two_positive` | protocol-specific | — | Share-book reconciliation across legs. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 12 | `require_revenue_backed_eq_ok` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 20 | `mint_supply_preserves` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 30 | `burn_supply_preserves` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 42 | `mint_debt_preserves` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 52 | `burn_debt_preserves` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 62 | `accrue_revenue_preserves` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 74 | `absorb_supply_as_revenue_preserves` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 101 | `burn_claimable_revenue_spec` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Shares.lean` | 171 | `burn_claimable_revenue_preserves` | protocol-specific | — | Share and revenue fixed-point math. No SRBL counterpart. |
| `PoolAeneas/Proofs/Summaries.lean` | 15 | `indexOf_inRange` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 18 | `supply_summary_holds` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 37 | `borrow_summary_holds` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 50 | `withdraw_summary_partial` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 68 | `withdraw_zero_amount_closes_dust` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 86 | `withdraw_dust_instance` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 90 | `repay_summary_holds` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 108 | `net_settle_summary_holds` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 134 | `recapitalize_summary_holds` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 142 | `create_strategy_summary_holds` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/Summaries.lean` | 158 | `claim_revenue_summary_holds` | protocol-specific | — | Endpoint summary for an "unsupported effects" endpoint (claim_revenue, seize). |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 18 | `ValueWithin.mono` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 23 | `ValueWithin.of_entryFits` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 28 | `ValueCeil.of_le` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 33 | `ValueCeil.of_entry_guard` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 40 | `isFloor_le_halfUp` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 44 | `isCeil_le_halfUp_succ` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 48 | `ValueWithin.fits_half_up` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 54 | `ValueWithin.fits_floor` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 60 | `ValueWithin.fits_ceil` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 67 | `ValueCeil.supply_value_fits` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 72 | `ValueCeil.revenue_fits` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 81 | `accrue_chunk_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 105 | `global_sync_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 115 | `synced_market_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 122 | `supply_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 135 | `borrow_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 145 | `strategy_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 155 | `repay_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 170 | `withdraw_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 185 | `net_settle_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 203 | `seize_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 222 | `recapitalize_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 232 | `revenue_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 252 | `flash_finalize_keeps_ceiling` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 267 | `withdraw_keeps_ceiling_of_position_le` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 277 | `repay_keeps_ceiling_of_position_le` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/ValueCeiling.lean` | 286 | `net_settle_keeps_ceiling_of_position_le` | protocol-specific | — | Market value ceiling (protocol rule). Needs a written specification. |
| `PoolAeneas/Proofs/Wrappers.lean` | 11 | `bps_val` | protocol-specific | — | Typed fixed-point wrappers. No SRBL counterpart. |
| `PoolAeneas/Proofs/Wrappers.lean` | 13 | `i128_from_u64_spec` | protocol-specific | — | Typed fixed-point wrappers. No SRBL counterpart. |
| `PoolAeneas/Proofs/Wrappers.lean` | 19 | `bps_from_same` | protocol-specific | — | Typed fixed-point wrappers. No SRBL counterpart. |
| `PoolAeneas/Proofs/Wrappers.lean` | 23 | `bps_apply_to_ceil_spec` | protocol-specific | — | Typed fixed-point wrappers. No SRBL counterpart. |
| `PoolAeneas/Proofs/Wrappers.lean` | 30 | `ray_try_mul_spec` | protocol-specific | — | Typed fixed-point wrappers. No SRBL counterpart. |
| `PoolAeneas/Proofs/Wrappers.lean` | 47 | `ray_mul_int_spec` | protocol-specific | — | Typed fixed-point wrappers. No SRBL counterpart. |
| `PoolAeneas/Proofs/Wrappers.lean` | 55 | `ray_mul_int_overflow` | protocol-specific | — | Typed fixed-point wrappers. No SRBL counterpart. |
| `PoolAeneas/Proofs/Wrappers.lean` | 65 | `ray_from_same` | protocol-specific | — | Typed fixed-point wrappers. No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 56 | `marketCodec_roundtrip` | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 63 | `marketKey_ne_sacBalanceKey` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 83 | `storageGet_after_set_and_emit` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 93 | `HostMarketSynced.after_sacTransfer` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 106 | `snapshot_eq` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 240 | `withInboundSacTransfer_unauth_fail` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 260 | `poolMutator_unauth_fail` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 271 | `poolMutatorFlow_fail_of_enforceOwnerAuth` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 281 | `poolSupplyFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 288 | `controllerSupplyPoolFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 298 | `withdrawFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 307 | `borrowFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 315 | `poolRepayFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 323 | `controllerRepayPoolFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 333 | `netSettleFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 340 | `seizeFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 347 | `poolRecapitalizeFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 356 | `controllerRecapitalizePoolFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 367 | `strategyFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 376 | `revenueFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 387 | `poolMutator_account_fail_rolls_back` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 399 | `sacTransfer_neg_amount_fails` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 407 | `withInboundSacTransfer_neg_rolls_back` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 417 | `poolSupplyFlow_neg_input_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 424 | `poolSupplyFlow_min_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 431 | `supplyFlow_neg_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 438 | `withdrawFlow_neg_input_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 448 | `withdrawFlow_min_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 457 | `borrowFlow_neg_input_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 465 | `borrowFlow_zero_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 476 | `borrowFlow_nonpos_amount_ne_ok` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 485 | `poolRepayFlow_neg_input_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 493 | `repayFlow_neg_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 500 | `netSettleFlow_neg_input_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 508 | `seizeFlow_neg_input_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 515 | `poolRecapitalizeFlow_neg_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 524 | `recapitalizeFlow_neg_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 532 | `strategyFlow_neg_input_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 541 | `strategyFlow_zero_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 554 | `strategyFlow_nonpos_amount_ne_ok` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 565 | `PoolTransfer.preserves_ctx` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 575 | `PoolTransfer.preserves_persistent_other_slots` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 592 | `poolMutatorFlow_ok_elim` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 614 | `poolMutatorFlow_preserves_other_slots` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 638 | `poolMutatorFlow_isolation` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 662 | `snap_fits` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 669 | `unwrap_account_snap` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 678 | `zeroTransferPoolEnvelope_spec` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 697 | `outgoingPoolEnvelope_spec` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 717 | `twoPartyInboundPoolEnvelope_elim` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 745 | `poolSupplyFlow_accounting_and_isolation` | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 871 | `poolRepayFlow_accounting_and_isolation` | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 916 | `netSettleFlow_accounting_and_isolation` | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 970 | `seizeFlow_accounting_and_isolation` | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 1014 | `poolRecapitalizeFlow_accounting_and_isolation` | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 1051 | `recapitalizeFlow_accounting_and_isolation` | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 1080 | `strategyFlow_accounting_and_isolation` | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 1125 | `revenueFlow_accounting_and_isolation` | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 1195 | `requireWasmReceiver_ok` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1202 | `requireWasmReceiver_fail` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1218 | `requireWasmReceiver_cases` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1226 | `require_positive_amount_ok` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1232 | `require_positive_amount_fail` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1238 | `require_reserves_ok` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1245 | `require_reserves_fail` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1342 | `flashLoanHostFlow_ok_elim` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1390 | `flashLoanHostFlow_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1402 | `flashLoanHostFlow_non_wasm_receiver_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1416 | `flash_terms_balance_after_payout_of_ok` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 1435 | `flash_self_transfer_eq` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 1447 | `flashLoanHostFlow_self_receiver_fails_balance_check_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1488 | `flashLoanHostFlow_self_receiver_ne_ok` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1500 | `flashLoanHostFlow_nonpositive_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1514 | `flashLoanHostFlow_min_amount_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1526 | `flashLoanHostFlow_not_flashloanable_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1544 | `flashLoanHostFlow_insufficient_reserves_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1584 | `requireAuth_preserves_frames` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1614 | `flashLoan_prefix_preserves_activeFrames` | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1635 | `flashLoan_fail_at_cb` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1677 | `flashLoanHostFlow_reentry_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1731 | `flashLoanHostFlow_direct_reentry_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1764 | `flashLoanHostFlow_direct_push_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1796 | `flashLoanHostFlow_low_allowance_rolls_back` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 1831 | `flash_terms_eq_of_ok` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1870 | `flash_book_fee_fit_of_ok` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 1893 | `flashLoanHostFlow_pool_conservation_arbitrary_cb` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2001 | `flashLoanHostFlow_reconciliation_conservation_and_isolation` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2146 | `flashCallback_try_recovers_contractError` | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 2157 | `flashCallback_nonRecoverable_panics` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 2168 | `flashLoanHostFlow_concrete_nonvacuous` | protocol-specific | — | Concrete witness. No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 2544 | `poolMutatorFlow_conserves_sac` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2600 | `inbound_refund_conserves_sac` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2625 | `repay_accounting_net_eq` (private) | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 2648 | `recapitalize_accounting_net_eq` (private) | protocol-specific | — | Host effects of an endpoint that SRBL marks "unsupported effects" or "no supported update". |
| `SorobanBridge/PoolHost.lean` | 2670 | `supplyFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2696 | `withdrawFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2710 | `borrowFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2723 | `poolRepayFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2736 | `repayFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2757 | `poolRecapitalizeFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2771 | `recapitalizeFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2796 | `strategyFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2810 | `revenueFlow_conserves_sac_balances` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2823 | `revenueFlow_preserves_ctx` | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 2835 | `revenueFlow_preserves_third_sac` | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2893 | `HostMarketSynced.thread_snapshot` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 2906 | `twoStep_sac_roundtrip` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 2926 | `supply_then_withdraw_no_drain` | protocol-specific | — | Multi-call trace. SRBL drafts cover one call. |
| `SorobanBridge/PoolHost.lean` | 3010 | `borrow_then_repay_no_underpayment` | protocol-specific | — | Multi-call trace. SRBL drafts cover one call. |
| `SorobanBridge/PoolHost.lean` | 3102 | `roundTrip_scaling_concrete_nonvacuous` | protocol-specific | — | Concrete witness. No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 3129 | `marketCodec_host_concrete_nonvacuous` | protocol-specific | — | Concrete witness. No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 3162 | `sacTransfer_from_contract_pool_bound` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 3179 | `poolMutatorFlow_sac_cash_le` (private) | protocol-specific | — | SAC token balances. SRBL leaves token-balance correspondence open. |
| `SorobanBridge/PoolHost.lean` | 3247 | `synced_cache_inherits_poolHostInv` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 3393 | `flash_finalize_preserves_params_hub` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 3410 | `mkPoolHostInv_of_step` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 3433 | `poolMutator_commit_snap` (private) | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 3453 | `poolOp_preserves_poolHostInv` | protocol-specific | — | Host-model bridge lemma (codec, envelope, frame or invariant plumbing). No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 3716 | `runPoolTrace_preserves_solvency_and_no_drain` | protocol-specific | — | Multi-call trace. SRBL drafts cover one call. |
| `SorobanBridge/PoolHost.lean` | 3745 | `poolOp_unauthorized_fail` (private) | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 3782 | `poolOp_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 3792 | `runPoolTrace_unauthorized_rollback` | protocol-specific | — | Failure or rollback path. SRBL drafts assume one successful call and do not model assertions or `#[only_owner]`. |
| `SorobanBridge/PoolHost.lean` | 3803 | `poolMutatorFlow_concrete_noop_xfer` (private) | protocol-specific | — | Concrete witness. No SRBL counterpart. |
| `SorobanBridge/PoolHost.lean` | 3837 | `runPoolTrace_concrete_given_source_reads` | protocol-specific | — | Multi-call trace. SRBL drafts cover one call. |
