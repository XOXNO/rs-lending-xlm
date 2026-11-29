# Supply: Aeneas proof and Soroban boundary

`PoolAeneas.Proofs.SupplyVertical` packages the extracted Pool Supply leg into
one review-facing source theorem. It grants no public-endpoint or production
coverage by itself.

## Proved from extracted Rust

For every successful `ops::supply::apply` execution from a synced `PoolInv`
market with production-valid asset decimals, the theorem proves:

* minted shares are exactly
  `floor(receipt * 10^(27-decimals) * RAY / supply_index)`;
* the floor remainder is nonnegative and strictly below `supply_index`;
* a positive receipt mints a positive number of shares, while zero receipt
  mints zero shares;
* the position and Pool `supplied` total increase by the identical share
  amount;
* Pool cash increases by the exact reported receipt;
* the returned mutation, market index, decimals and committed snapshot are
  exact;
* `PoolInv` and the entry-value ceiling hold after the change;
* all cache fields outside `supplied` and `cash` are unchanged.

The source model also proves the exact first Aeneas result for a negative
amount, a negative incoming position after amount admission, and a backed
market rejection after a successful load. Existing
`supply_apply_rejects_zero_share_receipt` records the extracted zero-share
assertion. `supply_positive_receipt_cannot_round_to_zero` proves that the
mathematical floor cannot be zero under the protocol decimal and index bounds;
overflow or an invalid market is therefore not silently treated as a valid
dust deposit.

The rounding negative control distinguishes floor from ceiling on a concrete
non-divisible input. The exact position/Pool equality makes a missing or
unequal share update incompatible with the theorem type.

## Explicit source-model assumptions

The theorem begins with `ops.synced_market ... = ok c` and `PoolInv c`.
Storage reads, ledger time, TTL, Host writes, budget failures and event emission
are not modeled by this theorem. Aeneas models the commit write as successful.
The `entry.action.amount` is the amount reported to the Pool; the theorem does
not establish that this equals the measured token balance delta.

The theorem is generic over every successful extracted execution. Public
success reachability must come from a linked Wasm execution or a native replay
on the exact release artifact.

## Required linked Wasm/Host obligations

A complete public Supply proof must still establish, on the pinned Controller,
Pool, Position NFT and Price Aggregator artifacts:

1. argument decoding, Position NFT ownership, spoke binding and the exact
   authorization tree;
2. oracle/index reads and risk validation, including exact first-error order;
3. the user-to-Controller token transfer and measured receipt, including
   transfer-fee or balance-delta behavior;
4. the linked Controller-to-Pool invocation and refinement of the compiled
   Pool function to `supply_accounting_vertical_spec`;
5. Controller position/spoke accounting and Pool storage writes, with exact
   frames for unrelated ledger state;
6. emitted events and their order;
7. exact Soroban contract errors, traps and Host resource failures for every
   rejected branch;
8. atomic outer rollback after any late token, child-call, storage or event
   failure;
9. native Protocol 28 replay, artifact hashes and separately metered
   production correspondence for the same Wasm bytes.

Until these obligations are composed through `LinkedArtifact.Satisfies` and
`LinkedLedger.runExport`, this module receives zero whole-endpoint and zero
production-verification credit.
