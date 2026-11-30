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
| `Credit(2)` | Reuses an existing Normal-mode account on the same spoke. Returns 2, retains its NFT owner, and adds 4,176 units to its existing 25-unit USDC share position at the fixture's supply index of `RAY`. No collateral tokens move and Pool collateral cash stays unchanged. |
| `Credit(3)` | The existing account is on a different spoke. Returns `SpokeMismatch` (310) with the full ledger and TTLs preserved and no committed events. Both requests grant the same debt-token transfer. |
| Late payment denial | The missing debt-token authorization returns `Auth/InvalidAction` after a provisional Position NFT mint. The native test observes the reverted mint. Both replays check ledger rollback and zero committed events. |

## Checked public entry

[`LiquidationEntry.lean`](LiquidationEntry.lean) proves that the released
Controller export allocates scratch space, checks the caller's address
tag, preserves the original seizure-mode word, and calls the shared
account decoder. Inline and object-backed account IDs resume the same
public frame with the exact U64 and success flag in scratch memory.
The proof assumes a valid caller and account representation, room for
the locals, and writable scratch. The next checked trace enters the real
mode decoder with the original mode word. After successful decoding, the
caller loads the discriminant and receiver ID. The checked selector sends
tag zero to Transfer and tag one to Credit. The decoder's internal symbol
checks and the intervening authorization and setup remain open.

## Existing credit receiver guard

[`CreditReceiver.lean`](CreditReceiver.lean) checks the released nonzero
`Credit` call site and its receiver helper. For a distinct receiver ID,
the helper enters the real account loader. From the loaded account, the
guard returns a same-spoke receiver in Normal mode to its caller, where
owner or delegate authorization follows. A different spoke traps with
contract error 310 before mode and authorization checks. This symbolic
proof assumes the loader has prepared the receiver's scratch record.
The replays exercise the complete public invocation for both cases.

Run the [shared release checks](../README.md#run-the-release-checks) to
regenerate the snapshots and replay both modes. The tests start from
concrete ledger states with source-account authorization and the fixture
oracle. In the extracted [share-credit proof](../../aeneas/lean/ControllerAeneas/Proofs/Apply.lean),
nonempty share-credit application can succeed only if the two supplied
account records have the same spoke. The remaining obligations include
connecting account loading, receiver authorization, and the checked
mode paths to the exported Wasm, health and pricing boundaries, measured receipt and fee rounding, dust
and bad-debt handling, and export-to-commit correctness for both modes.
