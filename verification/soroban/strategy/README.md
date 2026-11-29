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
by this Pool leg and the stated before-and-after observations. The input balance after the calculated refund equals the pre-router
balance less this invocation's funding. Establishing exact router and
refund effects on chain remains open.

### Compiled swap output guard

The [Controller swap output proof](SwapGuard.lean) follows the released
scratch loads and signed comparison after the balance-delta helper.
The actual guard accepts a strictly positive measured output. A zero or
negative output reaches `NoSwapOutput` (502) and preserves the current
Host and Wasm state through the trap. The caller must establish the
output balance reads and delta words. Full outer rollback after earlier
strategy effects remains open.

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
