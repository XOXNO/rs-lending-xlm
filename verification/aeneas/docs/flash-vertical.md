# Flash-loan verification boundary

This note separates the source-level Aeneas proof from the linked Soroban
execution proof. Neither side receives whole-endpoint credit on its own.

## Proved from extracted Rust

`PoolAeneas.Proofs.flash_terms_finalize_vertical_spec` composes the generated
semantics of `ops::flash::{terms, book_fee, finalize}`. For every valid market,
positive principal, admitted fee rate, and successful extracted execution it
proves:

* the exact half-up fee, including the minimum-one rule for a positive rate;
* exact total repayment and expected pool balances;
* balance conservation across the arithmetic model;
* exact cash, revenue, and supplied-share increases;
* floor rounding of fee shares and the exact remainder bound;
* unchanged borrowed shares and both indexes;
* the entry ceiling for both supply and debt;
* `PoolInv`, `ValueCeil`, and the complete cache frame condition.

`flash_terms_exact_or_overflow` separately classifies the three checked-i128
failure sites in implementation order. `flash_positive_rate_charges_positive_fee`
and `flash_zero_rate_stays_zero` are negative controls for the fee branches.

These proofs start at typed Rust values. Aeneas represents a panic as a shared
abort class, so they do not establish the Soroban contract error code.

## Not extracted

The deployed `Pool::flash_loan` calls `ops::flash::apply`. The extraction does
not include `apply`, the token client, the receiver callback, the live balance
checks, or `transfer_from`. It also models storage commit and event publication
as successful opaque operations. The Controller flash-loan wrapper is not part
of this Pool extraction.

## Required Soroban Lean proof

A whole public flash-loan theorem must additionally compose the exact pinned
Controller, Pool, token, and receiver behavior and prove this order:

1. Controller pause and caller-authorization checks.
2. Positive amount, active hub, and Wasm-receiver checks.
3. Flash-guard storage creation and its success cleanup or outer rollback.
4. The exact owner-authorized Controller-to-Pool call tree.
5. Pool market renewal, flash-loan-enabled guard, and cash-reserve guard.
6. Live token balance read and the Aeneas `terms` refinement.
7. Pool-to-receiver principal transfer and exact post-payout balance.
8. Linked `execute_flash_loan` callback with the exact arguments.
9. No illicit pool-balance change during the callback.
10. Allowance check, `transfer_from`, and exact principal-plus-fee recovery.
11. The Aeneas `finalize` refinement, persistent market write, and market event.
12. The Controller `FlashLoanEvent`, exact return value, and complete frame.

Every rejection must prove the first failing check and exact contract error.
Every failure after payout must prove outer transaction rollback across all
linked contracts, token balances, storage, authorization consumption, and
events. Resource exhaustion and malformed callback results remain explicit
Soroban outcomes. The final theorem must be bound to the exact artifact hashes
and export ABIs through `LinkedArtifact.Satisfies`; native replay and metering
correspondence are separate gates.
