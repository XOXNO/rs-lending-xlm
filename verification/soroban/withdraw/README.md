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

## Pool request proof

`PoolRequest.lean` checks the hashes of the Controller and Pool v2.1.0
artifacts, loads them under Protocol 28, and checks the compiled call sites.
`loaded_withdraw_export_enters_account_decoder` identifies the VM frame
used by the public `withdraw` export. Given a caller word with the
expected Address tag, it proves that the compiled prologue allocates the
scratch frame and enters the account-ID decoder with the original ID word
and the exact destination pointer. The suspended export frame retains the
two active block labels and the original arguments.
The inline and object-backed U64 proofs reuse the
[shared account decoder](../shared/AccountIdDecoder.lean). Both write the
success status and exact account ID before resuming the Withdraw frame with
unchanged Host state. The checked continuation loads both scratch words,
passes the success guard, and sets the account-ID local to the decoded
value. With the expected vector tag, the compiled path enters the
recipient decoder with the original recipient word and exact scratch
pointer. Recipient decoding, vector contents, and entry serialization
remain open.

The Controller's `withdraw` export passes the normal-withdrawal flag to
its batch helper. The argument builder's checked operand instructions
supply the target, the `withdraw` symbol, and a scratch pointer with a count
of three. The linked VM step at the vector import then returns a handle
that decodes to `Pool.withdraw(recipient, false, entries)` for either kind
of Soroban address.

The checked stores place the receiver, false flag, and encoded entries
in the three source slots. The outer loop initializes three destination
slots to Void. The inner loop copies the source words into those slots and
reaches the argument builder with its cursor at 24.

`loaded_withdraw_scratch_pool_returns` in `PoolDispatch.lean` connects
those operations to the linked call in one VM trace. The compiled vector
helper builds the request and the call wrapper dispatches it to the linked
Pool. Given a successful child result and encoding, the compiled tag check
passes and the same Controller frame resumes with the mutation vector and
child effects. `loaded_withdraw_scratch_pool_rejects` uses the same trace
through request preparation and the linked call. A child error traps the
Controller with the exact error and rollback state returned by Soroban
Lean's child frame. The Controller retains the three prepared words in
guest memory at the trap. The enclosing invocation's transaction rollback
is a separate boundary. The
[release checker](../README.md#run-the-release-checks) checks both proof modules
against the same pinned artifacts.

## Mutation cardinality check

After the Pool returns its mutation vector, the Controller reads the mutation
and original request lengths through the vector length import. The compiled
condition is true exactly when the lengths match. A mismatch skips the
mutation-processing block and follows the shared checked error wrapper into
`GenericError::InternalError`. The proof starts with valid vector handles
and preserves the current Host state and Wasm instance through the trap.

## Positive Pool payout

`PoolWithdrawPayout.lean` follows the released positive payout arm into the
same transfer helper used for repayment refunds. With the asset and receiver
operands established, it proves the exact Pool debit, authorized nonissuer
trustline credit, emitted transfer event, and resumed Pool frame. The following branch returns
to the checked market loop when the live control label matches that block.
The proof starts after the Pool selects the positive payout arm and assumes
the shared Stellar Asset transfer preconditions. The accounting calculation and outer
transaction commit remain separate obligations.

## Proof boundary

The enforcing native Host and the Lean model replay these two fixture
scenarios. The symbolic proof still needs to connect the Controller export
and individual entry serialization to the checked helper frame. It also
needs to connect the Pool's Wasm execution to the Aeneas withdrawal accounting
and the [dust-close theorem](../../aeneas/docs/pool.md).

The Controller rejects literal zero withdrawal requests. A full close can pay
zero when the held shares have zero floor value, and the Pool has a separate
caught `try_transfer(0)` branch for that case. Production Host correspondence
also remains open.
