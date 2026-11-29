# Strategy verification

Strategy proofs compose the linked Pool and Controller lending proofs. Each
export must account for intermediate token balances, authorize the exact
callee invocation, and carry its result into final solvency or outer rollback.

| Controller export | Execution to connect |
| --- | --- |
| `multiply` | Fund from the Pool, convert the debt and any initial payment when required, and supply the received collateral. |
| `swap_debt` | Borrow the replacement debt, swap the funding, repay the original debt, and refund any excess. |
| `swap_collateral` | Withdraw collateral, swap it, and redeposit the measured output. |
| `repay_debt_with_collateral` | Net same-market positions through Pool settlement or withdraw, swap, and repay across markets. Prove the debt-free condition for full close. |
| `flash_position` | Fund a receiver callback, measure collateral against minimums, refund listed surpluses, and finalize the position. |
| `flash_loan` | Link the Pool loan, receiver callback, and recovery of principal and fee. |
| `migrate_from_blend` | Borrow within the supplied caps, settle Blend debt, repay unused funding, and deposit the swept collateral and supply. |

At a swap, the Controller authorizes one exact token transfer to the
configured router. It measures input spend, refunds unused input, and takes
the output from its balance increase. Reuse the linked Host, authorization,
and token proofs for this boundary. Pin the router, callback, and Blend
artifacts for a concrete replay, or state and discharge each external
callee's behavioral assumptions. The strict release inventory includes
Pool `create_strategy`, `net_settle`, and `flash_loan`.

## Checked funding and swap arithmetic

The extracted [Pool strategy accounting theorem](../../aeneas/lean/PoolAeneas/Proofs/Legs2.lean)
proves the gross debt-share mint, fee, cash debit, and funded amount.
The [funding and swap theorem](../../aeneas/lean/PoolAeneas/Proofs/StrategySwap.lean)
uses that actual extracted result to prove that the fee, measured input
spend, and unused-input refund sum to the gross funding amount. The Pool
cash debit equals the spend plus the refund, and the admitted output is the
positive Controller balance increase. This theorem assumes one swap funded
by this Pool leg and the stated before-and-after observations. The input
balance after the calculated refund equals the pre-router balance less
this invocation's funding.

The same file now composes the funding theorem with extracted repayment
accounting for the distinct-token `swap_debt` path. When the old market
receives the measured swap output in full, its cash increases by the
amount kept. A full payoff burns all old debt shares and returns any
excess. A partial repayment keeps the entire output and burns shares
with the existing floor rule. Exact transfer effects, Controller position
merges and final risk checks define the boundary for the linked proof.

The distinct-token `swap_collateral` theorem composes a normal withdrawal
with measured swap output and a destination supply. It proves that the old
Pool's debit funds the spend and refund, the new Pool's cash increases by
the measured output, and the deposit mints positive floor-rounded shares.
At the withdrawal's full-close threshold, the old shares clear and the
spend and refund sum to the floor value. This theorem assumes both token
receipts match the corresponding accounting amounts.

### Compiled swap output guard

The [Controller swap output proof](SwapGuard.lean) follows the released
scratch loads and signed comparison after the balance-delta helper.
The actual guard accepts a strictly positive measured output. A zero or
negative output reaches `NoSwapOutput` (502) and preserves the current
Host and Wasm state through the trap. The caller must establish the
output balance reads and delta words. A second theorem follows the
compiled input guard from the reached limb comparisons. An input balance
increase reaches `RouterOverspend` (501).

### Pinned `swap_debt` replay

The full runner builds a test-only router and calls the pinned Controller
`swap_debt` export. The same Wasm and fixture execute on the enforcing
native Host and in Soroban Lean. The router transfers issued Stellar assets
and reports an output amount different from the actual transfer.

- Full refinance clears the old debt and refunds the excess output.
- Partial refinance applies the entire measured output to the old debt.
- Zero actual output returns `NoSwapOutput` (502) and rolls back the
  earlier funding and swap effects, with no committed events.
- A refinance with insufficient collateral returns `InsufficientCollateral`
  (100). The native trace shows a discarded Pool return with the full
  repayment amount and zero remaining debt shares. The transaction rolls
  back both Pool legs, the swap, and refunds.

The success cases check the new debt, refunds, Controller reserves and
both Pool cash changes. The Lean replay compares projected storage,
lifetimes, trustlines and committed events against the native snapshots.
These fixtures use the locally built router. The broader production claim
also requires a whole-export theorem and correspondence with the deployed
router and metered Host.

### Pool payout and same-market settlement

The [released Pool funding payout proof](PoolStrategy.lean) follows the
reached `create_strategy` action block into the shared linked payout.
For an eligible funded issued asset and authorized trustline, it proves
the exact debit, credit, transfer event and return to the fee-event
guard. Connecting owner authorization and the extracted fee math to
that reached frame remains open.

The [extracted same-market settlement theorem](../../aeneas/lean/PoolAeneas/Proofs/Legs2.lean)
gives the exact decrease in both share balances with Pool cash
preserved. The compiled `repay_debt_with_collateral` dispatch and
return path still need to connect to that result.


### Pinned flash loan replay

The enforcing native Host and linked Lean run the Controller and Pool
Wasm with a locally compiled receiver. A one-unit principal with a
positive fee rate charges a one-unit minimum fee. The replay checks cash,
revenue shares, token balances, allowance, events, and guard cleanup.
If the receiver approves one unit less than principal plus fee, the Pool
returns contract error 402 and the outer transaction restores the ledger.

The [extracted fee proofs](../../aeneas/lean/PoolAeneas/Proofs/Flash.lean)
cover half-up fee rounding and the exact floor-rounded revenue shares,
capped by signed i128 capacity. The compiled settlement path and general
callback behavior still need symbolic composition.


### Pinned flash position replay

The fee-free path lends one ETH to a compiled fixture receiver, measures
its 3,000 USDC return, deposits that collateral, and commits the new
position to the source account. Both replays check the exact market and
token deltas, ownership and events. Setting the requested collateral
minimum one unit higher returns error 504 after the callback has returned
and rolls back the debt, token transfers and provisional position.

### Pinned collateral strategy and Blend migration replays

The full candidate runner compares native Host snapshots with linked Lean
execution for these concrete Protocol 28 source-account cases.

| Path | Successful invocation | Rejection and rollback |
| --- | --- | --- |
| `multiply` | Books the origination fee, measures the collateral received, and opens the position. | Final solvency fails after the Pool accepts the collateral. |
| `swap_collateral` | Closes the original collateral position, deposits the measured output, and refunds unused input. | The post-swap solvency check fails. |
| Collateral repayment across markets | Repays the debt, refunds excess output, and closes the position. | Closing fails when debt remains after repayment. |
| Collateral repayment within one market | Burns matching Pool, account, and spoke shares while preserving cash and token balances. | Rejects nonempty route input and rejects a close after partial settlement leaves debt. |
| `migrate_from_blend` | Sweeps collateral from the pinned Blend v2 pool, books lending shares, and mints the position NFT. | Rejects empty requests and restores both ledgers when the spoke cap fails after the sweep. |

The strategy fixtures use the supplied mock oracle and, for cross-market swaps,
the locally compiled test router. The Blend path uses the real Blend v2 pool
Wasm and a compiled backstop fixture. Quantified authorization, financial
conversion, and endpoint composition remain in the proof inventory.
