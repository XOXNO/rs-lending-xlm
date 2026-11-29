# Withdraw verification

The native replay invokes the pinned v2.1.0 Controller and Pool Wasm under
Protocol 28. It uses the deployed Stellar Asset Contract implementation and
explicit source-account authorization. The starting ledgers come from the
release supply replay. The loaded Wasm hashes identify the Controller, Pool,
and Position NFT instances in those ledgers.

## Native fixtures

- **Full close.** The owner requests `i128::MAX` against a debt-free position
  funded with 50 base units. The return vector contains the actual payout.
  The owner receives 50 units and the Pool's token balance and cash each fall
  by 50. The Pool burns the entire supply position. Revenue and debt stay
  unchanged, and closing the account removes its metadata and Position NFT.
- **Late price rejection.** The owner requests a full collateral withdrawal
  while the position still has debt. The debt oracle returns `NoLastPrice`
  during the Controller's risk check. A failed SAC event records a positive
  transfer before the rejection. Every native ledger entry and expiration
  matches its starting value, and the call commits no events.

The supply replay generates `basic-created.json` and `price-refreshed.json`.
Set `LENDING_WITHDRAW_SNAPSHOT_DIR` to their directory and
`LENDING_PROOF_WASM_DIR` to the release artifact directory after checking the
[release hashes](../supply/v2.1.0.sha256). From the repository root, run:

```sh
POOL_WASM_PATH="$LENDING_PROOF_WASM_DIR/pool.wasm" \
  cargo test --locked -p test-harness --test withdraw_linked_wasm -- --ignored
```

The test writes the resulting ledger and committed event files beside the
inputs. The stage names are `withdraw-full-close` and
`withdraw-late-risk-rejected`.

## Lean replay

The linked Soroban Lean model replays the same native snapshots. The full
close must return the same payout, match the projected before-and-after
ledger rows and expirations, and emit the same committed events in order.
The rejection must return the same error and restore the initial projection.

The full close also performs three deletions that can leave no snapshot row.
Its footprint allows the Controller to remove the absent borrow positions
and delegate entries and the Position NFT to clear its absent approval.
The replay checks that all three slots remain absent.

## Proof boundary

The harness uses native test storage and unlimited native metering. These
concrete replays check two scenarios. The symbolic Lean proof still needs
to connect the Wasm entrypoints to the existing Aeneas withdrawal accounting
and the [dust-close theorem](../../aeneas/docs/pool.md). The
Controller rejects literal zero withdrawal requests. A full close can pay
zero when the held shares have zero floor value, and the Pool has a separate
caught `try_transfer(0)` branch for that case. Production Host correspondence
also remains open.
