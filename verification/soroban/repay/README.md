# Repay verification

The native fixture executes the Controller, Pool, and Position NFT from the
hash-pinned `v2.1.0` release on a Protocol 28 host. It initializes a position
with two debts and uses a separate source account to repay the position's debt
through the native Stellar Asset Contract.

- An authorized partial repayment reduces Controller and Pool debt shares and
  spoke usage by the same amount. The Pool credits accounting cash and
  receives the same number of tokens.
- An overpayment clears the market debt and refunds the excess to the payer.
  It preserves the other debt, the collateral, and Position NFT ownership.
- A rejected two-market repayment runs the first token transfer before the
  host denies the second for missing authorization. The rejected invocation
  preserves ledger entries and TTLs and commits no events.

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

Set `LENDING_REPAY_SNAPSHOT_DIR` to an existing directory to capture the
initial ledger and the committed snapshots and events after both successful
calls. The fixture uses native test storage and unlimited native metering.
The existing Aeneas `repay_accounting_spec` proves the extracted arithmetic.
The link between that theorem and the full released Wasm invocation remains
open, as does production correspondence with enforcing, metered execution.
