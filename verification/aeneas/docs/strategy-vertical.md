# Strategy flows: Aeneas proof and Soroban boundary

`PoolAeneas.Proofs.StrategyVertical` composes the extracted Pool accounting
proofs used by multiply, swap debt, swap collateral and repay debt with
collateral. It is source-level evidence only and grants zero public-endpoint or
production credit.

## Proved from extracted Rust

For fee-charging strategy origination, the module proves:

* successful execution itself establishes that gross asset-to-Ray scaling is
  representable;
* debt shares are the exact ceiling and are strictly positive;
* the token fee is the exact half-up amount with the production one-unit
  minimum at a positive rate;
* fee shares are the exact floor, capped at signed supply headroom;
* debt position and Pool borrowed shares increase by the identical amount;
* booked fee shares increase Pool revenue and supplied shares identically;
* the returned amount is gross, the funded amount is gross minus fee, and
  Pool cash decreases by exactly that funded amount;
* `PoolInv`, the entry-value ceiling and the complete cache frame hold.

The three distinct-asset composition theorems remove caller-supplied fit
premises by deriving them from successful strategy, withdrawal and repayment
executions. They preserve the existing exact full/partial rounding branches,
spend/refund/output conservation, cash/share equalities, Pool invariants and
unchanged-field frames for:

* `swap_debt`: fee-charging strategy funding followed by repayment;
* `swap_collateral`: withdrawal followed by supply;
* `repay_debt_with_collateral`: withdrawal followed by repayment.

The same-asset theorem reuses `net_settle_reconciles_one_position`: cash and
revenue are unchanged, the returned account deltas reconcile with Pool market
and spoke usage totals, and every unrelated account row and spoke is unchanged.

Exact source-level rejection theorems cover negative amount, negative incoming
position, renewal failure after validation, and fee-computation failure after
renewal. A half-up-versus-floor negative control prevents the strategy fee
rounding direction from being weakened silently.

## Explicit assumptions and limits

`StrategySwapBalances.Admitted` and each `receivedInFull` equality are explicit
Controller/token observations. The Aeneas model does not prove the router call,
input refund, output transfer or balance measurements. Likewise, the same-asset
reconciliation theorem assumes the Controller commits the returned position
and spoke deltas; it does not prove Controller branch selection or writes.

Storage reads, ledger time, TTL, Host budgets and persistent writes are
external models at this layer. Pool commit is modeled as successful.

## Required linked Wasm/Host obligations

Public endpoint verification still requires the exact pinned Controller, Pool,
Position NFT, Price Aggregator, router and token executions to prove:

1. argument decoding, Position NFT ownership, spoke binding, roles and exact
   authorization trees;
2. oracle/index acquisition, pre- and post-strategy health checks and exact
   first-error precedence;
3. exact route decoding, allowlisting and router invocation;
4. measured input spend, unused-input refund, positive output receipt and all
   SAC/token balance and allowance effects;
5. linked Controller-to-Pool invocations and refinement of the compiled Pool
   functions to these source summaries;
6. Controller position, spoke usage and Pool storage writes with exact frames;
7. events and their order;
8. exact Soroban errors, traps, child-call failures and Host resource failures;
9. atomic outer rollback after any late router, token, Pool, storage or event
   failure;
10. exact artifact hashes, native Protocol 28 replay and separately metered
    production correspondence for the same Wasm bytes.

Until those obligations are composed through `LinkedArtifact.Satisfies` and
`LinkedLedger.runExport`, all four flows retain zero whole-endpoint and zero
production-verification credit.
