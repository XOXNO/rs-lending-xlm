# Borrow: Aeneas proof and Soroban boundary

This document is the fail-closed boundary for the user Borrow flow.  It does
not grant endpoint coverage.  It records what follows from the extracted Rust
accounting leg and what still requires exact linked Soroban execution.

## Proved from extracted Rust

`PoolAeneas.Proofs.BorrowVertical` proves the following for every successful
`ops::borrow::accounting` execution from a synced `PoolInv` market with valid
asset decimals:

* the amount is positive, the incoming position is nonnegative and the amount
  does not exceed accounting cash;
* asset-to-Ray rescaling fit is derived from the successful checked operation,
  rather than assumed by the caller;
* minted debt shares are the exact ceiling
  `ceil(amount * 10^(27-decimals) * RAY / borrow_index)` and are positive;
* account debt and Pool borrowed shares rise by the same exact share amount;
* accounting cash falls by the exact borrowed asset amount;
* the returned mutation and snapshot contain the exact committed values;
* fields outside `borrowed` and `cash` are unchanged;
* `PoolInv`, the entry-value ceiling and the utilization/supply guards hold.

The source model also proves exact first-error behavior for negative amount,
negative incoming position, zero amount after a successful load, insufficient
reserves, and propagation of a liquidation-buffer failure.  Aeneas represents
these assertions as `assertionFailure` or the abstract propagated error; this
is not an exact Soroban contract-error claim.

The rounding negative control proves that the specification distinguishes
ceiling from floor for a non-divisible numerator.  The exact `borrowed` and
`cash` equalities likewise make a missing or sign-reversed accounting update
incompatible with the reviewed theorem type.

## Explicit Aeneas assumptions

The theorem starts from `ops.synced_market ... = ok c`.  Storage reads, ledger
time and the Host write performed by `commit` are external models.  Aeneas
models the commit write and relevant events as successful and does not model
Host budget failures.  Token payout is outside the extracted accounting root.

The success theorem is therefore non-vacuous only after a linked execution or
native replay supplies a reachable successful market/load witness.  The exact
source rejection theorems provide reachable failure-side controls but do not
close public endpoint reachability.

## Required Soroban Lean obligations

The public Borrow endpoint remains unverified until Soroban Lean proves all of
the following on the pinned Controller, Pool, Position NFT and Price
Aggregator artifacts:

1. Controller argument decoding, account ownership/authorization and spoke
   binding, including the exact authorization tree.
2. Price and market-index acquisition, conservative risk validation and exact
   first-error precedence before the Pool call.
3. The Controller-to-Pool linked invocation reaches the compiled Borrow
   accounting function with arguments related to the Aeneas values.
4. The compiled Pool function refines the Aeneas Borrow summary for every
   reachable input, including exact trap/contract-error translation.
5. The SAC/token transfer pays the receiver exactly `actual_amount`, with the
   exact authorization and balance changes and no unrelated token mutation.
6. The committed Pool storage, Controller account storage, spoke usage and
   emitted events match the endpoint specification, with an exact frame for
   unrelated state.
7. Any failure after a partial internal mutation rolls the outer transaction
   back to the original ledger, while a success commits all linked effects.
8. Artifact hashes, export/function resolution, resource outcomes and the
   separately metered native replay correspond to the same release artifacts.

Until those obligations are composed through `LinkedArtifact.Satisfies` and
`LinkedLedger.runExport`, this module is source-level accounting evidence and
must receive zero whole-endpoint branch credit.
