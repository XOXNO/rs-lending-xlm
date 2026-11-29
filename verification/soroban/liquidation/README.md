# Liquidation verification

The Protocol 28 fixture runs the hash-pinned v2.1.0 Controller, Pool,
Position NFT, and Price Aggregator. The borrower supplies USDC and borrows
ETH. A Wasm oracle fixture lowers the collateral price so the position can
be liquidated. The native enforcing Host and Lean compare committed ledger
entries, TTLs, exact return or error, and ordered events.

| Case | Checked result |
| --- | --- |
| `Transfer` | Repays 1 ETH and pays 4,176 USDC net collateral. Returns zero. Checks borrower and Pool debt, collateral, cash, fees, spoke usage, and token balances. |
| `Credit(0)` | Repays 1 ETH and delivers net supply shares to new account 2 on the same spoke. The liquidator owns its Position NFT. Collateral token balances and Pool collateral cash stay at their starting values. |
| Late payment denial | The missing debt-token authorization returns `Auth/InvalidAction` after a provisional Position NFT mint. The native test observes the reverted mint. Both replays check ledger rollback and zero committed events. |

## Checked public entry

[`LiquidationEntry.lean`](LiquidationEntry.lean) proves that the released
Controller export allocates scratch space, checks the caller's address
tag, preserves the original seizure-mode word, and calls the shared
account decoder. Inline and object-backed account IDs resume the same
public frame with the exact U64 and success flag in scratch memory.
The proof assumes a valid caller and account representation, room for
the locals, and writable scratch. Mode decoding and authorization
follow this trace.

Run the [shared release checks](../README.md#run-the-release-checks) to
regenerate the snapshots and replay both modes. The tests start from
concrete ledger states with source-account authorization and the fixture
oracle. The remaining proof obligations include existing credit receivers,
health and pricing boundaries, measured receipt and fee rounding, dust
and bad-debt handling, and export-to-commit correctness for both modes.
