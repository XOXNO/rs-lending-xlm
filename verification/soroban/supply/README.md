# Controller supply replay

The native host and the Lean linked model execute the same Controller, Pool,
Position NFT, and Price Aggregator WASM against fixture ledgers. The Rust fixture
uses the native Stellar Asset Contract. The Lean fixture uses its native SAC
model. Only the external Reflector price source is mocked. The authorization
entries use explicit source-account invocation trees.

## Run against v2.1.0

Put `controller.wasm`, `pool.wasm`, `position_nft.wasm`, and
`price_aggregator.wasm` from the [v2.1.0 release][release] in an artifact
directory. Build `mock-oracle` with the same Stellar CLI and put
`mock_oracle.wasm` in that directory. Run from the lending root.

```sh
verification/soroban/supply/run.sh /path/to/soroban-lean /path/to/release-wasm v2.1.0
```

The local SorobanLean checkout must contain the Git commit pinned in
`lakefile.lean`. Lake fetches that commit into a fresh workspace, so the local
branch and working-tree changes do not enter the proof. If you have a Git
remote that serves the pinned commit, you can use the same runner with
`--foundation-git <url>` in place of `/path/to/soroban-lean`.

Install the Lean toolchain from `lean-toolchain` through Elan. The runner
verifies the resolved Git revision and toolchain before replay. The release
argument verifies the four release hashes. Omit it to run against a different
artifact set. The runner also records the hash of the separately built mock
oracle. Both runtimes use the protocol recorded in the fixture ledger,
currently Protocol 28.

## Evidence

The successful invocations compare the keys, values, and live-until ledgers
observed in the projected native before-and-after snapshots, plus committed
events in order. They cover new account creation with duplicates, a third-party
top-up, and addition of a freshly priced leg to an indebted account. Independent
checks reconcile shares and assert the floor conversion, new NFT ownership, and
the exact user TTL for the new Controller and NFT accounting entries.

The rejection fixtures assert the precise host or contract error and compare
the complete native fixture ledger, including entry expiries, before and after
the call. They also check that no events commit. The cases cover an empty batch,
zero and negative payments, a missing NFT, missing SAC authorization, a third
party adding a leg, overflow, a late missing trustline, and a stale price.

## Symbolic proofs

- The extracted Controller aggregation refines an independent integer
  specification for every input list. It rejects at the first bad payment
  or overflow. An accepted batch contains each market once in first-appearance
  order with the exact mathematical sum. Every nonempty positive batch whose
  per-market totals fit succeeds at this stage.
- The extracted Pool leg rejects positive receipts that round to zero after
  the load and backing checks pass. Under the protocol's market decimal and
  supply-index bounds, the exact share floor of a positive receipt is at least
  one. The Pool success proof computes the share and cash deltas. Successful
  execution establishes that the rescaled receipt and the share floor fit `i128`.
- The hash-pinned Controller's `d/_` call import is checked at index 10.
  Given stack words that decode to `transfer(payer, pool, amount)` for a
  resolved SAC using source-account authorization, Lean follows the import
  through the linked child call and proves the caller resumes with Void or
  traps with the child's rollback state. A successful nonissuer transfer
  debits the exact amount from the payer's trustline, credits the existing
  Pool balance by that amount, and preserves every other committed data slot.
  Failure restores the caller's classic balances, contract data, TTLs, and
  events. Both outcomes preserve the caller's guest memory and object table.
- A single linked SAC theorem composes the successful `balance → transfer →
  balance` calls against successive caller states. For an existing Pool
  balance and nonissuer trustline, the two signed returns subtract to the
  exact payment as an `i128` without overflow. The final trustline and Pool
  balance reflect the exact debit and credit. The balance calls can renew
  TTLs, and preserve stored payloads.
- The v2.1.0 runner checks the Controller's decoded WASM for the two balance
  calls around the transfer in the positive-amount branch. Both balance
  calls read the token and recipient from the same locals. The runner also
  checks the measured-transfer call site, the following Pool action builder
  call, and the Pool `supply` dispatch site in the Controller's deposit helper.
- [`BalanceRequest.lean`](BalanceRequest.lean) checks the Controller's
  balance-call helpers. The proved segments take a recipient word from guest
  memory, build the singleton argument vector through `v/g`, and supply
  the operands for `balance(pool)` to `d/_`. The linked import theorem
  returns the SAC result as a signed `i128` value.
- [`SupplyReceiptProof.lean`](SupplyReceiptProof.lean) links the successful SAC
  calls to the Controller's checked subtraction. Given the frame and balance
  words after the reads, the released code writes the exact transfer amount
  to guest memory. The proof also gives the payer's debit and Pool token
  credit. A separate trace shows how the Pool action serializer reads those
  bytes and passes them to its `i128` encoder, if the intervening steps
  preserve the receipt.

The Controller and Pool Aeneas libraries audit axiom dependencies. The replay
checks the SAC theorem and the projection, share-floor, and conditional
rollback theorems with the pinned Lean foundation.

The v2.1.0 runner checks the decoded, hash-pinned Position NFT against the
symbolic WASM proofs. Every canonical U32 token ID reaches the ownership
helper unchanged. A wrong wire tag traps before any host call. Given an
address-tagged result from the persistent storage read, the checked code keeps
that word and forwards the persistent durability and the canonical limits
of 501,120 and 518,400 ledgers to the TTL import. The vector helper also
supplies canonical U32 words for every memory pointer and vector length.

For every U32 token ID, a single VM trace starts after the vector writer's
scratch allocation, stores the encoded `[Owner, tokenId]` words, calls the
vector helper, and executes `v/g` through `GuestLedger.invoke`. The trace
assumes the writer receives the canonical `Owner` symbol and token ID word,
and that the scratch range and local and object limits allow the call. The
import changes only the host object table and returns a handle that decodes to
the exact key. The vector writer stores the handle in its result slot, restores
the scratch pointer, and returns to the caller. The release checks the helper
and import signatures and the guest memory export used by this trace.

The typed host proofs cover the read-only existence check, the owner address
read, and the exact TTL update. Re-encoding the key for renewal preserves
earlier object handles. Renewal preserves the owner and every other
contract-data slot. The successful read and renewal require the appropriate
footprint, object-table capacity, and a live owner slot. The caller's derivation
of the two encoded words and composition with the storage and TTL imports
through the linked host remain open.

The snapshots include the selected lending contracts and SACs. Successful
Lean replays allow writes to observed temporary, persistent, and classic keys.
Other keys in those categories have read-only access. Instance storage and
lifecycle TTLs use their own access rules. The native fixture uses test
storage and unlimited metering. The comparison domain is the union of the
projected native rows before and after each call.

## Remaining proof work

1. Compose the balance helper segments through their calls and returns.
   Prove transfer request construction and carry both decoded balance words
   into the frame covered by the checked subtraction.
2. Carry the receipt from Controller memory through the full Pool action
   serialization and dispatch. Connect the Pool's exported Wasm to the
   extracted Rust share and cash theorem.
3. Compose the ownership and authorization checks into the exported supply
   proof. Prove that successful runs can only write ledger slots in the
   observed domain.
4. Relate the composed proof to enforcing, metered production execution.

[release]: https://github.com/XOXNO/rs-lending-xlm/releases/tag/v2.1.0
