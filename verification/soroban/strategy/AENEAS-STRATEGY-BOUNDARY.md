# Aeneas strategy boundary

`PoolAeneas.Proofs.StrategyUserFlows` is the typed financial layer for the
user-facing strategy endpoints. It is deliberately independent of Wasm
memory offsets and Soroban SDK object encodings.

## Proved in extracted Rust semantics

| Flow | Aeneas result |
| --- | --- |
| Ordinary `borrow` | The amount is positive, reserve-bounded, and representable after asset-to-RAY scaling. Successful extracted execution itself proves representability; callers do not assume the conversion fits. Debt shares use ceiling rounding and are positive. Account debt and Pool debt increase by the same shares, Pool cash decreases by the exact borrowed amount, custody is conserved, and account/Pool debt reconciliation is preserved. |
| Pool `create_strategy` / Controller funding | Gross amount is positive and representable in signed i128 after asset-to-RAY scaling. Successful extracted execution itself proves representability; callers do not assume the conversion fits. Debt shares use ceiling rounding. The origination fee uses exact half-up rounding with the one-unit minimum. Fee shares use floor rounding and are capped by signed share headroom. Debt, supply, revenue, and cash deltas are exact; Pool custody and the non-revenue supply claim are conserved. |
| `multiply` | The funding leg above composes with measured router input spend/refund and a destination supply. Its funding-fit bound is derived from successful extracted execution, not supplied by the caller. Spend plus refund plus fee equals gross funding. Source Pool cash plus spend/refund equals prior cash. Positive measured output mints positive floor-rounded destination shares and raises destination cash by exactly the observed output. |
| `swap_debt` | The new-debt Pool funding, measured input spend/refund, and old-debt Pool repayment conserve both assets. Full repayment clears debt at its ceil-valued amount; partial repayment burns debt shares with floor rounding. |
| `swap_collateral` | Withdrawal and measured swap conserve the source asset. Full withdrawal returns the floor-valued collateral claim. Destination supply mints positive floor-rounded shares and raises cash by exactly the measured output. |
| `repay_debt_with_collateral`, distinct markets | Withdrawal, measured swap, refund, repayment, and overpayment conserve both assets. Source supply burns use the specified ceil rule for partial withdrawal; destination debt burns use the specified floor rule for partial repayment. Both Pool invariants and exact cash/share/revenue deltas are preserved. |
| `repay_debt_with_collateral`, same market | `net_settle` preserves cash and revenue, burns supply and debt using conservative floor/ceil valuations, and preserves account/Pool/spoke reconciliation while leaving unrelated rows and spokes unchanged. |
| `flash_position` Pool funding and one collateral leg | Successful fee-free strategy accounting proves the gross amount is representable, mints positive ceiling-rounded debt shares, sets `amount_received` to the entire gross amount, debits Pool cash by exactly that amount, changes neither revenue nor supplied shares, preserves Pool/account debt reconciliation, and leaves the market inside the entry-value ceiling. Given an explicit positive callback receipt that is supplied in full, the per-collateral composition mints positive floor-rounded supply shares, credits exact destination cash, preserves Pool/account supply reconciliation, retains the exact cache frame, and leaves the destination market inside its value ceiling. |

## Soroban Lean-only obligations

The Aeneas theorems do not claim that the pinned release Wasm executes these
typed operations. Whole-endpoint credit remains closed until the linked Wasm
proofs discharge every item below.

1. Public admission and authorization

   - Exact ABI decode, pause check, source-account caller authorization, and
     owner-or-delegate authorization.
   - Exact authorization tree for each Pool, router, token, Position NFT,
     receiver, and Blend child call, including nonce consumption and rollback.

2. Typed-operation refinement

   - The f400/f410/f421/f422 Controller calls must be connected to the exact
     typed `PoolAction`, `PoolSupplyEntry`, `PoolWithdrawEntry`,
     `PoolNetSettleEntry`, and repayment values consumed by the Aeneas proofs.
   - The Pool f131/f155 and ordinary supply/withdraw/repay exports must return
     the exact typed outcomes subsequently decoded by the Controller.
   - Every i128/RAY limb, tag, map key, account id, market id, action code, and
     close flag must be shown equal at the Wasm/Aeneas boundary.

3. Router and token behavior

   - The configured router receives only the authorized input allowance and
     the route bytes supplied by the user.
   - Pre/post SAC balance reads are the actual Controller balances for the
     correct assets. Input growth reaches error 501; nonpositive output reaches
     error 502; subtraction and representability failures reach their exact
     first errors.
   - Refunds, Pool receipts, and destination deposits transfer the exact
     amounts used by the Aeneas equations. External router behavior remains an
     explicit assumption unless its artifact is pinned and linked.

4. Controller state and events

   - Returned Pool positions are merged into the same account and spoke whose
     prior positions entered the typed theorem.
   - Account positions, spoke usage, Pool state, Position NFT ownership,
     delegates, approvals, TTLs, and flash guards have exact write footprints.
   - Event topics, data, order, and contract ids match the successful flow;
     rejected flows commit no ordinary events.

5. Final risk and close behavior

   - Oracle reads and admitted prices are explicit and are consumed by the
     final health check with the same account state produced by the financial
     legs.
   - A requested close withdraws all remaining supply only after debt is empty.
     Residual debt reaches error 122 before any close withdrawal commits.
   - Late risk rejection after Pool/token effects returns the exact contract
     error and restores every linked ledger, event list, and authorization
     nonce through the outer transaction boundary.

6. Artifact and production claims

   - Controller SHA-256:
     `53e90a0ce808f290dd33cc617e4256c813f8652112e8055c45d3eed95e4cca1b`.
   - Pool SHA-256:
     `808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928`.
   - Each whole-flow theorem needs its exact checker, kernel/axiom audit, and
     enforcing native replay on those hashes.
   - Metered Protocol 28 production correspondence remains a separate gate;
     neither Aeneas extraction nor unmetered linked replay proves it.

## Focused validation

The new typed module was elaborated directly and then included in the Pool
root axiom audit. The full linked/native/global replay was intentionally not
run in this checkpoint.

```text
LEAN_PATH=/private/tmp/lending-proof-pr293/verification/aeneas/lean/.lake/build/lib/lean \
  lake env lean PoolAeneas/Proofs/StrategyUserFlows.lean

LEAN_PATH=/private/tmp/lending-aeneas-strategy-rootcheck:\
/private/tmp/lending-proof-pr293/verification/aeneas/lean/.lake/build/lib/lean \
  lake env lean PoolAeneas.lean

PoolAeneas: 3529 declarations audited; axioms used:
[propext, Quot.sound, Classical.choice]
```
