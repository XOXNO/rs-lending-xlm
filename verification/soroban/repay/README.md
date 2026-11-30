# Repay verification

The native fixture executes the Controller, Pool, and Position NFT from the
hash-pinned `v2.1.0` release on a Protocol 28 host. It initializes a position
with two debts and uses a separate source account to repay the position's debt
through the native Stellar Asset Contract.

- An authorized partial repayment reduces Controller and Pool debt shares and
  spoke usage by the same amount. The Pool credits accounting cash and
  receives the same number of tokens.
- An overpayment clears the market debt and refunds the excess to the payer.
  An exact payoff then clears the remaining debt. Both preserve collateral
  and Position NFT ownership.
- A bulk repayment folds two payments for one market into the authorized
  transfer total while repaying a second market in the same invocation.
  The native test checks the debt-share burn, Pool market totals and cash,
  spoke usage, and token balances for both markets.
- Empty, zero, negative, overflowing, and wrong-market payments return their
  exact errors and preserve the ledger, TTLs, and committed events.
- A rejected two-market repayment runs the first token transfer before the
  host denies the second for missing authorization. The rejected invocation
  preserves ledger entries and TTLs and commits no events.

## Released Controller entry

`ControllerRepayEntry.lean` follows the public export through the shared
account decoder. It checks inline and object-backed U64 IDs and the exact
scratch result in the resumed Controller frame. The proof assumes an
Address-tagged caller and sufficient scratch space. The checked entry
traps on a malformed caller tag before invoking the decoder. The next
checked trace reads the decoded ID and checks the payment vector tag.
A Vec tag reaches the caller authorization helper. A different tag traps
with unchanged Host state. Vector contents and accounting remain open.

## Released Pool refund proofs

`PoolRepayCheck.lean` checks the Pool artifact's SHA-256, loads it under
Protocol 28, and checks the shared owner gate and refund call site in the
released `repay` loop. `PoolRepayRefund.lean` checks that loop, and the
[shared Pool payout proof](../shared/PoolPayout.lean) checks the helper it uses.

- `poolRepayRefundOperandsFromLoop` locates the refund call in the decoded
  batch loop of `repay` (`f161`). Starting at the reached call site, it
  loads the asset from market-record offset `528`, reads the payer from
  parameter `0`, and reads the low and high refund limbs from locals `18`
  and `19`. The VM reaches `f57` with the operands in Wasm stack order and
  preserves the rest of the frame and host state.
- `poolRepayLoopPaysTrustline` connects those operand loads to the shared
  issued-asset payout and resumes the actual repay continuation. It assumes
  the refund site has been reached and the ledger admits the payout.
- A refund with zero in both amount limbs returns from the refund helper
  without a token call and preserves the VM instance and host state.
- For nonzero, nonnegative limbs, `positivePayoutPassesCurrentPool`
  follows `f57` through its sign and zero guards and the `x/7` host import.
  The current Pool address is allocated in the object table, and the VM
  reaches the call to `f58` with the asset, that Pool address, the payer,
  and both amount limbs on the stack.
- The inner copy loop reads three eight-byte words at the source scratch
  pointer and writes them in order to the vector's scratch range. It
  completes with the same host state and caller stack.
- After the copy loop, the released helper packs the scratch pointer and
  length and calls `v/g`. The three guest-memory words decode to the Pool
  sender, payer, and signed amount. The vector helper allocates a fresh
  argument vector and returns it to the token-call instruction.
- Once the token address and refund argument vector are encoded, the
  forwarding wrapper dispatches exactly
  `transfer(pool, payer, amount)` through the Soroban Lean linked host. The
  VM result follows the actual child evaluator, including its trap or the
  encoded returned value and state.
- From the call instruction with those operands ready, the wrapper enters
  the linked call and checks the returned low-byte tag. A Void tag resumes
  the caller with its previous locals, code, and remaining stack. A different
  tag traps with `unreachable`, and a child trap skips the tag test. The
  theorem describes the host state and VM memory at the trap boundary,
  before any rollback by an enclosing invocation.

`payoutFromScratch` composes the copy loop, vector construction,
token dispatch, and wrapper return in one VM trace. It follows the actual
child response. The proof starts with the sender, payer, and encoded
amount in the source scratch slots.

