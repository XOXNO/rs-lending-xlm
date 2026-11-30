# Withdrawal: Aeneas source proof and Soroban boundary

This note records the assurance boundary for the public withdrawal flow.  It
does not award endpoint coverage by itself.

## Proved from the extracted Rust accounting function

`PoolAeneas.Proofs.WithdrawSourceSummary` packages the existing Aeneas proof
of `ops::withdraw::accounting` into `WithdrawSourceSpec` and proves an
exhaustive `WithdrawSourcePath` witness for every successful result.

Within the token-free Pool leg, the proof establishes:

* exact full-close versus partial-withdraw selection;
* floor payout on full close and ceiling share burn on a partial withdrawal;
* requested amount, position, gross payout, remaining shares, fee and net
  transfer bounds;
* the zero-request dust close, preserving the known counterexample to the
  stricter Certora summary;
* exact supply, revenue and cash deltas;
* fee-share bounds and the liquidation-fee split;
* preservation of `PoolInv`, the supply-for-debt guard, indexes, parameters,
  snapshot and all cache fields outside the declared frame;
* representability inferred from a successful result rather than assumed as
  an external invariant.

The proof is generic over every input satisfying `PoolInv` and the configured
decimal bound.  It does not edit or replace generated Aeneas files.

## Still requires Soroban Lean

A complete public Controller withdrawal theorem must additionally prove,
against the pinned linked artifacts and Host model:

1. Controller argument decoding, positive-payment validation and exact first
   error precedence.
2. Account ownership or delegated authorization and the exact authorization
   tree consumed by the invocation.
3. Spoke binding, asset flags, exit usage and post-withdraw risk/health checks.
4. Controller-to-Pool argument serialization and correspondence between the
   exact Pool Wasm export and `ops::withdraw::accounting`.
5. Persistent Pool and Controller storage writes, TTL effects and equality
   outside the reviewed dynamic footprint.
6. SAC/token transfer of exactly `net_transfer`, including token failure and
   resource-failure behavior.
7. Position updates and deletion/Position-NFT lifecycle when a withdrawal
   closes the last position.
8. Exact event payloads and ordering across Controller, Pool and token calls.
9. Child-call commit/rollback and outer transaction rollback for every late
   failure.
10. Exact pinned Wasm hashes, function identity/body and metered native
    correspondence.

Until those obligations are composed through `LinkedArtifact.Satisfies` and
`LinkedLedger.runExport`, this module is source-level accounting evidence and
must receive zero whole-endpoint branch credit.
