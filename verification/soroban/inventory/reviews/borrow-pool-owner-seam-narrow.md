# Borrow Pool owner seam narrow review

Reviewer `/root/linked`

Approved for the existing kernel and artifact seam registration. The audit used
Lean `4.36.0-rc2` and Soroban Lean
`681b149eb63acc88f7688628dc5cf112d15c0900`.

The original `PoolBorrowOwner.lean` from the starting checkout had SHA-256
`477088cb05d29bcc6fe082c1c7a6fc44478ba9b5ba26c9da1486d86a06642e46`.
The reviewed refactor has SHA-256
`c83a4ac0b1dd787a5923792846fdf715097928c6f9c68652c52c1e3c8b101866`.
The executable `PoolBorrowOwnerCheck.lean` wrapper has SHA-256
`c9d701e613317a5895b5250542ce46fb984e7db4b66c1deb4e67c822436016af`.
The pinned Pool artifact has SHA-256
`808dddb5cc44a15a9f0e657087d65960ce779e9214802de119cf5ac614e98928`
and the release manifest has SHA-256
`514a6c2572c8f8b591d2b86c4e47be63575ddbe843d2fe21cedcb2903bb1af06`.

I compiled the original proof under a scratch namespace and removed its command-line
`main` to import both versions together. Lean compared their `ConstantInfo.type`
expressions with `isDefEq` at full transparency. All seven registered theorem
types were definitionally equal.

- `LendingBorrow.PoolOwner.poolOwnerPresenceSelectsGetter`
- `LendingBorrow.PoolOwner.poolOwnerReadWritesRecord`
- `LendingBorrow.PoolOwner.poolBorrowOwnerResumesAuthorized`
- `LendingBorrow.PoolOwner.poolBorrowOwnerTrapsBeforeResume`
- `LendingBorrow.PoolOwner.poolOwnerSelectsPresentBranch`
- `LendingBorrow.PoolOwner.poolOwnerAllowsDirectInvoker`
- `LendingBorrow.PoolOwner.poolOwnerRejectsUngrantedInvoker`

The refactor shares the reached owner-presence, read, and authorization proof
through `OwnerFrameHost`. The ordinary Borrow wrapper provides the same ledger
handler for those imports as before. The generic `poolOwnerResumesCaller` helper
starts at the reached presence check with a computed Owner key and an existing
saved frame. The authorized Borrow theorem reuses it with the checked Borrow
continuation.

The original, refactored, and wrapper modules compiled with warnings as errors.
The seven registered declarations and the generic helper passed the embedded
axiom audits. Each depends only on `propext`, `Classical.choice`, and
`Quot.sound`. The wrapper accepted the pinned Pool artifact and rejected a
valid Wasm mutation that preserved the declaration and locals of `f124` and
replaced its instructions with `unreachable`.

Approval covers the reached present-owner lookup and authorization gate. The
proved cases cover a direct Controller-owner invocation resuming the Borrow
continuation and an ungranted invoker trapping before resume. The proofs require
local storage, TTL, object-table, caller-frame, and authorization premises.

Controller-to-Pool routing, absent or malformed owner handling, financial
operations, events, outer rollback, and endpoint return remain outside the
registered seam. The existing review grants kernel and artifact evidence for
this seam. Native replay, generated Lean replay, arithmetic formulas, the
whole endpoint, and production correspondence remain outside that evidence.
Borrow remains at `0/50` fully evidenced branches.

## Owner-key composition follow-up

That revision of the shared module had SHA-256
`2e7c1a0ca89a0decb6beecc02e5a4b5f9730a01b50d324f912e47627715390ab`.
A repeat check on the historical foundation compared all seven registered types
against the original baseline. All seven matched definitionally. The pinned
Borrow checker accepted the release and again rejected the `f124` mutation.
The generic owner helper now records the exact owner address appended to the
object table. The new opening theorem reaches the key constructor from the
checked owner helper, and its saved frame is the exact presence continuation
once the key constructor returns.

The shared symbol and key-builder proof code was parameterized for the Pool
candidate. All six original `PauseSymbol` and thirteen original
`PauseKeyBuilder` theorem types remain definitionally equal. The dependent
Supply Paused, AppVersion key, and Flash minimum modules compiled against the
same historical foundation. Their pinned input checks passed. The refreshed
source digests record those shared proof edits. The existing Borrow registration
and coverage boundary apply to this review.

## Owner-record memory follow-up

The reviewed module has SHA-256
`c44a83b1e86eda91600fa3c723ada596be0c168eedffb8f97ebc75f696ac364c`.
`OwnerRecordMemory` records the unchanged linear memory size and unchanged
bytes at and above `pointer.toNat + 16`. The proof combines the outside-write
guarantees from the actual eight-byte owner and flag stores. The generic
`poolOwnerResumesCaller` theorem exposes this guarantee for callers that need
to carry static descriptors through the owner lookup.

On the historical `681b149` dependency, all seven registered theorem types
were definitionally equal to both the original baseline and the previous
reviewed revision. The current module and checker compiled with warnings as
errors. All eleven embedded audits passed. The checker accepted the exact
v2.1.0 Pool and rejected the regenerated, Wasm-valid `f124` mutation. This
review retains the existing registered Borrow seam and its evidence credits.
