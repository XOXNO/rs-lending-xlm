# Controller money and risk flows at v2.1.0

Source: immutable `v2.1.0` (`72879c09`). This matrix traces the public
[`Controller` entry points](../../contracts/controller/src/lib.rs) into their
position and strategy helpers. `a` is a native token amount (RAW, with the
asset's decimal count), `s` and `d` are RAY scaled supply and debt shares,
`Is` and `Ib` are RAY market indexes, `p` is a WAD price, and USD values and
the unitless health factor are WAD scaled. The [Pool flow matrix](POOL_FLOWS.md)
supplies the Pool side of each transition.

## Shared risk calculation and gates

[`risk/totals.rs`](../../contracts/controller/src/risk/totals.rs) loads prices
and indexes for both position maps. Each supply leg's `s × Is` and debt leg's
`d × Ib` are valued at `p`. Total collateral is rounded half up. LTV and
liquidation-threshold collateral start with **floored** supply USD, then apply
the stored BPS rate with another floor; the effective LTV is
`min(stored LTV, stored threshold)`. Debt USD is **ceiled** per leg. Health
factor is `floor(weighted collateral / debt)` at WAD scale, saturating at
`i128::MAX` and using that value when debt is zero.
[`require_post_pool_risk_gates`](../../contracts/controller/src/risk/validation.rs)
requires LTV collateral ≥ debt, HF ≥ 1 WAD, the configured minimum collateral,
and the whole-unit floor for sub-3-decimal collateral. These directions make
the borrow and withdrawal gates conservative at a fixed valid price/index.
`ControllerAeneas/Proofs/{Value,Totals}.lean` proves the extracted valuation
arithmetic under nonnegative raw positions, valid indexes/prices, fit bounds,
and modeled map/cache assumptions. It does not prove that the public flow
supplies those premises or that oracle and Pool reads are coherent.

| Public flow | Token, share and risk sequence | Safety statement and proof boundary |
| --- | --- | --- |
| `supply` | Aggregate duplicate positive RAW payments; measure each transfer **to Pool**; Pool mints floor-scaled `s`; merge returned shares and index, restamp stored risk tuple, update spoke usage, persist account. | New claim at the returned index cannot exceed measured payment. A new leg on an indebted account must have a live price. Pool supply arithmetic and Controller risk primitives are proved conditionally; token receipt, cross-contract result and account/storage merge are not one Lean theorem. See [`positions/supply.rs`](../../contracts/controller/src/positions/supply.rs). |
| `withdraw` | Aggregate RAW requests; Pool burns ceil-scaled shares for a partial exit or all shares for full exit, pays actual native tokens; Controller merges returned supply shares, then checks post-pool LTV/HF and persists. | An insolvent post-state aborts the transaction. Gross request and actual payout may differ on full close; risk must use the returned share state. Pool burn math is proved conditionally; payout, late revert/rollback and persistent account correspondence remain host obligations. See [`positions/supply.rs`](../../contracts/controller/src/positions/supply.rs). |
| `borrow` | Aggregate RAW borrows; Pool sends native tokens and mints ceil-scaled `d`; Controller merges debt and indexes, restamps listed supply LTV if needed, then checks post-pool LTV/HF and persists both sides when restamped. | Debt charged at the returned index is at least the requested amount; a failed late risk check must roll back Pool payout and writes. The extracted risk and Pool primitives are conditional; there is no public borrow transaction proof. See [`positions/debt.rs`](../../contracts/controller/src/positions/debt.rs). |
| `repay` | Anyone may pay; aggregate positive RAW offers, measure Pool receipts, burn debt shares using Pool's floor partial or full-close rule, refund excess to payer, merge debt rows and spoke usage. | Debt erased cannot exceed measured funding at token precision; full close uses ceiled owed tokens. Pool repayment proof covers in-memory arithmetic, not the measured transfer/refund and Controller persistence. See [`positions/debt.rs`](../../contracts/controller/src/positions/debt.rs). |
| Same-market `repay_debt_with_collateral` | For matching hub asset, call Pool `net_settle` on the account's supply and debt shares; merge both returned rows. No token transfer or swap occurs. | Conservative Pool supply burn/debt burn must not erase more debt value than the supply claim surrendered. The Pool net-settle theorem assumes the account rows and market totals correspond; Controller merge and spoke storage remain a link. See [`strategies/legs.rs`](../../contracts/controller/src/strategies/legs.rs). |
| Cross-market `repay_debt_with_collateral` | Withdraw supply to Controller custody, measure receipt, swap, transfer measured debt token output to Pool, repay and refund excess; optional full close withdraws remaining collateral only after debt is gone. | The composed swap rate and measured receipts determine actual debt retired. Pool and risk arithmetic do not prove router output, token behavior or rollback; final risk is checked after the sequence. See [`strategies/repay_debt_with_collateral.rs`](../../contracts/controller/src/strategies/repay_debt_with_collateral.rs). |
| `liquidate`, plan | Require HF < 1; compute bonus from stored supply BPS and curve; normalize offered debt RAW into repayment USD WAD, cap or refund overoffers, then allocate seizure across collateral using USD/WAD and share/RAY conversions. | Repayment and seizure must obey the configured bonus, held-share and fee bounds. The release tag's `seize_all` test allows one native unit **per debt leg** without a USD cap; see [F-01](FINDINGS.md). `RepayPlan`, `Curve`, `SeizeBonus` and `Seizure` prove conditional arithmetic, not the entire public branch. See [`positions/liquidation/plan.rs`](../../contracts/controller/src/positions/liquidation/plan.rs). |
| `liquidate`, apply | Transfer offered debt to Pool and use actual receipts; scale planned seizure down if underdelivered. `Transfer` withdraws native collateral net of fee; `Credit` moves net supply shares to another eligible account. Update both accounts and check dust-gated residual bad debt. | The planned USD value must be reconciled with received debt and actual collateral delivery. `Apply.lean` covers a partial-close receipt loop (`offered=None`) with a nonnegative receipt premise; full-close offers, token effects, Pool operations, persistence and rollback are unproved. See [`positions/liquidation/mod.rs`](../../contracts/controller/src/positions/liquidation/mod.rs). |
| `clean_bad_debt` / owner `force_socialize_bad_debt` | Revalue account; permissionless cleanup requires insolvency and collateral at/below dust cap, owner force path requires insolvency. Pool reclassifies remaining supply as revenue and writes debt off through supply index; Controller removes usage rows, account and NFT. | Never socialize solvent debt. Repeated losses at an ordinary 95% max utilization can reach the Pool's `RAY/1000` index floor and leave claims above backing. This is the documented [ADR-0012](../../docs/explanation/decisions.md#adr-0012) trade-off; recapitalization, not the index write-down, restores backing. The extracted Pool proof covers the formula, not all cross-contract state effects. See [`positions/liquidation/mod.rs`](../../contracts/controller/src/positions/liquidation/mod.rs). |
| `flash_loan` | Pool sends principal to receiver and invokes callback; repayment plus BPS fee must be back in Pool before success. | Principal and fee conservation depend on actual token balances and callback/host atomicity; the Pool fee arithmetic is conditional and callback execution is outside Aeneas. See [`strategies/flash_loan.rs`](../../contracts/controller/src/strategies/flash_loan.rs). |
| `flash_position` / `multiply` | Borrow into Controller, compare measured receipt with Pool report, forward or swap debt, measure collateral returns and deposit, then check final risk. Multiply also measures any initial payment and may convert it before the main swap. | Final collateral must back the new debt at the actual output amount. Contract callbacks, swaps, fee/receipt transfer paths and rollback are outside the extracted Controller arithmetic. See [`strategies/flash_position.rs`](../../contracts/controller/src/strategies/flash_position.rs). |
| `swap_debt` / `swap_collateral` / `migrate_from_blend` | Compose borrow, measured swap or external Blend withdrawal, repay/deposit/withdraw, and refunds; persist the resulting account only after final risk gates. | Each leg must use its measured native token result, then RAY shares and WAD risk values must reflect the same final state. The individual Pool and valuation proofs do not establish the external router/Blend exchange rate or multi-call transaction conservation. See [`strategies/`](../../contracts/controller/src/strategies). |
| Spoke caps and restamping | On each entry, add returned RAY shares to buffered spoke usage and compare with `calculate_scaled_cap(RAW cap, decimals, index)`; exits subtract shares. Governance changes may restamp stored LTV/threshold/bonus/fee subject to the 1.05 HF gate when a new tuple favors liquidators. | A cap check is only as current as its returned Pool index and persisted usage row. LTV used for borrowing is clamped under stored threshold, including stale tuples. Extracted math and selected stand-ins cover pieces, but host storage, governance timing and complete public flow are not proved. See [`spoke_usage.rs`](../../contracts/controller/src/spoke_usage.rs), [`risk/params.rs`](../../contracts/controller/src/risk/params.rs). |

## Release proof boundary

The v2.1.0 Aeneas tree was introduced after v1.1.0. Its Controller roots
cover selected math and account-plan helpers; `FunsExternal.lean` leaves
prices/indexes, measured token receipts, Pool calls, account writes and cleanup
opaque. `RepayPlan.lean` proves `seize_all → insolvent` on the tag; the
health-after plan theorem assumes `seize_all = false`, and the partial receipt
theorem does not cover `offered=Some` full closes. The [host model inventory]
(PROOF_BOUNDARIES.md) records each trusted boundary. No arithmetic theorem
alone establishes a public Controller accounting invariant.
