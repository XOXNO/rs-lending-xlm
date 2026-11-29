# Controller assurance

`branches.json` maps all 74 Controller exports to source obligations at the
pinned `v2.1.0` release commit. The admitted rows name the public success
contracts. Separate rows track selected success modes and first-error sites.
The release gate also needs the remaining shared helper, generated ABI,
linked-callee, and Host branches. The catalog records proof obligations.

## Supply pause guard

`SupplyPause.lean` checks the actual pause helper suffix after the Controller
reads the flag. It proves that a true result reaches the failure wrapper and
raises contract error 1000, with no changes to the Host state or Wasm
instance after the reader returns. A false result resumes the saved caller
before caller authorization. The linked rejection theorem composes the
public ABI trace with the branch and proves outer rollback.

`PauseReader.lean` follows function 427 after its key builder returns. It
tests the decoded instance slot through function 69 and the linked
`l/0` import. It returns false for a missing slot. For a stored Boolean,
it reads through `l/1`, checks the tag, and returns that Boolean to the
saved caller. The storage proofs cover canonical values from snapshot
projection and previous modeled writes.

`PauseKeyVector.lean` checks that the initialized memory at address 22,016
contains the six bytes of `Paused`. The actual vector helper turns the
canonical inline symbol written to scratch into the instance key. The
public result still requires `PausedReaderTrace`. Its remaining handoff
is the Wasm symbol builder between the initialized bytes and the vector
helper. The resource bounds and non-Boolean storage rejection also need
proofs.

The enforcing native Host and linked Lean replay the exact paused release
Wasm with an empty payment batch and a source account different from the
requested caller. Both return contract error 1000. The native check compares
every ledger entry and expiry and checks that no events commit. Lean
compares the projected ledger. The fixture demonstrates the pause guard's
precedence for that concrete request.