[`PoolPayoutAmount.lean`](../shared/PoolPayoutAmount.lean) checks the released `f133` amount wrapper and reuses
the shared `f87` signed i128 encoder. `amountCall` proves that the
wrapper passes the original low and high limbs to the encoder, returns the
encoded signed value to its caller, and restores the stack global. The
proof covers inline and object encodings, with two scratch writes and the
corresponding object-table effect. `amountStatusOneTraps` proves
that the wrapper traps when its status read returns one. The successful
encoder path writes zero. `writesPayoutSources` follows the `f58`
call into the helper, the stack allocation, the `f133` call, and the stores
of amount, payer, and Pool sender into its scratch slots. It reaches the
following instruction in the released helper with the caller frame intact.

`payoutFromCall` runs that same trace into the outer scratch loop,
which initializes three Void words and preserves the source words. It
continues through the inner copy, argument-vector construction, and linked
token call. On an accepted Void return, `f58` restores the original stack
global and returns control to its caller with the original remaining
operands. On child rejection or a wrong return tag, the trace ends at the
corresponding VM trap.

`positivePayoutFromCall` connects the actual `f57` call through the
positive-amount guards, current Pool address lookup, and the full `f58`
trace. A successful call restores the stack global and returns to the
caller of `f57`. The trap cases preserve the child response at the VM trap
boundary. The token call starts with the caller's ledger and authorization
state. Its object table also contains the Pool address, the amount object
when one is needed, and the refund argument vector.

`positivePayoutPaysTrustline` connects that token input to the
linked native SAC model. The proof covers a direct Pool invoker, an issued
asset, a nonissuer trustline, and execution without a signed-credential
authorization context. The footprint, available balance, trustline limits,
and TTL conditions are explicit. The trace returns to the caller with the
exact Pool debit, trustline credit, transfer event, and authorization state.
It also preserves the payloads and TTLs of unrelated slots. The caller's
accounting and enclosing rollback remain open.

Run the [shared verification runner](../README.md) to check the release
hash, the linked proofs, and the replays using the pinned Soroban Lean
revision.

## Run

Supply an absolute path to the `v2.1.0` Wasm directory and run from the
lending repository root.

```sh
lending_root=$(pwd)
wasm=/absolute/path/to/v2.1.0
(cd "$wasm" && shasum -a 256 -c "$lending_root/verification/soroban/supply/v2.1.0.sha256")
POOL_WASM_PATH="$wasm/pool.wasm" LENDING_PROOF_WASM_DIR="$wasm" \
  cargo test --locked -p test-harness --test repay_linked_wasm -- --ignored
```

## Replay in Lean

Set `LENDING_REPAY_SNAPSHOT_DIR` to an existing directory during the native
run. This captures the initial ledger and the committed ledger and events
after each successful call. Set the repay_snapshots shell variable to that same directory and
`soroban_lean` to a checkout of the [pinned Soroban Lean revision][foundation]
with `SorobanLean.Host.LinkedArtifact` built.

```sh
replay_dir=$(mktemp -d)
supply="$lending_root/verification/soroban/supply"
repay="$lending_root/verification/soroban/repay"
cat "$supply/LedgerProjection.lean.in" > "$replay_dir/Repay.lean"
python3 "$supply/project_snapshot.py" "$repay_snapshots/repay-initial.json" "$wasm" \
  --after nativePartial "$repay_snapshots/repay-partial.json" \
  --after nativeRefunded "$repay_snapshots/repay-refunded.json" >> "$replay_dir/Repay.lean"
cat "$supply/Supply.lean.in" "$repay/Replay.lean.in" >> "$replay_dir/Repay.lean"
(cd "$soroban_lean" && lake env lean --run "$replay_dir/Repay.lean" \
  "$wasm/controller.wasm" "$wasm/pool.wasm" "$wasm/position_nft.wasm" "$wasm/price_aggregator.wasm")
```

The Lean replay compares the projected ledger entries and TTLs, including
deleted rows, and the committed events for both successful calls. It also
checks the denied authorization error and the restored projected ledger.
The native harness also checks each invocation with an enforcing footprint
and the Host's default budget. The Aeneas `repay_accounting_spec` proves the
extracted arithmetic. The link
between that theorem and the full released Wasm invocation remains open, as
does production correspondence with enforcing, metered execution.

[foundation]: https://github.com/mihaieremia/soroban-lean/tree/681b149eb63acc88f7688628dc5cf112d15c0900
